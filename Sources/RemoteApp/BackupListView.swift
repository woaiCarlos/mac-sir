import AppKit
import RemoteCore
import SwiftUI

/// The list of backups the window shows.
@MainActor
final class BackupListModel: ObservableObject {

    @Published private(set) var entries: [BackupEntry] = []
    @Published var message: String?

    private let store: BackupStore

    init(store: BackupStore = .default()) {
        self.store = store
    }

    func refresh() {
        do {
            entries = try store.list()
        } catch {
            entries = []
            message = L("读不到备份目录：%@", error.localizedDescription)
        }
    }

    func backup(_ configuration: MappingConfiguration) {
        do {
            let url = try store.write(configuration)
            message = L("已备份为 %@", url.lastPathComponent)
        } catch {
            message = L("备份失败：%@", error.localizedDescription)
        }
        refresh()
    }

    func load(_ entry: BackupEntry) -> MappingConfiguration? {
        do {
            return try store.load(entry)
        } catch {
            message = L("读不了 %@：%@", entry.name, error.localizedDescription)
            return nil
        }
    }

    func delete(_ entry: BackupEntry) {
        do {
            try store.delete(entry)
            message = L("已删除 %@", entry.name)
        } catch {
            message = L("删除失败：%@", error.localizedDescription)
        }
        refresh()
    }
}

/// The backups of the mapping configuration.
struct BackupListView: View {

    @ObservedObject var model: BackupListModel
    @EnvironmentObject private var mappings: MappingStore
    @EnvironmentObject private var profiles: AppProfileStore
    @EnvironmentObject private var pointer: PointerSettingsStore
    var onClose: () -> Void

    var body: some View {
        ThemeSheet(title: L("配置备份")) {
            VStack(alignment: .leading, spacing: Theme.Space.s8) {
                HStack {
                    Text(L("每次导入或恢复前都会自动备份一份；这里可以恢复或删除任意一份。"))
                        .font(Theme.ui(Theme.Size.s12))
                        .foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: Theme.Space.s8)
                    Button(L("立即备份")) { model.backup(current()) }
                        .buttonStyle(ThemeSecondaryButtonStyle())
                }
                if model.entries.isEmpty {
                    Text(L("还没有备份。"))
                        .font(Theme.ui(Theme.Size.s14))
                        .foregroundStyle(Theme.muted)
                } else {
                    Text(L("共 %lld 份，下面的列表可以滚动。", model.entries.count))
                        .font(Theme.ui(Theme.Size.s12))
                        .foregroundStyle(Theme.muted)
                    // The list scrolls: the window has a fixed height, and a
                    // backup that is not on the screen cannot be restored or
                    // deleted any more.
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(model.entries) { entry in
                                HStack {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(entry.name)
                                            .font(Theme.mono())
                                            .foregroundStyle(Theme.fg)
                                        Text(entry.summary)
                                            .font(Theme.ui(Theme.Size.s12))
                                            .foregroundStyle(Theme.muted)
                                    }
                                    Spacer(minLength: Theme.Space.s8)
                                    Button(L("恢复")) { restore(entry) }
                                        .buttonStyle(ThemeGhostButtonStyle())
                                    Button(L("删除")) { model.delete(entry) }
                                        .buttonStyle(ThemeGhostButtonStyle())
                                }
                                .frame(minHeight: Theme.hitHeight)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(height: 320)
                }
                if let message = model.message {
                    Text(message)
                        .font(Theme.ui(Theme.Size.s12))
                        .foregroundStyle(Theme.muted)
                }
            }
        } footer: {
            Spacer(minLength: 0)
            Button(L("关闭"), action: onClose)
                .buttonStyle(ThemeSecondaryButtonStyle())
        }
        .frame(width: 520, alignment: .leading)
        .onAppear { model.refresh() }
    }

    private func current() -> MappingConfiguration {
        mappings.exportConfiguration(pointer: pointer.settings, profiles: profiles.profiles)
    }

    private func restore(_ entry: BackupEntry) {
        guard let configuration = model.load(entry) else { return }
        // A restore can be undone as well.
        model.backup(current())
        mappings.importConfiguration(configuration)
        profiles.replaceAll(configuration.profiles)
        pointer.settings = configuration.pointer.clamped
        model.message = L("已恢复 %@", entry.name)
        model.refresh()
    }
}