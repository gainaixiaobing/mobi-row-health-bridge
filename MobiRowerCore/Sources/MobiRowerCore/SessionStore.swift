import Foundation
import SQLite3

public enum SessionStoreError: Error, LocalizedError, Equatable {
    case cannotOpen(String)
    case sqlite(String)
    case notFound

    public var errorDescription: String? {
        switch self {
        case .cannotOpen(let message): return "无法打开本地数据库：\(message)"
        case .sqlite(let message): return "本地数据库错误：\(message)"
        case .notFound: return "找不到这条划船记录"
        }
    }
}

/// SQLite-backed local store: one `sessions` summary row per workout and one
/// `samples` row per 1 Hz notification. The database never leaves the device.
public final class SessionStore {
    private var db: OpaquePointer?
    public let url: URL

    /// Default store location: Application Support/MobiRowHealthBridge/rowing.sqlite.
    public static func defaultURL() throws -> URL {
        let support = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        return support
            .appendingPathComponent("MobiRowHealthBridge", isDirectory: true)
            .appendingPathComponent("rowing.sqlite", isDirectory: false)
    }

    public init(url: URL) throws {
        self.url = url
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let code = sqlite3_open_v2(url.path, &handle, flags, nil)
        guard code == SQLITE_OK, let handle else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "sqlite3_open_v2 失败（\(code)）"
            if let handle { sqlite3_close(handle) }
            throw SessionStoreError.cannotOpen(message)
        }
        db = handle
        sqlite3_busy_timeout(handle, 1000)

        do {
            try execute("PRAGMA foreign_keys = ON")
            try migrate()
        } catch {
            sqlite3_close(handle)
            db = nil
            throw error
        }
    }

    deinit {
        if let db { sqlite3_close(db) }
    }

    // MARK: - Schema

    private func migrate() throws {
        try execute("""
        CREATE TABLE IF NOT EXISTS sessions (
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
            peak_power_w INTEGER NOT NULL DEFAULT 0,
            baseline_duration_s INTEGER NOT NULL DEFAULT 0,
            baseline_distance_m INTEGER NOT NULL DEFAULT 0,
            baseline_strokes INTEGER NOT NULL DEFAULT 0,
            baseline_kcal INTEGER NOT NULL DEFAULT 0
        )
        """)
        try execute("""
        CREATE TABLE IF NOT EXISTS samples (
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
        )
        """)
        try execute("CREATE INDEX IF NOT EXISTS idx_samples_session ON samples(session_id, recorded_at)")
        try execute("""
        CREATE TABLE IF NOT EXISTS health_exports (
            session_id TEXT PRIMARY KEY NOT NULL REFERENCES sessions(id) ON DELETE CASCADE,
            workout_uuid TEXT NOT NULL,
            exported_at REAL NOT NULL
        )
        """)
        // v3: add attach-baseline columns to databases created by older builds.
        // Existing rows default to a zero baseline, so their stored totals remain valid.
        try addMissingBaselineColumns()
        try execute("PRAGMA user_version = 3")
    }

    private func addMissingBaselineColumns() throws {
        var existing: Set<String> = []
        do {
            let statement = try prepare("PRAGMA table_info(sessions)")
            defer { sqlite3_finalize(statement) }
            while sqlite3_step(statement) == SQLITE_ROW {
                if let nameText = sqlite3_column_text(statement, 1) {
                    existing.insert(String(cString: nameText))
                }
            }
        }
        let columns: [(name: String, definition: String)] = [
            ("baseline_duration_s", "INTEGER NOT NULL DEFAULT 0"),
            ("baseline_distance_m", "INTEGER NOT NULL DEFAULT 0"),
            ("baseline_strokes", "INTEGER NOT NULL DEFAULT 0"),
            ("baseline_kcal", "INTEGER NOT NULL DEFAULT 0"),
        ]
        for column in columns where !existing.contains(column.name) {
            try execute("ALTER TABLE sessions ADD COLUMN \(column.name) \(column.definition)")
        }
    }

    // MARK: - Commands

    @discardableResult
    public func createSession(
        id: UUID = UUID(),
        startedAt: Date,
        deviceName: String
    ) throws -> RowingSession {
        let sql = "INSERT INTO sessions (id, started_at, device_name) VALUES (?, ?, ?)"
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }
        bindText(statement, 1, id.uuidString)
        sqlite3_bind_double(statement, 2, startedAt.timeIntervalSince1970)
        bindText(statement, 3, deviceName)
        try stepDone(statement)

        return RowingSession(id: id, startedAt: startedAt, deviceName: deviceName)
    }

    /// Appends one sample and refreshes the session summary from stored rows.
    @discardableResult
    public func append(
        sample: RowerSample,
        to sessionID: UUID,
        recordedAt: Date,
        elapsedS: Double
    ) throws -> StoredRowingSample {
        guard try session(id: sessionID) != nil else { throw SessionStoreError.notFound }

        return try inTransaction {
            // The first stored sample defines the session's attach baseline:
            // session deltas are measured from the device counters at this point.
            try seedBaselineIfEmpty(sessionID: sessionID, sample: sample)

            let sql = """
            INSERT INTO samples (
                session_id, recorded_at, elapsed_s, cadence_spm, strokes, distance_m,
                pace_s_per_500m, speed_mps, power_w, kcal, duration_s, heart_rate_bpm
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """
            let statement = try prepare(sql)
            defer { sqlite3_finalize(statement) }
            bindText(statement, 1, sessionID.uuidString)
            sqlite3_bind_double(statement, 2, recordedAt.timeIntervalSince1970)
            sqlite3_bind_double(statement, 3, elapsedS)
            sqlite3_bind_double(statement, 4, sample.cadenceSpm)
            sqlite3_bind_int64(statement, 5, Int64(sample.strokes))
            sqlite3_bind_int64(statement, 6, Int64(sample.distanceM))
            sqlite3_bind_int64(statement, 7, Int64(sample.paceSecPer500m))
            sqlite3_bind_double(statement, 8, sample.speedMps)
            sqlite3_bind_int64(statement, 9, Int64(sample.powerW))
            sqlite3_bind_int64(statement, 10, Int64(sample.kcal))
            sqlite3_bind_int64(statement, 11, Int64(sample.durationS))
            if let heartRate = sample.heartRateBpm {
                sqlite3_bind_int64(statement, 12, Int64(heartRate))
            } else {
                sqlite3_bind_null(statement, 12)
            }
            try stepDone(statement)
            let rowID = sqlite3_last_insert_rowid(db)

            // Same transaction as the INSERT: a crash cannot leave a sample whose
            // session summary was never refreshed.
            try refreshSummary(sessionID: sessionID)

            return StoredRowingSample(
                id: rowID,
                sessionID: sessionID,
                recordedAt: recordedAt,
                elapsedS: elapsedS,
                sample: sample
            )
        }
    }

    /// Marks a session finished. Returns false when the id does not exist.
    @discardableResult
    public func finishSession(id: UUID, at endedAt: Date) throws -> Bool {
        let statement = try prepare("UPDATE sessions SET ended_at = ? WHERE id = ?")
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_double(statement, 1, endedAt.timeIntervalSince1970)
        bindText(statement, 2, id.uuidString)
        try stepDone(statement)
        return sqlite3_changes(db) > 0
    }

    /// Closes sessions left open by an app crash / force quit, using the last
    /// sample's time (or start time when there are no samples) as the end time.
    @discardableResult
    public func closeUnfinishedSessions() throws -> Int {
        let sql = """
        UPDATE sessions SET ended_at = COALESCE(
            (SELECT MAX(recorded_at) FROM samples WHERE session_id = sessions.id),
            started_at
        ) WHERE ended_at IS NULL
        """
        let changed = try inTransaction {
            try execute(sql)
            return Int(sqlite3_changes(db))
        }
        // Repair summaries too, in case an older build crashed between its two writes.
        for session in try allSessions() {
            try refreshSummary(sessionID: session.id)
        }
        return changed
    }

    @discardableResult
    public func deleteSession(id: UUID) throws -> Bool {
        let statement = try prepare("DELETE FROM sessions WHERE id = ?")
        defer { sqlite3_finalize(statement) }
        bindText(statement, 1, id.uuidString)
        try stepDone(statement)
        return sqlite3_changes(db) > 0
    }

    /// Sets the baseline columns from the first sample of a session. No-op once
    /// the session already has at least one stored sample.
    private func seedBaselineIfEmpty(sessionID: UUID, sample: RowerSample) throws {
        let sql = """
        UPDATE sessions SET
            baseline_duration_s = ?1,
            baseline_distance_m = ?2,
            baseline_strokes = ?3,
            baseline_kcal = ?4
        WHERE id = ?5 AND NOT EXISTS (SELECT 1 FROM samples WHERE session_id = ?5)
        """
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int64(statement, 1, Int64(sample.durationS))
        sqlite3_bind_int64(statement, 2, Int64(sample.distanceM))
        sqlite3_bind_int64(statement, 3, Int64(sample.strokes))
        sqlite3_bind_int64(statement, 4, Int64(sample.kcal))
        bindText(statement, 5, sessionID.uuidString)
        try stepDone(statement)
    }

    private func refreshSummary(sessionID: UUID) throws {
        let sql = """
        UPDATE sessions SET
            sample_count = (SELECT COUNT(*) FROM samples WHERE session_id = ?1),
            duration_s = MAX(0, (SELECT COALESCE(MAX(duration_s), 0) FROM samples WHERE session_id = ?1) - baseline_duration_s),
            distance_m = MAX(0, (SELECT COALESCE(MAX(distance_m), 0) FROM samples WHERE session_id = ?1) - baseline_distance_m),
            strokes = MAX(0, (SELECT COALESCE(MAX(strokes), 0) FROM samples WHERE session_id = ?1) - baseline_strokes),
            kcal = MAX(0, (SELECT COALESCE(MAX(kcal), 0) FROM samples WHERE session_id = ?1) - baseline_kcal),
            avg_cadence_spm = (SELECT COALESCE(AVG(cadence_spm), 0) FROM samples WHERE session_id = ?1),
            peak_cadence_spm = (SELECT COALESCE(MAX(cadence_spm), 0) FROM samples WHERE session_id = ?1),
            avg_power_w = (SELECT COALESCE(AVG(power_w), 0) FROM samples WHERE session_id = ?1),
            peak_power_w = (SELECT COALESCE(MAX(power_w), 0) FROM samples WHERE session_id = ?1)
        WHERE id = ?1
        """
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }
        bindText(statement, 1, sessionID.uuidString)
        try stepDone(statement)
    }

    // MARK: - Queries

    public func allSessions() throws -> [RowingSession] {
        let sql = """
        SELECT id, started_at, ended_at, device_name, duration_s, distance_m, strokes, kcal,
               sample_count, avg_cadence_spm, peak_cadence_spm, avg_power_w, peak_power_w,
               baseline_duration_s, baseline_distance_m, baseline_strokes, baseline_kcal
        FROM sessions ORDER BY started_at DESC, id DESC
        """
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }
        var result: [RowingSession] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            if let session = readSession(statement) { result.append(session) }
        }
        return result
    }

    public func session(id: UUID) throws -> RowingSession? {
        let sql = """
        SELECT id, started_at, ended_at, device_name, duration_s, distance_m, strokes, kcal,
               sample_count, avg_cadence_spm, peak_cadence_spm, avg_power_w, peak_power_w,
               baseline_duration_s, baseline_distance_m, baseline_strokes, baseline_kcal
        FROM sessions WHERE id = ? LIMIT 1
        """
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }
        bindText(statement, 1, id.uuidString)
        guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
        return readSession(statement)
    }

    /// Samples of one session in receipt order (AUTOINCREMENT id).
    public func samples(for sessionID: UUID) throws -> [StoredRowingSample] {
        let sql = """
        SELECT id, session_id, recorded_at, elapsed_s, cadence_spm, strokes, distance_m,
               pace_s_per_500m, speed_mps, power_w, kcal, duration_s, heart_rate_bpm
        FROM samples WHERE session_id = ? ORDER BY id ASC
        """
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }
        bindText(statement, 1, sessionID.uuidString)
        var result: [StoredRowingSample] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let stored = readSample(statement) else { continue }
            result.append(stored)
        }
        return result
    }

    // MARK: - Health export log

    /// One row per session that has been written to Apple Health. Kept separate
    /// from `sessions` so the workout row is never rewritten after export.
    public struct HealthExport: Equatable, Sendable {
        public let sessionID: UUID
        public let workoutUUID: UUID
        public let exportedAt: Date

        public init(sessionID: UUID, workoutUUID: UUID, exportedAt: Date) {
            self.sessionID = sessionID
            self.workoutUUID = workoutUUID
            self.exportedAt = exportedAt
        }
    }

    public func healthExport(sessionID: UUID) throws -> HealthExport? {
        let sql = "SELECT session_id, workout_uuid, exported_at FROM health_exports WHERE session_id = ? LIMIT 1"
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }
        bindText(statement, 1, sessionID.uuidString)
        guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
        guard let sessionText = sqlite3_column_text(statement, 0),
              let sessionID = UUID(uuidString: String(cString: sessionText)),
              let workoutText = sqlite3_column_text(statement, 1),
              let workoutID = UUID(uuidString: String(cString: workoutText)) else { return nil }
        return HealthExport(
            sessionID: sessionID,
            workoutUUID: workoutID,
            exportedAt: Date(timeIntervalSince1970: sqlite3_column_double(statement, 2))
        )
    }

    /// Records (or replaces) the export row. Replacing is deliberate: if a user
    /// deletes the Health workout and taps export again, the new UUID wins.
    public func markHealthExported(
        sessionID: UUID,
        workoutUUID: UUID,
        at date: Date = Date()
    ) throws {
        let sql = """
        INSERT INTO health_exports (session_id, workout_uuid, exported_at)
        VALUES (?, ?, ?)
        ON CONFLICT(session_id) DO UPDATE SET
            workout_uuid = excluded.workout_uuid,
            exported_at = excluded.exported_at
        """
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }
        bindText(statement, 1, sessionID.uuidString)
        bindText(statement, 2, workoutUUID.uuidString)
        sqlite3_bind_double(statement, 3, date.timeIntervalSince1970)
        try stepDone(statement)
    }

    public func removeHealthExport(sessionID: UUID) throws {
        let statement = try prepare("DELETE FROM health_exports WHERE session_id = ?")
        defer { sqlite3_finalize(statement) }
        bindText(statement, 1, sessionID.uuidString)
        try stepDone(statement)
    }

    // MARK: - SQLite helpers

    /// Runs a closure inside one SQLite transaction; rolls back on any throw.
    private func inTransaction<T>(_ body: () throws -> T) throws -> T {
        try execute("BEGIN IMMEDIATE")
        do {
            let result = try body()
            try execute("COMMIT")
            return result
        } catch {
            _ = try? execute("ROLLBACK")
            throw error
        }
    }

    private func readSession(_ statement: OpaquePointer?) -> RowingSession? {
        guard let idText = sqlite3_column_text(statement, 0),
              let id = UUID(uuidString: String(cString: idText)) else { return nil }
        let endedAt: Date? = sqlite3_column_type(statement, 2) == SQLITE_NULL
            ? nil : Date(timeIntervalSince1970: sqlite3_column_double(statement, 2))
        guard let nameText = sqlite3_column_text(statement, 3) else { return nil }
        return RowingSession(
            id: id,
            startedAt: Date(timeIntervalSince1970: sqlite3_column_double(statement, 1)),
            endedAt: endedAt,
            deviceName: String(cString: nameText),
            durationS: Int(sqlite3_column_int64(statement, 4)),
            distanceM: Int(sqlite3_column_int64(statement, 5)),
            strokes: Int(sqlite3_column_int64(statement, 6)),
            kcal: Int(sqlite3_column_int64(statement, 7)),
            sampleCount: Int(sqlite3_column_int64(statement, 8)),
            avgCadenceSpm: sqlite3_column_double(statement, 9),
            peakCadenceSpm: sqlite3_column_double(statement, 10),
            avgPowerW: sqlite3_column_double(statement, 11),
            peakPowerW: Int(sqlite3_column_int64(statement, 12)),
            baselineDurationS: Int(sqlite3_column_int64(statement, 13)),
            baselineDistanceM: Int(sqlite3_column_int64(statement, 14)),
            baselineStrokes: Int(sqlite3_column_int64(statement, 15)),
            baselineKcal: Int(sqlite3_column_int64(statement, 16))
        )
    }

    private func readSample(_ statement: OpaquePointer?) -> StoredRowingSample? {
        guard let sessionText = sqlite3_column_text(statement, 1),
              let sessionID = UUID(uuidString: String(cString: sessionText)) else { return nil }
        let heartRate: Int? = sqlite3_column_type(statement, 12) == SQLITE_NULL
            ? nil : Int(sqlite3_column_int64(statement, 12))
        let sample = RowerSample(
            cadenceSpm: sqlite3_column_double(statement, 4),
            strokes: Int(sqlite3_column_int64(statement, 5)),
            distanceM: Int(sqlite3_column_int64(statement, 6)),
            paceSecPer500m: Int(sqlite3_column_int64(statement, 7)),
            speedMps: sqlite3_column_double(statement, 8),
            powerW: Int(sqlite3_column_int64(statement, 9)),
            kcal: Int(sqlite3_column_int64(statement, 10)),
            durationS: Int(sqlite3_column_int64(statement, 11)),
            heartRateBpm: heartRate
        )
        return StoredRowingSample(
            id: sqlite3_column_int64(statement, 0),
            sessionID: sessionID,
            recordedAt: Date(timeIntervalSince1970: sqlite3_column_double(statement, 2)),
            elapsedS: sqlite3_column_double(statement, 3),
            sample: sample
        )
    }

    private func execute(_ sql: String) throws {
        var errorMessage: UnsafeMutablePointer<CChar>?
        let code = sqlite3_exec(db, sql, nil, nil, &errorMessage)
        if code != SQLITE_OK {
            let message = errorMessage.map { String(cString: $0) } ?? currentErrorMessage()
            sqlite3_free(errorMessage)
            throw SessionStoreError.sqlite(message)
        }
    }

    private func prepare(_ sql: String) throws -> OpaquePointer {
        var statement: OpaquePointer?
        let code = sqlite3_prepare_v2(db, sql, -1, &statement, nil)
        guard code == SQLITE_OK, let statement else {
            throw SessionStoreError.sqlite(currentErrorMessage())
        }
        return statement
    }

    private func stepDone(_ statement: OpaquePointer?) throws {
        let code = sqlite3_step(statement)
        guard code == SQLITE_DONE else {
            throw SessionStoreError.sqlite(currentErrorMessage())
        }
    }

    private func currentErrorMessage() -> String {
        guard let db else { return "数据库已关闭" }
        return String(cString: sqlite3_errmsg(db))
    }

    private func bindText(_ statement: OpaquePointer?, _ index: Int32, _ value: String) {
        // SQLITE_TRANSIENT: SQLite copies the string before the Swift buffer goes away.
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(statement, index, value, -1, transient)
    }
}