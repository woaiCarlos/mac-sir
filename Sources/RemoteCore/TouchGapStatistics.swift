import Foundation

/// The gaps between the touch frames of one contact, so the stutter the user
/// feels can be measured instead of guessed.
///
/// The pointer starts a new gesture whenever two frames are further apart than
/// the gesture timeout, and a new gesture drops the movement of its first frame
/// and re-arms the dead zone.  How long the gaps are, and how often one of them
/// is long enough to split a gesture, is what this collects; the app logs a
/// summary every few hundred frames.
public struct TouchGapStatistics: Sendable, Equatable {

    /// One summary of the gaps collected so far.
    public struct Summary: Sendable, Equatable {
        public let count: Int
        public let median: TimeInterval
        public let p95: TimeInterval
        public let p99: TimeInterval
        public let maximum: TimeInterval
        /// How many gaps were longer than the gesture timeout.
        public let splits: Int
        /// How many pauses were long enough to be a lifted finger rather than
        /// a stall of the stream; they are not part of the percentiles.
        public let lifts: Int
    }

    /// How many gaps one summary holds at most.
    public static let capacity = 600

    /// A pause longer than this is a lifted finger: the remote only streams
    /// while a finger is on the surface, and a stall that long would be felt
    /// as a disconnect.
    public static let liftThreshold: TimeInterval = 0.5

    private var gaps: [TimeInterval] = []
    private var splits = 0
    private var lifts = 0
    private var last: TimeInterval?

    public init() {}

    /// Records one frame.  A frame without a contact ends the current one, so
    /// the pause while the finger is in the air is never counted as a gap.
    public mutating func note(frameAt timestamp: TimeInterval,
                              hasContact: Bool,
                              gestureTimeout: TimeInterval) {
        guard hasContact else {
            last = nil
            return
        }
        defer { last = timestamp }
        guard let previous = last else { return }
        let gap = timestamp - previous
        guard gap >= 0 else { return }
        if gap > Self.liftThreshold {
            lifts += 1
            return
        }
        if gaps.count < Self.capacity { gaps.append(gap) }
        if gap > gestureTimeout { splits += 1 }
    }

    /// Whether enough gaps were collected for a summary.
    public var isFull: Bool { gaps.count >= Self.capacity }

    /// The summary of the gaps collected so far, and forgets them.
    public mutating func take() -> Summary? {
        guard !gaps.isEmpty || lifts > 0 else { return nil }
        let sorted = gaps.sorted()
        let summary = Summary(count: sorted.count,
                              median: Self.percentile(sorted, 0.5),
                              p95: Self.percentile(sorted, 0.95),
                              p99: Self.percentile(sorted, 0.99),
                              maximum: sorted.last ?? 0,
                              splits: splits,
                              lifts: lifts)
        gaps.removeAll(keepingCapacity: true)
        splits = 0
        lifts = 0
        return summary
    }

    private static func percentile(_ sorted: [TimeInterval], _ fraction: Double) -> TimeInterval {
        guard !sorted.isEmpty else { return 0 }
        let position = fraction * Double(sorted.count - 1)
        let lower = Int(position)
        let upper = min(lower + 1, sorted.count - 1)
        let weight = position - Double(lower)
        return sorted[lower] + (sorted[upper] - sorted[lower]) * weight
    }
}
