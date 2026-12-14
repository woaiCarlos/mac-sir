import AppKit
import Combine
import RemoteCore

/// Keeps the A1962 remote awake, when the user asked for it.
///
/// The reference sets `InertialSensorState` on the `AppleEmbeddedBluetoothSensors`
/// service; on this machine that neither stops the remote from dropping its
/// Bluetooth link nor leaves the touch registration alone, so the keep awake here
/// writes to the remote every sixty seconds instead (see `RemoteKeepAlivePolicy`;
/// the sixty second interval was not measured again).
@MainActor
final class RemoteKeepAwake: ObservableObject {

    @Published var isEnabled: Bool {
        didSet {
            RemoteKeepAwakeSettingsStorage.save(RemoteKeepAwakeSettings(isEnabled: isEnabled), to: defaults)
            apply()
        }
    }

    /// The product ids of the remotes that are open right now.
    @Published var connectedProductIDs: [Int] = [] {
        didSet { apply() }
    }

    /// False while the screen sleeps: the remote may sleep then.
    @Published var screenIsAwake = true {
        didSet { apply() }
    }

    @Published private(set) var isActive = false

    /// Writes to the remote; set by the app.
    var ping: (() -> Void)?

    private let defaults: UserDefaults
    private lazy var controller = RemoteKeepAliveController(writer: { [weak self] in
        self?.ping?()
    })

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        isEnabled = RemoteKeepAwakeSettingsStorage.load(from: defaults).isEnabled
    }

    /// What the settings window shows next to the switch.
    var statusText: String {
        if !isEnabled { return L("未启用") }
        if !connectedProductIDs.contains(Int(RemoteSensorKeepAwakePolicy.supportedProductID)) {
            return L("需要连上二代 A1962（0x026D）")
        }
        if !screenIsAwake { return L("屏幕休眠中，遥控器可以休眠") }
        return isActive ? L("保持唤醒中（每 30 秒写一次）") : L("未启动")
    }

    /// Starts or stops the pings.
    func apply() {
        let wanted = RemoteKeepAlivePolicy.isRequested(settingEnabled: isEnabled,
                                                        hasStopped: false,
                                                        connectedProductIDs: connectedProductIDs,
                                                        screenIsAwake: screenIsAwake)
        if wanted {
            if !controller.isRunning { controller.start() }
        } else {
            controller.stop()
        }
        isActive = controller.isRunning
    }

    /// Stops the pings, for example when the app quits.
    func stop() {
        controller.stop()
        isActive = false
    }
}
