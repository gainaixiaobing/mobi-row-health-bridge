import XCTest
@testable import MobiRowerCore

final class RowingRecorderTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("MobiRowerRecorderTests-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    private func makeRecorder() throws -> (SessionStore, RowingRecorder) {
        let store = try SessionStore(url: tempDir.appendingPathComponent("rowing.sqlite"))
        return (store, RowingRecorder(store: store))
    }

    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func testStationaryBeforeStartIsIgnored() throws {
        let (store, recorder) = try makeRecorder()
        let outcome = try recorder.ingest(Fixtures.samples[3], at: t0)
        XCTAssertEqual(outcome, .ignored)
        XCTAssertTrue(try store.allSessions().isEmpty)
        XCTAssertEqual(recorder.phase, .idle)
    }

    func testFirstMovingSampleAutoStartsSession() throws {
        let (store, recorder) = try makeRecorder()
        let outcome = try recorder.ingest(Fixtures.samples[0], at: t0)
        guard case .started(let id) = outcome else { return XCTFail("expected started, got \(outcome)") }
        XCTAssertEqual(recorder.activeSession?.id, id)
        XCTAssertEqual(recorder.phase, .rowing)
        XCTAssertEqual(try store.session(id: id)?.sampleCount, 1)
        // The first sample is the attach baseline, so the session starts at zero delta.
        let started = try XCTUnwrap(store.session(id: id))
        XCTAssertEqual(started.baselineDurationS, 38)
        XCTAssertEqual(started.baselineDistanceM, 64)
        XCTAssertEqual(started.baselineStrokes, 18)
        XCTAssertEqual(started.baselineKcal, 3)
        XCTAssertEqual(started.durationS, 0)
    }

    func testEverySampleIsStoredIncludingRestAndRestDoesNotEndSession() throws {
        let (store, recorder) = try makeRecorder()
        _ = try recorder.ingest(Fixtures.samples[0], at: t0)
        let id = recorder.activeSession!.id
        _ = try recorder.ingest(Fixtures.samples[1], at: t0.addingTimeInterval(1))
        let rest = try recorder.ingest(Fixtures.samples[3], at: t0.addingTimeInterval(2))
        guard case .appended = rest else { return XCTFail("rest frame must be appended") }
        XCTAssertEqual(recorder.phase, .resting)
        XCTAssertEqual(recorder.activeSession?.id, id)
        XCTAssertEqual(try store.samples(for: id).count, 3)
        XCTAssertEqual(try store.session(id: id)?.durationS, 33)
        XCTAssertEqual(try store.session(id: id)?.sampleCount, 3)
        XCTAssertEqual(try store.samples(for: id).last?.elapsedS, 2)
    }

    func testDisconnectKeepsSessionAndReconnectSkipsReplayThenContinues() throws {
        let (store, recorder) = try makeRecorder()
        _ = try recorder.ingest(Fixtures.samples[0], at: t0)
        _ = try recorder.ingest(Fixtures.samples[1], at: t0.addingTimeInterval(1))
        let id = recorder.activeSession!.id

        recorder.disconnected()
        XCTAssertEqual(recorder.phase, .disconnected)
        XCTAssertEqual(recorder.activeSession?.id, id)
        XCTAssertEqual(try store.session(id: id)?.isActive, true)

        // A frame arriving while disconnected must be dropped.
        let whileDown = try recorder.ingest(Fixtures.samples[2], at: t0.addingTimeInterval(2))
        XCTAssertEqual(whileDown, .ignored)
        XCTAssertEqual(try store.samples(for: id).count, 2)

        recorder.reconnected()
        let replay = try recorder.ingest(Fixtures.samples[1], at: t0.addingTimeInterval(30))
        XCTAssertEqual(replay, .skippedReplay)
        XCTAssertEqual(try store.samples(for: id).count, 2)
        let replayAgain = try recorder.ingest(Fixtures.samples[1], at: t0.addingTimeInterval(31))
        XCTAssertEqual(replayAgain, .skippedReplay)
        XCTAssertEqual(try store.samples(for: id).count, 2)

        let fresh = try recorder.ingest(Fixtures.samples[2], at: t0.addingTimeInterval(32))
        guard case .appended = fresh else { return XCTFail("fresh sample should append") }
        XCTAssertEqual(recorder.activeSession?.id, id)
        XCTAssertEqual(try store.samples(for: id).count, 3)
        XCTAssertEqual(recorder.phase, .rowing)
        let again = try recorder.ingest(Fixtures.samples[3], at: t0.addingTimeInterval(33))
        guard case .appended = again else { return XCTFail("after the first fresh frame, rest frames append as normal") }
        XCTAssertEqual(try store.samples(for: id).count, 4)
    }

    func testReconnectWithCounterResetClosesOldAndStartsNew() throws {
        let (store, recorder) = try makeRecorder()
        _ = try recorder.ingest(Fixtures.samples[0], at: t0)
        _ = try recorder.ingest(Fixtures.samples[1], at: t0.addingTimeInterval(1))
        let oldID = recorder.activeSession!.id
        recorder.disconnected()
        recorder.reconnected()
        let oldEnd = t0.addingTimeInterval(1)
        let outcome = try recorder.ingest(Fixtures.tinyMoving(duration: 1), at: t0.addingTimeInterval(60))
        guard case .restarted(let previous, let newID) = outcome else { return XCTFail("got \(outcome)") }
        XCTAssertEqual(previous, oldID)
        XCTAssertNotEqual(newID, oldID)
        let sessions = try store.allSessions()
        XCTAssertEqual(sessions.count, 2)
        let old = try store.session(id: oldID)!
        XCTAssertEqual(old.endedAt!, oldEnd)
        XCTAssertEqual(try store.samples(for: oldID).count, 2)
        XCTAssertEqual(recorder.activeSession?.id, newID)
        XCTAssertEqual(try store.samples(for: newID).count, 1)
        XCTAssertEqual(try store.session(id: newID)?.durationS, 0)
    }

    func testForwardedDisconnectAndReconnectArmReplayFiltering() throws {
        let (store, recorder) = try makeRecorder()
        _ = try recorder.ingest(Fixtures.samples[0], at: t0)
        _ = try recorder.ingest(Fixtures.samples[1], at: t0.addingTimeInterval(1))
        let id = recorder.activeSession!.id

        // watchOS must forward BLE state changes into the recorder; without this
        // a frame during the drop would append and replayed frames would look fresh.
        recorder.applyConnectionTransition(from: .connected, to: .reconnecting)
        XCTAssertEqual(recorder.phase, .disconnected)
        let whileDown = try recorder.ingest(Fixtures.samples[2], at: t0.addingTimeInterval(2))
        XCTAssertEqual(whileDown, .ignored)
        XCTAssertEqual(try store.samples(for: id).count, 2)

        recorder.applyConnectionTransition(from: .reconnecting, to: .connected)
        let replay = try recorder.ingest(Fixtures.samples[1], at: t0.addingTimeInterval(30))
        XCTAssertEqual(replay, .skippedReplay)
        XCTAssertEqual(try store.samples(for: id).count, 2)

        let fresh = try recorder.ingest(Fixtures.samples[2], at: t0.addingTimeInterval(31))
        guard case .appended = fresh else { return XCTFail("expected appended, got \(fresh)") }
        XCTAssertEqual(recorder.activeSession?.id, id)
        XCTAssertEqual(recorder.phase, .rowing)
        XCTAssertEqual(try store.samples(for: id).count, 3)
    }

    func testConnectionTransitionIgnoresNonLinkStates() throws {
        let (store, recorder) = try makeRecorder()
        recorder.applyConnectionTransition(from: .disconnected, to: .scanning)
        recorder.applyConnectionTransition(from: .scanning, to: .connecting)
        recorder.applyConnectionTransition(from: .connecting, to: .connected)
        XCTAssertEqual(recorder.phase, .idle)
        XCTAssertTrue(try store.allSessions().isEmpty)

        recorder.applyConnectionTransition(from: .connected, to: .scanning)
        XCTAssertEqual(recorder.phase, .idle)
    }

    func testResetZeroFrameDoesNotEndSessionUntilMovementReturns() throws {
        let (store, recorder) = try makeRecorder()
        _ = try recorder.ingest(Fixtures.samples[0], at: t0)
        let oldID = recorder.activeSession!.id
        recorder.disconnected()
        recorder.reconnected()
        let resetRest = RowerSample(cadenceSpm: 0, strokes: 0, distanceM: 0, paceSecPer500m: 0,
                                    speedMps: 0, powerW: 0, kcal: 0, durationS: 0)
        // Counter reset with no movement: a rest frame must NOT end the session.
        let outcome = try recorder.ingest(resetRest, at: t0.addingTimeInterval(60))
        guard case .appended = outcome else { return XCTFail("expected appended, got \(outcome)") }
        XCTAssertEqual(recorder.activeSession?.id, oldID)
        XCTAssertEqual(recorder.phase, .resting)
        XCTAssertTrue(try store.session(id: oldID)!.isActive)
        // More zero/rest frames are still appended to the same session.
        let again = try recorder.ingest(resetRest, at: t0.addingTimeInterval(61))
        guard case .appended = again else { return XCTFail("expected appended, got \(again)") }
        XCTAssertEqual(recorder.activeSession?.id, oldID)
        // The first new pull closes the old epoch and starts a new session.
        let started = try recorder.ingest(Fixtures.tinyMoving(), at: t0.addingTimeInterval(62))
        guard case .restarted(let previous, let newID) = started else { return XCTFail("expected restarted, got \(started)") }
        XCTAssertEqual(previous, oldID)
        XCTAssertNotEqual(newID, oldID)
        let old = try store.session(id: oldID)!
        XCTAssertFalse(old.isActive)
        XCTAssertEqual(old.endedAt!, t0)
        XCTAssertEqual(try store.samples(for: oldID).count, 3)
        XCTAssertEqual(try store.allSessions().count, 2)
        XCTAssertEqual(recorder.activeSession?.id, newID)
    }

    func testManualEndSuppressesAutoStartUntilResetOrExplicitStart() throws {
        let (store, recorder) = try makeRecorder()
        _ = try recorder.ingest(Fixtures.samples[0], at: t0)
        _ = try recorder.ingest(Fixtures.samples[1], at: t0.addingTimeInterval(1))
        let oldID = recorder.activeSession!.id
        let ended = try recorder.endSession(at: t0.addingTimeInterval(2))!
        XCTAssertEqual(ended.id, oldID)
        XCTAssertEqual(ended.endedAt, t0.addingTimeInterval(2))
        XCTAssertNil(recorder.activeSession)
        XCTAssertEqual(recorder.phase, .idle)
        XCTAssertTrue(recorder.isWaitingForResetAfterEnd)

        let suppressed = try recorder.ingest(Fixtures.samples[2], at: t0.addingTimeInterval(3))
        XCTAssertEqual(suppressed, .suppressedAfterEnd)
        XCTAssertEqual(try store.allSessions().count, 1)
        XCTAssertEqual(try store.samples(for: oldID).count, 2)

        // A counter reset releasing the suppression also starts a new session on the moving frame.
        let fresh = try recorder.ingest(Fixtures.tinyMoving(), at: t0.addingTimeInterval(4))
        guard case .started(let newID) = fresh else { return XCTFail("expected started, got \(fresh)") }
        XCTAssertNotEqual(newID, oldID)
        XCTAssertEqual(try store.allSessions().count, 2)
    }

    func testExplicitStartNewSessionClearsSuppression() throws {
        let (store, recorder) = try makeRecorder()
        _ = try recorder.ingest(Fixtures.samples[0], at: t0)
        _ = try recorder.endSession(at: t0.addingTimeInterval(1))
        XCTAssertTrue(recorder.isWaitingForResetAfterEnd)
        let new = try recorder.startNewSession(at: t0.addingTimeInterval(2))
        XCTAssertFalse(recorder.isWaitingForResetAfterEnd)
        XCTAssertEqual(recorder.activeSession?.id, new.id)
        XCTAssertEqual(recorder.phase, .resting)
        let appended = try recorder.ingest(Fixtures.samples[1], at: t0.addingTimeInterval(3))
        guard case .appended = appended else { return XCTFail("new session should accept samples") }
        XCTAssertEqual(try store.samples(for: new.id).count, 1)
    }

    func testCloseUnfinishedSessionsAfterCrash() throws {
        let store = try SessionStore(url: tempDir.appendingPathComponent("rowing.sqlite"))
        do {
            let recorder = RowingRecorder(store: store)
            _ = try recorder.ingest(Fixtures.samples[0], at: t0)
        }
        XCTAssertEqual(try store.allSessions().filter { $0.isActive }.count, 1)
        _ = try store.closeUnfinishedSessions()
        XCTAssertTrue(try store.allSessions().allSatisfy { !$0.isActive })
    }

    func testReconnectReplayOfAnOlderSeenFrameDoesNotStartNewSession() throws {
        let (store, recorder) = try makeRecorder()
        _ = try recorder.ingest(Fixtures.samples[0], at: t0)
        _ = try recorder.ingest(Fixtures.samples[1], at: t0.addingTimeInterval(1))
        _ = try recorder.ingest(Fixtures.samples[2], at: t0.addingTimeInterval(2))
        let id = recorder.activeSession!.id
        recorder.disconnected()
        recorder.reconnected()
        // Replaying an OLDER seen frame (not the last one) must not look like a counter reset.
        let outcome = try recorder.ingest(Fixtures.samples[1], at: t0.addingTimeInterval(30))
        XCTAssertEqual(outcome, .skippedReplay)
        XCTAssertEqual(recorder.activeSession?.id, id)
        XCTAssertEqual(try store.allSessions().count, 1)
        XCTAssertEqual(try store.samples(for: id).count, 3)
        // A genuinely new frame still continues the same session.
        let fresh = try recorder.ingest(Fixtures.samples[3], at: t0.addingTimeInterval(31))
        guard case .appended = fresh else { return XCTFail("expected appended, got \(fresh)") }
        XCTAssertEqual(try store.samples(for: id).count, 4)
    }
}
