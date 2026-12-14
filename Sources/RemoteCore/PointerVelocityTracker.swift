import Foundation

/// The speed of the finger, measured the way libinput measures it: across
/// several frames, as long as they describe the same movement.
///
/// A speed computed from one frame is only as steady as the timing of that
/// frame: one late frame and the gain of the next one jumps, which is felt as
/// a pointer that is never quite smooth.  libinput keeps a short history of
/// the frames - its "trackers" - each with its delta, its timestamp and the
/// cardinal direction it moved in, and uses as many of them as still describe
/// the same movement:
///
///   * a change of direction ends the measurement,
///   * a pause longer than historyTimeout ends it,
///   * a sudden change of speed ends it.
///
/// See https://wayland.freedesktop.org/libinput/doc/1.9.1/pointer-acceleration.html
public struct PointerVelocityTracker: Sendable, Equatable {

    /// One frame of the history, newest first.
    public struct Tracker: Sendable, Equatable {
        public let dx: Double
        public let dy: Double
        /// The timestamp of the frame this delta was measured against.
        public let previousTimestamp: TimeInterval
        public let timestamp: TimeInterval
        /// The cardinal direction of the movement, 0..<8.
        public let direction: Int
    }

    /// How many frames the history holds.
    public static let historyCount = 16

    /// Frames older than this do not count any more.
    public static let historyTimeout: TimeInterval = 0.1

    /// A frame whose own speed differs from the speed of the history by more
    /// than this factor starts a new measurement.
    public static let speedChangeFactor = 2.0

    private var trackers: [Tracker] = []
    private var lastTimestamp: TimeInterval?

    public init() {}

    /// The frames of the current measurement, newest first.
    public var history: [Tracker] { trackers }

    /// Forgets the history: the next frame starts a new measurement.
    public mutating func reset() {
        trackers.removeAll(keepingCapacity: true)
        lastTimestamp = nil
    }

    /// Adds one frame of movement and returns the speed of the movement, in
    /// units of the touch surface per second.  nil when there is nothing to
    /// measure: the first frame of a gesture, or a finger that did not move.
    public mutating func note(dx: Double, dy: Double, at timestamp: TimeInterval) -> Double? {
        let previous = lastTimestamp
        lastTimestamp = timestamp

        let distance = (dx * dx + dy * dy).squareRoot()
        guard distance > 0, let previous else { return nil }
        let interval = timestamp - previous
        guard interval > 0 else { return nil }
        let instant = distance / interval

        let direction = Self.direction(of: dx, dy: dy)
        if let newest = trackers.first, !Self.sameDirection(newest.direction, direction) {
            trackers.removeAll(keepingCapacity: true)
        }
        trackers.insert(Tracker(dx: dx, dy: dy, previousTimestamp: previous, timestamp: timestamp,
                                direction: direction), at: 0)
        if trackers.count > Self.historyCount { trackers.removeLast() }

        // How many frames still describe the same movement.
        var usable = 1
        while usable < trackers.count {
            let older = trackers[usable]
            if !Self.sameDirection(older.direction, direction) { break }
            if timestamp - older.timestamp > Self.historyTimeout { break }
            usable += 1
        }

        var sumX = 0.0
        var sumY = 0.0
        for index in 0..<usable {
            sumX += trackers[index].dx
            sumY += trackers[index].dy
        }
        // The span the deltas cover starts at the frame the oldest of them was
        // measured against, not at that frame itself.
        let span = timestamp - trackers[usable - 1].previousTimestamp
        guard span > 0 else { return instant }
        let measured = (sumX * sumX + sumY * sumY).squareRoot() / span

        // A sudden change of speed ends the measurement the same way a
        // change of direction does: only the newest frame counts.
        if usable > 1,
           instant > measured * Self.speedChangeFactor || instant < measured / Self.speedChangeFactor {
            trackers.removeSubrange(1..<trackers.count)
            return instant
        }
        return measured
    }

    /// Whether two directions belong to the same movement: at most one
    /// octant apart.  A diagonal drag sits exactly on the border between two
    /// octants and would otherwise count as a change of direction on every
    /// frame, which throws the history away and leaves the noisy speed of a
    /// single frame.
    public static func sameDirection(_ a: Int, _ b: Int) -> Bool {
        let difference = abs(a - b) % 8
        return difference <= 1 || difference >= 7
    }

    /// The cardinal direction of a movement, 0..<8.
    public static func direction(of dx: Double, dy: Double) -> Int {
        let angle = atan2(dy, dx)
        let octant = Int(((angle + Double.pi) / (Double.pi / 4)).rounded(.down))
        return ((octant % 8) + 8) % 8
    }
}
