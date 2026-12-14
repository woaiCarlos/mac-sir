import Foundation

/// Keeps the part of a scroll movement that is smaller than a whole pixel.
///
/// A scroll event carries whole pixels: an application scrolls by the point
/// deltas, and a frame that moves 0.4 pixels moves nothing at all.  The
/// finger, however, moves a fraction of a pixel per frame whenever it moves
/// slowly, and dropping those frames made a slow scroll stutter and a slow
/// start produce no event at all.  The remainder is carried into the next
/// frame instead.
public struct ScrollAccumulator {

    /// The movement that is still too small to send.
    private var pending: (dx: Double, dy: Double) = (0, 0)

    public init() {}

    /// Adds a movement in pixels and returns the whole pixels to send now.
    ///
    /// The remainder keeps its sign, so a finger that moves back and forth
    /// never accumulates a phantom movement.
    public mutating func take(dx: Double, dy: Double) -> (dx: Double, dy: Double) {
        pending.dx += dx
        pending.dy += dy
        let whole = (dx: pending.dx.rounded(.towardZero), dy: pending.dy.rounded(.towardZero))
        pending.dx -= whole.dx
        pending.dy -= whole.dy
        return whole
    }

    /// Forgets the remainder.
    public mutating func reset() {
        pending = (0, 0)
    }
}
