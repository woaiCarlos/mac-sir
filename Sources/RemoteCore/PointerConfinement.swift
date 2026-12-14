import Combine
import CoreGraphics
import Foundation

/// Keeps the pointer on the screen it is on.
///
/// The remote moves the pointer by a relative amount, so a finger that keeps
/// moving in one direction walks the pointer off the screen it started on.
/// Every click and scroll then lands on whatever is under the pointer on the
/// other screen, which looks like a dead remote to someone who is looking at
/// the first one.
public enum PointerConfinement {

    /// The point, kept inside `bounds` with a one point margin, so the pointer
    /// never sits exactly on an edge and cannot be pushed across it.
    public static func clamp(_ point: CGPoint, to bounds: CGRect) -> CGPoint {
        guard bounds.width > 2, bounds.height > 2 else { return point }
        return CGPoint(x: min(max(point.x, bounds.minX + 1), bounds.maxX - 1),
                       y: min(max(point.y, bounds.minY + 1), bounds.maxY - 1))
    }

    /// The bounds of the display that carries `point`, or nil when no display
    /// does.
    public static func displayBounds(containing point: CGPoint) -> CGRect? {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else { return nil }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &ids, &count) == .success else { return nil }
        for id in ids.prefix(Int(count)) {
            let bounds = CGDisplayBounds(id)
            if bounds.contains(point) { return bounds }
        }
        return nil
    }

    /// The point a movement from `origin` ends at, kept on the display
    /// `origin` is on.  A point that is not on any display is left alone.
    public static func confine(_ point: CGPoint, from origin: CGPoint) -> CGPoint {
        guard let bounds = displayBounds(containing: origin) else { return point }
        return clamp(point, to: bounds)
    }
}

/// The settings of the pointer confinement.
///
/// Stored on their own, not inside the pointer settings: those are part of the
/// exported configuration document, and a new field there would make
/// documents written by older builds unreadable.
public struct PointerConfinementSettings: Sendable, Equatable {

    /// Whether the pointer stays on the screen it is on.
    public var isEnabled: Bool

    public init(isEnabled: Bool = true) {
        self.isEnabled = isEnabled
    }

    public static let defaults = PointerConfinementSettings()
}

/// Reads and writes the settings of the pointer confinement.
public enum PointerConfinementStorage {

    public static let enabledKey = "mac-sir.pointer.confineToDisplay"

    public static func load(from defaults: UserDefaults = .standard) -> PointerConfinementSettings {
        guard defaults.object(forKey: enabledKey) != nil else { return .defaults }
        return PointerConfinementSettings(isEnabled: defaults.bool(forKey: enabledKey))
    }

    public static func save(_ settings: PointerConfinementSettings, to defaults: UserDefaults = .standard) {
        defaults.set(settings.isEnabled, forKey: enabledKey)
    }
}

/// The settings of the pointer confinement as an observable object.
public final class PointerConfinementStore: ObservableObject {

    @Published public var settings: PointerConfinementSettings {
        didSet { PointerConfinementStorage.save(settings, to: defaults) }
    }

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        settings = PointerConfinementStorage.load(from: defaults)
    }
}
