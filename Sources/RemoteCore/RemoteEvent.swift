import Foundation

/// The single event type produced by every input source.
///
/// Keeping one type for all sources is what makes the rest of the app
/// independent of the transport: a source only has to translate its own
/// protocol into RemoteEvent.
public enum RemoteEvent: Sendable {
    /// A logical button changed state.
    ///
    /// The originating HID usage is carried along so a consumer can show the
    /// raw value and so a wrong mapping stays visible instead of hiding behind
    /// a plausible name.
    case button(RemoteButton, pressed: Bool, usage: HIDUsageKey)

    /// A button whose usage we do not recognise - kept so the UI can show it
    /// and the user can extend the map.
    case unrecognizedButton(usage: HIDUsageKey, pressed: Bool)

    /// A finger touching the touch surface.
    case touch(TouchFrame)
}

/// One touch contact on the remote surface, normalised to 0...1.
///
/// The A1962 surface reports up to two contacts at a time. Both axes come
/// out of the same report: the reference scales the first one by 1472 and the
/// second one by 104, both clamped into 0...1.
public struct TouchContact: Equatable, Sendable {
    /// First normalised axis of the contact.
    public let horizontal: Double
    /// Second normalised axis of the contact.
    public let vertical: Double
    /// The 24 bit contact identifier the remote assigns:
    /// `window[5] | window[3] << 8 | window[4] << 16`.
    public let contactID: UInt32
    /// The state byte of the contact (`window[5]`).
    ///
    /// The reference drops a contact whose state is 4 or lower, which is how
    /// it knows that the finger left the surface: the remote keeps reporting
    /// the last position for a moment, with a state that says "no finger".
    public let state: UInt8
    /// The first size byte of the contact (`window[3]`).
    public let size1: UInt8
    /// The second size byte of the contact (`window[4]`).
    public let size2: UInt8

    public init(horizontal: Double,
                vertical: Double,
                contactID: UInt32,
                state: UInt8 = 0,
                size1: UInt8 = 0,
                size2: UInt8 = 0) {
        self.horizontal = horizontal
        self.vertical = vertical
        self.contactID = contactID
        self.state = state
        self.size1 = size1
        self.size2 = size2
    }

    /// The pressure the reference derives from the two size bytes:
    /// `sqrt(max(size1 / 255, 1 / 255) * max(size2 / 255, 1 / 255))`.
    public var pressure: Double {
        let floor = 1.0 / 255.0
        let first = max(Double(size1) / 255.0, floor)
        let second = max(Double(size2) / 255.0, floor)
        return (first * second).squareRoot()
    }

    /// True when the contact carries no size at all, which the reference marks
    /// as a resting contact.
    public var isResting: Bool { size1 == 0 && size2 == 0 }
}

/// The touch state of the remote surface.
public struct TouchFrame: Equatable, Sendable {
    /// The contacts that are currently on the surface, in report order.
    public let contacts: [TouchContact]
    /// True while a finger is on the surface.
    public let isPressed: Bool

    public init(contacts: [TouchContact], isPressed: Bool) {
        self.contacts = contacts
        self.isPressed = isPressed
    }

    /// The contact the pointer logic should follow.
    public var primary: TouchContact? { contacts.first }
}

extension RemoteEvent: Equatable {
    public static func == (lhs: RemoteEvent, rhs: RemoteEvent) -> Bool {
        switch (lhs, rhs) {
        case let (.button(lb, lp, lu), .button(rb, rp, ru)):
            return lb == rb && lp == rp && lu == ru
        case let (.unrecognizedButton(lu, lp), .unrecognizedButton(ru, rp)):
            return lu == ru && lp == rp
        case let (.touch(l), .touch(r)):
            return l == r
        default:
            return false
        }
    }
}
