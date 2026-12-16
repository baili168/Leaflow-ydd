import Foundation
import Combine

/// 章节缓存服务 — 由 `Caches/ChapterCache/ChapterCache.sqlite`（WAL）统一驱动。
/// 彻底消灭数千小文件风暴、启动全盘目录遍历与双 Key `updateBookMapping` 补丁。
@MainActor
class ChapterCacheService: ObservableObject {
    static let shared = ChapterCacheService()

    let database: ChapterCacheDatabase

    /// 内存索引 - 已加载章节的索引集合（按 `book.chapterCacheKey` 分组）
    @Published private(set) var loadedChapters: [String: Set<Int>] = [:]

    /// 内存缓存：`cacheKey -> (count, lastChapterName)`
    @Published private var chapterSummaryCache: [String: (count: Int, lastChapterName: String?)] = [:]

    /// 记录已被本地清理/变更过的 bookKey，防止启动期异步快照回写复活已删除的缓存。
    @Published private var locallyClearedAllEpoch: UInt64 = 0
    @Published private var completedClearAllEpoch: UInt64 = 0
    @Published private var locallyMutatedKeys: Set<String> = []
    /// 记录已入队但尚未在 SQLite 提交完成的单书清理代际，防止 `isChapterCached` / `hasChapterListCache` 穿透 `readDB` 复活已清条目。
    @Published private var pendingClearedKeys: [String: UInt64] = [:]
    @Published private var clearKeySeq: UInt64 = 0

    @Published private var startupLoadTask: Task<Void, Never>?
    @Published private var legacyMigrationTask: Task<Void, Never>?

    init(database: ChapterCacheDatabase = .shared) {
        self.database = database
        let startEpoch = locallyClearedAllEpoch
        let db = database
        startupLoadTask = Task(priority: .utility) { [weak self] in
            let snapshot = await BlockingIOExecutor.run {
                db.loadAllSummariesAndIndices()
            }
            guard let self, self.locallyClearedAllEpoch == startEpoch else { return }
            for (k, v) in snapshot.indices where !self.locallyMutatedKeys.contains(k) {
                self.loadedChapters[k, default: []].formUnion(v)
            }
            for (k, v) in snapshot.summaries where !self.locallyMutatedKeys.contains(k) && self.chapterSummaryCache[k] == nil {
                self.chapterSummaryCache[k] = v
            }
            Logger.debug("[ChapterCache] SQLite 缓存索引就绪: \(self.loadedChapters.count) 本书, \(self.chapterSummaryCache.count) 条摘要")
        }
    }

    /// 一次性将旧版文件式 `Caches/ChapterCache/<sha256("0_...")>/` 目录无损迁入 `ChapterCache.sqlite`。
    func migrateLegacyFilesIfNeeded(knownBooks: [Book]) {
        let startEpoch = locallyClearedAllEpoch
        let db = database
        legacyMigrationTask?.cancel()
        legacyMigrationTask = Task(priority: .utility) { [weak self] in
            await BlockingIOExecutor.run {
                db.migrateLegacyChapterCacheFilesOnce(knownBooks: knownBooks)
            }
            await db.flushPendingWrites()
            let snapshot = await BlockingIOExecutor.run {
                db.loadAllSummariesAndIndices()
            }
            guard let self, self.locallyClearedAllEpoch == startEpoch else { return }
            for (k, v) in snapshot.indices where !self.locallyMutatedKeys.contains(k) {
                self.loadedChapters[k, default: []].formUnion(v)
            }
            for (k, v) in snapshot.summaries where !self.locallyMutatedKeys.contains(k) {
                self.chapterSummaryCache[k] = v
            }
        }
    }

    private func hasPendingClear(for bookUrl: String) -> Bool {
        locallyClearedAllEpoch > completedClearAllEpoch || pendingClearedKeys[bookUrl] != nil
    }

    // MARK: - 章节列表缓存

    func getChapterList(bookUrl: String) async -> [Chapter]? {
        let db = database
        await db.flushPendingWrites()
        return await BlockingIOExecutor.run {
            db.getChapterList(cacheKey: bookUrl)
        }
    }

    func saveChapterList(bookUrl: String, chapters: [Chapter]) {
        locallyMutatedKeys.insert(bookUrl)
        chapterSummaryCache[bookUrl] = (count: chapters.count, lastChapterName: chapters.last?.name)
        database.enqueueWrite { db in
            db.saveChapterList(cacheKey: bookUrl, chapters: chapters)
        }
    }

    func getCachedSummary(bookUrl: String) -> (count: Int, lastChapterName: String?)? {
        chapterSummaryCache[bookUrl]
    }

    func getChapterSummary(bookUrl: String) async -> (count: Int, lastChapterName: String?)? {
        if let cached = chapterSummaryCache[bookUrl] { return cached }
        let db = database
        await db.flushPendingWrites()
        let result = await BlockingIOExecutor.run {
            db.getChapterSummary(cacheKey: bookUrl)
        }
        if let result, !hasPendingClear(for: bookUrl) {
            chapterSummaryCache[bookUrl] = result
        }
        return result
    }

    func hasChapterListCache(bookUrl: String) -> Bool {
        if chapterSummaryCache[bookUrl] != nil { return true }
        if hasPendingClear(for: bookUrl) { return false }
        return database.hasChapterList(cacheKey: bookUrl)
    }

    // MARK: - 章节内容缓存

    func getChapterContent(bookUrl: String, chapterIndex: Int) async -> String? {
        let db = database
        await db.flushPendingWrites()
        return await BlockingIOExecutor.run {
            db.getChapterPayload(cacheKey: bookUrl, chapterIndex: chapterIndex)?.content
        }
    }

    func saveChapterContent(bookUrl: String, chapterIndex: Int, content: String) {
        guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        locallyMutatedKeys.insert(bookUrl)
        loadedChapters[bookUrl, default: []].insert(chapterIndex)
        database.enqueueWrite { db in
            db.saveChapterPayload(cacheKey: bookUrl, chapterIndex: chapterIndex, content: content, readerAccessURL: nil)
        }
    }

    /// 原子保存章节原始正文与 `readerAccessURL`（单条有序 SQLite 写队列，零乱序覆写）。
    func saveChapterPayload(bookUrl: String, chapterIndex: Int, content: String, comments: [ParagraphComment]? = nil, readerAccessURL: String? = nil) {
        guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let verbatimContent: String
        if let comments, !comments.isEmpty, content.contains("\u{200B}") {
            verbatimContent = LegadoImgTagParser.rehydrateLegacyCachedContent(content, legacyComments: comments)
        } else {
            verbatimContent = content
        }
        locallyMutatedKeys.insert(bookUrl)
        loadedChapters[bookUrl, default: []].insert(chapterIndex)
        database.enqueueWrite { db in
            db.saveChapterPayload(cacheKey: bookUrl, chapterIndex: chapterIndex, content: verbatimContent, readerAccessURL: readerAccessURL)
        }
    }

    func removeChapterContent(bookUrl: String, chapterIndex: Int) async {
        locallyMutatedKeys.insert(bookUrl)
        loadedChapters[bookUrl]?.remove(chapterIndex)
        database.enqueueWrite { db in
            db.removeChapter(cacheKey: bookUrl, chapterIndex: chapterIndex)
        }
        await database.flushPendingWrites()
    }

    /// 仅保留签名兼容（段评在渲染期由单真源正文实时推导，不再存独立 comments 文件）。
    func getChapterComments(bookUrl _: String, chapterIndex _: Int) async -> [ParagraphComment]? {
        nil
    }

    func getChapterReaderAccessURL(bookUrl: String, chapterIndex: Int) async -> String? {
        let db = database
        await db.flushPendingWrites()
        return await BlockingIOExecutor.run {
            db.getChapterPayload(cacheKey: bookUrl, chapterIndex: chapterIndex)?.readerAccessURL
        }
    }

    func loadChapterPayload(bookUrl: String, chapterIndex: Int) async -> (content: String, comments: [ParagraphComment]?, readerAccessURL: String?)? {
        let db = database
        await db.flushPendingWrites()
        guard let payload = await BlockingIOExecutor.run({
            db.getChapterPayload(cacheKey: bookUrl, chapterIndex: chapterIndex)
        }) else {
            return nil
        }
        return (payload.content, nil, payload.readerAccessURL)
    }

    func isChapterCached(bookUrl: String, chapterIndex: Int) -> Bool {
        if loadedChapters[bookUrl]?.contains(chapterIndex) == true {
            return true
        }
        if hasPendingClear(for: bookUrl) {
            return false
        }
        if database.isChapterCached(cacheKey: bookUrl, chapterIndex: chapterIndex) {
            loadedChapters[bookUrl, default: []].insert(chapterIndex)
            return true
        }
        return false
    }

    func getCachedChapterIndices(bookUrl: String) -> Set<Int> {
        loadedChapters[bookUrl] ?? []
    }

    /// 兼容调用点：SQLite 索引天然以 `bookUrl` (`chapterCacheKey`) 为单一主键，按需补齐单本索引即可。
    func updateBookMapping(bookUrl: String) {
        if loadedChapters[bookUrl] != nil || hasPendingClear(for: bookUrl) { return }
        if let summary = database.getChapterSummary(cacheKey: bookUrl) {
            chapterSummaryCache[bookUrl] = summary
        }
    }

    func clearCache(bookUrl: String) {
        locallyMutatedKeys.insert(bookUrl)
        clearKeySeq &+= 1
        let token = clearKeySeq
        pendingClearedKeys[bookUrl] = token
        loadedChapters.removeValue(forKey: bookUrl)
        chapterSummaryCache.removeValue(forKey: bookUrl)
        database.enqueueWrite { [weak self] db in
            db.clearBook(cacheKey: bookUrl)
            Task { @MainActor [weak self] in
                if self?.pendingClearedKeys[bookUrl] == token {
                    self?.pendingClearedKeys.removeValue(forKey: bookUrl)
                }
            }
        }
    }

    func clearAllCache() {
        locallyClearedAllEpoch &+= 1
        let epoch = locallyClearedAllEpoch
        locallyMutatedKeys.removeAll()
        pendingClearedKeys.removeAll()
        loadedChapters.removeAll()
        chapterSummaryCache.removeAll()
        database.enqueueWrite { [weak self] db in
            db.clearAllNetworkCaches()
            Task { @MainActor [weak self] in
                guard let self else { return }
                if epoch > self.completedClearAllEpoch {
                    self.completedClearAllEpoch = epoch
                }
            }
        }
    }

    func flushPendingWrites() async {
        await database.flushPendingWrites()
    }

    func getCacheSize() async -> Int64 {
        let db = database
        await db.flushPendingWrites()
        return await BlockingIOExecutor.run {
            db.totalNetworkCacheBytes()
        }
    }

    func formattedCacheSize() async -> String {
        let size = await getCacheSize()
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: size)
    }
}
