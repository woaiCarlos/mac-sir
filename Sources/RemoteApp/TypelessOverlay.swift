import AppKit
import RemoteCore
import SwiftUI

/// The spectrum of the voice: one bar per band, on a pale track.
struct SpectrumCapsules: View {

    let bands: [Float]
    var width: CGFloat = 332
    var height: CGFloat = 56

    var body: some View {
        let count = max(bands.count, 1)
        let spacing: CGFloat = 3
        let barWidth = max(1, (width - spacing * CGFloat(count - 1)) / CGFloat(count))
        HStack(alignment: .bottom, spacing: spacing) {
            ForEach(bands.indices, id: \.self) { index in
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(Theme.accent)
                    .frame(width: barWidth, height: max(2, CGFloat(bands[index]) * (height - 16)))
            }
        }
        .frame(width: width, height: height, alignment: .center)
        .padding(Theme.Space.s8)
        .background(
            RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous)
                .fill(Theme.surface3)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous)
                .stroke(Theme.border, lineWidth: 1)
        )
    }
}

/// The Typeless overlay: what mode is running, what the remote expects next,
/// the spectrum of the voice and the text so far.
struct TypelessOverlayView: View {

    @ObservedObject var session: TypelessSession

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s8) {
            HStack {
                Text(session.mode?.title ?? "Typeless")
                    .font(Theme.ui(Theme.Size.s16, .semibold))
                    .foregroundStyle(Theme.fg)
                    .tracking(-0.2)
                Spacer(minLength: Theme.Space.s8)
                Text("Siri")
                    .font(Theme.ui(Theme.Size.s12))
                    .foregroundStyle(Theme.muted)
            }
            if !session.title.isEmpty {
                Text(session.title)
                    .font(Theme.ui(Theme.Size.s14, .medium))
                    .foregroundStyle(Theme.fg)
            }
            if session.showsSpectrum {
                SpectrumCapsules(bands: session.bands)
            }
            if !session.transcript.isEmpty {
                Text(session.transcript)
                    .font(Theme.ui(Theme.Size.s14))
                    .foregroundStyle(Theme.fg)
                    .lineLimit(3)
            }
            if let message = session.message {
                Text(message)
                    .font(Theme.ui(Theme.Size.s12))
                    .foregroundStyle(Theme.warningInk)
                    .lineLimit(3)
            }
        }
        .padding(Theme.Space.s16)
        .frame(width: 360, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                .fill(Theme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                .stroke(Theme.border, lineWidth: 1)
        )
    }
}

/// Watches the layout of the screens and lets the observer go when the
/// box is gone.
private final class ScreenObserver {

    private let token: NSObjectProtocol

    init(onChange: @escaping @Sendable () -> Void) {
        token = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { _ in onChange() }
    }

    deinit {
        NotificationCenter.default.removeObserver(token)
    }
}

/// Shows the overlay while a session is open, without taking the focus away
/// from the app the user is dictating into.
@MainActor
final class TypelessOverlayController {

    private let session: TypelessSession
    private var panel: NSPanel?
    /// The origin the panel was placed at last.  An origin that did not
    /// change is not sent to the window server again.
    private var appliedOrigin: NSPoint?

    /// Watches the layout of the screens.
    private var screenObserver: ScreenObserver?

    init(session: TypelessSession) {
        self.session = session
        screenObserver = ScreenObserver { [weak self] in
            Task { @MainActor in self?.screenLayoutChanged() }
        }
    }

    /// Shows or hides the panel to match the session.
    func sync() {
        if session.isVisible {
            let panel = self.panel ?? makePanel()
            self.panel = panel
            position(panel)
            if !panel.isVisible { panel.orderFrontRegardless() }
        } else if let panel, panel.isVisible {
            panel.orderOut(nil)
        }
    }

    private func makePanel() -> NSPanel {
        let hosting = NSHostingView(rootView: TypelessOverlayView(session: session))
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 360, height: 170),
                            styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered,
                            defer: false)
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.contentView = hosting
        panel.setContentSize(NSSize(width: 360, height: 170))
        return panel
    }

    /// The layout of the screens changed:  the panel has to be placed
    /// again, because the frame it was placed in may be a different one.
    private func screenLayoutChanged() {
        appliedOrigin = nil
    }

    private func position(_ panel: NSPanel) {
        // The screen of the overlay is the screen the system calls the main
        // one.  It follows the pointer and the window that has the focus,
        // and nothing tells that it changed, so it is read every time.
        guard let screen = NSScreen.main else { return }
        // The frame of that screen is read every time as well: it can change
        // while the screen stays the same one (the Dock and the menu bar come
        // and go), and no notification has to accompany that.  Reading it is
        // cheap; the round trip of the placement below is not.
        let frame = screen.visibleFrame
        let x = frame.midX - panel.frame.width / 2
        let y = frame.maxY - panel.frame.height - 40
        let origin = NSPoint(x: x, y: y)
        // The round trip to the window server is the expensive part of the
        // placement:  an origin that did not change is not sent again.
        if let applied = appliedOrigin, applied == origin { return }
        panel.setFrameOrigin(origin)
        appliedOrigin = origin
    }
}
