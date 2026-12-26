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

    func testTruncatedOrTrailingBytesRejected() {
        let good = Fixtures.bytesFrames[0]
        XCTAssertNil(RowerFrame.decode([UInt8]()))
        for length in 0..<25 {
            XCTAssertNil(RowerFrame.decode(Array(good.prefix(length))), "truncated to \(length)")
        }
        XCTAssertNil(RowerFrame.decode(good + [0]), "trailing byte is not described by flags")
        XCTAssertNil(RowerFrame.decode(Array(good.dropLast())))
    }

    func testFindsLengthFromFlagsNotFixedTwentyFiveBytes() {
        // Flags 0x092C: stroke data + distance + pace + instant power + kcal + time.
        // No average stroke/pace/power, resistance or MET fields, so the frame is 19 bytes.
        let compact: [UInt8] = [
            0x2C, 0x09,              // flags
            0x38,                    // stroke rate 28.0
            0x12, 0x00,              // strokes 18
            0x40, 0x00, 0x00,        // distance 64
            0x22, 0x01,              // pace 290
            0x0E, 0x00,              // instantaneous power 14
            0x03, 0x00, 0x39, 0x01, 0x05,  // kcal 3 + kcal/h + kcal/min
            0x26, 0x00,              // duration 38
        ]
        XCTAssertEqual(compact.count, 19)
        XCTAssertEqual(RowerFrame.decode(compact), Fixtures.samples[0])
    }

    func testVariableFlagsParseHeartRateAndResistanceLevel() {
        // Observed flags OR resistance-level (bit 7, u8) and heart-rate (bit 9, u8).
        var bytes = Fixtures.bytesFrames[0]
        bytes[0] = 0xFE
        bytes[1] = 0x0F
        bytes.insert(0x05, at: 17)   // resistance level, 1 byte
        bytes.insert(132, at: 23)    // heart rate, 1 byte (after kcal block)
        XCTAssertEqual(bytes.count, 27)
        let decoded = RowerFrame.decode(bytes)
        XCTAssertEqual(decoded?.heartRateBpm, 132)
        XCTAssertEqual(decoded?.cadenceSpm, 28.0)
        XCTAssertEqual(decoded?.strokes, 18)
        XCTAssertEqual(decoded?.distanceM, 64)
        XCTAssertEqual(decoded?.paceSecPer500m, 290)
        XCTAssertEqual(decoded?.powerW, 14)
        XCTAssertEqual(decoded?.kcal, 3)
        XCTAssertEqual(decoded?.durationS, 38)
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
        XCTAssertNil(RowerFrame.decode(missingDistance), "cleared flag no longer matches the frame layout / lacks distance")
    }

    func testReservedFlagBitsRejected() {
        var bytes = Fixtures.bytesFrames[0]
        bytes[1] |= 0x20   // set reserved flag bit 13
        XCTAssertNil(RowerFrame.decode(bytes))
    }
}
