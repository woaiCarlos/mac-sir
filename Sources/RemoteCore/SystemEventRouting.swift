import Foundation

/// The media keys a system defined event can carry.
///
/// macOS does not deliver volume or play / pause as keyboard events: they
/// arrive as system defined events (type 14, subtype 8) whose `data1` holds
/// an `NX_KEYTYPE` code in its upper 16 bits.  The table below is the one the
/// original application uses in
/// `MediaKeyInterceptor.mediaKeyType(forSystemDefinedCode:)`, including the
/// two transport aliases `NX_KEYTYPE_FAST` (19) and `NX_KEYTYPE_REWIND` (20),
/// which it reports as next and previous.
public enum SystemMediaKeyCode {

    /// `NX_KEYTYPE_SOUND_UP`
    public static let soundUp = 0
    /// `NX_KEYTYPE_SOUND_DOWN`
    public static let soundDown = 1
    /// `NX_KEYTYPE_MUTE`
    public static let mute = 7
    /// `NX_KEYTYPE_PLAY`
    public static let play = 16
    /// `NX_KEYTYPE_NEXT`
    public static let next = 17
    /// `NX_KEYTYPE_PREVIOUS`
    public static let previous = 18
    /// `NX_KEYTYPE_FAST` - the reference treats it as next.
    public static let fast = 19
    /// `NX_KEYTYPE_REWIND` - the reference treats it as previous.
    public static let rewind = 20

    /// The media key a system defined code stands for, or nil when the code
    /// is not a media key.
    public static func mediaKey(forSystemDefinedCode code: Int) -> MediaKey? {
        switch code {
        case soundUp: return .volumeUp
        case soundDown: return .volumeDown
        case mute: return .mute
        case play: return .playPause
        case next, fast: return .next
        case previous, rewind: return .previous
        default: return nil
        }
    }

    /// The button of the remote that makes macOS produce this media key.
    ///
    /// Only the buttons a remote can really send matter: an event of a key
    /// the remote cannot send is never swallowed, so the media keys of the
    /// Mac keyboard keep working.
    public static func button(for key: MediaKey) -> RemoteButton {
        switch key {
        case .volumeUp: return .volumeUp
        case .volumeDown: return .volumeDown
        case .mute: return .mute
        case .playPause: return .playPause
        case .next: return .fastForward
        case .previous: return .rewind
        }
    }
}

/// What an intercepted event is, without any CoreGraphics type in it, so the
/// decision can be checked without an event tap.
public enum SystemEventKind: Sendable, Equatable {
    /// A key down or key up with its virtual key code.
    case key(code: Int, pressed: Bool)
    /// A system defined event with its subtype and `data1`.
    case systemDefined(subtype: Int, data1: Int)
}

/// One event as the router sees it.
public struct SystemEventDescription: Sendable, Equatable {

    public var kind: SystemEventKind
    /// `kCGEventSourceUserData` of the event.  What this app injects itself
    /// carries `InputInjector.ownEventTag` and is never swallowed.
    public var userData: Int64

    public init(kind: SystemEventKind, userData: Int64 = 0) {
        self.kind = kind
        self.userData = userData
    }
}

/// Decides which system events the app swallows.
///
/// The rule is the one the reference implementation uses in
/// `InputRoutingState.media(_:pressed:now:)`: a system event belongs to the
/// remote when the HID stack reported the matching button less than a second
/// ago.  Everything else - the media keys of the Mac keyboard, the power
/// button of the Mac - passes untouched.
///
/// The media keys of the remote are always swallowed: the mapping of the app
/// already performs the action, and macOS would otherwise do it a second
/// time.  The A1962 has no power key, so no power event is ever swallowed.
public struct SystemEventRouter: Sendable {

    /// How long after the remote reported a button its system event still
    /// counts as its own.  The reference compares against one second.
    public static let recencyWindow: TimeInterval = 1.0

    /// `NX_SUBTYPE_AUX_CONTROL` - media keys travel in this subtype.
    public static let auxControlSubtype = 8
    /// `NX_KEYDOWN` in the second byte of `data1`.
    public static let keyDownFlags = 0xA
    /// `NX_KEYUP` in the second byte of `data1`.
    public static let keyUpFlags = 0xB

    /// The tag `InputInjector` writes into the events it injects.
    public var ownEventTag: Int64

    private var lastSeen: [RemoteButton: TimeInterval] = [:]

    public init(ownEventTag: Int64 = InputInjector.ownEventTag) {
        self.ownEventTag = ownEventTag
    }

    /// Remembers that the remote reported a button.
    ///
    /// Both edges are remembered: a long press keeps its release inside the
    /// window, because the release itself refreshes the entry.
    public mutating func note(button: RemoteButton, at time: TimeInterval) {
        lastSeen[button] = time
    }

    /// Forgets every button, so a reconnected remote starts clean.
    public mutating func reset() {
        lastSeen.removeAll()
    }

    /// Whether the remote reported the button within the window.
    public func isRecent(_ button: RemoteButton, now: TimeInterval) -> Bool {
        guard let seen = lastSeen[button] else { return false }
        return now - seen < Self.recencyWindow
    }

    /// Whether the app swallows the event instead of letting macOS act on it.
    public func shouldSuppress(_ event: SystemEventDescription, now: TimeInterval) -> Bool {
        // What this app injected itself was already decided by the mapping;
        // swallowing it would lose the action altogether.
        guard event.userData != ownEventTag else { return false }

        switch event.kind {
        case .key:
            // The A1962 sends no keyboard keys, so no key event belongs to
            // the remote - the power button of the Mac keeps working.
            return false

        case let .systemDefined(subtype, data1):
            guard subtype == Self.auxControlSubtype else { return false }
            // The second byte says whether it is a key down or a key up;
            // other values are not key events at all.
            let flags = (data1 >> 8) & 0xFF
            guard flags == Self.keyDownFlags || flags == Self.keyUpFlags else { return false }
            let code = data1 >> 16
            guard let key = SystemMediaKeyCode.mediaKey(forSystemDefinedCode: code) else { return false }
            return isRecent(SystemMediaKeyCode.button(for: key), now: now)
        }
    }
}
