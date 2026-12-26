import XCTest
@testable import MobiRowerCore

final class WorkoutSummaryTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func makeSession(endedAt: Date? = nil, kcal: Int = 5, distance: Int = 107) -> RowingSession {
        RowingSession(
            id: UUID(),
            startedAt: t0,
            endedAt: endedAt,
            deviceName: "小莫划船机",
            durationS: 3,
            distanceM: distance,
            strokes: 3,
            kcal: kcal
        )
    }

    private func stored(
        _ sample: RowerSample,
        at offset: TimeInterval
    ) -> StoredRowingSample {
        StoredRowingSample(
            id: Int64(offset),
            sessionID: UUID(),
            recordedAt: t0.addingTimeInterval(offset),
            elapsedS: offset,
            sample: sample
        )
    }

    func testFinishedSessionProducesSummary() throws {
        let session = makeSession(endedAt: t0.addingTimeInterval(4))
        let samples = [
            stored(Fixtures.samples[0], at: 0),
            stored(Fixtures.samples[1], at: 1),
            stored(Fixtures.samples[2], at: 2),
        ]

        let summary = try XCTUnwrap(RowingWorkout.summary(session: session, samples: samples))
        XCTAssertEqual(summary.sessionID, session.id)
        XCTAssertEqual(summary.start, t0)
        XCTAssertEqual(summary.end, t0.addingTimeInterval(4))
        XCTAssertEqual(summary.duration, 4, accuracy: 0.001)
        XCTAssertEqual(summary.activeEnergyKcal, 5)
        XCTAssertEqual(summary.distanceM, 107)
        XCTAssertNil(summary.averageHeartRate)
        XCTAssertEqual(summary.deviceName, "小莫划船机")
    }

    func testActiveSessionReturnsNil() {
        let session = makeSession(endedAt: nil)
        let samples = [stored(Fixtures.samples[0], at: 0)]
        XCTAssertNil(RowingWorkout.summary(session: session, samples: samples))
    }

    func testEmptySessionReturnsNil() {
        let session = makeSession(endedAt: t0.addingTimeInterval(2))
        XCTAssertNil(RowingWorkout.summary(session: session, samples: []))
    }

    func testHeartRateAverage() throws {
        let session = makeSession(endedAt: t0.addingTimeInterval(3))
        var first = Fixtures.samples[0]
        var second = Fixtures.samples[1]
        first = RowerSample(cadenceSpm: first.cadenceSpm, strokes: first.strokes, distanceM: first.distanceM,
                            paceSecPer500m: first.paceSecPer500m, speedMps: first.speedMps,
                            powerW: first.powerW, kcal: first.kcal, durationS: first.durationS, heartRateBpm: 120)
        second = RowerSample(cadenceSpm: second.cadenceSpm, strokes: second.strokes, distanceM: second.distanceM,
                             paceSecPer500m: second.paceSecPer500m, speedMps: second.speedMps,
                             powerW: second.powerW, kcal: second.kcal, durationS: second.durationS, heartRateBpm: 140)
        let samples = [stored(first, at: 0), stored(second, at: 1)]

        let summary = try XCTUnwrap(RowingWorkout.summary(session: session, samples: samples))
        XCTAssertEqual(try XCTUnwrap(summary.averageHeartRate), 130, accuracy: 0.001)
    }

    func testSummarySubtractsSessionBaselineFromSamples() throws {
        // Session joined at the first fixture (64 m / 3 kcal); the four fixture
        // samples reach 122 m / 6 kcal, so the session delta is 58 m / 3 kcal.
        let session = RowingSession(
            id: UUID(),
            startedAt: t0,
            endedAt: t0.addingTimeInterval(3),
            deviceName: "小莫划船机",
            durationS: 33,
            distanceM: 58,
            strokes: 12,
            kcal: 3,
            baselineDurationS: 38,
            baselineDistanceM: 64,
            baselineStrokes: 18,
            baselineKcal: 3
        )
        let samples = Fixtures.samples.enumerated().map { index, sample in
            stored(sample, at: TimeInterval(index))
        }

        let summary = try XCTUnwrap(RowingWorkout.summary(session: session, samples: samples))
        XCTAssertEqual(summary.distanceM, 58)
        XCTAssertEqual(summary.activeEnergyKcal, 3)
        XCTAssertEqual(summary.externalUUID, session.id.uuidString)
    }

    func testExternalUUIDIsStableAcrossRetries() throws {
        let session = makeSession(endedAt: t0.addingTimeInterval(4))
        let samples = [stored(Fixtures.samples[0], at: 0)]
        let first = try XCTUnwrap(RowingWorkout.summary(session: session, samples: samples))
        let second = try XCTUnwrap(RowingWorkout.summary(session: session, samples: samples))
        XCTAssertEqual(first.externalUUID, session.id.uuidString)
        XCTAssertEqual(second.externalUUID, first.externalUUID)
    }

    func testEndNeverPrecedesLastSample() throws {
        // Clock skew: stored end is before the last sample actually received.
        let session = makeSession(endedAt: t0.addingTimeInterval(2))
        let samples = [stored(Fixtures.samples[0], at: 0), stored(Fixtures.samples[1], at: 3)]

        let summary = try XCTUnwrap(RowingWorkout.summary(session: session, samples: samples))
        XCTAssertEqual(summary.end, t0.addingTimeInterval(3))
        XCTAssertEqual(summary.duration, 3, accuracy: 0.001)
    }
}