import Foundation

/// A drag that was started by a long press.
///
/// The long press of a button whose long press action is a mouse button
/// holds that mouse button down; from then on the touch surface drags
/// instead of moving the pointer freely, until the remote button is
/// released.  This type only remembers what is held, the injector does the
/// events.
public struct DragLock: Equatable, Sendable {

    /// The remote button that started the drag.
    public private(set) var button: RemoteButton?
    /// The mouse button that is held down.
    public private(set) var mouseButton: MouseButton?

    public init() {}

    /// True while a mouse button is held down for a drag.
    public var isActive: Bool { button != nil }

    /// Starts a drag.  A drag that is already running is replaced, the
    /// caller has to release the old mouse button itself.
    public mutating func begin(button: RemoteButton, mouseButton: MouseButton) {
        self.button = button
        self.mouseButton = mouseButton
    }

    /// Ends the drag when the given remote button is released.
    ///
    /// Returns the mouse button that has to be released, or nil when this
    /// release does not end a drag.
    public mutating func end(button released: RemoteButton) -> MouseButton? {
        guard button == released, let mouse = mouseButton else { return nil }
        self.button = nil
        self.mouseButton = nil
        return mouse
    }

    /// Ends the drag whatever button started it, for example when the
    /// remote disconnects while a button is held.
    public mutating func reset() -> MouseButton? {
        guard let mouse = mouseButton else { return nil }
        button = nil
        mouseButton = nil
        return mouse
    }
}
