import Foundation

/// The charging state the remote reports, decoded the way the reference
/// application decodes it (feature A9).
///
/// The reference maps one byte of the battery power state characteristic to one
/// of four values and asks two things of the result: whether the remote runs
/// on external power, and whether the byte was one it knows at all.  The names
/// of the four cases were not recovered - only the byte table and those two
/// questions - so this type keeps the decoded value and answers exactly the
/// same two questions instead of inventing names.
public struct RemoteBatteryChargingState: Equatable, Sendable {

    /// The decoded value, 0...3.
    public let rawValue: UInt8

    /// The byte it was decoded from, when there was one.
    public let byte: UInt8?

    public init(rawValue: UInt8, byte: UInt8? = nil) {
        self.rawValue = rawValue
        self.byte = byte
    }

    /// Decodes one byte of the power state characteristic.
    ///
    /// The table is the one of the reference: 0xAA, 0xAB and 0x3B decode to 0,
    /// 0x2F and 0xAF to 1, 0x2B and 0xBB to 2, everything else - and a missing
    /// value - to 3.
    public static func decode(_ value: UInt8?) -> RemoteBatteryChargingState {
        guard let value else { return RemoteBatteryChargingState(rawValue: 3) }
        switch value {
        case 0xAA, 0xAB, 0x3B: return RemoteBatteryChargingState(rawValue: 0, byte: value)
        case 0x2F, 0xAF: return RemoteBatteryChargingState(rawValue: 1, byte: value)
        case 0x2B, 0xBB: return RemoteBatteryChargingState(rawValue: 2, byte: value)
        default: return RemoteBatteryChargingState(rawValue: 3, byte: value)
        }
    }

    /// Whether the remote runs on external power.
    ///
    /// The reference computes `(value & 0xFD) == 0`, which is true for 0 and 2
    /// and false for 1 and 3.
    public var isExternallyPowered: Bool { rawValue & 0xFD == 0 }

    /// Whether the byte was one the reference knows.
    public var isKnown: Bool { rawValue != 3 }

    /// What the panel shows.
    public var title: String {
        guard isKnown else { return L("未知") }
        return isExternallyPowered ? L("已接电源") : L("电池供电")
    }

    /// The line the reference writes into its log.
    public var logLine: String {
        guard let byte else { return "unknown" }
        return isKnown ? String(format: "%@ (0x%02X)", title, byte) : String(format: "unknown=0x%02X", byte)
    }
}

/// One reading of the battery of the remote.
public struct RemoteBatteryReading: Equatable, Sendable {

    /// The name of the peripheral the reading came from.
    public let deviceName: String

    /// The charge in percent, or nil when the level is not available.
    public let level: Int?

    /// The charging state, `unknown` when nothing was read.
    public let charging: RemoteBatteryChargingState

    /// When the reading was taken, in seconds since 1970.
    public let updatedAt: TimeInterval

    public init(deviceName: String,
                level: Int?,
                charging: RemoteBatteryChargingState,
                updatedAt: TimeInterval) {
        self.deviceName = deviceName
        self.level = level
        self.charging = charging
        self.updatedAt = updatedAt
    }

    /// What the panel and the diagnostics page show.
    public var summary: String {
        let levelText = level.map { "\($0)%" } ?? L("电量未知")
        return charging.isKnown ? "\(levelText) · \(charging.title)" : levelText
    }
}

/// Turns the values of the battery characteristics into readings.
public enum RemoteBatteryParser {

    /// The largest level the reference accepts: it compares the first byte of
    /// the value with 100 and ignores anything above.
    public static let maximumLevel = 100

    /// The level a battery level value carries, or nil when it carries none.
    public static func level(from value: [UInt8]) -> Int? {
        guard let first = value.first, Int(first) <= maximumLevel else { return nil }
        return Int(first)
    }

    /// The charging state a power state value carries.
    public static func chargingState(from value: [UInt8]) -> RemoteBatteryChargingState {
        RemoteBatteryChargingState.decode(value.first)
    }
}
