import AppKit
import RemoteCore
import SwiftUI

/// The session the wizard window shows.
@MainActor
final class ButtonLearnModel: ObservableObject {
    @Published var session = ButtonLearnSession()

    func note(button: RemoteButton, pressed: Bool, usage: HIDUsageKey, at time: TimeInterval) {
        session.note(button: button, pressed: pressed, usage: usage, at: time)
    }

    func reset() {
        session.reset()
    }
}

/// The guided check of the buttons.
struct ButtonLearnView: View {

    @ObservedObject var model: ButtonLearnModel
    var onClose: () -> Void

    /// The two columns of the list.
    ///
    /// The odd button of an odd list belongs to the left column, so that
    /// every expected button is shown: a button that is not on the page can
    /// not be seen as found.
    private var left: [RemoteButton] {
        Array(ButtonLearnSession.expected.prefix((ButtonLearnSession.expected.count + 1) / 2))
    }

    private var right: [RemoteButton] {
        Array(ButtonLearnSession.expected.suffix(ButtonLearnSession.expected.count / 2))
    }

    var body: some View {
        ThemeSheet(title: L("按键检测")) {
            VStack(alignment: .leading, spacing: Theme.Space.s8) {
                HStack {
                    Text(L("按下遥控器上的每个按键，这里会显示识别到的按键与它的 HID usage；没映射的 usage 会单独列出来。"))
                        .font(Theme.ui(Theme.Size.s12))
                        .foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: Theme.Space.s8)
                    ThemeChip(tone: model.session.isComplete ? .ok : .accent,
                              text: "\(model.session.seenExpectedCount) / \(ButtonLearnSession.expected.count)")
                }
                HStack(alignment: .top, spacing: Theme.Space.s24) {
                    VStack(alignment: .leading, spacing: Theme.Space.s4) {
                        ForEach(left, id: \.self) { button in row(button) }
                    }
                    VStack(alignment: .leading, spacing: Theme.Space.s4) {
                        ForEach(right, id: \.self) { button in row(button) }
                    }
                }
                if let last = model.session.last {
                    Text(L("最近一次：%@ %@ %@", last.button.title, last.pressed ? L("按下") : L("松开"), last.usage.description))
                        .font(Theme.mono())
                        .foregroundStyle(Theme.muted)
                }
                if !model.session.unknown.isEmpty {
                    Text(L("未映射的 usage：") + model.session.unknown.prefix(5).map { $0.usage.description }.joined(separator: " "))
                        .font(Theme.mono())
                        .foregroundStyle(Theme.warningInk)
                        .lineLimit(2)
                }
            }
        } footer: {
            Button(L("重新开始")) { model.reset() }
                .buttonStyle(ThemeGhostButtonStyle())
            Spacer(minLength: 0)
            Button(L("关闭"), action: onClose)
                .buttonStyle(ThemeSecondaryButtonStyle())
        }
        .frame(width: 560, alignment: .leading)
    }

    private func row(_ button: RemoteButton) -> some View {
        let seen = model.session.hasSeen(button)
        return HStack(spacing: Theme.Space.s8) {
            Image(systemName: seen ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 16, weight: .regular))
                .foregroundStyle(seen ? Theme.successInk : Theme.borderStrong)
            Text(button.title)
                .font(Theme.ui(Theme.Size.s14))
                .foregroundStyle(seen ? Theme.fg : Theme.muted)
            Spacer(minLength: Theme.Space.s8)
            Text(model.session.usage(for: button)?.description ?? L("未检测"))
                .font(Theme.mono())
                .foregroundStyle(Theme.muted)
        }
        .frame(minHeight: 32)
    }
}