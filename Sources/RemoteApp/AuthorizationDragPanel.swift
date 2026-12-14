import AppKit
import SwiftUI
import RemoteCore

/// The app as something that can be dragged out of the panel.
///
/// The authorization lists of System Settings take a file URL, so the drag
/// carries the bundle URL of this app and not its picture.
final class AppDragSourceView: NSView, NSDraggingSource {

    override func draw(_ dirtyRect: NSRect) {
        NSApp.applicationIconImage.draw(in: bounds)
    }

    /// The panel never becomes key, so the first click on it has to start
    /// the drag instead of being swallowed.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        let item = NSDraggingItem(pasteboardWriter: Bundle.main.bundleURL as NSURL)
        item.setDraggingFrame(bounds, contents: NSApp.applicationIconImage)
        beginDraggingSession(with: [item], event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession,
                         sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }
}

/// The AppKit drag source inside the SwiftUI panel.
private struct AppDragSource: NSViewRepresentable {

    func makeNSView(context: Context) -> AppDragSourceView { AppDragSourceView() }

    func updateNSView(_ nsView: AppDragSourceView, context: Context) {}
}

/// What the panel shows: the app to drag, one sentence and a way out.
struct AuthorizationDragPanelView: View {

    let onClose: () -> Void

    var body: some View {
        HStack(spacing: Theme.Space.s12) {
            AppDragSource()
                .frame(width: 56, height: 56)
            VStack(alignment: .leading, spacing: Theme.Space.s4) {
                Text(L("把我拖进左边的列表"))
                    .font(Theme.ui(Theme.Size.s14, .semibold))
                    .foregroundStyle(Theme.fg)
                Text(L("系统设置 → 隐私与安全性"))
                    .font(Theme.ui(Theme.Size.s12))
                    .foregroundStyle(Theme.muted)
            }
            Spacer(minLength: 0)
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(Theme.ui(Theme.Size.s12, .semibold))
                    .foregroundStyle(Theme.muted)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L("关闭"))
        }
        .padding(Theme.Space.s16)
        .background(
            RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous)
                .fill(Theme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous)
                .stroke(Theme.border, lineWidth: 1)
        )
        .fixedSize()
    }
}

/// Shows the panel while a permission is still missing.
///
/// It owns its own poll: the permissions page is torn down when the user
/// switches to another tab, and a panel that relied on that page's timer
/// would stay on screen for good.
@MainActor
final class AuthorizationDragPanelController {

    static let shared = AuthorizationDragPanelController()

    private var panel: NSPanel?
    private var kind: AuthorizationKind?
    private var wasGranted = false
    private var pollTimer: Timer?

    /// Opens the panel for one permission, or moves the one that is already
    /// open to that permission.
    ///
    /// The panel exists to put the app into a list that does not have it. The
    /// permissions page reads a snapshot that is cached for five seconds, so
    /// a row can still say 未授权 while the permission is granted already.
    /// Showing the panel then would leave it on screen for good, because the
    /// panel never saw the permission turn up.
    func show(for kind: AuthorizationKind) {
        let granted = AuthorizationDrag.isGranted(kind)
        guard !granted else { return }
        self.kind = kind
        wasGranted = granted
        let panel = self.panel ?? makePanel()
        self.panel = panel
        if !panel.isVisible { panel.orderFrontRegardless() }
        startPolling()
    }

    func hide() {
        pollTimer?.invalidate()
        pollTimer = nil
        kind = nil
        panel?.orderOut(nil)
    }

    private func startPolling() {
        pollTimer?.invalidate()
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.poll() }
        }
        // Registered in .common so the timer is not confined to the default
        // mode. The permission is read at the next tick after the drag ends.
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }

    private func poll() {
        guard let kind else { return }
        let granted = AuthorizationDrag.isGranted(kind)
        if AuthorizationDrag.shouldDismiss(wasGranted: wasGranted, isGranted: granted) { hide() }
    }

    private func makePanel() -> NSPanel {
        let hosting = NSHostingView(rootView: AuthorizationDragPanelView { [weak self] in
            self?.hide()
        })
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 340, height: 96),
                            styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered,
                            defer: false)
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        // System Settings takes the focus as soon as it opens; the panel has
        // to stay up anyway.
        panel.hidesOnDeactivate = false
        panel.contentView = hosting
        panel.setContentSize(hosting.fittingSize)
        if let screen = settingsScreen() {
            let frame = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: frame.maxX - panel.frame.width - 24,
                                         y: frame.maxY - panel.frame.height - 24))
        }
        return panel
    }

    /// The screen the settings window is on.
    private func settingsScreen() -> NSScreen? {
        NSApp.windows.first { $0.isVisible && $0.title == "mac-sir" }?.screen ?? NSScreen.main
    }
}
