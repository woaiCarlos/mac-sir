import AppKit
import RemoteCore
import SwiftUI

/// The packets the HCI panel shows.
@MainActor
final class HCIPanelModel: ObservableObject {

    /// How often the collected packets are published.
    ///
    /// The capture delivers every touch frame as several packets, and the
    /// panel does not have to repaint for each of them.
    static let publishInterval: TimeInterval = 0.2

    @Published private(set) var log = HCIPacketLog()
    @Published private(set) var isConnected = false

    /// The packets that arrived since the last publish.
    private var collected = HCIPacketLog()
    private var publishScheduled = false

    func note(_ packet: HCIPacket) {
        collected.append(packet)
        guard !publishScheduled else { return }
        publishScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.publishInterval) { [weak self] in
            guard let self else { return }
            self.publishScheduled = false
            self.log = self.collected
        }
    }

    func setConnected(_ connected: Bool) {
        isConnected = connected
    }

    func clear() {
        collected.clear()
        log = collected
    }
}

/// The live HCI traffic of the capture daemon.
struct HCIPanelView: View {

    @ObservedObject var model: HCIPanelModel
    var actions: AppActions
    var onClose: () -> Void

    /// How many rows the panel draws.
    ///
    /// The log keeps the last two hundred packets, but the panel draws
    /// twenty of them: the line on top has to say how many are really on
    /// the screen.
    static let visibleRows = 20

    /// How many of the packets are on the screen right now.
    private var shownCount: Int {
        min(Self.visibleRows, model.log.entries.count)
    }

    var body: some View {
        ThemeSheet(title: L("HCI 面板")) {
            VStack(alignment: .leading, spacing: Theme.Space.s8) {
                HStack {
                    Text(L("共 %lld 个报文，其中 ACL %lld 个；显示最近 %lld 条。", model.log.total, model.log.aclCount, shownCount))
                        .font(Theme.ui(Theme.Size.s12))
                        .foregroundStyle(Theme.muted)
                    Spacer(minLength: Theme.Space.s8)
                    ThemeChip(tone: model.isConnected ? .ok : .warn,
                              text: model.isConnected ? L("守护进程已连接") : L("守护进程未连接"))
                }
                // The empty state sits outside the scroll view: the log
                // keeps every packet the daemon ever sent, so controls that
                // hide with the log would be gone after the first one -
                // and an offscreen render never shows what is inside a
                // scroll view.
                emptyState
                // The log scrolls inside its own frame, so twenty lines
                // cannot push the footer out of the window.
                ScrollView {
                    VStack(alignment: .leading, spacing: 1) {
                        ForEach(Array(model.log.entries.prefix(Self.visibleRows).enumerated()), id: \.offset) { _, entry in
                            Text(entry.line)
                                .font(Theme.mono())
                                .foregroundStyle(Theme.fg2)
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                // The empty state sits above the log, so the log has to
                // give the room it needs: the panel is 460 points high and
                // the title and the footer take 96 of them.  Without a
                // daemon there is nothing to scroll through anyway.
                .frame(height: model.isConnected ? 270 : 180)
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
        } footer: {
            Button(L("清空")) { model.clear() }
                .buttonStyle(ThemeGhostButtonStyle())
            Spacer(minLength: 0)
            Button(L("关闭"), action: onClose)
                .buttonStyle(ThemeSecondaryButtonStyle())
        }
        .frame(width: 640, alignment: .leading)
    }
}

private extension HCIPanelView {

    @ViewBuilder
    var emptyState: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s8) {
            if model.isConnected {
                if model.log.entries.isEmpty {
                    Text(L("还没有报文。"))
                        .font(Theme.mono())
                        .foregroundStyle(Theme.muted)
                }
            } else {
                Text(L("抓包守护进程没有运行。装上之后这里会显示遥控器的蓝牙报文。"))
                    .font(Theme.ui(Theme.Size.s12))
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: Theme.Space.s8) {
                    Button(L("打开权限页…")) { actions.openPermissions() }
                        .buttonStyle(ThemeSecondaryButtonStyle())
                }
                Text(L("安装入口在「设置 → 权限」里，安装时 macOS 会要求管理员密码。"))
                    .font(Theme.ui(Theme.Size.s12))
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}