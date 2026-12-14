import Combine
import Foundation

/// How the app presents itself: in the Dock with a main window, or as a menu
/// bar item only.
public struct AppPresenceSettings: Sendable, Equatable {

    /// Whether the app shows in the Dock and opens a main window.
    public var showsInDock: Bool

    public init(showsInDock: Bool = true) {
        self.showsInDock = showsInDock
    }

    public static let defaults = AppPresenceSettings()
}

/// Reads and writes the settings of how the app presents itself.
public enum AppPresenceStorage {

    public static let showsInDockKey = "mac-sir.app.showsInDock"

    /// A build that never wrote the key shows in the Dock: that is what a
    /// main window is for.  A choice the user made is kept.
    public static func load(from defaults: UserDefaults = .standard) -> AppPresenceSettings {
        guard defaults.object(forKey: showsInDockKey) != nil else { return .defaults }
        return AppPresenceSettings(showsInDock: defaults.bool(forKey: showsInDockKey))
    }

    public static func save(_ settings: AppPresenceSettings, to defaults: UserDefaults = .standard) {
        defaults.set(settings.showsInDock, forKey: showsInDockKey)
    }
}

/// The settings of how the app presents itself as an observable object.
public final class AppPresenceStore: ObservableObject {

    @Published public var settings: AppPresenceSettings {
        didSet { AppPresenceStorage.save(settings, to: defaults) }
    }

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        settings = AppPresenceStorage.load(from: defaults)
    }
}
