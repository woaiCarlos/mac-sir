import SwiftUI
import RemoteCore

/// The panel that drops down from the menu bar.
///
/// It answers two things and nothing else: is the remote connected (and how
/// much battery it has), and what needs the user to act.  Everything else -
/// the pointer, the live touch surface, the health matrix - lives in the
/// settings window.
struct StatusPanelView: View {

    @EnvironmentObject private var status: RemoteStatus

    /// Bumped whenever the app becomes active again, so the permission
    /// states are re-read after the user came back from the settings.  The
    /// panel is a non activating panel, so it does not always see the
    /// activation notification.
    @State private var refreshToken = 0

    /// The clock of the panel: it only runs while the panel is on screen.
    ///
    /// The panel is ordered in and out with `makeKeyAndOrderFront` and
    /// `orderOut`, and the content view stays inside the window - so
    /// `onDisappear` does not fire and the view cannot learn from SwiftUI
    /// that the panel is gone.  The window knows, and the clock follows it.
    @StateObject private var clock = PanelClock()

    /// Opens the settings window.
    var openSettings: () -> Void = {}
    /// Opens the settings window on the permissions page, where every
    /// authorization and every install lives.
    var openPermissions: () -> Void = {}

    var body: some View {
        // The clock is read here: its tick is what refreshes the permission
        // states while the panel is on screen.
        let _ = clock.token
        VStack(alignment: .leading, spacing: Theme.Space.s12) {
            hero
            banner
            footer
        }
        .padding(Theme.Space.s16)
        .frame(width: 320)
        .background(
            RoundedRectangle(cornerRadius: Theme.Radius.panel, style: .continuous)
                .fill(Theme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.panel, style: .continuous)
                .stroke(Theme.border, lineWidth: 1)
        )
        .onAppear {
            permissionStates.refresh()
        }
        .onChange(of: clock.token) { _ in
            permissionStates.refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshToken += 1
            // A panel that is ordered out asks the system nothing.
            if clock.isRunning { permissionStates.refresh() }
        }
        .background(
            WindowVisibilityReader { window in
                clock.watch(window)
            }
        )
    }

    // MARK: - Device header

    private var hero: some View {
        HStack(alignment: .top, spacing: Theme.Space.s12) {
            Image(systemName: status.isConnected ? "tv.fill" : "tv")
                .font(.system(size: 20, weight: .regular))
                .foregroundStyle(Theme.accentInk)
                .frame(width: 36, height: 36)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Theme.accentSoft)
                )
            VStack(alignment: .leading, spacing: 2) {
                Text("mac-sir")
                    .font(Theme.ui(Theme.Size.s16, .semibold))
                    .foregroundStyle(Theme.fg)
                    .tracking(-0.2)
                Text(modelLine)
                    .font(Theme.ui(Theme.Size.s12))
                    .foregroundStyle(Theme.muted)
            }
            Spacer(minLength: Theme.Space.s8)
            VStack(alignment: .trailing, spacing: Theme.Space.s4) {
                ThemeChip(tone: status.isConnected ? .ok : .warn,
                          text: status.isConnected ? L("已连接") : L("未连接"))
                if status.isConnected {
                    HStack(spacing: 4) {
                        Image(systemName: batterySymbol)
                            .font(.system(size: 12, weight: .regular))
                        Text(batteryText)
                            .font(Theme.ui(Theme.Size.s12))
                            .monospacedDigit()
                    }
                    .foregroundStyle(Theme.fg2)
                    .accessibilityLabel(L("电量 %@", batteryText))
                }
            }
        }
    }

    private var modelLine: String {
        guard status.isConnected else { return L("蓝牙已开启 · 等待接入") }
        guard let productID = status.productID else { return "Siri Remote" }
        return String(format: "Siri Remote · 0x%04X", productID)
    }

    /// What the header says about the battery: the reading, or a dash while
    /// the probe has not answered yet.
    private var batteryText: String {
        status.battery?.summary ?? "—"
    }

    /// The battery symbol that goes with the level.
    private var batterySymbol: String {
        guard let battery = status.battery else { return "battery.0" }
        if battery.charging.isExternallyPowered { return "battery.100.bolt" }
        guard let level = battery.level else { return "battery.0" }
        switch level {
        case 0..<15: return "battery.0"
        case 15..<40: return "battery.25"
        case 40..<65: return "battery.50"
        case 65..<90: return "battery.75"
        default: return "battery.100"
        }
    }

    // MARK: - What needs the user

    /// What needs the user: the connection hint, and every problem there is.
    ///
    /// Nothing is drawn when nothing is wrong - the header already says what
    /// the remote is and how much battery it has.
    @ViewBuilder
    private var banner: some View {
        if !status.isConnected {
            ThemeBanner(tone: .accent,
                        icon: "bluetooth",
                        title: L("把遥控器靠近 Mac"),
                        message: L("按任意键唤醒它，连上后这里会立刻变成已连接。"))
        }
        if !problems.isEmpty {
            ThemeBanner(tone: .warn,
                        icon: "exclamationmark.triangle",
                        title: L("%lld 项需要处理", problems.count),
                        message: problems.joined(separator: "\n")) {
                Button(L("打开权限页…")) { openPermissions() }
                    .buttonStyle(ThemePrimaryButtonStyle())
            }
        }
    }

    /// The two permission states.  The system is asked only while the panel
    /// is on screen: its clock ticks while the window is visible, and a panel
    /// that is ordered out reads the last answer.
    @ObservedObject private var permissionStates = PermissionStates.shared
    private var permissions: (inputMonitoring: Bool, accessibility: Bool) {
        (permissionStates.inputMonitoring, permissionStates.accessibility)
    }

    /// Everything that is not right: the authorizations that are missing and
    /// the things that are installed but cannot be used.
    ///
    /// The list is read on every repaint of the panel; the permission
    /// snapshot and the plug-in answer are both cached by their own types.
    private var problems: [String] {
        var list: [String] = []
        if !permissions.inputMonitoring {
            list.append(L("输入监控未授权：遥控器的按键不会生效"))
        }
        if !permissions.accessibility {
            list.append(L("辅助功能未授权：注入的点击和按键不会生效"))
        }
        if status.captureTone == .bad {
            let reason = status.captureDaemonConnected ? L("抓包通道没有工作（%@）", String(describing: status.captureState)) : L("抓包守护进程没有在运行")
            list.append(L("%@：Siri 语音和 HCI 面板不可用", reason))
        }
        if status.captureDaemonIsOld {
            list.append(L("抓包守护进程是旧版：在权限页重新安装一次，语音才会按需抓包"))
        }
        if microphoneInstalledButUnusable {
            list.append(L("虚拟麦克风已安装，但系统没有列出这支设备"))
        }
        return list
    }

    /// Whether the plug-in is installed but coreaudiod does not list the
    /// device: installed, and not usable.
    private var microphoneInstalledButUnusable: Bool {
        !VirtualMicrophone.isInstalledCached()
            && FileManager.default.fileExists(atPath: VirtualMicrophoneInstaller.destination)
    }


    // MARK: - Footer

    private var footer: some View {
        HStack {
            Button(L("设置…")) { openSettings() }
                .buttonStyle(ThemeSecondaryButtonStyle())
            Spacer(minLength: Theme.Space.s8)
            Button(L("退出")) { NSApp.terminate(nil) }
                .buttonStyle(ThemeGhostButtonStyle())
        }
    }
}

/// A clock that only runs while the window it watches is on screen: the
/// menu bar panel and the settings window both use it.
///
/// The timer is held on purpose.  A publisher that is connected again for
/// every repaint leaves a timer behind every time the panel is opened
/// again, and releasing the content view does not stop it - the panel has
/// to stop it itself.
final class PanelClock: ObservableObject {

    /// Bumped on every tick; the panel reads it, so a tick repaints it.
    @Published private(set) var token = 0

    private var timer: Timer?
    // The window is not owned: the panel lives in it, and a clock that held
    // it would keep the window alive after the panel was let go.
    private weak var window: NSWindow?
    private var observer: NSKeyValueObservation?

    /// Whether the clock is running.
    var isRunning: Bool { timer != nil }

    /// Watches the window the panel lives in.
    ///
    /// The window is the only thing that knows whether the panel is on the
    /// screen: it is ordered in and out, and the content view stays inside
    /// it.  The observation of `isVisible` is what tells the clock - the
    /// occlusion state of a borderless, non activating panel never changes,
    /// so that notification is of no use here (see the probe in the report
    /// of this round).
    func watch(_ window: NSWindow?) {
        guard window !== self.window else { return }
        unwatch()
        self.window = window
        guard let window else { return }
        observer = window.observe(\.isVisible, options: [.new]) { [weak self] _, _ in
            self?.sync()
        }
        sync()
    }

    /// Starts the clock.  A clock that already runs stays as it is.
    func start() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            self?.tick()
        }
        // The common mode is the one the old publisher used: the tick also
        // arrives while a menu is tracked.
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// Stops the clock.  The timer is invalidated, so nothing fires any more.
    func stop() {
        timer?.invalidate()
        timer = nil
    }

    /// Reads the window and starts or stops the clock.
    private func sync() {
        if window?.isVisible == true { start() } else { stop() }
    }

    private func tick() {
        // The window is the truth: a notification that did not arrive must
        // not keep the clock alive.
        guard window?.isVisible == true else {
            stop()
            return
        }
        token += 1
    }

    private func unwatch() {
        observer = nil
        window = nil
        // The clock has no window to follow any more: it stops at once and
        // not only when the next tick notices.
        stop()
    }

    deinit {
        unwatch()
    }
}

/// A view that reports the window it was put into.
///
/// The SwiftUI views of the panel and of the settings window live inside a
/// hosting view, and the window is the only thing that knows whether they
/// are on the screen.
struct WindowVisibilityReader: NSViewRepresentable {
    let onWindow: (NSWindow?) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = WindowCatchingView()
        view.onWindowChange = onWindow
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        // The window does not change while the view lives.  The closure is
        // refreshed, but nothing is reported here: a report during the
        // update would change the state of a view that is being drawn.
        (nsView as? WindowCatchingView)?.onWindowChange = onWindow
    }
}

/// A view that tells its owner which window it is in.
private final class WindowCatchingView: NSView {
    var onWindowChange: ((NSWindow?) -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        onWindowChange?(window)
    }
}
