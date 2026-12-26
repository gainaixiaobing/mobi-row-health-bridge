import Foundation
import HealthKit
import MobiRowerCore

/// Writes one finished rowing session into Apple Health as an indoor rowing
/// workout. Summary only: the 1 Hz series stays in the local SQLite store and CSV.
///
/// Dedup follows mijia-bp-health-bridge: every workout carries a stable
/// `HKMetadataKeyExternalUUID` derived from the local session id, and `save`
/// first queries HealthKit for that key so retries after a crash / concurrent
/// taps return the existing workout instead of creating a duplicate.
/// Read access is requested only for workouts, solely for that lookup.
final class HealthKitWriter: ObservableObject {
    enum WriterError: LocalizedError {
        case unavailable
        case notAuthorized
        case saveFailed(String)

        var errorDescription: String? {
            switch self {
            case .unavailable: return "这台设备不支持健康数据"
            case .notAuthorized: return "没有获得写入「健康」的权限"
            case .saveFailed(let message): return "写入「健康」失败：\(message)"
            }
        }
    }

    private let store = HKHealthStore()

    var isAvailable: Bool { HKHealthStore.isHealthDataAvailable() }

    /// `.distanceRowing` only exists on iOS 18+. On iOS 17 the workout is still
    /// written, just without the distance total (the CSV keeps the full series).
    private static var rowingDistanceType: HKQuantityType? {
        if #available(iOS 18.0, *) {
            return HKQuantityType.quantityType(forIdentifier: .distanceRowing)
        }
        return nil
    }

    private var writeTypes: Set<HKSampleType> {
        var types: Set<HKSampleType> = [HKObjectType.workoutType()]
        if let energy = HKQuantityType.quantityType(forIdentifier: .activeEnergyBurned) {
            types.insert(energy)
        }
        if let distance = Self.rowingDistanceType {
            types.insert(distance)
        }
        if let heartRate = HKQuantityType.quantityType(forIdentifier: .heartRate) {
            types.insert(heartRate)
        }
        return types
    }

    /// True only after the user has granted write access to workouts.
    var isAuthorized: Bool {
        guard isAvailable else { return false }
        return store.authorizationStatus(for: HKObjectType.workoutType()) == .sharingAuthorized
    }

    /// Presents the system permission sheet. Returns whether workouts may be written.
    @discardableResult
    func requestAuthorization() async throws -> Bool {
        guard isAvailable else { throw WriterError.unavailable }
        // Read access to workouts is needed to look up an existing workout by
        // ExternalUUID before saving; no other health data is read.
        try await store.requestAuthorization(toShare: writeTypes, read: [HKObjectType.workoutType()])
        return isAuthorized
    }

    /// Looks up a workout previously saved for this stable ExternalUUID.
    private func existingWorkoutUUID(externalUUID: String) async throws -> UUID? {
        let predicate = HKQuery.predicateForObjects(
            withMetadataKey: HKMetadataKeyExternalUUID,
            operatorType: .equalTo,
            value: externalUUID
        )
        let samples: [HKSample] = try await withCheckedThrowingContinuation { continuation in
            let query = HKSampleQuery(
                sampleType: HKObjectType.workoutType(),
                predicate: predicate,
                limit: 1,
                sortDescriptors: nil
            ) { _, samples, error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: samples ?? [])
                }
            }
            store.execute(query)
        }
        return samples.first?.uuid
    }

    /// Saves the workout and returns its HealthKit UUID. Idempotent per session:
    /// if a workout with the same ExternalUUID already exists, returns it untouched.
    func save(_ summary: RowingWorkoutSummary) async throws -> UUID {
        guard isAvailable else { throw WriterError.unavailable }
        guard isAuthorized else { throw WriterError.notAuthorized }

        let externalUUID = summary.externalUUID
        do {
            if let existing = try await existingWorkoutUUID(externalUUID: externalUUID) {
                return existing
            }
        } catch {
            throw WriterError.saveFailed("查询已写入的训练失败：\(error.localizedDescription)")
        }

        let energy = HKQuantity(unit: .kilocalorie(), doubleValue: summary.activeEnergyKcal)
        let distance: HKQuantity? = Self.rowingDistanceType == nil
            ? nil
            : HKQuantity(unit: .meter(), doubleValue: summary.distanceM)
        let metadata: [String: Any] = [
            HKMetadataKeyIndoorWorkout: true,
            HKMetadataKeyWorkoutBrandName: summary.deviceName,
            HKMetadataKeyExternalUUID: externalUUID,
        ]

        let workout = HKWorkout(
            activityType: .rowing,
            start: summary.start,
            end: summary.end,
            duration: summary.duration,
            totalEnergyBurned: energy,
            totalDistance: distance,
            metadata: metadata
        )

        do {
            try await store.save(workout)
        } catch {
            throw WriterError.saveFailed(error.localizedDescription)
        }
        return workout.uuid
    }
}