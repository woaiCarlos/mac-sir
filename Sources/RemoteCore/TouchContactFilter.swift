import Foundation

/// The contact filter of the reference (`the contact filter`).
///
/// A contact whose state byte is too low is not a finger: the remote keeps
/// reporting the last position for a moment after the finger left, and a
/// frame whose contacts are all dropped is the end of the touch.  That is
/// what the reference uses instead of a lift frame - the A1962 has none.
///
/// In the real capture of 9234 touch frames, 1055 frames carry only contacts
/// with a state of 4 or lower, in runs of up to fifteen frames; 205 of them
/// have both size bytes at zero.
public struct TouchContactFilter: Sendable, Equatable {

    /// Which contacts count as a finger.
    public enum Rule: Sendable, Equatable {
        /// Keep a contact whose state is greater than 4.  This is what the
        /// original uses by default.
        case strict
        /// Keep a contact whose state is at least 2 - the other setting of
        /// the reference, a little more forgiving.
        case lenient

        public func keeps(state: UInt8) -> Bool {
            switch self {
            case .strict: return state > 4
            case .lenient: return state >= 2
            }
        }
    }

    public var rule: Rule

    public init(rule: Rule = .strict) {
        self.rule = rule
    }

    /// Whether the contact counts as a finger.
    public func keeps(_ contact: TouchContact) -> Bool {
        rule.keeps(state: contact.state)
    }

    /// The contacts that count as fingers, in report order.
    public func kept(_ contacts: [TouchContact]) -> [TouchContact] {
        contacts.filter(keeps)
    }

    /// The first contact that counts as a finger, in report order.
    ///
    /// The same contact as `kept(_:).first`, without the array the filter
    /// would build on every frame.
    public func firstKept(_ contacts: [TouchContact]) -> TouchContact? {
        for contact in contacts where keeps(contact) { return contact }
        return nil
    }

    /// Whether the frame says that the finger is gone.
    ///
    /// A frame always carries at least one contact - the report id is the
    /// number of contacts - so "every contact was dropped" is the lift.
    public func isTouchEnd(_ contacts: [TouchContact]) -> Bool {
        !contacts.isEmpty && !contacts.contains(where: keeps)
    }
}
