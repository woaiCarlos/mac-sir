import Combine
import Foundation

/// How long the pause between presses may be for a double and a triple click.
///
/// The reference offers this as a slider from 0.20 to 1.00 seconds, and it
/// applies to every button of the remote.
public struct ButtonGestureSettings: Sendable, Equatable {

    /// The longest pause between a release and the next press that still
    /// counts as a double click.
    public var doubleClickWindow: TimeInterval

    /// The longest pause between the second release and the third press
    /// that still counts as a triple click.
    public var tripleClickWindow: TimeInterval

    public init(doubleClickWindow: TimeInterval = 0.35, tripleClickWindow: TimeInterval = 0.35) {
        self.doubleClickWindow = doubleClickWindow
        self.tripleClickWindow = tripleClickWindow
    }

    public static let defaults = ButtonGestureSettings()

    /// The smallest and largest window the UI offers.
    public static let range: ClosedRange<TimeInterval> = 0.20...1.00

    /// The double click window clamped into the range the UI offers.
    public var clampedDoubleClickWindow: TimeInterval {
        min(max(doubleClickWindow, Self.range.lowerBound), Self.range.upperBound)
    }

    /// The triple click window clamped into the range the UI offers.
    public var clampedTripleClickWindow: TimeInterval {
        min(max(tripleClickWindow, Self.range.lowerBound), Self.range.upperBound)
    }
}

/// Reads and writes the double and the triple click window.
///
/// Stored on its own, not inside the mapping: the mapping is part of the
/// exported configuration document, and a new field there would make old
/// exports unreadable.
public enum ButtonGestureSettingsStorage {

    public static let doubleClickWindowKey = "mac-sir.button.doubleClickWindow"
    public static let tripleClickWindowKey = "mac-sir.button.tripleClickWindow"

    public static func load(from defaults: UserDefaults = .standard) -> ButtonGestureSettings {
        var settings = ButtonGestureSettings.defaults
        // A configuration written before the triple click carries no entry
        // for its window; it keeps the default.
        if defaults.object(forKey: doubleClickWindowKey) != nil {
            settings.doubleClickWindow = defaults.double(forKey: doubleClickWindowKey)
        }
        if defaults.object(forKey: tripleClickWindowKey) != nil {
            settings.tripleClickWindow = defaults.double(forKey: tripleClickWindowKey)
        }
        return settings
    }

    public static func save(_ settings: ButtonGestureSettings, to defaults: UserDefaults = .standard) {
        defaults.set(settings.clampedDoubleClickWindow, forKey: doubleClickWindowKey)
        defaults.set(settings.clampedTripleClickWindow, forKey: tripleClickWindowKey)
    }
}

/// The double and the triple click window as an observable object.
public final class ButtonGestureSettingsStore: ObservableObject {

    @Published public var settings: ButtonGestureSettings {
        didSet { ButtonGestureSettingsStorage.save(settings, to: defaults) }
    }

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        settings = ButtonGestureSettingsStorage.load(from: defaults)
    }
}
