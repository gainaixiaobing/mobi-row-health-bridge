import Foundation

/// Everything Apple Health needs to represent one finished rowing session.
///
/// Kept free of HealthKit so it can be unit-tested on macOS. The app maps this
/// value to an `HKWorkout`; nothing here touches the network or the database.
public struct RowingWorkoutSummary: Equatable, Sendable {
    public let sessionID: UUID
    public let start: Date
    public let end: Date
    /// Wall-clock length of the session, not the device-side active time.
    public let duration: TimeInterval
    public let activeEnergyKcal: Double
    public let distanceM: Double
    /// Only present when at least one stored sample carried a heart rate.
    public let averageHeartRate: Double?
    public let deviceName: String
    /// Stable idempotency key written to HealthKit metadata as ExternalUUID.
    /// Derived from the session id so retries and crash recovery reuse the same value.
    public var externalUUID: String { sessionID.uuidString }

    public init(
        sessionID: UUID,
        start: Date,
        end: Date,
        duration: TimeInterval,
        activeEnergyKcal: Double,
        distanceM: Double,
        averageHeartRate: Double?,
        deviceName: String
    ) {
        self.sessionID = sessionID
        self.start = start
        self.end = end
        self.duration = duration
        self.activeEnergyKcal = activeEnergyKcal
        self.distanceM = distanceM
        self.averageHeartRate = averageHeartRate
        self.deviceName = deviceName
    }
}

public enum RowingWorkout {
    /// Builds the Health summary for a *finished* session.
    ///
    /// Returns nil when there is nothing worth writing: still active, no samples,
    /// or a non-positive duration. A finished session with zero distance is still
    /// valid (the user may have ended it during a rest period).
    public static func summary(
        session: RowingSession,
        samples: [StoredRowingSample]
    ) -> RowingWorkoutSummary? {
        guard let endedAt = session.endedAt else { return nil }
        guard !samples.isEmpty else { return nil }

        let lastSampleAt = samples.last?.recordedAt ?? session.startedAt
        // Prefer the stored end time, but never end before the last stored sample.
        let end = max(endedAt, lastSampleAt)
        let duration = end.timeIntervalSince(session.startedAt)
        guard duration > 0 else { return nil }

        let heartRates = samples.compactMap { $0.sample.heartRateBpm }
        let averageHeartRate = heartRates.isEmpty
            ? nil
            : Double(heartRates.reduce(0, +)) / Double(heartRates.count)

        // Device totals are cumulative maxima; subtract the session's attach
        // baseline so counters accumulated before this session are not credited.
        let maxSampleKcal = samples.map { $0.sample.kcal }.max() ?? 0
        let maxSampleDistance = samples.map { $0.sample.distanceM }.max() ?? 0
        let energy = Double(max(session.kcal, max(0, maxSampleKcal - session.baselineKcal)))
        let distance = Double(max(session.distanceM, max(0, maxSampleDistance - session.baselineDistanceM)))

        return RowingWorkoutSummary(
            sessionID: session.id,
            start: session.startedAt,
            end: end,
            duration: duration,
            activeEnergyKcal: energy,
            distanceM: distance,
            averageHeartRate: averageHeartRate,
            deviceName: session.deviceName
        )
    }
}