import AppKit
import ServiceManagement
import RemoteCore

/// Registers the app as a login item.
///
/// SMAppService.mainApp is the public way to do this: it needs no helper
/// application and no privileged tool, only a signed app bundle.
@MainActor
final class LaunchAtLogin: ObservableObject {

    @Published private(set) var isEnabled = false
    @Published private(set) var message: String?

    init() {
        refresh()
    }

    /// Re-reads the state, for example after the user changed it in the
    /// system settings.
    func refresh() {
        isEnabled = SMAppService.mainApp.status == .enabled
    }

    /// What the settings window shows next to the switch.
    var statusText: String {
        switch SMAppService.mainApp.status {
        case .enabled: return L("已启用")
        case .requiresApproval: return L("需要在系统设置里批准")
        case .notRegistered: return L("未启用")
        case .notFound: return L("未注册")
        @unknown default: return L("未知")
        }
    }

    /// Turns the login item on or off.
    func set(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            message = nil
        } catch {
            message = error.localizedDescription
        }
        refresh()
    }
}
