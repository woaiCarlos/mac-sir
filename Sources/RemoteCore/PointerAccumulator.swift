import CoreGraphics
import Foundation

/// Keeps the position the pointer should be at.
///
/// The system snaps the pointer to the pixel grid, so a movement smaller than
/// a pixel moves nothing at all.  Reading the position back from the system
/// after every move therefore loses that remainder: a slow, small movement
/// never moves the pointer, and the pointer jumps several pixels at once as
/// soon as a single frame is large enough.  The accumulator keeps the position
/// itself, with the part that is smaller than a pixel, and only starts over
/// from the real position when something else moved the pointer.
public struct PointerAccumulator {

    /// How far the pointer may be from the last position that was posted
    /// before the accumulator assumes that something else moved it.
    public static let resyncDistance: Double = 2

    /// The position the pointer should be at, in points.
    public private(set) var position: CGPoint?
    /// The position the last move was posted to.
    private var posted: CGPoint?

    public init() {}

    /// Adds a movement and returns the position to post it to.
    ///
    /// - Parameter actual: where the pointer really is right now.
    public mutating func take(dx: Double, dy: Double, actual: CGPoint) -> CGPoint {
        // Something else moved the pointer - the real mouse, a click, an
        // app that warps it: start over from where it really is.
        if let posted, hypot(actual.x - posted.x, actual.y - posted.y) > Self.resyncDistance {
            position = nil
        }
        var base = position ?? actual
        base.x += dx
        base.y += dy
        position = base
        posted = base
        return base
    }

    /// Starts over from a position that something else decided - a click that
    /// moved the pointer.
    public mutating func sync(to point: CGPoint) {
        position = point
        posted = point
    }

    /// Forgets the position, so the next movement starts from the real one.
    public mutating func reset() {
        position = nil
        posted = nil
    }
}
