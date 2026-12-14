import Foundation

/// A guided check of the buttons: which of them the app has seen, and with
/// which HID usage.
///
/// The command line has `--learn` for the same purpose; this is the session
/// the wizard window shows, and it is pure so the rules can be checked
/// without a remote.
public struct ButtonLearnSession {

    public struct Sighting {

        public let button: RemoteButton
        public let usage: HIDUsageKey
        public let pressed: Bool
        public let at: TimeInterval

        public init(button: RemoteButton, usage: HIDUsageKey, pressed: Bool, at: TimeInterval) {
            self.button = button
            self.usage = usage
            self.pressed = pressed
            self.at = at
        }
    }

    /// The buttons the wizard asks for, in the order the mapping page lists
    /// them.
    ///
    /// The A1962 has seven inputs, and those are the ones the mapping page
    /// offers: a button the remote can not send can never be seen, and a
    /// wizard that asks for one can never be finished.  The mute key and the
    /// power key are still recorded when they arrive - they are in the table
    /// of the usages - but they are not part of the check.
    public static let expected: [RemoteButton] = RemoteButton.a1962Inputs

    /// How many usages the app does not map are kept.
    public static let unknownLimit = 20

    public private(set) var sightings: [RemoteButton: Sighting] = [:]
    public private(set) var unknown: [Sighting] = []
    public private(set) var last: Sighting?

    public init() {}

    /// Records one button event.
    public mutating func note(button: RemoteButton, pressed: Bool, usage: HIDUsageKey, at time: TimeInterval) {
        let sighting = Sighting(button: button, usage: usage, pressed: pressed, at: time)
        last = sighting
        guard button != .unknown else {
            // A usage the app does not map is shown apart, so the user can
            // see that the remote sends more than the mapping knows.
            unknown.insert(sighting, at: 0)
            if unknown.count > Self.unknownLimit {
                unknown.removeLast(unknown.count - Self.unknownLimit)
            }
            return
        }
        sightings[button] = sighting
    }

    /// The usage a button was seen with.
    public func usage(for button: RemoteButton) -> HIDUsageKey? {
        sightings[button]?.usage
    }

    /// Whether a button has been seen.
    public func hasSeen(_ button: RemoteButton) -> Bool {
        sightings[button] != nil
    }

    public var seenCount: Int {
        sightings.count
    }

    /// How many of the expected buttons have been seen.
    ///
    /// The buttons that are not expected - the mute key and the power key -
    /// are counted by `seenCount`, but they do not bring the wizard closer
    /// to its end.
    public var seenExpectedCount: Int {
        Self.expected.reduce(0) { count, button in
            count + (sightings[button] == nil ? 0 : 1)
        }
    }

    public var isComplete: Bool {
        missing.isEmpty
    }

    /// The buttons that have not been seen yet.
    public var missing: [RemoteButton] {
        Self.expected.filter { sightings[$0] == nil }
    }

    public mutating func reset() {
        sightings.removeAll()
        unknown.removeAll()
        last = nil
    }
}
