import Foundation

/// Summary of one rowing session. `durationS` is the device-side active time
/// (the largest value seen in the session), not the wall-clock connection time.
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

    public var isActive: Bool { endedAt == nil }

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
        peakPowerW: Int = 0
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
