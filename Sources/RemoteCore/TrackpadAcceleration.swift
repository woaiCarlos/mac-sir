import Combine
import Foundation

/// The pointer acceleration of the MacBook trackpad.
///
/// macOS does not scale a finger movement by its size.  It turns the movement
/// into a speed - inches per second - and runs that speed through a curve of
/// three segments.  The algorithm is Apple's, published in the open source
/// IOHIDFamily (`IOHIDParametricAcceleration`):
///
///   1. a polynomial up to the first tangent speed,
///      `G1·v + (G2·v)² + (G3·v)³ + (G4·v)⁴`,
///   2. the tangent line of that polynomial up to the second tangent speed,
///      `m0·v + b0`,
///   3. a square root above it that touches the line, `√(m1·v + b1)`.
///
/// The coefficients are not a secret: every Mac carries them in the
/// IORegistry, in `HIDAccelCurves` of its own trackpad.  `table` is the
/// table of this Mac (MacBookPro18,1), read with `ioreg -l -w 0`; the values
/// there are 16.16 fixed point numbers, which is why every coefficient below
/// is written as `raw / 65536`.
///
/// `index` chooses the row: 0 is the row without any acceleration - the
/// pointer moves exactly as far as the finger, at every speed - and 3 is the
/// strongest one.  Between two rows every coefficient is interpolated
/// linearly, the way `CreateWithParameters` does it.
///
/// This is an implementation of the published formula, not a copy of Apple's
/// source.
public struct TrackpadAcceleration: Sendable, Equatable {

    /// One row of the table of the trackpad.
    public struct Row: Sendable, Equatable {

        /// The position of the row on the acceleration scale.
        public let index: Double
        /// The gain of the linear term of the first segment.
        public let gainLinear: Double
        /// The gain of the quadratic term of the first segment.
        public let gainParabolic: Double
        /// The gain of the cubic term of the first segment.
        public let gainCubic: Double
        /// The gain of the quartic term of the first segment.
        public let gainQuartic: Double
        /// Where the polynomial ends and its tangent line begins.
        public let tangentLinear: Double
        /// Where the tangent line ends and the square root begins.
        public let tangentParabolicRoot: Double

        public init(index: Double,
                    gainLinear: Double,
                    gainParabolic: Double,
                    gainCubic: Double,
                    gainQuartic: Double,
                    tangentLinear: Double,
                    tangentParabolicRoot: Double) {
            self.index = index
            self.gainLinear = gainLinear
            self.gainParabolic = gainParabolic
            self.gainCubic = gainCubic
            self.gainQuartic = gainQuartic
            self.tangentLinear = tangentLinear
            self.tangentParabolicRoot = tangentParabolicRoot
        }
    }

    /// The table of the trackpad of this Mac, weakest row first.
    ///
    /// Read from `HIDAccelCurves` of the trackpad in the IORegistry; the raw
    /// values are 16.16 fixed point numbers.
    public static let table: [Row] = [
        Row(index: 0 / 65536.0,
            gainLinear: 65536 / 65536.0, gainParabolic: 0 / 65536.0,
            gainCubic: 0 / 65536.0, gainQuartic: 0 / 65536.0,
            tangentLinear: 484966 / 65536.0, tangentParabolicRoot: 1376256 / 65536.0),
        Row(index: 8192 / 65536.0,
            gainLinear: 64881 / 65536.0, gainParabolic: 32768 / 65536.0,
            gainCubic: 5243 / 65536.0, gainQuartic: 0 / 65536.0,
            tangentLinear: 478413 / 65536.0, tangentParabolicRoot: 1310720 / 65536.0),
        Row(index: 32768 / 65536.0,
            gainLinear: 64225 / 65536.0, gainParabolic: 43254 / 65536.0,
            gainCubic: 6554 / 65536.0, gainQuartic: 0 / 65536.0,
            tangentLinear: 471859 / 65536.0, tangentParabolicRoot: 1245184 / 65536.0),
        Row(index: 45056 / 65536.0,
            gainLinear: 62915 / 65536.0, gainParabolic: 54395 / 65536.0,
            gainCubic: 7864 / 65536.0, gainQuartic: 0 / 65536.0,
            tangentLinear: 465306 / 65536.0, tangentParabolicRoot: 1179648 / 65536.0),
        Row(index: 57344 / 65536.0,
            gainLinear: 61604 / 65536.0, gainParabolic: 65536 / 65536.0,
            gainCubic: 9830 / 65536.0, gainQuartic: 0 / 65536.0,
            tangentLinear: 458752 / 65536.0, tangentParabolicRoot: 1114112 / 65536.0),
        Row(index: 65536 / 65536.0,
            gainLinear: 60293 / 65536.0, gainParabolic: 75366 / 65536.0,
            gainCubic: 11796 / 65536.0, gainQuartic: 0 / 65536.0,
            tangentLinear: 458752 / 65536.0, tangentParabolicRoot: 1048576 / 65536.0),
        Row(index: 98304 / 65536.0,
            gainLinear: 58327 / 65536.0, gainParabolic: 85197 / 65536.0,
            gainCubic: 13763 / 65536.0, gainQuartic: 0 / 65536.0,
            tangentLinear: 458752 / 65536.0, tangentParabolicRoot: 983040 / 65536.0),
        Row(index: 131072 / 65536.0,
            gainLinear: 56361 / 65536.0, gainParabolic: 95027 / 65536.0,
            gainCubic: 15729 / 65536.0, gainQuartic: 0 / 65536.0,
            tangentLinear: 458752 / 65536.0, tangentParabolicRoot: 917504 / 65536.0),
        Row(index: 163840 / 65536.0,
            gainLinear: 54395 / 65536.0, gainParabolic: 108790 / 65536.0,
            gainCubic: 18350 / 65536.0, gainQuartic: 0 / 65536.0,
            tangentLinear: 458752 / 65536.0, tangentParabolicRoot: 851968 / 65536.0),
        Row(index: 196608 / 65536.0,
            gainLinear: 65536 / 65536.0, gainParabolic: 123208 / 65536.0,
            gainCubic: 23593 / 65536.0, gainQuartic: 0 / 65536.0,
            tangentLinear: 458752 / 65536.0, tangentParabolicRoot: 786432 / 65536.0)
    ]

    /// The scale the reference multiplies the result with.
    public static let cursorScale: Double = 96.0 / 67.0

    /// The rows the settings window offers.
    public static let indexRange: ClosedRange<Double> = 0...3

    /// The row the pointer uses when the user never chose one: the standard
    /// row of the trackpad, which is 1:1 at a slow speed and accelerates
    /// above it.
    public static let defaultIndex: Double = 1

    /// How large the touch surface of the remote is, in inches.
    ///
    /// An estimate, never measured on the remote: the surface of an A1962 is
    /// roughly 33 × 40 mm and a report spans it from 0 to 1, so one unit of a
    /// report is about 1.4 inches.  It only decides where the knees of the
    /// curve sit - a surface that is 10 % larger moves them by 10 %.
    public static let touchSurfaceInches: Double = 1.4

    /// The speed the settings call normal: the finger crosses the whole
    /// surface twice a second, half a second for a crossing.
    public static let referenceSurfaceSpeed: Double = 2

    /// The reference speed in inches per second.
    public static var referenceSpeed: Double { referenceSurfaceSpeed * touchSurfaceInches }

    /// The row of the table this curve uses.
    public let index: Double

    /// The coefficients the index stands for.
    public let row: Row

    /// Where the first segment ends.
    private let tangent0: Double
    /// Where the second segment ends.
    private let tangent1: Double
    /// The slope of the tangent line.
    private let m0: Double
    /// The offset of the tangent line.
    private let b0: Double
    /// The factor inside the square root.
    private let m1: Double
    /// The offset inside the square root.
    private let b1: Double
    /// The gain of the reference speed.
    ///
    /// It is a constant of this curve: `relativeGain(for:)` divides by it,
    /// and the value never changes, so it is computed once.
    private let referenceGain: Double

    /// - Parameter index: the row of the table, clamped into `indexRange`.
    public init(index: Double = TrackpadAcceleration.defaultIndex) {
        let clamped = min(max(index, Self.indexRange.lowerBound), Self.indexRange.upperBound)
        let row = Self.row(for: clamped)
        // `CreateWithParameters`: the tangent line of the polynomial at the
        // first tangent speed, and the square root that touches that line at
        // the second one.  A row without tangent speeds is the polynomial
        // alone, which no row of this table is.
        let tangent0: Double
        let tangent1: Double
        let m0: Double
        let b0: Double
        let m1: Double
        let b1: Double
        if row.tangentLinear > 0 {
            let t0 = row.tangentLinear
            let y0 = Self.polynomial(row, t0)
            let slope = row.gainLinear
                + 2 * t0 * row.gainParabolic * row.gainParabolic
                + 3 * t0 * t0 * row.gainCubic * row.gainCubic * row.gainCubic
                + 4 * t0 * t0 * t0 * row.gainQuartic * row.gainQuartic
                    * row.gainQuartic * row.gainQuartic
            tangent0 = t0
            m0 = slope
            b0 = y0 - slope * t0
            if row.tangentParabolicRoot > 0 {
                let t1 = row.tangentParabolicRoot
                let y1 = slope * t1 + (y0 - slope * t0)
                tangent1 = t1
                m1 = 2 * y1 * slope
                b1 = y1 * y1 - m1 * t1
            } else {
                tangent1 = .greatestFiniteMagnitude
                m1 = 0
                b1 = 0
            }
        } else {
            tangent0 = .greatestFiniteMagnitude
            tangent1 = .greatestFiniteMagnitude
            m0 = 0
            b0 = 0
            m1 = 0
            b1 = 0
        }

        self.index = clamped
        self.row = row
        self.tangent0 = tangent0
        self.tangent1 = tangent1
        self.m0 = m0
        self.b0 = b0
        self.m1 = m1
        self.b1 = b1
        // The gain of the reference speed is the same for every call, so it
        // is computed once, where the coefficients are ready.
        self.referenceGain = Self.referenceSpeed > 0
            ? Self.output(for: Self.referenceSpeed,
                          row: row, tangent0: tangent0, tangent1: tangent1,
                          m0: m0, b0: b0, m1: m1, b1: b1) / Self.referenceSpeed
            : row.gainLinear * Self.cursorScale
    }

    /// The coefficients for an index: the two rows around it, interpolated
    /// linearly - every coefficient, the tangent speeds included.
    public static func row(for index: Double) -> Row {
        guard let first = table.first, let last = table.last else {
            return Row(index: 0, gainLinear: 1, gainParabolic: 0, gainCubic: 0,
                       gainQuartic: 0, tangentLinear: 0, tangentParabolicRoot: 0)
        }
        if index <= first.index { return first }
        if index >= last.index { return last }
        var low = 0
        for (position, candidate) in table.enumerated() where index >= candidate.index {
            low = position
        }
        guard low + 1 < table.count else { return table[low] }
        let lower = table[low]
        let upper = table[low + 1]
        guard upper.index > lower.index else { return lower }
        let ratio = (index - lower.index) / (upper.index - lower.index)
        func mix(_ a: Double, _ b: Double) -> Double { a + (b - a) * ratio }
        return Row(index: index,
                   gainLinear: mix(lower.gainLinear, upper.gainLinear),
                   gainParabolic: mix(lower.gainParabolic, upper.gainParabolic),
                   gainCubic: mix(lower.gainCubic, upper.gainCubic),
                   gainQuartic: mix(lower.gainQuartic, upper.gainQuartic),
                   tangentLinear: mix(lower.tangentLinear, upper.tangentLinear),
                   tangentParabolicRoot: mix(lower.tangentParabolicRoot, upper.tangentParabolicRoot))
    }

    /// What the curve makes of a speed, in points: the `multiplier` of the
    /// original.
    public func output(for speed: Double) -> Double {
        Self.output(for: speed,
                    row: row, tangent0: tangent0, tangent1: tangent1,
                    m0: m0, b0: b0, m1: m1, b1: b1)
    }

    /// The same curve, from the coefficients of a row.
    ///
    /// The instance method above is the one the app uses; this one is what
    /// the initialiser uses, before the curve exists as an object.
    private static func output(for speed: Double,
                                row: Row,
                                tangent0: Double,
                                tangent1: Double,
                                m0: Double,
                                b0: Double,
                                m1: Double,
                                b1: Double) -> Double {
        let value = max(0, speed)
        let accelerated: Double
        if value <= tangent0 {
            accelerated = Self.polynomial(row, value)
        } else if value <= tangent1 {
            accelerated = m0 * value + b0
        } else {
            accelerated = max(0, m1 * value + b1).squareRoot()
        }
        return accelerated * Self.cursorScale
    }

    /// How much a movement of this speed is multiplied: `output / speed`.
    ///
    /// A movement that is almost at rest keeps the linear gain of its row,
    /// which is 1 for the weakest row and about 0.92 for the standard one.
    public func gain(for speed: Double) -> Double {
        guard speed > 0 else { return row.gainLinear * Self.cursorScale }
        return output(for: speed) / speed
    }

    /// The gain relative to the reference speed, so that a finger moving at
    /// the reference speed always moves the pointer exactly as far as the
    /// speed setting says.
    ///
    /// Row 0 gives 1 at every speed: the pointer moves exactly as far as the
    /// finger.  Every other row makes a slow movement smaller and a fast one
    /// larger.
    public func relativeGain(for speed: Double) -> Double {
        gain(for: speed) / referenceGain
    }

    private static func polynomial(_ row: Row, _ value: Double) -> Double {
        let parabolic = row.gainParabolic * value
        let cubic = row.gainCubic * value
        let quartic = row.gainQuartic * value
        return row.gainLinear * value
            + parabolic * parabolic
            + cubic * cubic * cubic
            + quartic * quartic * quartic * quartic
    }
}

/// The settings of the trackpad acceleration.
///
/// Stored on their own, not inside the pointer settings: those are part of the
/// exported configuration document, and a new field there would make documents
/// written by older builds unreadable.
public struct TrackpadAccelerationSettings: Sendable, Equatable {

    /// The row of the table the pointer uses.  Fixed: the curve is what makes a
    /// 33 × 40 mm surface usable across a whole screen, and a slider only let
    /// it be set to a row where slow movements felt sticky.  1.13 is the row
    /// the pointer already ran with.
    public static let fixedIndex: Double = 1.13

    /// The row of the table the pointer uses.
    public var index: Double

    public init(index: Double = TrackpadAccelerationSettings.fixedIndex) {
        self.index = index
    }

    public static let defaults = TrackpadAccelerationSettings()

    /// The index clamped into the range the settings window offers.
    public var clampedIndex: Double {
        min(max(index, TrackpadAcceleration.indexRange.lowerBound),
            TrackpadAcceleration.indexRange.upperBound)
    }

    /// The curve for the index.
    public var acceleration: TrackpadAcceleration {
        TrackpadAcceleration(index: clampedIndex)
    }
}

/// Reads and writes the acceleration settings in the user defaults.
public enum TrackpadAccelerationSettingsStorage {

    public static let indexKey = "mac-sir.pointer.acceleration"

    public static func load(from defaults: UserDefaults = .standard) -> TrackpadAccelerationSettings {
        var settings = TrackpadAccelerationSettings.defaults
        if defaults.object(forKey: indexKey) != nil {
            settings.index = defaults.double(forKey: indexKey)
        }
        return settings
    }

    public static func save(_ settings: TrackpadAccelerationSettings,
                            to defaults: UserDefaults = .standard) {
        defaults.set(settings.clampedIndex, forKey: indexKey)
    }
}

/// The acceleration settings as an observable object, so the user interface
/// can bind to them.
public final class TrackpadAccelerationSettingsStore: ObservableObject {

    @Published public var settings: TrackpadAccelerationSettings {
        didSet { TrackpadAccelerationSettingsStorage.save(settings, to: defaults) }
    }

    private let defaults: UserDefaults

    /// - Parameter defaults: where the settings live.  The offscreen render
    ///   passes a throwaway domain, so showing the page does not change the
    ///   setting of the user.
    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        settings = TrackpadAccelerationSettingsStorage.load(from: defaults)
    }
}
