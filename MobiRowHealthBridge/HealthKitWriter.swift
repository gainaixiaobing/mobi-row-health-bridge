import Foundation
import HealthKit
import MobiRowerCore

/// Writes one finished rowing session into Apple Health as an indoor rowing
/// workout. Summary only: the 1 Hz series stays in the local SQLite store and CSV.
///
/// Nothing here reads health data, and nothing is uploaded anywhere.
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
        try await store.requestAuthorization(toShare: writeTypes, read: [])
        return isAuthorized
    }

    /// Saves the workout and returns its HealthKit UUID.
    func save(_ summary: RowingWorkoutSummary) async throws -> UUID {
        guard isAvailable else { throw WriterError.unavailable }
        guard isAuthorized else { throw WriterError.notAuthorized }

        let energy = HKQuantity(unit: .kilocalorie(), doubleValue: summary.activeEnergyKcal)
        let distance: HKQuantity? = Self.rowingDistanceType == nil
            ? nil
            : HKQuantity(unit: .meter(), doubleValue: summary.distanceM)
        let metadata: [String: Any] = [
            HKMetadataKeyIndoorWorkout: true,
            HKMetadataKeyWorkoutBrandName: summary.deviceName,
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