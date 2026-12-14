import Foundation

/// The raw movement of the finger between two touch frames.
///
/// The pointer and the edge scroll share these rules: a pause in the stream
/// starts a new gesture, and a frame that is far away from the last one is
/// not a movement.  Both routes used to carry their own copy of the rules;
/// they now share this tracker, so the two can never disagree.
public struct TouchTracker {

    /// The position of the finger in the last frame.
    private var last: CGPoint?
    /// When the last frame arrived.
    private var lastTimestamp: TimeInterval?

    /// Whether the last call started a new gesture: no finger on the
    /// surface, no previous position, a pause longer than the gesture
    /// timeout, or a jump.  A finger that rests is not a new gesture.
    public private(set) var startsNewGesture = false

    /// Where the current gesture started and when it did.
    private var gestureStart: CGPoint?
    private var gestureStartTime: TimeInterval?

    /// Whether the finger is still inside the window in which the contact can
    /// still become a tap: less than 0.22 seconds and less than 7% of the
    /// surface away from where it touched down - the thresholds of the
    /// original's tap.
    ///
    /// The dead zone only applies inside this window: a finger that jitters
    /// while it taps must not move the pointer, and a finger that has left the
    /// window is moving on purpose, so every movement counts from then on.
    public private(set) var inTapWindow = false

    /// How many frames were dropped because the finger jumped too far for one
    /// frame.  A dropped frame loses its movement, so the pointer ends up
    /// behind the finger.
    public private(set) var droppedJumps = 0

    /// How many frames started a new gesture because the stream paused.
    public private(set) var droppedSplits = 0

    /// How long a contact may last and still be a tap, in seconds.
    public static let tapWindowDuration: TimeInterval = 0.22

    /// How far a contact may travel and still be a tap, as a fraction of the
    /// surface.
    public static let tapWindowTravel: Double = 0.07

    public init() {}

    /// The movement since the last frame, in fractions of the surface.
    ///
    /// Returns nil when the frame carries no movement: no finger on the
    /// surface, the first frame of a gesture, the finger did not move, or
    /// the frame is too far away from the last one to be a real movement.
    ///
    /// The timestamp is the moment the frame was received; it tells a new
    /// gesture from a movement.
    public mutating func movement(for frame: TouchFrame,
                                  at timestamp: TimeInterval,
                                  settings: PointerSettings,
                                  continues: Bool = false) -> (dx: Double, dy: Double)? {
        // No finger on the surface.
        guard let contact = frame.primary else {
            reset()
            return nil
        }

        let current = CGPoint(x: contact.horizontal, y: contact.vertical)
        defer {
            last = current
            lastTimestamp = timestamp
            if let start = gestureStart, let startTime = gestureStartTime {
                let travel = Double(hypot(current.x - start.x, current.y - start.y))
                inTapWindow = timestamp - startTime < Self.tapWindowDuration
                    && travel < Self.tapWindowTravel
            }
        }

        // The first frame of a gesture has nothing to compare with.
        guard let previous = last, let previousTimestamp = lastTimestamp else {
            startsNewGesture = true
            gestureStart = current
            gestureStartTime = timestamp
            return nil
        }

        // The finger was lifted in between, so this frame starts a new
        // gesture: the position is taken as the new origin.  A pause on a
        // route that reports the lift is not a lift, though: the caller says
        // the contact goes on, and the frame keeps its movement.
        let elapsed = timestamp - previousTimestamp
        guard elapsed >= 0, continues || elapsed <= settings.gestureTimeout else {
            startsNewGesture = true
            droppedSplits += 1
            gestureStart = current
            gestureStartTime = timestamp
            return nil
        }

        let dx = Double(current.x - previous.x)
        let dy = Double(current.y - previous.y)
        let distance = (dx * dx + dy * dy).squareRoot()
        guard distance > 0 else {
            // A finger that rests delivers nothing and is not a new gesture:
            // the reference keeps its delivery timestamp across it.
            startsNewGesture = false
            return nil
        }

        // A frame that is far away from the last one is not a movement:
        // the finger jumped or another contact landed.  Starting over from
        // here keeps the pointer where it is instead of teleporting it.
        guard distance <= settings.allowedStep else {
            startsNewGesture = true
            droppedJumps += 1
            return nil
        }

        startsNewGesture = false
        return (dx, dy)
    }

    /// Forgets the last position, so the next frame starts a new gesture.
    public mutating func reset() {
        last = nil
        lastTimestamp = nil
        gestureStart = nil
        gestureStartTime = nil
        inTapWindow = false
        startsNewGesture = true
    }
}

