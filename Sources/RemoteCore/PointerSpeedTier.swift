import Combine
import Foundation

/// The speed tiers of the reference pointer model (feature C1).
///
/// The reference keeps a one byte enum whose raw value is the index into a
/// static table; the names it stores are `precise`,
/// `balanced`, `fast` and `maximum`.
public enum PointerSpeedTier: Int, Sendable, Equatable, Codable, CaseIterable {

    case precise = 0
    case balanced = 1
    case fast = 2
    case maximum = 3

    /// The name the reference stores for the tier.
    public var name: String {
        switch self {
        case .precise: return "precise"
        case .balanced: return "balanced"
        case .fast: return "fast"
        case .maximum: return "maximum"
        }
    }

    /// The value of the static table of the reference: how far the pointer
    /// travels for a movement of one unit of the surface.
    public var speed: Double {
        switch self {
        case .precise: return 520
        case .balanced: return 720
        case .fast: return 930
        case .maximum: return 1180
        }
    }

    public var title: String {
        switch self {
        case .precise: return L("精准")
        case .balanced: return L("均衡")
        case .fast: return L("快速")
        case .maximum: return L("最大")
        }
    }

    /// The tier for a name the reference stores, or nil.
    public init?(name: String) {
        guard let match = Self.allCases.first(where: { $0.name == name }) else { return nil }
        self = match
    }

    /// The tier for an index, clamped into the table.
    public static func clamped(_ index: Int) -> PointerSpeedTier {
        PointerSpeedTier(rawValue: min(max(index, 0), allCases.count - 1)) ?? .balanced
    }
}

/// The settings of the reference speed tiers.
///
/// Stored on their own, not inside the pointer settings: those are part of the
/// exported configuration document, and a new field there would make old
/// exports unreadable.
public struct PointerSpeedTierSettings: Sendable, Equatable {

    /// Whether the tiers replace the continuous speed of the settings.
    ///
    /// Off by default: it changes how fast the pointer moves.
    public var isEnabled: Bool

    /// The tier that is used while the switch is on.
    public var tier: PointerSpeedTier

    public init(isEnabled: Bool = false, tier: PointerSpeedTier = .fast) {
        self.isEnabled = isEnabled
        self.tier = tier
    }

    /// The speed the pointer has to use, or nil when the tiers are off.
    public var speed: Double? {
        isEnabled ? tier.speed : nil
    }
}

/// Reads and writes the settings of the reference speed tiers.
public enum PointerSpeedTierSettingsStorage {

    public static let enabledKey = "mac-sir.pointer.originalSpeedTiers"
    public static let tierKey = "mac-sir.pointer.originalSpeedTier"

    public static func load(from defaults: UserDefaults = .standard) -> PointerSpeedTierSettings {
        var settings = PointerSpeedTierSettings(isEnabled: defaults.bool(forKey: enabledKey))
        if defaults.object(forKey: tierKey) != nil {
            settings.tier = PointerSpeedTier.clamped(defaults.integer(forKey: tierKey))
        } else if let imported = OriginalPointerImport.read()?.tier {
            // The tiers are the only speed of the pointer now, so an app that
            // never chose one starts on the tier the reference implementation has stored.
            settings.tier = imported
        }
        return settings
    }

    public static func save(_ settings: PointerSpeedTierSettings, to defaults: UserDefaults = .standard) {
        defaults.set(settings.isEnabled, forKey: enabledKey)
        defaults.set(settings.tier.rawValue, forKey: tierKey)
    }
}

/// The settings of the reference speed tiers as an observable object.
public final class PointerSpeedTierSettingsStore: ObservableObject {

    @Published public var settings: PointerSpeedTierSettings {
        didSet { PointerSpeedTierSettingsStorage.save(settings, to: defaults) }
    }

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        settings = PointerSpeedTierSettingsStorage.load(from: defaults)
        // A property observer does not run for an assignment in the
        // initialiser, so a tier that was adopted from the reference implementation would
        // stay in memory only.  Write it out once here.
        PointerSpeedTierSettingsStorage.save(settings, to: defaults)
    }
}
