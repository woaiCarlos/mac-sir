import Combine
import CoreGraphics
import Foundation

/// Which way a swipe in the strip at the top went.
public enum TopSwipeDirection: String, Sendable, Equatable, CaseIterable {

    case left
    case right

    public var title: String {
        switch self {
        case .left: return L("向左")
        case .right: return L("向右")
        }
    }
}

/// The strip at the top of the touch surface.
///
/// A horizontal movement there scrolls horizontally, the way a two finger
/// horizontal swipe on a trackpad does, and a fast flick posts a real two
/// finger swipe on top of it - that gesture is what a browser turns into back
/// or forward, and a posted scroll event alone never is.
///
/// Which contacts belong to the strip is decided by `TouchRegionArbiter`: the
/// strip spans the whole width and overlaps the two side bands at the top
/// corners, so a contact that moves horizontally belongs to the strip and one
/// that moves vertically belongs to the side band.
public struct TopScrollStrip {

    /// The limits of the swipe, the ones the reference's top edge swipe uses.
    public enum Geometry {

        /// The horizontal travel a swipe needs, as a fraction of the surface.
        public static let minimumHorizontal: Double = 0.18

        /// The vertical travel a swipe may have, as a fraction of the surface.
        public static let maximumVertical: Double = 0.14

        /// The horizontal travel has to be more than this many times the
        /// vertical one.
        public static let horizontalDominance: Double = 1.5
    }

    /// How many pixels one surface length of finger travel scrolls.
    public var speed: Double

    /// How fast the finger has to move for the swipe to count, in surface
    /// lengths per second: 18% of the surface at 2 a second is 0.09 seconds.
    public var swipeSpeed: Double

    private var tracker = TouchTracker()
    /// Where the contact started and when, for the swipe.
    private var start: CGPoint?
    private var startTime: TimeInterval = 0
    /// The swipe that qualified and has not been taken yet.
    private var pendingSwipe: TopSwipeDirection?

    public init(speed: Double = TopScrollStripSettings.defaultSpeed,
                swipeSpeed: Double = TopScrollStripSettings.defaultSwipeSpeed) {
        self.speed = speed
        self.swipeSpeed = swipeSpeed
    }

    /// The horizontal scroll of this frame in pixels, or nil when the frame
    /// carries no movement along the first axis or the swipe has already
    /// fired.
    ///
    /// The axis switches of the pointer apply here as well, so the surface
    /// scrolls the way the pointer would move.
    public mutating func scroll(for frame: TouchFrame,
                                at timestamp: TimeInterval,
                                settings: PointerSettings,
                                continues: Bool = false) -> Double? {
        guard let contact = frame.primary else {
            reset()
            return nil
        }
        let position = CGPoint(x: contact.horizontal, y: contact.vertical)
        let movement = tracker.movement(for: frame, at: timestamp,
                                        settings: settings.bandTracking,
                                        continues: continues)
        if tracker.startsNewGesture {
            start = position
            startTime = timestamp
            pendingSwipe = nil
        }
        guard let movement else { return nil }

        // A fast, mostly horizontal travel over the whole contact is a swipe:
        // the browser turns the gesture into back or forward, so the scroll
        // stops here and the gesture is posted instead.
        if pendingSwipe == nil, let origin = start {
            let dx = Double(position.x - origin.x)
            let dy = Double(position.y - origin.y)
            let needed = TopScrollStripSettings.clampSwipeSpeed(swipeSpeed)
            if abs(dx) >= Geometry.minimumHorizontal,
               abs(dy) <= Geometry.maximumVertical,
               abs(dx) > Geometry.horizontalDominance * abs(dy),
               timestamp - startTime <= abs(dx) / needed {
                pendingSwipe = dx > 0 ? .right : .left
                return nil
            }
        }
        guard pendingSwipe == nil else { return nil }

        var dx = settings.swapAxes ? movement.dy : movement.dx
        let inverted = settings.swapAxes ? settings.invertVertical : settings.invertHorizontal
        if inverted {
            dx = -dx
        }
        if settings.edgeScrollInvert {
            dx = -dx
        }
        guard dx != 0 else { return nil }
        return dx * speed
    }

    /// The swipe that just qualified, if any; it fires once per contact.
    public mutating func takeSwipe() -> TopSwipeDirection? {
        defer { pendingSwipe = nil }
        return pendingSwipe
    }

    /// Forgets the contact, so the next frame starts a new one.
    public mutating func reset() {
        tracker.reset()
        start = nil
        pendingSwipe = nil
    }
}

/// The settings of the strip at the top.
///
/// Stored on their own, not inside the pointer settings: those are part of the
/// exported configuration document, and a new field there would make documents
/// written by older builds unreadable.
public struct TopScrollStripSettings: Sendable, Equatable {

    /// Whether the strip is switched on.
    public var isEnabled: Bool

    /// How many pixels one surface length of finger travel scrolls.
    public var speed: Double

    /// How fast the finger has to move for the swipe to count, in surface
    /// lengths per second.
    public var swipeSpeed: Double

    /// Whether the swipe is sent as the keyboard shortcut ⌘+← / ⌘+→ instead
    /// of a real two finger swipe.
    ///
    /// A scroll event carries the phases of a two finger scroll, but a
    /// navigation swipe is a different event, so a real one needs the private
    /// HIDEvent of `MultitouchSwipe`; the shortcuts are public API and every
    /// browser, Finder and Preview knows them.
    public var useShortcut: Bool

    /// The scroll speeds the settings window offers.
    public static let speedRange: ClosedRange<Double> = 200...4000

    /// The swipe speeds the settings window offers.
    public static let swipeSpeedRange: ClosedRange<Double> = 1...8

    /// The scroll speed a build starts with.
    public static let defaultSpeed: Double = 1200

    /// The swipe speed a build starts with: 18% of the surface in 0.09
    /// seconds.
    public static let defaultSwipeSpeed: Double = 2

    /// Off by default: the top edge swipe of the reference never begins in
    /// a configuration that has no mapping for it, so the pointer owns the
    /// whole height of the surface there.
    public init(isEnabled: Bool = false,
                speed: Double = TopScrollStripSettings.defaultSpeed,
                swipeSpeed: Double = TopScrollStripSettings.defaultSwipeSpeed,
                useShortcut: Bool = true) {
        self.isEnabled = isEnabled
        self.speed = speed
        self.swipeSpeed = swipeSpeed
        self.useShortcut = useShortcut
    }

    public static let defaults = TopScrollStripSettings()

    public var clampedSpeed: Double { Self.clamp(speed, to: Self.speedRange) }

    public var clampedSwipeSpeed: Double { Self.clampSwipeSpeed(swipeSpeed) }

    static func clamp(_ value: Double, to range: ClosedRange<Double>) -> Double {
        min(max(value, range.lowerBound), range.upperBound)
    }

    static func clampSwipeSpeed(_ value: Double) -> Double {
        clamp(value, to: swipeSpeedRange)
    }
}

/// Reads and writes the settings of the strip at the top.
///
/// The switch and the swipe speed keep the keys they had when the strip still
/// posted a discrete swipe, so a choice the user made is not lost; the scroll
/// speed has a key of its own because what it means is new.
public enum TopScrollStripStorage {

    public static let enabledKey = "mac-sir.touch.topSwipeEnabled"
    public static let swipeSpeedKey = "mac-sir.touch.topSwipeSpeed"
    public static let speedKey = "mac-sir.touch.topScrollSpeed"
    public static let useShortcutKey = "mac-sir.touch.topSwipeUseShortcut"
    /// The top edge swipe of the reference never begins without a mapping for
    /// it, so the pointer owns the whole height of the surface; adopted once,
    /// so a choice made afterwards is never overwritten.
    public static let parityMigrationKey = "mac-sir.touch.topStripOffForOriginalParity"

    public static func load(from defaults: UserDefaults = .standard) -> TopScrollStripSettings {
        var settings = TopScrollStripSettings.defaults
        if defaults.object(forKey: enabledKey) != nil {
            settings.isEnabled = defaults.bool(forKey: enabledKey)
        }
        if !defaults.bool(forKey: parityMigrationKey) {
            defaults.set(true, forKey: parityMigrationKey)
            settings.isEnabled = false
        }
        if defaults.object(forKey: speedKey) != nil {
            settings.speed = defaults.double(forKey: speedKey)
        }
        if defaults.object(forKey: swipeSpeedKey) != nil {
            settings.swipeSpeed = defaults.double(forKey: swipeSpeedKey)
        }
        if defaults.object(forKey: useShortcutKey) != nil {
            settings.useShortcut = defaults.bool(forKey: useShortcutKey)
        }
        return settings
    }

    public static func save(_ settings: TopScrollStripSettings, to defaults: UserDefaults = .standard) {
        defaults.set(settings.isEnabled, forKey: enabledKey)
        defaults.set(settings.clampedSpeed, forKey: speedKey)
        defaults.set(settings.clampedSwipeSpeed, forKey: swipeSpeedKey)
        defaults.set(settings.useShortcut, forKey: useShortcutKey)
    }
}

/// The settings of the strip as an observable object.
public final class TopScrollStripStore: ObservableObject {

    @Published public var settings: TopScrollStripSettings {
        didSet { TopScrollStripStorage.save(settings, to: defaults) }
    }

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        settings = TopScrollStripStorage.load(from: defaults)
    }
}
