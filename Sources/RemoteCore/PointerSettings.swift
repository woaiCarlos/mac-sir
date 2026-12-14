import Foundation
import Combine

/// Which end of the second axis of the surface carries the scroll band.
///
/// Which physical edge that really is has **not** been verified on the
/// remote: the two axes of the touch report have never been matched against
/// the screen, which is why the pointer has an "invert" and a "swap" switch
/// as well.  The setting lets the user put the band where it feels right.
public enum EdgeScrollEdge: String, Sendable, Equatable, Codable, CaseIterable {
    case top
    case bottom

    public var title: String {
        switch self {
        case .top: return L("上边缘")
        case .bottom: return L("下边缘")
        }
    }
}

/// How the touch surface of the remote drives the pointer.
///
/// The settings are persisted in the user defaults, so they survive a
/// restart of the app.
public struct PointerSettings: Equatable, Sendable, Codable {

    /// Whether the touch surface moves the pointer at all.
    public var isEnabled: Bool

    /// How far the pointer travels when the finger crosses the whole
    /// surface, in points.
    public var speed: Double

    /// Whether the second axis grows upwards.
    ///
    /// The screen y axis grows downwards while the second axis of the
    /// remote grows with the raw value of the report, so the delta is
    /// negated by default.  Which of the two directions the remote really
    /// uses has not been verified on hardware, which is why the setting is
    /// exposed to the user.
    public var invertVertical: Bool

    /// Whether the first axis grows to the left.
    ///
    /// The two switches together (swap and invert) only cover half of the
    /// eight possible orientations; this one completes the set, so the
    /// calibration wizard can describe every orientation of the surface.
    public var invertHorizontal: Bool

    /// Whether the two axes of the report are swapped.
    ///
    /// Which axis of the report is the horizontal one has not been
    /// verified on hardware either, so the user can flip them.
    public var swapAxes: Bool


    /// The largest distance the finger may travel between two frames, as a
    /// fraction of the surface.
    ///
    /// A real movement needs many frames to cross the surface, so a single
    /// frame never covers much of it.  A frame that jumps much further is
    /// not a movement and is dropped instead of teleporting the pointer.
    ///
    /// Two kinds of jumps were measured on the real remote:
    ///
    ///   * the first frame of a new gesture, after the finger was lifted
    ///     (the stream pauses), which jumps 0.39 to 0.53,
    ///   * a contact that is re-acquired in the middle of a gesture, when
    ///     the finger leaves the sensing area: the reported position is
    ///     out of range and then jumps by up to 0.96.
    ///
    /// Inside a gesture 99 % of the frames move less than 0.1 of the
    /// surface and 99.9 % less than 0.37, so 0.15 catches every jump that
    /// was observed and costs almost no real movement.
    public var maxStep: Double

    /// How long the stream may pause before the next frame counts as the
    /// start of a new gesture, in seconds.
    ///
    /// The remote streams at about 60 Hz while a finger is on the surface
    /// and stops when the finger is lifted, so a pause means a new
    /// gesture.  Measured on the real remote: the longest gap inside one
    /// gesture was 0.045 s.
    public var gestureTimeout: Double

    /// Whether a finger inside the edge band scrolls instead of moving the
    /// pointer.
    ///
    /// The A1962 reports a second contact for a finger near the edge, but
    /// that contact is not a second finger (see the two contact evidence:
    /// its position is out of range in every frame), so a two finger scroll
    /// is not available.  The band is the single finger alternative.
    public var edgeScrollEnabled: Bool

    /// Which end of the second axis carries the scroll band.
    public var edgeScrollEdge: EdgeScrollEdge

    /// How much of the surface the scroll band covers, as a fraction.
    public var edgeScrollWidth: Double

    /// How far one crossing of the whole surface scrolls, in pixels.
    public var edgeScrollSpeed: Double

    /// Whether the scroll direction is flipped.
    ///
    /// The direction has not been verified on the remote either, so the
    /// switch is there to fix it without a rebuild.
    public var edgeScrollInvert: Bool

    /// Whether a long press of a button whose long press action is a mouse
    /// button holds that mouse button down and turns the touch surface into
    /// a drag until the remote button is released.
    public var dragLockEnabled: Bool

    public init(isEnabled: Bool = true,
                speed: Double = 1200,
                invertVertical: Bool = true,
                invertHorizontal: Bool = false,
                swapAxes: Bool = false,
                maxStep: Double = PointerSettings.fixedMaxStep,
                gestureTimeout: Double = PointerSettings.fixedGestureTimeout,
                edgeScrollEnabled: Bool = false,
                edgeScrollEdge: EdgeScrollEdge = .top,
                edgeScrollWidth: Double = 0.14,
                edgeScrollSpeed: Double = 1600,
                edgeScrollInvert: Bool = false,
                dragLockEnabled: Bool = false) {
        self.isEnabled = isEnabled
        self.speed = speed
        self.invertVertical = invertVertical
        self.invertHorizontal = invertHorizontal
        self.swapAxes = swapAxes
        self.maxStep = maxStep
        self.gestureTimeout = gestureTimeout
        self.edgeScrollEnabled = edgeScrollEnabled
        self.edgeScrollEdge = edgeScrollEdge
        self.edgeScrollWidth = edgeScrollWidth
        self.edgeScrollSpeed = edgeScrollSpeed
        self.edgeScrollInvert = edgeScrollInvert
        self.dragLockEnabled = dragLockEnabled
    }

    /// The smallest and largest speed the UI offers.
    public static let speedRange: ClosedRange<Double> = 200...4000
    /// The smallest and largest single step the UI offers.
    public static let maxStepRange: ClosedRange<Double> = 0.05...1
    /// The smallest and largest gesture pause the UI offers.
    public static let gestureTimeoutRange: ClosedRange<Double> = 0.05...0.5
    /// The smallest and largest scroll band the UI offers.
    public static let edgeScrollWidthRange: ClosedRange<Double> = 0.05...0.4
    /// The smallest and largest scroll speed the UI offers.
    public static let edgeScrollSpeedRange: ClosedRange<Double> = 200...4000


    /// The largest movement a frame may carry.
    ///
    /// 1.0 - the whole surface - is what the user had, and it is the value the
    /// pointer runs with again: a frame that is dropped as a jump loses its
    /// movement for good, so the pointer ends up behind the finger, and at 0.15
    /// that happened often enough to be felt as drift.  The counters of
    /// `TouchTracker.droppedJumps` show how many frames a smaller limit would
    /// drop.
    public static let fixedMaxStep: Double = 1.0

    /// The longest pause inside one gesture.  The longest gap measured inside
    /// one gesture was 0.045 s, so 0.12 leaves room for the jitter of the
    /// capture route; at 0.05 a single hiccup split the gesture, which froze
    /// the pointer for a frame and re-armed the dead zone.
    public static let fixedGestureTimeout: Double = 0.12

    public static let defaults = PointerSettings()

    /// The speed clamped into the range the UI offers.
    public var clampedSpeed: Double {
        min(max(speed, Self.speedRange.lowerBound), Self.speedRange.upperBound)
    }


    /// The single step limit clamped into the range the UI offers.
    public var clampedMaxStep: Double {
        min(max(maxStep, Self.maxStepRange.lowerBound), Self.maxStepRange.upperBound)
    }

    /// The gesture pause clamped into the range the UI offers.
    public var clampedGestureTimeout: Double {
        min(max(gestureTimeout, Self.gestureTimeoutRange.lowerBound), Self.gestureTimeoutRange.upperBound)
    }

    /// The scroll band clamped into the range the UI offers.
    /// The distance from the centre of the first axis at which the side band
    /// begins: what is left of the half once the width of the band is taken
    /// off, clamped the way the reference clamps a1962RingEdgeDistance.
    public var clampedRingEdgeDistance: Double {
        EdgeScroll.clampedEdgeDistance(0.5 - clampedEdgeScrollWidth)
    }

    public var clampedEdgeScrollWidth: Double {
        min(max(edgeScrollWidth, Self.edgeScrollWidthRange.lowerBound),
            Self.edgeScrollWidthRange.upperBound)
    }

    /// The scroll speed clamped into the range the UI offers.
    public var clampedEdgeScrollSpeed: Double {
        min(max(edgeScrollSpeed, Self.edgeScrollSpeedRange.lowerBound),
            Self.edgeScrollSpeedRange.upperBound)
    }

    /// A copy with every value inside the range the settings window offers.
    ///
    /// An imported configuration may come from another build or from a hand
    /// edited file, so it is clamped before it is applied.
    public var clamped: PointerSettings {
        var copy = self
        copy.speed = clampedSpeed
        // The three robustness values are constants: an imported document must
        // not be able to bring back the ones that made the pointer stutter.
        copy.maxStep = Self.fixedMaxStep
        copy.gestureTimeout = Self.fixedGestureTimeout
        copy.edgeScrollWidth = clampedEdgeScrollWidth
        copy.edgeScrollSpeed = clampedEdgeScrollSpeed
        return copy
    }

    /// The largest movement a frame may carry.
    ///
    /// The limit is the same for every frame, it does not grow with the
    /// interval between two frames: a frame that arrives late may carry a
    /// genuine movement, but it may also be the frame where the finger
    /// landed again after a short pause, and that one must not move the
    /// pointer at all.
    public var allowedStep: Double { clampedMaxStep }

    /// The largest step a frame may carry in a scroll band, as a fraction of
    /// the surface.
    ///
    /// A band exists for fast swipes, so it does not share the jump limit of
    /// the pointer: with the smallest limit the pointer offers (0.05) every
    /// frame of a swipe that crosses the surface in less than a third of a
    /// second is dropped as a jump, and the band does not move at all.  A
    /// contact that is re-acquired in the middle of a gesture jumps by up to
    /// 0.96 of the surface, and 99.9% of the real frames stay below 0.37, so
    /// 0.4 lets every real swipe through and still drops the teleports.
    public static let bandStepLimit: Double = 0.4

    /// How long the stream may pause before the next frame counts as a new
    /// contact in a scroll band: the default of the pointer, so a hiccup of
    /// a few frames does not split a swipe in two.
    public static let bandGestureTimeout: TimeInterval = 0.12

    /// The settings a scroll band tracks its own contact with.
    public var bandTracking: PointerSettings {
        var copy = self
        copy.maxStep = Self.bandStepLimit
        copy.gestureTimeout = Self.bandGestureTimeout
        return copy
    }
}

/// Reads and writes the pointer settings in the user defaults.
public enum PointerSettingsStorage {

    private static let enabledKey = "mac-sir.pointer.enabled"
    private static let speedKey = "mac-sir.pointer.speed"
    private static let invertKey = "mac-sir.pointer.invertVertical"
    private static let invertHorizontalKey = "mac-sir.pointer.invertHorizontal"
    private static let swapKey = "mac-sir.pointer.swapAxes"
    private static let maxStepKey = "mac-sir.pointer.maxStep"
    private static let gestureTimeoutKey = "mac-sir.pointer.gestureTimeout"
    private static let edgeScrollEnabledKey = "mac-sir.pointer.edgeScrollEnabled"
    private static let edgeScrollEdgeKey = "mac-sir.pointer.edgeScrollEdge"
    private static let edgeScrollWidthKey = "mac-sir.pointer.edgeScrollWidth"
    private static let edgeScrollSpeedKey = "mac-sir.pointer.edgeScrollSpeed"
    private static let edgeScrollInvertKey = "mac-sir.pointer.edgeScrollInvert"
    private static let dragLockKey = "mac-sir.pointer.dragLock"
    /// The side band is the ring of the reference, whose geometry comes from
    /// the edge distance the reference implementation has stored.  Adopted once.
    private static let ringGeometryMigrationKey = "mac-sir.pointer.ringGeometryFromLegacy"

    // The exponent of the pointer curve and the smoothing used to live here
    // (mac-sir.pointer.curve / mac-sir.pointer.smoothing).  The pointer
    // now runs on the acceleration curve of the trackpad and reads neither, so
    // a value that is still stored is left alone.

    public static func load(from defaults: UserDefaults = .standard) -> PointerSettings {
        var settings = PointerSettings.defaults
        if defaults.object(forKey: enabledKey) != nil {
            settings.isEnabled = defaults.bool(forKey: enabledKey)
        }
        if defaults.object(forKey: speedKey) != nil {
            settings.speed = min(max(defaults.double(forKey: speedKey),
                                      PointerSettings.speedRange.lowerBound),
                                  PointerSettings.speedRange.upperBound)
        }
        if defaults.object(forKey: invertKey) != nil {
            settings.invertVertical = defaults.bool(forKey: invertKey)
        }
        if defaults.object(forKey: invertHorizontalKey) != nil {
            settings.invertHorizontal = defaults.bool(forKey: invertHorizontalKey)
        }
        if defaults.object(forKey: swapKey) != nil {
            settings.swapAxes = defaults.bool(forKey: swapKey)
        }
        // The step limit and the gesture pause are constants (see
        // fixedMaxStep / fixedGestureTimeout): a stored value is no longer
        // read, so the ones that made the pointer stutter cannot come back.
        if defaults.object(forKey: edgeScrollEnabledKey) != nil {
            settings.edgeScrollEnabled = defaults.bool(forKey: edgeScrollEnabledKey)
        }
        // The band at the other end of the second axis was dropped: a stored
        // "bottom" is migrated to the top band, so an old configuration keeps
        // working and the picker is gone.
        settings.edgeScrollEdge = .top
        if defaults.object(forKey: edgeScrollWidthKey) != nil {
            settings.edgeScrollWidth = min(max(defaults.double(forKey: edgeScrollWidthKey),
                                              PointerSettings.edgeScrollWidthRange.lowerBound),
                                          PointerSettings.edgeScrollWidthRange.upperBound)
        }
        // The side band is the ring of the reference: its geometry comes from
        // the edge distance the reference implementation has stored, and this app keeps
        // the width of the band, which is what is left of the half.  Adopted
        // once, so a width chosen afterwards is never overwritten.
        if defaults === UserDefaults.standard, !defaults.bool(forKey: ringGeometryMigrationKey) {
            // The marker is set only when the preferences of the reference
            // could be read: a read that fails must not close the door, the
            // next start tries again.
            if let values = OriginalPointerImport.read() {
                defaults.set(true, forKey: ringGeometryMigrationKey)
                if let edge = values.ringEdgeDistance {
                    settings.edgeScrollWidth = min(max(0.5 - EdgeScroll.clampedEdgeDistance(edge),
                                                       PointerSettings.edgeScrollWidthRange.lowerBound),
                                                   PointerSettings.edgeScrollWidthRange.upperBound)
                }
            }
        }
        if defaults.object(forKey: edgeScrollSpeedKey) != nil {
            settings.edgeScrollSpeed = min(max(defaults.double(forKey: edgeScrollSpeedKey),
                                              PointerSettings.edgeScrollSpeedRange.lowerBound),
                                          PointerSettings.edgeScrollSpeedRange.upperBound)
        }
        if defaults.object(forKey: edgeScrollInvertKey) != nil {
            settings.edgeScrollInvert = defaults.bool(forKey: edgeScrollInvertKey)
        }
        if defaults.object(forKey: dragLockKey) != nil {
            settings.dragLockEnabled = defaults.bool(forKey: dragLockKey)
        }
        return settings
    }

    public static func save(_ settings: PointerSettings, to defaults: UserDefaults = .standard) {
        defaults.set(settings.isEnabled, forKey: enabledKey)
        defaults.set(settings.clampedSpeed, forKey: speedKey)
        defaults.set(settings.invertVertical, forKey: invertKey)
        defaults.set(settings.invertHorizontal, forKey: invertHorizontalKey)
        defaults.set(settings.swapAxes, forKey: swapKey)
        defaults.set(settings.edgeScrollEnabled, forKey: edgeScrollEnabledKey)
        defaults.set(settings.edgeScrollEdge.rawValue, forKey: edgeScrollEdgeKey)
        defaults.set(settings.clampedEdgeScrollWidth, forKey: edgeScrollWidthKey)
        defaults.set(settings.clampedEdgeScrollSpeed, forKey: edgeScrollSpeedKey)
        defaults.set(settings.edgeScrollInvert, forKey: edgeScrollInvertKey)
        defaults.set(settings.dragLockEnabled, forKey: dragLockKey)
    }
}

/// The pointer settings as an observable object, so the user interface can
/// bind to them.
public final class PointerSettingsStore: ObservableObject {

    @Published public var settings: PointerSettings {
        didSet { PointerSettingsStorage.save(settings) }
    }

    public init() {
        settings = PointerSettingsStorage.load()
    }
}
