
import Foundation

/// process of the reference, reduced to what the A1962 path does.
///
/// One frame goes through four steps:
///
///   1. the gate of the first 0.145 seconds of a contact, which keeps the
///      pointer still while the contact can still become a tap;
///   2. the adaptive filter, which turns the absolute position into the
///      position the pointer should be at;
///   3. the gesture arbiter, which decides that the contact is a movement and
///      not a tap - before that nothing is delivered;
///   4. enqueuePointerMove, which adds the movement to the delivery frame the
///      60 Hz timer delivers.
///
/// The movement is never posted from here: the delivery timer does that, so
/// every touch frame that arrives between two ticks ends up in one movement.
public final class OriginalPointerPipeline {

    /// One touch frame as the pointer path sees it.
    public struct Frame: Sendable, Equatable {

        /// The position of the contact, as a fraction of the surface.
        public var position: CGPoint

        /// The normalised pressure of the contact.
        public var pressure: Double?

        /// The state byte of the contact.
        public var state: UInt8?

        public init(position: CGPoint, pressure: Double? = nil, state: UInt8? = nil) {
            self.position = position
            self.pressure = pressure
            self.state = state
        }
    }

    /// A contact younger than this does not move the pointer while it can
    /// still be a tap.
    public static let holdWindow: TimeInterval = 0.145

    /// ... and inside that window the pointer only moves in the last five
    /// milliseconds of it.
    public static let holdElapsed: TimeInterval = 0.14

    /// The travel from the anchor below which a frame is held
    public static let holdTravel: Double = 0.0000504

    /// A contact at or above this pressure is held as well
    public static let holdPressure: Double = 0.3425

    /// The pressure rise that freezes the pointer inside the filter; the
    /// original always passes 0.045.
    public static let pressureRiseFreezeThreshold: Double = 0.045

    /// The delivery: the accumulator, the timer and the gain chain.
    public let delivery: OriginalPointerDelivery

    /// The base of the jitter radius: the pointer dead zone.
    public var deadzone: Double = 0.001

    /// Which row of the filter tables the adaptive filter uses.
    public var response: AdaptiveFilterResponse = .balanced

    /// Diagnostics: a frame whose raw position jumps, and what was still
    /// waiting when the finger left.  Both are what a pointer that drifts
    /// at the lift of the finger has to be judged by.
    public var onDiagnostic: ((String) -> Void)?

    /// A raw step of at least this fraction of the surface is reported.
    ///
    /// The threshold is the one the documentation of `maxStep` gives for
    /// ordinary frames: 99 % of the frames of a real movement travel less
    /// than 0.1 of the surface, while the jumps this diagnostic is after
    /// are 0.39 to 0.96.  A smaller threshold would report every ordinary
    /// drag.
    public static let diagnosticStep: Double = 0.1

    private var filter = AdaptivePointerFilter()
    private var arbiter = PointerGestureArbiter()
    private var lastFiltered: CGPoint?
    private var anchor: CGPoint?
    private var hasPosition = false
    /// The raw position of the last frame, to tell a jump from a movement.
    private var lastRaw: CGPoint?
    /// How many frames of this contact moved the pointer, and how many were
    /// dropped by the arbiter or held by the filter.
    private var deliveredFrames = 0

    public init(delivery: OriginalPointerDelivery = OriginalPointerDelivery()) {
        self.delivery = delivery
    }

    /// Whether a contact is being followed.
    public var isTracking: Bool { hasPosition }

    /// Whether the contact counts as a movement already.
    public var isDecided: Bool { arbiter.isDecided }

    /// One touch frame.
    public func process(_ frame: Frame, at timestamp: TimeInterval) {
        guard hasPosition else {
            begin(at: frame.position, timestamp: timestamp)
            return
        }
        // The line is only built when somebody listens for it.
        if let lastRaw, let onDiagnostic {
            let step = Double(hypot(frame.position.x - lastRaw.x, frame.position.y - lastRaw.y))
            if step >= Self.diagnosticStep {
                onDiagnostic(String(format: "pointer raw step %.4f from (%.3f,%.3f) to (%.3f,%.3f)",
                                    step, lastRaw.x, lastRaw.y, frame.position.x, frame.position.y))
            }
        }
        lastRaw = frame.position
        let anchorPoint = anchor ?? frame.position

        // The gate of the reference reads the
        // ring surface of the call: it holds a frame only while that surface
        // is 1, the circular one.  `consumeA1962TouchFrame` passes 2
        //, so on the A1962 the gate never
        // applies and every frame goes straight into the filter - which is
        // why the constants of the gate are kept for the record only.
        let radius = PointerStability.jitterRadius(base: deadzone, normalizedPressure: frame.pressure)
        let filtered = filter.update(position: frame.position,
                                     timestamp: timestamp,
                                     jitterRadius: radius,
                                     response: response,
                                     pressure: frame.pressure,
                                     contactArea: nil,
                                     pressureRiseFreezeThreshold: Self.pressureRiseFreezeThreshold)
        let previous = lastFiltered ?? frame.position
        lastFiltered = filtered

        let filteredTravel = hypot(filtered.x - anchorPoint.x, filtered.y - anchorPoint.y)
        guard arbiter.update(travelDistance: filteredTravel) else { return }
        deliveredFrames += 1

        let delta = CGPoint(x: filtered.x - previous.x, y: filtered.y - previous.y)
        // The capture timestamp of the frame, so a backlog of the transport
        // can be told apart from frames that arrive in real time.
        delivery.enqueue(delta, deliveryFrames: 1, at: timestamp)
    }

    /// The finger left the surface: deliver what is still pending.
    public func finish() {
        onDiagnostic?(String(format: "pointer lift: pending=%@ delivered=%d lastRaw=%@ lastFiltered=%@",
                             delivery.hasPending ? "yes" : "no",
                             deliveredFrames,
                             lastRaw.map { String(format: "(%.3f,%.3f)", $0.x, $0.y) } ?? "-",
                             lastFiltered.map { String(format: "(%.3f,%.3f)", $0.x, $0.y) } ?? "-"))
        delivery.finish()
        forget()
    }

    /// The pointer is suppressed: drop what is pending and start over at the
    /// next frame.
    public func cancel() {
        delivery.stop(discardPending: true)
        forget()
    }

    /// One of the six re-anchor sites of the reference: everything is anchored
    /// at the current position while the gesture goes on.
    public func reanchor(at position: CGPoint, timestamp: TimeInterval) {
        filter.reset(at: position, timestamp: timestamp)
        lastFiltered = position
        anchor = position
    }

    /// The first frame of a contact.  The reference finishes the delivery of
    /// the previous gesture, clears the arbiter and anchors everything at the
    /// current position; the frame itself moves nothing.
    private func begin(at position: CGPoint, timestamp: TimeInterval) {
        lastRaw = position
        deliveredFrames = 0
        delivery.finish()
        arbiter.reset()
        filter.reset(at: position, timestamp: timestamp)
        lastFiltered = position
        anchor = position
        hasPosition = true
    }

    private func forget() {
        hasPosition = false
        lastRaw = nil
        deliveredFrames = 0
        lastFiltered = nil
        anchor = nil
        arbiter.reset()
    }
}
