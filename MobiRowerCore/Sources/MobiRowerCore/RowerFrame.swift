import Foundation

/// One verified FTMS Rowing Data (0x2AD1) notification from a MB-MRH rower.
///
/// The device sends a fixed 25-byte frame at about 1 Hz with flags 0x0D7E.
/// The parser still branches on the FTMS flags (as the reference decoder does),
/// but requires the eight fields this bridge records and consumes exactly 25 bytes.
public struct RowerSample: Equatable, Sendable {
    /// Stroke rate, strokes per minute (raw byte / 2).
    public let cadenceSpm: Double
    /// Cumulative stroke count.
    public let strokes: Int
    /// Cumulative distance, metres.
    public let distanceM: Int
    /// Instantaneous pace, seconds per 500 m. 0 means stationary.
    public let paceSecPer500m: Int
    /// Derived from pace: 500 / pace, rounded to two decimals. 0 means stationary.
    public let speedMps: Double
    /// Instantaneous power, watts (device estimate, not a calibrated power meter).
    public let powerW: Int
    /// Cumulative device-estimated energy, kcal.
    public let kcal: Int
    /// Device-side active time, seconds. Does not count connection idle time.
    public let durationS: Int
    /// Only present when the FTMS heart-rate flag is set (this rower never sets it).
    public let heartRateBpm: Int?

    public init(
        cadenceSpm: Double,
        strokes: Int,
        distanceM: Int,
        paceSecPer500m: Int,
        speedMps: Double,
        powerW: Int,
        kcal: Int,
        durationS: Int,
        heartRateBpm: Int? = nil
    ) {
        self.cadenceSpm = cadenceSpm
        self.strokes = strokes
        self.distanceM = distanceM
        self.paceSecPer500m = paceSecPer500m
        self.speedMps = speedMps
        self.powerW = powerW
        self.kcal = kcal
        self.durationS = durationS
        self.heartRateBpm = heartRateBpm
    }

    /// A fresh pull is visible in either stroke rate or instantaneous power.
    public var isMoving: Bool { cadenceSpm > 0 || powerW > 0 }
}

public enum RowerFrame {
    /// This MB-MRH device emits exactly 25 bytes per 0x2AD1 notification.
    public static let byteCount = 25
    /// Flags observed on all live frames (low byte 0x7E, high byte 0x0D).
    public static let observedFlags: UInt16 = 0x0D7E

    /// Decodes one 0x2AD1 notification. Returns nil for anything that is not a
    /// complete, in-bounds, exactly-25-byte frame carrying the required fields.
    public static func decode(_ data: Data) -> RowerSample? {
        guard data.count == byteCount else { return nil }
        return decode([UInt8](data))
    }

    /// Byte-array overload, mainly for tests.
    public static func decode(_ bytes: [UInt8]) -> RowerSample? {
        guard bytes.count == byteCount else { return nil }
        var reader = ByteReader(bytes: bytes)

        guard let flags = reader.uint16() else { return nil }
        // FTMS flags bits 13–15 are reserved and must be zero on a valid frame.
        guard flags & 0xE000 == 0 else { return nil }

        var cadence: Double?
        var strokes: Int?
        var distance: Int?
        var pace: Int?
        var power: Int?
        var kcal: Int?
        var duration: Int?
        var heartRate: Int?

        // 2AD1 field order follows the FTMS Rowing Data specification.
        if flags & 0x0001 == 0 {
            guard let rawCadence = reader.uint8(),
                  let count = reader.uint16() else { return nil }
            cadence = Double(rawCadence) / 2.0
            strokes = Int(count)
        }
        if flags & 0x0002 != 0 { guard reader.skip(1) else { return nil } }   // average stroke rate
        if flags & 0x0004 != 0 { guard let value = reader.uint24() else { return nil }; distance = Int(value) }
        if flags & 0x0008 != 0 { guard let value = reader.uint16() else { return nil }; pace = Int(value) }
        if flags & 0x0010 != 0 { guard reader.skip(2) else { return nil } }   // average power
        if flags & 0x0020 != 0 { guard let value = reader.int16() else { return nil }; power = Int(value) }
        if flags & 0x0040 != 0 { guard reader.skip(2) else { return nil } }   // average resistance
        if flags & 0x0080 != 0 { guard reader.skip(2) else { return nil } }   // instantaneous resistance
        if flags & 0x0100 != 0 {
            guard let value = reader.uint16(), reader.skip(3) else { return nil }  // kcal/h and kcal/min follow
            kcal = Int(value)
        }
        if flags & 0x0200 != 0 { guard let value = reader.uint8() else { return nil }; heartRate = Int(value) }
        if flags & 0x0400 != 0 { guard reader.skip(1) else { return nil } }   // MET
        if flags & 0x0800 != 0 { guard let value = reader.uint16() else { return nil }; duration = Int(value) }
        if flags & 0x1000 != 0 { guard reader.skip(2) else { return nil } }   // remaining time

        // The parser must consume exactly the complete frame — no trailing or missing bytes.
        guard reader.remaining == 0 else { return nil }

        guard let cadence, let strokes, let distance, let pace,
              let power, let kcal, let duration else { return nil }

        let speed = pace == 0 ? 0.0 : (500.0 / Double(pace) * 100).rounded() / 100

        return RowerSample(
            cadenceSpm: cadence,
            strokes: strokes,
            distanceM: distance,
            paceSecPer500m: pace,
            speedMps: speed,
            powerW: power,
            kcal: kcal,
            durationS: duration,
            heartRateBpm: heartRate
        )
    }
}

/// Small bounds-checked little-endian reader. Every failure returns nil up the stack.
private struct ByteReader {
    let bytes: [UInt8]
    var index = 0

    init(bytes: [UInt8]) { self.bytes = bytes }

    var remaining: Int { bytes.count - index }

    mutating func uint8() -> UInt8? {
        guard index < bytes.count else { return nil }
        defer { index += 1 }
        return bytes[index]
    }

    mutating func uint16() -> UInt16? {
        guard index + 2 <= bytes.count else { return nil }
        let value = UInt16(bytes[index]) | UInt16(bytes[index + 1]) << 8
        index += 2
        return value
    }

    mutating func int16() -> Int16? {
        guard let raw = uint16() else { return nil }
        return Int16(bitPattern: raw)
    }

    mutating func uint24() -> UInt32? {
        guard index + 3 <= bytes.count else { return nil }
        let value = UInt32(bytes[index])
            | UInt32(bytes[index + 1]) << 8
            | UInt32(bytes[index + 2]) << 16
        index += 3
        return value
    }

    mutating func skip(_ count: Int) -> Bool {
        guard count >= 0, index + count <= bytes.count else { return false }
        index += count
        return true
    }
}
