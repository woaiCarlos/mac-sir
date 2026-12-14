import Combine
import Foundation

/// Recognises a tap on the touch surface (feature A13).
///
/// The surface reports the position of the finger whether it is pressed or
/// only touching, and it stops reporting when the finger is lifted - there is
/// no "up" frame.  A tap is therefore "a contact that appeared, stayed almost
/// still, was not pressed and then went quiet":
///
///   * a **physical press claims the gesture**: the moment the press bit is
///     set the candidate is void, which is the distinction the reference makes
///     (`a1962PhysicalClickClaimsTouchGesture`),
///   * a contact that moves further than `maximumTravel` away from where it
///     started, or lasts longer than `maximumDuration`, is a movement and not
///     a tap.  The distance is the **displacement** from the start, not the
///     length of the path: a finger that jitters in place is still a tap, and
///     a single frame that jumps (the remote reports a stale position when the
///     finger leaves the sensing area and comes back) must not veto it,
///   * a pause of at least `segmentGap` does **not** end the contact: the same
///     finger is still on the surface, so the contact goes on and the pause is
///     only recorded.  A tap that was still waiting is fired by the lift frame
///     and not by the pause - that is what keeps a fast double tap from
///     losing its first click,
///   * the tap otherwise fires from `tick(at:)` once the surface has been
///     quiet for `liftTimeout`.  That is the only way a tap fires on a
///     route that reports no lift frame: there the stream simply stops when
///     the finger leaves, and `tick(at:)` decides that the contact has
///     ended.
///
/// A quiet surface is ambiguous: it can mean "the finger was lifted" or "the
/// finger is still down and the stream hiccuped".  This detector treats it as
/// a lift, which is what makes a tap possible at all; a stream that breaks
/// while a finger rests on the surface therefore produces a click.  The
/// thresholds are this implementation's own; the constants of the reference
/// were not recovered.
public struct TouchTapDetector {

    /// What counts as a tap.
    public struct Configuration: Sendable, Equatable {

        /// How long a contact may last to still be a tap, in seconds.
        public var maximumDuration: TimeInterval

        /// How far the finger may move away from where it started, as a
        /// fraction of the surface.
        public var maximumTravel: Double

        /// How long the surface has to be quiet before the tap fires.
        public var liftTimeout: TimeInterval

        /// A pause at least this long does **not** end the contact: the same
        /// finger is still on the surface, so the contact goes on and the
        /// pause is only recorded (`merged`), which tells a contact that
        /// swallowed a second touch from one that did not.  A tap that was
        /// still waiting is fired by the lift frame and not by the pause.
        public var segmentGap: TimeInterval

        /// The pressure the contact has to reach to count as a tap.
        ///
        /// The surface reports a pressure that grows with how firmly the
        /// finger rests on it; 0 accepts every touch, which is what this
        /// detector did before the threshold existed.
        public var minimumPressure: Double

        /// A single step larger than this is not a movement: the remote
        /// reports a stale position when the finger leaves the sensing area.
        /// The pointer uses the same idea (`maxStep`).
        public var reacquireStep: Double

        /// The constants of the reference: a touch that lasted 0.22 seconds or
        /// longer, or that moved 7% of the surface or more away from where it
        /// started, is not a tap.
        public init(maximumDuration: TimeInterval = 0.22,
                    maximumTravel: Double = 0.07,
                    liftTimeout: TimeInterval = 0.15,
                    segmentGap: TimeInterval = 0.04,
                    minimumPressure: Double = 0,
                    reacquireStep: Double = 0.15) {
            self.maximumDuration = maximumDuration
            self.maximumTravel = maximumTravel
            self.liftTimeout = liftTimeout
            self.segmentGap = segmentGap
            self.minimumPressure = minimumPressure
            self.reacquireStep = reacquireStep
        }
    }

    public var configuration: Configuration

    /// Whether taps are recognised at all.
    public var isEnabled: Bool

    /// Whether the route the frames arrive on reports the lift of the finger
    /// as a frame without a contact.
    ///
    /// MultitouchSupport does.  The vendor reports and the privileged capture
    /// do not: their stream simply stops when the finger leaves, which is
    /// what the real capture shows - 9234 frames, none of them without a
    /// contact.  On such a route a contact that has been quiet for
    /// `liftTimeout` is the lift and `tick` decides it; on a route that
    /// reports the lift `tick` leaves the decision to `endTouch`, so a
    /// stream that breaks under a resting finger never becomes a click.
    public var hasLiftFrames: Bool

    /// Where the tap that just fired happened, in surface coordinates.
    ///
    /// The sequence of taps is counted from it: two taps have to be close to
    /// each other to belong to one sequence.
    public private(set) var firedAt: CGPoint = .zero

    /// The highest pressure of the contact that just fired, for the log.
    public private(set) var firedPressure: Double = 0

    /// The highest pressure of the contact that ended without firing, so the
    /// threshold can be tuned from real touches.
    private var endedPressure: Double?

    /// Why the contact that ended last was not a tap, or nil when it was.
    public private(set) var lastRejection: String?

    /// The travel and the duration of the contact that ended last, so the
    /// thresholds can be tuned from real touches: MultitouchSupport reports no
    /// pressure this app can use.
    public private(set) var endedTravel: Double = 0
    public private(set) var endedDuration: TimeInterval = 0

    /// How many frames the contact that ended last carried, and how many of
    /// them reported the press bit.
    public private(set) var endedFrames: Int = 0
    public private(set) var endedPressedFrames: Int = 0
    /// Whether the contact that ended last went on across a pause that is
    /// long enough to be a lift: a second touch was swallowed into it.
    public private(set) var endedMerged: Bool = false

    /// Whether the surface has been empty since the last contact began.
    ///
    /// A tap is a contact that follows a lift.  A finger that never left the
    /// surface - a pause while the pointer is being moved - must never become
    /// a click, so a contact that follows another one without the surface
    /// having been empty in between can not be a tap.
    private var surfaceWasEmpty = true

    private struct Candidate {
        /// Whether a lift preceded this contact; without one it is the same
        /// finger staying down.
        var canTap: Bool
        var startPosition: CGPoint
        var lastPosition: CGPoint
        var startTime: TimeInterval
        var lastTime: TimeInterval
        var claimed: Bool
        var tooFar: Bool
        var tooLong: Bool
        /// A second finger appeared: the reference never taps then.
        var multiFinger: Bool
        /// The highest pressure the contact reached.
        var maxPressure: Double
        /// How many frames the contact carried, and how many of them
        /// reported the press bit.
        var frames: Int
        var pressedFrames: Int
        /// Whether the contact went on across a pause long enough to be a
        /// lift, so a second touch was swallowed into it.
        var merged: Bool

        var isTap: Bool { canTap && !claimed && !tooFar && !tooLong && !multiFinger }
    }

    private var candidate: Candidate?

    public init(configuration: Configuration = Configuration(),
                isEnabled: Bool = true,
                hasLiftFrames: Bool = true) {
        self.configuration = configuration
        self.isEnabled = isEnabled
        self.hasLiftFrames = hasLiftFrames
    }

    /// Feeds one touch frame.
    ///
    /// The result is always false: a new contact does not flush the tap that
    /// was waiting for its quiet period.  That tap is fired by `tick(at:)` on
    /// a route without lift frames and by `endTouch(at:)` on the other ones.
    @discardableResult
    public mutating func feed(_ frame: TouchFrame, at time: TimeInterval) -> Bool {
        guard isEnabled else {
            candidate = nil
            return false
        }
        guard let contact = frame.primary else { return false }
        let position = CGPoint(x: contact.horizontal, y: contact.vertical)

        guard var current = candidate else {
            candidate = Self.begin(at: position,
                                   time: time,
                                   pressed: frame.isPressed,
                                   contacts: frame.contacts.count,
                                   pressure: contact.pressure,
                                   canTap: surfaceWasEmpty)
            surfaceWasEmpty = false
            return false
        }

        // A pause is not a lift: the same finger is still on the surface, so
        // the contact goes on.  It used to end the contact and fire the tap
        // that was waiting, which is what turned a finger that rests on the
        // surface into a click.  A pause that long is recorded all the same,
        // so a contact that swallowed a second touch can be told from one
        // that did not.

        if time - current.lastTime >= configuration.segmentGap { current.merged = true }
        current.frames += 1
        if frame.isPressed { current.pressedFrames += 1 }
        current.lastTime = time
        current.maxPressure = max(current.maxPressure, contact.pressure)
        if frame.isPressed { current.claimed = true }
        if frame.contacts.count > 1 { current.multiFinger = true }
        if time - current.startTime >= configuration.maximumDuration { current.tooLong = true }

        // A step that jumps is not a movement: the finger left the sensing
        // area and the remote reports a stale position until it finds the
        // finger again.  Such a frame is skipped, so it cannot veto a tap.
        let step = Double(hypot(position.x - current.lastPosition.x, position.y - current.lastPosition.y))
        if step <= configuration.reacquireStep {
            current.lastPosition = position
            let displacement = Double(hypot(position.x - current.startPosition.x,
                                            position.y - current.startPosition.y))
            // The reference compares strictly: a displacement of exactly the
            // limit is already a movement.  It is the displacement of the
            // moment and not a latch: the capture route hands out a stale
            // position when the finger leaves the sensing area, and a frame
            // that jumps away and comes back must not veto a tap whose finger
            // never left its spot.
            current.tooFar = displacement >= configuration.maximumTravel
        }
        candidate = current
        return false
    }

    /// Returns true when a tap has just completed.
    ///
    /// Only on a route that carries no lift frame: there the stream simply
    /// stops when the finger leaves, so a candidate that has been quiet for
    /// `liftTimeout` is a contact that ended and it is decided here exactly
    /// as `endTouch` decides it.  A finger that rests on the surface keeps
    /// reporting at 60 to 80 Hz, and the contact is still judged by its own
    /// shape: one that moved, lasted, was pressed or was claimed by a drag or
    /// a scroll never becomes a click.  On a route that reports the lift this
    /// does nothing at all - a stream that breaks under a resting finger must
    /// not click.
    public mutating func tick(at time: TimeInterval) -> Bool {
        guard isEnabled, !hasLiftFrames, let current = candidate else { return false }
        guard time - current.lastTime >= configuration.liftTimeout else { return false }
        return endTouch(at: current.lastTime)
    }

    /// The pressure of the contact that ended since the last call, whether or
    /// not it was a tap; nil when none ended.
    public mutating func takeEndedPressure() -> Double? {
        defer { endedPressure = nil }
        return endedPressure
    }

    /// The surface reported that the finger is gone: a frame whose contacts
    /// were all filtered out.
    ///
    /// The reference decides the tap at that moment, so this fires it without
    /// waiting for the quiet period.
    @discardableResult
    public mutating func endTouch(at time: TimeInterval) -> Bool {
        surfaceWasEmpty = true
        guard isEnabled else {
            candidate = nil
            return false
        }
        guard let current = candidate else { return false }
        candidate = nil
        endedPressure = current.maxPressure
        record(current)
        guard isTap(current) else { return false }
        firedAt = current.lastPosition
        firedPressure = current.maxPressure
        return time - current.startTime < configuration.maximumDuration
    }

    private mutating func record(_ candidate: Candidate) {
        endedTravel = Double(hypot(candidate.lastPosition.x - candidate.startPosition.x,
                                    candidate.lastPosition.y - candidate.startPosition.y))
        endedDuration = candidate.lastTime - candidate.startTime
        endedFrames = candidate.frames
        endedPressedFrames = candidate.pressedFrames
        endedMerged = candidate.merged
    }

    /// Whether a contact is a tap: the shape, and the pressure it reached.
    private mutating func isTap(_ candidate: Candidate) -> Bool {
        if !candidate.canTap { lastRejection = "no lift before" }
        else if candidate.claimed { lastRejection = "pressed" }
        else if candidate.tooFar { lastRejection = "moved" }
        else if candidate.tooLong { lastRejection = "too long" }
        else if candidate.multiFinger { lastRejection = "two fingers" }
        else if candidate.maxPressure < configuration.minimumPressure { lastRejection = "too light" }
        else { lastRejection = nil }
        return candidate.isTap && candidate.maxPressure >= configuration.minimumPressure
    }

    /// Voids the contact that is being tracked: a drag or a scroll owns the
    /// finger from here on.
    public mutating func claim() {
        candidate?.claimed = true
    }

    /// Forgets the contact that is being tracked.
    public mutating func reset() {
        candidate = nil
    }

    private static func begin(at position: CGPoint,
                               time: TimeInterval,
                               pressed: Bool,
                               contacts: Int,
                               pressure: Double,
                               canTap: Bool) -> Candidate {
        Candidate(canTap: canTap,
                  startPosition: position,
                  lastPosition: position,
                  startTime: time,
                  lastTime: time,
                  claimed: pressed,
                  tooFar: false,
                  tooLong: false,
                  multiFinger: contacts > 1,
                  maxPressure: pressure,
                  frames: 1,
                  pressedFrames: pressed ? 1 : 0,
                  merged: false)
    }
}

/// Counts the taps of a sequence, the way the reference does.
///
/// A tap that follows the previous one within `window` seconds and within
/// `maximumDistance` of the surface continues the sequence; anything else
/// starts a new one.  The constants are the ones the reference initialises its
/// `TapSequenceRecognizer` with: 0.5 seconds and 0.08.
public struct TapSequenceRecognizer {

    /// How long two taps may be apart to still belong to one sequence.
    public static let window: TimeInterval = 0.5
    /// How far apart two taps may be, as a fraction of the surface.
    public static let maximumDistance: Double = 0.08

    private var lastTimestamp: TimeInterval = 0
    private var lastPoint: CGPoint = .zero
    /// How many taps the running sequence has; zero before the first one.
    public private(set) var count = 0

    public init() {}

    /// Registers a tap and returns the length of its sequence.
    ///
    /// The first tap of a sequence is 1, the second 2 and so on.  Both limits
    /// are inclusive: exactly at the window or exactly at the distance still
    /// continues the sequence.
    @discardableResult
    public mutating func registerTap(at point: CGPoint, timestamp: TimeInterval) -> Int {
        let continues = timestamp - lastTimestamp <= Self.window
            && Double(hypot(point.x - lastPoint.x, point.y - lastPoint.y)) <= Self.maximumDistance
        count = continues ? count + 1 : 1
        lastTimestamp = timestamp
        lastPoint = point
        return count
    }

    /// Forgets the running sequence.
    public mutating func reset() {
        lastTimestamp = 0
        lastPoint = .zero
        count = 0
    }
}

/// The settings of the tap gesture.
///
/// Stored on their own, not inside the pointer settings: those are part of the
/// exported configuration document, and a new field there would make old
/// exports unreadable.
public struct TouchTapSettings: Sendable, Equatable {

    /// Whether a tap on the surface does anything at all.
    ///
    /// Off by default: it turns a touch that used to do nothing into an action.
    public var isEnabled: Bool

    /// The pressure a contact has to reach to count as a tap.
    ///
    /// 0 accepts every touch.  A build that never wrote the key starts at
    /// 0.15: a finger that only brushes the surface no longer clicks, while a
    /// normal tap - the log shows about 0.53 for one - still does.
    public var minimumPressure: Double

    public init(isEnabled: Bool = false,
                minimumPressure: Double = 0.15) {
        self.isEnabled = isEnabled
        self.minimumPressure = minimumPressure
    }

    public static let pressureRange: ClosedRange<Double> = 0...1

    public var clampedMinimumPressure: Double {
        min(max(minimumPressure, Self.pressureRange.lowerBound), Self.pressureRange.upperBound)
    }
}

/// Reads and writes the tap settings.
public enum TouchTapSettingsStorage {

    public static let enabledKey = "mac-sir.touch.tapToClick"
    public static let minimumPressureKey = "mac-sir.touch.tapMinPressure"

    public static func load(from defaults: UserDefaults = .standard) -> TouchTapSettings {
        var settings = TouchTapSettings(isEnabled: defaults.bool(forKey: enabledKey))
        if defaults.object(forKey: minimumPressureKey) != nil {
            settings.minimumPressure = defaults.double(forKey: minimumPressureKey)
        }
        return settings
    }

    public static func save(_ settings: TouchTapSettings, to defaults: UserDefaults = .standard) {
        defaults.set(settings.isEnabled, forKey: enabledKey)
        defaults.set(settings.clampedMinimumPressure, forKey: minimumPressureKey)
    }
}

/// The tap settings as an observable object.
public final class TouchTapSettingsStore: ObservableObject {

    @Published public var settings: TouchTapSettings {
        didSet { TouchTapSettingsStorage.save(settings, to: defaults) }
    }

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        settings = TouchTapSettingsStorage.load(from: defaults)
    }
}
