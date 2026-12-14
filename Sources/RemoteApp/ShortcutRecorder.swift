import AppKit
import Combine
import os
import RemoteCore

private let recorderLog = Logger(subsystem: "com.mac-sir.app", category: "recorder")

/// Records the next key combination while the settings window is focused.
///
/// A local monitor is enough: the combination is typed into the settings
/// window, so no global event tap and no extra permission is involved.  The
/// keys are swallowed while the recorder is active, so the combination does
/// not also reach whatever control has the focus.
final class ShortcutRecorder: ObservableObject {

    @Published private(set) var isRecording = false

    /// Called with the recorded action.
    var onRecord: ((RemoteAction) -> Void)?
    /// Called when the user cancels with Escape.
    var onCancel: (() -> Void)?

    private var monitor: Any?
    private var state = ModifierCaptureState()

    func start() {
        guard monitor == nil else { return }
        isRecording = true
        state.reset()
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
            guard let self else { return event }
            return self.handle(event)
        }
    }

    func stop() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
        monitor = nil
        isRecording = false
    }

    /// Handles one key press or modifier change and swallows it.
    private func handle(_ event: NSEvent) -> NSEvent? {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        // The raw values of the modifier flags of an NSEvent are the ones of
        // CGEventFlags, so the rules of the reference implementationly unchanged.
        let cgFlags = CGEventFlags(rawValue: UInt64(flags.rawValue))

        guard event.type == .flagsChanged else {
            // Escape cancels only a recording that has seen nothing: the
            // original also requires that no modifier was collected and that
            // no key was pressed.
            if event.keyCode == 53,
               KeyboardModifierCapture.modifiers(forKeyCode: event.keyCode, flags: cgFlags).isEmpty,
               state.modifiers.isEmpty,
               state.pressedKeyCount == 0 {
                stop()
                onCancel?()
                return nil
            }
            // The reference refuses more than four keys in all, beeps and
            // logs it.
            guard state.canAcceptKey() else {
                NSSound.beep()
                recorderLog.info("最多同时录制 4 个按键")
                return nil
            }
            state.noteKeyPressed()
            // The key arrives after the modifiers that were recorded: the
            // flags of the event and the collected modifiers are merged, and
            // the function modifier goes for the 25 keys macOS marks itself.
            let modifiers = KeyboardModifierCapture.modifiers(forKeyCode: event.keyCode,
                                                              flags: cgFlags,
                                                              recorded: state.modifiers)
            let action = RemoteAction.shortcutAction(code: event.keyCode, modifiers: modifiers)
            stop()
            onRecord?(action)
            return nil
        }

        // A modifier key: collect it, and when every modifier is released
        // without a key having been pressed in between, the shortcut consists
        // of the modifiers alone.
        // The reference refuses more than four keys in all, beeps and logs
        // it - on this path as well.
        guard state.observeModifierEvent(keyCode: event.keyCode, flags: cgFlags) else {
            NSSound.beep()
            recorderLog.info("最多同时录制 4 个按键")
            return nil
        }
        if let keyCodes = state.releaseModifiers(flags: cgFlags) {
            stop()
            onRecord?(.modifierKeys(keyCodes))
        }
        return nil
    }

    deinit {
        stop()
    }
}
