import CoreGraphics
import Foundation

/// Posts the movements of the delivery, on the queue the delivery runs on.
///
/// CursorController.moveCursor of the reference dispatches its work to a queue
/// of its own. This app used to hop onto the main actor for
/// every movement, so a busy interface delayed the pointer by however long
/// the main thread was occupied.
public final class OriginalCursorDriver: @unchecked Sendable {

    private let lock = NSLock()
    private var movement = OriginalCursorMovement()
    private var eventCount = 0

    /// The moment of the last post, for the cadence histogram.
    private var lastPost: TimeInterval?
    /// How many posts fell into each interval bucket: below 8 ms, 8 to 12,
    /// 12 to 17, 17 to 25 and above 25 ms.
    private var cadence: [Int] = [0, 0, 0, 0, 0]

    /// Every movement that was posted, for the diagnostics.
    public var onLog: ((String) -> Void)?

    public init() {}

    /// How many pointer events were posted.
    public var postedCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return eventCount
    }

    /// One movement of the delivery: base, minimum step, reachable target and
    /// the event itself, exactly like the closure of moveCursor.
    public func deliver(dx: Double,
                        dy: Double,
                        at timestamp: TimeInterval,
                        dragging: MouseButton?,
                        interpolationSteps: Int = 1) {
        lock.lock()
        let resolved = movement.resolve(at: timestamp) { InputInjector.pointerLocation() }
        lock.unlock()
        let base = resolved.point
        // One list of the active displays for the whole movement: the
        // display that holds the pointer and the reachable target are
        // computed from the same one.
        let displays = Self.activeDisplayBounds()
        let bounds = Self.displayBounds(containing: base, displays: displays)
        let stepped = OriginalCursorMovement.applyingMinimumStep(
            CGPoint(x: dx, y: dy),
            from: base,
            in: bounds,
            dominantAxisOnly: true)
        let target = CGPoint(x: base.x + stepped.x, y: base.y + stepped.y)
        let reachable = OriginalCursorMovement.reachableTarget(target, displays: displays)
        let moved = CGPoint(x: reachable.x - base.x, y: reachable.y - base.y)
        guard moved.x != 0 || moved.y != 0 else { return }
        guard let event = InputInjector.originalPointerEvent(to: reachable,
                                                             delta: moved,
                                                             button: dragging) else { return }
        event.post(tap: CGEventTapLocation.cghidEventTap)

        lock.lock()
        movement.note(posted: reachable, at: timestamp)
        eventCount += 1
        let count = eventCount
        if let last = lastPost {
            let gap = (timestamp - last) * 1000
            let bucket = gap < 8 ? 0 : (gap < 12 ? 1 : (gap < 17 ? 2 : (gap < 25 ? 3 : 4)))
            cadence[bucket] += 1
        }
        lastPost = timestamp
        let histogram = cadence
        lock.unlock()

        if count % 240 == 0 {
            onLog?("pointer cadence #\(count) <8ms=\(histogram[0]) 8-12=\(histogram[1]) "
                   + "12-17=\(histogram[2]) 17-25=\(histogram[3]) >25=\(histogram[4])")
        }

        guard count <= 4 || count % 240 == 0 else { return }
        let line = String(format: "pointer event #%d base=%@ from=(%.2f,%.2f) delivery=(%.3f,%.3f) "
                          + "stepped=(%.3f,%.3f) inDisplay=%@ target=(%.2f,%.2f) reachable=(%.2f,%.2f) "
                          + "fields=(%lld,%lld) type=%@",
                          count,
                          resolved.fromCache ? "cache" : "system",
                          base.x, base.y,
                          dx, dy,
                          stepped.x, stepped.y,
                          bounds == nil ? "no" : "yes",
                          target.x, target.y,
                          reachable.x, reachable.y,
                          event.getIntegerValueField(CGEventField(rawValue: 4)!),
                          event.getIntegerValueField(CGEventField(rawValue: 5)!),
                          dragging == nil ? "moved" : "dragged")
        onLog?(line)
    }

    /// The bounds of every active display, in the coordinates of the events.
    public static func activeDisplayBounds() -> [CGRect] {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else { return [] }
        return ids.prefix(Int(count)).map { CGDisplayBounds($0) }
    }

    /// CursorController.displayBounds(containing:): the display
    /// whose bounds - grown by one point, the way the reference grows them
    /// before it tests the point - contain the point.
    public static func displayBounds(containing point: CGPoint) -> CGRect? {
        displayBounds(containing: point, displays: activeDisplayBounds())
    }

    /// The same, out of a list of displays the caller already read: one
    /// delivery reads the list of the active displays once and uses it for
    /// the display that holds the pointer as well as for the reachable
    /// target.
    public static func displayBounds(containing point: CGPoint, displays: [CGRect]) -> CGRect? {
        displays.first { $0.insetBy(dx: -1, dy: -1).contains(point) }
    }
}
