import Combine
import Foundation

/// Recognises a press of the touch surface that is kept down.
///
/// The physical press of the surface arrives twice: as the confirm button of
/// the remote and as bit 7 of the state byte of the
/// touch report.  Only the button is followed here.  Measured on the device,
/// the press bit of the touch report is a short burst at the start of a press
/// and is clear again while the surface is still held down - in 40 minutes of
/// real use it never stayed set for thirty consecutive frames - so a hold
/// measured from it can never reach its duration.  The button edge is a clean
/// level: it goes down when the surface is pressed and up when it is let go.
///
/// The hold is a lock, not a drag that follows the finger: the left button
/// goes down when the duration has passed and stays down when the finger
/// lifts.  A new press is what ends it.
public struct SurfacePressHoldTracker {

    public struct Configuration: Sendable, Equatable {

        /// How long the surface has to stay pressed before the lock engages,
        /// in seconds.
        public var holdDuration: TimeInterval

        public init(holdDuration: TimeInterval = 1.5) {
            self.holdDuration = holdDuration
        }
    }

    /// What an edge of the confirm button means to the hold.
    public enum Outcome: Equatable, Sendable {

        /// The mapping of the confirm button acts as usual.
        case pass

        /// The edge belongs to the hold: the mapping must not act on it.
        case consume

        /// A new press ended the lock: the left button goes up.
        case unlock
    }

    public var configuration: Configuration

    /// Whether press holds are recognised at all.
    public var isEnabled: Bool

    /// Whether the left button is locked down.
    public private(set) var isLocked = false

    /// Whether the press that is going on has already reached the duration.
    public private(set) var hasFired = false

    /// Whether the press that is going on is the one that ended the lock.
    private var consumed = false

    /// When the press that is going on began, or nil while none is.
    private var pressedAt: TimeInterval?

    public init(configuration: Configuration = Configuration(), isEnabled: Bool = true) {
        self.configuration = configuration
        self.isEnabled = isEnabled
    }

    /// Whether the edges of the confirm button must not reach its mapping.
    public var ownsButton: Bool { isLocked || hasFired || consumed }

    /// When the hold that is being timed fires; nil while none is timed.
    public var deadline: TimeInterval? {
        guard isEnabled, !isLocked, !hasFired, !consumed, let pressedAt else { return nil }
        return pressedAt + configuration.holdDuration
    }

    /// The surface went down.
    @discardableResult
    public mutating func press(at time: TimeInterval) -> Outcome {
        guard isEnabled else {
            // The switch went off while the lock was on: nothing may stay
            // pressed, so the lock ends here.
            guard isLocked else { return .pass }
            reset()
            return .unlock
        }
        if isLocked {
            // A new press ends the lock.  It is consumed, so that it neither
            // clicks nor starts another hold.
            isLocked = false
            hasFired = false
            consumed = true
            pressedAt = nil
            return .unlock
        }
        if consumed { return .consume }
        pressedAt = time
        hasFired = false
        return .pass
    }

    /// The surface came up.
    @discardableResult
    public mutating func release(at time: TimeInterval) -> Outcome {
        guard isEnabled else { return .pass }
        // The release of the press that locked the button must not lift it,
        // and neither may a release that arrives while the lock is on.
        let owns = consumed || hasFired || isLocked
        consumed = false
        hasFired = false
        pressedAt = nil
        return owns ? .consume : .pass
    }

    /// True when the press that is going on has been down long enough; the
    /// left button goes down and stays down from here on.
    @discardableResult
    public mutating func fireIfDue(at time: TimeInterval) -> Bool {
        guard isEnabled, !isLocked, !hasFired, !consumed, let pressedAt else { return false }
        guard time - pressedAt >= configuration.holdDuration else { return false }
        hasFired = true
        isLocked = true
        return true
    }

    /// Forgets everything: nothing stays pressed.
    public mutating func reset() {
        isLocked = false
        hasFired = false
        consumed = false
        pressedAt = nil
    }
}

/// The settings of the press hold.
///
/// On by default: pressing the surface and keeping it pressed is how a drag
/// is locked with one finger.
public struct TouchPressHoldSettings: Sendable, Equatable {

    /// Whether pressing the surface and holding it does anything at all.
    public var isEnabled: Bool

    /// How long the surface has to stay pressed, in seconds.
    public var holdDuration: TimeInterval

    public init(isEnabled: Bool = true, holdDuration: TimeInterval = 1.5) {
        self.isEnabled = isEnabled
        self.holdDuration = holdDuration
    }

    public static let defaults = TouchPressHoldSettings()
}

/// Reads and writes the press hold settings.
public enum TouchPressHoldSettingsStorage {

    public static let enabledKey = "mac-sir.touch.pressHoldToDrag"
    public static let durationKey = "mac-sir.touch.pressHoldDuration"

    public static func load(from defaults: UserDefaults = .standard) -> TouchPressHoldSettings {
        let stored = defaults.double(forKey: durationKey)
        let enabled = defaults.object(forKey: enabledKey) as? Bool ?? TouchPressHoldSettings.defaults.isEnabled
        return TouchPressHoldSettings(isEnabled: enabled,
                                      holdDuration: stored > 0 ? stored : TouchPressHoldSettings.defaults.holdDuration)
    }

    public static func save(_ settings: TouchPressHoldSettings, to defaults: UserDefaults = .standard) {
        defaults.set(settings.isEnabled, forKey: enabledKey)
        defaults.set(settings.holdDuration, forKey: durationKey)
    }
}

/// The press hold settings as an observable object.
public final class TouchPressHoldSettingsStore: ObservableObject {

    @Published public var settings: TouchPressHoldSettings {
        didSet { TouchPressHoldSettingsStorage.save(settings, to: defaults) }
    }

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        settings = TouchPressHoldSettingsStorage.load(from: defaults)
    }
}
