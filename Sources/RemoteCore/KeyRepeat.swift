import Foundation

/// Repeats a key that is held down, the way the keyboard of the Mac does.
///
/// A posted key down is a single event: the system repeats the keys of real
/// hardware, not the ones an application posts.  A 直接映射 that holds a key
/// therefore has to repeat it itself, or a held arrow key moves one step and
/// stops.
public struct KeyRepeatDriver {

    /// How long a key is held before it repeats, and how fast.
    public struct Configuration: Sendable, Equatable {

        /// The time a key has to be held before the first repeat.
        public var initialDelay: TimeInterval
        /// The time between two repeats.
        public var interval: TimeInterval

        public init(initialDelay: TimeInterval = 25.0 / 60.0,
                    interval: TimeInterval = 6.0 / 60.0) {
            self.initialDelay = initialDelay
            self.interval = interval
        }

        /// The settings of the system: `InitialKeyRepeat` and `KeyRepeat` of
        /// the global domain are in sixtieths of a second.
        public static func system(from defaults: UserDefaults = .standard) -> Configuration {
            let initial = defaults.object(forKey: "InitialKeyRepeat") as? Double ?? 25
            let interval = defaults.object(forKey: "KeyRepeat") as? Double ?? 6
            return Configuration(initialDelay: max(initial, 1) / 60.0,
                                 interval: max(interval, 1) / 60.0)
        }
    }

    /// Whether an action repeats at all: only a key does.
    public static func repeats(_ action: RemoteAction) -> Bool {
        switch action {
        case .key, .shortcut: return true
        default: return false
        }
    }

    public var configuration: Configuration

    private var held: RemoteAction?
    private var nextFire: TimeInterval?

    public init(configuration: Configuration = .system()) {
        self.configuration = configuration
    }

    /// Whether a key is held and waiting to repeat.
    public var isRepeating: Bool { held != nil }

    /// The action that is held, for the log.
    public var heldAction: RemoteAction? { held }

    /// Starts repeating a key that went down at `time`.
    ///
    /// Anything that is not a key is ignored: a held mouse button or media
    /// key does not repeat.
    public mutating func begin(_ action: RemoteAction, at time: TimeInterval) {
        guard Self.repeats(action) else { return }
        held = action
        nextFire = time + configuration.initialDelay
    }

    /// Stops repeating a key; false when it was not the one held.
    @discardableResult
    public mutating func end(_ action: RemoteAction) -> Bool {
        guard held == action else { return false }
        held = nil
        nextFire = nil
        return true
    }

    /// Stops whatever is held.
    public mutating func endAll() {
        held = nil
        nextFire = nil
    }

    /// The key to repeat at this moment, or nil.
    public mutating func tick(at time: TimeInterval) -> RemoteAction? {
        guard let action = held, let next = nextFire, time >= next else { return nil }
        // Catch up without a burst when the timer was late.
        var fire = next
        while fire + configuration.interval <= time {
            fire += configuration.interval
        }
        nextFire = fire + configuration.interval
        return action
    }
}
