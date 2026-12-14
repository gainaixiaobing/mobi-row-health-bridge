import XCTest
@testable import MobiRowerCore

final class HealthExportTests: XCTestCase {
    private var tempDir: URL!
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("HealthExportTests-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    private func makeStore() throws -> SessionStore {
        try SessionStore(url: tempDir.appendingPathComponent("rowing.sqlite"))
    }

    func testMarkAndRead() throws {
        let store = try makeStore()
        let session = try store.createSession(startedAt: t0, deviceName: "小莫划船机")
        let workoutID = UUID()

        XCTAssertNil(try store.healthExport(sessionID: session.id))
        try store.markHealthExported(sessionID: session.id, workoutUUID: workoutID, at: t0)
        let export = try XCTUnwrap(store.healthExport(sessionID: session.id))
        XCTAssertEqual(export.sessionID, session.id)
        XCTAssertEqual(export.workoutUUID, workoutID)
        XCTAssertEqual(export.exportedAt, t0)
    }

    func testMarkIsUpsert() throws {
        let store = try makeStore()
        let session = try store.createSession(startedAt: t0, deviceName: "小莫划船机")
        let first = UUID()
        let second = UUID()

        try store.markHealthExported(sessionID: session.id, workoutUUID: first, at: t0)
        try store.markHealthExported(sessionID: session.id, workoutUUID: second, at: t0.addingTimeInterval(5))

        let export = try XCTUnwrap(store.healthExport(sessionID: session.id))
        XCTAssertEqual(export.workoutUUID, second)
        XCTAssertEqual(export.exportedAt, t0.addingTimeInterval(5))
    }

    func testDeleteSessionCascadesExport() throws {
        let store = try makeStore()
        let session = try store.createSession(startedAt: t0, deviceName: "小莫划船机")
        try store.markHealthExported(sessionID: session.id, workoutUUID: UUID(), at: t0)

        XCTAssertTrue(try store.deleteSession(id: session.id))
        XCTAssertNil(try store.healthExport(sessionID: session.id))
    }

    func testRemoveExport() throws {
        let store = try makeStore()
        let session = try store.createSession(startedAt: t0, deviceName: "小莫划船机")
        try store.markHealthExported(sessionID: session.id, workoutUUID: UUID(), at: t0)

        try store.removeHealthExport(sessionID: session.id)
        XCTAssertNil(try store.healthExport(sessionID: session.id))
    }
}