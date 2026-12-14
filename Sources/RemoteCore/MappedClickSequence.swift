import Foundation

/// The click count of a remote button that is mapped to a mouse button.
///
/// The reference keeps one of these per mouse button
/// (`CursorController.mappedClickSequences`, a dictionary keyed by
/// `CGMouseButton`) and advances it on every **press** with
/// `nextMappedClick(button:at:timestamp:)`: a press inside
/// half a second and ten points of the previous one continues the sequence,
/// so the second press is posted with a click state of 2 and the system sees
/// a double click.  The release does not advance anything: the reference
/// stores the anchor and the count of the press in a second dictionary and
/// takes them out again for the release (`setMappedMouseButton(_:down:)`,
///
/// The click of a sequence is posted at the **anchor**, the position of the
/// first press of the sequence, which is what makes the system treat the
/// second click as a double click on the same point.
public struct MappedClickSequence: Sendable, Equatable {

    /// The longest pause between two presses of a sequence, in seconds.
    ///
    /// The reference uses 0.5 s for a button that has no sequence yet
    ///, and its
    /// `PhysicalClickSequence` for the touch surface is built with the same
    /// value.
    public static let window: Double = 0.5

    /// The longest distance between two presses of a sequence, in points.
    ///
    /// The reference uses 10 points (`fmov d11, #10.0` at ` `,
    /// and the same constant for `PhysicalClickSequence`).
    public static let maximumDistance: Double = 10

    /// When the last press arrived.
    private var lastTimestamp: Double = 0
    /// Where the last press landed.
    private var lastPosition = CGPoint.zero
    /// Whether `lastTimestamp` belongs to an earlier press.
    private var hasPreviousClick = false
    /// Whether `lastPosition` belongs to an earlier press.
    private var hasPreviousPosition = false
    /// How many presses the sequence has.
    private var count = 0
    /// Where the first press of the sequence landed.
    private var anchor = CGPoint.zero
    /// Whether `anchor` belongs to an earlier press.
    private var hasAnchor = false

    public init() {}

    /// The anchor and the click count of the next press.
    ///
    /// The boundaries are inclusive: a press exactly `window` after the
    /// previous one, or exactly `maximumDistance` away from it, continues
    /// the sequence.
    public mutating func nextClick(at position: CGPoint,
                                   timestamp: Double) -> (anchor: CGPoint, clickCount: Int) {
        let continues = hasPreviousClick
            && hasPreviousPosition
            && timestamp - lastTimestamp <= Self.window
            && hypot(position.x - lastPosition.x, position.y - lastPosition.y) <= Self.maximumDistance
        count = continues ? count + 1 : 1

        // A sequence that starts over takes the current position as its
        // anchor; every later press of the sequence clicks the anchor again.
        if count == 1 || !hasAnchor {
            anchor = position
            hasAnchor = true
        }

        lastTimestamp = timestamp
        hasPreviousClick = true
        lastPosition = position
        hasPreviousPosition = true
        return (anchor, count)
    }

    /// Forgets the sequence, so the next press starts over.
    public mutating func reset() {
        self = MappedClickSequence()
    }
}
