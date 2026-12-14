import Foundation

/// A bounded log of captured HCI packets, for the debug panel.
public struct HCIPacketLog {

    public struct Entry {

        public let packet: HCIPacket
        /// When the packet reached the app, on the system clock.
        public let at: TimeInterval
        /// The line the panel shows.
        ///
        /// It is made when it is asked for and not when the entry is made:
        /// the panel only shows the newest entries, and the packets arrive
        /// faster than anybody reads them.
        public var line: String { HCIPacketFormatter.line(for: packet) }
    }

    public let limit: Int

    /// The packets, newest first.
    public private(set) var entries: [Entry] = []
    /// Every packet that was appended, including the ones that fell out.
    public private(set) var total = 0
    /// How many of them were ACL data, the only kind that carries HID reports.
    public private(set) var aclCount = 0

    public init(limit: Int = 200) {
        self.limit = limit
    }

    public mutating func append(_ packet: HCIPacket,
                                at time: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        total += 1
        if packet.isACL { aclCount += 1 }
        entries.insert(Entry(packet: packet, at: time), at: 0)
        if entries.count > limit {
            entries.removeLast(entries.count - limit)
        }
    }

    public mutating func clear() {
        entries.removeAll()
        total = 0
        aclCount = 0
    }

    /// How many packets arrived in the last `window` seconds.
    public func packetsPerSecond(now: TimeInterval, window: TimeInterval = 1) -> Double {
        guard window > 0 else { return 0 }
        return Double(entries.filter { now - $0.at <= window }.count) / window
    }
}

/// The text of one captured packet.
public enum HCIPacketFormatter {

    /// The character of every nibble, in upper case.
    private static let hexNibbles = Array("0123456789ABCDEF")

    /// The two characters of every byte, in upper case.
    ///
    /// The panel redraws itself five times a second and shows twenty lines,
    /// and every line formats up to twenty-four bytes: the bytes are
    /// formatted out of this table instead of out of a format string, which
    /// is much more expensive.
    private static let hexBytes: [String] = (0..<256).map {
        String([hexNibbles[$0 >> 4], hexNibbles[$0 & 0x0F]])
    }

    /// The digits of a number, padded with zeros to the given number of
    /// places.
    ///
    /// This is what "%02d" and "%03d" print: the sign counts as one of the
    /// places, so a negative number keeps its sign in front of the digits
    /// and is not padded behind it.
    private static func padded(_ value: Int, width: Int) -> String {
        let digits = String(value.magnitude)
        let places = max(value < 0 ? width - 1 : width, 0)
        let padded = digits.count >= places
            ? digits
            : String(repeating: "0", count: places - digits.count) + digits
        return value < 0 ? "-" + padded : padded
    }

    /// The upper case hexadecimal digits of a number, padded with zeros to
    /// the given number of places.
    private static func hex(_ value: UInt16, width: Int) -> String {
        var text = ""
        var shift = (width - 1) * 4
        while shift >= 0 {
            text.append(hexNibbles[Int((value >> UInt16(shift)) & 0x0F)])
            shift -= 4
        }
        return text
    }

    /// One line: the time of day, the direction, the connection handle, the
    /// packet type, the length and the first bytes.
    public static func line(for packet: HCIPacket) -> String {
        let stamp = packet.timeOfDay.map { time -> String in
            let seconds = Int(time)
            let milliseconds = Int((time - Double(seconds)) * 1000)
            return padded(seconds / 3600 % 24, width: 2) + ":"
                 + padded(seconds / 60 % 60, width: 2) + ":"
                 + padded(seconds % 60, width: 2) + "."
                 + padded(milliseconds, width: 3)
        } ?? "--:--:--.---"
        let arrow = packet.direction == .recv ? "←" : "→"
        let handle = "0x" + hex(packet.connectionHandle, width: 4)
        // The bytes are written into the line itself: a join would allocate
        // one string per byte for every line of the panel.
        var bytes = ""
        bytes.reserveCapacity(24 * 3)
        for (index, byte) in packet.bytes.prefix(24).enumerated() {
            if index > 0 { bytes += " " }
            bytes += hexBytes[Int(byte)]
        }
        let more = packet.bytes.count > 24 ? " …" : ""
        return "\(stamp) \(arrow) \(handle) \(typeName(packet.packetType)) len=\(packet.bytes.count) \(bytes)\(more)"
    }

    /// The name of an HCI packet type byte.
    public static func typeName(_ type: UInt8?) -> String {
        switch type {
        case 0x01: return "cmd"
        case 0x02: return "acl"
        case 0x03: return "syn"
        case 0x04: return "evt"
        default: return "?"
        }
    }
}
