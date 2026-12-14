import Combine
import Foundation

/// The floating connection island (feature F11).
///
/// The reference shows a Liquid Glass island when a remote connects: the model
/// and the battery, then it folds away after 5.2 seconds
/// (`timerWithTimeInterval: 5.2 repeats: false` at ` `, stored in
/// the controller's `dismissal` timer).  The glass look, the spring
/// animation, the artwork and the notch aware geometry of the reference are
/// not reproduced here; the geometry below is this app's own.
///
/// Off by default: it puts a window on the screen, which not everyone wants.
public struct ConnectionIslandSettings: Sendable, Equatable {

    /// Whether a remote that connects shows the island.
    public var isEnabled: Bool

    public init(isEnabled: Bool = false) {
        self.isEnabled = isEnabled
    }

    public static let defaults = ConnectionIslandSettings()
}

/// Reads and writes the island settings.
///
/// Stored on their own, not inside the pointer settings: those are part of
/// the exported configuration document.
public enum ConnectionIslandSettingsStorage {

    public static let enabledKey = "mac-sir.ui.connectionIsland"

    public static func load(from defaults: UserDefaults = .standard) -> ConnectionIslandSettings {
        ConnectionIslandSettings(isEnabled: defaults.bool(forKey: enabledKey))
    }

    public static func save(_ settings: ConnectionIslandSettings, to defaults: UserDefaults = .standard) {
        defaults.set(settings.isEnabled, forKey: enabledKey)
    }
}

/// The island settings as an observable object.
public final class ConnectionIslandSettingsStore: ObservableObject {

    @Published public var settings: ConnectionIslandSettings {
        didSet { ConnectionIslandSettingsStorage.save(settings, to: defaults) }
    }

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        settings = ConnectionIslandSettingsStorage.load(from: defaults)
    }
}

/// Where the island sits on a screen.
///
/// The numbers here are this app's own: the width is clamped to 360 points
/// and the height to 180, measured against the status bar thickness of the
/// screen the island sits on.
public enum ConnectionIslandLayout {

    /// How long the island stays on the screen after a remote connected.
    public static let dismissal: Double = 5.2

    /// The size of the island.
    public static let size = CGSize(width: 320, height: 56)

    /// The gap between the menu bar and the island.
    public static let topGap: Double = 8

    /// The frame of the island on a screen, in the coordinates of that
    /// screen: centred, below the menu bar, and never outside the screen.
    public static func frame(for screenFrame: CGRect, statusBarThickness: Double) -> CGRect {
        let width = min(size.width, screenFrame.width)
        let height = min(size.height, screenFrame.height)
        let x = screenFrame.minX + (screenFrame.width - width) / 2
        // The screen frame is in the bottom left origin of the screen, so the
        // top edge is maxY and the island hangs below the menu bar.
        let top = screenFrame.maxY - statusBarThickness - topGap
        let y = max(screenFrame.minY, top - height)
        return CGRect(x: x, y: y, width: width, height: height)
    }
}
