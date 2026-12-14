import Combine
import Foundation

/// The settings of the Typeless voice mode.
public struct TypelessSettings: Sendable, Equatable {

    /// Whether short presses of the Siri button drive the Typeless mode.
    /// Off by default, so an upgrade does not take the Siri button away.
    ///
    /// The value is only stored, not read: the Typeless mode is not part of
    /// the app any more.  The key is kept, because it belongs to the
    /// settings of the users who already have it.
    public var isEnabled: Bool

    /// Whether the overlay draws the 64 band spectrum.
    public var showsSpectrum: Bool

    /// The locale the recognizer listens in.
    public var localeIdentifier: String

    /// Whether a run asks the microphone of the remote first.
    ///
    /// Off by default: the remote only streams while Siri is held and the
    /// capture daemon has to be running, so an upgrade must not change where
    /// the audio of an existing setup comes from.
    public var prefersRemoteMicrophone: Bool

    public init(isEnabled: Bool = false,
                showsSpectrum: Bool = true,
                localeIdentifier: String = "zh-CN",
                prefersRemoteMicrophone: Bool = false) {
        self.isEnabled = isEnabled
        self.showsSpectrum = showsSpectrum
        self.localeIdentifier = localeIdentifier
        self.prefersRemoteMicrophone = prefersRemoteMicrophone
    }

    /// The locale the recognizer listens in.
    ///
    /// The identifier is used as it is: a locale this system does not know
    /// is reported by the recognizer itself, so nothing falls back here.
    public var locale: Locale {
        Locale(identifier: localeIdentifier)
    }
}

/// Reads and writes the Typeless settings.
public enum TypelessSettingsStorage {

    public static let enabledKey = "mac-sir.typeless.enabled"
    public static let spectrumKey = "mac-sir.typeless.spectrum"
    public static let localeKey = "mac-sir.typeless.locale"
    public static let remoteMicrophoneKey = "mac-sir.typeless.remoteMicrophone"

    public static func load(from defaults: UserDefaults = .standard) -> TypelessSettings {
        // Only an empty value is repaired here: a locale the recognizer does
        // not know is reported by the recognizer itself, and the identifier
        // is stored in the hyphenated form the Speech framework takes.
        let storedLocale = defaults.string(forKey: localeKey) ?? "zh-CN"
        let identifier = storedLocale.isEmpty ? "zh-CN" : storedLocale
        return TypelessSettings(isEnabled: defaults.bool(forKey: enabledKey),
                                showsSpectrum: defaults.object(forKey: spectrumKey) as? Bool ?? true,
                                localeIdentifier: identifier,
                                prefersRemoteMicrophone: defaults.bool(forKey: remoteMicrophoneKey))
    }

    public static func save(_ settings: TypelessSettings, to defaults: UserDefaults = .standard) {
        defaults.set(settings.isEnabled, forKey: enabledKey)
        defaults.set(settings.showsSpectrum, forKey: spectrumKey)
        defaults.set(settings.localeIdentifier, forKey: localeKey)
        defaults.set(settings.prefersRemoteMicrophone, forKey: remoteMicrophoneKey)
    }
}

/// The Typeless settings as an observable object.
public final class TypelessSettingsStore: ObservableObject {

    @Published public var settings: TypelessSettings {
        didSet { TypelessSettingsStorage.save(settings, to: defaults) }
    }

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        settings = TypelessSettingsStorage.load(from: defaults)
    }
}
