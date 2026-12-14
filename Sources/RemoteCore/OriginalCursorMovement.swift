import CoreGraphics
import Foundation

/// The pointer position and the movement rules of
/// CursorController.moveCursor.
///
/// The reference does not read the position of the system for every movement.
/// It keeps the position it posted last and uses that position while it is
/// younger than 0.25 seconds, so a movement is never computed on top of a
/// position the window server has not applied yet - which is what makes a
/// slow finger lose its movement when the position is read back instead.
public struct OriginalCursorMovement: Sendable, Equatable {

    /// how long a posted position stays usable
    public static let cacheLifetime: TimeInterval = 0.25

    /// The smallest movement the reference posts while the pointer is inside a
    /// display: a movement below three quarters
    /// of a point is raised to it, so a slow finger still moves the pointer
    /// instead of stalling below the resolution of the event.
    public static let minimumStep: Double = 0.75

    /// How far beyond the edge of a display the pointer may be for the
    /// minimum step to apply.
    public static let edgeSlack: Double = 1

    /// the reference writes 1 in the initialiser
    /// and 0 after every posted movement, so 1
    /// means "do not use the cached position".
    public private(set) var isCacheUsable = false

    /// the position of the last posted movement.
    public private(set) var cachedPosition: CGPoint = .zero

    /// when that position was posted.
    public private(set) var cachedAt: TimeInterval = 0

    public init() {}

    /// The position the next movement starts from, and where it came from.
    ///
    /// The cache is used while it is usable, its timestamp is not in the
    /// future and it is younger than 0.25 seconds; otherwise the position of
    /// the system is read.
    public func resolve(at now: TimeInterval,
                        system: () -> CGPoint) -> (point: CGPoint, fromCache: Bool) {
        guard isCacheUsable, cachedAt <= now, now - cachedAt < Self.cacheLifetime else {
            return (system(), false)
        }
        return (cachedPosition, true)
    }

    /// The position the next movement starts from
    public func base(at now: TimeInterval, system: () -> CGPoint) -> CGPoint {
        resolve(at: now, system: system).point
    }

    /// Records the position a movement was posted to
    public mutating func note(posted position: CGPoint, at now: TimeInterval) {
        cachedPosition = position
        cachedAt = now
        isCacheUsable = true
    }

    /// Forgets the cached position, the way the initialiser does.
    public mutating func invalidate() {
        isCacheUsable = false
    }

    /// The minimum step of the reference.
    ///
    /// While the pointer is inside `bounds` - or at most one point beyond it -
    /// a movement along an axis is raised to 0.75 points when it is smaller
    /// than that; a movement of exactly zero stays zero.  A pointer further
    /// outside every display keeps its movement.
    /// - Parameter minimumStep: the smallest movement one delivery carries.
    /// - Parameter dominantAxisOnly: raise only the axis the finger moves
    ///   along.  The reference raises both, which turns the noise of the
    ///   other axis into a drift while a slow movement runs along one axis;
    ///   with several deliveries per movement the drift is multiplied by
    ///   their number.
    public static func applyingMinimumStep(_ delta: CGPoint,
                                           from base: CGPoint,
                                           in bounds: CGRect?,
                                           minimumStep step: Double = minimumStep,
                                           dominantAxisOnly: Bool = false) -> CGPoint {
        guard let bounds else { return delta }
        var dx = delta.x
        var dy = delta.y
        let raiseX = !dominantAxisOnly || abs(dx) >= abs(dy)
        let raiseY = !dominantAxisOnly || abs(dy) > abs(dx)
        // The first branch covers a movement towards the high edge and the
        // second one a movement towards the low edge; both only apply while
        // the pointer is not more than one point beyond that edge.
        if raiseX {
            if base.x <= bounds.maxX + edgeSlack, dx > 0, dx <= step {
                dx = step
            } else if base.x >= bounds.minX - edgeSlack, dx < 0, dx > -step {
                dx = -step
            }
        }
        if raiseY {
            if base.y <= bounds.maxY + edgeSlack, dy > 0, dy <= step {
                dy = step
            } else if base.y >= bounds.minY - edgeSlack, dy < 0, dy > -step {
                dy = -step
            }
        }
        return CGPoint(x: dx, y: dy)
    }

    /// PointerDisplayTopology.reachableTarget(_:displays:).
    ///
    /// A target inside a display is kept.  A target outside every display
    /// becomes the nearest point of the display it is closest to, clamped into
    /// the bounds of that display with one point of slack on the low side.
    public static func reachableTarget(_ point: CGPoint, displays: [CGRect]) -> CGPoint {
        if displays.contains(where: { $0.contains(point) }) { return point }
        var best = point
        var bestDistance = Double.greatestFiniteMagnitude
        for rect in displays {
            let candidate = CGPoint(x: min(max(point.x, rect.minX - edgeSlack), rect.maxX),
                                    y: min(max(point.y, rect.minY - edgeSlack), rect.maxY))
            let distance = hypot(candidate.x - point.x, candidate.y - point.y)
            if distance < bestDistance {
                bestDistance = distance
                best = candidate
            }
        }
        return best
    }
}
