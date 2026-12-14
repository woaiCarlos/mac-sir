import Foundation
import CoreGraphics
import AppKit

/// Turns actions into synthetic input events.
public struct InputInjector: Sendable {

    /// Called when an AppleScript fails, so the app can log it.
    public var onScriptError: (@Sendable (String) -> Void)?

    /// Whether a shortcut presses its modifier keys first, the way the
    /// original does; see `InjectionSettings`.  Off by default.
    public var usesOriginalModifierKeyEvents = false

    /// Whether the pointer stays on the screen it is on; see
    /// `PointerConfinement`.
    public var confinesPointerToDisplay = true

    /// Called right before a click, a scroll, a drag or a key is injected -
    /// not before a pointer movement.
    ///
    /// The app uses it to step out of the way for the moment of the
    /// injection: a posted event goes to the window under the pointer, and
    /// the windows of this app have to let it through.
    public var onInjection: (@Sendable () -> Void)?

    /// Called with what the injector had to do beyond posting an event: an
    /// application that had to be brought to the front and whether it got
    /// there, a press of this app that had to be released because its release
    /// never came.  The app writes it into its log.
    public var onDiagnostic: (@Sendable (String) -> Void)?

    public init() {}

    /// Marks the events this app injects.
    ///
    /// The interceptor of the system events has to tell what the remote
    /// triggered itself from what the mapping injected: both arrive as the
    /// same kind of event, and swallowing our own would lose the action.  The
    /// tag packs the ASCII bytes of "A1962" big-endian into one integer
    /// (0x41 0x31 0x39 0x36 0x32), a value no system event carries.
    public static let ownEventTag: Int64 = 0x4131_3936_32

    // MARK: - Events

    /// Builds the keyboard event for a key and its modifiers.
    ///
    /// The flags are only set when there is a modifier, which is what the
    /// first version did; a plain key must not carry stale flags.
    public static func keyboardEvent(code: CGKeyCode,
                                     modifiers: [ModifierKey],
                                     pressed: Bool) -> CGEvent? {
        guard let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: pressed) else { return nil }
        // CoreGraphics turns every modifier key code into a flagsChanged
        // event; the reference sets the type itself, so the function key and
        // caps lock stay key down / key up events.
        event.type = KeyboardModifierCapture.eventType(forKeyCode: code, isKeyDown: pressed)
        // Every event this app posts carries the tag in the
        // `kCGEventSourceUserData` field (0x2a); the tag
        // is what keeps the interceptor of the system events from swallowing
        // what the mapping injected - a keyboard power key would otherwise
        // look like the one macOS sent itself.
        event.setIntegerValueField(.eventSourceUserData, value: ownEventTag)
        if !modifiers.isEmpty {
            let flags = ModifierKey.eventFlags(for: modifiers)
            event.flags = flags
            // Only the press is noted here: the release of the modifiers
            // themselves is posted by `modifierKeyEvents`, and a modifier
            // whose release never came has to stay in the ledger.
            if pressed { noteModifiers(flags, pressed: true) }
        } else {
            // A plain key carries no modifier at all.  An event created from a
            // source inherits the modifiers the system believes to be held, and
            // a modifier another program left down would turn every key of the
            // remote into a modified one - a stuck Command turns a plain key
            // into Command-key.  What the key is meant to carry is decided
            // here, not by whatever the system happens to believe.
            event.flags = []
        }
        return event
    }

    /// The event of a key that repeats while it is held down.
    ///
    /// A real keyboard sends the key down again and marks the event as an
    /// autorepeat (`kCGKeyboardEventAutorepeat`, field 8); the modifiers stay
    /// down and are not pressed again.  Without that mark an application
    /// reads every event as a new press, so a held key would look like the
    /// key being tapped over and over.
    public static func keyboardRepeatEvent(code: CGKeyCode, modifiers: [ModifierKey]) -> CGEvent? {
        guard let event = keyboardEvent(code: code, modifiers: modifiers, pressed: true) else { return nil }
        event.setIntegerValueField(CGEventField(rawValue: 8)!, value: 1)
        return event
    }

    /// The events of a shortcut that consists of a key and its modifiers.
    ///
    /// Without `originalModifierKeys` this is one key event that carries the
    /// flags of the whole set.  With it the modifier keys come first, in the
    /// order of their flags and with the flags accumulating, then the key;
    /// the release walks back.  This app records no modifier key codes for
    /// such a shortcut, so the planner falls back to the canonical left keys
    /// and adds no device dependent side flags.
    public static func keyEvents(code: CGKeyCode,
                                 modifiers: [ModifierKey],
                                 pressed: Bool,
                                 originalModifierKeys: Bool) -> [CGEvent] {
        guard originalModifierKeys else {
            guard let event = keyboardEvent(code: code, modifiers: modifiers, pressed: pressed) else { return [] }
            guard !pressed, !modifiers.isEmpty else { return [event] }
            // A key event that only carries the flag of a modifier leaves that
            // modifier down in the state of the system - measured: one such
            // shortcut leaves Command held, and from then on every click is a
            // Command click, which brings no window to the front.  The release
            // has to say so, with the modifier keys themselves.
            let keyCodes = modifiers.map { KeyboardModifierCapture.canonicalKeyCode(for: $0) }
            return [event] + modifierKeyEvents(keyCodes: keyCodes, pressed: false)
        }
        let flags = ModifierKey.eventFlags(for: modifiers)
        let planned = pressed
            ? KeyboardModifierCapture.chordPress(keyCodes: [code], flags: flags, modifierKeyCodes: [])
            : KeyboardModifierCapture.chordRelease(keyCodes: [code], flags: flags, modifierKeyCodes: [])
        let events: [CGEvent] = planned.compactMap { step in
            guard let event = keyboardEvent(code: step.keyCode, modifiers: [], pressed: step.isKeyDown) else { return nil }
            event.flags = step.flags
            return event
        }
        noteModifiers(flags, pressed: pressed)
        return events
    }

    /// The events of a shortcut that consists of modifiers only.
    ///
    /// The reference plans them itself: the modifier keys in the order of
    /// their flags, the flags accumulating, the device dependent side flags
    /// of the recorded keys on top, and the release walking back and dropping
    /// the side flag of every key it released.
    public static func modifierKeyEvents(keyCodes: [CGKeyCode], pressed: Bool) -> [CGEvent] {
        let flags = KeyboardModifierCapture.flags(forKeyCodes: keyCodes)
        let planned = pressed
            ? KeyboardModifierCapture.chordPress(keyCodes: [], flags: flags, modifierKeyCodes: keyCodes)
            : KeyboardModifierCapture.chordRelease(keyCodes: [], flags: flags, modifierKeyCodes: keyCodes)
        let events: [CGEvent] = planned.compactMap { step in
            guard let event = keyboardEvent(code: step.keyCode, modifiers: [], pressed: step.isKeyDown) else { return nil }
            event.flags = step.flags
            return event
        }
        noteModifiers(flags, pressed: pressed)
        return events
    }

    /// Builds the mouse event for a button press or release.
    ///
    /// The builder is separate from the posting so the self check can look
    /// at the event without sending it to the system.
    ///
    /// A press and a release get a source of their own.  A cached source
    /// carries the button state of everything that was posted through it, and
    /// once that state has drifted from the one of the system - a press that
    /// was dropped, a release that never came - every later press from it is
    /// dropped as well, until a real event has brought the system back in
    /// step.  That is what made a click do nothing at all, in every
    /// application, until a real mouse click or a real key press had happened.
    /// `flags` are the modifiers the click carries; it carries none unless
    /// the caller says so.  An event created from a source inherits the
    /// modifiers the system believes to be held, and a modifier that another
    /// program left down - a dictation that pasted its text with Command-V and
    /// never released Command - would turn every click of the remote into a
    /// modified one that brings no window to the front.
    public static func mouseEvent(_ button: MouseButton,
                                  pressed: Bool,
                                  at location: CGPoint,
                                  clickCount: Int = 1,
                                  source: CGEventSource? = nil,
                                  flags: CGEventFlags = []) -> CGEvent? {
        let type = pressed ? Self.mouseDownType(button) : Self.mouseUpType(button)
        let cgButton = Self.cgButton(button)
        // The source is the one of the pointer: the reference creates every
        // mouse event with the HID system state source it keeps in its
        // CursorController, and a click that does not come from that source
        // does not bring the window behind it to the front.
        guard let event = CGEvent(mouseEventSource: source ?? originalPointerSource,
                                   mouseType: type,
                                   mouseCursorPosition: location,
                                   mouseButton: cgButton) else { return nil }
        // The click carries the modifiers it is given, not the ones the system
        // happens to believe are held.
        event.flags = flags
        // A double tap sends the second click as a double click: the click
        // state field is what the system and the application read for it.
        event.setIntegerValueField(.mouseEventClickState, value: Int64(max(clickCount, 1)))
        // The reference tags every event it posts, clicks included.
        event.setIntegerValueField(.eventSourceUserData, value: ownEventTag)
        return event
    }

    /// Builds the event of a pointer movement while a mouse button is
    /// held down.
    ///
    /// A drag needs its own event type: a plain mouseMoved while the button
    /// is down does not drag anything in the focused app.
    public static func dragEvent(_ button: MouseButton, at location: CGPoint) -> CGEvent? {
        let type: CGEventType
        let cgButton: CGMouseButton
        switch button {
        case .left: type = .leftMouseDragged; cgButton = .left
        case .right: type = .rightMouseDragged; cgButton = .right
        case .middle: type = .otherMouseDragged; cgButton = .center
        }
        guard let event = CGEvent(mouseEventSource: originalPointerSource,
                                  mouseType: type,
                                  mouseCursorPosition: location,
                                  mouseButton: cgButton) else { return nil }
        // A drag carries no modifier of the system either.
        event.flags = []
        event.setIntegerValueField(.eventSourceUserData, value: ownEventTag)
        return event
    }

    /// Builds a precise scroll event for a relative movement in whole pixels.
    ///
    /// The event carries the scroll phase of `phase` in the scroll phase
    /// field (99), which is what an application reads as `NSEvent.phase`:
    /// measured on this machine (2026-12-06, macOS 27.2.1) 1 arrives as
    /// `began`, 2 as `changed`, 4 as `ended`, 8 as `cancelled` and 128 as
    /// `mayBegin`.  A nil phase writes 0, which arrives as no phase at all -
    /// a wheel movement instead of a gesture.
    ///
    /// An earlier build wrote every event without a phase because the
    /// `NSEventPhase` bits were read in the order of `CGScrollPhase`;
    /// `changed` is bit 2 there, so a `changed` that arrived as 0x4 looked
    /// like an `ended`.  The mapping is one to one.
    ///
    /// The point deltas (96 / 97) are what an application scrolls by and the
    /// fixed point fields (93 / 94) are what it reports as `deltaX` /
    /// `deltaY`; both carry the same whole pixels, so the two can never
    /// disagree.  The line fields (11 / 12) are left alone: they are the
    /// master fields, and writing them recomputes the other two.
    ///
    /// Returns nil when the movement has no whole pixel and no phase asks
    /// for a frame of its own, so a stream of tiny frames does not post empty
    /// events; the caller keeps the remainder (`ScrollAccumulator`).  The
    /// frame that begins or ends a gesture carries no movement by design and
    /// is posted all the same.
    public static func scrollEvent(dx: Double, dy: Double, phase: ScrollPhase? = nil) -> CGEvent? {
        let vertical = Int32(dy.rounded(.towardZero))
        let horizontal = Int32(dx.rounded(.towardZero))
        guard vertical != 0 || horizontal != 0 || phase != nil else { return nil }
        guard let event = CGEvent(scrollWheelEvent2Source: nil,
                                  units: .pixel,
                                  wheelCount: 2,
                                  wheel1: vertical,
                                  wheel2: horizontal,
                                  wheel3: 0) else { return nil }
        // A scroll with Command held zooms in a browser; a modifier another
        // program left down must not turn the scroll of the remote into one.
        event.flags = []
        event.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: Int64(vertical))
        event.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: Int64(horizontal))
        event.setIntegerValueField(.scrollWheelEventFixedPtDeltaAxis1, value: Int64(vertical) * 65536)
        event.setIntegerValueField(.scrollWheelEventFixedPtDeltaAxis2, value: Int64(horizontal) * 65536)
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        event.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase?.rawValue ?? 0))
        event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: 0)
        event.setIntegerValueField(.scrollWheelEventScrollCount, value: 1)
        return event
    }

    /// Builds one frame of a live edge scroll.
    ///
    /// The same event as `scrollEvent`, with the phase of the gesture the
    /// frame belongs to.
    public static func continuousScrollEvent(dx: Double, dy: Double, phase: ScrollPhase? = nil) -> CGEvent? {
        scrollEvent(dx: dx, dy: dy, phase: phase)
    }

    /// Builds the scroll event of one inertia frame.
    ///
    /// The inertia is our own: the system adds none to a posted event, so the
    /// frame carries the momentum phase (123) of `phase` - 1 begins the
    /// inertia, 2 continues it and 3 ends it - and no scroll phase.  That is
    /// what an application reads as `NSEvent.momentumPhase` with a
    /// `NSEvent.phase` of none, the way it reads the inertia of a trackpad.
    public static func momentumScrollEvent(dx: Double, dy: Double, phase: ScrollPhase) -> CGEvent? {
        guard let event = scrollEvent(dx: dx, dy: dy, phase: phase) else { return nil }
        event.setIntegerValueField(.scrollWheelEventScrollPhase, value: 0)
        event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: phase.momentumValue)
        return event
    }

    /// Builds the event of a media key.
    ///
    /// Media keys are system defined events, not keyboard events: `data1`
    /// carries the `NX_KEYTYPE` code and the `NX_KEYDOWN` / `NX_KEYUP` marker.
    /// The event carries `ownEventTag`, so the interceptor of the system
    /// events lets it pass.
    public static func mediaKeyEvent(_ key: MediaKey, pressed: Bool) -> CGEvent? {
        let flags = pressed ? (0xA << 8) : (0xB << 8)
        let data1 = (key.nxKeyType << 16) | flags
        guard let event = NSEvent.otherEvent(with: .systemDefined,
                                            location: .zero,
                                            modifierFlags: [],
                                            timestamp: 0,
                                            windowNumber: 0,
                                            context: nil,
                                            subtype: 8,
                                            data1: data1,
                                            data2: -1),
              let cgEvent = event.cgEvent else { return nil }
        cgEvent.setIntegerValueField(.eventSourceUserData, value: ownEventTag)
        return cgEvent
    }

    /// Runs an AppleScript and returns its result and its error.
    ///
    /// A script that targets another application needs the automation
    /// permission of macOS; a script that only computes needs nothing.
    public static func runScript(_ source: String) -> (result: String?, error: String?) {
        var error: NSDictionary?
        guard let script = NSAppleScript(source: source) else {
            return (nil, L("无法编译脚本"))
        }
        let descriptor = script.executeAndReturnError(&error)
        if let error {
            return (descriptor.stringValue, error.description)
        }
        return (descriptor.stringValue, nil)
    }

    /// Where the pointer is right now.
    public static func pointerLocation() -> CGPoint {
        // CGEvent(source:) carries the current cursor position.
        CGEvent(source: nil)?.location ?? .zero
    }

    // MARK: - Actions

    /// Performs the action for a button press or release.
    ///
    /// A mouse action lands on the given point when one is passed, and on the
    /// pointer otherwise.
    public func perform(_ action: RemoteAction, pressed: Bool, at point: CGPoint? = nil) {
        onInjection?()
        switch action {
        case .none:
            break

        case let .key(code, modifier):
            for event in InputInjector.keyEvents(code: code,
                                                  modifiers: modifier.map { [$0] } ?? [],
                                                  pressed: pressed,
                                                  originalModifierKeys: usesOriginalModifierKeyEvents) {
                event.post(tap: CGEventTapLocation.cghidEventTap)
            }

        case let .modifierKeys(keyCodes):
            // The events come from the planner of the reference: flag order,
            // accumulating flags and the side flags of the recorded keys.
            for event in InputInjector.modifierKeyEvents(keyCodes: keyCodes, pressed: pressed) {
                event.post(tap: CGEventTapLocation.cghidEventTap)
            }

        case let .shortcut(code, modifiers):
            for event in InputInjector.keyEvents(code: code,
                                                  modifiers: modifiers,
                                                  pressed: pressed,
                                                  originalModifierKeys: usesOriginalModifierKeyEvents) {
                event.post(tap: CGEventTapLocation.cghidEventTap)
            }

        case let .media(key):
            postMediaKey(key, pressed: pressed)

        case let .text(text):
            guard pressed else { return }
            let utf16 = Array(text.utf16)
            guard let down = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true) else { return }
            // Typed text carries no modifier either, for the reason a plain
            // key carries none.
            down.flags = []
            utf16.withUnsafeBufferPointer { buffer in
                guard let base = buffer.baseAddress else { return }
                down.keyboardSetUnicodeString(stringLength: buffer.count, unicodeString: base)
            }
            down.post(tap: CGEventTapLocation.cghidEventTap)
            if let up = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: false) {
                up.flags = []
                up.post(tap: CGEventTapLocation.cghidEventTap)
            }

        case let .paste(text):
            guard pressed else { return }
            // The clipboard of the user is replaced: that is what a paste is.
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
            // The virtual key code of "V" is 0x09.  The release has to say so
            // with the modifier key itself: a key up that only carries the
            // flag of Command leaves Command down in the state of the system,
            // and every click that follows is a Command click that brings no
            // window to the front - the click looks dead until a real key or
            // a real click has refreshed the flags.
            for isDown in [true, false] {
                for event in InputInjector.keyEvents(code: 0x09,
                                                      modifiers: [.command],
                                                      pressed: isDown,
                                                      originalModifierKeys: usesOriginalModifierKeyEvents) {
                    event.post(tap: CGEventTapLocation.cghidEventTap)
                }
            }

        case let .system(action):
            guard pressed else { return }
            performSystemAction(action)

        case let .launchApp(bundleID, _):
            guard pressed else { return }
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return }
            NSWorkspace.shared.openApplication(at: url,
                                               configuration: NSWorkspace.OpenConfiguration()) { _, _ in }

        case let .script(source):
            guard pressed else { return }
            if let message = InputInjector.runScript(source).error {
                onScriptError?(message)
            }

        case let .mouse(button):
            // `perform` has told the app about the injection already; the
            // click below must not tell it a second time.  This branch has
            // to stay on `postClick`: switching it back to `click(...)`
            // would announce every mouse action twice, and nothing would
            // fail - the second notice is only idempotent, not an error.
            postClick(button, pressed: pressed, clickCount: 1,
                      at: point ?? InputInjector.pointerLocation())

        case .typeless:
            // The shortcuts of the Typeless application are pressed by the
            // controller that counts the presses of the button, not by a
            // single press or release of an action.
            return

        case .dictation:
            // The app does not drive the system dictation: the virtual
            // microphone is a microphone like any other, and which
            // application listens to it is that application's own setting.
            // The case stays so a configuration that was written before
            // still decodes.
            return
        }
    }

    /// The two events that replay the dictation shortcut.
    public static func dictationEvents(shortcut: SystemDictationShortcut) -> (down: CGEvent?, up: CGEvent?) {
        (keyboardEvent(code: shortcut.code, modifiers: shortcut.modifiers, pressed: true),
         keyboardEvent(code: shortcut.code, modifiers: shortcut.modifiers, pressed: false))
    }

    private func performSystemAction(_ action: SystemAction) {
        // Opening the application works even when the shortcut was remapped
        // or switched off, which is what the reference does.
        if let url = action.applicationURL() {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) { _, _ in }
            return
        }
        guard let shortcut = action.shortcut else { return }
        // The release has to walk the modifier keys back as well: a key up
        // that only carries their flags leaves them down in the state of the
        // system, and every click that follows is a modified one.
        for isDown in [true, false] {
            for event in InputInjector.keyEvents(code: shortcut.code,
                                                  modifiers: shortcut.modifiers,
                                                  pressed: isDown,
                                                  originalModifierKeys: usesOriginalModifierKeyEvents) {
                event.post(tap: CGEventTapLocation.cghidEventTap)
            }
        }
    }

    /// Presses or releases a mouse button where the pointer is.
    ///
    /// Returns what the press had to do about the application under the
    /// pointer, or nil for a release.
    @discardableResult
    public func click(_ button: MouseButton, pressed: Bool, clickCount: Int = 1) -> ActivationOutcome? {
        click(button, pressed: pressed, clickCount: clickCount, at: InputInjector.pointerLocation())
    }

    /// Presses or releases a mouse button at a position on the screen.
    ///
    /// `clickCount` is what a sequence of taps sends: the second tap of a
    /// double tap is a double click.
    /// Returns what the press had to do about the application under the
    /// pointer, or nil for a release.
    @discardableResult
    public func click(_ button: MouseButton, pressed: Bool, clickCount: Int = 1, at point: CGPoint) -> ActivationOutcome? {
        onInjection?()
        return postClick(button, pressed: pressed, clickCount: clickCount, at: point)
    }

    /// Presses or releases a mouse button at a position on the screen,
    /// without telling the app about the injection.
    ///
    /// The caller that already told the app about the injection uses this
    /// one, so that a click is announced once and not twice.
    @discardableResult
    private func postClick(_ button: MouseButton, pressed: Bool, clickCount: Int, at point: CGPoint) -> ActivationOutcome? {
        // The press has to reach an application that is already in front:
        // macOS consumes the first click on a window of an application that is
        // not active to bring it to the front, and the release that follows
        // a few milliseconds later then completes nothing.  That is what made
        // a click stop working until a real click had activated the target.
        // The activation is waited for here, until the application really is
        // the one in front: a fixed pause was not enough when the main thread
        // was busy, which is what a click that follows a Siri press runs into.
        var outcome: ActivationOutcome?
        if pressed {
            outcome = Self.activateApplication(under: point)
            if let outcome {
                // Which window the click is aimed at, so a click that did not
                // do anything can be traced to the window that took it.
                onDiagnostic?("click target: owner=\(outcome.owner ?? "?") layer=\(outcome.layer.map(String.init) ?? "?") ours=\(outcome.isOwnWindow) decision=\(outcome.decision.rawValue) front=\(outcome.reachedFront)")
                if outcome.decision == .activate, !outcome.reachedFront {
                    onDiagnostic?("click: \(outcome.bundleID ?? "an application") did not come to the front, the press is posted all the same")
                }
            }
        }
        // The event has to register in the state of the system.  One that does
        // not is an event the system dropped, and the click that follows does
        // nothing at all - it does not even activate the window - until a real
        // event has brought the system back in step.  The state is read back
        // and the event posted again, from a source of its own, until it does.
        let attempts = postUntilRegistered(button: button,
                                           pressed: pressed,
                                           clickCount: clickCount,
                                           at: point)
        if attempts > 1 {
            onDiagnostic?("the \(pressed ? "press" : "release") did not reach the system and was posted \(attempts) times")
        }
        InputInjector.note(button: button, pressed: pressed)
        return outcome
    }

    /// How long a posted button event is given to register before it is
    /// posted again.
    public static let registerWindow: TimeInterval = 0.06
    /// How often a button event is posted before it is given up.
    public static let registerAttempts = 3

    /// Whether the system reports the button as pressed right now.
    public static func isDown(_ button: MouseButton) -> Bool {
        CGEventSource.buttonState(.hidSystemState, button: cgButton(button))
    }

    /// Posts a button event until the state of the system shows it, and
    /// returns how often it had to post it.
    private func postUntilRegistered(button: MouseButton,
                                     pressed: Bool,
                                     clickCount: Int,
                                     at point: CGPoint) -> Int {
        var attempts = 0
        while attempts < Self.registerAttempts {
            attempts += 1
            // The first attempt goes through the source the reference keeps; a
            // retry gets a source of its own, because a cached source carries
            // the button state of everything posted through it and a press
            // from it is dropped once that state has drifted.
            let source = attempts == 1 ? nil : InputInjector.freshPointerSource()
            guard let event = InputInjector.mouseEvent(button,
                                                       pressed: pressed,
                                                       at: point,
                                                       clickCount: clickCount,
                                                       source: source,
                                                       flags: InputInjector.heldModifierFlags()) else { return attempts }
            event.post(tap: CGEventTapLocation.cghidEventTap)
            if InputInjector.waitUntilRegistered(button, pressed: pressed) { return attempts }
        }
        return attempts
    }

    /// Waits until the state of the system shows the button event.
    private static func waitUntilRegistered(_ button: MouseButton, pressed: Bool) -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime + registerWindow
        while true {
            if isDown(button) == pressed { return true }
            guard ProcessInfo.processInfo.systemUptime < deadline else { return false }
            Thread.sleep(forTimeInterval: 0.004)
        }
    }

    /// How long an application that was not in front is given to get there
    /// before the press of a click is posted.
    public static let activationTimeout: TimeInterval = 0.15
    /// How often the front is looked at while waiting for the activation.
    public static let activationPollInterval: TimeInterval = 0.005

    /// What the press of a click had to do about the application under the
    /// pointer, and whether that application is the one in front afterwards.
    public struct ActivationOutcome: Sendable, Equatable {
        public let decision: ClickActivationDecision
        public let bundleID: String?
        /// The process of the application under the pointer, when there is one.
        public let pid: pid_t?
        /// The owner of the window under the pointer, for the log.
        public let owner: String?
        /// The layer of the window under the pointer, for the log.
        public let layer: Int?
        /// Whether the window under the pointer belongs to this app.
        public let isOwnWindow: Bool
        /// Whether the application really became the one in front.
        public let reachedFront: Bool
    }

    /// Brings the application whose window the click lands on to the front.
    ///
    /// A posted click activates the window it lands on by itself; this makes
    /// it certain, and it is what a click on a window of an application that
    /// is not in front has to do.  The window list is read front to back and
    /// only a normal window counts: the Dock, the menu bar and an overlay
    /// above the normal layer handle their own clicks.
    ///
    /// The wait is part of it: the press is posted only once the application
    /// is the one in front, and the outcome says whether it got there inside
    /// `activationTimeout`.  The old code slept a fixed 30 milliseconds and
    /// took no notice of whether the activation had happened at all.
    private static func activateApplication(under point: CGPoint) -> ActivationOutcome {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                    kCGNullWindowID) as? [[String: Any]] else {
            return ActivationOutcome(decision: .noWindow, bundleID: nil, pid: nil,
                                     owner: nil, layer: nil, isOwnWindow: false, reachedFront: false)
        }
        for entry in list {
            guard let dictionary = entry[kCGWindowBounds as String] as? [String: Any],
                  let bounds = CGRect(dictionaryRepresentation: dictionary as CFDictionary),
                  bounds.contains(point) else { continue }
            // Only a normal window counts.  The Dock and the menu bar report
            // bounds that cover the whole screen and sit above every normal
            // window in the list, so taking the first window whose bounds
            // contain the point always hit the Dock: nothing was ever
            // activated, and every click on an application that was not in
            // front was swallowed to activate its window.
            guard let layer = entry[kCGWindowLayer as String] as? Int, layer == 0 else { continue }
            let pid = entry[kCGWindowOwnerPID as String] as? pid_t
            let application = pid.flatMap { NSRunningApplication(processIdentifier: $0) }
            let decision = ClickActivation.decide(layer: layer,
                                                  isActive: application?.isActive ?? false,
                                                  hasApplication: application != nil)
            let owner = entry[kCGWindowOwnerName as String] as? String
            let isOwn = application?.processIdentifier == NSRunningApplication.current.processIdentifier
            guard decision == .activate, let application else {
                return ActivationOutcome(decision: decision,
                                         bundleID: application?.bundleIdentifier,
                                         pid: application?.processIdentifier,
                                         owner: owner,
                                         layer: layer,
                                         isOwnWindow: isOwn,
                                         reachedFront: false)
            }
            // Asked for twice: an application on another Space or display often
            // comes to the front only once the first request has settled, and
            // the first click is swallowed while it is still on its way.
            var reached = false
            for _ in 0..<2 {
                if isOwn {
                    // A running application cannot reliably activate itself
                    // through NSRunningApplication; the application object has
                    // to do it.  This is what failed on 2026-12-09: a click on
                    // the settings window of this app never came to the front.
                    NSApp.activate(ignoringOtherApps: true)
                } else {
                    _ = application.activate(options: [.activateAllWindows])
                }
                if waitUntilFrontmost(application, timeout: activationTimeout / 2) {
                    reached = true
                    break
                }
            }
            return ActivationOutcome(decision: .activate,
                                     bundleID: application.bundleIdentifier,
                                     pid: application.processIdentifier,
                                     owner: owner,
                                     layer: layer,
                                     isOwnWindow: isOwn,
                                     reachedFront: reached)
        }
        return ActivationOutcome(decision: .noWindow, bundleID: nil, pid: nil,
                                 owner: nil, layer: nil, isOwnWindow: false, reachedFront: false)
    }

    /// Whether the process is the one in front right now.
    public static func isFrontmost(_ pid: pid_t) -> Bool {
        NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
    }

    /// Waits until the application is the one in front, at most `timeout`.
    private static func waitUntilFrontmost(_ application: NSRunningApplication, timeout: TimeInterval) -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        while true {
            if isFrontmost(application.processIdentifier) { return true }
            guard ProcessInfo.processInfo.systemUptime < deadline else { return false }
            Thread.sleep(forTimeInterval: activationPollInterval)
        }
    }

    /// How long the release of a click this app posts by itself follows its
    /// press.
    ///
    /// The reference sleeps 8000 microseconds between the two events of
    /// `postClickPair`. A press and a release that arrive in
    /// the same instant are not a click the system brings a window to the
    /// front with.
    public static let clickPairGap: TimeInterval = 0.008

    /// Presses and releases a mouse button at a position, with the gap the
    /// original leaves between the two events.
    public func clickPair(_ button: MouseButton, clickCount: Int = 1, at point: CGPoint) {
        click(button, pressed: true, clickCount: clickCount, at: point)
        Thread.sleep(forTimeInterval: Self.clickPairGap)
        click(button, pressed: false, clickCount: clickCount, at: point)
    }

    // MARK: - What this app left pressed

    /// The buttons this app has pressed and not released, and the counter of
    /// the system presses at that moment.
    private static let ledger = InjectedPressLedgerBox()

    /// The modifiers this app has pressed and not released.
    private static let modifierLedger = InjectedModifierLedgerBox()

    /// The modifiers this app holds down on purpose right now: the only ones
    /// a click of the remote carries.
    public static func heldModifierFlags() -> CGEventFlags {
        modifierLedger.heldFlags()
    }

    private static func noteModifiers(_ flags: CGEventFlags, pressed: Bool) {
        guard !flags.isEmpty else { return }
        modifierLedger.note(flags: flags, pressed: pressed)
    }

    /// Which modifiers the system believes to be down right now, for the log.
    public static func systemModifiersDown() -> String {
        let flags = CGEventSource.flagsState(.hidSystemState)
        var down: [String] = []
        for modifier in ModifierKey.displayOrder where flags.contains(modifier.eventFlags) {
            down.append(modifier.symbol)
        }
        return down.isEmpty ? "none" : down.joined(separator: "+")
    }

    /// Releases the modifiers this app left down.
    ///
    /// A shortcut whose release never came, or one that posted a key up that
    /// only carried the flags of its modifiers, leaves the modifier down in
    /// the state of the system.  Every click that follows is then a modified
    /// click, and a Command click does not bring a window to the front, so
    /// the click looks dead until a real key or a real click has refreshed
    /// the flags from the hardware.
    public func releaseStuckModifiers() {
        let system = CGEventSource.flagsState(.hidSystemState)
        let stale = InputInjector.modifierLedger.staleFlags(system: system)
        guard !stale.isEmpty else { return }
        let remaining = system.subtracting(stale)
        for modifier in ModifierKey.displayOrder where stale.contains(modifier.eventFlags) {
            guard let event = CGEvent(keyboardEventSource: nil,
                                      virtualKey: KeyboardModifierCapture.canonicalKeyCode(for: modifier),
                                      keyDown: false) else { continue }
            event.type = .flagsChanged
            event.setIntegerValueField(.eventSourceUserData, value: InputInjector.ownEventTag)
            event.flags = remaining
            event.post(tap: CGEventTapLocation.cghidEventTap)
        }
        InputInjector.modifierLedger.note(flags: stale, pressed: false)
        onDiagnostic?("released the modifiers this app left down")
    }

    private static func mouseDownType(_ button: MouseButton) -> CGEventType {
        switch button {
        case .left: return .leftMouseDown
        case .right: return .rightMouseDown
        case .middle: return .otherMouseDown
        }
    }

    private static func mouseUpType(_ button: MouseButton) -> CGEventType {
        switch button {
        case .left: return .leftMouseUp
        case .right: return .rightMouseUp
        case .middle: return .otherMouseUp
        }
    }

    private static func cgButton(_ button: MouseButton) -> CGMouseButton {
        switch button {
        case .left: return .left
        case .right: return .right
        case .middle: return .center
        }
    }

    /// The number of presses of a button the system has seen.
    private static func pressCounter(_ button: MouseButton) -> UInt32 {
        CGEventSource.counterForEventType(.hidSystemState, eventType: mouseDownType(button))
    }

    /// Notes a press or a release this app posted.
    private static func note(button: MouseButton, pressed: Bool) {
        ledger.note(button: button, pressed: pressed, counter: pressCounter(button))
    }

    /// Which mouse buttons the system believes to be down right now, for the
    /// log.
    public static func systemButtonsDown() -> String {
        var down: [String] = []
        for button in MouseButton.allCases where CGEventSource.buttonState(.hidSystemState, button: cgButton(button)) {
            down.append(button.rawValue)
        }
        return down.isEmpty ? "none" : down.joined(separator: ",")
    }

    /// Whether the button is down in the system because of a press of this
    /// app that never got its release.
    private static func isStalePress(_ button: MouseButton) -> Bool {
        ledger.isStale(button: button,
                       systemIsDown: CGEventSource.buttonState(.hidSystemState, button: cgButton(button)),
                       counter: pressCounter(button))
    }

    /// Releases a press of this app whose release never came.
    ///
    /// A button that stays down makes every later click a no-op: the system
    /// sees a press on a button that is already down and a release that only
    /// ends the stale one, so a tap does nothing until a real click has
    /// cleared it.  The release is posted only when the press is this app own
    /// and no other press came in between, so a drag the user is holding with
    /// a real mouse is left alone.
    ///
    /// Returns true when it posted a release.
    @discardableResult
    public func releaseStalePress(of button: MouseButton, at point: CGPoint) -> Bool {
        guard InputInjector.isStalePress(button) else { return false }
        guard let event = InputInjector.mouseEvent(button, pressed: false, at: point) else { return false }
        onInjection?()
        event.post(tap: CGEventTapLocation.cghidEventTap)
        InputInjector.note(button: button, pressed: false)
        onDiagnostic?("released a \(button.rawValue) press whose release never came, at (\(Int(point.x)),\(Int(point.y)))")
        return true
    }

    /// The event that puts the pointer at a position on the screen.
    public static func moveEvent(to point: CGPoint) -> CGEvent? {
        CGEvent(mouseEventSource: nil,
                mouseType: .mouseMoved,
                mouseCursorPosition: point,
                mouseButton: .left)
    }

    /// A pointer source configured the way the reference configures the one of
    /// its CursorController: HID system state,
    /// no suppression of local events, and every event permitted during both
    /// suppression states.
    public static func freshPointerSource() -> CGEventSource? {
        guard let source = CGEventSource(stateID: .hidSystemState) else { return nil }
        source.localEventsSuppressionInterval = 0
        // kCGEventFilterMaskPermitAllEvents is a macro, so the mask is the
        // union of the three categories the header lists.
        let allEvents: CGEventFilterMask = [.permitLocalMouseEvents,
                                            .permitLocalKeyboardEvents,
                                            .permitSystemDefinedEvents]
        source.setLocalEventsFilterDuringSuppressionState(allEvents,
                                                          state: .eventSuppressionStateSuppressionInterval)
        source.setLocalEventsFilterDuringSuppressionState(allEvents,
                                                          state: .eventSuppressionStateRemoteMouseDrag)
        return source
    }

    /// The event source the CursorController of the reference builds in its
    /// initialiser: HID system state, no
    /// suppression of local events, and every event permitted during both
    /// suppression states.
    private static let originalPointerSource: CGEventSource? = {
        guard let source = CGEventSource(stateID: .hidSystemState) else { return nil }
        source.localEventsSuppressionInterval = 0
        // kCGEventFilterMaskPermitAllEvents is a macro, so the mask is the
        // union of the three categories the header lists.
        let allEvents: CGEventFilterMask = [.permitLocalMouseEvents,
                                            .permitLocalKeyboardEvents,
                                            .permitSystemDefinedEvents]
        source.setLocalEventsFilterDuringSuppressionState(allEvents,
                                                          state: .eventSuppressionStateSuppressionInterval)
        source.setLocalEventsFilterDuringSuppressionState(allEvents,
                                                          state: .eventSuppressionStateRemoteMouseDrag)
        return source
    }()

    /// The pointer movement of the reference.
    ///
    /// Three things a plain mouse moved event does not carry: the event comes
    /// from the HID system state source, the movement is written into the two
    /// delta fields as a whole number of points - field 4 is
    /// kCGMouseEventDeltaX and field 5 is kCGMouseEventDeltaY, rounded the way
    /// `frinta` rounds - and the event carries the tag that marks it as one
    /// of this app's own.
    public static func originalPointerEvent(to point: CGPoint,
                                            delta: CGPoint,
                                            button: MouseButton?) -> CGEvent? {
        let type: CGEventType
        let cgButton: CGMouseButton
        switch button {
        case .some(.left): type = .leftMouseDragged; cgButton = .left
        case .some(.right): type = .rightMouseDragged; cgButton = .right
        case .some(.middle): type = .otherMouseDragged; cgButton = .center
        case .none: type = .mouseMoved; cgButton = .left
        }
        guard let event = CGEvent(mouseEventSource: originalPointerSource,
                                  mouseType: type,
                                  mouseCursorPosition: point,
                                  mouseButton: cgButton) else { return nil }
        // The movement carries no modifier of the system either.
        event.flags = []
        event.setIntegerValueField(CGEventField(rawValue: 4)!, value: Int64(delta.x.rounded()))
        event.setIntegerValueField(CGEventField(rawValue: 5)!, value: Int64(delta.y.rounded()))
        event.setIntegerValueField(.eventSourceUserData, value: ownEventTag)
        return event
    }

    /// Moves the pointer by a relative amount, in points.
    public func movePointer(dx: Double, dy: Double) {
        guard dx != 0 || dy != 0 else { return }
        let location = InputInjector.pointerLocation()
        guard let event = InputInjector.moveEvent(to: CGPoint(x: location.x + dx,
                                                               y: location.y + dy)) else { return }
        event.post(tap: CGEventTapLocation.cghidEventTap)
    }

    /// Moves the pointer while a mouse button is held down, in points.
    public func dragPointer(dx: Double, dy: Double, button: MouseButton) {
        guard dx != 0 || dy != 0 else { return }
        var location = InputInjector.pointerLocation()
        location.x += dx
        location.y += dy
        dragPointer(to: location, button: button)
    }

    /// Moves the pointer while a mouse button is held down, to a position on
    /// the screen.
    public func dragPointer(to point: CGPoint, button: MouseButton) {
        guard let event = InputInjector.dragEvent(button, at: point) else { return }
        event.post(tap: CGEventTapLocation.cghidEventTap)
    }

    /// Repeats a key that is held down.
    ///
    /// Only the key goes down again, marked as an autorepeat; the modifiers
    /// stay where the first press left them.
    public func repeatKey(_ action: RemoteAction) {
        let event: CGEvent?
        switch action {
        case let .key(code, modifier):
            event = InputInjector.keyboardRepeatEvent(code: code, modifiers: modifier.map { [$0] } ?? [])
        case let .shortcut(code, modifiers):
            event = InputInjector.keyboardRepeatEvent(code: code, modifiers: modifiers)
        default:
            return
        }
        onInjection?()
        guard let event else { return }
        event.post(tap: CGEventTapLocation.cghidEventTap)
    }

    /// Scrolls by a relative amount, in pixels.
    public func scroll(dx: Double, dy: Double) {
        onInjection?()
        guard let event = InputInjector.scrollEvent(dx: dx, dy: dy) else { return }
        event.post(tap: CGEventTapLocation.cghidEventTap)
    }

    /// Scrolls one frame of a live edge scroll.
    ///
    /// `phase` is the phase of the gesture the frame belongs to, or nil for a
    /// scroll that carries no gesture.
    public func scrollContinuous(dx: Double, dy: Double, phase: ScrollPhase? = nil) {
        onInjection?()
        guard let event = InputInjector.continuousScrollEvent(dx: dx, dy: dy, phase: phase) else { return }
        event.post(tap: CGEventTapLocation.cghidEventTap)
    }

    /// Scrolls one frame of an inertia.
    public func scrollMomentum(dx: Double, dy: Double, phase: ScrollPhase) {
        onInjection?()
        guard let event = InputInjector.momentumScrollEvent(dx: dx, dy: dy, phase: phase) else { return }
        event.post(tap: CGEventTapLocation.cghidEventTap)
    }

    private func postMediaKey(_ key: MediaKey, pressed: Bool) {
        // NSEvent has no post(); the builder already bridged it to a CGEvent.
        guard let event = InputInjector.mediaKeyEvent(key, pressed: pressed) else { return }
        event.post(tap: CGEventTapLocation.cghidEventTap)
    }
}
