import Foundation
import Combine
import UIKit

/// 网盘备份/恢复的运行控制器（单例）。
///
/// 关键点：备份/恢复任务和进度状态都由这个常驻单例持有，
/// 而不是写在某个 View 的 @State 上。这样用户返回上级页面、销毁 BackupView，
/// 正在进行的上传/下载也不会中断；再次进入页面能继续看到实时进度。
@MainActor
final class CloudSyncController: ObservableObject {
    static let shared = CloudSyncController()
    private init() {}

    enum Phase: Equatable {
        case idle
        case backingUp
        case previewing
        case restoring
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var statusText: String?
    @Published private(set) var errorText: String?
    @Published private(set) var lastBackup: Date?

    /// 恢复成功后的提示文案（供页面展示），nil 表示无
    @Published private(set) var restoreResultMessage: String?

    /// 预览到的待确认 manifest（恢复前展示给用户确认）
    @Published var pendingRestoreManifest: BackupManifest?
    /// 触发恢复确认弹窗
    @Published var showRestoreConfirm = false

    /// 运行中的任务句柄，持有以脱离 View 生命周期
    @Published private var runningTask: Task<Void, Never>?
    /// 同步可取消引用，供 UIKit `BackgroundTaskLease` 过期回调同步取消（零异步延迟）
    private let activeTaskCancelRef = LockedState<Task<Void, Never>?>(nil)
    @Published private var refreshTask: Task<Void, Never>?
    @Published private var refreshGeneration: UInt64 = 0

    var isBackingUp: Bool { phase == .backingUp }
    var isRestoring: Bool { phase == .previewing || phase == .restoring }
    var isBusy: Bool { phase != .idle }

    // MARK: - 上次备份时间

    func refreshLastBackup(destination: BackupDestination, config: WebDAVConfig?) {
        refreshTask?.cancel()
        refreshGeneration &+= 1
        let gen = refreshGeneration
        refreshTask = Task { [weak self] in
            let fetched: Date?
            switch destination {
            case .iCloud:
                fetched = await BackupService.shared.iCloudLastBackupDate()
            case .webdav:
                if let config {
                    fetched = await BackupService.shared.webDAVLastBackupDate(config: config)
                } else {
                    fetched = nil
                }
            }
            guard let self, !Task.isCancelled, self.refreshGeneration == gen else { return }
            self.lastBackup = fetched
        }
    }

    func clearMessages() {
        errorText = nil
        statusText = nil
    }

    private func beginBackgroundLease() -> BackgroundTaskLease {
        let cancelRef = activeTaskCancelRef
        return BackgroundTaskLease.begin(name: "Leaflow-CloudBackup") {
            cancelRef.value?.cancel()
        }
    }

    // MARK: - 备份

    func backup(
        destination: BackupDestination,
        displayName: String,
        config: WebDAVConfig?,
        categories: Set<SyncCategory>,
        forceFull: Bool = false
    ) {
        guard phase == .idle else { return }
        phase = .backingUp
        errorText = nil
        restoreResultMessage = nil
        statusText = forceFull ? "正在准备全量备份到\(displayName)..." : "正在备份到\(displayName)..."

        let bgLease = beginBackgroundLease()

        let task = Task { [weak self] in
            defer {
                self?.activeTaskCancelRef.value = nil
                bgLease.end()
            }
            guard let self else { return }
            var uploadedCount = 0
            do {
                switch destination {
                case .iCloud:
                    try await BackupService.shared.backupToICloud(categories: categories)
                    self.statusText = "备份完成，iCloud 将在后台上传变动文件"
                case .webdav:
                    guard let config else { throw CloudOpError.noWebDAVConfig }
                    if forceFull {
                        WebDAVClient.clearSyncState(for: config.id)
                    }
                    try await BackupService.shared.backupToWebDAV(config: config, categories: categories) { current, total, fileName in
                        uploadedCount = current
                        self.statusText = "正在上传 \(current)/\(total)：\(Self.displayFileName(fileName))"
                    }
                    self.statusText = "备份完成"
                }
                self.refreshLastBackup(destination: destination, config: config)
                BackupSyncPreferences.shared.recordAutoBackupCompleted()
            } catch {
                if case .webdav = destination, uploadedCount > 0 {
                    self.errorText = "\(displayName)备份中断（已上传 \(uploadedCount) 个文件）：\(error.localizedDescription)\n再次点击「备份」可从断点继续。"
                } else {
                    self.errorText = "\(displayName)备份失败：\(error.localizedDescription)"
                }
                self.statusText = nil
            }
            self.phase = .idle
            self.runningTask = nil
        }
        runningTask = task
        activeTaskCancelRef.value = task
    }

    // MARK: - 恢复预览

    func preparePreview(destination: BackupDestination, config: WebDAVConfig?) {
        guard phase == .idle else { return }
        phase = .previewing
        errorText = nil
        statusText = "正在读取备份信息..."

        let bgLease = beginBackgroundLease()

        let task = Task { [weak self] in
            defer {
                self?.activeTaskCancelRef.value = nil
                bgLease.end()
            }
            guard let self else { return }
            do {
                let manifest: BackupManifest
                switch destination {
                case .iCloud:
                    manifest = try await BackupService.shared.previewICloudBackup()
                case .webdav:
                    guard let config else { throw CloudOpError.noWebDAVConfig }
                    manifest = try await BackupService.shared.previewWebDAVBackup(config: config)
                }
                self.pendingRestoreManifest = manifest
                self.showRestoreConfirm = true
            } catch {
                self.errorText = "无法读取备份：\(error.localizedDescription)"
            }
            self.statusText = nil
            self.phase = .idle
            self.runningTask = nil
        }
        runningTask = task
        activeTaskCancelRef.value = task
    }

    // MARK: - 执行恢复

    func restore(
        destination: BackupDestination,
        config: WebDAVConfig?,
        categories: Set<SyncCategory>
    ) {
        guard phase == .idle else { return }
        phase = .restoring
        errorText = nil
        statusText = "正在下载并恢复（含大文件可能较慢）..."

        let bgLease = beginBackgroundLease()

        let task = Task { [weak self] in
            defer {
                self?.activeTaskCancelRef.value = nil
                bgLease.end()
            }
            guard let self else { return }
            do {
                let result: BackupRestoreResult
                switch destination {
                case .iCloud:
                    result = try await BackupService.shared.restoreFromICloud(categories: categories)
                case .webdav:
                    guard let config else { throw CloudOpError.noWebDAVConfig }
                    result = try await BackupService.shared.restoreFromWebDAV(config: config, categories: categories) { current, total, fileName in
                        self.statusText = "正在下载 \(current)/\(total)：\(Self.displayFileName(fileName))"
                    }
                }
                self.restoreResultMessage = "\(result.message)，已立即生效"
                self.statusText = nil
            } catch {
                self.errorText = "恢复失败：\(error.localizedDescription)"
                self.statusText = nil
            }
            self.pendingRestoreManifest = nil
            self.phase = .idle
            self.runningTask = nil
        }
        runningTask = task
        activeTaskCancelRef.value = task
    }

    // MARK: - 错误

    enum CloudOpError: LocalizedError {
        case noWebDAVConfig
        var errorDescription: String? {
            switch self {
            case .noWebDAVConfig: return "未找到 WebDAV 配置，请在「备份目的地」中重新选择"
            }
        }
    }

    // MARK: - 文件名友好显示

    /// 把数据树内部的相对路径转成对用户友好的名称
    static func displayFileName(_ relativePath: String) -> String {
        let topLevelNames: [String: String] = [
            "manifest.json": "备份清单",
            "booksources.json": "书源配置",
            "legado_kv_cache.json": "书源状态缓存",
            "legado_cookies.json": "登录状态",
            "chapter_rules.json": "目录规则",
            "bookshelf.json": "书架",
            "groups.json": "分组",
            "readtimes.json": "阅读时长",
            "pinnedbooks.json": "置顶书籍",
            "pinnedexplore.json": "置顶发现",
            "bookmarks.json": "书签",
            "replace_rules.json": "替换规则",
            "tts_sources.json": "朗读源",
            "reading_stats.json": "阅读统计",
            "reading_settings.json": "阅读设置",
            "highlight_rules_settings.json": "正则高亮",
            "app_settings.json": "App 设置",
            "custom_fonts_meta.json": "字体信息",
            "local_books_metadata.json": "本地书信息"
        ]
        if let name = topLevelNames[relativePath] { return name }

        let dirNames: [String: String] = [
            "themes": "主题",
            "custom_fonts": "字体",
            "reader_backgrounds": "阅读背景",
            "chapter_title_assets": "章节标题图",
            "highlight_assets": "高亮图片",
            "local_books": "本地书"
        ]
        let components = relativePath.split(separator: "/").map(String.init)
        if let first = components.first, let category = dirNames[first] {
            let leaf = components.last ?? first
            return "\(category)/\(leaf)"
        }
        return components.last ?? relativePath
    }
}
