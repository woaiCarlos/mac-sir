import CoreGraphics
import Foundation

/// What a click has to do about the application under the pointer.
///
/// macOS consumes the first click on a window of an application that is not
/// active to bring it to the front, so a press has to be preceded by an
/// activation.  Whether one is needed is decided here, apart from the window
/// list, so the rule can be checked without a window server.
public enum ClickActivationDecision: String, Sendable, Equatable {
    /// The application under the pointer has to be brought to the front.
    case activate
    /// It is in front already: the press can be posted right away.
    case alreadyActive
    /// The window is not a normal window - the Dock, the menu bar, an overlay
    /// above the normal layer: it handles its own clicks.
    case notActivatable
    /// No window of a normal layer is under the pointer.
    case noWindow
}

public enum ClickActivation {

    /// - Parameters:
    ///   - layer: the window layer, nil when the entry has none.
    ///   - isActive: whether the application of the window is in front.
    ///   - hasApplication: whether the window names a running application.
    public static func decide(layer: Int?,
                              isActive: Bool,
                              hasApplication: Bool) -> ClickActivationDecision {
        guard let layer else { return .noWindow }
        guard layer == 0 else { return .notActivatable }
        guard hasApplication else { return .noWindow }
        return isActive ? .alreadyActive : .activate
    }
}

/// The mouse buttons this app has pressed and not released yet.
///
/// A press whose release never arrives - the remote went away, the Mac woke,
/// a release frame was lost - leaves the button down in the state of the
/// system.  Every later press is then a press on a button that is already
/// down and its release only ends the stale one, so a click does nothing
/// until a real click has cleared it.  The ledger remembers what this app
/// pressed and the counter of the system presses at that moment, so a press
/// that is still down and that nobody else touched can be told from one the
/// user is holding with a real mouse.
public struct InjectedPressLedger: Sendable, Equatable {

    /// The buttons this app has pressed and not released.
    public private(set) var pressed: Set<MouseButton> = []
    /// The counter of the system presses when this app pressed the button.
    private var counters: [MouseButton: UInt32] = [:]

    public init() {}

    /// Notes a press or a release this app posted; `counter` is the number of
    /// presses of that button the system has seen.
    public mutating func note(button: MouseButton, pressed isPressed: Bool, counter: UInt32) {
        if isPressed {
            pressed.insert(button)
            counters[button] = counter
        } else {
            pressed.remove(button)
            counters[button] = nil
        }
    }

    /// Whether the button is down in the system because of a press of this
    /// app that never got its release.
    ///
    /// - Parameters:
    ///   - systemIsDown: whether the system reports the button as pressed.
    ///   - counter: the number of presses of that button the system has seen
    ///     now; a number that moved on means somebody else pressed it too.
    public func isStale(button: MouseButton, systemIsDown: Bool, counter: UInt32) -> Bool {
        guard pressed.contains(button), systemIsDown else { return false }
        guard let own = counters[button] else { return false }
        return own == counter
    }
}

/// The ledger of the injector, behind a lock: the injector is a value type
/// and its bookkeeping has to outlive every copy of it.
final class InjectedPressLedgerBox: @unchecked Sendable {

    private let lock = NSLock()
    private var ledger = InjectedPressLedger()

    func note(button: MouseButton, pressed: Bool, counter: UInt32) {
        lock.lock()
        defer { lock.unlock() }
        ledger.note(button: button, pressed: pressed, counter: counter)
    }

    func isStale(button: MouseButton, systemIsDown: Bool, counter: UInt32) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return ledger.isStale(button: button, systemIsDown: systemIsDown, counter: counter)
    }
}

/// The modifier flags this app has pressed and not released.
///
/// A shortcut whose release never comes - or one that posts a key up that
/// only carries the flags of its modifiers - leaves the modifier down in the
/// state of the system.  Every click that follows is then a modified click,
/// and a Command click does not bring a window to the front, so the click
/// looks dead until a real key or a real click has refreshed the flags from
/// the hardware.
public struct InjectedModifierLedger: Sendable, Equatable {

    /// The flags this app has pressed and not released.
    public private(set) var held: CGEventFlags = []

    public init() {}

    public mutating func note(pressed flags: CGEventFlags) {
        held.formUnion(flags)
    }

    public mutating func note(released flags: CGEventFlags) {
        held.subtract(flags)
    }

    /// The flags that are still set in the system because this app pressed
    /// them and never released them.
    public func staleFlags(system: CGEventFlags) -> CGEventFlags {
        held.intersection(system)
    }
}

/// The modifier ledger of the injector, behind a lock.
final class InjectedModifierLedgerBox: @unchecked Sendable {

    private let lock = NSLock()
    private var ledger = InjectedModifierLedger()

    func note(flags: CGEventFlags, pressed: Bool) {
        lock.lock()
        defer { lock.unlock() }
        if pressed { ledger.note(pressed: flags) } else { ledger.note(released: flags) }
    }

    func staleFlags(system: CGEventFlags) -> CGEventFlags {
        lock.lock()
        defer { lock.unlock() }
        return ledger.staleFlags(system: system)
    }

    /// The modifiers this app holds down on purpose right now.
    func heldFlags() -> CGEventFlags {
        lock.lock()
        defer { lock.unlock() }
        return ledger.held
    }
}
