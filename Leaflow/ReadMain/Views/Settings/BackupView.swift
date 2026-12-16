import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    static let qibackup = UTType(exportedAs: "com.qireader.qibackup", conformingTo: .data)
}

struct BackupView: View {
    @StateObject private var prefs = BackupSyncPreferences.shared
    @StateObject private var destinationStore = BackupDestinationStore.shared
    @StateObject private var cloudSync = CloudSyncController.shared
    @State private var isExporting = false
    @State private var estimatedSize: String = ""
    @State private var exportError: String?

    @State private var showImporter = false
    @State private var previewManifest: BackupManifest?
    @State private var showRestoreConfirm = false
    @State private var restoreFile: CopiedImportFile?
    @State private var isRestoring = false
    @State private var restoreResult: String?

    private var isICloudAvailable: Bool { BackupService.shared.isICloudAvailable }

    /// 当前激活目的地
    private var activeDestination: BackupDestination { destinationStore.active }

    /// 当前激活目的地是否可用（iCloud 需登录；WebDAV 恒可用）
    private var isCloudAvailable: Bool {
        switch activeDestination {
        case .iCloud: return isICloudAvailable
        case .webdav: return destinationStore.activeWebDAVConfig != nil
        }
    }

    /// 当前勾选的同步类别
    private var selectedCategories: Set<SyncCategory> { prefs.enabled }



    var body: some View {
        List {
            categoriesSection

            destinationSection

            autoBackupSection

            cloudSyncSection

            forceFullBackupSection

            exportSection

            if let error = exportError {
                Section {
                    Text(error)
                        .foregroundStyle(.red)
                        .font(.caption)
                }
                .glassListSection()
            }

            restoreSection

            if let result = cloudSync.restoreResultMessage ?? restoreResult {
                Section {
                    Text(result)
                        .foregroundStyle(.green)
                        .font(.caption)
                }
                .glassListSection()
            }

        }
        .glassSettingsListStyle()
        .navigationTitle("备份与同步")
        .onAppear {
            updateEstimatedSize()
            refreshCloudStatus()
        }
        .lfOnChange(of: destinationStore.active) {
            cloudSync.clearMessages()
            refreshCloudStatus()
        }
        .copiedFileImporter(
            isPresented: $showImporter,
            allowedContentTypes: [.qibackup, .data],
            allowsMultipleSelection: false,
            onSelection: handleFileImport
        )
        .alert("确认恢复", isPresented: $showRestoreConfirm) {
            Button("恢复", role: .destructive) {
                performRestore()
            }
            Button("取消", role: .cancel) {
                restoreFile = nil
                previewManifest = nil
            }
        } message: {
            if let m = previewManifest {
                Text(Self.restoreMessage(for: m))
            } else {
                Text("确定要从备份恢复吗？这将覆盖当前所有数据。")
            }
        }
        .alert("从\(destinationStore.activeDisplayName)恢复", isPresented: $cloudSync.showRestoreConfirm) {
            Button("恢复", role: .destructive) {
                performCloudRestore()
            }
            Button("取消", role: .cancel) {
                cloudSync.pendingRestoreManifest = nil
            }
        } message: {
            if let m = cloudSync.pendingRestoreManifest {
                Text(Self.restoreMessage(for: m))
            } else {
                Text("确定要从\(destinationStore.activeDisplayName)恢复吗？这将覆盖当前所有数据。")
            }
        }
    }

    // MARK: - 备份目的地选择

    private var destinationSection: some View {
        Section {
            NavigationLink(destination: CloudDriveSettingsView()) {
                HStack {
                    AppThemeSettingsLabel("备份目的地", systemImage: "externaldrive.badge.icloud")
                    Spacer()
                    Text(destinationStore.activeDisplayName)
                        .appThemeText(.secondary)
                        .font(.subheadline)
                }
            }
        } footer: {
            Text("选择备份到 iCloud 或 WebDAV 网盘，可在网盘配置页添加并切换。")
        }
        .glassListSection()
    }

    // MARK: - 自动备份

    private var autoBackupSection: some View {
        Section {
            Picker("自动备份", selection: $prefs.autoBackupFrequency) {
                ForEach(AutoBackupFrequency.allCases) { freq in
                    Text(freq.displayName).tag(freq)
                }
            }

            if prefs.autoBackupFrequency != .never, let last = prefs.lastAutoBackupDate {
                HStack {
                    Text("上次自动备份")
                    Spacer()
                    Text(Self.dateFormatter.string(from: last))
                        .appThemeText(.secondary)
                }
            }
        } footer: {
            Text("开启后，App 进入后台时会自动备份到当前选择的网盘目的地。")
        }
        .glassListSection()
    }

    // MARK: - 网盘同步区域（按激活目的地分派）

    @ViewBuilder
    private var cloudSyncSection: some View {
        Section {
            if isCloudAvailable {
                Button {
                    performCloudBackup()
                } label: {
                    HStack {
                        AppThemeSettingsLabel("备份到\(destinationStore.activeDisplayName)", systemImage: "icloud.and.arrow.up")
                        Spacer()
                        if cloudSync.isBackingUp { ProgressView() }
                    }
                }
                .disabled(cloudSync.isBusy)

                Button {
                    prepareCloudRestore()
                } label: {
                    HStack {
                        AppThemeSettingsLabel("从\(destinationStore.activeDisplayName)恢复", systemImage: "icloud.and.arrow.down")
                        Spacer()
                        if cloudSync.isRestoring { ProgressView() }
                    }
                }
                .disabled(cloudSync.isBusy)

                if let last = cloudSync.lastBackup {
                    HStack {
                        Text("上次备份")
                        Spacer()
                        Text(Self.dateFormatter.string(from: last))
                            .appThemeText(.secondary)
                    }
                }
            } else {
                Label(unavailableMessage, systemImage: "xmark.icloud")
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("网盘同步")
        } footer: {
            if isCloudAvailable {
                Text(cloudSync.statusText ?? cloudFooterHint)
            } else {
                Text(unavailableFooter)
            }
        }
        .glassListMultiRowSection()

        if let error = cloudSync.errorText {
            Section {
                Text(error)
                    .foregroundStyle(.red)
                    .font(.caption)
            }
            .glassListSection()
        }
    }

    // MARK: - 强制全量备份（仅 WebDAV）

    @ViewBuilder
    private var forceFullBackupSection: some View {
        if isCloudAvailable, case .webdav = activeDestination {
            Section {
                Button {
                    performCloudBackup(forceFull: true)
                } label: {
                    AppThemeSettingsLabel("强制全量备份", systemImage: "arrow.triangle.2.circlepath")
                }
                .disabled(cloudSync.isBusy)
            } footer: {
                Text("平时备份只上传变化的文件（增量）。若怀疑网盘上的备份与本机对不上——比如远端文件被误删、损坏，或换了网盘账号——可用此功能清除本地同步记录并完整重传一次。完成后会自动恢复为增量备份。")
            }
            .glassListSection()
        }
    }

    private var unavailableMessage: String {
        switch activeDestination {
        case .iCloud: return "iCloud 不可用"
        case .webdav: return "WebDAV 配置不可用"
        }
    }
    private var unavailableFooter: String {
        switch activeDestination {
        case .iCloud: return "请在系统设置中登录 iCloud 并开启 iCloud 云盘后使用"
        case .webdav: return "请在「备份目的地」中重新选择或配置 WebDAV"
        }
    }

    private var cloudFooterHint: String {
        switch activeDestination {
        case .iCloud:
            return "备份到 iCloud 云盘后，可在你的其他设备上恢复。仅会上传发生变化的文件。"
        case .webdav:
            return "备份到 WebDAV 网盘后，可在其他设备上恢复。仅会上传发生变化的文件，未改动的大文件不重传。"
        }
    }


    // MARK: - 同步内容区域

    private var categoriesSection: some View {
        Section {
            NavigationLink(destination: SyncCategoriesView()) {
                HStack {
                    AppThemeSettingsLabel("同步内容", systemImage: "checkmark.circle")
                    Spacer()
                    Text("\(selectedCategories.count)/\(SyncCategory.allCases.count) 项")
                        .appThemeText(.secondary)
                        .font(.subheadline)
                }
            }
        } footer: {
            Text("选择要备份和同步的数据类别")
        }
        .glassListSection()
    }

    // MARK: - 导出备份区域

    private var exportSection: some View {
        Section {
            if !estimatedSize.isEmpty {
                HStack {
                    Text("预估大小")
                    Spacer()
                    Text(estimatedSize)
                        .appThemeText(.secondary)
                }
            }

            Button {
                performExport()
            } label: {
                HStack {
                    AppThemeSettingsLabel("导出备份文件", systemImage: "square.and.arrow.up")
                    Spacer()
                    if isExporting {
                        ProgressView()
                    }
                }
            }
            .disabled(isExporting)
        } header: {
            Text("导出")
        } footer: {
            Text("将勾选的数据打包为 .qibackup 文件，可离线分享")
        }
        .glassListMultiRowSection()
    }

    // MARK: - 导入恢复区域

    private var restoreSection: some View {
        Section {
            Button {
                showImporter = true
            } label: {
                HStack {
                    AppThemeSettingsLabel("从文件恢复", systemImage: "square.and.arrow.down")
                    Spacer()
                    if isRestoring {
                        ProgressView()
                    }
                }
            }
            .disabled(isRestoring)
        } header: {
            Text("恢复")
        } footer: {
            Text("从 .qibackup 文件恢复所选数据，会覆盖当前数据并立即生效，无需重启 App。")
        }
        .glassListSection()
    }

    // MARK: - 网盘操作（委托给常驻控制器，返回上级页面不中断）

    private func refreshCloudStatus() {
        guard isCloudAvailable else { return }
        cloudSync.refreshLastBackup(destination: activeDestination, config: destinationStore.activeWebDAVConfig)
    }

    private func performCloudBackup(forceFull: Bool = false) {
        cloudSync.backup(
            destination: activeDestination,
            displayName: destinationStore.activeDisplayName,
            config: destinationStore.activeWebDAVConfig,
            categories: selectedCategories,
            forceFull: forceFull
        )
    }

    private func prepareCloudRestore() {
        cloudSync.preparePreview(
            destination: activeDestination,
            config: destinationStore.activeWebDAVConfig
        )
    }

    private func performCloudRestore() {
        cloudSync.restore(
            destination: activeDestination,
            config: destinationStore.activeWebDAVConfig,
            categories: selectedCategories
        )
    }


    private static func restoreMessage(for m: BackupManifest) -> String {
        let dateStr = dateFormatter.string(from: m.createdAt)
        let items = m.counts.map { "\($0.key) \($0.value)个" }.joined(separator: "、")
        return "将恢复以下备份数据（会覆盖当前数据）：\n\n备份时间：\(dateStr)\n设备：\(m.deviceName)\nApp版本：\(m.appVersion)\n包含：\(items)\n\n恢复完成后将立即生效，无需重启 App。"
    }

    // MARK: - 导出

    private func performExport() {
        isExporting = true
        exportError = nil
        Task {
            do {
                let url = try await BackupService.shared.exportBackup(categories: selectedCategories)
                presentShareSheet(url: url)
            } catch {
                exportError = "导出失败：\(error.localizedDescription)"
            }
            isExporting = false
        }
    }

    // MARK: - 导入

    private func handleFileImport(_ result: Result<[CopiedImportFile], Error>) {
        switch result {
        case .success(let files):
            guard let file = files.first else { return }
            exportError = nil
            Task {
                do {
                    let manifest = try await BackupService.shared.previewBackupAsync(from: file.url)
                    previewManifest = manifest
                    restoreFile = file
                    showRestoreConfirm = true
                } catch {
                    exportError = "无法读取备份：\(error.localizedDescription)"
                }
            }
        case .failure(let error):
            exportError = "选择文件失败：\(error.localizedDescription)"
        }
    }

    private func performRestore() {
        guard let file = restoreFile else { return }
        isRestoring = true
        restoreResult = nil
        exportError = nil
        Task {
            defer { withExtendedLifetime(file) {} }
            do {
                let result = try await BackupService.shared.restoreBackup(from: file.url, categories: selectedCategories)
                restoreResult = "\(result.message)，已立即生效"
            } catch {
                exportError = "恢复失败：\(error.localizedDescription)"
            }
            isRestoring = false
            restoreFile = nil
            previewManifest = nil
        }
    }

    // MARK: - 辅助

    private func updateEstimatedSize() {
        let categories = selectedCategories
        Task {
            let bytes = await BackupService.shared.estimateBackupSizeAsync(categories: categories)
            estimatedSize = BackupService.formatSize(bytes)
        }
    }

    private func presentShareSheet(url: URL) {
        let activityVC = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        guard let windowScene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
              let rootVC = windowScene.windows.first?.rootViewController else { return }
        var topVC = rootVC
        while let presented = topVC.presentedViewController {
            topVC = presented
        }
        activityVC.popoverPresentationController?.sourceView = topVC.view
        topVC.present(activityVC, animated: true)
    }

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        return f
    }()
}
