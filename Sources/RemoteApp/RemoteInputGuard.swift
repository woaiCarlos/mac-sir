import AppKit
import OSLog

/// Keeps this app out of the way of the remote.
///
/// A posted event goes to the application in front for the keyboard and to
/// the window under the pointer for a click or a scroll.  While the remote is
/// being used this app therefore has to be neither: its windows let the mouse
/// through, and it gives up the front when it has it.
///
/// Without that a settings window that happens to be open takes every click,
/// scroll and key of the remote: the remote looks dead until a real mouse
/// click moves the focus away.
@MainActor
final class RemoteInputGuard {

    /// How long after the last injection the app takes its windows back.
    ///
    /// Short on purpose: the windows have to be clickable again for the real
    /// mouse as soon as the remote stops injecting.  A finger that only
    /// rests on the surface injects nothing, so it never makes the windows
    /// transparent.
    static let quietWindow: TimeInterval = 0.15

    private let log = Logger(subsystem: "com.mac-sir.app", category: "driver")

    /// Whether the app is staying out of the way right now.
    private(set) var isYielding = false
    private var lastInput: TimeInterval = 0

    /// The windows this guard made transparent, so only those are made
    /// opaque again: the overlays that are transparent for good stay so.
    private var yieldedWindows: Set<ObjectIdentifier> = []

    /// What the last line about the pointer said.
    ///
    /// The pointer can rest on a window of this app while the remote
    /// scrolls, and every one of those frames is an injection.  The line
    /// about it is therefore only written when it would say something
    /// else - so what is compared is the text that is printed, not the
    /// addresses of the windows: a window that was replaced by another
    /// one at the same place is noticed, and one that only moved is
    /// noticed as well.
    private var loggedWindows: Set<String> = []

    /// The app is about to inject a click, a scroll or a key: from here on
    /// it stays out of the way.
    func noteInjection(at time: TimeInterval) {
        lastInput = time
        // A dialog blocks this app until it is answered, so there is nothing
        // to yield for while one is up - and yielding would make the dialog
        // itself unusable.
        //
        // A modal session is the obvious case: the timer that takes the
        // windows back does not run while one is up, so a window that was
        // made transparent stays that way for as long as the dialog is there.
        // A sheet is the other one: `NSApp.modalWindow` is nil while a sheet
        // is up and the timer does run, but `NSApp.deactivate()` would still
        // take the focus away from the dialog the user is typing into.
        let sheetUp = NSApp.windows.contains { $0.sheetParent != nil }
        guard NSApp.modalWindow == nil, !sheetUp else { return }
        // A click that is aimed at one of our own windows has to reach it.
        // Making the windows transparent here is what sent the click of the
        // remote to the application behind this one, so nothing is yielded
        // while the pointer is over a window of this app.
        // The location of a CGEvent counts from the top left of the main
        // display and the frame of a window from the bottom left, so the two
        // cannot be compared: NSEvent.mouseLocation is the one in the
        // coordinates of the windows.
        let pointer = NSEvent.mouseLocation
        // The windows are walked once: the same list says whether the app
        // stays out of the way and what the line about it says.
        let over = NSApp.windows.filter { window in
            window.isVisible && Self.takesMouse(window) && window.frame.contains(pointer)
        }
        if !over.isEmpty {
            // The line is written when the pointer reaches a window of this
            // app and whenever it reaches another one - not for every
            // frame of a scroll that stays on the same window.  What is
            // compared is the text of the line itself, so that "the line
            // is written again" and "the line would say something else"
            // are the same thing.
            let names = over.map { window in
                "\(NSStringFromClass(type(of: window))) "
                    + "\(Int(window.frame.minX)),\(Int(window.frame.minY)) "
                    + "\(Int(window.frame.width))x\(Int(window.frame.height)) "
                    + "ignores=\(window.ignoresMouseEvents)"
            }
            let hit = Set(names)
            if hit != loggedWindows {
                loggedWindows = hit
                // The text is the sorted set that was compared, so the line
                // is written again exactly when it would say something else.
                log.info("remote input: the pointer is over a window of this app, nothing is yielded (\(hit.sorted().joined(separator: "; "), privacy: .public))")
            }
            return
        }
        loggedWindows = []
        for window in NSApp.windows where Self.takesMouse(window) && !window.ignoresMouseEvents {
            window.ignoresMouseEvents = true
            yieldedWindows.insert(ObjectIdentifier(window))
        }
        guard !isYielding else { return }
        isYielding = true
        if NSApp.isActive {
            let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "?"
            log.info("remote input: this app was in front and gives the front up (front=\(front, privacy: .public))")
            NSApp.deactivate()
        }
    }

    /// The remote went quiet: the windows take the mouse back.
    func tick(at time: TimeInterval) {
        guard isYielding, time - lastInput >= Self.quietWindow else { return }
        isYielding = false
        for window in NSApp.windows where yieldedWindows.contains(ObjectIdentifier(window)) {
            window.ignoresMouseEvents = false
        }
        yieldedWindows.removeAll()
    }

    /// Whether this window is one the remote has to fall through.
    ///
    /// The window of the menu bar item is not: the remote never clicks it,
    /// and the real mouse has to keep working there.
    private static func takesMouse(_ window: NSWindow) -> Bool {
        guard window.isVisible else { return false }
        let name = NSStringFromClass(type(of: window))
        return !name.contains("StatusBarWindow")
    }
}
