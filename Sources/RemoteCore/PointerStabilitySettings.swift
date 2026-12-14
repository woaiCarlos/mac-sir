import Combine
import Foundation

/// The adaptive pointer filter of the reference (feature C6).
///
/// The filter is off by default: it changes how every frame of a gesture
/// reaches the pointer, so an upgrade must not move the pointer of someone
/// who never asked for it.
public struct PointerStabilitySettings: Sendable, Equatable {

    /// Whether the pointer runs through the reference's adaptive filter.
    public var isEnabled: Bool

    /// The response level the filter uses; the reference starts on
    /// `balanced`.
    public var response: AdaptiveFilterResponse

    public init(isEnabled: Bool = false, response: AdaptiveFilterResponse = .balanced) {
        self.isEnabled = isEnabled
        self.response = response
    }

    public static let defaults = PointerStabilitySettings()
}

/// Reads and writes the stability settings.
///
/// Stored on their own, not inside the pointer settings: those are part of
/// the exported configuration document, and a new field there would make old
/// exports unreadable.
public enum PointerStabilitySettingsStorage {

    public static let enabledKey = "mac-sir.pointer.adaptiveFilterEnabled"
    public static let responseKey = "mac-sir.pointer.adaptiveFilterResponse"

    public static func load(from defaults: UserDefaults = .standard) -> PointerStabilitySettings {
        var settings = PointerStabilitySettings.defaults
        if defaults.object(forKey: enabledKey) != nil {
            settings.isEnabled = defaults.bool(forKey: enabledKey)
        }
        if let raw = defaults.string(forKey: responseKey),
           let response = AdaptiveFilterResponse(rawValue: raw) {
            settings.response = response
        }
        return settings
    }

    public static func save(_ settings: PointerStabilitySettings, to defaults: UserDefaults = .standard) {
        defaults.set(settings.isEnabled, forKey: enabledKey)
        defaults.set(settings.response.rawValue, forKey: responseKey)
    }
}

/// The stability settings as an observable object.
public final class PointerStabilitySettingsStore: ObservableObject {

    @Published public var settings: PointerStabilitySettings {
        didSet {
            PointerStabilitySettingsStorage.save(settings, to: defaults)
            onChange?(settings)
        }
    }

    /// Called whenever the settings change, on the thread that changed them -
    /// the main thread, the settings window is the only writer.
    public var onChange: ((PointerStabilitySettings) -> Void)?

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        settings = PointerStabilitySettingsStorage.load(from: defaults)
    }
}
