import XCTest
@testable import MobiRowerCore

final class RowerFrameTests: XCTestCase {
    func testFourLiveFixturesDecodeExactly() {
        for (index, hex) in Fixtures.hexFrames.enumerated() {
            let bytes = Fixtures.bytes(hex)
            XCTAssertEqual(bytes.count, 25)
            XCTAssertEqual(RowerFrame.decode(bytes), Fixtures.samples[index], "fixture \(index)")
            XCTAssertEqual(RowerFrame.decode(Data(bytes)), Fixtures.samples[index], "fixture data \(index)")
        }
    }

    func testKnownFieldValues() {
        let s = RowerFrame.decode(Fixtures.data(Fixtures.hexFrames[0]))!
        XCTAssertEqual(s.cadenceSpm, 28.0)
        XCTAssertEqual(s.strokes, 18)
        XCTAssertEqual(s.distanceM, 64)
        XCTAssertEqual(s.paceSecPer500m, 290)
        XCTAssertEqual(s.speedMps, 1.72)
        XCTAssertEqual(s.powerW, 14)
        XCTAssertEqual(s.kcal, 3)
        XCTAssertEqual(s.durationS, 38)
        XCTAssertNil(s.heartRateBpm)
    }

    func testStationaryZeroPaceDoesNotDivideByZero() {
        let s = RowerFrame.decode(Fixtures.data(Fixtures.hexFrames[3]))!
        XCTAssertEqual(s.paceSecPer500m, 0)
        XCTAssertEqual(s.speedMps, 0)
        XCTAssertFalse(s.isMoving)
    }

    func testOnlyTwentyFiveBytesAccepted() {
        let good = Fixtures.bytesFrames[0]
        XCTAssertNil(RowerFrame.decode([UInt8]()))
        for length in 0..<25 {
            XCTAssertNil(RowerFrame.decode(Array(good.prefix(length))), "truncated to \(length)")
        }
        XCTAssertNil(RowerFrame.decode(good + [0]))
        XCTAssertNil(RowerFrame.decode(Array(good.dropLast())))
    }

    func testTruncationsNeverCrashAndReturnNil() {
        for frame in Fixtures.bytesFrames {
            for length in 0..<frame.count {
                XCTAssertNil(RowerFrame.decode(Array(frame.prefix(length))))
            }
        }
    }

    func testGarbageDoesNotCrash() {
        XCTAssertNil(RowerFrame.decode([UInt8](repeating: 0xFF, count: 25)))
        XCTAssertNil(RowerFrame.decode([UInt8](repeating: 0x00, count: 25)))
    }

    func testAllZeroPayloadWithKnownFlagsIsAValidRestFrame() {
        let s = RowerFrame.decode(Fixtures.zeroFrame)
        XCTAssertNotNil(s)
        XCTAssertEqual(s?.cadenceSpm, 0)
        XCTAssertEqual(s?.strokes, 0)
        XCTAssertEqual(s?.distanceM, 0)
        XCTAssertEqual(s?.durationS, 0)
        XCTAssertEqual(s?.speedMps, 0)
    }

    func testFlagsControlParsing() {
        // The observed flags are fixed for this device; sanity-check that they encode
        // the documented fields, and that a flag-only change does not silently parse.
        XCTAssertEqual(RowerFrame.observedFlags, 0x0D7E)
        var missingDistance = Fixtures.bytesFrames[0]
        missingDistance[0] &= ~0x04   // clear the distance flag without moving bytes
        XCTAssertNil(RowerFrame.decode(missingDistance), "frame no longer consumes 25 bytes / lacks distance")
    }

    func testReservedFlagBitsRejected() {
        var bytes = Fixtures.bytesFrames[0]
        bytes[1] |= 0x20   // set reserved flag bit 13
        XCTAssertNil(RowerFrame.decode(bytes))
    }
}
