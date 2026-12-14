import Combine
import Foundation

/// The inertia of an edge scroll after the finger leaves the band.
///
/// The reference keeps a `ScrollMomentumModel`; its constants were not
/// reversed, so the values below are our own, and the feature is switched off
/// by default so an upgrade does not change how scrolling feels.
public struct ScrollMomentum {

    public struct Configuration: Sendable, Equatable {

        /// The weight of the newest sample in the speed estimate.
        public var blend: Double
        /// The share of the speed that survives 1/60 of a second.
        public var decel: Double
        /// The speed below which the inertia ends, in points per second.
        public var minimumSpeed: Double
        /// The speed is clamped to this, in points per second.
        public var maximumSpeed: Double
        /// A step shorter than this does not count as movement any more.
        public var minimumDelta: Double

        /// The constants of the reference implementation, read from
        /// `CursorController.init` and `ScrollMomentumModel.observe`.
        public init(blend: Double = 0.32,
                    decel: Double = 0.9,
                    minimumSpeed: Double = 18,
                    maximumSpeed: Double = 2400,
                    minimumDelta: Double = 0.5) {
            self.blend = blend
            self.decel = decel
            self.minimumSpeed = minimumSpeed
            self.maximumSpeed = maximumSpeed
            self.minimumDelta = minimumDelta
        }
    }

    /// One step of the inertia, in points.
    public struct Movement: Sendable, Equatable {
        public var dx: Double
        public var dy: Double

        public init(dx: Double, dy: Double) {
            self.dx = dx
            self.dy = dy
        }

        /// The length of the movement.
        public var magnitude: Double {
            (dx * dx + dy * dy).squareRoot()
        }
    }

    /// The axis a scroll runs along.
    ///
    /// The reference follows the axis with the larger movement and ends the
    /// scroll phase when it changes, so the inertia never runs diagonally.
    public enum Axis: Sendable, Equatable {
        case x
        case y
    }

    public var configuration: Configuration

    /// The axis of the scroll that is being tracked.
    public private(set) var axis: Axis?
    /// The speed along that axis, in points per second.
    public private(set) var speed: Double = 0
    /// Whether the inertia is running.
    public private(set) var isRunning = false

    private var lastSample: TimeInterval?

    public init(configuration: Configuration = Configuration()) {
        self.configuration = configuration
    }

    /// Feeds one scroll step of the finger.
    ///
    /// A finger that scrolls again ends whatever inertia was still running,
    /// like a trackpad does; the caller posts the end of the inertia before
    /// it feeds the new step.
    public mutating func record(dx: Double, dy: Double, at time: TimeInterval) {
        let dominant: Axis = abs(dy) >= abs(dx) ? .y : .x
        let delta = dominant == .y ? dy : dx
        if axis != dominant {
            // The axis changed: the previous phase ends and a new one begins
            // with an unknown speed.
            axis = dominant
            speed = 0
            lastSample = nil
        }
        isRunning = false
        guard let previous = lastSample else {
            // The first sample of a phase only starts the clock.
            lastSample = time
            return
        }
        let elapsed = time - previous
        guard elapsed > 0 else { return }
        observe(delta: delta, elapsed: elapsed)
        lastSample = time
    }

    /// The speed estimate of the reference: the movement per second, clamped,
    /// then an exponential moving average.
    private mutating func observe(delta: Double, elapsed: TimeInterval) {
        let instant = delta / elapsed
        let clamped = min(max(instant, -configuration.maximumSpeed), configuration.maximumSpeed)
        if speed == 0 {
            speed = clamped
        } else {
            speed = clamped * configuration.blend + speed * (1 - configuration.blend)
        }
    }

    /// How old the last scroll may be for the finger to count as moving.
    ///
    /// The reference gets this from its scroll path, which keeps feeding zero
    /// movements while the finger rests and lets the speed decay; the edge
    /// bands only report real movement, so the age of the last sample is
    /// checked here instead.
    private static let freshnessWindow: TimeInterval = 0.12

    /// Starts the inertia when the finger was moving fast enough.
    @discardableResult
    public mutating func begin(at time: TimeInterval) -> Bool {
        guard !isRunning else { return false }
        guard let lastSample, time - lastSample <= Self.freshnessWindow else { return false }
        guard abs(speed) >= configuration.minimumSpeed else { return false }
        isRunning = true
        return true
    }

    /// Starts the inertia when the finger was lifted instead of leaving the
    /// band.
    ///
    /// Two things have to hold: the touch stream has to have stopped for
    /// `streamTimeout` seconds (a finger that is still resting in the band
    /// sends no scroll, and must not flick), and the last scroll has to have
    /// ended at most `releaseWindow` seconds ago.
    @discardableResult
    public mutating func beginAfterLift(at time: TimeInterval,
                                        lastTouch: TimeInterval?,
                                        streamTimeout: TimeInterval = 0.12,
                                        releaseWindow: TimeInterval = 0.35) -> Bool {
        guard !isRunning, let lastSample else { return false }
        guard let lastTouch, time - lastTouch >= streamTimeout else { return false }
        guard time - lastSample <= releaseWindow else { return false }
        guard abs(speed) >= configuration.minimumSpeed else { return false }
        isRunning = true
        return true
    }

    /// One frame of the inertia, or nil when it is over.
    ///
    /// `interval` is the frame time: the reference runs the inertia on a timer
    /// that follows the display, one frame every 1/60 to 1/120 of a second.
    public mutating func step(interval: TimeInterval) -> Movement? {
        guard isRunning, interval > 0 else { return nil }
        let delta = interval * speed
        var next = speed * pow(configuration.decel, interval * 60)
        if abs(next) < configuration.minimumSpeed { next = 0 }
        speed = next

        if abs(next) < configuration.minimumSpeed, abs(delta) < configuration.minimumDelta {
            isRunning = false
            speed = 0
            axis = nil
            lastSample = nil
            return nil
        }
        // The reference posts nothing while the integer part of the step is
        // zero, and keeps the timer running.
        guard abs(delta) >= 1 else { return nil }
        return axis == .x ? Movement(dx: delta, dy: 0) : Movement(dx: 0, dy: delta)
    }

    /// Ends the inertia and keeps the scroll that was tracked.
    ///
    /// What the finger did is still known - its speed, its axis and when its
    /// last step arrived - so a finger that lifts right after the inertia was
    /// cancelled can still start a new one.  `reset()` is the other way
    /// round: it forgets the scroll as well.
    public mutating func stop() {
        isRunning = false
    }

    /// Throws the inertia and the tracked scroll away.
    public mutating func reset() {
        axis = nil
        speed = 0
        isRunning = false
        lastSample = nil
    }
}

/// The phases of a scroll event, with the values of `CGScrollPhase`.
///
/// They belong into the scroll phase field (99).  The momentum phase field
/// (123) has its own values, `CGMomentumScrollPhase`: 1 = begin, 2 = continue
/// and 3 = end; the reference writes 3 when an inertia stops, and 4 would not
/// mean anything there.
public enum ScrollPhase: Int, Sendable, Equatable {
    case began = 1
    case changed = 2
    case ended = 4
    case cancelled = 8

    /// The value of the momentum phase field for this phase.
    ///
    /// `CGMomentumScrollPhase` has no cancelled phase: an inertia that is
    /// cancelled stops, so it ends like a finished one.
    public var momentumValue: Int64 {
        switch self {
        case .began: return 1
        case .changed: return 2
        case .ended, .cancelled: return 3
        }
    }
}

/// Runs the inertia frame by frame and says what to post.
///
/// The phases are a protocol with the application in front: the first frame
/// that is posted begins the inertia, every later one continues it, and
/// exactly one frame ends it - and only when something was posted at all.
/// The app only starts and stops its timer; the order lives here, where it
/// can be tested.
public struct ScrollMomentumDriver {

    /// One frame to post.
    public struct Frame: Sendable, Equatable {
        public var dx: Double
        public var dy: Double
        public var phase: ScrollPhase

        public init(dx: Double, dy: Double, phase: ScrollPhase) {
            self.dx = dx
            self.dy = dy
            self.phase = phase
        }
    }

    /// What one tick of the timer means.
    public enum Step: Sendable, Equatable {
        /// Nothing to post; the inertia keeps running.
        case quiet
        /// A frame to post; the inertia keeps running.
        case post(Frame)
        /// The inertia is over: ask for its end frame and stop the timer.
        case finished
    }

    public private(set) var model: ScrollMomentum
    /// Whether a frame of the running inertia has been posted already.
    public private(set) var hasPosted = false

    /// Whether the inertia is running.
    public var isRunning: Bool { model.isRunning }

    public init(model: ScrollMomentum = ScrollMomentum()) {
        self.model = model
    }

    /// Feeds one scroll step of the finger.
    public mutating func record(dx: Double, dy: Double, at time: TimeInterval) {
        model.record(dx: dx, dy: dy, at: time)
    }

    /// Starts the inertia when the finger left the band.
    @discardableResult
    public mutating func begin(at time: TimeInterval) -> Bool {
        model.begin(at: time)
    }

    /// Starts the inertia when the finger was lifted.
    @discardableResult
    public mutating func beginAfterLift(at time: TimeInterval, lastTouch: TimeInterval?) -> Bool {
        model.beginAfterLift(at: time, lastTouch: lastTouch)
    }

    /// One frame of the inertia, for the time that really passed.
    public mutating func advance(interval: TimeInterval) -> Step {
        guard let movement = model.step(interval: interval) else {
            // A step too short to post keeps the inertia running; only the
            // model itself says when it is over.
            return model.isRunning ? .quiet : .finished
        }
        let phase: ScrollPhase = hasPosted ? .changed : .began
        hasPosted = true
        return .post(Frame(dx: movement.dx, dy: movement.dy, phase: phase))
    }

    /// The frame that tells the application in front that the inertia is
    /// over, or nil when no frame of it was ever posted.
    ///
    /// The inertia is over afterwards as well: a tick that was already on its
    /// way posts nothing any more, and a finger that lifts right away can
    /// start a new inertia from the scroll the model still knows.
    public mutating func end() -> Frame? {
        let frame = hasPosted ? Frame(dx: 0, dy: 0, phase: .ended) : nil
        hasPosted = false
        model.stop()
        return frame
    }

    /// Ends the inertia and forgets the tracked scroll.
    public mutating func reset() -> Frame? {
        let frame = end()
        model.reset()
        return frame
    }
}

/// The settings of the scroll momentum.
///
/// They live next to the pointer settings instead of inside them: the pointer
/// settings are part of the exported configuration document, and a new field
/// there would make documents written by older builds unreadable.
public struct ScrollMomentumSettings: Sendable, Equatable {

    /// Whether an edge scroll keeps moving after the finger leaves the band.
    public var isEnabled: Bool

    public init(isEnabled: Bool = false) {
        self.isEnabled = isEnabled
    }
}

/// Reads and writes the scroll momentum settings.
public enum ScrollMomentumSettingsStorage {

    public static let enabledKey = "mac-sir.scroll.momentum"

    public static func load(from defaults: UserDefaults = .standard) -> ScrollMomentumSettings {
        ScrollMomentumSettings(isEnabled: defaults.bool(forKey: enabledKey))
    }

    public static func save(_ settings: ScrollMomentumSettings, to defaults: UserDefaults = .standard) {
        defaults.set(settings.isEnabled, forKey: enabledKey)
    }
}

/// The scroll momentum settings as an observable object.
public final class ScrollMomentumSettingsStore: ObservableObject {

    @Published public var settings: ScrollMomentumSettings {
        didSet { ScrollMomentumSettingsStorage.save(settings) }
    }

    public init() {
        settings = ScrollMomentumSettingsStorage.load()
    }
}
