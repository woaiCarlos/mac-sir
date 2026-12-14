import Combine
import Foundation

/// Recognises a finger that rests on the touch surface without pressing it.
///
/// This is this app's own gesture: a finger that stays almost still for
/// `holdDuration` without pressing the surface fires once, which the app turns
/// into a right click.  A press, a second finger, a movement or a gesture that
/// owns the surface (a drag, a scroll band, a swipe at the top edge) voids it,
/// and a contact fires at most once.
public struct TouchHoldDetector {

    public struct Configuration: Sendable, Equatable {

        /// How long the finger has to rest before the hold fires, in seconds.
        public var holdDuration: TimeInterval

        /// How far it may move away from where it started, as a fraction of the
        /// surface.
        public var maximumTravel: Double

        /// A pause at least this long ends the contact: the next frame starts a
        /// new one.
        public var segmentGap: TimeInterval

        /// A single step larger than this is not a movement: the remote reports
        /// a stale position when the finger leaves the sensing area.
        public var reacquireStep: Double

        public init(holdDuration: TimeInterval = 1.0,
                    maximumTravel: Double = 0.03,
                    segmentGap: TimeInterval = 0.04,
                    reacquireStep: Double = 0.15) {
            self.holdDuration = holdDuration
            self.maximumTravel = maximumTravel
            self.segmentGap = segmentGap
            self.reacquireStep = reacquireStep
        }
    }

    public var configuration: Configuration

    /// Whether holds are recognised at all.
    public var isEnabled: Bool

    /// Where the hold that just fired happened, in surface coordinates.
    public private(set) var firedAt: CGPoint = .zero

    private struct Candidate {
        var startPosition: CGPoint
        var lastPosition: CGPoint
        var startTime: TimeInterval
        var lastTime: TimeInterval
        var claimed: Bool
        var tooFar: Bool
        var fired: Bool
    }

    private var candidate: Candidate?

    public init(configuration: Configuration = Configuration(), isEnabled: Bool = true) {
        self.configuration = configuration
        self.isEnabled = isEnabled
    }

    /// Feeds one touch frame; true when the hold just fired.
    @discardableResult
    public mutating func feed(_ frame: TouchFrame, at time: TimeInterval, continues: Bool = false) -> Bool {
        guard isEnabled else {
            candidate = nil
            return false
        }
        guard let contact = frame.primary else {
            candidate = nil
            return false
        }
        let position = CGPoint(x: contact.horizontal, y: contact.vertical)

        guard var current = candidate else {
            candidate = Self.begin(at: position, time: time, pressed: frame.isPressed, contacts: frame.contacts.count)
            return false
        }

        // A pause on a route that reports the lift is not a lift: the hold
        // that is being timed goes on.
        if !continues, time - current.lastTime >= configuration.segmentGap {
            candidate = Self.begin(at: position, time: time, pressed: frame.isPressed, contacts: frame.contacts.count)
            return false
        }

        current.lastTime = time
        if frame.isPressed || frame.contacts.count > 1 { current.claimed = true }

        let step = Double(hypot(position.x - current.lastPosition.x, position.y - current.lastPosition.y))
        if step <= configuration.reacquireStep {
            current.lastPosition = position
        }
        // The travel away from where the contact began voids the hold, and it
        // is measured even when the frame is too far away from the last one to
        // be a movement: after a bridged gap the finger really did move away,
        // so the hold must not fire.
        let displacement = Double(hypot(position.x - current.startPosition.x,
                                        position.y - current.startPosition.y))
        if displacement >= configuration.maximumTravel { current.tooFar = true }
        candidate = current

        guard !current.claimed, !current.tooFar, !current.fired,
              time - current.startTime >= configuration.holdDuration else { return false }
        candidate?.fired = true
        firedAt = current.lastPosition
        return true
    }

    /// Voids the contact that is being tracked: something else owns the finger.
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
                              contacts: Int) -> Candidate {
        Candidate(startPosition: position,
                  lastPosition: position,
                  startTime: time,
                  lastTime: time,
                  claimed: pressed || contacts > 1,
                  tooFar: false,
                  fired: false)
    }
}

/// The settings of the hold gesture.
///
/// The hold is always on: it turns a finger that rests on the surface into a
/// click, and only the duration is a choice.
public struct TouchHoldSettings: Sendable, Equatable {

    /// How long it has to rest, in seconds.
    public var holdDuration: TimeInterval

    public init(holdDuration: TimeInterval = 1.5) {
        self.holdDuration = holdDuration
    }

    public static let defaults = TouchHoldSettings()

    /// The shortest and longest hold the UI offers, in seconds.
    public static let durationRange: ClosedRange<Double> = 0.5...3.0

    /// The duration clamped into the range the UI offers.
    public var clampedHoldDuration: TimeInterval {
        min(max(holdDuration, Self.durationRange.lowerBound), Self.durationRange.upperBound)
    }
}

/// Reads and writes the hold settings.
///
/// Stored on their own, not inside the pointer settings: those are part of the
/// exported configuration document.
public enum TouchHoldSettingsStorage {

    public static let durationKey = "mac-sir.touch.holdDuration"

    public static func load(from defaults: UserDefaults = .standard) -> TouchHoldSettings {
        let stored = defaults.double(forKey: durationKey)
        let duration = stored > 0 ? stored : TouchHoldSettings.defaults.holdDuration
        return TouchHoldSettings(holdDuration: min(max(duration,
                                                       TouchHoldSettings.durationRange.lowerBound),
                                                   TouchHoldSettings.durationRange.upperBound))
    }

    public static func save(_ settings: TouchHoldSettings, to defaults: UserDefaults = .standard) {
        defaults.set(settings.clampedHoldDuration, forKey: durationKey)
    }
}

/// The hold settings as an observable object.
public final class TouchHoldSettingsStore: ObservableObject {

    @Published public var settings: TouchHoldSettings {
        didSet { TouchHoldSettingsStorage.save(settings, to: defaults) }
    }

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        settings = TouchHoldSettingsStorage.load(from: defaults)
    }
}
