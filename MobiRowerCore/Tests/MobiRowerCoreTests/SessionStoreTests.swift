import XCTest
import SQLite3
@testable import MobiRowerCore

final class SessionStoreTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("MobiRowerCoreTests-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    private func makeStore() throws -> SessionStore {
        try SessionStore(url: tempDir.appendingPathComponent("rowing.sqlite"))
    }

    func testCreateAppendAndReadRoundTrip() throws {
        let store = try makeStore()
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let session = try store.createSession(startedAt: t0, deviceName: "小莫划船机")
        XCTAssertEqual(session.id.uuidString.count, 36)
        XCTAssertTrue(session.isActive)

        let s1 = Fixtures.samples[0]
        let s2 = Fixtures.samples[1]
        let r1 = try store.append(sample: s1, to: session.id, recordedAt: t0, elapsedS: 0)
        let r2 = try store.append(sample: s2, to: session.id, recordedAt: t0.addingTimeInterval(1), elapsedS: 1)
        XCTAssertLessThan(r1.id, r2.id)

        let fetched = try store.session(id: session.id)!
        XCTAssertEqual(fetched.sampleCount, 2)
        XCTAssertEqual(fetched.durationS, 50)
        XCTAssertEqual(fetched.distanceM, 87)
        XCTAssertEqual(fetched.strokes, 24)
        XCTAssertEqual(fetched.kcal, 4)
        XCTAssertEqual(fetched.avgCadenceSpm, 32.0, accuracy: 0.0001)
        XCTAssertEqual(fetched.peakCadenceSpm, 36.0, accuracy: 0.0001)
        XCTAssertEqual(fetched.avgPowerW, 17.5, accuracy: 0.0001)
        XCTAssertEqual(fetched.peakPowerW, 21)
        XCTAssertEqual(fetched.deviceName, "小莫划船机")
        XCTAssertEqual(fetched.startedAt.timeIntervalSince1970, t0.timeIntervalSince1970, accuracy: 0.001)

        let rows = try store.samples(for: session.id)
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows[0].sample, s1)
        XCTAssertEqual(rows[1].sample, s2)
        XCTAssertEqual(rows[0].recordedAt.timeIntervalSince1970, t0.timeIntervalSince1970, accuracy: 0.001)
        XCTAssertEqual(rows[1].elapsedS, 1, accuracy: 0.0001)

        XCTAssertTrue(try store.finishSession(id: session.id, at: t0.addingTimeInterval(5)))
        XCTAssertFalse(try store.finishSession(id: UUID(), at: t0))
        let ended = try store.session(id: session.id)!
        XCTAssertFalse(ended.isActive)
        XCTAssertEqual(ended.endedAt!.timeIntervalSince1970, t0.addingTimeInterval(5).timeIntervalSince1970, accuracy: 0.001)
    }

    func testSummaryIsRecalculatedFromAllSamples() throws {
        let store = try makeStore()
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let session = try store.createSession(startedAt: t0, deviceName: "MRH")
        for (i, sample) in Fixtures.samples.enumerated() {
            try store.append(sample: sample, to: session.id, recordedAt: t0.addingTimeInterval(Double(i)), elapsedS: Double(i))
        }
        let fetched = try store.session(id: session.id)!
        XCTAssertEqual(fetched.sampleCount, 4)
        XCTAssertEqual(fetched.durationS, 71)
        XCTAssertEqual(fetched.distanceM, 122)
        XCTAssertEqual(fetched.strokes, 30)
        XCTAssertEqual(fetched.kcal, 6)
        XCTAssertEqual(fetched.avgCadenceSpm, 23.5, accuracy: 0.0001)
        XCTAssertEqual(fetched.peakCadenceSpm, 36.0, accuracy: 0.0001)
        XCTAssertEqual(fetched.avgPowerW, 12.25, accuracy: 0.0001)
        XCTAssertEqual(fetched.peakPowerW, 21)
    }

    func testSessionsSortNewestFirstAndPersistAcrossReopen() throws {
        let url = tempDir.appendingPathComponent("rowing.sqlite")
        let old = UUID()
        let new = UUID()
        do {
            let store = try SessionStore(url: url)
            try store.createSession(id: old, startedAt: Date(timeIntervalSince1970: 1_000), deviceName: "a")
            try store.createSession(id: new, startedAt: Date(timeIntervalSince1970: 2_000), deviceName: "b")
            try store.append(sample: Fixtures.samples[0], to: old, recordedAt: Date(timeIntervalSince1970: 1_001), elapsedS: 0)
        }
        let reopened = try SessionStore(url: url)
        let sessions = try reopened.allSessions()
        XCTAssertEqual(sessions.map(\.id), [new, old])
        XCTAssertEqual(try reopened.samples(for: old).count, 1)
        XCTAssertEqual(try reopened.samples(for: new).count, 0)
    }

    func testCloseUnfinishedSessionsUsesLastSampleTime() throws {
        let store = try makeStore()
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let session = try store.createSession(startedAt: t0, deviceName: "MRH")
        try store.append(sample: Fixtures.samples[0], to: session.id, recordedAt: t0.addingTimeInterval(7), elapsedS: 7)
        let changed = try store.closeUnfinishedSessions()
        XCTAssertEqual(changed, 1)
        let closed = try store.session(id: session.id)!
        XCTAssertEqual(closed.endedAt!.timeIntervalSince1970, t0.addingTimeInterval(7).timeIntervalSince1970, accuracy: 0.001)
        XCTAssertEqual(try store.closeUnfinishedSessions(), 0)
    }

    func testDeleteSessionCascadesSamples() throws {
        let store = try makeStore()
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let session = try store.createSession(startedAt: t0, deviceName: "MRH")
        try store.append(sample: Fixtures.samples[0], to: session.id, recordedAt: t0, elapsedS: 0)
        XCTAssertTrue(try store.deleteSession(id: session.id))
        XCTAssertTrue(try store.allSessions().isEmpty)
        XCTAssertTrue(try store.samples(for: session.id).isEmpty)
        XCTAssertFalse(try store.deleteSession(id: session.id))
    }

    func testAppendToUnknownSessionThrowsNotFound() throws {
        let store = try makeStore()
        XCTAssertThrowsError(try store.append(sample: Fixtures.samples[0], to: UUID(), recordedAt: Date(), elapsedS: 0)) { error in
            XCTAssertEqual(error as? SessionStoreError, .notFound)
        }
    }

    func testFailedSummaryUpdateRollsBackSampleInsert() throws {
        let url = tempDir.appendingPathComponent("rowing.sqlite")
        let store = try SessionStore(url: url)
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let session = try store.createSession(startedAt: t0, deviceName: "MRH")

        // A separate connection injects a failure into the summary UPDATE that follows INSERT.
        var raw: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &raw), SQLITE_OK)
        defer { sqlite3_close(raw) }
        let trigger = "CREATE TRIGGER block_summary BEFORE UPDATE ON sessions BEGIN SELECT RAISE(ABORT, 'blocked'); END;"
        XCTAssertEqual(sqlite3_exec(raw, trigger, nil, nil, nil), SQLITE_OK)

        XCTAssertThrowsError(try store.append(sample: Fixtures.samples[0], to: session.id,
                                                 recordedAt: t0, elapsedS: 0))
        XCTAssertEqual(try store.samples(for: session.id).count, 0)
        XCTAssertEqual(try store.session(id: session.id)?.sampleCount, 0)
    }
}
