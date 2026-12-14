import CoreGraphics
import Foundation

/// The keyboard shortcuts of the Typeless application on macOS.
///
/// Typeless is a separate program that listens to its own shortcuts, so the
/// remote only has to press them.  The defaults of the macOS version are Fn
/// for dictation, Fn + Left Shift for translation and Fn + Space for "ask
/// anything"; they can be changed in the settings of Typeless, and this type
/// is where that would be changed too.
public enum TypelessShortcut {

    /// The virtual key code of Fn.
    public static let functionKey: CGKeyCode = 0x3F
    /// The virtual key code of the left Shift key.
    public static let leftShiftKey: CGKeyCode = 0x38
    /// The virtual key code of Space.
    public static let spaceKey: CGKeyCode = 0x31

    /// The keys that go down together to start a mode.
    public static func keys(for mode: TypelessMode) -> [CGKeyCode] {
        switch mode {
        case .dictate: return [functionKey]
        case .translate: return [functionKey, leftShiftKey]
        case .ask: return [functionKey, spaceKey]
        }
    }

    /// The events that press the shortcut of a mode down.
    public static func pressEvents(for mode: TypelessMode) -> [CGEvent] {
        switch mode {
        case .dictate, .translate:
            return InputInjector.modifierKeyEvents(keyCodes: keys(for: mode), pressed: true)
        case .ask:
            // The modifier goes down first, then the key with its flag.
            return InputInjector.modifierKeyEvents(keyCodes: [functionKey], pressed: true)
                + InputInjector.keyEvents(code: spaceKey,
                                          modifiers: [.function],
                                          pressed: true,
                                          originalModifierKeys: false)
        }
    }

    /// The events that release the shortcut of a mode again.
    public static func releaseEvents(for mode: TypelessMode) -> [CGEvent] {
        switch mode {
        case .dictate, .translate:
            return InputInjector.modifierKeyEvents(keyCodes: keys(for: mode), pressed: false)
        case .ask:
            // The release of a shortcut walks the modifier keys back as well,
            // so the key up is all this needs.
            return InputInjector.keyEvents(code: spaceKey,
                                           modifiers: [.function],
                                           pressed: false,
                                           originalModifierKeys: false)
        }
    }

    /// The events of the main shortcut, which is what Typeless expects to
    /// finish a session and insert the text - in every mode.
    public static func finishEvents() -> [CGEvent] {
        InputInjector.modifierKeyEvents(keyCodes: [functionKey], pressed: true)
            + InputInjector.modifierKeyEvents(keyCodes: [functionKey], pressed: false)
    }
}

/// Turns the presses of one button into the shortcuts of the Typeless
/// application.
///
/// Two limits meet here: the remote only streams its microphone while the
/// button is held, and Typeless only listens after its shortcut was pressed.
/// The controller puts the two together without keeping any state about a
/// session - a session lives inside Typeless, and what it does there is not
/// something this app can see or should guess at:
///
///   * one, two or three **short** presses name the mode, and once no further
///     press came its shortcut is pressed, so Typeless starts listening,
///   * a **hold** is the user speaking: the audio of the remote has to flow,
///   * the **release** of that hold presses the main shortcut, which is what
///     Typeless expects to finish a session and insert the text.
///
/// Nothing here asks whether a session is open.  A mode that was given up
/// inside Typeless leaves no trace here, and the next press works as it did
/// the first time.
///
/// The controller is pure: it takes press and release edges plus a clock and
/// returns the effects the app has to perform, so the whole interaction can be
/// tested without a remote, a microphone or a timer.
public struct TypelessShortcutController {

    public enum Effect: Equatable, Sendable {
        /// Press the shortcut of the mode: Typeless starts listening.
        case invoke(TypelessMode)
        /// The user is speaking: the audio of the remote has to flow.
        case captureBegan
        /// The user stopped speaking.
        case captureEnded
        /// Press the main shortcut: Typeless finishes and inserts the text.
        case commit
    }

    public struct Configuration: Sendable, Equatable {

        /// How long the controller waits for the next short press.
        public var countingWindow: TimeInterval
        /// How long a press has to last to count as "hold to speak".
        public var holdThreshold: TimeInterval

        public init(countingWindow: TimeInterval = 0.45,
                    holdThreshold: TimeInterval = 0.35) {
            self.countingWindow = countingWindow
            self.holdThreshold = holdThreshold
        }
    }

    /// The short presses that are still being counted; zero when none are.
    public private(set) var presses = 0
    /// Whether the button is down right now.
    public private(set) var isDown = false
    public var configuration: Configuration

    private var downSince: TimeInterval = 0
    private var countingDeadline: TimeInterval = 0
    /// Whether the hold that is going on has already been announced.
    private var holdAnnounced = false

    public init(configuration: Configuration = Configuration()) {
        self.configuration = configuration
    }

    /// The mode a number of short presses stands for.
    public static func mode(for presses: Int) -> TypelessMode {
        TypelessController.mode(for: presses)
    }

    public mutating func handle(_ event: Event) -> [Effect] {
        var effects: [Effect] = []

        switch event {
        case let .press(at: time):
            // A repeated press edge while the button is down is not a press.
            guard !isDown else { return [] }
            isDown = true
            downSince = time
            holdAnnounced = false

        case let .release(at: time):
            guard isDown else { return [] }
            isDown = false
            if time - downSince >= configuration.holdThreshold {
                // A hold is the user speaking, and its release is what
                // finishes the session in Typeless.  It names no mode, so it
                // counts for nothing and whatever was being counted is over.
                effects.append(.captureEnded)
                effects.append(.commit)
                presses = 0
                countingDeadline = 0
            } else {
                // A short press names a mode; three of them are the last one.
                presses = min(presses + 1, 3)
                countingDeadline = time + configuration.countingWindow
            }

        case let .tick(at: time):
            if isDown, !holdAnnounced, time - downSince >= configuration.holdThreshold {
                holdAnnounced = true
                effects.append(.captureBegan)
            }
            if presses > 0, !isDown, time >= countingDeadline {
                effects.append(.invoke(Self.mode(for: presses)))
                presses = 0
            }
        }

        return effects
    }

    /// Forgets everything, for a remote that went away.
    public mutating func reset() {
        presses = 0
        isDown = false
        holdAnnounced = false
    }

    public enum Event: Equatable, Sendable {
        case press(at: TimeInterval)
        case release(at: TimeInterval)
        case tick(at: TimeInterval)
    }
}
