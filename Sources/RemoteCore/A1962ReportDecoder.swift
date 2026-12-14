import Foundation

/// Decoders for the A1962 vendor reports.
///
/// The A1962 exposes its touch surface as vendor HID reports on usage page
/// 0xFF00 / usage 0x10.  They are read straight from the macOS HID stack by
/// A1962InputReportSource, without any privileged capture.
///
/// Caution: whether the macOS HID stack hands the vendor reports to a client
/// has **not** been measured on the device yet (the probe ran while no remote
/// was attached), so the privileged HCI route stays the verified one until it
/// is.
///
/// The layout below was confirmed against a real capture of the remote (1377
/// ATT notifications, 1369 of them 13 bytes long and 8 of them 20 bytes
/// long):
///
///     01 00 32 76 3B 09 40 8F C4 5B 09 04 62          one contact
///     02 00 32 7A 18 10 54 5B C0 95 43 03 09 49 1D 09 C0 B2 2E 84   two
///
///   0        report id, which doubles as the number of contacts
///   1        state flags, bit 7 = a finger is down
///   2        marker byte, always 0x32
///   3...5    counter / timestamp, not used by the reference
///   6...     one 7 byte window per contact
///              +0    axis A
///              +1    axis B, its low three bits refine axis A
///              +2    second axis
///              +3..5 24 bit contact identifier
///
/// Evidence level: every field below was checked against the two sample
/// frames, which come from a real capture.
public enum A1962ReportDecoder {

    /// Report ids of the touch reports.
    ///
    /// The vendor device of the remote declares two input reports (see the
    /// HID descriptor dump): report 1 carries one contact, report 2 carries
    /// two.  The first byte of a report value is the report id and it always
    /// equals the number of contacts, which is why the reports have to be
    /// told apart by their length and not by their id.
    public static let touchReportIDs: Set<UInt8> = [1, 2]

    /// Payload lengths the reference accepts for a touch report.
    public static let touchPayloadLengths: Set<Int> = [13, 20]
    /// Marker byte the reference requires at payload offset 2 of a touch report.
    public static let touchMarker: UInt8 = 0x32
    /// Offset of the first contact window inside a touch payload.
    public static let touchContactOffset = 6
    /// Size of one contact window inside a touch payload.
    public static let touchContactStride = 7

    /// One decoded touch report: the surface carries up to two contacts.
    public struct TouchReport: Equatable, Sendable {
        /// True while a finger is on the surface (bit 7 of payload byte 1).
        public let isPressed: Bool
        /// The contacts that are on the surface, in report order.
        public let contacts: [TouchContact]
    }

    // MARK: - Report id candidates

    /// The offsets inside a report value the reference tries.
    ///
    /// A1962TouchReportParser.candidateOffsets only accepts a
    /// buffer whose first byte is the report id.  It then hands back the two
    /// candidate offsets 0 and 1, so the payload parser is tried on the
    /// whole buffer and on the buffer without its report id byte.
    public static func candidateOffsets(reportID: UInt8, data: [UInt8]) -> [Int] {
        guard data.count >= 2, data[0] == reportID else { return [] }
        return [0, 1]
    }

    // MARK: - Touch

    /// Decodes a touch report whose report id is the first byte of the value.
    ///
    /// This is the form the BLE traffic carries: the report id is the first
    /// byte of the report value.  The reference tries the two candidate
    /// offsets of candidateOffsets, so a value that carries its report id is
    /// parsed as it is and once more without that byte.
    public static func decodeTouch(payload: [UInt8]) -> TouchReport? {
        guard let reportID = payload.first else { return nil }
        guard touchReportIDs.contains(reportID) else { return nil }
        for offset in candidateOffsets(reportID: reportID, data: payload) {
            guard offset < payload.count else { continue }
            // The payload is read where it is: a copy of the suffix of the
            // report was made for every offset that was tried.
            let report = payload.withUnsafeBytes { raw in
                decodeTouchPayloadCore(raw, count: payload.count - offset, base: offset, leading: nil)
            }
            if let report { return report }
        }
        return nil
    }

    /// Decodes a touch report whose report id is known separately.
    ///
    /// The HID stack hands the report id to the callback on its own, so the
    /// report value may or may not repeat it as its first byte.  Both forms
    /// are accepted.
    public static func decodeTouch(reportID: UInt8, payload: [UInt8]) -> TouchReport? {
        guard touchReportIDs.contains(reportID) else { return nil }
        if payload.first == reportID {
            return decodeTouch(payload: payload)
        }
        if let report = decodeTouchPayload(payload) { return report }
        // The value does not repeat its report id: the id stands in front of
        // the payload.  It is read as the byte in front of it instead of
        // being copied in front of it.
        return payload.withUnsafeBytes { raw in
            decodeTouchPayloadCore(raw, count: payload.count + 1, base: -1, leading: reportID)
        }
    }

    /// Parses one touch payload.
    ///
    /// This is the exact behaviour of A1962TouchReportParser.parsePayload
    ///.decodeContact:
    ///
    ///   * the payload must be 13 or 20 bytes long,
    ///   * byte 2 must be the marker 0x32,
    ///   * the number of contacts is the smaller of the count derived from
    ///     the payload length and the count the remote reports in byte 0,
    ///   * every contact is a 7 byte window starting at offset 6,
    ///   * axis 1 = ((A - (B & 7)) + ((B & 7) << 8) - 230) / 1472,
    ///   * axis 2 = ((C < 0 ? C : C + 255) - 188) / 104,
    ///   * both axes are clamped into 0...1,
    ///   * the finger is down when bit 7 of byte 1 is set.
    public static func decodeTouchPayload(_ payload: [UInt8]) -> TouchReport? {
        payload.withUnsafeBytes { raw in
            decodeTouchPayloadCore(raw, count: payload.count, base: 0, leading: nil)
        }
    }

    /// Decodes one touch payload that is read where it is.
    ///
    /// `base` is the place of the first byte of the payload inside `bytes`,
    /// and `leading` is the byte in front of it - the report id of a value
    /// that does not repeat it.  A payload that carries its report id has no
    /// leading byte, and its first byte is the one at `base`.
    ///
    /// `count` is the length of the payload as it is counted: the byte in
    /// front of it counts with it.
    private static func decodeTouchPayloadCore(_ bytes: UnsafeRawBufferPointer,
                                               count: Int,
                                               base: Int,
                                               leading: UInt8?) -> TouchReport? {
        guard touchPayloadLengths.contains(count) else { return nil }
        func byte(_ index: Int) -> UInt8 {
            if index == 0, let leading { return leading }
            return bytes[base + index]
        }
        guard byte(2) == touchMarker else { return nil }

        let maximum = maximumContactCount(forPayloadLength: count)
        let contactCount = min(maximum, Int(byte(0)))
        guard contactCount > 0 else { return nil }

        var contacts: [TouchContact] = []
        for index in 0..<contactCount {
            let offset = touchContactOffset + index * touchContactStride
            guard offset + touchContactStride <= count else { break }
            let a = byte(offset)
            let b = byte(offset + 1)
            let c = byte(offset + 2)

            let low = b & 0x07
            let combined = Int(a) - Int(low) + (Int(low) << 8)
            let first = Double(combined - 230) / 1472.0

            // Faithful to the reference arithmetic: when the signed byte is
            // negative the raw byte is kept, otherwise 255 is added.
            let rawByte = Int(c)
            let signedByte = Int(Int8(bitPattern: c))
            let adjusted = signedByte < 0 ? rawByte : (rawByte + 255)
            let second = Double(adjusted - 188) / 104.0

            // The reference combines the three identifier bytes as
            //   window[5] | window[3] << 8 | window[4] << 16
            //. The bytes themselves change
            // smoothly from frame to frame, so the value is an opaque
            // identifier for the reference and only used as such here.
            let contactID = UInt32(byte(offset + 5))
                | (UInt32(byte(offset + 3)) << 8)
                | (UInt32(byte(offset + 4)) << 16)

            // The reference keeps the three identifier bytes apart: the last
            // one is the state it filters on, the other two are the sizes it
            // turns into a pressure.
            contacts.append(TouchContact(horizontal: clamp(first),
                                         vertical: clamp(second),
                                         contactID: contactID,
                                         state: byte(offset + 5),
                                         size1: byte(offset + 3),
                                         size2: byte(offset + 4)))
        }

        guard !contacts.isEmpty else { return nil }
        return TouchReport(isPressed: (byte(1) & 0x80) != 0, contacts: contacts)
    }

    /// The maximum number of contacts a payload of the given length can hold.
    ///
    /// Reproduces the arithmetic of the reference parser: it derives the
    /// capacity from the payload length and then takes the smaller of that
    /// and the contact count the remote reports.
    public static func maximumContactCount(forPayloadLength length: Int) -> Int {
        guard length >= 6 else { return 0 }
        var value = length - 6
        let scaled = ((value & 0xFF) * 0x25) >> 8
        value = (value - scaled) & 0xFE
        value = scaled + (value >> 1)
        return value >> 2
    }

    // MARK: - Helpers

    private static func clamp(_ value: Double) -> Double {
        if value < 0 { return 0 }
        return min(value, 1)
    }

}
