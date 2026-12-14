import Combine
import Foundation

/// The response curve of the reference pointer model (feature C1).
///
/// The reference does not scale a movement by its size alone.  It turns the
/// movement into a *progress* between 0 and 1 - how fast the finger is moving
/// across the surface - runs that progress through a response curve and
/// interpolates between a slow and a fast gain:
///
///     gain = slowGain + (fastGain − slowGain) · response(progress)
///
/// The response curve is a pair of cubic Bézier curves that share the
/// parameter t:
///
///     input(t)  = 3t(1−t)²·first.x + 3t²(1−t)·second.x + t³
///     output(t) = 3t(1−t)²·first.y + 3t²(1−t)·second.y + t³
///
/// both with the fixed end values 0 and 1.  `response(at:)` inverts the input
/// curve - eight Newton steps, each clamped to 0…1 - and evaluates the output
/// curve at the t it found.  With the control values 1/3 and 2/3 both curves
/// are the straight line, which is why the defaults of the reference are an
/// identity response.
///
/// All of this was recovered from the binary (`PointerCurveConfiguration`,
/// `responseProgress(at:)` and its only caller
/// `deliverPendingPointerMove`).  The caller multiplies the gain
/// by three more factors: a value from a static table (the speed tiers of
/// 0.63.0), a 1.08 factor while a drag lock runs (0.64.0) and a value that is
/// raised to at least 0.1 - the last one has no counterpart here.
public struct PointerResponseCurve: Sendable, Equatable {

    /// One control point of both curves: an input value and an output value.
    public struct ControlPoint: Sendable, Equatable {

        /// The control value of the input curve.
        public var x: Double

        /// The control value of the output curve.
        public var y: Double

        public init(x: Double, y: Double) {
            self.x = x
            self.y = y
        }
    }

    /// The range the reference validates the slow gain against.
    public static let slowGainRange: ClosedRange<Double> = 0.1...1.5
    /// The range the reference validates the fast gain against.
    public static let fastGainRange: ClosedRange<Double> = 0.5...4.0
    /// The range this implementation offers for the control values.
    ///
    /// The reference allows a control value slightly below zero; a Bézier
    /// control value outside 0…1 makes the curve leave its range, so the
    /// settings stay inside it.
    public static let controlValueRange: ClosedRange<Double> = 0...1

    /// The interval between two frames is clamped into this range before the
    /// speed is computed: 1/240 s to 1/30 s.
    public static let intervalRange: ClosedRange<Double> = (1.0 / 240.0)...(1.0 / 30.0)

    /// The first control point of both curves.
    public var first: ControlPoint

    /// The second control point of both curves.
    public var second: ControlPoint

    /// The gain of a movement that does not move at all.
    public var slowGain: Double

    /// The gain of the fastest movement.
    public var fastGain: Double

    /// Both curves linear and both gains 1: every movement keeps its size.
    public static let identity = PointerResponseCurve(first: ControlPoint(x: 1.0 / 3.0, y: 1.0 / 3.0),
                                                     second: ControlPoint(x: 2.0 / 3.0, y: 2.0 / 3.0),
                                                     slowGain: 1,
                                                     fastGain: 1)

    /// - Parameters are clamped into the ranges the reference validates; the
    ///   fast gain is never smaller than the slow one.
    public init(first: ControlPoint,
                second: ControlPoint,
                slowGain: Double,
                fastGain: Double) {
        self.first = ControlPoint(x: Self.clamp(first.x, to: Self.controlValueRange),
                                  y: Self.clamp(first.y, to: Self.controlValueRange))
        self.second = ControlPoint(x: Self.clamp(second.x, to: Self.controlValueRange),
                                   y: Self.clamp(second.y, to: Self.controlValueRange))
        let slow = Self.clamp(slowGain, to: Self.slowGainRange)
        self.slowGain = slow
        self.fastGain = max(slow, Self.clamp(fastGain, to: Self.fastGainRange))
    }

    /// The response for an input progress between 0 and 1.
    ///
    /// Exactly the algorithm of the reference: the input curve is inverted
    /// with eight Newton steps that start at the progress itself and clamp
    /// every step to 0…1, then the output curve is evaluated at the t that
    /// was found.
    public func response(at progress: Double) -> Double {
        var t = 0.0
        if progress <= 0 {
            t = 0
        } else if progress >= 1 {
            t = 1
        } else {
            t = progress
            for _ in 0..<8 {
                let oneMinus = 1 - t
                let three = 3 * oneMinus
                let threeSquared = oneMinus * three
                let derivative = threeSquared * first.x
                    + 6 * t * oneMinus * (second.x - first.x)
                    + 3 * t * t * (1 - second.x)
                // A flat input curve has no inverse; the reference stops here.
                if derivative <= 1.1e-6 { break }
                // threeSquared is already 3(1−t)², so the first term is
                // t · 3(1−t)² · first.x.
                let value = t * threeSquared * first.x
                    + 3 * t * t * oneMinus * second.x
                    + t * t * t
                t -= (value - progress) / derivative
                if t > 1 { t = 1 } else if t <= 0 { t = 0 }
            }
        }

        let oneMinus = 1 - t
        let three = 3 * oneMinus
        let threeSquared = oneMinus * three
        return t * threeSquared * first.y + 3 * t * t * oneMinus * second.y + t * t * t
    }

    /// The gain for an input progress: the slow gain at rest, the fast gain
    /// at full speed, and the response curve in between.
    public func gain(at progress: Double) -> Double {
        slowGain + (fastGain - slowGain) * response(at: progress)
    }

    /// The progress the reference derives from a movement.
    ///
    /// The distance of the movement is divided by the interval since the
    /// previous frame - clamped into `intervalRange` - which is the speed of
    /// the finger in surface units per second; 0.025 of that speed is
    /// progress 0 and 1.175 is progress 1.
    public static func progress(distance: Double, interval: TimeInterval) -> Double {
        guard distance > 0 else { return 0 }
        let clamped = min(max(interval, intervalRange.lowerBound), intervalRange.upperBound)
        guard clamped > 0 else { return 0 }
        let speed = distance / clamped
        return min(max((speed - 0.025) / 1.15, 0), 1)
    }

    private static func clamp(_ value: Double, to range: ClosedRange<Double>) -> Double {
        min(max(value, range.lowerBound), range.upperBound)
    }
}

/// The settings of the response curve.
///
/// Stored on their own, like the three point curve: the pointer settings are
/// part of the exported configuration document, and a new field there would
/// make documents written by older builds unreadable.
public struct PointerResponseSettings: Sendable, Equatable {

    /// Whether the response curve replaces the single exponent and the three
    /// point curve.  Off by default.
    public var isEnabled: Bool

    public var firstX: Double
    public var firstY: Double
    public var secondX: Double
    public var secondY: Double
    public var slowGain: Double
    public var fastGain: Double

    public init(isEnabled: Bool = false,
                firstX: Double = 1.0 / 3.0,
                firstY: Double = 1.0 / 3.0,
                secondX: Double = 2.0 / 3.0,
                secondY: Double = 2.0 / 3.0,
                slowGain: Double = 1,
                fastGain: Double = 1) {
        self.isEnabled = isEnabled
        self.firstX = firstX
        self.firstY = firstY
        self.secondX = secondX
        self.secondY = secondY
        self.slowGain = slowGain
        self.fastGain = fastGain
    }

    /// The curve, or nil while the other shapes are in charge.
    public var curve: PointerResponseCurve? {
        guard isEnabled else { return nil }
        return PointerResponseCurve(first: .init(x: firstX, y: firstY),
                                    second: .init(x: secondX, y: secondY),
                                    slowGain: slowGain,
                                    fastGain: fastGain)
    }
}

/// Reads and writes the response curve settings.
public enum PointerResponseSettingsStorage {

    public static let enabledKey = "mac-sir.response.enabled"
    public static let firstXKey = "mac-sir.response.firstX"
    public static let firstYKey = "mac-sir.response.firstY"
    public static let secondXKey = "mac-sir.response.secondX"
    public static let secondYKey = "mac-sir.response.secondY"
    public static let slowKey = "mac-sir.response.slow"
    public static let fastKey = "mac-sir.response.fast"

    public static func load(from defaults: UserDefaults = .standard) -> PointerResponseSettings {
        var settings = PointerResponseSettings()
        settings.isEnabled = defaults.bool(forKey: enabledKey)
        settings.firstX = value(defaults, firstXKey, settings.firstX)
        settings.firstY = value(defaults, firstYKey, settings.firstY)
        settings.secondX = value(defaults, secondXKey, settings.secondX)
        settings.secondY = value(defaults, secondYKey, settings.secondY)
        settings.slowGain = value(defaults, slowKey, settings.slowGain)
        settings.fastGain = value(defaults, fastKey, settings.fastGain)
        return settings
    }

    public static func save(_ settings: PointerResponseSettings, to defaults: UserDefaults = .standard) {
        defaults.set(settings.isEnabled, forKey: enabledKey)
        defaults.set(settings.firstX, forKey: firstXKey)
        defaults.set(settings.firstY, forKey: firstYKey)
        defaults.set(settings.secondX, forKey: secondXKey)
        defaults.set(settings.secondY, forKey: secondYKey)
        defaults.set(settings.slowGain, forKey: slowKey)
        defaults.set(settings.fastGain, forKey: fastKey)
    }

    private static func value(_ defaults: UserDefaults, _ key: String, _ fallback: Double) -> Double {
        defaults.object(forKey: key) != nil ? defaults.double(forKey: key) : fallback
    }
}

/// The response curve settings as an observable object.
public final class PointerResponseSettingsStore: ObservableObject {

    @Published public var settings: PointerResponseSettings {
        didSet { PointerResponseSettingsStorage.save(settings, to: defaults) }
    }

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        settings = PointerResponseSettingsStorage.load(from: defaults)
    }
}
