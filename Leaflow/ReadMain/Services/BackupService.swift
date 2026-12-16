import Foundation
import UIKit

// MARK: - 备份清单

nonisolated struct BackupManifest: Codable, Sendable {
    let version: Int
    let appVersion: String
    let createdAt: Date
    let deviceName: String
    let deviceId: String?
    /// 各数据项的条目数
    var counts: [String: Int]
    /// 是否包含本地书籍
    var includesLocalBooks: Bool
    /// 本次备份包含的数据类别（v2+；旧备份为 nil，按全部类别处理）
    var categories: [String]?

    static let currentVersion = 3

    /// 备份实际包含的数据类别集合（兼容旧版：无 categories 字段时，按 includesLocalBooks 推断全集）
    var includedCategories: Set<SyncCategory> {
        if let categories {
            return Set(categories.compactMap(SyncCategory.init(rawValue:)))
        }
        // 旧备份：除本地书外的全部类别恒包含，本地书由 includesLocalBooks 决定
        var all = Set(SyncCategory.allCases)
        if !includesLocalBooks { all.remove(.localBooks) }
        return all
    }
}

/// 备份恢复结果
struct BackupRestoreResult: Sendable {
    let manifest: BackupManifest
    let restoredItems: [String]
    var message: String {
        "已恢复 \(restoredItems.count) 项数据（备份于 \(Self.dateFormatter.string(from: manifest.createdAt))）"
    }
    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        return f
    }()
}

// MARK: - 备份服务

@MainActor
final class BackupService {
    static let shared = BackupService()
    private let fm = FileManager.default
    private init() {}

    // MARK: - 目录辅助

    private var documentsDir: URL {
        fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }
    private var appSupportDir: URL {
        fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    }

    // MARK: - 数据树导出（备份与 iCloud 同步共用底座）

    /// 将选定类别的数据项按原始文件镜像写入 `root` 目录，并写入 manifest.json。
    /// - Parameters:
    ///   - categories: 要导出的数据类别集合（未包含的类别会被跳过）
    ///   - incremental: 为 true 时对目录类资源做增量同步（仅复制变动文件、删除多余文件），
    ///     用于 iCloud 镜像目录以减少重传；为 false 时整体覆盖，用于全新的 .qibackup staging 目录。
    func exportDataTree(to root: URL, categories: Set<SyncCategory>, incremental: Bool) throws {
        prepareBackupExport()

        var counts: [String: Int] = [:]
        if categories.contains(.config) {
            try exportBookSources(to: root, counts: &counts)
        }
        if categories.contains(.chapterRules) {
            try exportChapterRules(to: root, counts: &counts)
        }
        if categories.contains(.bookshelf) {
            try exportBookshelfFiles(to: root, counts: &counts)
        }
        if categories.contains(.bookmarks) {
            try exportBookmarkFile(to: root, counts: &counts)
        }
        if categories.contains(.replaceRules) {
            try exportReplaceRules(to: root, counts: &counts)
        }
        if categories.contains(.ttsSources) {
            try exportTtsSources(to: root, counts: &counts)
        }
        if categories.contains(.readingStats) {
            try exportReadingStatistics(to: root)
        }
        if categories.contains(.bookshelf) {
            try exportAppSettingsFile(to: root)
        }
        if categories.contains(.readingSettings) {
            try exportReadingSettingsFile(to: root)
        }
        if categories.contains(.highlightRules) {
            try exportHighlightRules(to: root, counts: &counts, incremental: incremental)
        }
        if categories.contains(.appearance) {
            try exportThemeResources(to: root, counts: &counts, incremental: incremental)
            try exportFontResources(to: root, counts: &counts, incremental: incremental)
            try exportReaderBackgrounds(to: root, incremental: incremental)
            try exportChapterTitleAssets(to: root, counts: &counts, incremental: incremental)
        }
        try exportLocalBooksIfNeeded(categories.contains(.localBooks), to: root, incremental: incremental)
        try writeManifest(to: root, counts: counts, categories: categories)
    }

    private struct ExportMainActorSnapshot: Sendable {
        let documentsDir: URL
        let appSupportDir: URL
        let deviceName: String
        let appVersion: String
        let deviceId: String?
        let readingSettingsData: Data?
        let appSettingsData: Data?
        let fontSourceURLs: [URL]
        let fontMetaData: Data?
        let highlightAssetURLs: [URL]
    }

    private func captureExportSnapshot(categories: Set<SyncCategory>) -> ExportMainActorSnapshot {
        prepareBackupExport()
        let readingSettingsData = categories.contains(.readingSettings) ? exportReadingSettings() : nil
        let appSettingsData = categories.contains(.bookshelf) ? exportAppSettings() : nil

        var fontSourceURLs: [URL] = []
        var fontMetaData: Data? = nil
        if categories.contains(.appearance) {
            let fontsDir = documentsDir.appendingPathComponent("CustomFonts", isDirectory: true)
            var seen = Set<String>()
            for font in CustomFontService.shared.importedFonts where seen.insert(font.fileName).inserted {
                fontSourceURLs.append(fontsDir.appendingPathComponent(font.fileName))
            }
            fontMetaData = CustomFontService.shared.exportFontMetadataForBackup()
        }

        var highlightAssetURLs: [URL] = []
        if categories.contains(.highlightRules),
           let d = AppDatabase.shared.getBlob(key: AppDatabase.BlobKey.highlightLibrary),
           let library = try? JSONDecoder().decode(HighlightLibrary.self, from: d) {
            let styleTexts = library.styles.map(\.css) + library.snippets.map(\.css)
            let assetIDs = ChapterTitleAssetManager.extractAssetIDs(from: styleTexts)
            for id in assetIDs {
                if let url = ChapterTitleAssetManager.shared.localURL(for: id) {
                    highlightAssetURLs.append(url)
                }
            }
        }

        return ExportMainActorSnapshot(
            documentsDir: documentsDir,
            appSupportDir: appSupportDir,
            deviceName: UIDevice.current.name,
            appVersion: AppInfo.marketingVersion,
            deviceId: JSBridgeDeviceIdentifier.value,
            readingSettingsData: readingSettingsData,
            appSettingsData: appSettingsData,
            fontSourceURLs: fontSourceURLs,
            fontMetaData: fontMetaData,
            highlightAssetURLs: highlightAssetURLs
        )
    }

    /// 异步导出数据树：先在 `@MainActor` 排空待写队列并采集轻量内存快照，再于 `BlockingIOExecutor` 完成全部 SQLite 读取、JSON 编码与大目录镜像。
    func exportDataTreeAsync(to root: URL, categories: Set<SyncCategory>, incremental: Bool) async throws {
        let snapshot = captureExportSnapshot(categories: categories)
        await AppDatabase.shared.flushPendingWrites()
        await ChapterCacheDatabase.shared.flushPendingWrites()
        try await BlockingIOExecutor.run {
            try Self.exportDataTreeOffMain(to: root, categories: categories, incremental: incremental, snapshot: snapshot)
        }
    }

    nonisolated private static func exportDataTreeOffMain(
        to root: URL,
        categories: Set<SyncCategory>,
        incremental: Bool,
        snapshot: ExportMainActorSnapshot
    ) throws {
        let fm = FileManager.default
        let db = AppDatabase.shared
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        var counts: [String: Int] = [:]

        if categories.contains(.config) {
            let sources = db.fetchAllBookSources()
            if !sources.isEmpty {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys]
                let data = try encoder.encode(sources)
                try data.write(to: root.appendingPathComponent("booksources.json"), options: .atomic)
                counts["配置文件"] = sources.count
            }
            if let kvSnapshot = LegadoStateStore.shared.exportKvSnapshotData() {
                try kvSnapshot.write(to: root.appendingPathComponent("legado_kv_cache.json"), options: .atomic)
            }
            if let cookieData = CookiePersistenceService.shared.exportPersistedCookiesData() {
                try cookieData.write(to: root.appendingPathComponent("legado_cookies.json"), options: .atomic)
            }
            let jvmFilesSrc = snapshot.appSupportDir
                .appendingPathComponent("LegadoJvmState", isDirectory: true)
                .appendingPathComponent("files", isDirectory: true)
            if fm.fileExists(atPath: jvmFilesSrc.path) {
                let dest = root.appendingPathComponent("legado_jvm_files", isDirectory: true)
                try? fm.removeItem(at: dest)
                try fm.copyItem(at: jvmFilesSrc, to: dest)
            }
        }
        if categories.contains(.chapterRules) {
            let rules = db.fetchAllChapterRules()
            if !rules.isEmpty, let data = try? JSONEncoder().encode(rules) {
                try data.write(to: root.appendingPathComponent("chapter_rules.json"), options: .atomic)
                counts["目录规则"] = rules.count
            }
        }
        if categories.contains(.bookshelf) {
            let encoder = JSONEncoder()
            let books = db.fetchAllBooks()
            if !books.isEmpty {
                try encoder.encode(books).write(to: root.appendingPathComponent("bookshelf.json"), options: .atomic)
                counts["书架"] = books.count
            }
            let groups = db.fetchAllBookGroups()
            if !groups.isEmpty {
                try encoder.encode(groups).write(to: root.appendingPathComponent("groups.json"), options: .atomic)
            }
            var readTimes: [String: Double] = [:]
            var pinnedIds: [String] = []
            for book in books {
                if let t = book.lastReadTime { readTimes[book.id] = t.timeIntervalSince1970 }
                if book.isPinned { pinnedIds.append(book.id) }
            }
            for localBook in db.fetchAllLocalBooks() where localBook.isPinned {
                pinnedIds.append(localBook.id)
            }
            if !readTimes.isEmpty {
                try encoder.encode(readTimes).write(to: root.appendingPathComponent("readtimes.json"), options: .atomic)
            }
            if !pinnedIds.isEmpty {
                try encoder.encode(pinnedIds).write(to: root.appendingPathComponent("pinnedbooks.json"), options: .atomic)
            }
            let pinnedExplore = Array(db.fetchPinnedExploreSources()).sorted()
            if !pinnedExplore.isEmpty {
                try encoder.encode(pinnedExplore).write(to: root.appendingPathComponent("pinnedexplore.json"), options: .atomic)
            }
            if let appSettingsData = snapshot.appSettingsData {
                try appSettingsData.write(to: root.appendingPathComponent("app_settings.json"), options: .atomic)
            }
        }
        if categories.contains(.bookmarks) {
            let grouped = db.fetchAllBookmarksGrouped()
            if !grouped.isEmpty {
                try JSONEncoder().encode(grouped).write(to: root.appendingPathComponent("bookmarks.json"), options: .atomic)
                counts["书签"] = grouped.values.reduce(0) { $0 + $1.count }
            }
        }
        if categories.contains(.replaceRules) {
            let rules = db.fetchAllReplaceRules()
            if !rules.isEmpty {
                try JSONEncoder().encode(rules).write(to: root.appendingPathComponent("replace_rules.json"), options: .atomic)
                counts["替换规则"] = rules.count
            }
        }
        if categories.contains(.ttsSources) {
            let sources = db.fetchAllHttpTts()
            if !sources.isEmpty {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys]
                try encoder.encode(sources).write(to: root.appendingPathComponent("tts_sources.json"), options: .atomic)
                counts["朗读源"] = sources.count
            }
        }
        if categories.contains(.readingStats) {
            let records = db.fetchAllReadingRecords()
            if !records.isEmpty {
                let encoder = JSONEncoder()
                encoder.dateEncodingStrategy = .iso8601
                try encoder.encode(records).write(to: root.appendingPathComponent("reading_stats.json"), options: .atomic)
            }
        }
        if categories.contains(.readingSettings), let readingSettingsData = snapshot.readingSettingsData {
            try readingSettingsData.write(to: root.appendingPathComponent("reading_settings.json"), options: .atomic)
        }
        if categories.contains(.highlightRules) {
            var dict: [String: Any] = ["version": 4]
            if let d = db.getBlob(key: AppDatabase.BlobKey.highlightLibrary) {
                dict["highlightLibrary"] = d.base64EncodedString()
                if let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
                    counts["高亮样式"] = (obj["styles"] as? [Any])?.count ?? 0
                    counts["高亮规则"] = (obj["rules"] as? [Any])?.count ?? 0
                }
            }
            let data = try JSONSerialization.data(withJSONObject: dict, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: root.appendingPathComponent("highlight_rules_settings.json"), options: .atomic)
            let destAssets = root.appendingPathComponent("highlight_assets", isDirectory: true)
            try? fm.removeItem(at: destAssets)
            if !snapshot.highlightAssetURLs.isEmpty {
                try fm.createDirectory(at: destAssets, withIntermediateDirectories: true)
                var copied = 0
                for source in snapshot.highlightAssetURLs where fm.fileExists(atPath: source.path) {
                    try? fm.copyItem(at: source, to: destAssets.appendingPathComponent(source.lastPathComponent))
                    copied += 1
                }
                counts["高亮图片"] = copied
            }
        }
        if categories.contains(.appearance) {
            let themesDir = snapshot.documentsDir.appendingPathComponent("AppThemes", isDirectory: true)
            if fm.fileExists(atPath: themesDir.path) {
                try mirrorDirectoryOffMain(from: themesDir, to: root.appendingPathComponent("themes", isDirectory: true), incremental: incremental)
                let themeCount = (try? fm.contentsOfDirectory(at: themesDir, includingPropertiesForKeys: [.isDirectoryKey]))?.filter {
                    (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                }.count ?? 0
                if themeCount > 0 { counts["主题"] = themeCount }
            }
            let destFonts = root.appendingPathComponent("custom_fonts", isDirectory: true)
            if incremental, fm.fileExists(atPath: destFonts.path) {
                try? fm.removeItem(at: destFonts)
            }
            if !snapshot.fontSourceURLs.isEmpty {
                try fm.createDirectory(at: destFonts, withIntermediateDirectories: true)
                var copiedFonts = 0
                for src in snapshot.fontSourceURLs where fm.fileExists(atPath: src.path) {
                    let dst = destFonts.appendingPathComponent(src.lastPathComponent)
                    try? fm.removeItem(at: dst)
                    try fm.copyItem(at: src, to: dst)
                    copiedFonts += 1
                }
                if copiedFonts > 0 { counts["字体"] = copiedFonts }
            }
            if let fontMeta = snapshot.fontMetaData {
                try fontMeta.write(to: root.appendingPathComponent("custom_fonts_meta.json"), options: .atomic)
            }
            let readerBgDir = snapshot.documentsDir.appendingPathComponent("ReaderBackgrounds", isDirectory: true)
            if fm.fileExists(atPath: readerBgDir.path),
               let bgFiles = try? fm.contentsOfDirectory(at: readerBgDir, includingPropertiesForKeys: nil),
               !bgFiles.isEmpty {
                try mirrorDirectoryOffMain(from: readerBgDir, to: root.appendingPathComponent("reader_backgrounds", isDirectory: true), incremental: incremental)
            }
            let chapterTitleAssetDir = snapshot.appSupportDir.appendingPathComponent("ChapterTitleAssets", isDirectory: true)
            if fm.fileExists(atPath: chapterTitleAssetDir.path),
               let assetFiles = try? fm.contentsOfDirectory(at: chapterTitleAssetDir, includingPropertiesForKeys: nil),
               !assetFiles.isEmpty {
                try mirrorDirectoryOffMain(from: chapterTitleAssetDir, to: root.appendingPathComponent("chapter_title_assets", isDirectory: true), incremental: incremental)
                counts["章节标题图片"] = assetFiles.count
            }
        }
        if categories.contains(.localBooks) {
            let booksDir = snapshot.documentsDir.appendingPathComponent("Books", isDirectory: true)
            if fm.fileExists(atPath: booksDir.path) {
                try mirrorDirectoryOffMain(from: booksDir, to: root.appendingPathComponent("local_books", isDirectory: true), incremental: incremental)
            }
            let localBooks = db.fetchAllLocalBooks()
            if !localBooks.isEmpty {
                try JSONEncoder().encode(localBooks).write(to: root.appendingPathComponent("local_books_metadata.json"), options: .atomic)
            }
        }

        let manifest = BackupManifest(
            version: BackupManifest.currentVersion,
            appVersion: snapshot.appVersion,
            createdAt: Date(),
            deviceName: snapshot.deviceName,
            deviceId: snapshot.deviceId,
            counts: counts,
            includesLocalBooks: categories.contains(.localBooks),
            categories: categories.map(\.rawValue).sorted()
        )
        let manifestEncoder = JSONEncoder()
        manifestEncoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        manifestEncoder.dateEncodingStrategy = .iso8601
        try manifestEncoder.encode(manifest).write(to: root.appendingPathComponent("manifest.json"), options: .atomic)
    }

    nonisolated private static func mirrorDirectoryOffMain(from src: URL, to dest: URL, incremental: Bool) throws {
        let fm = FileManager.default
        guard incremental else {
            try? fm.removeItem(at: dest)
            try fm.copyItem(at: src, to: dest)
            return
        }
        try fm.createDirectory(at: dest, withIntermediateDirectories: true)
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey]
        let srcEntries = (try? fm.contentsOfDirectory(at: src, includingPropertiesForKeys: keys)) ?? []
        var srcNames = Set<String>()
        for entry in srcEntries {
            let name = entry.lastPathComponent
            srcNames.insert(name)
            let target = dest.appendingPathComponent(name)
            let isDir = (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if isDir {
                try mirrorDirectoryOffMain(from: entry, to: target, incremental: true)
            } else if needsCopyOffMain(src: entry, dest: target) {
                try? fm.removeItem(at: target)
                try fm.copyItem(at: entry, to: target)
            }
        }
        let destEntries = (try? fm.contentsOfDirectory(at: dest, includingPropertiesForKeys: nil)) ?? []
        for entry in destEntries where !srcNames.contains(entry.lastPathComponent) {
            try? fm.removeItem(at: entry)
        }
    }

    nonisolated private static func needsCopyOffMain(src: URL, dest: URL) -> Bool {
        guard FileManager.default.fileExists(atPath: dest.path) else { return true }
        let srcVals = try? src.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let destVals = try? dest.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        if srcVals?.fileSize != destVals?.fileSize { return true }
        if let s = srcVals?.contentModificationDate, let d = destVals?.contentModificationDate {
            return s > d
        }
        return false
    }

    // MARK: - 导出备份（.qibackup 文件，供离线分享）

    /// 导出全量备份为 .qibackup ZIP 文件，返回临时文件 URL（全部文件拷贝与 ZIP 打包脱离 `@MainActor` 执行）。
    func exportBackup(categories: Set<SyncCategory>) async throws -> URL {
        let stagingDir = fm.temporaryDirectory
            .appendingPathComponent("backup_staging_\(UUID().uuidString)", isDirectory: true)
        defer {
            Task {
                await BlockingIOExecutor.run {
                    try? FileManager.default.removeItem(at: stagingDir)
                }
            }
        }
        try await exportDataTreeAsync(to: stagingDir, categories: categories, incremental: false)
        return try await BlockingIOExecutor.run {
            try Self.createBackupArchiveOffMain(from: stagingDir)
        }
    }

    private func prepareBackupExport() {
        flushReadingSettingsForBackup()
        flushAppThemeSettingsForBackup()
        reloadFontsForBackup()
        normalizeThemeResourcesForBackup()
        reloadFontsForBackup()
    }

    private func flushReadingSettingsForBackup() {
        ReadingSettings.shared.flushPendingSave()
    }

    private func flushAppThemeSettingsForBackup() {
        AppThemeManager.shared.flushPendingSave()
    }

    private func reloadFontsForBackup() {
        CustomFontService.shared.reloadPersistedFonts(pruneMissingFiles: true)
    }

    private func normalizeThemeResourcesForBackup() {
        ThemeFileManager.shared.normalizeStoredThemeResources()
    }

    private func exportBookSources(to stagingDir: URL, counts: inout [String: Int]) throws {
        let sources = AppDatabase.shared.fetchAllBookSources()
        if !sources.isEmpty {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let data = try encoder.encode(sources)
            try data.write(to: stagingDir.appendingPathComponent("booksources.json"), options: .atomic)
            counts["配置文件"] = sources.count
        }
        // 同步导出 Legado 持久化状态（从 LegadoStateStore.sqlite 导出 JSON 快照 + Cookie 登录态 + RuleBigDataHelp files/）
        if let kvSnapshot = LegadoStateStore.shared.exportKvSnapshotData() {
            try kvSnapshot.write(to: stagingDir.appendingPathComponent("legado_kv_cache.json"), options: .atomic)
        }
        if let cookieData = CookiePersistenceService.shared.exportPersistedCookiesData() {
            try cookieData.write(to: stagingDir.appendingPathComponent("legado_cookies.json"), options: .atomic)
        }
        let jvmStateDir = appSupportDir.appendingPathComponent("LegadoJvmState", isDirectory: true)
        let jvmFilesSrc = jvmStateDir.appendingPathComponent("files", isDirectory: true)
        if fm.fileExists(atPath: jvmFilesSrc.path) {
            let dest = stagingDir.appendingPathComponent("legado_jvm_files", isDirectory: true)
            try? fm.removeItem(at: dest)
            try fm.copyItem(at: jvmFilesSrc, to: dest)
        }
    }

    private func exportChapterRules(to stagingDir: URL, counts: inout [String: Int]) throws {
        let rules = AppDatabase.shared.fetchAllChapterRules()
        if !rules.isEmpty, let data = try? JSONEncoder().encode(rules) {
            try data.write(to: stagingDir.appendingPathComponent("chapter_rules.json"), options: .atomic)
            counts["目录规则"] = rules.count
        }
    }

    private func exportBookshelfFiles(to stagingDir: URL, counts: inout [String: Int]) throws {
        let encoder = JSONEncoder()
        let books = AppDatabase.shared.fetchAllBooks()
        if !books.isEmpty {
            let data = try encoder.encode(books)
            try data.write(to: stagingDir.appendingPathComponent("bookshelf.json"), options: .atomic)
            counts["书架"] = books.count
        }
        let groups = AppDatabase.shared.fetchAllBookGroups()
        if !groups.isEmpty {
            let data = try encoder.encode(groups)
            try data.write(to: stagingDir.appendingPathComponent("groups.json"), options: .atomic)
        }
        // 派生导出 readtimes.json / pinnedbooks.json 保持与历史备份格式 100% 互通
        var readTimes: [String: Double] = [:]
        var pinnedIds: [String] = []
        for book in books {
            if let t = book.lastReadTime { readTimes[book.id] = t.timeIntervalSince1970 }
            if book.isPinned { pinnedIds.append(book.id) }
        }
        for localBook in AppDatabase.shared.fetchAllLocalBooks() where localBook.isPinned {
            pinnedIds.append(localBook.id)
        }
        if !readTimes.isEmpty {
            try encoder.encode(readTimes).write(to: stagingDir.appendingPathComponent("readtimes.json"), options: .atomic)
        }
        if !pinnedIds.isEmpty {
            try encoder.encode(pinnedIds).write(to: stagingDir.appendingPathComponent("pinnedbooks.json"), options: .atomic)
        }
        let pinnedExplore = Array(AppDatabase.shared.fetchPinnedExploreSources()).sorted()
        if !pinnedExplore.isEmpty {
            try encoder.encode(pinnedExplore).write(to: stagingDir.appendingPathComponent("pinnedexplore.json"), options: .atomic)
        }
    }

    private func exportBookmarkFile(to stagingDir: URL, counts: inout [String: Int]) throws {
        let grouped = AppDatabase.shared.fetchAllBookmarksGrouped()
        guard !grouped.isEmpty else { return }
        let data = try JSONEncoder().encode(grouped)
        try data.write(to: stagingDir.appendingPathComponent("bookmarks.json"), options: .atomic)
        counts["书签"] = grouped.values.reduce(0) { $0 + $1.count }
    }

    private func exportReplaceRules(to stagingDir: URL, counts: inout [String: Int]) throws {
        let rules = AppDatabase.shared.fetchAllReplaceRules()
        guard !rules.isEmpty else { return }
        let data = try JSONEncoder().encode(rules)
        try data.write(to: stagingDir.appendingPathComponent("replace_rules.json"), options: .atomic)
        counts["替换规则"] = rules.count
    }

    private func exportTtsSources(to stagingDir: URL, counts: inout [String: Int]) throws {
        let sources = AppDatabase.shared.fetchAllHttpTts()
        guard !sources.isEmpty else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(sources)
        try data.write(to: stagingDir.appendingPathComponent("tts_sources.json"), options: .atomic)
        counts["朗读源"] = sources.count
    }

    private func exportReadingStatistics(to stagingDir: URL) throws {
        let records = AppDatabase.shared.fetchAllReadingRecords()
        guard !records.isEmpty else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(records)
        try data.write(to: stagingDir.appendingPathComponent("reading_stats.json"), options: .atomic)
    }

    /// 复制单个文件并覆盖已存在的目标（增量目录重复导出时需要）
    private func copyFileOverwriting(from src: URL, to dest: URL) throws {
        try? fm.removeItem(at: dest)
        try fm.copyItem(at: src, to: dest)
    }

    private func exportReadingSettingsFile(to stagingDir: URL) throws {
        let readingSettingsJSON = exportReadingSettings()
        try readingSettingsJSON.write(to: stagingDir.appendingPathComponent("reading_settings.json"))
    }

    private func exportHighlightRules(to stagingDir: URL, counts: inout [String: Int], incremental: Bool) throws {
        var dict: [String: Any] = ["version": 4]
        var styleTexts: [String] = []
        if let d = AppDatabase.shared.getBlob(key: AppDatabase.BlobKey.highlightLibrary) {
            dict["highlightLibrary"] = d.base64EncodedString()
            if let library = try? JSONDecoder().decode(HighlightLibrary.self, from: d) {
                counts["高亮样式"] = library.styles.count
                counts["高亮规则"] = library.rules.count
                styleTexts = library.styles.map(\.css) + library.snippets.map(\.css)
            }
        }

        let data = try JSONSerialization.data(withJSONObject: dict, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: stagingDir.appendingPathComponent("highlight_rules_settings.json"), options: .atomic)

        // CSS 引用的图片存放在章节标题资源目录；只备份被引用的文件，保证仅勾选“高亮样式”时也完整。
        let assetIDs = ChapterTitleAssetManager.extractAssetIDs(from: styleTexts)
        let destAssets = stagingDir.appendingPathComponent("highlight_assets", isDirectory: true)
        try? fm.removeItem(at: destAssets)
        guard !assetIDs.isEmpty else { return }
        try fm.createDirectory(at: destAssets, withIntermediateDirectories: true)
        var copied = 0
        for id in assetIDs {
            guard let source = ChapterTitleAssetManager.shared.localURL(for: id) else { continue }
            try? fm.copyItem(at: source, to: destAssets.appendingPathComponent(source.lastPathComponent))
            copied += 1
        }
        counts["高亮图片"] = copied
    }

    private func exportAppSettingsFile(to stagingDir: URL) throws {
        let appSettingsJSON = exportAppSettings()
        try appSettingsJSON.write(to: stagingDir.appendingPathComponent("app_settings.json"))
    }

    private func exportThemeResources(to stagingDir: URL, counts: inout [String: Int], incremental: Bool) throws {
        let themesDir = documentsDir.appendingPathComponent("AppThemes", isDirectory: true)
        if fm.fileExists(atPath: themesDir.path) {
            let destThemes = stagingDir.appendingPathComponent("themes", isDirectory: true)
            try mirrorDirectory(from: themesDir, to: destThemes, incremental: incremental)
            let themeCount = (try? fm.contentsOfDirectory(at: themesDir, includingPropertiesForKeys: [.isDirectoryKey]))?.filter {
                (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            }.count ?? 0
            if themeCount > 0 { counts["主题"] = themeCount }
        }
    }

    private func exportFontResources(to stagingDir: URL, counts: inout [String: Int], incremental: Bool) throws {
        let destFonts = stagingDir.appendingPathComponent("custom_fonts", isDirectory: true)
        // CustomFontService 内部已是逐文件复制，增量场景下仅需先清掉多余的旧文件即可。
        if incremental, fm.fileExists(atPath: destFonts.path) {
            try? fm.removeItem(at: destFonts)
        }
        let copiedFontCount = try CustomFontService.shared.copyFontsForBackup(to: destFonts)
        if copiedFontCount > 0 {
            counts["字体"] = copiedFontCount
        }
        if let fontMeta = CustomFontService.shared.exportFontMetadataForBackup() {
            try fontMeta.write(to: stagingDir.appendingPathComponent("custom_fonts_meta.json"), options: .atomic)
        }
    }

    private func exportReaderBackgrounds(to stagingDir: URL, incremental: Bool) throws {
        let readerBgDir = documentsDir.appendingPathComponent("ReaderBackgrounds", isDirectory: true)
        if fm.fileExists(atPath: readerBgDir.path),
           let bgFiles = try? fm.contentsOfDirectory(at: readerBgDir, includingPropertiesForKeys: nil),
           !bgFiles.isEmpty {
            let destBg = stagingDir.appendingPathComponent("reader_backgrounds", isDirectory: true)
            try mirrorDirectory(from: readerBgDir, to: destBg, incremental: incremental)
        }
    }

    private func exportChapterTitleAssets(to stagingDir: URL, counts: inout [String: Int], incremental: Bool) throws {
        let chapterTitleAssetDir = appSupportDir
            .appendingPathComponent("ChapterTitleAssets", isDirectory: true)
        if fm.fileExists(atPath: chapterTitleAssetDir.path),
           let assetFiles = try? fm.contentsOfDirectory(at: chapterTitleAssetDir, includingPropertiesForKeys: nil),
           !assetFiles.isEmpty {
            let destAssets = stagingDir.appendingPathComponent("chapter_title_assets", isDirectory: true)
            try mirrorDirectory(from: chapterTitleAssetDir, to: destAssets, incremental: incremental)
            counts["章节标题图片"] = assetFiles.count
        }
    }

    private func exportLocalBooksIfNeeded(_ includeLocalBooks: Bool, to stagingDir: URL, incremental: Bool) throws {
        let destBooks = stagingDir.appendingPathComponent("local_books", isDirectory: true)
        let destMeta = stagingDir.appendingPathComponent("local_books_metadata.json")
        guard includeLocalBooks else {
            return
        }
        let booksDir = documentsDir.appendingPathComponent("Books", isDirectory: true)
        if fm.fileExists(atPath: booksDir.path) {
            try mirrorDirectory(from: booksDir, to: destBooks, incremental: incremental)
        }
        let localBooks = AppDatabase.shared.fetchAllLocalBooks()
        if !localBooks.isEmpty {
            let data = try JSONEncoder().encode(localBooks)
            try data.write(to: destMeta, options: .atomic)
        }
    }

    // MARK: - 目录镜像

    /// 把 `src` 目录镜像到 `dest`。
    /// - incremental=false：删除 dest 后整体复制。
    /// - incremental=true：仅复制大小或修改时间不同的文件，并删除 src 中已不存在的文件，
    ///   使 iCloud 只需上传真正变动的文件。
    private func mirrorDirectory(from src: URL, to dest: URL, incremental: Bool) throws {
        guard incremental else {
            try? fm.removeItem(at: dest)
            try fm.copyItem(at: src, to: dest)
            return
        }

        try fm.createDirectory(at: dest, withIntermediateDirectories: true)

        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey]
        let srcEntries = (try? fm.contentsOfDirectory(at: src, includingPropertiesForKeys: keys)) ?? []
        var srcNames = Set<String>()

        for entry in srcEntries {
            let name = entry.lastPathComponent
            srcNames.insert(name)
            let target = dest.appendingPathComponent(name)
            let isDir = (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if isDir {
                try mirrorDirectory(from: entry, to: target, incremental: true)
            } else if needsCopy(src: entry, dest: target) {
                try? fm.removeItem(at: target)
                try fm.copyItem(at: entry, to: target)
            }
        }

        // 删除 dest 中 src 已不存在的条目
        let destEntries = (try? fm.contentsOfDirectory(at: dest, includingPropertiesForKeys: nil)) ?? []
        for entry in destEntries where !srcNames.contains(entry.lastPathComponent) {
            try? fm.removeItem(at: entry)
        }
    }

    /// 判断文件是否需要复制（大小不同或源更新）
    private func needsCopy(src: URL, dest: URL) -> Bool {
        guard fm.fileExists(atPath: dest.path) else { return true }
        let srcVals = try? src.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let destVals = try? dest.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        if srcVals?.fileSize != destVals?.fileSize { return true }
        if let s = srcVals?.contentModificationDate, let d = destVals?.contentModificationDate {
            return s > d
        }
        return false
    }

    private func writeManifest(
        to stagingDir: URL,
        counts: [String: Int],
        categories: Set<SyncCategory>
    ) throws {
        let manifest = BackupManifest(
            version: BackupManifest.currentVersion,
            appVersion: AppInfo.marketingVersion,
            createdAt: Date(),
            deviceName: UIDevice.current.name,
            deviceId: JSBridgeDeviceIdentifier.value,
            counts: counts,
            includesLocalBooks: categories.contains(.localBooks),
            categories: categories.map(\.rawValue).sorted()
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let manifestData = try encoder.encode(manifest)
        try manifestData.write(to: stagingDir.appendingPathComponent("manifest.json"), options: .atomic)
    }

    private func createBackupArchive(from stagingDir: URL) throws -> URL {
        try Self.createBackupArchiveOffMain(from: stagingDir)
    }

    nonisolated private static func createBackupArchiveOffMain(from stagingDir: URL) throws -> URL {
        let fm = FileManager.default
        let exportDir = fm.temporaryDirectory.appendingPathComponent("backup_export", isDirectory: true)
        try? fm.removeItem(at: exportDir)
        try fm.createDirectory(at: exportDir, withIntermediateDirectories: true)

        let dateStr = fileDateFormatter.string(from: Date())
        let zipURL = exportDir.appendingPathComponent("Leaflow备份_\(dateStr).qibackup")
        try ZipUtility.createZip(from: stagingDir, to: zipURL)

        return zipURL
    }

    // MARK: - 预览备份

    /// 读取备份 ZIP 中的 manifest，不执行恢复（异步版本，解压与解码全部运行在 `BlockingIOExecutor`）。
    func previewBackupAsync(from url: URL) async throws -> BackupManifest {
        try await BlockingIOExecutor.run {
            try Self.previewBackupOffMain(from: url)
        }
    }

    nonisolated private static func previewBackupOffMain(from url: URL) throws -> BackupManifest {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory
            .appendingPathComponent("backup_preview_\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tempDir) }

        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }

        try ZipUtility.extractZip(from: url, to: tempDir)

        let backupRoot = try resolveBackupRootOffMain(in: tempDir)
        let manifestURL = backupRoot.appendingPathComponent("manifest.json")
        let data = try Data(contentsOf: manifestURL)
        return try decodeManifest(data)
    }

    /// 同步预览备份（保留供同步单元测试调用）
    func previewBackup(from url: URL) throws -> BackupManifest {
        try Self.previewBackupOffMain(from: url)
    }

    // MARK: - 恢复备份

    /// 从 .qibackup ZIP 恢复数据（ZIP 解压在 `BlockingIOExecutor` 上执行，绝不阻塞 `@MainActor`）。
    /// - Parameter categories: 仅恢复这些类别（默认全部 SyncCategory），与备份实际包含的类别取交集
    func restoreBackup(from url: URL, categories: Set<SyncCategory> = Set(SyncCategory.allCases)) async throws -> BackupRestoreResult {
        let tempDir = fm.temporaryDirectory
            .appendingPathComponent("backup_restore_\(UUID().uuidString)", isDirectory: true)
        defer {
            Task {
                await BlockingIOExecutor.run {
                    try? FileManager.default.removeItem(at: tempDir)
                }
            }
        }

        let backupRoot = try await BlockingIOExecutor.run { () throws -> URL in
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            try ZipUtility.extractZip(from: url, to: tempDir)
            return try Self.resolveBackupRootOffMain(in: tempDir)
        }
        return try await restoreDataTree(from: backupRoot, categories: categories)
    }

    /// 完整异步恢复入口：先排空待落盘写入，再覆盖磁盘，最后热重载全部受影响内存服务，无需重启 App。
    @discardableResult
    func restoreDataTree(from backupRoot: URL, categories: Set<SyncCategory> = Set(SyncCategory.allCases)) async throws -> BackupRestoreResult {
        let manifest = try await BlockingIOExecutor.run { () throws -> BackupManifest in
            let manifestURL = backupRoot.appendingPathComponent("manifest.json")
            let manifestData = try Data(contentsOf: manifestURL)
            return try Self.decodeManifest(manifestData)
        }
        let effective = categories.intersection(manifest.includedCategories)

        await prepareServicesForRestore(categories: effective)
        let result = try importDataTree(from: backupRoot, categories: categories)
        await AppDatabase.shared.flushPendingWrites()
        await ChapterCacheDatabase.shared.flushPendingWrites()
        await reloadRestoredServices(categories: effective)
        return result
    }

    private func prepareServicesForRestore(categories: Set<SyncCategory>) async {
        // 无论恢复哪些类别，均先排空所有 SQLite 写队列，彻底杜绝旧写任务在恢复后覆写新数据。
        await AppDatabase.shared.flushPendingWrites()
        await ChapterCacheDatabase.shared.flushPendingWrites()
        if categories.contains(.config) {
            await SourceService.shared.prepareForDiskRestore()
        }
        if categories.contains(.bookshelf) {
            await BookService.shared.flushPendingWrites()
        }
        if categories.contains(.readingSettings) {
            ReadingSettings.shared.flushPendingSave()
        }
        if categories.contains(.appearance) || categories.contains(.bookshelf) {
            AppThemeManager.shared.flushPendingSave()
        }
    }

    private func reloadRestoredServices(categories: Set<SyncCategory>) async {
        if categories.contains(.config) {
            await SourceService.shared.reloadFromDiskAfterRestore()
        }
        if categories.contains(.bookshelf) {
            await BookService.shared.reloadFromDiskAfterRestore()
        }
        if categories.contains(.readingStats) {
            await ReadingStatisticsService.shared.reloadFromDisk()
        }
    }

    /// 从已解包/已下载的数据树目录恢复数据（同步核心；单测或异步入口调用）
    /// - Parameter categories: 仅恢复这些类别，与备份实际包含的类别取交集
    @discardableResult
    func importDataTree(from backupRoot: URL, categories: Set<SyncCategory> = Set(SyncCategory.allCases)) throws -> BackupRestoreResult {
        // 读取 manifest
        let manifestURL = backupRoot.appendingPathComponent("manifest.json")
        let manifestData = try Data(contentsOf: manifestURL)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let manifest = try decoder.decode(BackupManifest.self, from: manifestData)

        // 实际恢复的类别 = 用户勾选 ∩ 备份实际包含
        let effective = categories.intersection(manifest.includedCategories)

        var restored: [String] = []
        var restoredCookiesFromConfig = false
        let jsonDecoder = JSONDecoder()

        // 预先读取老版 pinnedbooks.json（可能同时包含网络书与本地书 ID）
        let legacyPinnedIds: Set<String> = {
            let url = backupRoot.appendingPathComponent("pinnedbooks.json")
            guard let data = try? Data(contentsOf: url),
                  let arr = try? jsonDecoder.decode([String].self, from: data) else { return [] }
            return Set(arr)
        }()

        // 1. 配置（含书源、JVM 持久化状态 kv_cache、Cookie 登录态与 RuleBigDataHelp files/）
        if effective.contains(.config) {
            var restoredConfig = false
            if let data = try? Data(contentsOf: backupRoot.appendingPathComponent("booksources.json")) {
                let decoded = (try? jsonDecoder.decode([BookSource].self, from: data))
                    ?? SourceService.decodeSourcesRobustStatic(from: data)
                try AppDatabase.shared.upsertBookSources(decoded, replaceAll: true)
                SourceService.shared.quickLoadLocalSources()
                restoredConfig = true
            }
            let jvmStateDir = appSupportDir.appendingPathComponent("LegadoJvmState", isDirectory: true)
            try fm.createDirectory(at: jvmStateDir, withIntermediateDirectories: true)
            let kvSrc = backupRoot.appendingPathComponent("legado_kv_cache.json")
            if let kvData = try? Data(contentsOf: kvSrc) {
                LegadoStateStore.shared.importKvSnapshotData(kvData, replaceAll: true)
                restoredConfig = true
            }
            let cookieSrc = backupRoot.appendingPathComponent("legado_cookies.json")
            if let cookieData = try? Data(contentsOf: cookieSrc) {
                CookiePersistenceService.shared.restorePersistedCookiesData(cookieData)
                restoredCookiesFromConfig = true
                restoredConfig = true
            }
            let filesSrc = backupRoot.appendingPathComponent("legado_jvm_files", isDirectory: true)
            if fm.fileExists(atPath: filesSrc.path) {
                let filesDest = jvmStateDir.appendingPathComponent("files", isDirectory: true)
                try? fm.removeItem(at: filesDest)
                try fm.copyItem(at: filesSrc, to: filesDest)
                restoredConfig = true
            }
            if restoredConfig {
                restored.append("配置")
            }
        }

        // 1b. 目录规则
        if effective.contains(.chapterRules) {
            let chapterRulesSrc = backupRoot.appendingPathComponent("chapter_rules.json")
            if let data = try? Data(contentsOf: chapterRulesSrc),
               let rules = try? jsonDecoder.decode([ChapterRule].self, from: data) {
                ChapterRuleManager.shared.replaceRules(rules)
                restored.append("目录规则")
            }
        }

        // 2. 书架与进度（不含书签）
        if effective.contains(.bookshelf) {
            let readTimes: [String: Double] = {
                let url = backupRoot.appendingPathComponent("readtimes.json")
                guard let data = try? Data(contentsOf: url),
                      let map = try? jsonDecoder.decode([String: Double].self, from: data) else { return [:] }
                return map
            }()
            let bookshelfSrc = backupRoot.appendingPathComponent("bookshelf.json")
            if let data = try? Data(contentsOf: bookshelfSrc),
               var books = try? jsonDecoder.decode([Book].self, from: data) {
                for i in books.indices {
                    books[i].normalizeBookIdIfNeeded()
                    if books[i].lastReadTime == nil, let ts = readTimes[books[i].id], ts > 0 {
                        books[i].lastReadTime = Date(timeIntervalSince1970: ts)
                    }
                    if !books[i].isPinned, legacyPinnedIds.contains(books[i].id) {
                        books[i].isPinned = true
                    }
                }
                try AppDatabase.shared.replaceAllBooks(books)
                restored.append("书架")
            }
            let groupsSrc = backupRoot.appendingPathComponent("groups.json")
            if let data = try? Data(contentsOf: groupsSrc),
               let groups = try? jsonDecoder.decode([BookGroup].self, from: data) {
                try AppDatabase.shared.replaceAllBookGroups(groups)
            }
            let pinnedExploreSrc = backupRoot.appendingPathComponent("pinnedexplore.json")
            if let data = try? Data(contentsOf: pinnedExploreSrc),
               let urls = try? jsonDecoder.decode([String].self, from: data) {
                try AppDatabase.shared.replacePinnedExploreSources(Set(urls))
            }
        }

        // 2b. 书签
        if effective.contains(.bookmarks) {
            let src = backupRoot.appendingPathComponent("bookmarks.json")
            if let data = try? Data(contentsOf: src),
               let grouped = try? jsonDecoder.decode([String: [Bookmark]].self, from: data) {
                try AppDatabase.shared.replaceAllBookmarks(grouped)
                BookmarkService.shared.reloadFromDisk()
                restored.append("书签")
            }
        }

        // 3. 替换规则
        if effective.contains(.replaceRules) {
            let replaceRuleSrc = backupRoot.appendingPathComponent("replace_rules.json")
            if let data = try? Data(contentsOf: replaceRuleSrc),
               let rules = try? jsonDecoder.decode([ReplaceRule].self, from: data) {
                try AppDatabase.shared.replaceAllReplaceRules(rules)
                ReplaceRuleService.shared.reloadFromDisk()
                restored.append("替换规则")
            }
        }

        // 4. TTS 朗读源
        if effective.contains(.ttsSources) {
            let ttsSrc = backupRoot.appendingPathComponent("tts_sources.json")
            if let data = try? Data(contentsOf: ttsSrc),
               let sources = try? jsonDecoder.decode([HttpTts].self, from: data) {
                try AppDatabase.shared.replaceAllHttpTts(sources)
                HttpTtsSourceRepository.shared.reload()
                restored.append("朗读源")
            }
        }

        // 5. 阅读统计
        if effective.contains(.readingStats) {
            let statsSrc = backupRoot.appendingPathComponent("reading_stats.json")
            if let data = try? Data(contentsOf: statsSrc) {
                let statsDecoder = JSONDecoder()
                statsDecoder.dateDecodingStrategy = .iso8601
                if let records = try? statsDecoder.decode([ReadingRecord].self, from: data) {
                    try AppDatabase.shared.replaceAllReadingRecords(records)
                    restored.append("阅读统计")
                }
            }
        }

        // 6. 阅读设置
        if effective.contains(.readingSettings) {
            let readingSettingsSrc = backupRoot.appendingPathComponent("reading_settings.json")
            if fm.fileExists(atPath: readingSettingsSrc.path) {
                let data = try Data(contentsOf: readingSettingsSrc)
                importReadingSettings(from: data)
                ReadingSettings.shared.reloadFromDefaults()
                ThemeManager.shared.reloadFromDefaults()
                restored.append("阅读设置")
            }
        }

        // 6c. 正则高亮
        if effective.contains(.highlightRules), try importHighlightRules(from: backupRoot) {
            restored.append("正则高亮")
        }

        // 7. App 设置（书架视图模式与主题选中状态；旧版备份中的 PersistedCookies 仅在未从 .config 恢复 Cookie 时回退）
        if effective.contains(.bookshelf) {
            let appSettingsSrc = backupRoot.appendingPathComponent("app_settings.json")
            if fm.fileExists(atPath: appSettingsSrc.path) {
                let data = try Data(contentsOf: appSettingsSrc)
                importAppSettings(from: data, restoreLegacyCookies: !restoredCookiesFromConfig)
                restored.append("App设置")
            }
        }

        // 8~10b. 外观主题（主题/字体/阅读背景/章节标题资源）
        if effective.contains(.appearance) {
            // 8. 主题
            let themesSrc = backupRoot.appendingPathComponent("themes", isDirectory: true)
            var restoredThemes = false
            if fm.fileExists(atPath: themesSrc.path) {
                let destThemes = documentsDir.appendingPathComponent("AppThemes", isDirectory: true)
                try? fm.removeItem(at: destThemes)
                try fm.copyItem(at: themesSrc, to: destThemes)
                restoredThemes = true
                restored.append("主题")
            }

            // 9. 自定义字体
            let fontsSrc = backupRoot.appendingPathComponent("custom_fonts", isDirectory: true)
            var restoredFontState = false
            if fm.fileExists(atPath: fontsSrc.path) {
                let destFonts = documentsDir.appendingPathComponent("CustomFonts", isDirectory: true)
                try? fm.removeItem(at: destFonts)
                try fm.copyItem(at: fontsSrc, to: destFonts)
                restoredFontState = true
                restored.append("字体")
            }
            let fontMetaSrc = backupRoot.appendingPathComponent("custom_fonts_meta.json")
            if fm.fileExists(atPath: fontMetaSrc.path) {
                let data = try Data(contentsOf: fontMetaSrc)
                try AppDatabase.shared.setBlob(key: AppDatabase.BlobKey.importedCustomFonts, data: data)
                restoredFontState = true
            }
            if restoredFontState || restoredThemes {
                CustomFontService.shared.reloadPersistedFonts(pruneMissingFiles: true)
            }
            if restoredThemes {
                ThemeFileManager.shared.normalizeStoredThemeResources()
                CustomFontService.shared.reloadPersistedFonts(pruneMissingFiles: true)
            }

            // 10. 阅读背景图
            let readerBgSrc = backupRoot.appendingPathComponent("reader_backgrounds", isDirectory: true)
            if fm.fileExists(atPath: readerBgSrc.path) {
                let destBg = documentsDir.appendingPathComponent("ReaderBackgrounds", isDirectory: true)
                try? fm.removeItem(at: destBg)
                try fm.copyItem(at: readerBgSrc, to: destBg)
            }

            // 10b. 章节标题设计器图片资源
            //   恢复到 Application Support/ChapterTitleAssets/，让 qireader-title-asset://ID 引用能命中
            let chapterTitleAssetSrc = backupRoot.appendingPathComponent("chapter_title_assets", isDirectory: true)
            if fm.fileExists(atPath: chapterTitleAssetSrc.path) {
                let destAssets = appSupportDir.appendingPathComponent("ChapterTitleAssets", isDirectory: true)
                // 合并到现有目录而不是替换：保留本设备已有的资源，新增缺失文件
                try fm.createDirectory(at: destAssets, withIntermediateDirectories: true)
                if let files = try? fm.contentsOfDirectory(at: chapterTitleAssetSrc, includingPropertiesForKeys: nil) {
                    for file in files {
                        let dest = destAssets.appendingPathComponent(file.lastPathComponent)
                        if !fm.fileExists(atPath: dest.path) {
                            try? fm.copyItem(at: file, to: dest)
                        }
                    }
                }
                restored.append("章节标题图片")
                // 清空标题快照缓存，让 WebView 重新加载图片
                ChapterTitleSnapshotService.shared.clearCache()
            }
        }

        if effective.contains(.appearance) || effective.contains(.bookshelf) {
            AppThemeManager.shared.reloadFromDisk()
        }

        // 11. 本地书籍
        if effective.contains(.localBooks) {
            var restoredLocalBooks = false
            let booksSrc = backupRoot.appendingPathComponent("local_books", isDirectory: true)
            if fm.fileExists(atPath: booksSrc.path) {
                let destBooks = documentsDir.appendingPathComponent("Books", isDirectory: true)
                try? fm.removeItem(at: destBooks)
                try fm.copyItem(at: booksSrc, to: destBooks)
                restoredLocalBooks = true
                restored.append("本地书籍")
            }
            let localMetaSrc = backupRoot.appendingPathComponent("local_books_metadata.json")
            if let data = try? Data(contentsOf: localMetaSrc),
               var books = try? jsonDecoder.decode([LocalBook].self, from: data) {
                for i in books.indices where !books[i].isPinned && legacyPinnedIds.contains(books[i].id) {
                    books[i].isPinned = true
                }
                try AppDatabase.shared.replaceAllLocalBooks(books)
                restoredLocalBooks = true
            }
            if restoredLocalBooks {
                LocalBookService.shared.reloadFromDisk()
            }
        }

        return BackupRestoreResult(manifest: manifest, restoredItems: restored)
    }

    private func importHighlightRules(from backupRoot: URL) throws -> Bool {
        let settings = ReadingSettings.shared
        let decoder = JSONDecoder()
        var restored = false

        let settingsSrc = backupRoot.appendingPathComponent("highlight_rules_settings.json")
        if fm.fileExists(atPath: settingsSrc.path),
           let dict = try JSONSerialization.jsonObject(with: Data(contentsOf: settingsSrc)) as? [String: Any],
           dict["version"] as? Int == 4 {
            // 先恢复资源，再写入规则，避免阅读页刷新时图片缺失。
            let assetsSrc = backupRoot.appendingPathComponent("highlight_assets", isDirectory: true)
            if let files = try? fm.contentsOfDirectory(at: assetsSrc, includingPropertiesForKeys: nil) {
                let destAssets = ChapterTitleAssetManager.shared.assetDirectory
                try fm.createDirectory(at: destAssets, withIntermediateDirectories: true)
                for file in files {
                    let dest = destAssets.appendingPathComponent(file.lastPathComponent)
                    if !fm.fileExists(atPath: dest.path) {
                        try? fm.copyItem(at: file, to: dest)
                    }
                }
            }
            if let b64 = dict["highlightLibrary"] as? String,
               let data = Data(base64Encoded: b64),
               let library = try? decoder.decode(HighlightLibrary.self, from: data) {
                settings.highlightLibrary = library.mergedWithBuiltins()
                restored = true
            }
        }

        return restored
    }

    // MARK: - iCloud Drive 文件同步

    /// iCloud 容器中存放数据树的目录名（位于 ubiquity container 的 Documents 下，在「文件」App 可见）
    nonisolated private static let iCloudFolderName = "Leaflow"

    /// 当前 iCloud 账户是否可用（已登录）
    var isICloudAvailable: Bool {
        fm.ubiquityIdentityToken != nil
    }

    enum ICloudSyncError: LocalizedError {
        case unavailable
        case noBackupFound
        case downloadTimeout

        var errorDescription: String? {
            switch self {
            case .unavailable: return "iCloud 不可用，请在系统设置中登录 iCloud 并开启 iCloud 云盘"
            case .noBackupFound: return "iCloud 中没有找到备份"
            case .downloadTimeout: return "从 iCloud 下载备份超时，请检查网络后重试"
            }
        }
    }

    /// iCloud 数据树目录：<ubiquity>/Documents/Leaflow/
    /// `url(forUbiquityContainerIdentifier:)` 可能较慢，放到 `BlockingIOExecutor` 解析。
    nonisolated private static func resolveICloudRoot() async -> URL? {
        await BlockingIOExecutor.run {
            guard let container = FileManager.default.url(forUbiquityContainerIdentifier: nil) else { return nil }
            return container
                .appendingPathComponent("Documents", isDirectory: true)
                .appendingPathComponent(iCloudFolderName, isDirectory: true)
        }
    }

    /// 将选定类别的数据增量导出到 iCloud 目录。iCloud 仅会上传发生变化的文件（目录镜像与编码全在 `BlockingIOExecutor` 执行）。
    func backupToICloud(categories: Set<SyncCategory>) async throws {
        guard isICloudAvailable else { throw ICloudSyncError.unavailable }
        guard let root = await Self.resolveICloudRoot() else { throw ICloudSyncError.unavailable }
        try await exportDataTreeAsync(to: root, categories: categories, incremental: true)
    }

    /// 读取 iCloud 中备份的 manifest（用于恢复前预览）。会先确保 manifest 已下载。
    func previewICloudBackup() async throws -> BackupManifest {
        guard isICloudAvailable else { throw ICloudSyncError.unavailable }
        guard let root = await Self.resolveICloudRoot() else { throw ICloudSyncError.unavailable }
        let manifestURL = root.appendingPathComponent("manifest.json")
        try await Self.ensureDownloaded(manifestURL, timeout: 30)
        let data: Data = try await BlockingIOExecutor.run {
            guard FileManager.default.fileExists(atPath: manifestURL.path) else { throw ICloudSyncError.noBackupFound }
            return try Data(contentsOf: manifestURL)
        }
        return try Self.decodeManifest(data)
    }

    /// 从 iCloud 恢复：先递归下载所有文件，再导入数据树。
    @discardableResult
    func restoreFromICloud(categories: Set<SyncCategory> = Set(SyncCategory.allCases)) async throws -> BackupRestoreResult {
        guard isICloudAvailable else { throw ICloudSyncError.unavailable }
        guard let root = await Self.resolveICloudRoot() else { throw ICloudSyncError.unavailable }

        // 递归下载整棵树（含本地书等大文件）
        try await Self.downloadTreeRecursively(at: root, timeout: 600)

        let manifestExists = await BlockingIOExecutor.run {
            FileManager.default.fileExists(atPath: root.appendingPathComponent("manifest.json").path)
        }
        guard manifestExists else { throw ICloudSyncError.noBackupFound }

        return try await restoreDataTree(from: root, categories: categories)
    }

    /// 上次 iCloud 备份时间（读取已在本地的 manifest 的 createdAt，失败返回 nil）
    func iCloudLastBackupDate() async -> Date? {
        guard isICloudAvailable else { return nil }
        guard let root = await Self.resolveICloudRoot() else { return nil }
        let manifestURL = root.appendingPathComponent("manifest.json")
        let data: Data? = await BlockingIOExecutor.run {
            try? Data(contentsOf: manifestURL)
        }
        guard let data else { return nil }
        return (try? Self.decodeManifest(data))?.createdAt
    }

    nonisolated private static func decodeManifest(_ data: Data) throws -> BackupManifest {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(BackupManifest.self, from: data)
    }

    // MARK: - WebDAV 网盘同步

    /// 将选定类别的数据增量导出到一个临时目录，再增量上传到 WebDAV。
    /// 小文件覆盖、大文件按大小判断，未变动的本地书不会重传。
    /// - Parameter progress: 上传每个文件前回调（current/total/文件名），在主线程触发。
    func backupToWebDAV(
        config: WebDAVConfig,
        categories: Set<SyncCategory>,
        progress: (@MainActor (_ current: Int, _ total: Int, _ fileName: String) -> Void)? = nil
    ) async throws {
        let client = try WebDAVClient(config: config)

        let stagingDir = fm.temporaryDirectory
            .appendingPathComponent("webdav_staging_\(UUID().uuidString)", isDirectory: true)
        defer {
            Task {
                await BlockingIOExecutor.run {
                    try? FileManager.default.removeItem(at: stagingDir)
                }
            }
        }

        try await exportDataTreeAsync(to: stagingDir, categories: categories, incremental: false)

        // 增量上传（网络 I/O，真正脱离主线程）
        try await client.syncDirectory(from: stagingDir) { current, total, fileName in
            guard let progress else { return }
            Task { @MainActor in progress(current, total, fileName) }
        }
    }

    /// 读取 WebDAV 中备份的 manifest（仅下载 manifest.json，用于恢复前预览）
    func previewWebDAVBackup(config: WebDAVConfig) async throws -> BackupManifest {
        let client = try WebDAVClient(config: config)
        let data = try await client.fetchData(relativePath: "manifest.json")
        return try Self.decodeManifest(data)
    }

    /// 从 WebDAV 恢复：递归下载整棵树到临时目录，再导入数据树。
    /// - Parameter progress: 下载每个文件前回调（current/total/文件名），在主线程触发。
    @discardableResult
    func restoreFromWebDAV(
        config: WebDAVConfig,
        categories: Set<SyncCategory> = Set(SyncCategory.allCases),
        progress: (@MainActor (_ current: Int, _ total: Int, _ fileName: String) -> Void)? = nil
    ) async throws -> BackupRestoreResult {
        let client = try WebDAVClient(config: config)

        let tempDir = fm.temporaryDirectory
            .appendingPathComponent("webdav_restore_\(UUID().uuidString)", isDirectory: true)
        defer {
            Task {
                await BlockingIOExecutor.run {
                    try? FileManager.default.removeItem(at: tempDir)
                }
            }
        }

        try await client.downloadTree(to: tempDir) { current, total, fileName in
            guard let progress else { return }
            Task { @MainActor in progress(current, total, fileName) }
        }

        let backupRoot = try await BlockingIOExecutor.run {
            try Self.resolveBackupRootOffMain(in: tempDir)
        }
        return try await restoreDataTree(from: backupRoot, categories: categories)
    }

    /// WebDAV 上次备份时间（读取远端 manifest 的 createdAt，失败返回 nil）
    func webDAVLastBackupDate(config: WebDAVConfig) async -> Date? {
        guard let client = try? WebDAVClient(config: config),
              let data = try? await client.fetchData(relativePath: "manifest.json"),
              let manifest = try? Self.decodeManifest(data) else {
            return nil
        }
        return manifest.createdAt
    }


    // MARK: - iCloud 下载辅助（纯 FileManager，运行在 BlockingIOExecutor）

    /// 确保单个文件已从 iCloud 下载到本地，轮询其下载状态直到完成或超时。
    nonisolated private static func ensureDownloaded(_ url: URL, timeout: TimeInterval) async throws {
        try await BlockingIOExecutor.runAsync {
            if isItemDownloaded(url) { return }
            try? FileManager.default.startDownloadingUbiquitousItem(at: url)

            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                try Task.checkCancellation()
                if isItemDownloaded(url) { return }
                try await RuntimeSleep.sleep(for: .milliseconds(500))
            }
            if !isItemDownloaded(url) { throw ICloudSyncError.downloadTimeout }
        }
    }

    /// 递归触发并等待目录下所有文件下载完成。
    nonisolated private static func downloadTreeRecursively(at root: URL, timeout: TimeInterval) async throws {
        try await BlockingIOExecutor.runAsync {
            let deadline = Date().addingTimeInterval(timeout)
            repeat {
                try Task.checkCancellation()
                let pending = collectUndownloadedItems(under: root)
                if pending.isEmpty { return }
                for url in pending {
                    try? FileManager.default.startDownloadingUbiquitousItem(at: url)
                }
                try await RuntimeSleep.sleep(for: .milliseconds(800))
            } while Date() < deadline

            let remaining = collectUndownloadedItems(under: root)
            if !remaining.isEmpty { throw ICloudSyncError.downloadTimeout }
        }
    }

    /// 枚举目录下尚未下载完成的文件 URL
    nonisolated private static func collectUndownloadedItems(under root: URL) -> [URL] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: root.path) else { return [] }
        var result: [URL] = []
        let keys: [URLResourceKey] = [.isDirectoryKey, .ubiquitousItemDownloadingStatusKey]
        guard let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: keys) else { return result }
        for case let url as URL in enumerator {
            let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if isDir { continue }
            if !isItemDownloaded(url) { result.append(url) }
        }
        return result
    }

    /// 判断 iCloud 项是否已下载到本地（current 状态）
    nonisolated private static func isItemDownloaded(_ url: URL) -> Bool {
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        let status = try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey])
            .ubiquitousItemDownloadingStatus
        // 非 iCloud 管理的普通文件 status 为 nil，视为已就绪
        guard let status else { return true }
        return status == .current
    }


    /// 异步估算备份文件大小（在 `BlockingIOExecutor` 统计目录与 SQLite 大小，绝不阻塞 `@MainActor`）。
    func estimateBackupSizeAsync(categories: Set<SyncCategory>) async -> Int64 {
        let docs = documentsDir
        let appSupport = appSupportDir
        return await BlockingIOExecutor.run {
            Self.estimateBackupSizeOffMain(categories: categories, documentsDir: docs, appSupportDir: appSupport)
        }
    }

    /// 估算备份文件大小（不含 ZIP 压缩的原始大小），返回字节数
    func estimateBackupSize(categories: Set<SyncCategory>) -> Int64 {
        Self.estimateBackupSizeOffMain(categories: categories, documentsDir: documentsDir, appSupportDir: appSupportDir)
    }

    nonisolated private static func estimateBackupSizeOffMain(
        categories: Set<SyncCategory>,
        documentsDir: URL,
        appSupportDir: URL
    ) -> Int64 {
        let db = AppDatabase.shared
        var total: Int64 = 0

        if categories.contains(.config) {
            total += db.bookSourcesPayloadByteSize()
        }
        if categories.contains(.chapterRules) {
            total += db.chapterRulesPayloadByteSize()
        }
        if categories.contains(.bookshelf) {
            total += db.bookshelfPayloadByteSize()
        }
        if categories.contains(.bookmarks) {
            total += db.bookmarksPayloadByteSize()
        }
        if categories.contains(.replaceRules) {
            total += db.replaceRulesPayloadByteSize()
        }
        if categories.contains(.ttsSources) {
            total += db.httpTtsPayloadByteSize()
        }
        if categories.contains(.readingStats) {
            total += db.readingRecordsPayloadByteSize()
        }
        if categories.contains(.highlightRules) {
            total += db.blobByteSize(key: AppDatabase.BlobKey.highlightLibrary)
        }
        if categories.contains(.appearance) {
            total += directorySizeOffMain(documentsDir.appendingPathComponent("AppThemes"))
            total += directorySizeOffMain(documentsDir.appendingPathComponent("CustomFonts"))
            total += directorySizeOffMain(documentsDir.appendingPathComponent("ReaderBackgrounds"))
            total += directorySizeOffMain(appSupportDir.appendingPathComponent("ChapterTitleAssets"))
            total += db.blobByteSize(key: AppDatabase.BlobKey.importedCustomFonts)
        }
        if categories.contains(.localBooks) {
            total += directorySizeOffMain(documentsDir.appendingPathComponent("Books"))
            total += db.localBooksPayloadByteSize()
        }

        // UserDefaults 打包后通常很小
        total += 8192

        return total
    }

    // MARK: - ReadingSettings 导出/导入

    private func exportReadingSettings() -> Data {
        let defaults = UserDefaults.standard
        var dict: [String: Any] = [:]

        // 字体
        dict["fontSize"] = defaults.double(forKey: "fontSize")
        dict["fontFamily"] = defaults.string(forKey: "fontFamily")
        dict["isBold"] = defaults.bool(forKey: "isBold")
        dict["fontWeight"] = defaults.double(forKey: "fontWeight")
        // 间距
        dict["lineSpacing"] = defaults.double(forKey: "lineSpacing")
        dict["paragraphSpacing"] = defaults.double(forKey: "paragraphSpacing")
        dict["leftPageMargin"] = defaults.double(forKey: "leftPageMargin")
        dict["rightPageMargin"] = defaults.double(forKey: "rightPageMargin")
        // 排版
        dict["textIndent"] = defaults.integer(forKey: "textIndent")
        dict["letterSpacing"] = defaults.double(forKey: "letterSpacing")
        dict["textAlignment"] = defaults.string(forKey: "textAlignment")
        dict["paragraphSeparatorLines"] = defaults.integer(forKey: "paragraphSeparatorLines")
        dict["textUnderlineEnabled"] = defaults.bool(forKey: "textUnderlineEnabled")
        dict["textUnderlineThicknessPt"] = defaults.double(forKey: "textUnderlineThicknessPt")
        dict["textUnderlineOffsetPt"] = defaults.double(forKey: "textUnderlineOffsetPt")
        dict["textUnderlinePattern"] = defaults.string(forKey: "textUnderlinePattern")
        dict["textUnderlineMode"] = defaults.string(forKey: "textUnderlineMode")
        dict["textUnderlineUsesTextColor"] = defaults.object(forKey: "textUnderlineUsesTextColor") as? Bool ?? true
        dict["textUnderlineColorHex"] = defaults.string(forKey: "textUnderlineColorHex")
        // 颜色
        dict["textColor"] = defaults.string(forKey: "textColor")
        dict["backgroundColor"] = defaults.string(forKey: "backgroundColor")
        dict["backgroundImage"] = defaults.string(forKey: "backgroundImage")
        // 翻页
        dict["pageMode"] = defaults.string(forKey: "pageMode")
            .flatMap(ReadingSettings.PageMode.init(rawValue:))?.rawValue
        dict["fullScreenTap"] = defaults.bool(forKey: "fullScreenTap")
        // 其他
        dict["isSimplifiedChinese"] = defaults.bool(forKey: "isSimplifiedChinese")
        dict["brightness"] = defaults.double(forKey: "brightness")
        dict[ReadingSettings.screenAwakeOptionStorageKey] = defaults.string(forKey: ReadingSettings.screenAwakeOptionStorageKey)
        dict["showStatusBar"] = defaults.bool(forKey: "showStatusBar")
        let toolbarStyleKey = ReadingSettings.readerBottomToolbarStyleStorageKey
        dict[toolbarStyleKey] = defaults.string(forKey: toolbarStyleKey)
        // 搜索
        dict["searchThreadCount"] = defaults.integer(forKey: "searchThreadCount")
        dict["searchByGroup"] = defaults.bool(forKey: "searchByGroup")
        dict["exactSearch"] = defaults.bool(forKey: "exactSearch")
        dict["searchMaxPages"] = defaults.integer(forKey: "searchMaxPages")
        // 缓存
        dict["chapterPreloadCount"] = defaults.integer(forKey: "chapterPreloadCount")
        // 功能
        dict["showReviewButton"] = defaults.bool(forKey: "showReviewButton")
        dict["showStatisticsTab"] = defaults.bool(forKey: "showStatisticsTab")
        dict[ReadingSettings.paragraphCommentBrowserPresentationStorageKey] = defaults.string(forKey: ReadingSettings.paragraphCommentBrowserPresentationStorageKey)
        dict[ReadingSettings.paragraphCommentBrowserEdgeSwipeStorageKey] = defaults.bool(forKey: ReadingSettings.paragraphCommentBrowserEdgeSwipeStorageKey)
        dict[ReadingSettings.replaceParagraphCommentBubbleStorageKey] = defaults.object(forKey: ReadingSettings.replaceParagraphCommentBubbleStorageKey) as? Bool ?? true
        dict[ReadingSettings.replaceHotReviewCardStorageKey] = defaults.object(forKey: ReadingSettings.replaceHotReviewCardStorageKey) as? Bool ?? true
        dict[ReadingSettings.replaceChapterEndCardStorageKey] = defaults.object(forKey: ReadingSettings.replaceChapterEndCardStorageKey) as? Bool ?? true
        dict[ReadingSettings.useLiquidGlassCommentCardsStorageKey] = defaults.object(forKey: ReadingSettings.useLiquidGlassCommentCardsStorageKey) as? Bool ?? true
        if let d = defaults.data(forKey: ReadingSettings.commentBubbleStyleStorageKey) {
            dict[ReadingSettings.commentBubbleStyleStorageKey] = d.base64EncodedString()
        }
        if let d = defaults.data(forKey: ReadingSettings.customBubbleStylesStorageKey) {
            dict[ReadingSettings.customBubbleStylesStorageKey] = d.base64EncodedString()
        }
        if let excluded = defaults.stringArray(forKey: ReadingSettings.commentReplacementExcludedSourcesStorageKey) {
            dict[ReadingSettings.commentReplacementExcludedSourcesStorageKey] = excluded
        }
        dict["mangaReadingMode"] = defaults.string(forKey: "mangaReadingMode")
        // 布局
        if let d = defaults.data(forKey: "chapterTitleConfig") { dict["chapterTitleConfig"] = d.base64EncodedString() }
        if let d = defaults.data(forKey: "chapterTitleCustomPresets") { dict["chapterTitleCustomPresets"] = d.base64EncodedString() }
        if let d = defaults.data(forKey: "layoutWidgetsV2") { dict["layoutWidgetsV2"] = d.base64EncodedString() }
        dict["widgetUseCustomFont"] = defaults.bool(forKey: "widgetUseCustomFont")
        dict["readerUIFollowAppFont"] = defaults.bool(forKey: "readerUIFollowAppFont")
        dict["layoutTemplate"] = defaults.string(forKey: "layoutTemplate")
        dict["topInsetExtra"] = defaults.double(forKey: "topInsetExtra")
        dict["bottomInsetExtra"] = defaults.double(forKey: "bottomInsetExtra")

        // 阅读主题（ThemeManager：自定义主题 + 内置主题覆盖 + 选中/深色配对状态）
        if let d = defaults.data(forKey: "customReaderThemes") { dict["customReaderThemes"] = d.base64EncodedString() }
        if let d = defaults.data(forKey: "builtInReaderThemeOverrides") { dict["builtInReaderThemeOverrides"] = d.base64EncodedString() }
        dict["currentReaderThemeId"] = defaults.string(forKey: "currentReaderThemeId")
        dict["readerDarkModePairId"] = defaults.string(forKey: "readerDarkModePairId")
        dict["readerLightModeThemeId"] = defaults.string(forKey: "readerLightModeThemeId")
        dict["readerAutoDarkMode"] = defaults.bool(forKey: "readerAutoDarkMode")

        return (try? JSONSerialization.data(withJSONObject: dict, options: [.prettyPrinted, .sortedKeys])) ?? Data()
    }

    private func importReadingSettings(from data: Data) {
        guard let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        let defaults = UserDefaults.standard

        let stringKeys = ["fontFamily", "textAlignment", "textUnderlinePattern", "textUnderlineMode", "textColor", "backgroundColor",
                          "backgroundImage", "mangaReadingMode",
                          "layoutTemplate",
                          "currentReaderThemeId", "readerDarkModePairId", "readerLightModeThemeId",
                          ReadingSettings.screenAwakeOptionStorageKey]
        for key in stringKeys {
            if let v = dict[key] as? String { defaults.set(v, forKey: key) }
        }
        if let rawPageMode = dict["pageMode"] as? String,
           let mode = ReadingSettings.PageMode(rawValue: rawPageMode) {
            defaults.set(mode.rawValue, forKey: "pageMode")
        }
        let toolbarStyleKey = ReadingSettings.readerBottomToolbarStyleStorageKey
        if let rawToolbarStyle = dict[toolbarStyleKey] as? String,
           ReaderBottomToolbarStyle(rawValue: rawToolbarStyle) != nil {
            defaults.set(rawToolbarStyle, forKey: toolbarStyleKey)
        }
        if let rawPresentation = dict[ReadingSettings.paragraphCommentBrowserPresentationStorageKey] as? String,
           ReadingSettings.ParagraphCommentBrowserPresentation(rawValue: rawPresentation) != nil {
            defaults.set(rawPresentation, forKey: ReadingSettings.paragraphCommentBrowserPresentationStorageKey)
        }

        let doubleKeys = ["fontSize", "lineSpacing", "paragraphSpacing", "leftPageMargin", "rightPageMargin",
                          "letterSpacing", "brightness", "topInsetExtra", "bottomInsetExtra", "fontWeight"]
        for key in doubleKeys {
            if let v = dict[key] as? Double { defaults.set(v, forKey: key) }
        }
        if let legacyMargin = dict["pageMargin"] as? Double {
            if dict["leftPageMargin"] == nil {
                defaults.set(legacyMargin, forKey: "leftPageMargin")
            }
            if dict["rightPageMargin"] == nil {
                defaults.set(legacyMargin, forKey: "rightPageMargin")
            }
        }

        let intKeys = ["textIndent", "paragraphSeparatorLines", "searchThreadCount",
                       "searchMaxPages", "chapterPreloadCount"]
        for key in intKeys {
            if let v = dict[key] as? Int { defaults.set(v, forKey: key) }
        }

        let underlineDoubleKeys = ["textUnderlineThicknessPt", "textUnderlineOffsetPt"]
        for key in underlineDoubleKeys {
            if let v = dict[key] as? Double { defaults.set(v, forKey: key) }
        }

        let boolKeys = ["isBold", "textUnderlineEnabled", "textUnderlineUsesTextColor", "fullScreenTap", "isSimplifiedChinese",
                        "showStatusBar", "searchByGroup", "exactSearch",
                        "showReviewButton", "showStatisticsTab",
                        ReadingSettings.paragraphCommentBrowserEdgeSwipeStorageKey,
                        ReadingSettings.replaceParagraphCommentBubbleStorageKey,
                        ReadingSettings.replaceHotReviewCardStorageKey,
                        ReadingSettings.replaceChapterEndCardStorageKey,
                        ReadingSettings.useLiquidGlassCommentCardsStorageKey,
                        "widgetUseCustomFont", "readerUIFollowAppFont", "readerAutoDarkMode"]
        for key in boolKeys {
            if let v = dict[key] as? Bool { defaults.set(v, forKey: key) }
        }
        if let excluded = dict[ReadingSettings.commentReplacementExcludedSourcesStorageKey] as? [String] {
            defaults.set(excluded, forKey: ReadingSettings.commentReplacementExcludedSourcesStorageKey)
        }

        if let usesTextColor = dict["textUnderlineUsesTextColor"] as? Bool, usesTextColor {
            defaults.removeObject(forKey: "textUnderlineColorHex")
        } else if let colorHex = dict["textUnderlineColorHex"] as? String {
            defaults.set(colorHex, forKey: "textUnderlineColorHex")
        }

        // base64 编码的 Data 类型
        let dataKeys = ["chapterTitleConfig",
                        "chapterTitleCustomPresets",
                        "layoutWidgetsV2",
                        ReadingSettings.commentBubbleStyleStorageKey,
                        ReadingSettings.customBubbleStylesStorageKey,
                        "customReaderThemes", "builtInReaderThemeOverrides"]
        for key in dataKeys {
            if let b64 = dict[key] as? String, let d = Data(base64Encoded: b64) {
                defaults.set(d, forKey: key)
            }
        }
    }

    // MARK: - App 设置导出/导入

    private func exportAppSettings() -> Data {
        let defaults = UserDefaults.standard
        var dict: [String: Any] = [:]

        // 主题设置
        dict["appTheme_enabled"] = defaults.bool(forKey: "appTheme_enabled")
        dict["appTheme_currentId"] = defaults.string(forKey: "appTheme_currentId")
        dict["appTheme_separateDark"] = defaults.bool(forKey: "appTheme_separateDark")
        dict["appTheme_followSystem"] = defaults.object(forKey: "appTheme_followSystem") as? Bool ?? true
        dict["appTheme_darkThemeId"] = defaults.string(forKey: "appTheme_darkThemeId")
        dict["appTheme_manualThemeIsDark"] = defaults.bool(forKey: "appTheme_manualThemeIsDark")
        if let d = defaults.data(forKey: AppThemeManager.readerThemeBindingsStorageKey) {
            dict[AppThemeManager.readerThemeBindingsStorageKey] = d.base64EncodedString()
        }

        // TTS
        let ttsKeys = [
            "ReadAloudSelectedHttpSourceID",
            "SpeechVoiceIdentifier",
            "SpeechRate",
            "SpeechPitch",
            "SpeechQueueAhead",
            "HttpTtsSpeechRate",
            "HttpTtsDownloadAheadCount",
            "HttpTtsTailTrimMs",
            "ttsMixWithOthers",
            "ttsPlayerMode",
        ]
        for key in ttsKeys {
            if let value = defaults.object(forKey: key) {
                dict[key] = value
            }
        }

        // 书架
        dict["BookshelfIsGridMode"] = defaults.bool(forKey: "BookshelfIsGridMode")

        return (try? JSONSerialization.data(withJSONObject: dict, options: [.prettyPrinted, .sortedKeys])) ?? Data()
    }

    private func importAppSettings(from data: Data, restoreLegacyCookies: Bool) {
        guard let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        let defaults = UserDefaults.standard

        // 主题
        if let v = dict["appTheme_enabled"] as? Bool { defaults.set(v, forKey: "appTheme_enabled") }
        if let v = dict["appTheme_currentId"] as? String { defaults.set(v, forKey: "appTheme_currentId") }
        if let v = dict["appTheme_separateDark"] as? Bool { defaults.set(v, forKey: "appTheme_separateDark") }
        if let v = dict["appTheme_followSystem"] as? Bool { defaults.set(v, forKey: "appTheme_followSystem") }
        if let v = dict["appTheme_darkThemeId"] as? String { defaults.set(v, forKey: "appTheme_darkThemeId") }
        if let v = dict["appTheme_manualThemeIsDark"] as? Bool { defaults.set(v, forKey: "appTheme_manualThemeIsDark") }
        if let b64 = dict[AppThemeManager.readerThemeBindingsStorageKey] as? String,
           let d = Data(base64Encoded: b64) {
            defaults.set(d, forKey: AppThemeManager.readerThemeBindingsStorageKey)
        }

        // TTS
        let ttsKeys = [
            "ReadAloudSelectedHttpSourceID",
            "SpeechVoiceIdentifier",
            "SpeechRate",
            "SpeechPitch",
            "SpeechQueueAhead",
            "HttpTtsSpeechRate",
            "HttpTtsDownloadAheadCount",
            "HttpTtsTailTrimMs",
            "ttsMixWithOthers",
            "ttsPlayerMode",
        ]
        for key in ttsKeys {
            if let value = dict[key] {
                defaults.set(value, forKey: key)
            }
        }
        if dict["ReadAloudSelectedHttpSourceID"] == nil,
           let legacySourceName = dict["CurrentHttpTts"] as? String {
            defaults.set(legacySourceName, forKey: "CurrentHttpTts")
        }
        ReadAloudPreferences.shared.reload()
        ReadAloudPreferences.shared.migrateLegacySourceSelection(
            using: HttpTtsSourceRepository.shared.sources
        )

        // 书架
        if let v = dict["BookshelfIsGridMode"] as? Bool { defaults.set(v, forKey: "BookshelfIsGridMode") }
        if let v = dict["BookshelfGridColumns"] as? Int {
            defaults.set(
                BookshelfGridColumnSetting.sanitize(v),
                forKey: AppThemeManager.legacyBookshelfGridColumnsKey
            )
            defaults.removeObject(forKey: AppThemeManager.bookshelfSettingsMigrationKey)
        }

        // 兼容旧版备份中的 Cookie（新版已独立归入 .config/legado_cookies.json）
        if restoreLegacyCookies,
           let b64 = dict["PersistedCookies"] as? String,
           let d = Data(base64Encoded: b64) {
            CookiePersistenceService.shared.restorePersistedCookiesData(d)
        }

    }

    // MARK: - 文件大小计算辅助

    private func fileSize(_ url: URL) -> Int64 {
        (try? fm.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
    }

    private func userDefaultsDataSize(forKey key: String) -> Int64 {
        Int64(UserDefaults.standard.data(forKey: key)?.count ?? 0)
    }

    private func directorySize(_ url: URL) -> Int64 {
        Self.directorySizeOffMain(url)
    }

    nonisolated private static func directorySizeOffMain(_ url: URL) -> Int64 {
        guard let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            total += (try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize.map(Int64.init)) ?? 0
        }
        return total
    }

    /// 兼容两种 ZIP 结构：
    /// 1) manifest.json 在根目录
    /// 2) manifest.json 在单层子目录（NSFileCoordinator 常见）
    private func resolveBackupRoot(in extractedDir: URL) throws -> URL {
        try Self.resolveBackupRootOffMain(in: extractedDir)
    }

    nonisolated private static func resolveBackupRootOffMain(in extractedDir: URL) throws -> URL {
        let fm = FileManager.default
        let rootManifest = extractedDir.appendingPathComponent("manifest.json")
        if fm.fileExists(atPath: rootManifest.path) {
            return extractedDir
        }

        if let enumerator = fm.enumerator(at: extractedDir, includingPropertiesForKeys: [.isDirectoryKey]) {
            for case let fileURL as URL in enumerator where fileURL.lastPathComponent == "manifest.json" {
                return fileURL.deletingLastPathComponent()
            }
        }

        throw BackupError.invalidBackup
    }

    // MARK: - 格式化

    static func formatSize(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }

    nonisolated private static let fileDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd_HHmm"
        return f
    }()

    // MARK: - 错误

    enum BackupError: LocalizedError, Sendable {
        case invalidBackup
        case versionMismatch(Int)

        var errorDescription: String? {
            switch self {
            case .invalidBackup: return "无效的备份文件，缺少 manifest.json"
            case .versionMismatch(let v): return "备份版本 \(v) 不兼容当前 App"
            }
        }
    }
}
