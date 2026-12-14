import Combine
import Foundation

/// The phases of a live two finger scroll, as the application in front sees
/// them.
///
/// A scroll that carries phases is a gesture: it begins once, every frame of
/// the finger continues it, and exactly one frame ends it.  Measured on this
/// machine (2026-12-06, macOS 27.2.1): an application reads the phase from the
/// scroll phase field (99) of the event it receives, and the values of
/// `CGScrollPhase` arrive unchanged - 1 becomes `NSEventPhaseBegan` (0x1), 2
/// `NSEventPhaseChanged` (0x4), 4 `NSEventPhaseEnded` (0x8), 8
/// `NSEventPhaseCancelled` (0x10) and 128 `NSEventPhaseMayBegin` (0x20).  A
/// scroll event without that field is a wheel movement, not a gesture.
///
/// An earlier build of this project wrote the events without a phase because
/// the `NSEventPhase` bits were read as `began / changed / ended / cancelled`
/// in the order of `CGScrollPhase`; `changed` is in fact bit 2, so a `changed`
/// that arrived as 0x4 looked like an `ended`.  The mapping is one to one.
public struct ScrollGesture {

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

    /// How long the finger may rest before the gesture ends.
    ///
    /// A finger that rests sends frames without movement; the gesture has to
    /// end before the next movement, or the application in front would see a
    /// `changed` that never began.
    public static let restTimeout: TimeInterval = 0.25

    /// Whether a gesture is open.
    public private(set) var isOpen = false

    /// When the finger last moved.
    private var lastMove: TimeInterval?

    public init() {}

    /// The frames to post for one movement of the finger.
    ///
    /// A movement of less than a pixel keeps the gesture alive without
    /// posting anything: the remainder belongs to the next frame, and a
    /// gesture that is ended and begun again for every fraction of a pixel
    /// would stutter.
    ///
    /// The frame that begins a gesture carries no movement, the way a
    /// trackpad reports the moment the fingers land; the movement follows in
    /// the frame after it.
    public mutating func move(dx: Double, dy: Double, at time: TimeInterval) -> [Frame] {
        lastMove = time
        guard dx != 0 || dy != 0 else { return [] }
        guard isOpen else {
            isOpen = true
            return [Frame(dx: 0, dy: 0, phase: .began),
                    Frame(dx: dx, dy: dy, phase: .changed)]
        }
        return [Frame(dx: dx, dy: dy, phase: .changed)]
    }

    /// The frame that ends the gesture, or nil when none is open.
    public mutating func end() -> Frame? {
        guard isOpen else { return nil }
        isOpen = false
        lastMove = nil
        return Frame(dx: 0, dy: 0, phase: .ended)
    }

    /// The frame that cancels the gesture, or nil when none is open.
    ///
    /// A gesture that is interrupted - the contact is claimed by something
    /// else, or the remote goes away - is cancelled: an application may
    /// treat a cancelled gesture differently from one that simply ended.
    public mutating func cancel() -> Frame? {
        guard isOpen else { return nil }
        isOpen = false
        lastMove = nil
        return Frame(dx: 0, dy: 0, phase: .cancelled)
    }

    /// Ends the gesture when the finger has rested for longer than `timeout`.
    public mutating func rest(at time: TimeInterval,
                              timeout: TimeInterval = ScrollGesture.restTimeout) -> Frame? {
        guard isOpen, let lastMove, time - lastMove >= timeout else { return nil }
        return end()
    }
}

/// The settings of the phases of a live scroll.
///
/// They live on their own, not inside the pointer settings: those are part of
/// the exported configuration document, and a new field there would make
/// documents written by older builds unreadable.
public struct ScrollPhaseSettings: Sendable, Equatable {

    /// Whether a live scroll is posted as a two finger gesture.
    public var isEnabled: Bool

    public init(isEnabled: Bool = true) {
        self.isEnabled = isEnabled
    }

    public static let defaults = ScrollPhaseSettings()
}

/// Reads and writes the settings of the phases of a live scroll.
public enum ScrollPhaseSettingsStorage {

    public static let enabledKey = "mac-sir.scroll.phases"

    /// A build that never wrote the key gets the phases: that is what the
    /// strip at the top is for.  A choice the user made is kept, whichever it
    /// is.
    public static func load(from defaults: UserDefaults = .standard) -> ScrollPhaseSettings {
        guard defaults.object(forKey: enabledKey) != nil else { return .defaults }
        return ScrollPhaseSettings(isEnabled: defaults.bool(forKey: enabledKey))
    }

    public static func save(_ settings: ScrollPhaseSettings, to defaults: UserDefaults = .standard) {
        defaults.set(settings.isEnabled, forKey: enabledKey)
    }
}

/// The settings of the phases of a live scroll as an observable object.
public final class ScrollPhaseSettingsStore: ObservableObject {

    @Published public var settings: ScrollPhaseSettings {
        didSet { ScrollPhaseSettingsStorage.save(settings, to: defaults) }
    }

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        settings = ScrollPhaseSettingsStorage.load(from: defaults)
    }
}
