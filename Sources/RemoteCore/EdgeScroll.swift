import Foundation

/// Which band of the surface a finger is in.
public enum EdgeScrollBand: String, Sendable, Equatable, CaseIterable {

    /// One of the two side bands, at both ends of the first axis: the finger
    /// moves along the second axis and the surface scrolls vertically.
    case side

    public var title: String {
        switch self {
        case .side: return L("侧边")
        }
    }
}

/// Turns the frames of the edge bands of the touch surface into scroll
/// movement.
///
/// The A1962 cannot report two fingers: in every two contact frame of the
/// real capture the second contact is out of range and its identifier
/// changes from frame to frame (see work/two-contact-evidence.txt), so a two
/// finger scroll is not available on this remote.  Single finger bands are the
/// alternative, and every band owns one scroll axis:
///
///   * the two **side** bands, at both ends of the first axis: moving the
///     finger along the second axis scrolls vertically,
///   * the **top** band, at the high end of the second axis: moving the finger
///     along the first axis scrolls horizontally.
///
/// A band only owns a contact that **starts** inside it.  A finger that comes
/// from the middle of the surface and slides into a band keeps moving the
/// pointer for the rest of that contact, and a finger that leaves its band
/// ends the session without being captured by another band.  That is what
/// keeps a long pointer movement from turning into a scroll halfway through.
///
/// The top of the surface is not a band any more: `TopSwipeStrip` owns it and
/// posts a two finger swipe there.
public struct EdgeScroll {

    /// How the movement is turned into scroll movement.
    public var settings: PointerSettings

    /// the ring edge distance of the reference: the distance from
    /// the centre of the first axis at which a ring scroll begins
    ///. The reference clamps
    /// it into 0.2 ... 0.48; this app keeps the width of the band in its
    /// settings and derives the distance from it.
    public var ringEdgeDistance: Double { settings.clampedRingEdgeDistance }

    private var tracker = TouchTracker()
    /// The band that owns the current contact.  The reference claims it on
    /// every frame while nothing is claimed, and a claimed contact stays with
    /// the ring until it ends.
    private var owningBand: EdgeScrollBand?
    /// Whether the current contact is claimed by a band.
    ///
    /// Such a contact never moves the pointer: the finger scrolls, and the
    /// pointer stays where it is until the contact ends.
    public private(set) var ownsContact = false
    /// When the last frame of the current contact arrived.
    private var lastTimestamp: TimeInterval?
    /// Where the contact that owns the band began.
    private var startPosition: CGPoint?
    /// Whether the finger has travelled far enough for the band to scroll.
    private var started = false

    public init(settings: PointerSettings = .defaults) {
        self.settings = settings
    }

    /// The distance the reference clamps the edge distance into.
    public static let edgeDistanceRange: ClosedRange<Double> = 0.2...0.48

    /// updateRing keeps scrolling only while the
    /// finger is this much further out than the distance it began at.
    public static let keepSlack: Double = 0.04

    /// How far the finger has to travel inside a band before the surface
    /// starts to scroll, as a fraction of the surface.
    ///
    /// A band is geometric: a finger that lands in it owns it at once, and
    /// until now the smallest movement scrolled.  A touch that only brushed
    /// the edge of the surface therefore scrolled the window under the
    /// pointer.  The travel is measured from where the contact began, so a
    /// finger that jitters in place never starts a scroll, and the tracker is
    /// reset at the moment the threshold is passed, so the travel itself is
    /// not turned into one big jump.
    public static let startThreshold: Double = 0.06

    /// The edge distance clamped the way the reference clamps it.
    public static func clampedEdgeDistance(_ value: Double) -> Double {
        min(max(value, edgeDistanceRange.lowerBound), edgeDistanceRange.upperBound)
    }

    /// Whether a contact at this position is inside the ring band: the
    /// original asks on every frame while no session is claimed
    public static func isInsideSideBand(horizontal: Double, edgeDistance: Double) -> Bool {
        abs(horizontal - 0.5) >= clampedEdgeDistance(edgeDistance)
    }

    /// The band a finger at this position is in, or nil in the middle of the
    /// surface.
    ///
    /// Only the two ends of the first axis carry a band; the strip at the top
    /// belongs to `TopSwipeStrip`, which is looked at before the bands.
    public func band(horizontal: Double, vertical: Double) -> EdgeScrollBand? {
        Self.isInsideSideBand(horizontal: horizontal, edgeDistance: ringEdgeDistance) ? .side : nil
    }

    /// Whether a claimed contact still scrolls.  The ring of the reference
    /// keeps the contact when the finger moves back in - it only stops
    /// scrolling (updateRing clears the angle and the position and returns).
    public func keepsScrolling(horizontal: Double) -> Bool {
        abs(horizontal - 0.5) >= Self.clampedEdgeDistance(ringEdgeDistance + Self.keepSlack)
    }

    /// The scroll movement for a frame and whether the finger is still inside
    /// the part of the band that scrolls.
    ///
    /// The momentum needs to tell "the finger left the band" from "the finger
    /// is inside a band and did not move": only the first one starts the
    /// inertia.
    public mutating func update(for frame: TouchFrame,
                                at timestamp: TimeInterval = ProcessInfo.processInfo.systemUptime,
                                continues: Bool = false)
        -> (delta: (dx: Double, dy: Double)?, inBand: Bool) {
        guard settings.edgeScrollEnabled else {
            reset()
            return (nil, false)
        }
        guard let contact = frame.primary else {
            reset()
            return (nil, false)
        }

        // A pause longer than the gesture timeout is a new contact - unless
        // the caller says the contact goes on, which it does on a route that
        // reports the lift and has not seen one.
        if let last = lastTimestamp, timestamp - last >= 0,
           continues || timestamp - last <= settings.clampedGestureTimeout {
            // The contact goes on.  A caller that says the contact goes on
            // only bridges the upper limit: the time may never run backwards.
        } else {
            owningBand = nil
            ownsContact = false
        }
        lastTimestamp = timestamp

        if owningBand == nil {
            // Nothing is claimed yet, so the band is asked again - a finger
            // that comes from the middle of the surface starts a ring scroll
            // when it reaches the edge, exactly as the reference does.
            owningBand = band(horizontal: contact.horizontal, vertical: contact.vertical)
            ownsContact = owningBand != nil
            startPosition = CGPoint(x: contact.horizontal, y: contact.vertical)
            started = false
        }
        guard let owning = owningBand else {
            tracker.reset()
            return (nil, false)
        }
        guard keepsScrolling(horizontal: contact.horizontal) else {
            tracker.reset()
            return (nil, false)
        }
        // The band owns the contact from the first frame, but it does not
        // scroll until the finger has really travelled: a touch that only
        // brushes the edge must not move the window under the pointer.
        if !started {
            let origin = startPosition ?? CGPoint(x: contact.horizontal, y: contact.vertical)
            let travel = Double(hypot(contact.horizontal - origin.x, contact.vertical - origin.y))
            // The tracker has to follow every frame, or the first frame that
            // scrolls would have nothing to measure against.  What it measures
            // while the finger is still travelling is thrown away.
            _ = tracker.movement(for: frame, at: timestamp,
                                  settings: settings.bandTracking,
                                  continues: continues)
            guard travel >= Self.startThreshold else {
                // The finger is inside the band and simply has not moved far
                // enough yet, which is not the finger leaving it.
                return (nil, true)
            }
            started = true
            // The frame that passes the threshold scrolls nothing itself: its
            // movement is the travel that had to happen before scrolling.
            return (nil, true)
        }
        return (scroll(for: frame, at: timestamp, band: owning, continues: continues), true)
    }

    /// The scroll movement for a touch frame, in pixels.
    ///
    /// Returns nil when nothing should scroll: the bands are switched off, the
    /// contact does not belong to a band, the finger did not move along the
    /// axis of its band, or the frame carries no movement at all.
    public mutating func delta(for frame: TouchFrame,
                               at timestamp: TimeInterval = ProcessInfo.processInfo.systemUptime) -> (dx: Double, dy: Double)? {
        update(for: frame, at: timestamp).delta
    }

    /// Forgets the contact, so the next frame starts a new one.
    public mutating func reset() {
        tracker.reset()
        owningBand = nil
        ownsContact = false
        lastTimestamp = nil
        startPosition = nil
        started = false
    }

    /// The scroll movement of a frame that belongs to `band`.
    private mutating func scroll(for frame: TouchFrame,
                                 at timestamp: TimeInterval,
                                 band: EdgeScrollBand,
                                 continues: Bool = false) -> (dx: Double, dy: Double)? {
        // Every band that is left owns the second axis.
        guard let movement = tracker.movement(for: frame, at: timestamp,
                                              settings: settings.bandTracking,
                                              continues: continues) else { return nil }

        // The axis switches of the pointer apply here as well, so the surface
        // scrolls the way the pointer would move.  With the axes swapped the
        // first axis carries the vertical movement and the horizontal switch
        // belongs to it.
        var dy = settings.swapAxes ? movement.dx : movement.dy
        let inverted = settings.swapAxes ? settings.invertHorizontal : settings.invertVertical
        if inverted {
            dy = -dy
        }
        if settings.edgeScrollInvert {
            dy = -dy
        }

        // A side band owns the second axis; movement along the other axis
        // does nothing.
        guard dy != 0 else { return nil }
        // No dead zone here.  The one of the pointer keeps a finger that
        // jitters while it taps from moving the pointer, and it scaled the
        // movement down for the first 0.22 seconds of a contact - which is
        // exactly when a scroll starts.  A band owns its contact from the
        // first frame and has a threshold of its own, so every movement past
        // it counts in full and the scroll follows the finger from its first
        // frame.
        let speed = settings.clampedEdgeScrollSpeed
        return (0, dy * speed)
    }
}
