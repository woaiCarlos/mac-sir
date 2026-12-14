
import Combine
import Foundation

/// The pointer settings of the reference, with the defaults its binary uses.
///
/// Every default was read from the reference: MappingStore.defaults
/// builds them, and the constants are the ones the fallback
/// branches load.
public struct OriginalPointerSettings: Sendable, Equatable {

    /// Whether the pointer runs through the pipeline of the reference:
    /// adaptive filter, gesture arbiter, 60 Hz delivery and the gain chain.
    public var isEnabled: Bool

    /// the pointer dead zone.  It is not a movement dead zone: it is
    /// the base of the jitter radius of the adaptive filter.  The reference
    /// writes 0.001 and never changes it.
    public var deadzone: Double

    /// the pointer sensitivity.  The reference writes 1.0 and no
    /// setting ever changes it, so max(sensitivity, 0.1) is 1.0 there.
    public var sensitivity: Double

    /// the response level: which row of the three filter tables the
    /// adaptive filter uses.  The reference starts on balanced.
    public var response: AdaptiveFilterResponse

    /// PointerCurveConfiguration: the gain of a movement that does not move
    /// at all and of the fastest movement.
    public var slowGain: Double
    public var fastGain: Double

    /// The two control points of the response curve; both curves share the
    /// parameter t, so the input curve is the identity only when the two x
    /// values are 1/3 and 2/3.
    public var firstX: Double
    public var firstY: Double
    public var secondX: Double
    public var secondY: Double

    /// CursorController how long the pointer stays still after
    /// the touch surface is released.
    public var postClickFreeze: Double

    /// The defaults of the reference.
    ///
    /// The curve is not the identity: the fallback loads
    /// slowGain 0.54, fastGain 1.24,
    /// control point 1 = (1/3, 2/3) and control point 2 = (2/3, 1).  With the
    /// input curve at 1/3 and 2/3 the parameter t is the progress itself, so
    /// the response is 2p - p^2: 0.54 at rest, 1.065 at half speed, 1.24 at
    /// full speed.
    public static let defaults = OriginalPointerSettings(isEnabled: true,
                                                        deadzone: 0.001,
                                                        sensitivity: 1,
                                                        response: .balanced,
                                                        slowGain: 0.54,
                                                        fastGain: 1.24,
                                                        firstX: 1.0 / 3.0,
                                                        firstY: 2.0 / 3.0,
                                                        secondX: 2.0 / 3.0,
                                                        secondY: 1,
                                                        postClickFreeze: 0.12)

    public static let deadzoneRange: ClosedRange<Double> = 0...0.05
    public static let sensitivityRange: ClosedRange<Double> = 0.1...4

    public init(isEnabled: Bool,
                deadzone: Double,
                sensitivity: Double,
                response: AdaptiveFilterResponse,
                slowGain: Double,
                fastGain: Double,
                firstX: Double,
                firstY: Double,
                secondX: Double,
                secondY: Double,
                postClickFreeze: Double) {
        self.isEnabled = isEnabled
        self.deadzone = deadzone
        self.sensitivity = sensitivity
        self.response = response
        self.slowGain = slowGain
        self.fastGain = fastGain
        self.firstX = firstX
        self.firstY = firstY
        self.secondX = secondX
        self.secondY = secondY
        self.postClickFreeze = postClickFreeze
    }

    public var clamped: OriginalPointerSettings {
        var copy = self
        copy.deadzone = min(max(deadzone, Self.deadzoneRange.lowerBound),
                            Self.deadzoneRange.upperBound)
        copy.sensitivity = min(max(sensitivity, Self.sensitivityRange.lowerBound),
                               Self.sensitivityRange.upperBound)
        copy.postClickFreeze = min(max(postClickFreeze,
                                       OriginalPointerSuppression.postClickFreezeRange.lowerBound),
                                  OriginalPointerSuppression.postClickFreezeRange.upperBound)
        return copy
    }

    /// The response curve the gain chain runs the progress through.
    public var curve: PointerResponseCurve {
        PointerResponseCurve(first: .init(x: firstX, y: firstY),
                             second: .init(x: secondX, y: secondY),
                             slowGain: slowGain,
                             fastGain: fastGain)
    }

    /// The suppression the delivery uses.
    public var suppression: OriginalPointerSuppression {
        var value = OriginalPointerSuppression()
        value.postClickFreezeDuration = postClickFreeze
        return value
    }
}

/// Reads and writes the settings of the reference pointer.
///
/// Stored on their own, like the other pointer extensions: the pointer
/// settings are part of the exported configuration document, and a new field
/// there would make documents written by older builds unreadable.
public enum OriginalPointerSettingsStorage {

    public static let enabledKey = "mac-sir.original.enabled"
    public static let deadzoneKey = "mac-sir.original.deadzone"
    public static let sensitivityKey = "mac-sir.original.sensitivity"
    public static let responseKey = "mac-sir.original.response"
    public static let slowKey = "mac-sir.original.curve.slow"
    public static let fastKey = "mac-sir.original.curve.fast"
    public static let firstXKey = "mac-sir.original.curve.firstX"
    public static let firstYKey = "mac-sir.original.curve.firstY"
    public static let secondXKey = "mac-sir.original.curve.secondX"
    public static let secondYKey = "mac-sir.original.curve.secondY"
    public static let postClickFreezeKey = "mac-sir.original.postClickFreeze"
    public static let importedKey = "mac-sir.original.importedFromLegacy"
    public static let importedSummaryKey = "mac-sir.original.importedSummary"
    public static let deadzoneResetKey = "mac-sir.original.deadzoneImportReset"

    public static func load(from defaults: UserDefaults = .standard) -> OriginalPointerSettings {
        var settings = OriginalPointerSettings.defaults
        if defaults.object(forKey: enabledKey) != nil {
            settings.isEnabled = defaults.bool(forKey: enabledKey)
        }
        settings.deadzone = value(defaults, deadzoneKey, settings.deadzone)
        settings.sensitivity = value(defaults, sensitivityKey, settings.sensitivity)
        if let raw = defaults.string(forKey: responseKey),
           let response = AdaptiveFilterResponse(rawValue: raw) {
            settings.response = response
        }
        settings.slowGain = value(defaults, slowKey, settings.slowGain)
        settings.fastGain = value(defaults, fastKey, settings.fastGain)
        settings.firstX = value(defaults, firstXKey, settings.firstX)
        settings.firstY = value(defaults, firstYKey, settings.firstY)
        settings.secondX = value(defaults, secondXKey, settings.secondX)
        settings.secondY = value(defaults, secondYKey, settings.secondY)
        settings.postClickFreeze = value(defaults, postClickFreezeKey, settings.postClickFreeze)
        return settings
    }

    public static func save(_ settings: OriginalPointerSettings, to defaults: UserDefaults = .standard) {
        let clamped = settings.clamped
        defaults.set(clamped.isEnabled, forKey: enabledKey)
        defaults.set(clamped.deadzone, forKey: deadzoneKey)
        defaults.set(clamped.sensitivity, forKey: sensitivityKey)
        defaults.set(clamped.response.rawValue, forKey: responseKey)
        defaults.set(clamped.slowGain, forKey: slowKey)
        defaults.set(clamped.fastGain, forKey: fastKey)
        defaults.set(clamped.firstX, forKey: firstXKey)
        defaults.set(clamped.firstY, forKey: firstYKey)
        defaults.set(clamped.secondX, forKey: secondXKey)
        defaults.set(clamped.secondY, forKey: secondYKey)
        defaults.set(clamped.postClickFreeze, forKey: postClickFreezeKey)
    }

    private static func value(_ defaults: UserDefaults, _ key: String, _ fallback: Double) -> Double {
        defaults.object(forKey: key) != nil ? defaults.double(forKey: key) : fallback
    }

    /// Whether the domain holds nothing but the defaults.
    ///
    /// The values the import brought in and the dead zone the reset put back
    /// are not the defaults, and they have to reach the domain: the next
    /// launch finds the markers set and would fall back to the defaults.
    static func holdsOnlyDefaults(_ defaults: UserDefaults) -> Bool {
        let fallback = OriginalPointerSettings.defaults.clamped
        return holds(defaults, enabledKey, fallback.isEnabled)
            && holds(defaults, deadzoneKey, fallback.deadzone)
            && holds(defaults, sensitivityKey, fallback.sensitivity)
            && holds(defaults, responseKey, fallback.response.rawValue)
            && holds(defaults, slowKey, fallback.slowGain)
            && holds(defaults, fastKey, fallback.fastGain)
            && holds(defaults, firstXKey, fallback.firstX)
            && holds(defaults, firstYKey, fallback.firstY)
            && holds(defaults, secondXKey, fallback.secondX)
            && holds(defaults, secondYKey, fallback.secondY)
            && holds(defaults, postClickFreezeKey, fallback.postClickFreeze)
    }

    private static func holds(_ defaults: UserDefaults, _ key: String, _ value: Bool) -> Bool {
        guard defaults.object(forKey: key) != nil else { return true }
        return defaults.bool(forKey: key) == value
    }

    private static func holds(_ defaults: UserDefaults, _ key: String, _ value: Double) -> Bool {
        guard defaults.object(forKey: key) != nil else { return true }
        return defaults.double(forKey: key) == value
    }

    private static func holds(_ defaults: UserDefaults, _ key: String, _ value: String) -> Bool {
        guard defaults.object(forKey: key) != nil else { return true }
        return defaults.string(forKey: key) == value
    }
}

/// The pointer values an earlier install of this app has stored, read once
/// from its preferences.
///
/// The preferences of a release that used a different defaults domain are
/// read once and adopted, so an update does not reset the pointer to its
/// defaults.  The keys are the ones of that older release; a machine that
/// never ran it has no such domain and nothing is imported.
public enum OriginalPointerImport {

    public static let domain = "com.mac-sir.legacy"

    public static var preferencesURL: URL {
        URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Library/Preferences/\(domain).plist")
    }

    public struct Values: Sendable, Equatable {
        public var tier: PointerSpeedTier?
        public var response: AdaptiveFilterResponse?
        public var deadzone: Double?
        public var sensitivity: Double?
        public var postClickFreeze: Double?
        public var ringEdgeDistance: Double?

        public init() {}
    }

    /// Reads the preferences of the older release, or nil when the file is
    /// not there or cannot be read.
    public static func read(from url: URL = preferencesURL) -> Values? {
        guard let data = try? Data(contentsOf: url),
              let plist = try? PropertyListSerialization.propertyList(from: data,
                                                                    options: [],
                                                                    format: nil),
              let dictionary = plist as? [String: Any] else { return nil }
        var values = Values()
        if let raw = dictionary["legacy-cursor-speed"] as? String {
            values.tier = PointerSpeedTier(name: raw)
        }
        if let raw = dictionary["legacy-pointer-response"] as? String {
            values.response = AdaptiveFilterResponse(rawValue: raw)
        }
        values.deadzone = double(dictionary["legacy-pointer-deadzone"])
        values.sensitivity = double(dictionary["legacy-pointer-sensitivity"])
        values.postClickFreeze = double(dictionary["legacy-post-click-freeze"])
        values.ringEdgeDistance = double(dictionary["legacy-a1962-ring-edge-distance"])
        return values
    }

    /// The older release stored some of these as strings and some as numbers.
    private static func double(_ value: Any?) -> Double? {
        if let number = value as? NSNumber { return number.doubleValue }
        if let string = value as? String { return Double(string) }
        return nil
    }
}

/// The settings of the reference pointer as an observable object.
public final class OriginalPointerSettingsStore: ObservableObject {

    @Published public var settings: OriginalPointerSettings {
        didSet { OriginalPointerSettingsStorage.save(settings, to: defaults) }
    }

    /// What the one time import from the reference implementation brought in, or nil.
    public private(set) var importedSummary: String?

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        var loaded = OriginalPointerSettingsStorage.load(from: defaults)
        var summary = defaults.string(forKey: OriginalPointerSettingsStorage.importedSummaryKey)

        // The values the reference implementation has stored are brought over once, and
        // only where this app has nothing of its own: a value the user set
        // here is never overwritten.
        if !defaults.bool(forKey: OriginalPointerSettingsStorage.importedKey) {
            // The marker is set only when the preferences of the reference
            // could be read: a read that fails must not close the door, the
            // next start tries again.
            if let values = OriginalPointerImport.read() {
                defaults.set(true, forKey: OriginalPointerSettingsStorage.importedKey)
                var parts: [String] = []
                // The dead zone is not imported: the pointer dead zone
                // of the reference is a constant 0.001 that no preference
                // changes, so a value read out of its preferences
                // was never the base of its jitter radius.
                if defaults.object(forKey: OriginalPointerSettingsStorage.sensitivityKey) == nil,
                   let sensitivity = values.sensitivity {
                    loaded.sensitivity = sensitivity
                    parts.append(String(format: L("灵敏度 %.2f"), sensitivity))
                }
                if defaults.object(forKey: OriginalPointerSettingsStorage.responseKey) == nil,
                   let response = values.response {
                    loaded.response = response
                    parts.append(L("响应 ") + L(response.rawValue))
                }
                if defaults.object(forKey: OriginalPointerSettingsStorage.postClickFreezeKey) == nil,
                   let freeze = values.postClickFreeze {
                    loaded.postClickFreeze = freeze
                    parts.append(String(format: L("点击冻结 %.2f 秒"), freeze))
                }
                if !parts.isEmpty {
                    summary = parts.joined(separator: "、")
                    defaults.set(summary, forKey: OriginalPointerSettingsStorage.importedSummaryKey)
                }
            }
        }
        // An install that got the dead zone from the import moves in lumps:
        // the filter holds every frame that travels less than 0.28 * jitter,
        // and a base of 0.0068 makes that several times the constant of the
        // original.  The constant goes back once.
        if !defaults.bool(forKey: OriginalPointerSettingsStorage.deadzoneResetKey) {
            defaults.set(true, forKey: OriginalPointerSettingsStorage.deadzoneResetKey)
            if defaults.object(forKey: OriginalPointerSettingsStorage.deadzoneKey) != nil,
               loaded.deadzone != OriginalPointerSettings.defaults.deadzone {
                loaded.deadzone = OriginalPointerSettings.defaults.deadzone
                summary = (summary.map { $0 + "、" } ?? "") + L("防抖死区改回 0.001")
                defaults.set(summary, forKey: OriginalPointerSettingsStorage.importedSummaryKey)
            }
        }
        settings = loaded.clamped
        importedSummary = summary
        // A property observer does not run for an assignment in the
        // initialiser, so the values the import brought in would live only in
        // memory: the next launch finds the import flag set and would fall
        // back to the defaults.  Write them out once here.
        //
        // The write is skipped when the settings are the defaults and the
        // domain holds nothing else: writing the same values again would
        // only mark the domain as changed on every launch.  A domain that
        // holds something else - the values the import brought in, the dead
        // zone the reset put back - is written, so nothing is lost.
        let fallback = OriginalPointerSettings.defaults.clamped
        if settings != fallback || !OriginalPointerSettingsStorage.holdsOnlyDefaults(defaults) {
            OriginalPointerSettingsStorage.save(settings, to: defaults)
        }
    }
}
