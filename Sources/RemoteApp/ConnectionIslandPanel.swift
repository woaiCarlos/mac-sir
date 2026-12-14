import AppKit
import RemoteCore
import SwiftUI

/// The content of the connection island: which remote connected and how much
/// battery it has left.
struct ConnectionIslandView: View {

    let model: String
    let battery: Int?

    var body: some View {
        HStack(spacing: Theme.Space.s12) {
            ThemeDot(tone: .ok)
            Text(model.isEmpty ? "A1962 Siri Remote" : model)
                .font(Theme.ui(Theme.Size.s14, .semibold))
                .foregroundStyle(Theme.fg)
                .lineLimit(1)
            if let battery {
                Text("\(battery)%")
                    .font(Theme.ui(Theme.Size.s12))
                    .foregroundStyle(Theme.muted)
                    .monospacedDigit()
            }
        }
        .padding(.horizontal, Theme.Space.s16)
        .frame(width: ConnectionIslandLayout.size.width,
               height: ConnectionIslandLayout.size.height)
        .background(Capsule().fill(Theme.surface))
        .overlay(Capsule().stroke(Theme.border, lineWidth: 1))
    }
}

/// The floating window of the connection island.
///
/// It appears when a remote connects and folds away after
/// `ConnectionIslandLayout.dismissal` seconds, the way the reference's
/// controller does with a one shot timer of 5.2 seconds; a remote that goes
/// away hides it at once.
@MainActor
final class ConnectionIslandController {

    private var panel: NSPanel?
    private var dismissal: Timer?

    /// Shows the island for a remote that just connected.
    func present(model: String, battery: Int?) {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        hideImmediately()
        let panel = makePanel(model: model, battery: battery)
        panel.setFrame(ConnectionIslandLayout.frame(for: screen.frame,
                                                   statusBarThickness: NSStatusBar.system.thickness),
                       display: true)
        panel.orderFrontRegardless()
        self.panel = panel
        dismissal = Timer.scheduledTimer(withTimeInterval: ConnectionIslandLayout.dismissal,
                                         repeats: false) { [weak self] _ in
            Task { @MainActor in self?.hideImmediately() }
        }
    }

    /// Takes the island off the screen.
    func hideImmediately() {
        dismissal?.invalidate()
        dismissal = nil
        panel?.orderOut(nil)
        panel = nil
    }

    private func makePanel(model: String, battery: Int?) -> NSPanel {
        let hosting = NSHostingView(rootView: ConnectionIslandView(model: model, battery: battery))
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: ConnectionIslandLayout.size),
                            styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered,
                            defer: false)
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        // The island only reports; it must not take a click away from the app
        // the user is working in.
        panel.ignoresMouseEvents = true
        panel.contentView = hosting
        return panel
    }
}