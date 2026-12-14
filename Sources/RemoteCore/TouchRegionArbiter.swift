import CoreGraphics
import Foundation

/// Decides which region of the touch surface owns a contact.
///
/// The strip at the top and the two side bands overlap at the top corners, so
/// where a contact starts does not decide it alone: the first movement that is
/// clearly horizontal or clearly vertical does.
///
///   * a horizontal movement belongs to the **strip** when the contact started
///     in it, and the side bands stay inactive for the rest of the contact,
///   * a vertical movement belongs to the **side band** the contact started in,
///     and the strip stays inactive,
///   * a movement along the axis no region of the contact wants belongs to the
///     **pointer** - a finger that slides up and down in the middle of the top
///     strip moves the pointer, and so does one that slides sideways in a side
///     band below the strip.
///
/// Until the direction is known the contact is undecided and the surface
/// behaves as if no region owned it.
public struct TouchRegionArbiter {

    /// The region a contact belongs to.
    public enum Region: String, Sendable, Equatable {

        /// The contact started in a region but has not moved far enough along
        /// an axis yet.
        case undecided

        /// The strip at the top: a horizontal movement.
        case strip

        /// One of the two side bands: a vertical movement.
        case side

        /// No region: the pointer.
        case none
    }

    /// How far the finger has to travel before the direction decides the
    /// region, as a fraction of the surface.
    public static let threshold: Double = 0.02

    /// A pause at least this long ends a contact: a continuous contact
    /// reports at 60 to 80 Hz, and a stream that hiccups for a few frames must
    /// not make the surface forget which region the contact belongs to.
    public static let segmentGap: TimeInterval = PointerSettings.bandGestureTimeout

    /// The region the contact belongs to.
    public private(set) var region: Region = .none

    /// Whether the contact started in a region, whatever it does afterwards.
    public private(set) var startsInRegion = false

    /// Whether the side band has claimed the contact.  A claimed contact stays
    /// with the band until it ends, the way a ring session of the reference
    /// does.
    public private(set) var ownsSideBand = false

    private var start: CGPoint?
    private var lastTime: TimeInterval?

    public init() {}

    /// Feeds one touch frame and returns the region of the contact.
    ///
    /// - Parameters:
    ///   - stripWidth: how much of the height the strip at the top covers.
    ///   - sideEdgeDistance: how far from the centre of the first axis the
    ///     side band begins.  The band is geometric and is asked on every
    ///     frame, the way the ring of the reference is; the strip keeps its
    ///     direction rule.
    ///   - stripEnabled: whether the strip is switched on; the side bands
    ///     follow the edge scroll switch of the pointer settings.
    public mutating func feed(_ frame: TouchFrame,
                              at time: TimeInterval,
                              stripWidth: Double,
                              sideEdgeDistance: Double,
                              stripEnabled: Bool,
                              continues: Bool = false) -> Region {
        guard let contact = frame.primary else {
            reset()
            return .none
        }
        let position = CGPoint(x: contact.horizontal, y: contact.vertical)

        // A pause on a route that reports the lift is not a new contact: the
        // caller says the contact goes on, so the region it owns is kept.
        if !continues, let last = lastTime, time - last >= Self.segmentGap {
            reset()
        }
        lastTime = time

        // The first frame of a contact decides, and the decision holds for
        // the whole contact: a finger that starts in the middle keeps moving
        // the pointer even when it slides into a band, and a finger that
        // starts in a band scrolls even when it leaves it.
        guard start == nil else { return region }
        start = position

        let strip = min(max(stripWidth, EdgeScrollTopWidthSettings.range.lowerBound),
                        EdgeScrollTopWidthSettings.range.upperBound)
        if stripEnabled, Double(position.y) >= 1 - strip {
            region = .strip
            startsInRegion = true
        } else if EdgeScroll.isInsideSideBand(horizontal: position.x,
                                             edgeDistance: sideEdgeDistance) {
            region = .side
            ownsSideBand = true
            startsInRegion = true
        } else {
            region = .none
        }
        return region
    }

    /// Forgets the contact, so the next frame starts a new one.
    public mutating func reset() {
        region = .none
        startsInRegion = false
        ownsSideBand = false
        start = nil
        lastTime = nil
    }
}
