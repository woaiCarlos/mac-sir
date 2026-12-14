import Combine
import Foundation

/// A curve that scales a finger movement by how large it is.
///
/// The pointer has always used a single exponent: a movement of size `m`, as
/// a fraction of the surface, becomes `m^exponent`.  A curve with control
/// points tunes the slow, medium and fast range apart instead of shaping all
/// of them with one number - the reference has a `PointerCurveConfiguration`
/// for the same reason.
public struct PointerCurve: Sendable, Equatable, Codable {

    public struct Point: Sendable, Equatable, Codable {

        /// The size of a frame's movement, as a fraction of the surface.
        public var input: Double
        /// How much a movement of that size is multiplied.
        public var gain: Double

        public init(input: Double, gain: Double) {
            self.input = input
            self.gain = gain
        }
    }

    /// The smallest and largest gain the settings window offers.
    public static let gainRange: ClosedRange<Double> = 0.2...3.0

    /// The control points, sorted by input.
    public var points: [Point]

    /// - Parameter points: any order; equal inputs collapse into the last
    ///   one, gains are clamped, and fewer than two points fall back to the
    ///   linear curve.
    public init(points: [Point]) {
        var byInput: [Double: Point] = [:]
        for point in points {
            let input = max(0, point.input)
            let gain = min(max(point.gain, Self.gainRange.lowerBound), Self.gainRange.upperBound)
            byInput[input] = Point(input: input, gain: gain)
        }
        let sorted = byInput.values.sorted { $0.input < $1.input }
        self.points = sorted.count >= 2 ? sorted : PointerCurve.linear.points
    }

    /// Every movement keeps its size, which is what the exponent 1 does.
    public static let linear = PointerCurve(points: [Point(input: 0, gain: 1),
                                                    Point(input: 0.15, gain: 1)])

    /// The gain for a movement of this size: linear between the control
    /// points and clamped outside them.
    public func gain(for input: Double) -> Double {
        guard let first = points.first, let last = points.last else { return 1 }
        if input <= first.input { return first.gain }
        if input >= last.input { return last.gain }
        for index in 1..<points.count {
            let upper = points[index]
            let lower = points[index - 1]
            if input <= upper.input {
                let span = upper.input - lower.input
                guard span > 0 else { return upper.gain }
                let position = (input - lower.input) / span
                return lower.gain + (upper.gain - lower.gain) * position
            }
        }
        return last.gain
    }

    /// The size a movement of this size becomes.
    public func scaled(_ magnitude: Double) -> Double {
        magnitude * gain(for: magnitude)
    }
}

/// The settings of the control point curve.
///
/// They live next to the pointer settings instead of inside them: the pointer
/// settings are part of the exported configuration document, and a new field
/// there would make documents written by older builds unreadable.
public struct PointerCurveSettings: Sendable, Equatable {

    /// Where the three control points sit, as a fraction of the surface.
    /// 0.005 is a slow drag, 0.03 a normal movement, 0.12 a flick.
    public static let slowInput = 0.005
    public static let mediumInput = 0.03
    public static let fastInput = 0.12

    /// Whether the control point curve replaces the single exponent.
    public var usesControlPoints: Bool
    public var slowGain: Double
    public var mediumGain: Double
    public var fastGain: Double

    public init(usesControlPoints: Bool = false,
                slowGain: Double = 0.7,
                mediumGain: Double = 1,
                fastGain: Double = 1.4) {
        self.usesControlPoints = usesControlPoints
        self.slowGain = slowGain
        self.mediumGain = mediumGain
        self.fastGain = fastGain
    }

    /// The curve, or nil while the single exponent is in charge.
    public var curve: PointerCurve? {
        guard usesControlPoints else { return nil }
        return PointerCurve(points: [
            PointerCurve.Point(input: Self.slowInput, gain: slowGain),
            PointerCurve.Point(input: Self.mediumInput, gain: mediumGain),
            PointerCurve.Point(input: Self.fastInput, gain: fastGain)
        ])
    }
}

/// Reads and writes the control point curve settings.
public enum PointerCurveSettingsStorage {

    public static let enabledKey = "mac-sir.curve.points"
    public static let slowKey = "mac-sir.curve.slow"
    public static let mediumKey = "mac-sir.curve.medium"
    public static let fastKey = "mac-sir.curve.fast"

    public static func load(from defaults: UserDefaults = .standard) -> PointerCurveSettings {
        var settings = PointerCurveSettings()
        if defaults.object(forKey: enabledKey) != nil {
            settings.usesControlPoints = defaults.bool(forKey: enabledKey)
        }
        settings.slowGain = gain(defaults.object(forKey: slowKey) != nil
                                 ? defaults.double(forKey: slowKey) : settings.slowGain)
        settings.mediumGain = gain(defaults.object(forKey: mediumKey) != nil
                                   ? defaults.double(forKey: mediumKey) : settings.mediumGain)
        settings.fastGain = gain(defaults.object(forKey: fastKey) != nil
                                 ? defaults.double(forKey: fastKey) : settings.fastGain)
        return settings
    }

    public static func save(_ settings: PointerCurveSettings, to defaults: UserDefaults = .standard) {
        defaults.set(settings.usesControlPoints, forKey: enabledKey)
        defaults.set(gain(settings.slowGain), forKey: slowKey)
        defaults.set(gain(settings.mediumGain), forKey: mediumKey)
        defaults.set(gain(settings.fastGain), forKey: fastKey)
    }

    private static func gain(_ value: Double) -> Double {
        min(max(value, PointerCurve.gainRange.lowerBound), PointerCurve.gainRange.upperBound)
    }
}

/// The control point curve settings as an observable object.
public final class PointerCurveSettingsStore: ObservableObject {

    @Published public var settings: PointerCurveSettings {
        didSet { PointerCurveSettingsStorage.save(settings, to: defaults) }
    }

    private let defaults: UserDefaults

    /// - Parameter defaults: where the settings live.  The offscreen render
    ///   passes a throwaway domain, so showing the expanded page does not
    ///   change the setting of the user.
    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        settings = PointerCurveSettingsStorage.load(from: defaults)
    }
}
