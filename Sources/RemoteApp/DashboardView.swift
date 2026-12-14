import SwiftUI
import RemoteCore

/// What a card of the dashboard shows and which page it leads to.
struct DashboardCardModel: Identifiable {

    let id: String
    let icon: String
    let tint: Color
    let title: String
    let status: String
    let detail: String
    var badge: String?
    let destination: SettingsView.Tab
}

/// One card of the dashboard: an icon, the live state and where it leads.
struct GlassDashboardCard: View {

    let model: DashboardCardModel
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: Theme.Space.s8) {
                HStack(spacing: Theme.Space.s12) {
                    Image(systemName: model.icon)
                        .font(.system(size: 16, weight: .regular))
                        .foregroundStyle(Theme.accentInk)
                        .frame(width: 28, height: 28)
                        .background(Circle().fill(Theme.accentSoft))
                    Text(model.title)
                        .font(Theme.ui(Theme.Size.s16, .semibold))
                        .foregroundStyle(Theme.fg)
                        .tracking(-0.2)
                    Spacer(minLength: 6)
                    if let badge = model.badge {
                        Text(badge)
                            .font(.system(size: 10, weight: .bold))
                            .tracking(0.6)
                            .foregroundStyle(Theme.accentInk)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Theme.accentSoft))
                    }
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Theme.muted)
                }
                Text(model.status)
                    .font(Theme.ui(Theme.Size.s16, .semibold))
                    .foregroundStyle(Theme.fg)
                    .lineLimit(1)
                Text(model.detail)
                    .font(Theme.ui(Theme.Size.s12))
                    .foregroundStyle(Theme.muted)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, minHeight: 92, alignment: .topLeading)
            .themeLinkCard()
        }
        .buttonStyle(.plain)
    }
}

/// The first page of the main window: what the remote is doing right now.
///
/// Every card shows live state and leads to the page that changes it, the way
/// the reference's overview does.
struct DashboardView: View {

    @EnvironmentObject private var status: RemoteStatus
    @EnvironmentObject private var mappings: MappingStore
    @EnvironmentObject private var pointer: PointerSettingsStore
    @EnvironmentObject private var acceleration: TrackpadAccelerationSettingsStore
    @EnvironmentObject private var tiers: PointerSpeedTierSettingsStore
    @EnvironmentObject private var original: OriginalPointerSettingsStore

    @Binding var selection: SettingsView.Tab

    /// The two permission states the window keeps fresh while it is on
    /// screen: a card wall behind another tab asks the system nothing.
    @ObservedObject private var permissionStates = PermissionStates.shared

    /// One row of the card wall.
    private struct Row: Identifiable {
        let id: Int
        let models: [DashboardCardModel]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(rows) { row in
                HStack(alignment: .top, spacing: 12) {
                    ForEach(row.models) { model in
                        GlassDashboardCard(model: model) { selection = model.destination }
                    }
                }
            }
            currentOperation
        }
    }

    // MARK: - Cards

    private var rows: [Row] {
        let all = models
        return stride(from: 0, to: all.count, by: 2).map { index in
            Row(id: index / 2, models: Array(all[index..<min(index + 2, all.count)]))
        }
    }

    private var models: [DashboardCardModel] {
        let customised = RemoteButton.a1962Inputs
            .filter { mappings.isCustomised($0) }
            .count
        // The two states come from the window's own value: reading them from
        // the system is not free, and a card wall that is hidden must not do
        // it at all.
        let inputMonitoring = permissionStates.inputMonitoring
        let accessibility = permissionStates.accessibility
        let granted = (inputMonitoring ? 1 : 0) + (accessibility ? 1 : 0)
        let driverInstalled = VirtualMicrophone.isInstalledCached()
        return [
            DashboardCardModel(
                id: "device",
                icon: status.isConnected ? "tv.fill" : "tv",
                tint: status.isConnected ? Glass.green : Glass.orange,
                title: "设备连接",
                status: status.isConnected ? "遥控器已连接" : "遥控器未连接",
                detail: deviceDetail,
                badge: status.isConnected ? "ONLINE" : "OFFLINE",
                destination: .diagnostics),
            DashboardCardModel(
                id: "mapping",
                icon: "keyboard",
                tint: Glass.purple,
                title: "按键映射",
                status: customised == 0 ? "全部按键用默认动作" : "\(customised) 个按键已自定义",
                detail: "最后按键：\(status.lastButton?.title ?? "—")",
                destination: .mapping),
            DashboardCardModel(
                id: "pointer",
                icon: "cursorarrow.motionlines",
                tint: Glass.blue,
                title: "指针",
                status: pointer.settings.isEnabled ? "指针已启用" : "指针已关闭",
                detail: "档位 \(tiers.settings.tier.title) · 响应 \(original.settings.response.title)",
                destination: .pointer),
            DashboardCardModel(
                id: "scroll",
                icon: "scroll",
                tint: Glass.orange,
                title: "滚动",
                status: pointer.settings.edgeScrollEnabled ? "边缘滚动已启用" : "边缘滚动已关闭",
                detail: "带宽 \(String(format: "%.2f", pointer.settings.edgeScrollWidth)) · 已收到 \(status.touchCount) 帧触摸",
                destination: .scroll),
            DashboardCardModel(
                id: "voice",
                icon: "waveform",
                tint: Glass.green,
                title: "语音",
                status: driverInstalled ? "语音虚拟麦克风已安装" : "语音虚拟麦克风未安装",
                detail: "虚拟麦克风驱动：\(driverInstalled ? "已安装" : "未安装")",
                destination: .voice),
            DashboardCardModel(
                id: "permissions",
                icon: "lock.shield",
                tint: granted == 2 ? Glass.green : Glass.orange,
                title: "权限",
                status: "\(granted)/2 项已授权",
                detail: "输入监控\(inputMonitoring ? "已授权" : "未授权") · 辅助功能\(accessibility ? "已授权" : "未授权")",
                destination: .permissions),
            DashboardCardModel(
                id: "capture",
                icon: "antenna.radiowaves.left.and.right",
                tint: status.captureDaemonConnected ? Glass.cyan : Glass.orange,
                title: "抓包",
                status: status.captureDaemonConnected ? "抓包守护进程已连接" : "抓包守护进程未连接",
                detail: status.captureStatus?.summary ?? "触摸来源：\(status.touchRoute.title)",
                destination: .diagnostics)
        ]
    }

    private var deviceDetail: String {
        guard status.isConnected else { return "等待遥控器接入" }
        let name = status.deviceName.isEmpty ? "Siri Remote" : status.deviceName
        guard let product = status.productID else { return name }
        return "\(name) · 0x\(String(format: "%04X", product))"
    }

    // MARK: - The strip at the bottom

    private var currentOperation: some View {
        HStack(spacing: Theme.Space.s12) {
            Image(systemName: "waveform")
                .font(.system(size: 16, weight: .regular))
                .foregroundStyle(Theme.accentInk)
                .frame(width: 28, height: 28)
                .background(Circle().fill(Theme.accentSoft))
            VStack(alignment: .leading, spacing: 2) {
                Text("当前操作")
                    .font(Theme.ui(Theme.Size.s14, .medium))
                    .foregroundStyle(Theme.fg)
                Text(status.recentEvents.first ?? "等待遥控器输入")
                    .font(Theme.ui(Theme.Size.s12))
                    .foregroundStyle(Theme.muted)
                    .lineLimit(1)
            }
            Spacer(minLength: Theme.Space.s8)
            Text("触摸 \(status.touchCount) 帧 · 按键 \(status.buttonCount) 次")
                .font(Theme.ui(Theme.Size.s12))
                .foregroundStyle(Theme.muted)
                .monospacedDigit()
        }
        .themeCard()
    }
}
