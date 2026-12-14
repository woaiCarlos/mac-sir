import Combine
import Foundation

/// The settings of the capture on demand.
public struct CaptureSettings: Sendable, Equatable {

    /// Whether the capture tool only runs while something needs it.
    ///
    /// On by default: the capture tool is what slows the Bluetooth
    /// controller down, and an upgrade must not keep it running.
    public var isOnDemand: Bool

    public init(isOnDemand: Bool = true) {
        self.isOnDemand = isOnDemand
    }
}

/// Reads and writes the capture settings.
public enum CaptureSettingsStorage {

    public static let onDemandKey = "mac-sir.capture.onDemand"

    public static func load(from defaults: UserDefaults = .standard) -> CaptureSettings {
        // On by default: the capture tool is what slows the Bluetooth
        // controller down, and an upgrade must not keep it running.
        CaptureSettings(isOnDemand: defaults.object(forKey: onDemandKey) == nil
                        ? true
                        : defaults.bool(forKey: onDemandKey))
    }

    public static func save(_ settings: CaptureSettings, to defaults: UserDefaults = .standard) {
        defaults.set(settings.isOnDemand, forKey: onDemandKey)
    }
}

/// The capture settings as an observable object, so the user interface can
/// bind to them.
public final class CaptureSettingsStore: ObservableObject {

    @Published public var settings: CaptureSettings {
        didSet { CaptureSettingsStorage.save(settings, to: defaults) }
    }

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        settings = CaptureSettingsStorage.load(from: defaults)
    }
}

/// Whether the capture tool has to run right now.
///
/// The daemon stays up; what it starts and stops is Apple's packetlogger,
/// which slows the Bluetooth controller down while it runs.  The app asks for
/// it only while something really needs it.
public struct CaptureDemandPolicy: Equatable, Sendable {

    /// The user wants the capture on demand (the default).
    public var isOnDemand: Bool
    /// A voice session is running or just ended.
    public var voiceSession: Bool
    /// The HCI panel is open: it shows live packets.
    public var hciPanelOpen: Bool
    /// MultitouchSupport delivers the touch surface.  When it does not, the
    /// capture is the only route the touch frames arrive over.
    public var multitouchAvailable: Bool

    public init(isOnDemand: Bool,
                voiceSession: Bool,
                hciPanelOpen: Bool,
                multitouchAvailable: Bool) {
        self.isOnDemand = isOnDemand
        self.voiceSession = voiceSession
        self.hciPanelOpen = hciPanelOpen
        self.multitouchAvailable = multitouchAvailable
    }

    public var wantsCapture: Bool {
        !isOnDemand || voiceSession || hciPanelOpen || !multitouchAvailable
    }
}
