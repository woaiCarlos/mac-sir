import OSLog
import SwiftUI
import AppKit
import RemoteCore
/// The settings window of the app.
///
/// The tab contents are separate views that own their store as an
/// `@ObservedObject`, so they can also be rendered offscreen (for the
/// verification screenshots) without an environment around them.
///
/// The window uses a hand drawn tab bar instead of `TabView`, and the
/// tabs avoid `Form`, `ScrollView` and `GroupBox`: those containers do
/// not rasterise through `ImageRenderer`, which is what the offscreen
/// verification renders with.
struct SettingsView: View {
    @EnvironmentObject private var mappings: MappingStore
    @EnvironmentObject private var pointer: PointerSettingsStore
    @EnvironmentObject private var profiles: AppProfileStore
    @EnvironmentObject private var typeless: TypelessSettingsStore
    @EnvironmentObject private var momentum: ScrollMomentumSettingsStore
    @EnvironmentObject private var acceleration: TrackpadAccelerationSettingsStore
    @EnvironmentObject private var original: OriginalPointerSettingsStore
    @EnvironmentObject private var tiers: PointerSpeedTierSettingsStore
    @State private var tab: Tab = .dashboard
    /// The logo that sits next to the title.  It travels inside the bundle,
    /// so a build without it shows the title alone.
    private static let logo: NSImage? = {
        guard let url = Bundle.main.url(forResource: "mac-sir-logo", withExtension: "png") else {
            return nil
        }
        return NSImage(contentsOf: url)
    }()
    /// The page the window opens on; the verification launch arguments use it
    /// to show one page without a click.
    init(scrollable: Bool = true, initialTab: Tab = .dashboard) {
        self.scrollable = scrollable
        _tab = State(initialValue: initialTab)
    }
    /// The configuration set the mapping and gesture pages edit: empty is
    /// the global mapping.
    @State private var profileSelection = ""
    /// The pages that were built already.
    ///
    /// A page is built once and then stays: switching to it again only
    /// changes what is visible.  Measured in the app itself, a switch to a
    /// page that has to be built costs 35 to 220 milliseconds of main thread
    /// work (the dashboard is the worst), and 9 milliseconds when the page is
    /// already there.
    @State private var built: Set<Tab> = [.dashboard]
    /// Whether the pages scroll.  The offscreen previews render them without
    /// it: `ImageRenderer` does not rasterise a `ScrollView`.
    var scrollable = true
    /// What the rail was asked to show, so a click that does not switch the
    /// page can be told apart from one that never arrived.
    private static let railLog = Logger(subsystem: "com.mac-sir.app", category: "driver")
    /// The pages of the main window.
    enum Tab: String, CaseIterable, Identifiable {
        case dashboard
        case mapping
        case pointer
        case scroll
        case voice
        case permissions
        case diagnostics
        var id: String { rawValue }
        var title: String {
            switch self {
            case .dashboard: return L("总览")
            case .mapping: return L("映射")
            case .pointer: return L("指针")
            case .scroll: return L("滚轮")
            case .voice: return L("语音")
            case .permissions: return L("权限")
            case .diagnostics: return L("诊断")
            }
        }
        /// The one line under the page title.
        var subtitle: String {
            switch self {
            case .dashboard: return L("遥控器与功能的实时状态")
            case .mapping: return L("每个按键的动作、长按、双击、三击与组合键")
            case .pointer: return L("触摸面怎么移动指针")
            case .scroll: return L("边缘滚动、动量与网页后退前进")
            case .voice: return L("Typeless、系统听写与虚拟麦克风")
            case .permissions: return L("系统授权、安装、启动与电源")
            case .diagnostics: return L("设备、抓包与最近事件")
            }
        }
        var icon: String {
            switch self {
            case .dashboard: return "square.grid.2x2"
            case .mapping: return "keyboard"
            case .pointer: return "cursorarrow.motionlines"
            case .scroll: return "scroll"
            case .voice: return "waveform"
            case .permissions: return "lock.shield"
            case .diagnostics: return "stethoscope"
            }
        }
        /// The accent colour of the page.
        var tint: Color {
            switch self {
            case .dashboard: return Glass.blue
            case .mapping: return Glass.purple
            case .pointer: return Glass.blue
            case .scroll: return Glass.orange
            case .voice: return Glass.green
            case .permissions: return Glass.red
            case .diagnostics: return Glass.cyan
            }
        }
    }
    var body: some View {
        VStack(spacing: 0) {
            topBar
            contentArea
        }
        // The window keeps its height when the page changes: the content
        // scrolls under a top bar that does not move.
        .frame(minWidth: 1120)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.bg)
        .background(WindowPermissionRefresher())
    }
    /// The two rows that stay above every page: the window title with the
    /// status that does not change with the page, and the seven tabs.
    private var topBar: some View {
        VStack(spacing: 0) {
            HStack(spacing: Theme.Space.s16) {
                if let logo = SettingsView.logo {
                    Image(nsImage: logo)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 24, height: 24)
                        .accessibilityHidden(true)
                }
                Text("mac-sir")
                    .font(Theme.ui(Theme.Size.s14, .semibold))
                    .foregroundStyle(Theme.fg)
                Spacer(minLength: Theme.Space.s8)
                StatusChips()
            }
            .padding(.horizontal, Theme.Space.s16)
            .frame(minHeight: 52)
            tabs
        }
        .background(Theme.surface)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Theme.border)
                .frame(height: 1)
        }
    }
    /// The seven pages, left to right: look first, then change.
    private var tabs: some View {
        HStack(spacing: Theme.Space.s4) {
            ForEach(Tab.allCases) { entry in
                SettingsTabButton(entry: entry, isSelected: tab == entry) {
                    SettingsView.railLog.info("tab: \(entry.rawValue, privacy: .public)")
                    SwitchLatencyProbe.shared.begin(entry.rawValue)
                    tab = entry
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Theme.Space.s16)
    }
    /// The page title and the one sentence under it.
    private var header: some View { header(for: tab) }
    private func header(for entry: Tab) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.s4) {
            Text(entry.title)
                .font(Theme.ui(Theme.Size.s24, .bold))
                .foregroundStyle(Theme.fg)
                .tracking(-0.5)
            Text(entry.subtitle)
                .font(Theme.ui(Theme.Size.s14))
                .foregroundStyle(Theme.muted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Theme.Space.s24)
        .padding(.top, Theme.Space.s24)
        .padding(.bottom, Theme.Space.s16)
    }
    private var contentArea: some View {
        Group {
            if scrollable {
                keptPages
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    header
                    page
                        .padding(.horizontal, Theme.Space.s24)
                        .padding(.bottom, Theme.Space.s24)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onChange(of: tab) { newValue in
            built.insert(newValue)
        }
        .task {
            // Build the other pages one by one once the window is up, so the
            // first click on a rail entry is as fast as the later ones.  One
            // at a time: building all of them at once would freeze the window
            // for the best part of a second.
            try? await Task.sleep(nanoseconds: 800_000_000)
            for entry in Tab.allCases where !built.contains(entry) {
                built.insert(entry)
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
        }
    }
    private static func topAnchor(for entry: Tab) -> String {
        "top-" + entry.rawValue
    }
    /// The pages that are built, stacked; only the selected one is visible.
    ///
    /// Every page keeps its own scroll view, so a short page does not scroll
    /// into the empty space of a taller one.
    private var keptPages: some View {
        ZStack(alignment: .topLeading) {
            ForEach(Tab.allCases) { entry in
                if built.contains(entry) {
                    ScrollViewReader { proxy in
                        ScrollView {
                            VStack(alignment: .leading, spacing: 0) {
                                Color.clear
                                    .frame(height: 0)
                                    .id(Self.topAnchor(for: entry))
                                header(for: entry)
                                page(for: entry)
                                    .padding(.horizontal, Theme.Space.s24)
                                    .padding(.bottom, Theme.Space.s24)
                                    .frame(maxWidth: .infinity, alignment: .topLeading)
                            }
                        }
                        .onChange(of: tab) { _ in
                            // A page opens at its top: the scroll offset of the page
                            // that was left is not what the new one should show.
                            guard tab == entry else { return }
                            proxy.scrollTo(Self.topAnchor(for: entry), anchor: .top)
                        }
                    }
                    .opacity(tab == entry ? 1 : 0)
                    .allowsHitTesting(tab == entry)
                    .accessibilityHidden(tab != entry)
                }
            }
        }
    }
    @ViewBuilder
    private var page: some View {
        page(for: tab)
    }
    @ViewBuilder
    private func page(for entry: Tab) -> some View {
        switch entry {
        case .dashboard:
            DashboardView(selection: $tab)
        case .mapping:
            MappingTabView(store: mappings, profiles: profiles, selection: $profileSelection,
                           isVisible: tab == entry)
                .glassPage()
        case .pointer:
            PointerTabView(store: pointer, acceleration: acceleration,
                           original: original, tiers: tiers)
                .glassPage()
        case .scroll:
            ScrollTabView(store: pointer, momentum: momentum)
                .glassPage()
        case .voice:
            VoiceTabView(store: typeless, isVisible: tab == entry)
                .glassPage()
        case .permissions:
            PermissionsTabView(isVisible: tab == entry)
                .glassPage()
        case .diagnostics:
            DiagnosticsTabView()
                .glassPage()
        }
    }
}
/// The live chips of the page header.
///
/// A view of its own: the status changes while the remote is used, and that
/// must repaint two chips, not the window around them.
private struct StatusChips: View {
    @EnvironmentObject private var status: RemoteStatus
    /// The two states the window keeps fresh while it is on screen.
    @ObservedObject private var permissionStates = PermissionStates.shared
    var body: some View {
        let permissions = (inputMonitoring: permissionStates.inputMonitoring,
                           accessibility: permissionStates.accessibility)
        HStack(spacing: Theme.Space.s8) {
            ThemeChip(tone: status.isConnected ? .ok : .warn,
                      text: status.isConnected ? L("已连接") : L("未连接"))
            if let battery = status.battery {
                ThemeChip(tone: .idle, text: L("电量 %@", battery.summary))
            }
            ThemeChip(tone: permissions.inputMonitoring ? .ok : .warn,
                      text: permissions.inputMonitoring ? L("输入监控已授权") : L("输入监控未授权"))
            ThemeChip(tone: permissions.accessibility ? .ok : .warn,
                      text: permissions.accessibility ? L("辅助功能已授权") : L("辅助功能未授权"))
            ThemeChip(tone: status.captureTone, text: L("抓包守护") + status.captureState)
        }
    }
}
/// Keeps the permission states fresh while the settings window is on
/// screen.
///
/// The states are read from the system only while the window is visible: a
/// window that is closed asks nothing, and neither does a page that is
/// hidden behind another tab - every page reads the last answer.  The clock
/// lives in this view and not in the window itself, so a tick repaints
/// nothing but this view.
private struct WindowPermissionRefresher: View {

    /// The clock that follows the window the settings live in.
    @StateObject private var clock = PanelClock()

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .background(
                WindowVisibilityReader { window in
                    clock.watch(window)
                }
            )
            .onAppear {
                PermissionStates.shared.refresh()
            }
            .onChange(of: clock.token) { _ in
                PermissionStates.shared.refresh()
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                // The user may have granted or revoked a permission in the
                // system settings; a window that is not on screen asks
                // nothing.
                if clock.isRunning { PermissionStates.shared.refresh() }
            }
    }
}

/// A section heading of a page.
func sectionTitle(_ title: String) -> some View {
    GlassSectionHeader(title: title)
}
// MARK: - Clocks and signals
/// A clock that only runs while the view that owns it is on screen.
///
/// The settings pages stay resident: a page that was visited once kept
/// asking the system for the permission states every two seconds until the
/// app ended, and that is the twelve milliseconds of work the page's own
/// comment complains about.  The clock runs while the page is the one the
/// user is on, and nowhere else.
final class VisibleRefreshClock: ObservableObject {

    /// Bumped on every tick; the view reads it, so a tick repaints it.
    @Published private(set) var token = 0

    /// What a tick does.  It runs on the main thread.
    var onTick: (() -> Void)?

    private var timer: Timer?

    /// Whether the clock is running.
    var isRunning: Bool { timer != nil }

    /// Starts the clock.  A clock that already runs stays as it is.
    func start() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            self?.tick()
        }
        // The common mode is the one the old publisher used: the tick also
        // arrives while a menu is tracked or a sheet is open.
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// Stops the clock.  The timer is invalidated, so nothing fires any more.
    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func tick() {
        token += 1
        onTick?()
    }

    deinit {
        timer?.invalidate()
    }
}

/// What the last reconnect to the capture daemon did.
///
/// The app knows when a reconnect ended, and the permissions page owns the
/// row that has to say so - so the answer travels through this signal
/// instead of through a message the page cannot hear.
@MainActor
final class CaptureReconnectSignal: ObservableObject {

    static let shared = CaptureReconnectSignal()

    /// How many reconnects ended since the app started.
    @Published private(set) var finishedCount = 0

    /// Whether the last reconnect reached the daemon.
    @Published private(set) var connected = false

    /// A reconnect ended.
    func finish(connected: Bool) {
        self.connected = connected
        self.finishedCount += 1
    }
}

extension AppActions {
    /// Called when a reconnect to the capture daemon ended.
    ///
    /// True when the daemon answered, false when it did not.  The
    /// permissions page uses it to say what happened instead of leaving
    /// "正在连接守护进程…" on the screen for ever.
    var captureReconnectFinished: (Bool) -> Void {
        get { { connected in CaptureReconnectSignal.shared.finish(connected: connected) } }
    }
}

// MARK: - Action picker
/// An action picker with a shortcut recorder next to it.
///
/// The picker always offers the current action, so a recorded shortcut that
/// is not one of the presets still shows its own entry.
struct ActionPickerRow: View {
    @Binding var selection: RemoteAction
    @StateObject private var recorder = ShortcutRecorder()
    /// The narrow form the mapping table uses: the four extra actions move
    /// into one menu, so the tap row and the long press and double click rows
    /// fit side by side the way the reference lays them out.
    var compact = false
    /// Renders the row as if it were recording; the offscreen renderer uses
    /// it to show that state, which a real recorder only reaches on a key
    /// press.
    var previewRecording = false
    /// Whether the page that holds this row is the one the user is on.
    ///
    /// The pages stay resident, so a recorder on a page that is not
    /// visible would keep swallowing every key press of the app while the
    /// red dot that says "正在录制…" sits on a page nobody can see.
    var isVisible = true
    var body: some View {
        HStack(spacing: 6) {
            Picker("", selection: $selection) {
                ForEach(ActionCatalog.options(including: selection)) { preset in
                    Text(preset.title).tag(preset.action)
                }
            }
            .labelsHidden()
            .controlSize(.small)
            .frame(minHeight: Theme.hitHeight)
            .frame(width: compact ? 180 : 140)
            if compact {
                if recorder.isRecording || previewRecording {
                    Button {
                        recorder.stop()
                    } label: {
                        HStack(spacing: Theme.Space.s8) {
                            ThemeDot(tone: .bad)
                            Text(L("正在录制…"))
                        }
                    }
                    .buttonStyle(ThemeSecondaryButtonStyle())
                    .help(L("点击取消录制"))
                } else {
                    Menu {
                        Button(L("录制快捷键…")) { startRecording() }
                        Button(L("输入文字…")) { promptForText() }
                        Button(L("启动应用…")) { promptForApplication() }
                        Button(L("运行脚本…")) { promptForScript() }
                    } label: {
                        // An icon and the word: the old label was a bare word
                        // in a box and read as a second button rather than as
                        // "more".  Only the first image of a menu label
                        // survives - SwiftUI turns the label into an AppKit
                        // button with one image and a title - so a second
                        // image (a chevron) would be dropped without a word.
                        HStack(spacing: Theme.Space.s4) {
                            Image(systemName: "ellipsis.circle")
                            Text(L("更多"))
                        }
                        .font(Theme.ui(Theme.Size.s14, .semibold))
                        .foregroundStyle(Theme.fg)
                        .padding(.horizontal, Theme.Space.s12)
                        .frame(minHeight: Theme.hitHeight)
                        .background(
                            RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous)
                                .fill(Theme.surface)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous)
                                .stroke(Theme.borderStrong, lineWidth: 1)
                        )
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .help(L("录制快捷键、输入文字、启动应用或运行脚本"))
                }
            } else {
                if recorder.isRecording || previewRecording {
                    Button {
                        recorder.stop()
                    } label: {
                        HStack(spacing: Theme.Space.s8) {
                            ThemeDot(tone: .bad)
                            Text(L("正在录制…"))
                        }
                    }
                    .buttonStyle(ThemeSecondaryButtonStyle())
                    .help(L("点击取消录制"))
                } else {
                    Button(L("录制")) { startRecording() }
                        .buttonStyle(ThemeSecondaryButtonStyle())
                        .help(L("按下要录制的快捷键，Esc 取消"))
                }
                Button(L("文本…")) { promptForText() }
                    .buttonStyle(ThemeSecondaryButtonStyle())
                    .help(L("绑定一段直接打出或粘贴的文字"))
                Button(L("应用…")) { promptForApplication() }
                    .buttonStyle(ThemeSecondaryButtonStyle())
                    .help(L("绑定一个要启动的应用"))
                Button(L("脚本…")) { promptForScript() }
                    .buttonStyle(ThemeSecondaryButtonStyle())
                    .help(L("绑定一段按下按键时运行的 AppleScript"))
            }
        }
        // A recorder that stays alive on a page nobody is looking at keeps
        // every key of the app for itself.
        .onChange(of: isVisible) { visible in
            if !visible { recorder.stop() }
        }
    }
    private func startRecording() {
        recorder.onRecord = { selection = $0 }
        recorder.start()
    }
    private var currentScript: String {
        if case let .script(source) = selection { return source }
        return ""
    }
    private func promptForScript() {
        let alert = NSAlert()
        alert.messageText = "AppleScript"
        alert.informativeText = L("按下绑定的按键时运行这段脚本。")
        let frame = NSRect(x: 0, y: 0, width: 380, height: 200)
        let scroll = NSScrollView(frame: frame)
        let textView = NSTextView(frame: frame)
        textView.isRichText = false
        textView.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        textView.string = currentScript
        scroll.documentView = textView
        scroll.hasVerticalScroller = true
        alert.accessoryView = scroll
        alert.addButton(withTitle: L("好"))
        alert.addButton(withTitle: L("取消"))
        present(alert) { response in
            guard response == .alertFirstButtonReturn else { return }
            let source = textView.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !source.isEmpty else { return }
            self.selection = .script(source)
        }
    }
    private func promptForApplication() {
        pickApplication { picked in
            guard let picked else { return }
            let url = picked.url
            let bundle = picked.bundle
            let bundleID = picked.bundleID
            let info = bundle.infoDictionary
            let name = (info?["CFBundleDisplayName"] as? String)
                ?? (info?["CFBundleName"] as? String)
                ?? url.deletingPathExtension().lastPathComponent
            self.selection = .launchApp(bundleID: bundleID, name: name)
        }
    }
    /// Shows an alert as a sheet on the window the settings live in, and
    /// calls `done` with the response.
    ///
    /// Nothing is presented while the menu is still tracking: a dialog that
    /// starts there never sees the mouse, and the dialog that blocks the app
    /// cannot be answered - the whole interface is stuck behind it.  The next
    /// turn of the run loop is after the menu is gone, and the key window is
    /// the settings window by then.
    ///
    /// `done` is not called when the window the sheet hangs on is closed
    /// while the sheet is up: the sheet goes with it, and the edit is lost.
    private func present(_ alert: NSAlert, done: @escaping (NSApplication.ModalResponse) -> Void) {
        DispatchQueue.main.async {
            if let window = NSApp.keyWindow ?? NSApp.mainWindow, window.isVisible {
                alert.beginSheetModal(for: window, completionHandler: done)
                return
            }
            done(alert.runModal())
        }
    }
    private var currentText: String {
        switch selection {
        case let .text(text), let .paste(text): return text
        default: return ""
        }
    }
    private var currentMode: TextActionMode {
        if case .paste = selection { return .paste }
        return .type
    }
    private func promptForText() {
        let alert = NSAlert()
        alert.messageText = L("输入文字")
        alert.informativeText = L("按下绑定的按键时，这段文字会被直接打出来，或者先放进剪贴板再粘贴。")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = currentText
        let popup = NSPopUpButton(frame: NSRect(x: 0, y: 30, width: 260, height: 24), pullsDown: false)
        for mode in TextActionMode.allCases {
            popup.addItem(withTitle: mode.title)
        }
        popup.selectItem(at: TextActionMode.allCases.firstIndex(of: currentMode) ?? 0)
        let accessory = NSView(frame: NSRect(x: 0, y: 0, width: 260, height: 58))
        accessory.addSubview(field)
        accessory.addSubview(popup)
        alert.accessoryView = accessory
        alert.addButton(withTitle: L("好"))
        alert.addButton(withTitle: L("取消"))
        present(alert) { response in
            guard response == .alertFirstButtonReturn else { return }
            let index = popup.indexOfSelectedItem
            let mode = index >= 0 && index < TextActionMode.allCases.count ? TextActionMode.allCases[index] : .type
            guard let action = TextAction.action(for: field.stringValue, mode: mode) else { return }
            self.selection = action
        }
    }
}
/// An application the user picked in the open panel.
private struct PickedApplication {
    let url: URL
    let bundle: Bundle
    let bundleID: String
}

/// Asks the user for an application to bind.
///
/// The panel only offers application bundles: a folder cannot be bound, and
/// offering it only led to a choice that could not be used.  A choice
/// without a bundle id is refused with a sentence now, not with silence.
private func pickApplication(_ done: @escaping (PickedApplication?) -> Void) {
    // The panel is built and presented on the next turn of the run loop, when
    // the menu is gone: a dialog created while the menu is still tracking
    // never gets the mouse.
    DispatchQueue.main.async {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        let finish: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = panel.url else { return done(nil) }
            guard let bundle = Bundle(url: url), let bundleID = bundle.bundleIdentifier else {
                let alert = NSAlert()
                alert.messageText = L("选中的不是一个应用程序")
                alert.informativeText = url.lastPathComponent + L(" 没有 bundle id，绑不了；请选一个 .app。")
                alert.addButton(withTitle: L("好"))
                // The panel has been answered already: this one is not
                // started from inside a menu item any more.
                alert.runModal()
                return done(nil)
            }
            done(PickedApplication(url: url, bundle: bundle, bundleID: bundleID))
        }
        if let window = NSApp.keyWindow ?? NSApp.mainWindow, window.isVisible {
            panel.beginSheetModal(for: window, completionHandler: finish)
            return
        }
        finish(panel.runModal())
    }
}

/// What the 详情 column of a gesture row shows: the extra data of an action -
/// the recorded key combination, the first line of a script, the text or the
/// application - and a dash when the action carries none.
struct ActionDetailText: View {
    let action: RemoteAction
    var body: some View {
        Text(detail)
            .font(.caption)
            .foregroundStyle(hasDetail ? Glass.textSecondary : Glass.textTertiary)
            .lineLimit(1)
            .truncationMode(.tail)
    }
    /// Whether the action carries something to show: a text, an application
    /// or a script.  A key combination is its own title and has none.
    var hasDetail: Bool { detail != "—" }
    private var detail: String {
        switch action {
        case let .text(text), let .paste(text):
            return text
        case let .launchApp(_, name):
            return name
        case let .script(source):
            return source.split(separator: "\n").first.map(String.init) ?? L("脚本")
        default:
            // A key combination is already the title of the action itself, so
            // repeating it here would only be noise.
            return "—"
        }
    }
}
/// One button of the mapping page: a card with its three gestures, each row
/// saying what the gesture does and how that action is delivered.
private struct MappingCard: View {
    let button: RemoteButton
    let tap: Binding<GestureMapping>
    let longPress: Binding<GestureMapping>
    let doubleClick: Binding<GestureMapping>
    let tripleClick: Binding<GestureMapping>
    let isCustomised: Bool
    /// Whether the page that holds the card is the one the user is on.
    var isVisible = true
    /// The double and the triple click window, for the hint under the rows.
    @EnvironmentObject private var gestureSettings: ButtonGestureSettingsStore
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                RemoteButtonIconView(button: button, size: 34)
                Text(button.title)
                    .font(.system(size: 13, weight: .semibold))
                if isCustomised {
                    Text(L("已自定义"))
                        .font(.caption)
                        .foregroundStyle(Glass.blue)
                }
                Spacer()
            }
            // Two gestures per line: one per line left a long empty stretch
            // between the action and the way it is delivered, and made the
            // card twice as tall as it has to be.
            HStack(alignment: .top, spacing: Theme.Space.s24) {
                VStack(alignment: .leading, spacing: Theme.Space.s8) {
                    columnHeader
                    gestureRow(L("单击"), mapping: tap)
                    gestureRow(L("双击"), mapping: doubleClick, hint: doubleClickHint)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .leading, spacing: Theme.Space.s8) {
                    columnHeader
                    gestureRow(L("长按"), mapping: longPress)
                    gestureRow(L("三击"), mapping: tripleClick, hint: tripleClickHint)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Glass.card)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Glass.stroke, lineWidth: 1)
        )
    }
    /// The width of the action picker with its menu, so the labels above the
    /// rows line up with the controls below them.
    private static let actionColumnWidth: CGFloat = 290
    /// The labels above one column of gestures.
    private var columnHeader: some View {
        HStack(spacing: 6) {
            Text(L("手势"))
                .frame(width: 36, alignment: .leading)
            Text(L("动作"))
                .frame(width: Self.actionColumnWidth, alignment: .leading)
            Spacer(minLength: Theme.Space.s8)
            Text(L("触发方式"))
                .frame(width: 108, alignment: .leading)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        // The labels line up with the controls inside the boxes below.
        .padding(.horizontal, Theme.Space.s8)
    }
    /// One gesture of the button: what it does and how that is delivered.
    private func gestureRow(_ title: String, mapping: Binding<GestureMapping>, hint: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.callout)
                    .foregroundStyle(Glass.textSecondary)
                    .frame(width: 36, alignment: .leading)
                ActionPickerRow(selection: actionBinding(mapping), compact: true, isVisible: isVisible)
                    .frame(width: Self.actionColumnWidth, alignment: .leading)
                Spacer(minLength: Theme.Space.s8)
                deliveryPicker(mapping)
            }
            // What the action carries - the text, the application or the
            // first line of a script - sits under the row it belongs to.  A
            // key combination carries nothing, and a column of its own left
            // every such row with a long empty stretch.
            if ActionDetailText(action: mapping.wrappedValue.action).hasDetail {
                ActionDetailText(action: mapping.wrappedValue.action)
                    .padding(.leading, 42)
            }
            if let hint {
                Text(hint)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 42)
            }
        }
        // Every gesture is a box of its own, so the four of them read as
        // four separate settings rather than as one list.
        .padding(Theme.Space.s8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Glass.cardRaised)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Glass.stroke, lineWidth: 1)
        )
    }
    /// What the double click row says about the click it holds back.
    ///
    /// A button that answers to a double click cannot answer a single one
    /// right away: the click waits for the window, or the second press would
    /// never arrive.  The mapping page said nothing about that.
    private var doubleClickHint: String? {
        guard !doubleClick.wrappedValue.isEmpty else { return nil }
        return L("单击会延迟 ") + seconds(singleClickDelay) + L(" 触发")
    }
    /// The same for the triple click row.
    private var tripleClickHint: String? {
        guard !tripleClick.wrappedValue.isEmpty else { return nil }
        return L("单击会延迟 ") + seconds(singleClickDelay) + L(" 触发")
    }
    /// How long a single click waits when the button also answers to a
    /// double or a triple click.
    ///
    /// It is the double click window that holds the click back: the
    /// recogniser keeps the click pending until that window has passed (see
    /// `ButtonGestureRecogniser.fireDue`), and the triple click window is
    /// what holds the double click back.  With the two settings at their
    /// default the two are the same number.
    private var singleClickDelay: TimeInterval {
        gestureSettings.settings.clampedDoubleClickWindow
    }
    /// A window of the gesture settings as the page writes it.
    private func seconds(_ value: TimeInterval) -> String {
        String(format: "%.2f", value) + L(" 秒")
    }
    /// The action of one gesture.
    private func actionBinding(_ gesture: Binding<GestureMapping>) -> Binding<RemoteAction> {
        Binding(get: { gesture.wrappedValue.action },
                set: { gesture.wrappedValue.action = $0 })
    }
    /// How the action of one gesture is delivered.
    private func deliveryPicker(_ gesture: Binding<GestureMapping>) -> some View {
        Picker("", selection: Binding(get: { gesture.wrappedValue.delivery },
                                      set: { gesture.wrappedValue.delivery = $0 })) {
            ForEach(ActionDelivery.allCases, id: \.self) { entry in
                Text(entry.title).tag(entry)
            }
        }
        .labelsHidden()
        .controlSize(.small)
        .frame(minHeight: Theme.hitHeight)
        .frame(width: 108)
    }
}
// MARK: - Mapping
/// The card with the double click interval.
///
/// A view of its own: the slider writes into the gesture settings, and a
/// change there must repaint this card only - not the mapping cards below
/// it, which are seventy controls.
private struct DoubleClickIntervalCard: View {
    @EnvironmentObject private var gestureSettings: ButtonGestureSettingsStore
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "hand.tap")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Glass.blue)
                .frame(width: 28, height: 28)
                .background(Circle().fill(Glass.blue.opacity(0.16)))
            VStack(alignment: .leading, spacing: 2) {
                Text(L("双击间隔"))
                    .font(.system(size: 13, weight: .semibold))
                Text(L("第一次按下到第二次按下的最长时间，全局生效。"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Slider(value: $gestureSettings.settings.doubleClickWindow, in: ButtonGestureSettings.range)
            .frame(minHeight: Theme.hitHeight)
                .frame(width: 240)
            Text(String(format: L("%.2f 秒"), gestureSettings.settings.clampedDoubleClickWindow))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 64, alignment: .trailing)
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Glass.card)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Glass.stroke, lineWidth: 1)
        )
    }
}
/// The card with the triple click interval.
///
/// A view of its own for the same reason as the double click card.
private struct TripleClickIntervalCard: View {
    @EnvironmentObject private var gestureSettings: ButtonGestureSettingsStore
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "hand.tap.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Glass.blue)
                .frame(width: 28, height: 28)
                .background(Circle().fill(Glass.blue.opacity(0.16)))
            VStack(alignment: .leading, spacing: 2) {
                Text(L("三击间隔"))
                    .font(.system(size: 13, weight: .semibold))
                Text(L("第二次按下到第三次按下的最长时间，全局生效。"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Slider(value: $gestureSettings.settings.tripleClickWindow, in: ButtonGestureSettings.range)
            .frame(minHeight: Theme.hitHeight)
                .frame(width: 240)
            Text(String(format: L("%.2f 秒"), gestureSettings.settings.clampedTripleClickWindow))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 64, alignment: .trailing)
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Glass.card)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Glass.stroke, lineWidth: 1)
        )
    }
}
/// The card with the two top corners of the touch surface.
///
/// A view of its own for the same reason as the double click card: the width
/// slider writes into the corner settings.
private struct TouchCornerCard: View {
    @EnvironmentObject private var cornerSettings: TouchCornerSettingsStore
    /// Whether the page that holds the card is the one the user is on.
    var isVisible = true
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "rectangle.split.2x1")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Glass.cyan)
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(Glass.cyan.opacity(0.16)))
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("A1962 触控板顶角按压"))
                        .font(.system(size: 13, weight: .semibold))
                    Text(L("仅顶部左右角使用独立映射，其余区域保持确认与拖动。"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                ThemeInlineSwitch(title: L("启用"), isOn: $cornerSettings.settings.isEnabled)
            }
            HStack(alignment: .top, spacing: 18) {
                cornerPreview
                VStack(alignment: .leading, spacing: 6) {
                    cornerRow(L("触控板左上角按压"), mapping: $cornerSettings.settings.left)
                    cornerRow(L("触控板右上角按压"), mapping: $cornerSettings.settings.right)
                    HStack(spacing: 8) {
                        Text(L("顶角区域宽度"))
                            .frame(width: 108, alignment: .leading)
                        Slider(value: $cornerSettings.settings.width, in: TouchCornerSettings.range)
                        .frame(minHeight: Theme.hitHeight)
                            .frame(width: 240)
                        Text(String(format: "%.0f%%", cornerSettings.settings.clampedWidth * 100))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(width: 44, alignment: .trailing)
                    }
                }
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Glass.card)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Glass.stroke, lineWidth: 1)
        )
    }
    /// The preview of the touch surface with its two top corners.
    private var cornerPreview: some View {
        let size: CGFloat = 96
        let corner = CGFloat(cornerSettings.settings.clampedWidth)
        return ZStack(alignment: .top) {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Glass.cardRaised)
            HStack {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Glass.blue.opacity(0.35))
                    .frame(width: size * corner, height: size * corner)
                Spacer()
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Glass.blue.opacity(0.35))
                    .frame(width: size * corner, height: size * corner)
            }
            .padding(4)
            Text(L("确认"))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(width: size, height: size)
    }
    /// One corner of the touch surface: its action and how it is delivered.
    private func cornerRow(_ title: String, mapping: Binding<GestureMapping>) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Text(title)
                    .frame(width: 108, alignment: .leading)
                ActionPickerRow(selection: Binding(get: { mapping.wrappedValue.action },
                                                   set: { mapping.wrappedValue.action = $0 }),
                                compact: true,
                                isVisible: isVisible)
                ActionDetailText(action: mapping.wrappedValue.action)
                    .frame(width: 88, alignment: .leading)
                Picker("", selection: Binding(get: { mapping.wrappedValue.delivery },
                                              set: { mapping.wrappedValue.delivery = $0 })) {
                    ForEach(ActionDelivery.allCases, id: \.self) { entry in
                        Text(entry.title).tag(entry)
                    }
                }
                .labelsHidden()
                .controlSize(.small)
                .frame(minHeight: Theme.hitHeight)
                .frame(width: 104)
            }
            if let hint = cornerHint(mapping) {
                Text(hint)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
    /// What a corner without an action has to say.
    ///
    /// A corner without an action takes nothing over: the press stays the
    /// confirm button's own and the contact an ordinary one.  The row says
    /// so, because the corner then looks switched on while it does nothing
    /// of its own.
    private func cornerHint(_ mapping: Binding<GestureMapping>) -> String? {
        guard cornerSettings.settings.isEnabled, mapping.wrappedValue.isEmpty else { return nil }
        return L("这一角没有动作：它不接管确认键，手指放在这里按确认键仍是确认键自己的动作")
    }
}
/// The action of every button of the remote.
struct MappingTabView: View {
    @ObservedObject var store: MappingStore
    @ObservedObject var profiles: AppProfileStore
    @EnvironmentObject private var injection: InjectionSettingsStore
    @Binding var selection: String
    @EnvironmentObject private var pointer: PointerSettingsStore
    @EnvironmentObject private var actions: AppActions
    /// Whether the page is the one the user is on.
    ///
    /// The pages stay resident, so a page that is not visible must not keep
    /// a recorder or a clock running.
    var isVisible = true
    // The two sliders of this page live in cards of their own (see
    // DoubleClickIntervalCard and TouchCornerCard).  They write into the
    // gesture and the corner settings, and a change there used to
    // re-evaluate every view of this page - seven cards with seventy
    // controls - on each step of a drag.
    @State private var message: String?
    /// The key whose four gestures the card below the map shows.
    @State private var selectedKey: RemoteButton = .select
    /// The buttons the mapping page lists: the seven inputs the A1962 has.
    private var buttons: [RemoteButton] { RemoteButton.a1962Inputs }
    /// The cards of the page, two per row.
    private var cardRows: [[RemoteButton]] {
        stride(from: 0, to: buttons.count, by: 2).map {
            Array(buttons[$0..<min($0 + 2, buttons.count)])
        }
    }
    var body: some View {
            VStack(alignment: .leading, spacing: Theme.Space.s16) {
            VStack(alignment: .leading, spacing: Theme.Space.s12) {
                HStack {
                    cardTitle(L("配置集"))
                    Spacer(minLength: Theme.Space.s8)
                    Button {
                        actions.openLearn()
                    } label: {
                        Label(L("按键检测"), systemImage: "keyboard")
                    }
                    .controlSize(.small)
                    .frame(minHeight: Theme.hitHeight)
                    .help(L("按下遥控器按键，看它被识别成什么"))
                }
                cardNote(L("选一个 app 后，下面改的是那个 app 的映射；没写的按键沿用默认。"))
                HStack(spacing: 6) {
                    profileTab(title: L("全局默认"), icon: "globe", isSelected: selection.isEmpty) {
                        selection = ""
                    }
                    ForEach(profiles.profiles) { profile in
                        profileTab(title: profile.name, icon: "app", isSelected: selection == profile.bundleID) {
                            selection = profile.bundleID
                        }
                    }
                    Button {
                        addApplication()
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Glass.textSecondary)
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.plain)
                    .help(L("添加一个 app 的专属配置"))
                    if !selection.isEmpty {
                        Button(L("删除这个 app")) {
                            profiles.remove(bundleID: selection)
                            selection = ""
                        }
                        .controlSize(.small)
                        .frame(minHeight: Theme.hitHeight)
                    }
                    Spacer()
                }
            }
            .themeCard()
            DoubleClickIntervalCard()
            TripleClickIntervalCard()
            TouchCornerCard(isVisible: isVisible)
            keyMapCard
            selectedKeyCard
            Text(L("动作通过 CGEvent 注入，需要「辅助功能」权限。"))
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(L("点「录制」后按下组合键，就能绑定预设之外的任意快捷键；Esc 取消。"))
                .font(.caption)
                .foregroundStyle(.secondary)
            if !reservedButtons.isEmpty {
                Text(L("⚠️ 这些按键绑定了系统保留快捷键，注入后可能被系统先截走：%@", reservedButtons.map(\.title).joined(separator: L("、"))))
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            if let message {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: Theme.Space.s12) {
                cardTitle(L("映射文件"))
                HStack {
                    Button(L("重置所有设置")) { confirmReset() }
                        .foregroundStyle(Theme.dangerInk)
                        .frame(minHeight: Theme.hitHeight)
                    Spacer()
                    Button(L("备份…")) { actions.openBackups() }
                    .frame(minHeight: Theme.hitHeight)
                    Button(L("加载配置")) { importConfiguration() }
                    .frame(minHeight: Theme.hitHeight)
                    Button(L("保存配置")) { exportConfiguration() }
                    .frame(minHeight: Theme.hitHeight)
                }
            }
            .themeCard()
        }
    }
    /// The seven keys of the A1962; a click on one shows its four gestures.
    private var keyMapCard: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(L("按键地图"))
                    .font(Theme.ui(Theme.Size.s16, .semibold))
                    .foregroundStyle(Theme.fg)
                    .tracking(-0.2)
                Text(L("A1962 一共七个可映射的键；点一个键看它的四个手势"))
                    .font(Theme.ui(Theme.Size.s12))
                    .foregroundStyle(Theme.muted)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 210), spacing: Theme.Space.s8)],
                      spacing: Theme.Space.s8) {
                ForEach(buttons, id: \.self) { entry in
                    keyTile(entry)
                }
            }
        }
        .themeCard()
    }
    private func keyTile(_ entry: RemoteButton) -> some View {
        let isSelected = selectedKey == entry
        return Button {
            selectedKey = entry
        } label: {
            HStack(spacing: Theme.Space.s8) {
                RemoteButtonIconView(button: entry, size: 32)
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 6) {
                        Text(entry.title)
                            .font(Theme.ui(Theme.Size.s12, .semibold))
                            .foregroundStyle(Theme.fg)
                        if isCustomised(entry) {
                            Text(L("已自定义"))
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(Theme.accentInk)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .fixedSize()
                                .background(Capsule().fill(Theme.accentSoft2))
                        }
                    }
                    Text(L("单击：%@", ShortcutFormatter.title(for: mapping(for: entry).tap.action)))
                        .font(Theme.ui(Theme.Size.s12))
                        .foregroundStyle(Theme.muted)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(Theme.Space.s8)
            .frame(minHeight: 56, alignment: .leading)
            .themeHover(corner: Theme.Radius.card,
                        fill: isSelected ? Theme.accentSoft : Theme.surface,
                        border: isSelected ? Theme.accent : Theme.border,
                        hoverFill: isSelected ? Theme.accentSoft : Theme.hover,
                        hoverBorder: isSelected ? Theme.accent : Theme.borderStrong)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
    /// The four gestures of the key that is selected.
    private var selectedKeyCard: some View {
        MappingCard(button: selectedKey,
                    tap: tapBinding(for: selectedKey),
                    longPress: longPressBinding(for: selectedKey),
                    doubleClick: doubleClickBinding(for: selectedKey),
                    tripleClick: tripleClickBinding(for: selectedKey),
                    isCustomised: isCustomised(selectedKey),
                    isVisible: isVisible)
    }
    /// One tab of the configuration sets: the global one and one per app.
    private func profileTab(title: String,
                            icon: String,
                            isSelected: Bool,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .semibold))
                Text(title)
                    .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                    .lineLimit(1)
            }
            .foregroundStyle(isSelected ? Glass.text : Glass.textSecondary)
            .padding(.horizontal, 10)
            .frame(minHeight: Theme.hitHeight)
            .themeHover(corner: 8,
                        fill: isSelected ? Glass.blue.opacity(0.22) : Glass.card,
                        border: isSelected ? Glass.blue.opacity(0.6) : Glass.stroke,
                        hoverFill: isSelected ? Glass.blue.opacity(0.22) : Theme.hover,
                        hoverBorder: isSelected ? Glass.blue.opacity(0.6) : Theme.borderStrong)
        }
        .buttonStyle(.plain)
    }
    /// Asks before dropping the mappings of the selected configuration set and
    /// every combination.
    private func confirmReset() {
        let alert = NSAlert()
        alert.messageText = L("重置所有设置")
        alert.informativeText = selection.isEmpty
            ? L("默认配置集的全部按键映射都会恢复默认。")
            : L("这个 app 的专属映射会全部清除，之后沿用默认。")
        alert.addButton(withTitle: L("重置"))
        alert.addButton(withTitle: L("取消"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        resetTarget()
    }
    private func exportConfiguration() {
        let configuration = store.exportConfiguration(pointer: pointer.settings,
                                                     profiles: profiles.profiles)
        do {
            if let url = try ConfigurationFile.export(configuration) {
                message = L("已导出到 %@", url.lastPathComponent)
            }
        } catch {
            message = L("导出失败：%@", error.localizedDescription)
        }
    }
    private func importConfiguration() {
        do {
            guard let configuration = try ConfigurationFile.importConfiguration() else { return }
            // Keep what is there now, so a wrong file can be undone.
            let backup = try? ConfigurationFile.backup(store.exportConfiguration(pointer: pointer.settings,
                                                                                 profiles: profiles.profiles))
            store.importConfiguration(configuration)
            profiles.replaceAll(configuration.profiles)
            if profiles.profile(for: selection) == nil { selection = "" }
            pointer.settings = configuration.pointer.clamped
            if let backup {
                message = L("已导入；原配置备份为 %@", backup.lastPathComponent)
            } else {
                message = L("已导入（原配置备份失败）")
            }
        } catch {
            message = L("导入失败：%@", error.localizedDescription)
        }
    }
    private func tapBinding(for button: RemoteButton) -> Binding<GestureMapping> {
        Binding(
            get: { mapping(for: button).tap },
            set: { newValue in
                var updated = mapping(for: button)
                updated.tap = newValue
                setMapping(updated, for: button)
            }
        )
    }
    private func longPressBinding(for button: RemoteButton) -> Binding<GestureMapping> {
        Binding(
            get: { mapping(for: button).longPress },
            set: { newValue in
                var updated = mapping(for: button)
                updated.longPress = newValue
                setMapping(updated, for: button)
            }
        )
    }
    private func doubleClickBinding(for button: RemoteButton) -> Binding<GestureMapping> {
        Binding(
            get: { mapping(for: button).doubleClick },
            set: { newValue in
                var updated = mapping(for: button)
                updated.doubleClick = newValue
                setMapping(updated, for: button)
            }
        )
    }
    private func tripleClickBinding(for button: RemoteButton) -> Binding<GestureMapping> {
        Binding(
            get: { mapping(for: button).tripleClick },
            set: { newValue in
                var updated = mapping(for: button)
                updated.tripleClick = newValue
                setMapping(updated, for: button)
            }
        )
    }
    /// The buttons whose action is a shortcut macOS uses itself.
    private var reservedButtons: [RemoteButton] {
        buttons.filter { SystemReservedShortcut.isReserved(mapping(for: $0).tap.action) }
    }
    /// The mapping of a button in the selected configuration set: the entry
    /// of the profile, otherwise the global mapping.
    private func mapping(for button: RemoteButton) -> ButtonMapping {
        guard !selection.isEmpty else { return store.mapping(for: button) }
        return profiles.mapping(for: button, bundleID: selection) ?? store.mapping(for: button)
    }
    private func isCustomised(_ button: RemoteButton) -> Bool {
        guard !selection.isEmpty else { return store.isCustomised(button) }
        return profiles.mapping(for: button, bundleID: selection) != nil
    }
    private func setMapping(_ mapping: ButtonMapping, for button: RemoteButton) {
        guard !selection.isEmpty else {
            store.set(mapping, for: button)
            return
        }
        // A configuration set that no longer exists must not swallow the
        // change: the store of a profile that is gone drops it silently.
        guard profiles.profile(for: selection) != nil else {
            store.set(mapping, for: button)
            return
        }
        profiles.setMapping(mapping, for: button, bundleID: selection)
    }
    private func resetTarget() {
        guard !selection.isEmpty else {
            store.reset()
            return
        }
        profiles.clearMappings(bundleID: selection)
    }
    /// Adds a profile for an application the user picks.
    private func addApplication() {
        pickApplication { picked in
            guard let picked else { return }
            let name = FileManager.default.displayName(atPath: picked.url.path)
            profiles.set(AppProfile(bundleID: picked.bundleID, name: name))
            self.selection = picked.bundleID
        }
    }
}
// MARK: - Pointer
/// How the touch surface of the remote moves the pointer.
///
/// The page leads with three sliders in plain words - how fast, how much
/// acceleration and how large the dead zone is - and folds the rest into an
/// advanced section that starts closed.
struct PointerTabView: View {
    @ObservedObject var store: PointerSettingsStore
    @ObservedObject var acceleration: TrackpadAccelerationSettingsStore
    @ObservedObject var original: OriginalPointerSettingsStore
    @ObservedObject var tiers: PointerSpeedTierSettingsStore
    /// The interpolation slider reads and writes the same key the app reads
    /// for every touch frame, so it needs no environment object.
    @StateObject private var interpolation = PointerInterpolationSettingsStore()
    @EnvironmentObject private var tuning: PointerTuningStore
    @EnvironmentObject private var actions: AppActions
    @EnvironmentObject private var tap: TouchTapSettingsStore
    @EnvironmentObject private var hold: TouchHoldSettingsStore
    @EnvironmentObject private var pressHold: TouchPressHoldSettingsStore
    @EnvironmentObject private var confinement: PointerConfinementStore
    init(store: PointerSettingsStore,
         acceleration: TrackpadAccelerationSettingsStore,
         original: OriginalPointerSettingsStore,
         tiers: PointerSpeedTierSettingsStore) {
        self.store = store
        self.acceleration = acceleration
        self.original = original
        self.tiers = tiers
    }
    /// The slider works on a Double; the setting is a whole number of steps.
    private var interpolationBinding: Binding<Double> {
        Binding(
            get: { Double(interpolation.settings.clampedSteps) },
            set: { interpolation.settings.steps = Int($0.rounded()) })
    }
    var body: some View {
            VStack(alignment: .leading, spacing: Theme.Space.s16) {
            VStack(alignment: .leading, spacing: Theme.Space.s12) {
                cardTitle(L("基础"))
                cardNote(L("手指直接碰上去就能移动光标，不用按压"))
                switchRow(L("光标移动"), isOn: $store.settings.isEnabled,
                          note: L("关闭后指针不再移动，实体按键与语音仍可使用。"))
                switchRow(L("水平反向"), isOn: $store.settings.invertHorizontal)
                switchRow(L("垂直反向"), isOn: $store.settings.invertVertical)
                HStack {
                    Text(L("光标速度"))
                        .frame(width: 96, alignment: .leading)
                    Picker("", selection: $tiers.settings.tier) {
                        ForEach(PointerSpeedTier.allCases, id: \.self) { tier in
                            Text(tier.title).tag(tier)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(minHeight: Theme.hitHeight)
                }
                Text(L("手指划过整个触摸面，指针走 520 / 720 / 930 / 1180 点。"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Text(L("移动响应"))
                        .frame(width: 96, alignment: .leading)
                    Picker("", selection: $original.settings.response) {
                        ForEach(AdaptiveFilterResponse.allCases, id: \.self) { response in
                            Text(response.title).tag(response)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(minHeight: Theme.hitHeight)
                }
                Text(L("手指慢时滤波器放行多少位移。"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Text(L("指针平滑"))
                        .frame(width: 96, alignment: .leading)
                    Slider(value: interpolationBinding, in: 1...8, step: 1)
                        .frame(minHeight: Theme.hitHeight)
                    Text(L("%lld 份", interpolation.settings.clampedSteps))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 68, alignment: .trailing)
                }
                Text(L("一份就是直通：一次位移一次送到。份数越多指针越顺，但跟随手指会晚一点（4 份约 33 毫秒）。"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .themeCard()
            DisclosureGroup {
                HStack {
                    Text(L("慢速增益"))
                        .frame(width: 132, alignment: .leading)
                    Slider(value: $original.settings.slowGain, in: PointerResponseCurve.slowGainRange)
                    .frame(minHeight: Theme.hitHeight)
                    Text(String(format: "%.2f", original.settings.slowGain))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 68, alignment: .trailing)
                }
                HStack {
                    Text(L("快速增益"))
                        .frame(width: 132, alignment: .leading)
                    Slider(value: $original.settings.fastGain, in: PointerResponseCurve.fastGainRange)
                    .frame(minHeight: Theme.hitHeight)
                    Text(String(format: "%.2f", original.settings.fastGain))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 68, alignment: .trailing)
                }
                HStack {
                    Text(L("控制点 1 · X"))
                        .frame(width: 132, alignment: .leading)
                    Slider(value: $original.settings.firstX, in: PointerResponseCurve.controlValueRange)
                    .frame(minHeight: Theme.hitHeight)
                    Text(String(format: "%.2f", original.settings.firstX))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 68, alignment: .trailing)
                }
                HStack {
                    Text(L("控制点 1 · Y"))
                        .frame(width: 132, alignment: .leading)
                    Slider(value: $original.settings.firstY, in: PointerResponseCurve.controlValueRange)
                    .frame(minHeight: Theme.hitHeight)
                    Text(String(format: "%.2f", original.settings.firstY))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 68, alignment: .trailing)
                }
                HStack {
                    Text(L("控制点 2 · X"))
                        .frame(width: 132, alignment: .leading)
                    Slider(value: $original.settings.secondX, in: PointerResponseCurve.controlValueRange)
                    .frame(minHeight: Theme.hitHeight)
                    Text(String(format: "%.2f", original.settings.secondX))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 68, alignment: .trailing)
                }
                HStack {
                    Text(L("控制点 2 · Y"))
                        .frame(width: 132, alignment: .leading)
                    Slider(value: $original.settings.secondY, in: PointerResponseCurve.controlValueRange)
                    .frame(minHeight: Theme.hitHeight)
                    Text(String(format: "%.2f", original.settings.secondY))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 68, alignment: .trailing)
                }
                HStack {
                    Button(L("恢复默认曲线")) {
                        original.settings.slowGain = OriginalPointerSettings.defaults.slowGain
                        original.settings.fastGain = OriginalPointerSettings.defaults.fastGain
                        original.settings.firstX = OriginalPointerSettings.defaults.firstX
                        original.settings.firstY = OriginalPointerSettings.defaults.firstY
                        original.settings.secondX = OriginalPointerSettings.defaults.secondX
                        original.settings.secondY = OriginalPointerSettings.defaults.secondY
                    }
                    .controlSize(.small)
                    .frame(minHeight: Theme.hitHeight)
                    Button(L("重置曲线形态")) {
                        original.settings.firstX = 1.0 / 3.0
                        original.settings.firstY = 2.0 / 3.0
                        original.settings.secondX = 2.0 / 3.0
                        original.settings.secondY = 1
                    }
                    .controlSize(.small)
                    .frame(minHeight: Theme.hitHeight)
                }
                Text(L("慢速增益 %@，快速增益 %@，包含两个自定义控制点", String(format: "%.2f", original.settings.slowGain), String(format: "%.2f", original.settings.fastGain)))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Text(L("防抖死区"))
                        .frame(width: 132, alignment: .leading)
                    Slider(value: $original.settings.deadzone, in: OriginalPointerSettings.deadzoneRange)
                    .frame(minHeight: Theme.hitHeight)
                    Text(String(format: "%.4f", original.settings.deadzone))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 68, alignment: .trailing)
                }
                HStack {
                    Text(L("灵敏度"))
                        .frame(width: 132, alignment: .leading)
                    Slider(value: $original.settings.sensitivity, in: OriginalPointerSettings.sensitivityRange)
                    .frame(minHeight: Theme.hitHeight)
                    Text(String(format: "%.2f", original.settings.sensitivity))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 68, alignment: .trailing)
                }
                HStack {
                    Text(L("按压时冻结光标"))
                        .frame(width: 132, alignment: .leading)
                    Slider(value: $original.settings.postClickFreeze,
                           in: OriginalPointerSuppression.postClickFreezeRange)
                           .frame(minHeight: Theme.hitHeight)
                    Text(String(format: L("%.2f 秒"), original.settings.postClickFreeze))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 68, alignment: .trailing)
                }
                Text(L("按压时冻结光标，降低点击偏移"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } label: {
                ThemeDisclosureLabel(title: L("高级"))
            }
            Text(L("展开后可调整慢速、快速增益与曲线控制点"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: Theme.Space.s12) {
                cardTitle(L("轻点"))
                switchRow(L("轻点触摸面触发动作"), isOn: $tap.settings.isEnabled)
                if tap.settings.isEnabled {
                    HStack {
                        Text(L("触发压力"))
                            .frame(width: 96, alignment: .leading)
                        Slider(value: $tap.settings.minimumPressure, in: TouchTapSettings.pressureRange)
                        .frame(minHeight: Theme.hitHeight)
                        Text(String(format: "%.2f", tap.settings.clampedMinimumPressure))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(width: 68, alignment: .trailing)
                    }
                    Text(L("手指压得多重才算一次轻点：越靠右越要用力，轻轻一碰不会触发。0 = 只要碰到就算。每次轻点都会把压力写进日志（tap … pressure=），可以照着调。"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    Text(L("长按时间"))
                        .frame(width: 96, alignment: .leading)
                    Slider(value: $hold.settings.holdDuration, in: TouchHoldSettings.durationRange)
                        .frame(minHeight: Theme.hitHeight)
                    Text(String(format: L("%.1f 秒"), hold.settings.clampedHoldDuration))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 68, alignment: .trailing)
                }
                Text(L("轻点 = 不按压、几乎不动、很快抬起；长按 = 手指放住不动够久，手指必须几乎不动（漂移超过表面 3%）才会触发。默认 1.5 秒，越往右越不容易误触。"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                switchRow(L("按压触摸面 1.5 秒 = 锁定左键拖动（再按一次退出）"), isOn: $pressHold.settings.isEnabled)
                Text(L("手指把触摸面按下去并保持 1.5 秒，鼠标左键就按住不放；之后移动触摸面就是拖动，松开即松开左键。跟「放着不动」的长按互不干扰。"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .themeCard()
            Spacer()
        }
        .font(.callout)
    }
}
// MARK: - Scroll
/// The scroll behaviour of the touch surface.
///
/// The page leads with what the surface does - the bands, how fast and how
/// wide they are, the inertia and the swipe strip at the top - and folds the
/// rest into an advanced section that starts closed.
struct ScrollTabView: View {
    @ObservedObject var store: PointerSettingsStore
    @ObservedObject var momentum: ScrollMomentumSettingsStore
    @EnvironmentObject private var edgeTopWidth: EdgeScrollTopWidthStore
    @EnvironmentObject private var topScroll: TopScrollStripStore
    @EnvironmentObject private var scrollPhases: ScrollPhaseSettingsStore
    /// Whether the advanced section is unfolded; a preview can force it open.
    @State private var advancedOpen: Bool
    init(store: PointerSettingsStore,
         momentum: ScrollMomentumSettingsStore,
         advancedOpen: Bool = false) {
        self.store = store
        self.momentum = momentum
        _advancedOpen = State(initialValue: advancedOpen)
    }
    var body: some View {
            VStack(alignment: .leading, spacing: Theme.Space.s16) {
            VStack(alignment: .leading, spacing: Theme.Space.s12) {
                cardTitle(L("边缘滚动"))
                cardNote(L("手指划到触摸面的边上就不再移动光标，改成滚动"))
                switchRow(L("启用边缘滚轮"), isOn: $store.settings.edgeScrollEnabled)
                HStack {
                    Text(L("滚动速度"))
                        .frame(width: 96, alignment: .leading)
                    Slider(value: $store.settings.edgeScrollSpeed, in: PointerSettings.edgeScrollSpeedRange)
                    .frame(minHeight: Theme.hitHeight)
                    Text(String(Int(store.settings.clampedEdgeScrollSpeed)))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 68, alignment: .trailing)
                }
                Text(L("手指划同样的距离，页面滚多远：越靠右越快。"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Text(L("侧边区域宽度"))
                        .frame(width: 96, alignment: .leading)
                    Slider(value: $store.settings.edgeScrollWidth, in: PointerSettings.edgeScrollWidthRange)
                    .frame(minHeight: Theme.hitHeight)
                    Text(String(format: "%.2f", store.settings.clampedEdgeScrollWidth))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 68, alignment: .trailing)
                }
                Text(L("左右两条边多宽算滚动区：越靠右越宽（更容易划到，也更容易误触）。"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Text(L("上边区域宽度"))
                        .frame(width: 96, alignment: .leading)
                    Slider(value: $edgeTopWidth.settings.topWidth, in: EdgeScrollTopWidthSettings.range)
                    .frame(minHeight: Theme.hitHeight)
                    Text(String(format: "%.2f", edgeTopWidth.settings.clampedTopWidth))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 68, alignment: .trailing)
                }
                Text(L("顶部这一条多宽（整条宽）：横着划 = 横向滚动；它和两条侧带在两个上角重叠，竖着划归侧带。"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                EdgeScrollBandsDiagram(topWidth: edgeTopWidth.settings.clampedTopWidth,
                                       sideWidth: store.settings.clampedEdgeScrollWidth)
                    .padding(.vertical, 4)
                switchRow(L("动量（手指离开后继续滚动）"), isOn: $momentum.settings.isEnabled)
                switchRow(L("触控板手势阶段（began / changed / ended）"), isOn: $scrollPhases.settings.isEnabled)
                Text(L("滚动事件带上手势阶段：应用把它当成双指触控板滚动（可弹性回弹、可与动量衔接），而不是鼠标滚轮。关掉后是不带阶段的精确滚动。"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .themeCard()
            VStack(alignment: .leading, spacing: Theme.Space.s12) {
                cardTitle(L("顶部滑动"))
                switchRow(L("顶部整条模拟双指横向滑动"), isOn: $topScroll.settings.isEnabled)
                HStack {
                    Text(L("滑动速度"))
                        .frame(width: 96, alignment: .leading)
                    Slider(value: $topScroll.settings.speed, in: TopScrollStripSettings.speedRange)
                    .frame(minHeight: Theme.hitHeight)
                    Text(String(Int(topScroll.settings.clampedSpeed)))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 68, alignment: .trailing)
                }
                Text(L("手指在顶部那一条里横向划，页面横向滚多远：越靠右越快。竖着划不算——那归侧带或指针。"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                switchRow(L("用快捷键代替滑动（⌘+← / ⌘+→）"), isOn: $topScroll.settings.useShortcut)
                Text(L("快速一甩（横向 ≥ 表面的 18%、纵向 ≤ 14%、横向 > 纵向 1.5 倍）时：向右 = 后退（⌘+←），向左 = 前进（⌘+→）。快捷键是公开 API，浏览器 / 访达 / 预览都认；关掉后发的是真正的双指滑动（私有 HIDEvent）。滚动事件带手势阶段也只是滚动，浏览器不会把它当成后退 / 前进。"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .themeCard()
            Button {
                advancedOpen.toggle()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: advancedOpen ? "chevron.down" : "chevron.right")
                    Text(L("高级"))
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, Theme.Space.s16)
                .frame(maxWidth: .infinity, minHeight: Theme.hitHeight, alignment: .leading)
                .themeHover(corner: Theme.Radius.card)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if advancedOpen {
                VStack(alignment: .leading, spacing: 8) {
                    switchRow(L("反转滚轮方向"), isOn: $store.settings.edgeScrollInvert)
                    Divider()
                    sectionTitle(L("说明"))
                    Text(L("区域：顶部那一条横着划 = 横向滚动；左右两条侧带竖着划 = 纵向滚动；两个上角两块都占，横着划归顶部、竖着划归侧带；方向不匹配任何一块就移动光标。"))
                    Text(L("动量：手指离开滚动带（或抬起）后按同一模型继续滚动——速度是最近位移的平滑值（0.32 / 0.68，钳到 ±2400 points/s），每 1/60 秒衰减到 0.9，低于 18 points/s 停止，跑在按屏幕刷新率的定时器上；默认关闭。"))
                }
            }
            Spacer()
        }
        .font(.callout)
    }
}
// MARK: - Permissions
/// The permissions the app needs.
/// A card title of a settings page.
func cardTitle(_ text: String) -> some View {
    Text(text)
        .font(Theme.ui(Theme.Size.s16, .semibold))
        .foregroundStyle(Theme.fg)
        .tracking(-0.2)
}
/// A group heading inside a card.
func groupTitle(_ text: String) -> some View {
    Text(text)
        .font(Theme.ui(Theme.Size.s12, .semibold))
        .foregroundStyle(Theme.fg2)
}
/// An explanatory sentence of a card.
func cardNote(_ text: String) -> some View {
    Text(text)
        .font(Theme.ui(Theme.Size.s12))
        .foregroundStyle(Theme.muted)
        .fixedSize(horizontal: false, vertical: true)
}
/// A sentence of a card that carries weight.
func cardBody(_ text: String) -> some View {
    Text(text)
        .font(Theme.ui(Theme.Size.s14))
        .foregroundStyle(Theme.fg)
        .fixedSize(horizontal: false, vertical: true)
}
/// A switch row: the switch, its title and the state beside it.
func switchRow(_ title: String,
               isOn: Binding<Bool>,
               status: String? = nil,
               note: String? = nil) -> some View {
    ThemeSwitchRow(title: title, note: note, state: status, isOn: isOn)
}
// MARK: - Permissions
struct PermissionsTabView: View {
    /// Whether the page is the one the user is on.
    ///
    /// The pages stay resident, so a page that is not visible must not keep
    /// a recorder or a clock running.
    var isVisible = true
    private var launchAtLoginBinding: Binding<Bool> {
        Binding(
            get: { launchAtLogin.isEnabled },
            set: { launchAtLogin.set($0) }
        )
    }
    /// Bumped whenever the app becomes active again or every couple of
    /// seconds while the page is on screen, so the states are re-read after
    /// the user came back from the settings.
    @State private var refreshToken = 0
    @StateObject private var launchAtLogin = LaunchAtLogin()
    /// The capture settings: whether the capture tool only runs while
    /// something needs it.
    @StateObject private var captureSettings = CaptureSettingsStore()
    @EnvironmentObject private var remoteKeepAwake: RemoteKeepAwake
    @EnvironmentObject private var actions: AppActions
    @EnvironmentObject private var status: RemoteStatus
    @EnvironmentObject private var presence: AppPresenceStore
    /// Whether the capture daemon installer is running.
    @State private var installingDaemon = false
    /// What the capture daemon row says after an install or a recheck.
    @State private var daemonMessage: String?
    /// Whether the virtual microphone installer is running.
    @State private var installingMicrophone = false
    /// What the virtual microphone row says after an install or a recheck.
    @State private var microphoneMessage: String?
    /// Whether the plug-in is installed and loaded.
    @State private var microphoneInstalled = false
    /// Whether the daemon on disk is the one this build ships: the install
    /// button is only offered when it is missing or another build.
    @State private var daemonInstall: HCIDaemonInstall.State = HCIDaemonInstaller.installStateCached()
    /// The clock of the page: it only runs while the page is on screen.
    @StateObject private var clock = VisibleRefreshClock()
    /// What the last reconnect to the capture daemon did.
    @ObservedObject private var reconnect = CaptureReconnectSignal.shared
    /// The two permission states.  The window asks the system while it is on
    /// screen; this page only reads the answer, so a page behind another tab -
    /// or a window that was closed - asks nothing.  The page refreshes them
    /// itself once, when it is built, and after the user asked the system for
    /// a permission.
    @ObservedObject private var permissionStates = PermissionStates.shared
    private var permissions: (inputMonitoring: Bool, accessibility: Bool) {
        (permissionStates.inputMonitoring, permissionStates.accessibility)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s16) {
            authorizationCard
            installCard
            startupAndPowerCard
            notesCard
        }
        .onAppear {
            refreshMicrophone(invalidate: true)
            refreshDaemonInstall()
            permissionStates.refresh()
            clock.onTick = { tick() }
            if isVisible { clock.start() }
        }
        .onChange(of: isVisible) { visible in
            if visible {
                // The page was away: everything it shows has to be read again.
                // The permission states are not read here: the window keeps
                // them fresh while it is on screen.
                refreshToken += 1
                refreshMicrophone(invalidate: true)
                refreshDaemonInstall()
                launchAtLogin.refresh()
                clock.start()
            } else {
                clock.stop()
            }
        }
        .onChange(of: reconnect.finishedCount) { _ in
            // The success path keeps its text; only the failure has to say
            // what happened - otherwise the row claims to be connecting for
            // ever.
            guard !reconnect.connected else { return }
            daemonMessage = L("连不上守护进程，看日志。")
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshToken += 1
            refreshMicrophone()
            // The user may have approved or revoked the login item in the
            // system settings while this app was in the background.  The
            // permission states are the window's: it refreshes them when it
            // is on screen.
            launchAtLogin.refresh()
        }
    }
    /// What the two second tick does while the page is on screen.
    private func tick() {
        refreshToken += 1
        refreshMicrophone()
        refreshDaemonInstall()
    }
    // MARK: - 授权
    private var authorizationCard: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s12) {
            cardTitle(L("授权"))
            permissionRow(L("输入监控"),
                          granted: permissions.inputMonitoring,
                          help: L("系统设置 → 隐私与安全性 → 输入监控")) {
                Permissions.requestInputMonitoring()
                permissionStates.refresh()
                Permissions.openInputMonitoringPane()
                AuthorizationDragPanelController.shared.show(for: .inputMonitoring)
            }
            Divider().overlay(Theme.border)
            permissionRow(L("辅助功能"),
                          granted: permissions.accessibility,
                          help: L("系统设置 → 隐私与安全性 → 辅助功能")) {
                Permissions.requestAccessibility()
                permissionStates.refresh()
                Permissions.openAccessibilityPane()
                AuthorizationDragPanelController.shared.show(for: .accessibility)
            }
            HStack(spacing: Theme.Space.s8) {
                Button(L("使用指南…")) { actions.openGuide() }
                    .buttonStyle(ThemeSecondaryButtonStyle())
                Button(L("版本说明…")) { actions.openReleaseNotes() }
                    .buttonStyle(ThemeSecondaryButtonStyle())
                Spacer(minLength: 0)
            }
        }
        .themeCard()
    }
    private func permissionRow(_ title: String,
                               granted: Bool,
                               help: String,
                               request: @escaping () -> Void) -> some View {
        HStack(spacing: Theme.Space.s12) {
            Text(title)
                .font(Theme.ui(Theme.Size.s14, .medium))
                .foregroundStyle(Theme.fg)
            Spacer(minLength: Theme.Space.s8)
            ThemeChip(tone: granted ? .ok : .warn, text: granted ? L("已授权") : L("未授权"))
            if !granted {
                Button(L("打开设置"), action: request)
                    .buttonStyle(ThemeSecondaryButtonStyle())
                    .help(help)
            }
        }
        .frame(minHeight: Theme.hitHeight)
    }
    // MARK: - 安装
    private var installCard: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s12) {
            cardTitle(L("安装"))
            installRow(title: L("抓包守护进程"),
                       installTitle: L("安装抓包守护进程…"),
                       tone: status.captureTone,
                       state: status.captureState,
                       note: captureDaemonNote,
                       installing: installingDaemon,
                       canInstall: daemonInstall.needsInstall || status.captureDaemonIsOld,
                       message: daemonMessage,
                       install: { installDaemon() },
                       recheck: { recheckDaemon() })
            ThemeSwitchRow(title: L("只在需要时抓包"),
                           note: L("平时不启动抓包工具，蓝牙不被拖慢；按住 Siri 说话或打开 HCI 面板时才启动，说完自动停。MultitouchSupport 不可用时始终抓包（那时抓包是触摸面唯一的通路）。"),
                           isOn: $captureSettings.settings.isOnDemand)
            Divider().overlay(Theme.border)
            installRow(title: L("虚拟麦克风"),
                       installTitle: L("安装虚拟麦克风…"),
                       tone: microphoneInstalled ? .ok : .warn,
                       state: microphoneInstalled ? L("已安装") : L("未安装"),
                       note: L("装好后，按住 Siri 时遥控器的声音进「mac-sir」这支输入设备；要用它的应用自己在输入设备里选它。安装时 macOS 会要求管理员密码，装完会自动重启 coreaudiod（声音会中断一下）。"),
                       installing: installingMicrophone,
                       canInstall: !microphoneInstalled,
                       message: microphoneMessage,
                       install: { installMicrophone() },
                       recheck: { recheckMicrophone() })
        }
        .themeCard()
    }
    /// What the capture daemon row explains: what the daemon is for, what
    /// is on disk, and what to do when the one that answers is too old for
    /// the on-demand capture.
    private var captureDaemonNote: String {
        let what = L("装上之后 Siri 语音走特权抓包通道，HCI 面板会显示遥控器的蓝牙报文；触摸面平时走 MultitouchSupport，抓包只在它不可用时兜底。安装时 macOS 会要求管理员密码。")
        switch daemonInstall {
        case .notInstalled:
            return what
        case .current:
            // The file is this build's; only a process that was not
            // restarted after an install can still be an old one.
            guard status.captureDaemonIsOld else { return what + L("已安装，与本版一致。") }
            return what + L("已安装，与本版一致；但正在运行的是旧版进程，重新安装一次后按需抓包才生效。")
        case .different:
            return what + L("已安装的与本版不一致，重新安装一次才会更新。")
        case .unknown:
            guard status.captureDaemonIsOld else { return what }
            return what + L("当前装的是旧版守护进程，重新安装一次后按需抓包才生效。")
        }
    }
    /// One install: what it is, how it stands, the two buttons, and what the
    /// last action said.
    private func installRow(title: String,
                            installTitle: String,
                            tone: ThemeTone,
                            state: String,
                            note: String,
                            installing: Bool,
                            canInstall: Bool,
                            message: String?,
                            install: @escaping () -> Void,
                            recheck: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.s8) {
            HStack(spacing: Theme.Space.s12) {
                Text(title)
                    .font(Theme.ui(Theme.Size.s14, .medium))
                    .foregroundStyle(Theme.fg)
                ThemeChip(tone: tone, text: state)
                Spacer(minLength: Theme.Space.s8)
                Button(installing ? L("安装中…") : installTitle, action: install)
                    .buttonStyle(ThemePrimaryButtonStyle())
                    .disabled(installing || !canInstall)
                Button(L("重新检查"), action: recheck)
                    .buttonStyle(ThemeSecondaryButtonStyle())
                    .disabled(installing)
            }
            .frame(minHeight: Theme.hitHeight)
            Text(note)
                .font(Theme.ui(Theme.Size.s12))
                .foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
            if let message {
                Text(message)
                    .font(Theme.ui(Theme.Size.s12))
                    .foregroundStyle(Theme.fg2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
    private func installDaemon() {
        // A second click must not start a second installer: the two would
        // fight over the same launch daemon.
        guard !installingDaemon else { return }
        // The microphone installs something else, but the guard is the
        // same one: two privileged installs at once would fight over the
        // password dialog and over the system folders.
        if PrivilegedInstall.isRunning {
            daemonMessage = L("另一个安装正在进行，请等它结束。")
            return
        }
        guard let files = HCIDaemonInstaller.files() else {
            daemonMessage = L("找不到安装脚本（应该在 app 的 Resources 里）")
            return
        }
        installingDaemon = true
        daemonMessage = nil
        // macOS shows its own password dialog; no terminal, no helper.
        PrivilegedInstall.run(command: HCIDaemonInstaller.command(files)) { failure in
            self.finishDaemonInstall(failure)
        }
    }
    private func recheckDaemon() {
        // What is on disk may have changed behind the app's back.
        refreshDaemonInstall(invalidate: true)
        // The line must not say "checking" for ever: the state chip beside
        // it is what tells the truth, and reconnectCapture() does nothing at
        // all when the source is already there.
        if status.captureDaemonConnected {
            daemonMessage = L("守护进程已在运行。")
        } else {
            daemonMessage = L("已请求重新连接守护进程，结果看左边的状态片。")
        }
        actions.reconnectCapture()
    }
    private func finishDaemonInstall(_ failure: String?) {
        installingDaemon = false
        // The installer has written (or failed to write) the daemon: what
        // is on disk is read again, and for real.
        refreshDaemonInstall(invalidate: true)
        // A failed install has nothing to connect to: ten attempts would
        // only leave the row claiming it is reconnecting.
        if let failure {
            daemonMessage = L("安装失败：") + failure
            return
        }
        daemonMessage = L("已安装，正在连接守护进程…")
        actions.reconnectCapture()
    }
    private func installMicrophone() {
        // A second click must not start a second installer: the two would
        // fight over the same plug-in.
        guard !installingMicrophone else { return }
        // The capture daemon installs something else, but the guard is the
        // same one: two privileged installs at once would fight over the
        // password dialog and over the system folders.
        if PrivilegedInstall.isRunning {
            microphoneMessage = L("另一个安装正在进行，请等它结束。")
            return
        }
        guard let source = VirtualMicrophoneInstaller.driverBundle() else {
            microphoneMessage = L("找不到驱动文件 A1962Audio.driver（应该在 app 的 Resources 里）")
            return
        }
        installingMicrophone = true
        microphoneMessage = nil
        // macOS shows its own password dialog; no terminal, no helper.
        PrivilegedInstall.run(command: VirtualMicrophoneInstaller.command(source: source)) { failure in
            self.finishMicrophoneInstall(failure)
        }
    }
    private func recheckMicrophone() {
        // The row has to say something: the check itself changes
        // nothing on the screen.
        microphoneMessage = L("已重新检查虚拟麦克风。")
        refreshMicrophone(invalidate: true)
        actions.rebuildVirtualMicrophone()
    }
    private func finishMicrophoneInstall(_ failure: String?) {
        // coreaudiod needs a moment to load the plug-in.  The button stays
        // disabled until the state was read again: a second install in
        // between would restart coreaudiod twice.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            refreshMicrophone(invalidate: true)
            actions.rebuildVirtualMicrophone()
            installingMicrophone = false
            if let failure {
                microphoneMessage = L("安装失败：") + failure
            } else if microphoneInstalled {
                microphoneMessage = L("已安装")
            } else {
                microphoneMessage = L("已复制并重启了 coreaudiod，但系统还没列出这支设备；等几秒再点「重新检查」")
            }
        }
    }
    /// Reads whether the plug-in is installed.
    ///
    /// The cached answer is what the two second repaint uses: the cache
    /// lives for `VirtualMicrophone.isInstalledCacheLifetime` and is shared
    /// with the dashboard, and the lookup behind it is one UID-to-device
    /// translation, not an enumeration of the audio devices.  An install or
    /// a recheck drops the cache and asks for real.
    private func refreshMicrophone(invalidate: Bool = false) {
        if invalidate {
            VirtualMicrophone.invalidateIsInstalledCache()
            microphoneInstalled = VirtualMicrophone.isInstalled()
        } else {
            microphoneInstalled = VirtualMicrophone.isInstalledCached()
        }
    }
    /// Reads whether the daemon on disk is the one this build ships.
    private func refreshDaemonInstall(invalidate: Bool = false) {
        if invalidate { HCIDaemonInstaller.invalidateInstallState() }
        daemonInstall = HCIDaemonInstaller.installStateCached()
    }
    // MARK: - 启动与电源
    private var startupAndPowerCard: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s12) {
            cardTitle(L("启动与电源"))
            groupTitle(L("启动"))
            switchRow(L("开机自动启动"), isOn: launchAtLoginBinding, status: launchAtLogin.statusText)
            if let message = launchAtLogin.message {
                Text(L("设置失败：%@", message))
                    .font(Theme.ui(Theme.Size.s12))
                    .foregroundStyle(Theme.warningInk)
            }
            Divider().overlay(Theme.border)
            groupTitle(L("程序坞与主窗口"))
            switchRow(L("在程序坞（Dock）里显示图标"), isOn: $presence.settings.showsInDock)
            cardNote(L("打开后 app 有主窗口、图标在程序坞里，点图标回到主窗口；关掉后只留菜单栏图标。切换立刻生效。遥控器在使用时，本 app 的窗口一律让路（鼠标穿透、让出最前），所以主窗口不会挡住遥控器。"))
            Divider().overlay(Theme.border)
            groupTitle(L("电源"))
            switchRow(L("防止遥控器休眠"), isOn: $remoteKeepAwake.isEnabled, status: remoteKeepAwake.statusText)
        }
        .themeCard()
    }
    // MARK: - 说明
    private var notesCard: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s8) {
            cardTitle(L("说明"))
            cardBody(L("读按键与触摸面需要「输入监控」；注入键鼠事件需要「辅助功能」。"))
            cardNote(L("两项都要在「系统设置 → 隐私与安全性」里给 mac-sir 打勾。"))
            cardNote(L("上面的按钮会直接跳到对应的设置项："))
            cardNote(L("输入监控：系统设置 → 隐私与安全性 → 输入监控"))
            cardNote(L("辅助功能：系统设置 → 隐私与安全性 → 辅助功能"))
            cardNote(L("授权后 macOS 要求退出并重新打开本 app，输入监控才会生效。"))
            cardBody(L("安装：抓包守护进程与虚拟麦克风各装一次，装的时候 macOS 会要求管理员密码。"))
            cardNote(L("抓包守护进程：装上之后 Siri 语音走特权抓包通道，HCI 面板（诊断页）显示遥控器的蓝牙报文；触摸面平时走 MultitouchSupport，抓包只在它不可用时兜底，按键走 HID 源。"))
            cardNote(L("虚拟麦克风：装上之后按住 Siri 时遥控器的声音进「mac-sir」这支输入设备；要用它的应用自己在输入设备里选它。"))
            cardNote(L("防止遥控器休眠：开关打开时每 30 秒往遥控器写一次输入使能报告，把蓝牙链路吊住；只对二代 A1962（0x026D）有效，屏幕休眠时停写，app 退出时也停写。它会让遥控器更耗电，所以默认关闭。间隔从 60 秒改成 30 秒：60 秒那一档实测会断链（遥控器在两次写入之间撑不到一分钟）。"))
        }
        .themeCard()
    }
}
// MARK: - Diagnostics
/// What the app has seen so far.
struct DiagnosticsTabView: View {
    @EnvironmentObject private var store: RemoteStatus
    @EnvironmentObject private var actions: AppActions
    @EnvironmentObject private var battery: BatterySettingsStore
    @EnvironmentObject private var island: ConnectionIslandSettingsStore
    @EnvironmentObject private var devicePreference: RemoteDevicePreferenceStore
    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s16) {
            deviceCard
            captureCard
            eventsCard
        }
    }
    // MARK: - 设备
    private var deviceCard: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s12) {
            cardTitle(L("设备"))
            row(L("遥控器"), store.isConnected ? L("已连接") : L("未连接"))
            row(L("触摸来源"), store.touchRoute.title)
            row(L("按键事件"), "\(store.buttonCount)")
            row(L("触摸帧"), "\(store.touchCount)")
            Divider().overlay(Theme.border)
            groupTitle(L("遥控器电量"))
            switchRow(L("读取遥控器电量（需要蓝牙权限）"), isOn: $battery.settings.isEnabled)
            row(L("当前读数"), store.battery?.summary ?? "—")
            cardNote(L("电量走 BLE 电池服务（0x180F / 0x2A19），与标准电池服务一致；充电状态字节按该服务的映射解码。遥控器要连着并且在附近才读得到；默认关闭，开启后系统会询问蓝牙权限。"))
            Divider().overlay(Theme.border)
            groupTitle(L("遥控器选择"))
            Picker(L("使用的遥控器"), selection: $devicePreference.settings.preferredDeviceID) {
                Text(L("自动（所有已连接的遥控器）")).tag(String?.none)
                if let preferred = devicePreference.settings.preferredDeviceID,
                   !store.availableDevices.contains(where: { $0.identityForms.contains(preferred) }) {
                    Text(L("首选（未连接）：%@", preferred)).tag(String?.some(preferred))
                }
                ForEach(store.availableDevices) { device in
                    Text(device.title).tag(String?.some(device.id))
                }
            }
            .frame(minHeight: Theme.hitHeight)
            row(L("当前"), RemoteDeviceSelection.summary(devices: store.availableDevices,
                                                    preference: devicePreference.settings))
            cardNote(L("选了某一台之后只有它驱动这台 Mac：按键、触摸面和抓包通道都只认这一台；它没连上时其它遥控器也不会生效。默认自动。"))
            Divider().overlay(Theme.border)
            groupTitle(L("连接状态浮窗"))
            switchRow(L("遥控器连接时弹出浮窗"), isOn: $island.settings.isEnabled)
            cardNote(L("遥控器连上时弹出一个材质胶囊（型号 + 电量），5.2 秒后自动收起；几何是自定的，没有玻璃观感、弹簧动画与图标。默认关闭。"))
        }
        .themeCard()
    }
    // MARK: - 抓包
    private var captureCard: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s12) {
            cardTitle(L("抓包"))
            row(L("当前来源"), store.touchRoute.title)
            if store.touchRoute == .none {
                cardNote(L("触摸面暂未收到报告。厂商输入报告需要特权抓包通道：在「设置 → 权限」里安装一次即可。命令行兜底："))
                Text("sudo scripts/install-hci-daemon.sh")
                    .font(Theme.mono())
                    .foregroundStyle(Theme.fg2)
                    .textSelection(.enabled)
            }
            HStack(spacing: Theme.Space.s8) {
                Button(L("HCI 面板…")) { actions.openHCIPanel() }
                    .buttonStyle(ThemeSecondaryButtonStyle())
                Button(L("按键检测向导…")) { actions.openLearn() }
                    .buttonStyle(ThemeSecondaryButtonStyle())
                Spacer(minLength: 0)
            }
        }
        .themeCard()
    }
    // MARK: - 最近事件
    private var eventsCard: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s12) {
            cardTitle(L("最近事件"))
            // The log scrolls inside its own frame: the page must not grow
            // with every event, or pressing a button pushes the rest of the
            // page down.  The newest line is the first one, so the top of the
            // block is what just happened.
            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    if store.recentEvents.isEmpty {
                        Text(L("还没有事件。按一下遥控器试试。"))
                            .font(Theme.mono())
                            .foregroundStyle(Theme.muted)
                    }
                    ForEach(Array(store.recentEvents.prefix(24).enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .font(Theme.mono())
                            .foregroundStyle(Theme.fg2)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 240)
            .padding(Theme.Space.s12)
            .background(
                RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous)
                    .fill(Theme.surface3)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous)
                    .stroke(Theme.border, lineWidth: 1)
            )
        }
        .themeCard()
    }
    private func row(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title)
                .font(Theme.ui(Theme.Size.s12))
                .foregroundStyle(Theme.muted)
            Spacer(minLength: Theme.Space.s8)
            Text(value)
                .font(Theme.ui(Theme.Size.s14, .medium))
                .foregroundStyle(Theme.fg)
                .monospacedDigit()
        }
        .frame(minHeight: 32)
    }
}
/// One page tab of the settings window: 44pt tall, the selected one on the
/// pale accent with a bar under it, the others answering the pointer.
private struct SettingsTabButton: View {
    let entry: SettingsView.Tab
    let isSelected: Bool
    let action: () -> Void
    @State private var isHovering = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: Theme.Space.s8) {
                Image(systemName: entry.icon)
                    .font(.system(size: 16, weight: .regular))
                Text(entry.title)
                    .font(Theme.ui(Theme.Size.s14, isSelected ? .semibold : .medium))
            }
            .foregroundStyle(isSelected ? Theme.accentInk : (isHovering ? Theme.fg : Theme.fg2))
            .padding(.horizontal, Theme.Space.s12)
            .frame(minHeight: Theme.hitHeight)
            .background(
                RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous)
                    .fill(isSelected ? Theme.accentSoft : (isHovering ? Theme.hover : Color.clear))
            )
            .overlay(alignment: .bottom) {
                if isSelected {
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(Theme.accent)
                        .frame(height: 2)
                        .padding(.horizontal, Theme.Space.s12)
                        .padding(.bottom, 4)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(SettingsTabButtonStyle(isSelected: isSelected))
        .help(entry.title)
        .onHover { isHovering = $0 }
    }
}
/// The press of a tab: the background of an unselected one goes one step
/// deeper while it is held.
private struct SettingsTabButtonStyle: ButtonStyle {
    let isSelected: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous)
                    .fill(configuration.isPressed && !isSelected ? Theme.active : Color.clear)
            )
    }
}