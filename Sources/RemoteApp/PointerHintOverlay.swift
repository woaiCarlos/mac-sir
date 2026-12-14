import AppKit
import SwiftUI

/// What the hint next to the pointer shows.
final class PointerHintModel: ObservableObject {
    @Published var title: String = ""
}

/// The small panel next to the pointer that says what just happened.
///
/// It names a state and nothing else: a hint that stays on screen while the
/// user is working is in the way of what they are pointing at.
struct PointerHintView: View {

    @ObservedObject var model: PointerHintModel

    var body: some View {
        HStack(spacing: Theme.Space.s8) {
            Circle()
                .fill(Theme.accent)
                .frame(width: 8, height: 8)
            Text(model.title)
                .font(Theme.ui(Theme.Size.s14, .semibold))
                .foregroundStyle(Theme.fg)
        }
        .padding(.horizontal, Theme.Space.s12)
        .padding(.vertical, Theme.Space.s8)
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

/// Shows a hint next to the pointer for a moment, without taking the focus
/// and without swallowing a click.
@MainActor
final class PointerHintController {

    /// How long a hint stays on screen.
    public static let visibleSeconds: TimeInterval = 1.5

    private let model = PointerHintModel()
    private var panel: NSPanel?
    /// The timer that follows the pointer while the panel is up.
    private var followTimer: Timer?
    /// The timer that takes the panel down again.
    private var hideTimer: Timer?
    /// What the panel showed last, so it is only measured when it changes.
    private var contentKey = ""

    /// How far the panel sits from the pointer, in points.
    private let offset = CGPoint(x: 20, y: -20)

    /// Names something next to the pointer for `visibleSeconds`.
    func show(_ title: String) {
        model.title = title
        let panel = self.panel ?? makePanel()
        self.panel = panel
        if title != contentKey {
            contentKey = title
            if let hosting = panel.contentView as? NSHostingView<PointerHintView> {
                panel.setContentSize(hosting.fittingSize)
            }
        }
        if !panel.isVisible { panel.orderFrontRegardless() }
        follow()
        if followTimer == nil {
            // The pointer is moved by the touch surface, so the panel has to
            // follow it at display rate and not at the rate of the gesture
            // timer.
            followTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.follow() }
            }
        }
        hideTimer?.invalidate()
        hideTimer = Timer.scheduledTimer(withTimeInterval: Self.visibleSeconds, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.hide() }
        }
    }

    func hide() {
        followTimer?.invalidate()
        followTimer = nil
        hideTimer?.invalidate()
        hideTimer = nil
        panel?.orderOut(nil)
    }

    /// Puts the panel next to the pointer, inside the screen the pointer is on.
    private func follow() {
        guard let panel, panel.isVisible else { return }
        let pointer = NSEvent.mouseLocation
        var origin = CGPoint(x: pointer.x + offset.x,
                             y: pointer.y + offset.y - panel.frame.height)
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(pointer) }) ?? NSScreen.main {
            let frame = screen.visibleFrame
            origin.x = min(max(origin.x, frame.minX + 8), frame.maxX - panel.frame.width - 8)
            origin.y = min(max(origin.y, frame.minY + 8), frame.maxY - panel.frame.height - 8)
        }
        panel.setFrameOrigin(origin)
    }

    private func makePanel() -> NSPanel {
        let hosting = NSHostingView(rootView: PointerHintView(model: model))
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 160, height: 36),
                            styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered,
                            defer: false)
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        // The indicator must never take a click of the remote or of the mouse.
        panel.ignoresMouseEvents = true
        panel.contentView = hosting
        return panel
    }
}
