import Combine
import Foundation

/// The parameters of the pointer the settings window exposes under 调参.
///
/// They are stored on their own, not inside PointerSettings: those are part of
/// the exported configuration document, and a new field there would make
/// documents written by older builds unreadable.
public struct PointerTuningSettings: Sendable, Equatable {

    /// The cutoff of the coarse axis filter at rest, in hertz: lower removes
    /// more jitter at rest and adds lag to slow movements.
    public var coarseMinCutoff: Double

    /// How much the cutoff of the coarse axis filter follows the speed: higher
    /// cuts the lag of fast movements.
    public var coarseBeta: Double

    /// How much of the movement a contact delivers while it can still become
    /// a tap: 0 holds the pointer completely still, 1 lets everything through.
    public var tapWindowShare: Double

    /// The longest pause inside one gesture, in seconds: two frames further
    /// apart than this start a new gesture, whose first frame does not move.
    public var gestureTimeout: Double

    public init(coarseMinCutoff: Double = 3.0,
                coarseBeta: Double = 20.0,
                tapWindowShare: Double = 0.1,
                gestureTimeout: Double = 0.12) {
        self.coarseMinCutoff = coarseMinCutoff
        self.coarseBeta = coarseBeta
        self.tapWindowShare = tapWindowShare
        self.gestureTimeout = gestureTimeout
    }

    public static let defaults = PointerTuningSettings()

    public static let coarseMinCutoffRange: ClosedRange<Double> = 0.5...12
    public static let coarseBetaRange: ClosedRange<Double> = 0...60
    public static let tapWindowShareRange: ClosedRange<Double> = 0...1
    public static let gestureTimeoutRange: ClosedRange<Double> = 0.05...0.5

    /// A copy with every value inside the range the settings window offers.
    public var clamped: PointerTuningSettings {
        var copy = self
        copy.coarseMinCutoff = min(max(coarseMinCutoff, Self.coarseMinCutoffRange.lowerBound),
                                   Self.coarseMinCutoffRange.upperBound)
        copy.coarseBeta = min(max(coarseBeta, Self.coarseBetaRange.lowerBound),
                              Self.coarseBetaRange.upperBound)
        copy.tapWindowShare = min(max(tapWindowShare, Self.tapWindowShareRange.lowerBound),
                                  Self.tapWindowShareRange.upperBound)
        copy.gestureTimeout = min(max(gestureTimeout, Self.gestureTimeoutRange.lowerBound),
                                  Self.gestureTimeoutRange.upperBound)
        return copy
    }
}

/// Reads and writes the tuning in the user defaults.
public enum PointerTuningStorage {

    public static let coarseMinCutoffKey = "mac-sir.pointer.coarseMinCutoff"
    public static let coarseBetaKey = "mac-sir.pointer.coarseBeta"
    public static let tapWindowShareKey = "mac-sir.pointer.tapWindowShare"
    public static let gestureTimeoutKey = "mac-sir.pointer.gestureTimeout"

    public static func load(from defaults: UserDefaults = .standard) -> PointerTuningSettings {
        var settings = PointerTuningSettings.defaults
        if defaults.object(forKey: coarseMinCutoffKey) != nil {
            settings.coarseMinCutoff = defaults.double(forKey: coarseMinCutoffKey)
        }
        if defaults.object(forKey: coarseBetaKey) != nil {
            settings.coarseBeta = defaults.double(forKey: coarseBetaKey)
        }
        if defaults.object(forKey: tapWindowShareKey) != nil {
            settings.tapWindowShare = defaults.double(forKey: tapWindowShareKey)
        }
        if defaults.object(forKey: gestureTimeoutKey) != nil {
            settings.gestureTimeout = defaults.double(forKey: gestureTimeoutKey)
        }
        return settings.clamped
    }

    public static func save(_ settings: PointerTuningSettings,
                            to defaults: UserDefaults = .standard) {
        let clamped = settings.clamped
        defaults.set(clamped.coarseMinCutoff, forKey: coarseMinCutoffKey)
        defaults.set(clamped.coarseBeta, forKey: coarseBetaKey)
        defaults.set(clamped.tapWindowShare, forKey: tapWindowShareKey)
        defaults.set(clamped.gestureTimeout, forKey: gestureTimeoutKey)
    }
}

/// The tuning as an observable object, so the user interface can bind to it.
public final class PointerTuningStore: ObservableObject {

    @Published public var settings: PointerTuningSettings {
        didSet { PointerTuningStorage.save(settings) }
    }

    public init() {
        settings = PointerTuningStorage.load()
    }
}
