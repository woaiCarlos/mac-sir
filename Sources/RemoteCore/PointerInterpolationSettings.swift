import Combine
import Foundation

/// How many delivery ticks one movement is spread over.
///
/// One is the reference: a movement reaches the pointer in one piece.  More
/// steps make the pointer smoother on a display that refreshes faster than
/// the touch surface reports, at the cost of following the finger a little
/// later.
public struct PointerInterpolationSettings: Sendable, Equatable {

    public var steps: Int

    public static let range: ClosedRange<Int> = 1...8
    public static let defaultSteps = 4

    public init(steps: Int = PointerInterpolationSettings.defaultSteps) {
        self.steps = min(max(steps, Self.range.lowerBound), Self.range.upperBound)
    }

    public var clampedSteps: Int {
        min(max(steps, Self.range.lowerBound), Self.range.upperBound)
    }
}

/// Reads and writes the interpolation setting.
///
/// Stored on its own, like the other pointer extensions: the pointer settings
/// are part of the exported configuration document, and a new field there
/// would make documents written by older builds unreadable.
public enum PointerInterpolationStorage {

    public static let stepsKey = "mac-sir.pointer.interpolationSteps"

    public static func load(from defaults: UserDefaults = .standard) -> PointerInterpolationSettings {
        guard defaults.object(forKey: stepsKey) != nil else {
            return PointerInterpolationSettings()
        }
        return PointerInterpolationSettings(steps: defaults.integer(forKey: stepsKey))
    }

    public static func save(_ settings: PointerInterpolationSettings,
                            to defaults: UserDefaults = .standard) {
        defaults.set(settings.clampedSteps, forKey: stepsKey)
    }
}

/// The interpolation setting as an observable object.
public final class PointerInterpolationSettingsStore: ObservableObject {

    @Published public var settings: PointerInterpolationSettings {
        didSet { PointerInterpolationStorage.save(settings, to: defaults) }
    }

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        settings = PointerInterpolationStorage.load(from: defaults)
        // A property observer does not run for an assignment in the
        // initialiser, so the value would live in memory only.  The default
        // is not written: a domain that holds it already says the same
        // thing, and writing it again would only mark the domain as changed
        // on every launch.
        if settings.steps != PointerInterpolationSettings.defaultSteps {
            PointerInterpolationStorage.save(settings, to: defaults)
        }
    }
}
