import Foundation

/// One HID report extracted from the captured Bluetooth traffic.
public struct HIDReport: Equatable, Sendable {
    /// The report id carried in the first byte of the notification value.
    public let reportID: UInt8
    /// The complete report value, report id included.
    public let payload: [UInt8]
    /// The ATT attribute handle the notification came from.
    public let attributeHandle: UInt16

    public init(reportID: UInt8, payload: [UInt8], attributeHandle: UInt16) {
        self.reportID = reportID
        self.payload = payload
        self.attributeHandle = attributeHandle
    }
}

/// Rebuilds HID reports out of captured HCI ACL traffic.
///
/// Three layers have to be undone before a report shows up:
///  * HCI ACL fragmentation (a PDU may be split over several packets)
///  * L2CAP length framing
///  * ATT Handle Value Notification (the BLE equivalent of a HID report)
///
/// The reassembler is transport agnostic: it consumes raw HCI packets, so it
/// can be fed from a live capture or from a file recorded earlier.
public final class BLEHIDReassembler {

    /// L2CAP channel id of the ATT protocol.
    public static let attChannelID: UInt16 = 0x0004
    /// ATT opcode of a Handle Value Notification.
    public static let handleValueNotification: UInt8 = 0x1B
    /// ATT opcode of a Handle Value Indication.
    ///
    /// The reference implementation accepts notifications and indications alike on
    /// the voice path.  No capture of the A1962 carries an indication so far,
    /// but accepting it costs nothing and keeps the reassembler honest about
    /// what the ATT layer can deliver.
    public static let handleValueIndication: UInt8 = 0x1D
    /// Largest L2CAP payload that is still accepted as a header.
    public static let maximumL2CAPPayload = 4096

    /// ACL packets that have not been reassembled yet, per connection handle.
    private var aclBuffers: [UInt16: [UInt8]] = [:]

    /// Whether the stream may start in the middle of an L2CAP PDU.
    ///
    /// A capture that is joined while it runs - the app connects to a daemon
    /// that is already capturing - hands the reassembler the tail of a PDU
    /// it never saw the head of.  The length field of that tail is then read
    /// out of whatever bytes follow, and as long as it looks plausible the
    /// reassembler waits for bytes that will never come: every later packet
    /// is appended to the stale fragment and no report is ever produced
    /// again.  While this flag is set only a payload that carries a whole
    /// PDU is accepted, which puts the stream back on a boundary.
    private var needsResync = false

    /// How many packets may pass without a single report before the
    /// reassembler starts over.
    public static let resyncAfterPackets = 256
    private var packetsWithoutReport = 0

    /// How many packets the resync dropped because they continued a PDU
    /// whose head was never seen.
    public private(set) var resyncDropped = 0

    /// How many packets the resync accepted as the head of a PDU.
    public private(set) var resyncAccepted = 0

    /// How many packets carried each packet boundary flag value.
    public private(set) var boundaryCounts: [Int] = [0, 0, 0, 0]

    /// The first packets after a resync, described: what the reassembler
    /// saw, so a stream that produces no report can be told apart from one
    /// that carries nothing of interest.
    public private(set) var packetDiagnostics: [String] = []

    /// How many packets the diagnostic keeps.
    public static let maximumPacketDiagnostics = 12

    /// A one line summary of what the resync did.
    public var diagnostics: String {
        "resync accepted=\(resyncAccepted) dropped=\(resyncDropped) "
            + "boundaries=\(boundaryCounts) withoutReport=\(packetsWithoutReport)"
    }

    public init() {}

    /// Tells the reassembler that the stream it is about to see may start in
    /// the middle of a PDU.
    public func markResync() {
        aclBuffers.removeAll()
        needsResync = true
    }

    /// Feeds one captured packet and returns every report it completed.
    ///
    /// The packet is normalised first, so both plain HCI packets and the
    /// records of Apple's nhdr capture format can be fed in directly.
    public func consume(_ packet: HCIPacket) -> [HIDReport] {
        consumeTagged(packet).map(\.report)
    }

    /// Like `consume(_:)`, but says which connection every report belongs to.
    ///
    /// A caller that wants to drop the traffic of one device has to filter
    /// **here**, on the reports, and never before: a notification is
    /// reassembled from several packets, and a packet that is dropped before
    /// the reassembler leaves its buffer waiting for a fragment that never
    /// comes - the whole notification is lost, not just one device's share.
    public func consumeTagged(_ packet: HCIPacket) -> [(handle: UInt16, report: HIDReport)] {
        consumeTagged(PacketLoggerTextParser.normalize(packet.bytes,
                                                       connectionHandle: packet.connectionHandle))
    }

    /// Feeds one raw HCI packet.
    ///
    /// The reassembly is driven by the L2CAP length field and not by the
    /// packet boundary flags of the HCI header: an L2CAP PDU states its own
    /// length, so a PDU that was split over several HCI packets is rebuilt
    /// by appending the payload of every packet of that connection and
    /// taking the complete PDUs out of the stream.  The packet boundary
    /// flags are not reliable in every capture format - Apple's nhdr
    /// records for instance do not carry them at all.
    public func consume(_ bytes: [UInt8]) -> [HIDReport] {
        consumeTagged(bytes).map(\.report)
    }

    /// Like `consume(_:)` for raw bytes, but says which connection every
    /// report belongs to.
    public func consumeTagged(_ bytes: [UInt8]) -> [(handle: UInt16, report: HIDReport)] {
        guard bytes.count >= 5, bytes[0] == 0x02 else { return [] }

        let handleFlags = UInt16(bytes[1]) | (UInt16(bytes[2]) << 8)
        let handle = handleFlags & 0x0FFF
        let dataLength = Int(bytes[3]) | (Int(bytes[4]) << 8)
        let payload = Array(bytes[5...].prefix(dataLength))
        guard !payload.isEmpty else { return [] }

        // The packet boundary flags of the HCI header: 0 is the first
        // fragment of a PDU, 1 a continuation, 2 a whole PDU.  The capture
        // keeps them (an nhdr record carries them in its second byte), so a
        // continuation can be told from a packet that starts a PDU.
        let boundary = (handleFlags >> 12) & 0x3
        boundaryCounts[Int(boundary)] += 1

        if packetDiagnostics.count < Self.maximumPacketDiagnostics {
            let l2capLength = payload.count >= 2 ? Int(payload[0]) | (Int(payload[1]) << 8) : -1
            let channelID = payload.count >= 4 ? UInt16(payload[2]) | (UInt16(payload[3]) << 8) : 0
            let opcode = payload.count >= 5 ? payload[4] : 0
            let head = payload.prefix(10).map { String(format: "%02X", $0) }.joined(separator: " ")
            packetDiagnostics.append("handle=0x\(String(format: "%04X", handle)) boundary=\(boundary) "
                                     + "payload=\(payload.count) l2cap=\(l2capLength) "
                                     + "channel=0x\(String(format: "%04X", channelID)) "
                                     + "opcode=0x\(String(format: "%02X", opcode)) head=\(head)")
        }

        var buffer = aclBuffers[handle] ?? []
        packetsWithoutReport += 1

        if needsResync {
            // A continuation belongs to a PDU whose head this reassembler
            // never saw.  The flags of a capture are not reliable in every
            // format, so a packet that carries the head of an ATT
            // notification is accepted as well: that is the traffic this
            // reassembler exists for, and a fragment of it practically never
            // begins with an L2CAP header of the ATT channel followed by a
            // notification opcode.
            let startsNotification = Self.looksLikeATTNotification(payload)
            if boundary == 1, !startsNotification {
                resyncDropped += 1
                return []
            }
            if boundary != 0, boundary != 2, !startsNotification {
                // No boundary information at all: fall back to a payload
                // that is a whole PDU.
                guard payload.count >= 4 else {
                    resyncDropped += 1
                    return []
                }
                let length = Int(payload[0]) | (Int(payload[1]) << 8)
                guard length <= Self.maximumL2CAPPayload, 4 + length == payload.count else {
                    resyncDropped += 1
                    return []
                }
            }
            needsResync = false
            buffer.removeAll()
            resyncAccepted += 1
        }

        buffer.append(contentsOf: payload)

        var reports: [(handle: UInt16, report: HIDReport)] = []
        while buffer.count >= 4 {
            let l2capLength = Int(buffer[0]) | (Int(buffer[1]) << 8)
            let channelID = UInt16(buffer[2]) | (UInt16(buffer[3]) << 8)
            guard l2capLength <= Self.maximumL2CAPPayload else {
                // Not a plausible L2CAP header, the stream is out of sync.
                buffer.removeAll()
                break
            }
            guard buffer.count >= 4 + l2capLength else { break }
            let body = Array(buffer[4..<(4 + l2capLength)])
            buffer.removeFirst(4 + l2capLength)

            if channelID == Self.attChannelID {
                for report in Self.attentionReports(from: body) {
                    reports.append((handle: handle, report: report))
                }
            }
        }

        if !reports.isEmpty { packetsWithoutReport = 0 }

        if buffer.isEmpty {
            aclBuffers.removeValue(forKey: handle)
        } else {
            aclBuffers[handle] = buffer
        }

        // A buffer that keeps growing without ever completing a PDU is a
        // fragment whose rest never arrives: start over instead of waiting
        // for bytes that will not come.
        if !buffer.isEmpty, packetsWithoutReport > Self.resyncAfterPackets {
            markResync()
        }

        return reports
    }

    /// Drops all partially reassembled state.
    public func reset() {
        aclBuffers.removeAll()
    }

    /// Whether a payload carries the head of an L2CAP PDU of the ATT
    /// channel that starts with a Handle Value Notification or Indication.
    private static func looksLikeATTNotification(_ payload: [UInt8]) -> Bool {
        guard payload.count >= 5 else { return false }
        let length = Int(payload[0]) | (Int(payload[1]) << 8)
        let channelID = UInt16(payload[2]) | (UInt16(payload[3]) << 8)
        guard channelID == attChannelID, length <= maximumL2CAPPayload else { return false }
        return payload[4] == handleValueNotification || payload[4] == handleValueIndication
    }

    private static func attentionReports(from body: [UInt8]) -> [HIDReport] {
        guard body.count >= 3,
              body[0] == handleValueNotification || body[0] == handleValueIndication else { return [] }
        let attributeHandle = UInt16(body[1]) | (UInt16(body[2]) << 8)
        let value = Array(body[3...])
        guard let reportID = value.first else { return [] }
        return [HIDReport(reportID: reportID, payload: value, attributeHandle: attributeHandle)]
    }
}

/// Turns the reports of a BLE HID stream into application events.
public enum A1962ReportMapper {

    /// Decodes one report. Returns nil when the report is not a touch
    /// report of the remote.
    ///
    /// The reports are told apart by their length and not by their first
    /// byte: the first byte of a touch report is its report id, which
    /// equals the number of contacts, so it cannot select the decoder.
    public static func event(for report: HIDReport) -> RemoteEvent? {
        if A1962ReportDecoder.touchPayloadLengths.contains(report.payload.count) {
            guard let touch = A1962ReportDecoder.decodeTouch(payload: report.payload) else { return nil }
            // The surface reports up to two contacts, each with two axes.
            return .touch(TouchFrame(contacts: touch.contacts, isPressed: touch.isPressed))
        }
        return nil
    }
}
