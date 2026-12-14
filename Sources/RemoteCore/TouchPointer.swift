import Foundation

/// Turns the absolute touch frames of the remote into pointer movement.
///
/// The touch surface reports where the finger is, not how far it moved, so
/// the pointer follows the finger by the difference between two frames.
///
/// The surface does not have to be pressed: bit 7 of the state byte marks
/// the physical press of the surface, the position is reported either way.
/// Measured on the real remote: the frames of a plain drag (bit 7 = 0)
/// follow the same smooth path as the frames of a press (bit 7 = 1).
///
/// The remote only streams touch frames while a finger is on the surface.
/// A pause in the stream therefore means the finger was lifted, and the
/// first frame after such a pause starts a new gesture - it must not move
/// the pointer, or the pointer would jump to wherever the finger landed.
/// Those rules live in TouchTracker, which the edge scroll shares.
///
/// How far the pointer moves is decided the way the trackpad of a MacBook
/// decides it: the movement is turned into the speed of the finger and that
/// speed runs through `TrackpadAcceleration`.  Nothing is smoothed and no
/// frame is held back, so a slow finger keeps the pointer exactly under it -
/// with one exception, the coarse axis of the report (see
/// `coarseAxisStep`).
public struct TouchPointer {

    /// How the movement is turned into pointer movement.
    public var settings: PointerSettings

    /// The acceleration curve of the trackpad: how much a slow and a fast
    /// movement are worth.
    public var acceleration: TrackpadAcceleration = TrackpadAcceleration()

    /// Whether a drag lock is running; the movement is then multiplied by
    /// `dragLockGain`.
    ///
    /// The reference multiplies the pointer movement by 1.08 while its drag
    /// lock is active (the state bit at of its cursor
    /// controller) and the movement is not suppressed.
    public var isDragLockActive: Bool = false

    /// The factor the reference multiplies the movement with while a drag
    /// lock runs.
    public static let dragLockGain: Double = 1.08

    /// The shortest interval between two frames the speed is computed with.
    public static let minimumInterval: TimeInterval = 1.0 / 240.0

    /// The longest interval between two frames the speed is computed with.
    public static let maximumInterval: TimeInterval = 1.0 / 20.0

    /// The interval of a frame whose predecessor is unknown.  Measured on the
    /// real remote: 1381 touch frames with a median gap of 15 ms, which is
    /// 67 frames a second - the rate the algorithm of the trackpad works with.
    public static let nominalInterval: TimeInterval = 1.0 / 67.0

    /// The size of one step of the second axis of the touch report, as a
    /// fraction of the surface.
    ///
    /// Measured on 1377 real frames: every step of that axis is a multiple of
    /// 1/104, so the whole surface has about 104 positions on it, while the
    /// first axis has 1472 (every step a multiple of 1/1472).  A slow finger
    /// therefore makes the second axis jump a whole step every few frames,
    /// and a pointer that follows it literally moves in visible steps.
    public static let coarseAxisStep: Double = 1.0 / 104.0

    /// How much of the distance to the report one frame covers on the coarse
    /// axis while the finger is slow: one step is spread over the frames
    /// behind it, and the pointer trails the finger by about two frames.
    public static let coarseAxisFollow: Double = 0.3

    /// How many steps a frame the finger has to make before the coarse axis
    /// follows the report without any smoothing.  Above that the steps come
    /// too fast to be seen and the pointer must not trail at all.
    public static let coarseAxisFullRate: Double = 3

    private var tracker = TouchTracker()

    /// When the last frame arrived, so the movement of this frame can be
    /// turned into a speed.
    private var lastFrameTimestamp: TimeInterval?

    /// The speed of the finger, measured across several frames.
    private var velocity = PointerVelocityTracker()

    /// The follow filter of the coarse axis.
    private var coarseFilter = OneEuroFilter(minCutoff: TouchPointer.coarseAxisMinCutoff,
                                             beta: TouchPointer.coarseAxisBeta)

    /// The position the pointer follows on the coarse axis.
    private var coarsePosition: Double?

    /// The movement the tap window held back, in fractions of the surface.
    private var pendingX: Double = 0
    private var pendingY: Double = 0

    /// How much of what the tap window held back one frame releases.
    public static let tapReleaseShare: Double = 0.5

    /// How much of the movement a contact delivers while it can still become
    /// a tap; the rest is kept and released once it is a drag.
    public static let tapWindowShare: Double = 0.1

    /// The share this pointer uses; a test that wants the raw movement sets
    /// it to 1.
    public var tapWindowShare: Double

    /// The cutoff of the coarse axis filter at rest, in hertz: about three
    /// frames of smoothing at 67 frames a second, which is what the fixed
    /// follow factor of 0.3 used to give.
    public static let coarseAxisMinCutoff: Double = 3.0

    /// How much the cutoff of the coarse axis filter follows the speed: at
    /// half a surface a second the filter is nearly open, so a fast finger is
    /// not held back at all.
    public static let coarseAxisBeta: Double = 20.0

    public init(settings: PointerSettings = .defaults,
                tapWindowShare: Double = TouchPointer.tapWindowShare) {
        self.settings = settings
        self.tapWindowShare = tapWindowShare
    }

    /// The movement the pointer has to make for a touch frame.
    ///
    /// Returns nil when nothing should move: the surface is disabled, no
    /// finger is on it, this is the first frame of a gesture, the finger did
    /// not move, or the frame is too far away from the last one to be a
    /// real movement.
    ///
    /// The timestamp is the moment the frame was received.  It tells a new
    /// gesture from a movement and it turns the movement into a speed.
    public mutating func delta(for frame: TouchFrame,
                               at timestamp: TimeInterval = ProcessInfo.processInfo.systemUptime) -> (dx: Double, dy: Double)? {
        guard settings.isEnabled else {
            reset()
            return nil
        }
        let tracked = tracker.movement(for: frame, at: timestamp, settings: settings)
        // The interval that belongs to this movement: the time since the frame
        // in front of it.  A finger that rests still delivers frames, so the
        // next movement is measured against the frame right before it and not
        // against the last one that moved the pointer.
        let interval = lastFrameTimestamp.map { timestamp - $0 }
        let contact = frame.primary
        lastFrameTimestamp = contact == nil ? nil : timestamp
        if tracker.startsNewGesture {
            velocity.reset()
            // What a tap held back is not released into the next gesture.
            pendingX = 0
            pendingY = 0
        }

        // The first axis is taken as it comes; the second one goes through
        // the follow filter, so a step of the report does not become a step
        // of the pointer.
        let dx = tracked?.dx ?? 0
        let dy = followCoarseAxis(reported: contact?.vertical,
                                  startsNewGesture: tracker.startsNewGesture,
                                  at: timestamp)

        var moveX = dx
        var moveY = dy
        if settings.swapAxes {
            swap(&moveX, &moveY)
        }
        if settings.invertHorizontal {
            moveX = -moveX
        }
        if settings.invertVertical {
            moveY = -moveY
        }

        // A tap must not move the pointer, however much the finger jitters on
        // the way: while the contact can still become one, only a tenth of the
        // movement is delivered and the rest is kept.  A contact that ends
        // inside the window is a tap and takes the rest with it; a drag
        // releases it over the next frames, so nothing is lost.
        if tracker.inTapWindow {
            pendingX += moveX * (1 - tapWindowShare)
            pendingY += moveY * (1 - tapWindowShare)
            moveX *= tapWindowShare
            moveY *= tapWindowShare
        } else if pendingX != 0 || pendingY != 0 {
            let releaseX = pendingX * Self.tapReleaseShare
            let releaseY = pendingY * Self.tapReleaseShare
            pendingX -= releaseX
            pendingY -= releaseY
            if abs(pendingX) < 1e-9 { pendingX = 0 }
            if abs(pendingY) < 1e-9 { pendingY = 0 }
            moveX += releaseX
            moveY += releaseY
        }
        guard moveX != 0 || moveY != 0 else { return nil }

        // The curve works on the speed of the finger, not on the size of the
        // movement: the same distance in half the time is worth more.  The
        // speed is measured across the frames that describe the same
        // movement, so one late frame does not move the gain of the next one.
        let distance = (dx * dx + dy * dy).squareRoot()
        let speed: Double
        if let measured = velocity.note(dx: dx, dy: dy, at: timestamp) {
            speed = measured * TrackpadAcceleration.touchSurfaceInches
        } else {
            speed = Self.speed(of: distance, interval: interval)
        }
        let scale = settings.clampedSpeed
            * acceleration.relativeGain(for: speed)
            * (isDragLockActive ? Self.dragLockGain : 1)
        return (moveX * scale, moveY * scale)
    }

    /// The movement of the coarse axis for this frame.
    ///
    /// The report of that axis has about 104 positions across the surface, so
    /// a slow finger makes it jump a whole step every few frames.  The pointer
    /// follows it through a 1€ filter: one step arrives over the next frames
    /// instead of all at once while the finger is slow, and the filter opens
    /// as the finger speeds up, so a fast movement is not held back.  Nothing
    /// is lost - the filtered position converges on the report - and a new
    /// gesture starts over from it.
    private mutating func followCoarseAxis(reported: Double?,
                                           startsNewGesture: Bool,
                                           at timestamp: TimeInterval) -> Double {
        guard let reported else {
            coarseFilter.reset()
            coarsePosition = nil
            return 0
        }
        if startsNewGesture {
            coarseFilter.reset()
            coarsePosition = nil
        }
        let filtered = coarseFilter.filter(reported, at: timestamp)
        let previous = coarsePosition
        coarsePosition = filtered
        guard let previous else { return 0 }
        return filtered - previous
    }

    /// The speed of a movement of this distance, in inches per second.
    ///
    /// The interval is the time since the frame in front of the movement; a
    /// missing one is the nominal interval, and an interval outside the
    /// plausible range is clamped into it.
    public static func speed(of distance: Double, interval: TimeInterval?) -> Double {
        let step = min(max(interval ?? nominalInterval, minimumInterval), maximumInterval)
        return distance / step * TrackpadAcceleration.touchSurfaceInches
    }

    /// The tuning of the coarse axis filter; the settings window exposes
    /// both values.
    public mutating func setCoarseFilter(minCutoff: Double, beta: Double) {
        coarseFilter.minCutoff = minCutoff
        coarseFilter.beta = beta
    }

    /// How many frames the tracker dropped as a jump.
    public var droppedJumps: Int { tracker.droppedJumps }

    /// How many frames started a new gesture after a pause.
    public var droppedSplits: Int { tracker.droppedSplits }

    /// Forgets the last position, so the next frame starts a new gesture.
    public mutating func reset() {
        tracker.reset()
        lastFrameTimestamp = nil
        velocity.reset()
        coarseFilter.reset()
        coarsePosition = nil
        pendingX = 0
        pendingY = 0
    }
}
