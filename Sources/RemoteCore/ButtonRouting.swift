import Foundation

/// Which handler owns a button press.
///
/// The Siri button belongs to the Typeless mode while that mode is switched
/// on, and the Menu button closes an open session; everything else belongs to
/// the mapping, the gestures and the combinations.
public enum ButtonOwner: Sendable, Equatable {
    case typeless
    case closeTypeless
    case mapping
}

public enum ButtonRouting {

    /// - Parameters:
    ///   - typelessEnabled: whether the Typeless mode is switched on.
    ///   - sessionOpen: whether a Typeless session is open right now.
    public static func owner(for button: RemoteButton,
                             pressed: Bool,
                             typelessEnabled: Bool,
                             sessionOpen: Bool) -> ButtonOwner {
        // Both edges of the Siri button belong to the session: it counts
        // presses and measures how long they are held.
        if typelessEnabled, button == .siri { return .typeless }
        // Only the press of Menu closes a session.  That press never reaches
        // the gesture recognizer, so the release that follows finds no press
        // to complete and the Menu action stays silent: while a session is
        // open, Menu only cancels.
        if sessionOpen, button == .menu, pressed { return .closeTypeless }
        return .mapping
    }
}
