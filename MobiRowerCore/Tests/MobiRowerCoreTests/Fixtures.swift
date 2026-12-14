import Foundation
@testable import MobiRowerCore

enum Fixtures {
    static let hexFrames: [String] = [
        "7E 0D 38 12 00 3C 40 00 00 22 01 0E 01 0E 00 12 00 03 00 39 01 05 34 26 00",
        "7E 0D 48 18 00 3C 57 00 00 FB 00 0B 01 15 00 12 00 04 00 54 01 05 38 32 00",
        "7E 0D 3C 1C 00 3A 6B 00 00 21 01 0E 01 0E 00 11 00 05 00 39 01 05 34 3D 00",
        "7E 0D 00 1E 00 38 7A 00 00 00 00 11 01 00 00 11 00 06 00 2A 01 04 31 47 00",
    ]

    static let bytesFrames: [[UInt8]] = hexFrames.map(bytes)

    static let samples: [RowerSample] = [
        RowerSample(cadenceSpm: 28.0, strokes: 18, distanceM: 64, paceSecPer500m: 290,
                   speedMps: 1.72, powerW: 14, kcal: 3, durationS: 38),
        RowerSample(cadenceSpm: 36.0, strokes: 24, distanceM: 87, paceSecPer500m: 251,
                   speedMps: 1.99, powerW: 21, kcal: 4, durationS: 50),
        RowerSample(cadenceSpm: 30.0, strokes: 28, distanceM: 107, paceSecPer500m: 289,
                   speedMps: 1.73, powerW: 14, kcal: 5, durationS: 61),
        RowerSample(cadenceSpm: 0.0, strokes: 30, distanceM: 122, paceSecPer500m: 0,
                   speedMps: 0.0, powerW: 0, kcal: 6, durationS: 71),
    ]

    /// A valid 25-byte all-zero payload with the device's flags (a rest frame).
    static let zeroFrame: [UInt8] = [0x7E, 0x0D] + [UInt8](repeating: 0, count: 23)

    static func bytes(_ hex: String) -> [UInt8] {
        hex.split(separator: " ").compactMap { UInt8($0, radix: 16) }
    }

    static func data(_ hex: String) -> Data { Data(bytes(hex)) }

    /// A small synthetic sample for reset/new-epoch tests.
    static func tinyMoving(duration: Int = 1) -> RowerSample {
        RowerSample(cadenceSpm: 12.0, strokes: 1, distanceM: 2, paceSecPer500m: 400,
                   speedMps: 1.25, powerW: 5, kcal: 0, durationS: duration)
    }
}
