import Foundation

/// Presentation-level phase of the recorder. A rest period never ends a session.
public enum RowingPhase: String, Sendable, Equatable {
    case idle
    case rowing
    case resting
    case disconnected
}

public enum IngestOutcome: Equatable, Sendable {
    /// No active session and this sample is not a fresh pull.
    case ignored
    /// A new session was started and this sample is its first row.
    case started(sessionID: UUID)
    /// The sample was appended to the active session.
    case appended(sampleID: Int64)
    /// After reconnect the same old value came back; it was not stored again.
    case skippedReplay
    /// The user ended the last session and the device counters have not reset yet.
    case suppressedAfterEnd
    /// Device counters went backwards on a moving frame: old closed, new started.
    case restarted(previousSessionID: UUID, newSessionID: UUID)
}

/// The Gate 2 session state machine on top of `SessionStore`.
///
/// Product rules (documented in docs/gate2.md):
/// - a session starts automatically on the first sample with cadence or power;
/// - every 1 Hz sample is stored while a session is active, including rest frames;
/// - a rest period, a zero/rest frame (even with zeroed counters) or a BLE disconnect
///   never ends the session;
/// - after reconnect, frames equal to the last stored sample are ignored, then the
///   same session continues when the device counters keep increasing;
/// - after a device counter reset, zero/rest frames stay in the current session; the
///   next moving frame closes that epoch and starts a new session;
/// - after a manual end, auto-start waits for a counter reset or an explicit start.
public final class RowingRecorder {
    public let store: SessionStore
    public var deviceName: String

    public private(set) var activeSession: RowingSession?
    public private(set) var latestSample: RowerSample?
    public private(set) var phase: RowingPhase = .idle

    private var lastStoredSample: RowerSample?
    private var lastStoredAt: Date?
    private var isDisconnected = false
    private var awaitingFreshAfterReconnect = false
    private var suppressAutoStart = false
    private var resetPending = false
    private var pendingResetAt: Date?
    /// Counter tuples already stored in this session (used to reject replayed frames after reconnect).
    private var seenCounters: Set<CounterFingerprint> = []

    public init(store: SessionStore, deviceName: String = "小莫划船机") {
        self.store = store
        self.deviceName = deviceName
    }

    /// True between a manual end and the next counter reset (or explicit start).
    public var isWaitingForResetAfterEnd: Bool { suppressAutoStart }

    @discardableResult
    public func ingest(_ sample: RowerSample, at date: Date) throws -> IngestOutcome {
        latestSample = sample

        if let active = activeSession {
            // While disconnected no notification should arrive. If one does, drop it.
            if isDisconnected { return .ignored }

            if awaitingFreshAfterReconnect {
                // A resubscription can replay an old frame — not only the immediately
                // previous one. Any counter tuple already stored in this session is a replay.
                if sample == lastStoredSample || seenCounters.contains(CounterFingerprint(sample)) {
                    return .skippedReplay
                }
                awaitingFreshAfterReconnect = false
            }

            if resetPending {
                // After the device zeroed its counters, only a fresh pull closes the
                // previous epoch. Zero/rest frames do NOT end the session.
                if sample.isMoving {
                    let previous = active.id
                    let endedAt = pendingResetAt ?? lastStoredAt ?? date
                    try finishActiveSession(active, at: endedAt)
                    activeSession = nil
                    phase = .idle
                    resetPending = false
                    pendingResetAt = nil
                    suppressAutoStart = false
                    lastStoredSample = nil
                    lastStoredAt = nil
                    return try startIfMoving(sample, at: date, previousSessionID: previous)
                }
            } else if isCounterRegression(sample) {
                if sample.isMoving {
                    // A new pull showed lower counters without a visible disconnect:
                    // the previous epoch ended and this frame starts the next one.
                    let previous = active.id
                    let endedAt = lastStoredAt ?? date
                    try finishActiveSession(active, at: endedAt)
                    activeSession = nil
                    phase = .idle
                    suppressAutoStart = false
                    lastStoredSample = nil
                    lastStoredAt = nil
                    return try startIfMoving(sample, at: date, previousSessionID: previous)
                }
                // Just a zero/rest frame with reset counters. Remember the epoch boundary
                // but keep the session alive; it only closes when movement returns.
                resetPending = true
                pendingResetAt = lastStoredAt ?? date
            }

            let stored = try store.append(
                sample: sample,
                to: active.id,
                recordedAt: date,
                elapsedS: max(0, date.timeIntervalSince(active.startedAt))
            )
            lastStoredSample = sample
            lastStoredAt = date
            seenCounters.insert(CounterFingerprint(sample))
            activeSession = try store.session(id: active.id) ?? active
            phase = sample.cadenceSpm > 0 ? .rowing : .resting
            return .appended(sampleID: stored.id)
        }

        // No active session.
        if suppressAutoStart {
            if isCounterRegression(sample) {
                suppressAutoStart = false
                lastStoredSample = nil
                lastStoredAt = nil
            } else {
                return .suppressedAfterEnd
            }
        }

        guard sample.isMoving else { return .ignored }
        let session = try store.createSession(startedAt: date, deviceName: deviceName)
        activeSession = session
        phase = .rowing
        _ = try store.append(sample: sample, to: session.id, recordedAt: date, elapsedS: 0)
        lastStoredSample = sample
        lastStoredAt = date
        seenCounters = [CounterFingerprint(sample)]
        activeSession = try store.session(id: session.id) ?? session
        return .started(sessionID: session.id)
    }

    /// The BLE link dropped. The session stays open; only the phase changes.
    public func disconnected() {
        isDisconnected = true
        awaitingFreshAfterReconnect = false
        if activeSession != nil { phase = .disconnected }
    }

    /// The BLE link is back. Require one changed frame before continuing the same session.
    public func reconnected() {
        isDisconnected = false
        guard let active = activeSession else { phase = .idle; return }
        awaitingFreshAfterReconnect = true
        phase = active.isActive ? (latestSample?.cadenceSpm ?? 0 > 0 ? .rowing : .resting) : .idle
    }

    /// Ends the active session and waits for a counter reset before auto-starting again.
    @discardableResult
    public func endSession(at date: Date = Date()) throws -> RowingSession? {
        guard let active = activeSession else { return nil }
        let hadPendingReset = resetPending
        try finishActiveSession(active, at: date)
        activeSession = nil
        phase = .idle
        isDisconnected = false
        awaitingFreshAfterReconnect = false
        resetPending = false
        pendingResetAt = nil
        suppressAutoStart = lastStoredSample != nil && !hadPendingReset
        return try store.session(id: active.id)
    }

    /// Explicitly starts a fresh session (used by the “开始新会话” button after an end).
    /// Counters may continue from the previous session on the device; the new session
    /// simply keeps recording what the device reports from here on.
    @discardableResult
    public func startNewSession(at date: Date = Date()) throws -> RowingSession {
        suppressAutoStart = false
        awaitingFreshAfterReconnect = false
        resetPending = false
        pendingResetAt = nil
        lastStoredSample = nil
        lastStoredAt = nil
        seenCounters = []
        let session = try store.createSession(startedAt: date, deviceName: deviceName)
        activeSession = session
        phase = .resting
        return session
    }

    // MARK: - Helpers

    private func finishActiveSession(_ active: RowingSession, at date: Date) throws {
        try store.finishSession(id: active.id, at: date)
    }

    private func startIfMoving(
        _ sample: RowerSample,
        at date: Date,
        previousSessionID: UUID
    ) throws -> IngestOutcome {
        precondition(sample.isMoving, "startIfMoving is only called for a moving frame")
        let session = try store.createSession(startedAt: date, deviceName: deviceName)
        activeSession = session
        phase = .rowing
        _ = try store.append(sample: sample, to: session.id, recordedAt: date, elapsedS: 0)
        lastStoredSample = sample
        lastStoredAt = date
        seenCounters = [CounterFingerprint(sample)]
        activeSession = try store.session(id: session.id) ?? session
        return .restarted(previousSessionID: previousSessionID, newSessionID: session.id)
    }

    /// True when any device-side cumulative counter decreased.
    private func isCounterRegression(_ sample: RowerSample) -> Bool {
        guard let last = lastStoredSample else { return false }
        return sample.durationS < last.durationS
            || sample.distanceM < last.distanceM
            || sample.strokes < last.strokes
            || sample.kcal < last.kcal
    }
}

public extension RowingRecorder {
    /// Routes a shared BLE client state transition into the recorder lifecycle.
    ///
    /// Both iOS and watchOS must call this from `RowerBLEClient.onState` so a
    /// disconnect stops ingest and a reconnect re-arms replay filtering.
    func applyConnectionTransition(from previous: RowerConnectionState, to current: RowerConnectionState) {
        switch current {
        case .connected:
            if previous != .connected { reconnected() }
        case .reconnecting, .disconnected:
            if previous == .connected || previous == .reconnecting { disconnected() }
        case .scanning, .connecting:
            break
        }
    }
}

private struct CounterFingerprint: Hashable {
    let durationS: Int
    let distanceM: Int
    let strokes: Int
    let kcal: Int

    init(_ sample: RowerSample) {
        durationS = sample.durationS
        distanceM = sample.distanceM
        strokes = sample.strokes
        kcal = sample.kcal
    }
}
