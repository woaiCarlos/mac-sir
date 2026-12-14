import Combine
import Foundation

/// How much of the surface the top band of the edge scroll covers.
///
/// The side bands and the top band used to share one width; a top band that is
/// as narrow as the side bands is easy to miss, and a touch that lands just
/// outside it moves the pointer instead of scrolling.  The top band therefore
/// has its own width.
public struct EdgeScrollTopWidthSettings: Sendable, Equatable {

    /// How much of the surface the top band covers, as a fraction.
    public var topWidth: Double

    public init(topWidth: Double = 0.35) {
        self.topWidth = topWidth
    }

    public static let defaults = EdgeScrollTopWidthSettings()

    /// The smallest and largest top band the UI offers.
    public static let range: ClosedRange<Double> = 0.05...0.4

    /// The width clamped into the range the UI offers.
    public var clampedTopWidth: Double {
        min(max(topWidth, Self.range.lowerBound), Self.range.upperBound)
    }
}

/// Reads and writes the top band width.
///
/// Stored on its own, not inside the pointer settings: those are part of the
/// exported configuration document, and a new field there would make old
/// exports unreadable.
public enum EdgeScrollTopWidthStorage {

    public static let topWidthKey = "mac-sir.pointer.edgeScrollTopWidth"

    public static func load(from defaults: UserDefaults = .standard) -> EdgeScrollTopWidthSettings {
        guard defaults.object(forKey: topWidthKey) != nil else { return .defaults }
        return EdgeScrollTopWidthSettings(topWidth: defaults.double(forKey: topWidthKey))
    }

    public static func save(_ settings: EdgeScrollTopWidthSettings, to defaults: UserDefaults = .standard) {
        defaults.set(settings.clampedTopWidth, forKey: topWidthKey)
    }
}

/// The top band width as an observable object.
public final class EdgeScrollTopWidthStore: ObservableObject {

    @Published public var settings: EdgeScrollTopWidthSettings {
        didSet { EdgeScrollTopWidthStorage.save(settings, to: defaults) }
    }

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        settings = EdgeScrollTopWidthStorage.load(from: defaults)
    }
}
