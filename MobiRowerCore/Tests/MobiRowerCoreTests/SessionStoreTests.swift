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
        // Baseline is the first stored sample; totals are deltas from it.
        XCTAssertEqual(fetched.baselineDurationS, 38)
        XCTAssertEqual(fetched.baselineDistanceM, 64)
        XCTAssertEqual(fetched.baselineStrokes, 18)
        XCTAssertEqual(fetched.baselineKcal, 3)
        XCTAssertEqual(fetched.durationS, 12)
        XCTAssertEqual(fetched.distanceM, 23)
        XCTAssertEqual(fetched.strokes, 6)
        XCTAssertEqual(fetched.kcal, 1)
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
        XCTAssertEqual(fetched.baselineDurationS, 38)
        XCTAssertEqual(fetched.baselineDistanceM, 64)
        XCTAssertEqual(fetched.baselineStrokes, 18)
        XCTAssertEqual(fetched.baselineKcal, 3)
        XCTAssertEqual(fetched.durationS, 33)
        XCTAssertEqual(fetched.distanceM, 58)
        XCTAssertEqual(fetched.strokes, 12)
        XCTAssertEqual(fetched.kcal, 3)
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

    func testMigratesLegacyV2DatabaseToSchemaV3() throws {
        let url = tempDir.appendingPathComponent("legacy.sqlite")
        let legacyID = UUID()
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)

        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        var raw: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &raw), SQLITE_OK)
        let legacySQL = """
        CREATE TABLE sessions (
            id TEXT PRIMARY KEY NOT NULL,
            started_at REAL NOT NULL,
            ended_at REAL,
            device_name TEXT NOT NULL,
            duration_s INTEGER NOT NULL DEFAULT 0,
            distance_m INTEGER NOT NULL DEFAULT 0,
            strokes INTEGER NOT NULL DEFAULT 0,
            kcal INTEGER NOT NULL DEFAULT 0,
            sample_count INTEGER NOT NULL DEFAULT 0,
            avg_cadence_spm REAL NOT NULL DEFAULT 0,
            peak_cadence_spm REAL NOT NULL DEFAULT 0,
            avg_power_w REAL NOT NULL DEFAULT 0,
            peak_power_w INTEGER NOT NULL DEFAULT 0
        );
        CREATE TABLE samples (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            session_id TEXT NOT NULL REFERENCES sessions(id) ON DELETE CASCADE,
            recorded_at REAL NOT NULL,
            elapsed_s REAL NOT NULL,
            cadence_spm REAL NOT NULL,
            strokes INTEGER NOT NULL,
            distance_m INTEGER NOT NULL,
            pace_s_per_500m INTEGER NOT NULL,
            speed_mps REAL NOT NULL,
            power_w INTEGER NOT NULL,
            kcal INTEGER NOT NULL,
            duration_s INTEGER NOT NULL,
            heart_rate_bpm INTEGER
        );
        CREATE TABLE health_exports (
            session_id TEXT PRIMARY KEY NOT NULL REFERENCES sessions(id) ON DELETE CASCADE,
            workout_uuid TEXT NOT NULL,
            exported_at REAL NOT NULL
        );
        PRAGMA user_version = 2;
        INSERT INTO sessions (id, started_at, ended_at, device_name, duration_s, distance_m, strokes, kcal,
                              sample_count, avg_cadence_spm, peak_cadence_spm, avg_power_w, peak_power_w)
        VALUES ('\(legacyID.uuidString)', 1800000000, 1800000002, 'MRH', 50, 87, 24, 4, 2, 32, 36, 17.5, 21);
        INSERT INTO samples (session_id, recorded_at, elapsed_s, cadence_spm, strokes, distance_m,
                             pace_s_per_500m, speed_mps, power_w, kcal, duration_s, heart_rate_bpm)
        VALUES ('\(legacyID.uuidString)', 1800000000, 0, 28, 18, 64, 290, 1.72, 14, 3, 38, NULL),
               ('\(legacyID.uuidString)', 1800000001, 1, 36, 24, 87, 251, 1.99, 21, 4, 50, NULL);
        """
        XCTAssertEqual(sqlite3_exec(raw, legacySQL, nil, nil, nil), SQLITE_OK)
        sqlite3_close(raw)

        let store = try SessionStore(url: url)
        let migrated = try XCTUnwrap(store.session(id: legacyID))
        XCTAssertEqual(migrated.baselineDurationS, 0)
        XCTAssertEqual(migrated.baselineDistanceM, 0)
        XCTAssertEqual(migrated.baselineStrokes, 0)
        XCTAssertEqual(migrated.baselineKcal, 0)
        // Legacy totals stay intact.
        XCTAssertEqual(migrated.durationS, 50)
        XCTAssertEqual(migrated.distanceM, 87)
        XCTAssertEqual(migrated.strokes, 24)
        XCTAssertEqual(migrated.kcal, 4)

        // New samples keep extending the legacy totals (zero baseline).
        try store.append(sample: Fixtures.samples[3], to: legacyID,
                         recordedAt: t0.addingTimeInterval(2), elapsedS: 2)
        let extended = try XCTUnwrap(store.session(id: legacyID))
        XCTAssertEqual(extended.durationS, 71)
        XCTAssertEqual(extended.distanceM, 122)
        XCTAssertEqual(extended.strokes, 30)
        XCTAssertEqual(extended.kcal, 6)

        var check: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &check), SQLITE_OK)
        defer { sqlite3_close(check) }
        var statement: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(check, "PRAGMA user_version", -1, &statement, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_step(statement), SQLITE_ROW)
        XCTAssertEqual(sqlite3_column_int(statement, 0), 3)
        sqlite3_finalize(statement)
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
