import Foundation

/// One Opus packet of the voice stream of the A1962 (feature D2).
///
/// The remote sends its microphone as ATT notifications on the same attribute
/// handle as the touch surface. A notification that carries audio
/// is 101 bytes long and looks like
///
///     10 <flags> <field u16 LE> <sequence u16 LE> <length> <0xB8> <payload…>
///
/// * `0x10` is the report id of a voice frame; the touch reports use 0x01
///   (one contact), 0x02 (two contacts) and 0x03.
/// * `length` is the size of the Opus packet that follows it, the 0xB8
///   included: 0xB8 is the Opus TOC of a CELT wideband (16 kHz) 20 ms mono
///   frame with a single frame in the packet.
/// * The bytes after the packet are not part of it.  The reference implementation
///   stops at the first packet and so does this parser; `trailingBytes`
///   records how much was left over.
///
/// `flags` and `field` are carried through unchanged.  The reference
/// application does not interpret them either - it validates the length, the
/// TOC and that the packet fits, and nothing else - so their meaning stays
/// undocumented here instead of being guessed.
public struct A1962VoicePacket: Equatable, Sendable {

    /// The sequence number of the frame inside its session.
    ///
    /// It counts up by one per notification and starts again at zero with
    /// every new session, so it tells two sessions apart.
    public let sequence: UInt16

    /// The flags byte of the frame header, passed through.
    public let flags: UInt8

    /// The 16 bit field of the frame header, passed through.
    public let field: UInt16

    /// The Opus packet, TOC included.
    public let opus: [UInt8]

    /// How many bytes of the notification follow the packet.
    public let trailingBytes: Int

    public init(sequence: UInt16,
                flags: UInt8,
                field: UInt16,
                opus: [UInt8],
                trailingBytes: Int) {
        self.sequence = sequence
        self.flags = flags
        self.field = field
        self.opus = opus
        self.trailingBytes = trailingBytes
    }
}

/// What the voice stream of the remote reported.
public enum A1962VoiceEvent: Equatable, Sendable {

    /// The two byte notification `00 10` that opens a voice session.
    case start

    /// The two byte notification `10 00` that closes a voice session.
    case end

    /// One audio frame.
    case packet(A1962VoicePacket)

    /// A two byte notification that is neither marker.
    ///
    /// The remote sends a handful of them around a session (00 00, 00 20,
    /// 00 80, 00 01, 00 02, 00 04, 00 08).  They are surfaced instead of
    /// being dropped, so a capture can be read completely.
    case status(UInt16)

    /// Whether the event carries audio.
    public var isPacket: Bool {
        if case .packet = self { return true }
        return false
    }
}

/// Turns the reports of the A1962 into voice events.
///
/// The rules are the ones of the reference implementation, which were recovered
/// from its binary and then confirmed on a real capture of two voice sessions
/// (108 packets, every one of them a 0xB8 Opus packet that decodes):
///
///   * a notification of exactly two bytes is a marker or a status value,
///   * a notification of at least eight bytes whose first byte is 0x10 is a
///     voice frame; the byte after the six byte header must not be zero, the
///     byte after that must be 0xB8, and the packet must fit into what is
///     left of the notification.
///
/// Everything else - above all the touch reports - is not a voice event and
/// returns nil.
public enum A1962VoiceParser {

    /// The attribute handle that carries both the touch and the voice
    /// notifications of the A1962.
    public static let attributeHandle: UInt16 = 0x0023

    /// The report id of a voice frame.
    public static let voiceReportID: UInt8 = 0x10

    /// The Opus TOC every voice packet starts with: CELT, wideband (16 kHz),
    /// 20 ms, mono, one frame in the packet.
    public static let opusTOC: UInt8 = 0xB8

    /// `00 10` as a little endian 16 bit value: the session starts.
    public static let startMarker: UInt16 = 0x1000

    /// `10 00` as a little endian 16 bit value: the session ends.
    public static let endMarker: UInt16 = 0x0010

    /// Report id, flags, field and sequence number.
    public static let headerLength = 6

    /// Why a report that looks like a voice frame is not one, or nil when it
    /// is a voice event or not a voice frame at all.
    ///
    /// A frame that arrives and is refused here is audio this app threw away,
    /// which is not the same as a frame that never came: the first is ours to
    /// fix, the second is not.
    public static func rejection(of report: HIDReport) -> String? {
        guard report.attributeHandle == attributeHandle else { return nil }
        let value = report.payload
        // The two byte markers are events of their own.
        guard value.count != 2, value.first == voiceReportID else { return nil }
        guard value.count >= headerLength + 2 else { return "only \(value.count) bytes" }
        let body = Array(value[headerLength...])
        let length = Int(body[0])
        if length == 0 { return "an empty Opus packet" }
        if body[1] != opusTOC { return String(format: "TOC 0x%02X instead of 0x%02X", body[1], opusTOC) }
        if body.count - 1 < length {
            return "the packet is \(length) bytes but only \(body.count - 1) arrived"
        }
        return nil
    }

    /// The voice event a report carries, or nil when it is not a voice
    /// report.
    public static func event(for report: HIDReport) -> A1962VoiceEvent? {
        guard report.attributeHandle == attributeHandle else { return nil }
        let value = report.payload

        if value.count == 2 {
            let code = UInt16(value[0]) | (UInt16(value[1]) << 8)
            switch code {
            case startMarker: return .start
            case endMarker: return .end
            default: return .status(code)
            }
        }

        guard value.count >= headerLength + 2, value[0] == voiceReportID else { return nil }

        let flags = value[1]
        let field = UInt16(value[2]) | (UInt16(value[3]) << 8)
        let sequence = UInt16(value[4]) | (UInt16(value[5]) << 8)
        let body = Array(value[headerLength...])

        let length = Int(body[0])
        guard length > 0,
              body[1] == opusTOC,
              body.count - 1 >= length else { return nil }

        let opus = Array(body[1..<(1 + length)])
        return .packet(A1962VoicePacket(sequence: sequence,
                                        flags: flags,
                                        field: field,
                                        opus: opus,
                                        trailingBytes: body.count - 1 - length))
    }
}

/// Collects the voice events of a capture.
///
/// The state is deliberately small: a session counter, the sequence number
/// that is expected next and the events themselves.  A session starts at a
/// start marker or when the sequence number starts over, which is what the
/// remote does when the Siri key is pressed again.
public struct A1962VoiceCollector {

    /// One voice session: its markers, its packets and how many frames the
    /// remote sent.
    public struct Session: Equatable, Sendable {
        public var packets: [A1962VoicePacket] = []
        public var started = false
        public var ended = false
    }

    public private(set) var sessions: [Session] = []
    public private(set) var statusValues: [UInt16] = []

    private var lastSequence: UInt16?

    public init() {}

    /// Feeds one event and returns the session it belongs to.
    @discardableResult
    public mutating func consume(_ event: A1962VoiceEvent) -> Int {
        switch event {
        case .start:
            sessions.append(Session(started: true))
            lastSequence = nil
        case .end:
            if sessions.isEmpty { sessions.append(Session()) }
            sessions[sessions.count - 1].ended = true
            // Whatever arrives after the end marker belongs to the next
            // session, even when the remote keeps counting up.
            lastSequence = nil
        case let .status(code):
            statusValues.append(code)
        case let .packet(packet):
            if let last = lastSequence, packet.sequence <= last {
                // The sequence number started over: a new session.
                sessions.append(Session())
            } else if sessions.last?.ended == true {
                // The session was closed by its end marker.
                sessions.append(Session())
            }
            if sessions.isEmpty { sessions.append(Session()) }
            sessions[sessions.count - 1].packets.append(packet)
            lastSequence = packet.sequence
        }
        return max(0, sessions.count - 1)
    }

    /// Every packet of every session, in the order they arrived.
    public var packets: [A1962VoicePacket] { sessions.flatMap(\.packets) }

    public mutating func reset() {
        sessions.removeAll()
        statusValues.removeAll()
        lastSequence = nil
    }
}
