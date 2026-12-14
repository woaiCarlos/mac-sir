import Combine
import Foundation

/// The settings of the battery reading (feature A9).
public struct BatterySettings: Sendable, Equatable {

    /// Whether the app reads the battery of the remote.
    ///
    /// Off by default: reading it needs the Bluetooth permission, and an
    /// upgrade must not ask for a permission the user never asked for.
    public var isEnabled: Bool

    public init(isEnabled: Bool = false) {
        self.isEnabled = isEnabled
    }
}

/// Reads and writes the battery settings.
public enum BatterySettingsStorage {

    public static let enabledKey = "mac-sir.battery.enabled"

    public static func load(from defaults: UserDefaults = .standard) -> BatterySettings {
        BatterySettings(isEnabled: defaults.bool(forKey: enabledKey))
    }

    public static func save(_ settings: BatterySettings, to defaults: UserDefaults = .standard) {
        defaults.set(settings.isEnabled, forKey: enabledKey)
    }
}

/// The battery settings as an observable object, so the user interface can
/// bind to them.
public final class BatterySettingsStore: ObservableObject {

    @Published public var settings: BatterySettings {
        didSet { BatterySettingsStorage.save(settings, to: defaults) }
    }

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        settings = BatterySettingsStorage.load(from: defaults)
    }
}
