import Foundation

/// One HCI packet taken from a live Bluetooth capture.
///
/// The A1962 touch surface does reach the macOS system HID stack (see
/// A1962InputReportSource); this capture path is the fallback for it.
/// The gyroscope is not part of this implementation at all - it never reaches
/// the macOS system HID
/// stack, so the only place they exist is the raw Bluetooth traffic. The
/// original application captures that traffic with a privileged helper and
/// reassembles it - see a1962-implementation.md.
public struct HCIPacket: Equatable, Sendable {
    public enum Direction: String, Sendable {
        case send
        case recv
    }

    public let direction: Direction
    /// The Bluetooth connection handle the packet belongs to.
    public let connectionHandle: UInt16
    /// Name of the remote device the packet came from, when the capture
    /// provides one. For the A1962 this is the Bluetooth name it advertises.
    public let deviceName: String
    /// The raw HCI packet, starting with the HCI packet type byte.
    public let bytes: [UInt8]

    /// The time of day the packet was seen, in seconds since midnight.
    ///
    /// The capture carries no year, so the value is only good for the
    /// difference between two packets.  The touch surface needs it: the
    /// remote stops the stream when the finger is lifted, and the pause
    /// tells a new gesture from a movement.
    public let timeOfDay: TimeInterval?

    public init(direction: Direction,
                connectionHandle: UInt16,
                deviceName: String = "",
                bytes: [UInt8],
                timeOfDay: TimeInterval? = nil) {
        self.direction = direction
        self.connectionHandle = connectionHandle
        self.deviceName = deviceName
        self.bytes = bytes
        self.timeOfDay = timeOfDay
    }

    /// HCI packet type: 0x01 command, 0x02 ACL data, 0x03 synchronous data,
    /// 0x04 event.
    public var packetType: UInt8? { bytes.first }

    /// True for ACL data packets, the only ones that carry HID reports.
    public var isACL: Bool { bytes.first == 0x02 }
}

/// Parses the text output of Apple's `packetlogger convert -s -f nhdr`.
///
/// The reference implementation runs exactly that command inside its privileged
/// helper and feeds the result back into the app, so the same tool is the
/// capture source here.
///
/// A line looks like
///
/// Dec 04 09:43:53.433 C08X41ACJ90P RECV 5C 20 14 00 10 00 04 00 1B..
///     └─ date ─┘└ time ─┘└─ name ─────┘└handle┘└dir┘└────── raw bytes ──────────────┘
///
/// The raw bytes are not plain HCI packets: Apple wraps them in its own
/// "nhdr" record. For ACL traffic that wrapper is
///
///     0x5C | packet boundary flags | connection handle (u16 LE) |
///     L2CAP length (u16 LE) | L2CAP channel id (u16 LE) | L2CAP payload
///
/// which is converted back into a plain HCI ACL packet so the rest of the
/// pipeline can work on standard HCI data.
public enum PacketLoggerTextParser {

    /// The connection handle the A1962 had in the capture of 2026-12-04.
    ///
    /// It is **not** a record type: the first byte of an nhdr record is the
    /// connection handle, and that changes with every session (0x5C in the
    /// first capture, 0x4B in the next one).  An earlier version of this
    /// code tested for 0x5C and dropped every record of the other session.
    public static let observedConnectionHandle: UInt8 = 0x5C

    public static func parse(line: String) -> HCIPacket? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let tokens = trimmed.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        guard tokens.count >= 4 else { return nil }

        // tokens: [date, time, name, handle, direction, bytes...]
        guard let directionIndex = tokens.firstIndex(where: { $0 == "RECV" || $0 == "SEND" }),
              directionIndex >= 3 else { return nil }
        let direction: HCIPacket.Direction = tokens[directionIndex] == "SEND" ? .send : .recv

        // The raw bytes are the trailing run of two digit hex tokens.
        var bytes: [UInt8] = []
        var index = tokens.count - 1
        while index > directionIndex, let byte = UInt8(tokens[index], radix: 16), tokens[index].count == 2 {
            bytes.append(byte)
            index -= 1
        }
        guard !bytes.isEmpty else { return nil }
        bytes.reverse()

        // The name column sits right before the handle column.
        let name = directionIndex >= 5 ? tokens[directionIndex - 2] : ""

        // The handle column is printed as 0xNNNN.
        var handle: UInt16 = 0
        if directionIndex >= 1 {
            let token = tokens[directionIndex - 1]
            if token.lowercased().hasPrefix("0x"), token.count <= 6,
               let value = UInt16(token.dropFirst(2), radix: 16) {
                handle = value
            }
        }

        return HCIPacket(direction: direction,
                         connectionHandle: handle,
                         deviceName: name,
                         bytes: normalize(bytes, connectionHandle: handle),
                         timeOfDay: timeOfDay(from: tokens[1]))
    }

    /// Reads the time column of a capture line: "09:43:53.433".
    ///
    /// The capture carries no year, so the result is the time of day only.
    public static func timeOfDay(from token: String) -> TimeInterval? {
        let parts = token.split(separator: ":")
        guard parts.count == 3,
              let hours = Double(parts[0]),
              let minutes = Double(parts[1]) else { return nil }
        let seconds = Double(parts[2]) ?? 0
        return hours * 3600 + minutes * 60 + seconds
    }

    /// Parses a whole capture file, skipping every line that is not a packet.
    public static func parse(text: String) -> [HCIPacket] {
        text.split(separator: "\n", omittingEmptySubsequences: false).compactMap { parse(line: String($0)) }
    }

    /// Turns Apple's nhdr record into a plain HCI packet when possible.
    ///
    /// The nhdr layout of an ACL record is
    ///
    ///     [0]      connection handle
    ///     [1]      HCI packet boundary flags
    ///     [2..3]   HCI data length
    ///     [4..5]   L2CAP length
    ///     [6..7]   L2CAP channel id
    ///     [8..]    payload
    ///
    /// The first byte is **the connection handle**, not a fixed record type.
    /// It was 0x5C in the capture of the morning and 0x4B in the one of the
    /// evening - the handle changes with every session - so the record is
    /// recognised by its self consistent lengths instead: the HCI data
    /// length always is the L2CAP length plus the four byte L2CAP header.
    ///
    /// ACL records become
    ///
    ///     0x02 | handle + packet boundary flags (u16 LE) | length (u16 LE) | payload
    ///
    /// Everything else is kept as it is, so the caller can still look at it.
    ///
    /// The function is idempotent: a packet that already is a plain HCI ACL
    /// packet is returned unchanged, so it does not matter whether it was
    /// normalised once or twice.
    public static func normalize(_ bytes: [UInt8], connectionHandle: UInt16? = nil) -> [UInt8] {
        // Already a plain HCI ACL packet?  Its length field sits at [3..4]
        // and the packet is exactly five bytes longer than its payload.
        if bytes.count >= 5, bytes[0] == 0x02 {
            let plainLength = Int(bytes[3]) | (Int(bytes[4]) << 8)
            if bytes.count == plainLength + 5 { return bytes }
        }

        guard bytes.count > 8 else { return bytes }

        let dataLength = Int(bytes[2]) | (Int(bytes[3]) << 8)
        let l2capLength = Int(bytes[4]) | (Int(bytes[5]) << 8)
        let channelID = UInt16(bytes[6]) | (UInt16(bytes[7]) << 8)

        // Self consistency: HCI data length = L2CAP header + L2CAP payload.
        // That holds for a record that carries a whole L2CAP PDU.
        let carriesWholePDU = dataLength == l2capLength + 4
            && l2capLength >= 4
            && l2capLength <= 4096
            && channelID <= 0x00FF

        // A fragment of a larger L2CAP PDU has no L2CAP header of its own:
        // the voice frames of the A1962 arrive as four fragments of 27 bytes
        // each, and the first of them states a length of 104.  Such a record
        // can only be recognised by its own length - it is exactly its HCI
        // data length - plus the handle column of the capture when it is
        // known.  Before this rule existed every fragment was dropped, and
        // with it the whole voice stream of the remote.
        // Both shapes have to look like an ACL record, not only the fragment:
        // the records that carry a whole PDU are the ones that arrive in every
        // capture, and a single record that is mistaken for one leaves the
        // reassembler of that connection out of sync for good.
        //
        //   * the connection handle of the capture has to be non zero and its
        //     low byte has to be the first byte of the record,
        //   * an ACL record carries the packet boundary flags in the upper
        //     nibble of its second byte and zero below it; an event or command
        //     record does not.
        let handleMatches = connectionHandle.map { $0 != 0 && UInt8(truncatingIfNeeded: $0) == bytes[0] } ?? true
        let looksLikeACL = bytes[1] & 0x0F == 0
        let isFragmentShape = dataLength > 0
            && dataLength <= 4096 + 4
            && bytes.count == 4 + dataLength

        guard (carriesWholePDU || isFragmentShape), handleMatches, looksLikeACL else { return bytes }

        // The L2CAP header stays in front of the payload, a plain HCI ACL
        // packet carries it as well.
        let payload: [UInt8]
        if carriesWholePDU {
            payload = Array(bytes[4...])
            guard payload.count >= l2capLength + 4 else { return bytes }
        } else {
            payload = Array(bytes[4..<(4 + dataLength)])
        }

        var packet: [UInt8] = [0x02]
        // The handle comes from the capture column when it is known, the
        // first byte of the record otherwise.
        let handle = connectionHandle ?? UInt16(bytes[0])
        // The packet boundary flags live in the upper nibble of Apple's byte.
        let flags = UInt16((bytes[1] >> 4) & 0x03)
        let handleAndFlags = (flags << 12) | (handle & 0x0FFF)
        packet.append(UInt8(handleAndFlags & 0xFF))
        packet.append(UInt8((handleAndFlags >> 8) & 0xFF))
        packet.append(UInt8(dataLength & 0xFF))
        packet.append(UInt8((dataLength >> 8) & 0xFF))
        packet.append(contentsOf: payload)
        return packet
    }
}

/// Wire format used between the privileged capture daemon and the app.
///
/// One record is
///
///     byte  0      direction (0 = recv, 1 = send)
///     bytes 1...2  connection handle, little endian
///     byte  3      device name length
///     bytes 4...   device name, UTF-8
///     bytes n...n  payload length, little endian (u32)
///     bytes n+4..  the raw HCI packet
public enum HCIFrameCodec {
    public static let headerLength = 9
    /// Marks the current record layout. Records without it are read as the
    /// first layout, which had no device name.
    public static let magic: UInt8 = 0xA1

    public static func encode(_ packet: HCIPacket) -> Data {
        let name = Array(packet.deviceName.utf8.prefix(255))
        let payload = HCIFrameCodec.payload(for: packet)
        var data = Data(capacity: headerLength + name.count + payload.count)
        data.append(packet.direction == .send ? 1 : 0)
        data.append(UInt8(packet.connectionHandle & 0xFF))
        data.append(UInt8((packet.connectionHandle >> 8) & 0xFF))
        data.append(magic)
        data.append(UInt8(name.count))
        data.append(contentsOf: name)
        let length = UInt32(payload.count)
        data.append(UInt8(length & 0xFF))
        data.append(UInt8((length >> 8) & 0xFF))
        data.append(UInt8((length >> 16) & 0xFF))
        data.append(UInt8((length >> 24) & 0xFF))
        data.append(contentsOf: payload)
        return data
    }

    /// Decodes one record. Returns nil when more bytes are needed.
    public static func decode(_ data: Data) -> (packet: HCIPacket, consumed: Int)? {
        decode(data, at: 0)
    }

    /// Decodes the record that starts at `offset` inside `data`.
    ///
    /// The bytes are read where they are: a buffer that holds many records
    /// does not have to be copied for every one of them, and a buffer that
    /// holds the tail of a record does not have to be copied at all.
    ///
    /// The offset is counted from the first byte of `data`, so the record
    /// that is read is the same one `decode(_:)` would read from the
    /// suffix that starts there.
    ///
    /// Returns nil when more bytes are needed - also when the record is
    /// shorter than its own header.
    public static func decode(_ data: Data, at offset: Int) -> (packet: HCIPacket, consumed: Int)? {
        // A negative offset is not a position inside the buffer: reading
        // there would run in front of it.  A record that starts before the
        // buffer is not there, so nothing is decoded - the same answer the
        // decoder gives for a record that is too short.
        guard offset >= 0 else { return nil }
        let available = data.count - offset
        guard available >= 4 else { return nil }
        return data.withUnsafeBytes { raw -> (packet: HCIPacket, consumed: Int)? in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return nil }
            let direction: HCIPacket.Direction = base[offset] == 1 ? .send : .recv
            let handle = UInt16(base[offset + 1]) | (UInt16(base[offset + 2]) << 8)

            if base[offset + 3] == magic {
                // The name length is the byte behind the magic: without it
                // the record cannot be read at all.
                guard available >= 5 else { return nil }
                let nameLength = Int(base[offset + 4])
                let lengthBase = 5 + nameLength
                guard available >= lengthBase + 4 else { return nil }
                let length = Int(UInt32(base[offset + lengthBase])
                    | (UInt32(base[offset + lengthBase + 1]) << 8)
                    | (UInt32(base[offset + lengthBase + 2]) << 16)
                    | (UInt32(base[offset + lengthBase + 3]) << 24))
                guard available >= lengthBase + 4 + length else { return nil }
                let name = String(decoding: UnsafeBufferPointer(start: base + offset + 5,
                                                               count: nameLength),
                                  as: UTF8.self)
                let payload = Array(UnsafeBufferPointer(start: base + offset + lengthBase + 4,
                                                        count: length))
                return (HCIPacket(direction: direction,
                                  connectionHandle: handle,
                                  deviceName: name,
                                  bytes: payload),
                        lengthBase + 4 + length)
            }

            // First record layout: direction, handle and a plain length field.
            // The length field is four bytes wide, so a record that is
            // shorter than that cannot be read yet.
            guard available >= 7 else { return nil }
            let length = Int(UInt32(base[offset + 3])
                | (UInt32(base[offset + 4]) << 8)
                | (UInt32(base[offset + 5]) << 16)
                | (UInt32(base[offset + 6]) << 24))
            guard available >= 7 + length else { return nil }
            let payload = Array(UnsafeBufferPointer(start: base + offset + 7, count: length))
            return (HCIPacket(direction: direction,
                              connectionHandle: handle,
                              bytes: payload),
                    7 + length)
        }
    }

    /// The bytes that go on the wire for a packet.
    ///
    /// Kept separate so the daemon can record exactly what the parser saw.
    private static func payload(for packet: HCIPacket) -> [UInt8] {
        packet.bytes
    }
}
