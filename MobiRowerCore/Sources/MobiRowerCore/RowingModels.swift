import Foundation

/// Summary of one rowing session. `durationS` is the device-side active time
/// (the largest value seen in the session minus the attach baseline), not the
/// wall-clock connection time. `distanceM`, `strokes` and `kcal` are deltas from
/// the same baseline. A session that joins mid-workout therefore does not credit
/// counters that were already accumulated before the app connected.
public struct RowingSession: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let startedAt: Date
    public var endedAt: Date?
    public let deviceName: String
    public var durationS: Int
    public var distanceM: Int
    public var strokes: Int
    public var kcal: Int
    public var sampleCount: Int
    /// Arithmetic mean across every stored 1 Hz notification (rest frames included).
    public var avgCadenceSpm: Double
    public var peakCadenceSpm: Double
    /// Arithmetic mean across every stored 1 Hz notification (rest frames included).
    public var avgPowerW: Double
    public var peakPowerW: Int
    /// Device cumulative counters captured from the session's first stored sample.
    /// Old (schema v2) sessions migrate with zeros so their totals stay unchanged.
    public let baselineDurationS: Int
    public let baselineDistanceM: Int
    public let baselineStrokes: Int
    public let baselineKcal: Int

    public var isActive: Bool { endedAt == nil }

    /// Converts a raw device counter into a delta for this session.
    public func durationDelta(forCumulative seconds: Int) -> Int {
        max(0, seconds - baselineDurationS)
    }

    public func distanceDelta(forCumulative meters: Int) -> Int {
        max(0, meters - baselineDistanceM)
    }

    public func strokesDelta(forCumulative count: Int) -> Int {
        max(0, count - baselineStrokes)
    }

    public func kcalDelta(forCumulative value: Int) -> Int {
        max(0, value - baselineKcal)
    }

    public init(
        id: UUID,
        startedAt: Date,
        endedAt: Date? = nil,
        deviceName: String,
        durationS: Int = 0,
        distanceM: Int = 0,
        strokes: Int = 0,
        kcal: Int = 0,
        sampleCount: Int = 0,
        avgCadenceSpm: Double = 0,
        peakCadenceSpm: Double = 0,
        avgPowerW: Double = 0,
        peakPowerW: Int = 0,
        baselineDurationS: Int = 0,
        baselineDistanceM: Int = 0,
        baselineStrokes: Int = 0,
        baselineKcal: Int = 0
    ) {
        self.id = id
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.deviceName = deviceName
        self.durationS = durationS
        self.distanceM = distanceM
        self.strokes = strokes
        self.kcal = kcal
        self.sampleCount = sampleCount
        self.avgCadenceSpm = avgCadenceSpm
        self.peakCadenceSpm = peakCadenceSpm
        self.avgPowerW = avgPowerW
        self.peakPowerW = peakPowerW
        self.baselineDurationS = baselineDurationS
        self.baselineDistanceM = baselineDistanceM
        self.baselineStrokes = baselineStrokes
        self.baselineKcal = baselineKcal
    }
}

/// One stored 1 Hz sample together with the wall-clock time it was received.
public struct StoredRowingSample: Identifiable, Equatable, Sendable {
    public let id: Int64
    public let sessionID: UUID
    /// When the notification was received by this app (wall clock).
    public let recordedAt: Date
    /// Seconds since the session's `startedAt`.
    public let elapsedS: Double
    public let sample: RowerSample

    public init(id: Int64, sessionID: UUID, recordedAt: Date, elapsedS: Double, sample: RowerSample) {
        self.id = id
        self.sessionID = sessionID
        self.recordedAt = recordedAt
        self.elapsedS = elapsedS
        self.sample = sample
    }
}
