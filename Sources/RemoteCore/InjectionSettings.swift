import Combine
import Foundation

/// How key events are injected (features E5 / E11).
///
/// The reference presses the modifier keys of a shortcut before the key
/// itself; this app posts one key event that carries the flags of the whole
/// set.  Both reach most applications, so the switch is here: it changes the
/// event sequence of every shortcut that has a modifier.
public struct InjectionSettings: Sendable, Equatable {

    /// Whether a shortcut presses its modifier keys first, the way the
    /// original does.  Off by default.
    public var usesOriginalModifierKeyEvents: Bool

    public init(usesOriginalModifierKeyEvents: Bool = false) {
        self.usesOriginalModifierKeyEvents = usesOriginalModifierKeyEvents
    }
}

/// Reads and writes the injection settings.
///
/// Stored on their own, not inside the pointer settings: those are part of the
/// exported configuration document, and a new field there would make old
/// exports unreadable.
public enum InjectionSettingsStorage {

    public static let originalModifierKeyEventsKey = "mac-sir.injection.originalModifierKeyEvents"

    public static func load(from defaults: UserDefaults = .standard) -> InjectionSettings {
        InjectionSettings(usesOriginalModifierKeyEvents: defaults.bool(forKey: originalModifierKeyEventsKey))
    }

    public static func save(_ settings: InjectionSettings, to defaults: UserDefaults = .standard) {
        defaults.set(settings.usesOriginalModifierKeyEvents, forKey: originalModifierKeyEventsKey)
    }
}

/// The injection settings as an observable object.
public final class InjectionSettingsStore: ObservableObject {

    @Published public var settings: InjectionSettings {
        didSet {
            InjectionSettingsStorage.save(settings, to: defaults)
            onChange?(settings)
        }
    }

    /// Called whenever the settings change, on the thread that changed them -
    /// the main thread, the settings window is the only writer.
    public var onChange: ((InjectionSettings) -> Void)?

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        settings = InjectionSettingsStorage.load(from: defaults)
    }
}
