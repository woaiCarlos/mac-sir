import Combine
import Foundation

/// Which top corner of the touch surface a press started in.
public enum TouchCorner: String, Sendable, Equatable {
    case topLeft
    case topRight
}

/// The independent mapping of the two top corners of the touch surface.
///
/// The reference maps the top left and the top right corner of the A1962
/// surface separately: a press that starts there does the action of that
/// corner, and every other press stays the confirm button and the drag.
public struct TouchCornerSettings: Codable, Sendable, Equatable {

    /// Whether a press in a corner does its own action.
    public var isEnabled: Bool

    /// How wide and how tall each corner is, as a fraction of the surface.
    public var width: Double

    /// What a press in the top left corner does.
    public var left: GestureMapping

    /// What a press in the top right corner does.
    public var right: GestureMapping

    public init(isEnabled: Bool = false,
                width: Double = 0.25,
                left: GestureMapping = GestureMapping(delivery: .hold),
                right: GestureMapping = GestureMapping(delivery: .hold)) {
        self.isEnabled = isEnabled
        self.width = width
        self.left = left
        self.right = right
    }

    public static let defaults = TouchCornerSettings()

    /// The smallest and largest corner the UI offers.
    public static let range: ClosedRange<Double> = 0.05...0.5

    /// The corner size clamped into the range the UI offers.
    public var clampedWidth: Double {
        min(max(width, Self.range.lowerBound), Self.range.upperBound)
    }

    /// The corner a contact is in, or nil when it is not in one.
    ///
    /// The top of the surface is the high end of the second axis, the same
    /// end the top band of the edge scroll uses.
    public func corner(for contact: TouchContact) -> TouchCorner? {
        let size = clampedWidth
        guard contact.vertical >= 1 - size else { return nil }
        if contact.horizontal <= size { return .topLeft }
        if contact.horizontal >= 1 - size { return .topRight }
        return nil
    }

    /// What a press in a corner does.
    public func mapping(for corner: TouchCorner) -> GestureMapping {
        switch corner {
        case .topLeft: return left
        case .topRight: return right
        }
    }

    /// Whether a press that starts in this corner does the corner's own
    /// action instead of the confirm button's.
    ///
    /// A corner without an action takes nothing over: the press stays the
    /// confirm button's own, and a contact that starts there is an ordinary
    /// one - it moves the pointer, scrolls and taps like every other.
    public func takesOver(_ corner: TouchCorner) -> Bool {
        isEnabled && !mapping(for: corner).isEmpty
    }

    /// The corner a contact belongs to, or nil when no corner takes it over.
    public func owningCorner(for contact: TouchContact) -> TouchCorner? {
        guard let corner = corner(for: contact), takesOver(corner) else { return nil }
        return corner
    }
}

/// Reads and writes the corner mapping.
///
/// Stored on its own, not inside the mapping: the mapping is part of the
/// exported configuration document, and a new field there would make old
/// exports unreadable.
public enum TouchCornerStorage {

    public static let key = "mac-sir.touch.corners"

    public static func load(from defaults: UserDefaults = .standard) -> TouchCornerSettings {
        guard let data = defaults.data(forKey: key),
              let settings = try? JSONDecoder().decode(TouchCornerSettings.self, from: data) else {
            return .defaults
        }
        return settings
    }

    public static func save(_ settings: TouchCornerSettings, to defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(settings) else { return }
        defaults.set(data, forKey: key)
    }
}

/// The corner mapping as an observable object.
public final class TouchCornerSettingsStore: ObservableObject {

    @Published public var settings: TouchCornerSettings {
        didSet { TouchCornerStorage.save(settings, to: defaults) }
    }

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        settings = TouchCornerStorage.load(from: defaults)
    }
}
