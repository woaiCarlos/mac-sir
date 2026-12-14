import SwiftUI
import RemoteCore

/// The pointer calibration wizard.
struct CalibrationView: View {

    @ObservedObject var session: CalibrationSession
    let allowedStep: Double
    let onClose: () -> Void

    var body: some View {
        ThemeSheet(title: L("指针校准")) {
            VStack(alignment: .leading, spacing: Theme.Space.s12) {
                switch session.step {
                case let .moving(direction):
                    Text(L("请在触摸面上%@，划得长一些、直一些。", direction.title))
                        .font(Theme.ui(Theme.Size.s14))
                        .foregroundStyle(Theme.fg)
                        .fixedSize(horizontal: false, vertical: true)
                    // A hand drawn bar: ProgressView does not rasterise offscreen,
                    // which is how the interface is verified.
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(Theme.surface3)
                            .frame(width: 380, height: 6)
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(Theme.accent)
                            .frame(width: 380 * session.progress, height: 6)
                    }
                    .frame(width: 380, height: 6)
                    Text(L("收集到足够的位移后自动进入下一步。"))
                        .font(Theme.ui(Theme.Size.s12))
                        .foregroundStyle(Theme.muted)
                case let .failed(message):
                    ThemeBanner(tone: .bad,
                                icon: "exclamationmark.triangle",
                                title: L("校准没有完成"),
                                message: message)
                case let .done(result):
                    VStack(alignment: .leading, spacing: Theme.Space.s4) {
                        Text(L("推导结果"))
                            .font(Theme.ui(Theme.Size.s14, .semibold))
                            .foregroundStyle(Theme.fg)
                        resultRow(L("交换 X / Y 轴"), on: result.swapAxes)
                        resultRow(L("反转 X 轴"), on: result.invertHorizontal)
                        resultRow(L("反转 Y 轴"), on: result.invertVertical)
                    }
                }
            }
        } footer: {
            Button(L("重新开始")) { session.begin(allowedStep: allowedStep) }
                .buttonStyle(ThemeGhostButtonStyle())
            Spacer(minLength: 0)
            // The result is what the primary button belongs to: while the
            // wizard is still collecting, there is nothing to apply.
            if isDone {
                Button(L("应用")) {
                    session.apply()
                    onClose()
                }
                .buttonStyle(ThemePrimaryButtonStyle())
            }
            Button(L("关闭")) { onClose() }
                .buttonStyle(ThemeSecondaryButtonStyle())
        }
        .frame(width: 420)
    }

    private func resultRow(_ title: String, on: Bool) -> some View {
        HStack {
            Text(title)
                .font(Theme.ui(Theme.Size.s14))
                .foregroundStyle(Theme.fg2)
            Spacer(minLength: Theme.Space.s8)
            ThemeChip(tone: on ? .accent : .idle, text: on ? L("开") : L("关"))
        }
        .frame(minHeight: 32)
    }

    private var isDone: Bool {
        if case .done = session.step { return true }
        return false
    }
}