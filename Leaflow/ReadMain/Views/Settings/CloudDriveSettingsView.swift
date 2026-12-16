import SwiftUI

/// 备份网盘配置页（二级页）：选择激活的备份目的地，管理 WebDAV 配置
struct CloudDriveSettingsView: View {
    @StateObject private var store = BackupDestinationStore.shared
    @State private var sheetItem: SheetItem?
    @State private var configToDelete: WebDAVConfig?
    @State private var showDeleteConfirm = false

    /// 用 Identifiable 包装，确保 .sheet(item:) 在展示时传入正确的配置
    private enum SheetItem: Identifiable {
        case add
        case edit(WebDAVConfig)

        var id: String {
            switch self {
            case .add: return "add"
            case .edit(let config): return config.id.uuidString
            }
        }

        var config: WebDAVConfig? {
            switch self {
            case .add: return nil
            case .edit(let config): return config
            }
        }
    }

    private var isICloudAvailable: Bool { BackupService.shared.isICloudAvailable }

    var body: some View {
        List {
            destinationsSection
            addSection
        }
        .glassSettingsListStyle()
        .navigationTitle("备份网盘")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $sheetItem) { item in
            WebDAVEditView(existing: item.config) { saved in
                store.upsert(saved)
            }
        }
        .alert("删除网盘配置", isPresented: $showDeleteConfirm) {
            Button("删除", role: .destructive) {
                if let c = configToDelete { store.remove(c.id) }
                configToDelete = nil
            }
            Button("取消", role: .cancel) { configToDelete = nil }
        } message: {
            Text("确定要删除「\(configToDelete?.displayName ?? "")」吗？")
        }
    }

    // MARK: - 目的地列表

    private var destinationsSection: some View {
        Section {
            // 内置 iCloud
            destinationRow(
                title: "iCloud 云盘",
                systemImage: "icloud",
                subtitle: isICloudAvailable ? nil : "未登录 iCloud",
                isActive: store.active == .iCloud,
                isEnabled: isICloudAvailable
            ) {
                store.setActive(.iCloud)
            }

            // 用户 WebDAV 配置
            ForEach(store.webDAVConfigs) { config in
                destinationRow(
                    title: config.displayName,
                    systemImage: "externaldrive.connected.to.line.below",
                    subtitle: config.url,
                    isActive: store.active == .webdav(config.id),
                    isEnabled: true
                ) {
                    store.setActive(.webdav(config.id))
                }
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    Button(role: .destructive) {
                        configToDelete = config
                        showDeleteConfirm = true
                    } label: {
                        Label("删除", systemImage: "trash")
                    }
                    Button {
                        sheetItem = .edit(config)
                    } label: {
                        Label("编辑", systemImage: "pencil")
                    }
                    .tint(.blue)
                }
            }
        } header: {
            Text("备份目的地")
        } footer: {
            Text("选中的网盘会用于「备份与同步」页的备份和恢复。左滑可编辑或删除 WebDAV 配置。")
        }
        .glassListMultiRowSection()
    }

    private var addSection: some View {
        Section {
            Button {
                sheetItem = .add
            } label: {
                AppThemeSettingsLabel("添加 WebDAV", systemImage: "plus.circle")
            }
        }
        .glassListSection()
    }

    // MARK: - 行

    @ViewBuilder
    private func destinationRow(
        title: String,
        systemImage: String,
        subtitle: String?,
        isActive: Bool,
        isEnabled: Bool,
        onSelect: @escaping () -> Void
    ) -> some View {
        Button(action: onSelect) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    AppThemeSettingsLabel(title, systemImage: systemImage)
                    if let subtitle {
                        Text(subtitle)
                            .font(.caption)
                            .appThemeText(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                Spacer()
                if isActive {
                    Image(systemName: "checkmark")
                        .foregroundColor(.accentColor)
                        .font(.body.weight(.semibold))
                }
            }
        }
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.5)
    }
}
