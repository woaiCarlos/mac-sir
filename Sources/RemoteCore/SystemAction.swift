import Foundation
import CoreGraphics

/// An action of the system itself.
public enum SystemAction: String, Sendable, Equatable, Codable, Hashable, CaseIterable {

    /// Starts the screen saver.
    case screenSaver
    /// Locks the screen (Control-Command-Q).
    case lockScreen
    /// Mission Control (Control-Up).
    case missionControl
    /// App Exposé, the windows of the application in front (Control-Down).
    case appExpose
    /// Launchpad (F4), which newer systems replaced with the Apps view.
    case launchpad
    /// Shows the desktop (F11).
    case showDesktop
    /// Spotlight (Command-Space).
    case spotlight

    public var title: String {
        switch self {
        case .screenSaver: return L("屏幕保护程序")
        case .lockScreen: return L("锁定屏幕")
        case .missionControl: return L("调度中心")
        case .appExpose: return L("应用窗口")
        case .launchpad: return L("启动台")
        case .showDesktop: return L("显示桌面")
        case .spotlight: return L("聚焦搜索")
        }
    }

    /// The key and the modifiers that trigger the action, when it is a
    /// keyboard shortcut.  The screen saver is not a shortcut.
    public var shortcut: (code: CGKeyCode, modifiers: [ModifierKey])? {
        switch self {
        case .screenSaver: return nil
        case .lockScreen: return (12, [.control, .command])   // Q
        case .missionControl: return (126, [.control])       // Up
        case .appExpose: return (125, [.control])            // Down
        case .launchpad: return (118, [])                    // F4
        case .showDesktop: return (103, [])                  // F11
        case .spotlight: return (49, [.command])             // Space
        }
    }

    /// The applications that perform the action, in the order they are tried.
    ///
    /// Opening the application works even when the user remapped or switched
    /// off the shortcut, which is what the reference does:  it opens Mission
    /// Control and Launchpad as applications and reports when it cannot.
    public var applicationPaths: [String] {
        switch self {
        case .screenSaver:
            return ["/System/Library/CoreServices/ScreenSaverEngine.app"]
        case .missionControl:
            return ["/System/Applications/Mission Control.app",
                    "/Applications/Mission Control.app"]
        case .launchpad:
            // Newer systems replaced Launchpad with the Apps view.
            return ["/System/Applications/Launchpad.app",
                    "/System/Library/CoreServices/Applications/Launchpad.app",
                    "/System/Applications/Apps.app"]
        case .lockScreen, .appExpose, .showDesktop, .spotlight:
            return []
        }
    }

    /// The first application of the action that exists on this machine.
    public func applicationURL() -> URL? {
        applicationPaths
            .first { FileManager.default.fileExists(atPath: $0) }
            .map { URL(fileURLWithPath: $0) }
    }
}

/// The keyboard shortcuts macOS uses itself.
///
/// Injecting one of them usually still works, but the system may handle it
/// before the focused application sees it, so the settings window warns
/// about them.  The list holds the well known combinations, not every
/// shortcut of every system version.
public enum SystemReservedShortcut {

    /// True when macOS uses this combination itself.
    public static func contains(code: CGKeyCode, modifiers: [ModifierKey]) -> Bool {
        let flags = ModifierKey.eventFlags(for: modifiers)
        return reserved.contains {
            $0.code == code && ModifierKey.eventFlags(for: $0.modifiers) == flags
        }
    }

    /// True when the action is one of those shortcuts.
    ///
    /// A system action is not reported: the user picked it on purpose.
    public static func isReserved(_ action: RemoteAction) -> Bool {
        switch action {
        case let .key(code, modifier):
            return contains(code: code, modifiers: modifier.map { [$0] } ?? [])
        case let .shortcut(code, modifiers):
            return contains(code: code, modifiers: modifiers)
        default:
            return false
        }
    }

    private static let reserved: [(code: CGKeyCode, modifiers: [ModifierKey])] = [
        (48, [.command]),                 // Command-Tab
        (48, [.command, .shift]),         // Command-Shift-Tab
        (49, [.command]),                 // Command-Space, Spotlight
        (49, [.control, .command]),       // Control-Command-Space, input method
        (53, [.command, .option]),        // Command-Option-Esc, force quit
        (12, [.command]),                 // Command-Q, quit
        (13, [.command]),                 // Command-W, close
        (4, [.command]),                  // Command-H, hide
        (46, [.command]),                 // Command-M, minimise
        (12, [.control, .command]),       // Control-Command-Q, lock screen
        (126, [.control]),                // Control-Up, Mission Control
        (125, [.control]),                // Control-Down, App Exposé
        (123, [.control]),                // Control-Left, previous desktop
        (124, [.control]),                // Control-Right, next desktop
        (103, []),                        // F11, show desktop
        (118, []),                        // F4, Launchpad
    ]
}
