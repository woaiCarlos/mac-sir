import Foundation

/// Works out how the two axes of the touch surface map to the screen.
///
/// The mapping of the report axes to the screen has never been verified on
/// the remote, which is why the pointer has three switches: swap the axes,
/// invert the horizontal one and invert the vertical one.  This type derives
/// the three switches from two movements: the user is asked to move the
/// finger up and then to the right, and the raw movement of each step says
/// which axis is which.
public enum PointerCalibration {

    /// The direction the user is asked to move the finger in.
    public enum Direction: String, Sendable, CaseIterable {
        case up
        case right

        public var title: String {
            switch self {
            case .up: return L("向上划")
            case .right: return L("向右划")
            }
        }
    }

    /// The raw movement of one step, in fractions of the surface.
    public struct Sample: Equatable, Sendable {
        /// Movement along the first axis of the report.
        public var dx: Double
        /// Movement along the second axis of the report.
        public var dy: Double

        public init(dx: Double, dy: Double) {
            self.dx = dx
            self.dy = dy
        }
    }

    /// The three switches that make the movement match the screen.
    public struct Result: Equatable, Sendable {
        public var swapAxes: Bool
        public var invertHorizontal: Bool
        public var invertVertical: Bool

        public init(swapAxes: Bool, invertHorizontal: Bool, invertVertical: Bool) {
            self.swapAxes = swapAxes
            self.invertHorizontal = invertHorizontal
            self.invertVertical = invertVertical
        }
    }

    /// Collects the movement of one step.
    public struct Accumulator: Sendable {

        public private(set) var dx = 0.0
        public private(set) var dy = 0.0
        public private(set) var frames = 0
        private var last: (x: Double, y: Double)?

        public init() {}

        /// Feeds one touch position; the movement since the previous one is
        /// added.  A jump is not a movement and is dropped.
        public mutating func add(x: Double, y: Double, allowedStep: Double) {
            defer { last = (x, y) }
            guard let last else { return }
            let stepX = x - last.x
            let stepY = y - last.y
            let distance = (stepX * stepX + stepY * stepY).squareRoot()
            guard distance > 0, distance <= allowedStep else { return }
            dx += stepX
            dy += stepY
            frames += 1
        }

        public mutating func reset() {
            dx = 0
            dy = 0
            frames = 0
            last = nil
        }

        /// The movement collected so far.
        public var sample: Sample { Sample(dx: dx, dy: dy) }

        /// True when the movement is long enough and clearly along one axis.
        public var isConclusive: Bool {
            let total = abs(dx) + abs(dy)
            guard total >= 0.15 else { return false }
            return max(abs(dx), abs(dy)) >= total * 0.8
        }
    }

    /// Derives the three switches from the two steps.
    ///
    /// Returns nil when the steps are not conclusive: the two movements have
    /// to run along different axes, otherwise the calibration cannot tell
    /// which axis is which.
    public static func derive(up: Sample, right: Sample) -> Result? {
        let upUsesFirstAxis = abs(up.dx) > abs(up.dy)
        let rightUsesFirstAxis = abs(right.dx) > abs(right.dy)
        guard upUsesFirstAxis != rightUsesFirstAxis else { return nil }

        // The axis that carried "up" is the vertical one, so the axes have to
        // be swapped when it is the first axis of the report.
        let swapAxes = upUsesFirstAxis
        let upMovement = upUsesFirstAxis ? up.dx : up.dy
        let rightMovement = rightUsesFirstAxis ? right.dx : right.dy

        // The pointer moves right for a positive horizontal movement and up
        // for a negative vertical one (the screen grows downwards).
        return Result(swapAxes: swapAxes,
                      invertHorizontal: rightMovement < 0,
                      invertVertical: upMovement > 0)
    }
}
