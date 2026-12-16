import Foundation
import Combine
import UIKit

struct TemporaryBrowserReaderChapter: Sendable {
    let title: String
    let content: String
}

/// 纯原生 Swift 本地书籍服务（TXT / EPUB / PDF），与 JVM 书源引擎完全解耦。
/// 元数据持久化于 `AppDatabase.local_books`，解析目录与 EPUB 正文缓存于 `ChapterCacheDatabase`（零 `_meta/*.json` 碎文件）。
@MainActor
class LocalBookService: ObservableObject {
    static let shared = LocalBookService()

    let database: AppDatabase
    let cacheDatabase: ChapterCacheDatabase

    @Published var localBooks: [LocalBook] = []
    @Published var isLoading = false
    @Published private var activeImportCount = 0
    @Published var pendingExternalImportFile: CopiedImportFile?
    @Published private(set) var pinnedBooksVersion: Int = 0

    private let fileManager = FileManager.default
    private let booksDirectory: URL
    private let legacyMetaDirectory: URL
    private let coverDirectory: URL
    private let temporaryBrowserReaderPrefix = "__browser_reader__"

    /// 有界 LRU 缓存，防止大 EPUB / TXT 内存无限膨胀。
    private let fullTextCache = LRUCache<String, String>(maxSize: 3)
    private let chapterContentCache = LRUCache<String, [Int: String]>(maxSize: 3)
    private let chaptersCache = LRUCache<String, [LocalChapter]>(maxSize: 8)

    init(
        database: AppDatabase = .shared,
        cacheDatabase: ChapterCacheDatabase = .shared
    ) {
        self.database = database
        self.cacheDatabase = cacheDatabase
        let documentsPath = fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
        booksDirectory = documentsPath.appendingPathComponent("Books", isDirectory: true)
        legacyMetaDirectory = booksDirectory.appendingPathComponent("_meta", isDirectory: true)
        coverDirectory = booksDirectory.appendingPathComponent("_covers", isDirectory: true)

        for dir in [booksDirectory, coverDirectory] {
            if !fileManager.fileExists(atPath: dir.path) {
                try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
            }
        }

        loadMetadata()
        let metaDir = legacyMetaDirectory
        let cacheDB = cacheDatabase
        let booksDir = booksDirectory
        Task { [weak self] in
            await BlockingIOExecutor.run {
                cacheDB.migrateLegacyLocalMetaFilesOnce(metaDirectory: metaDir)
            }
            await self?.syncWithFileSystemAsync(booksDirectory: booksDir)
        }
    }

    // MARK: - 置顶（一等公民字段，消除寄生在 BookService 的跨服务脏状态）

    func isPinned(_ bookId: String) -> Bool {
        localBooks.first(where: { $0.id == bookId })?.isPinned ?? false
    }

    func togglePinned(_ bookId: String) {
        guard let idx = localBooks.firstIndex(where: { $0.id == bookId }) else { return }
        let next = !localBooks[idx].isPinned
        localBooks[idx].isPinned = next
        pinnedBooksVersion &+= 1
        database.enqueueWrite { db in
            do {
                try db.updateLocalBookPinned(id: bookId, isPinned: next)
            } catch {
                Logger.error(error, context: "更新本地书籍置顶状态")
            }
        }
    }

    // MARK: - 文件与章节持久化（ChapterCacheDatabase + AppDatabase）

    private nonisolated static func localBookType(forExtension ext: String) -> LocalBookType? {
        switch ext.lowercased() {
        case "txt": return .txt
        case "epub": return .epub
        case "pdf": return .pdf
        default: return nil
        }
    }

    private func localBookType(forExtension ext: String) -> LocalBookType? {
        Self.localBookType(forExtension: ext)
    }

    private func saveChapters(_ chapters: [LocalChapter], for bookId: String) {
        chaptersCache.put(bookId, value: chapters)
        cacheDatabase.enqueueWrite { db in
            db.saveLocalChapters(chapters, for: bookId)
        }
    }

    private func saveEpubBodies(_ bodies: [String], for bookId: String) {
        var map: [Int: String] = [:]
        map.reserveCapacity(bodies.count)
        for (i, body) in bodies.enumerated() { map[i] = body }
        chapterContentCache.put(bookId, value: map)
        cacheDatabase.enqueueWrite { db in
            db.saveLocalEpubBodies(bodies, for: bookId)
        }
    }

    func loadChapters(for bookId: String) -> [LocalChapter]? {
        if let cached = chaptersCache.get(bookId) { return cached }
        guard let chapters = cacheDatabase.getLocalChapters(bookId: bookId) else { return nil }
        chaptersCache.put(bookId, value: chapters)
        return chapters
    }

    func loadChaptersAsync(for bookId: String) async -> [LocalChapter]? {
        if let cached = chaptersCache.get(bookId) { return cached }
        let db = cacheDatabase
        await db.flushPendingWrites()
        let chapters: [LocalChapter]? = await BlockingIOExecutor.run {
            db.getLocalChapters(bookId: bookId)
        }
        if let chapters { chaptersCache.put(bookId, value: chapters) }
        return chapters
    }

    private func loadEpubBodies(for bookId: String) -> [String]? {
        guard let bodies = cacheDatabase.getLocalEpubBodies(bookId: bookId) else { return nil }
        var map: [Int: String] = [:]
        map.reserveCapacity(bodies.count)
        for (i, body) in bodies.enumerated() { map[i] = body }
        chapterContentCache.put(bookId, value: map)
        return bodies
    }

    private func loadMetadata() {
        localBooks = database.fetchAllLocalBooks()
        pinnedBooksVersion &+= 1
    }

    /// 备份恢复写入本地书籍目录与 SQLite 后热重载内存列表并清空正文/章节缓存。
    func reloadFromDisk() {
        fullTextCache.clear()
        chapterContentCache.clear()
        chaptersCache.clear()
        localBooks = []
        loadMetadata()
        let booksDir = booksDirectory
        Task { [weak self] in
            await self?.syncWithFileSystemAsync(booksDirectory: booksDir)
        }
    }

    private func persistSingleBook(_ book: LocalBook) {
        database.enqueueWrite { db in
            do {
                try db.upsertLocalBook(book)
            } catch {
                Logger.error(error, context: "保存本地书籍元数据失败")
            }
        }
    }

    private func saveMetadata() {
        let snapshot = localBooks
        database.enqueueWrite { db in
            do {
                try db.replaceAllLocalBooks(snapshot)
            } catch {
                Logger.error(error, context: "保存本地书籍元数据失败")
            }
        }
    }

    /// 后台扫盘与 SQLite 同步，绝不在主线程 `init` 里阻塞文件 I/O。
    private func syncWithFileSystemAsync(booksDirectory: URL) async {
        let existingSnapshot = localBooks
        let scan: (missingIds: Set<String>, discovered: [LocalBook]) = await BlockingIOExecutor.run {
            let fm = FileManager.default
            var missing = Set<String>()
            for book in existingSnapshot {
                if !fm.fileExists(atPath: booksDirectory.appendingPathComponent(book.fileName).path) {
                    missing.insert(book.id)
                }
            }
            var discovered: [LocalBook] = []
            if let contents = try? fm.contentsOfDirectory(
                at: booksDirectory,
                includingPropertiesForKeys: [.creationDateKey],
                options: [.skipsHiddenFiles]
            ) {
                let existingNames = Set(existingSnapshot.map(\.fileName))
                for url in contents {
                    let name = url.lastPathComponent
                    guard !name.hasPrefix("_"),
                          let type = Self.localBookType(forExtension: url.pathExtension),
                          !existingNames.contains(name) else { continue }
                    let addedDate = (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date()
                    discovered.append(LocalBook(
                        id: UUID().uuidString,
                        fileName: name,
                        fileType: type,
                        title: url.deletingPathExtension().lastPathComponent,
                        addedDate: addedDate
                    ))
                }
            }
            return (missing, discovered)
        }

        guard !scan.missingIds.isEmpty || !scan.discovered.isEmpty else { return }
        localBooks.removeAll { scan.missingIds.contains($0.id) }
        for book in scan.discovered where !localBooks.contains(where: { $0.fileName == book.fileName }) {
            localBooks.append(book)
        }
        localBooks.sort { $0.addedDate > $1.addedDate }
        saveMetadata()
    }

    // MARK: - 导入

    func importBook(from url: URL) async -> LocalBook? {
        await importBookInternal(
            from: url,
            title: url.deletingPathExtension().lastPathComponent,
            author: nil,
            coverData: nil,
            chapterPattern: nil,
            preferExistingMetadata: false
        )
    }

    func importBook(from url: URL, title: String, author: String?, coverData: Data?, chapterPattern: String?) async -> LocalBook? {
        await importBookInternal(
            from: url,
            title: title,
            author: author,
            coverData: coverData,
            chapterPattern: chapterPattern,
            preferExistingMetadata: true
        )
    }

    private func importBookInternal(
        from url: URL,
        title: String,
        author: String?,
        coverData: Data?,
        chapterPattern: String?,
        preferExistingMetadata: Bool
    ) async -> LocalBook? {
        activeImportCount += 1
        isLoading = true
        defer {
            activeImportCount = max(0, activeImportCount - 1)
            isLoading = activeImportCount > 0
        }

        let fileName = url.lastPathComponent
        do {
            guard let type = localBookType(forExtension: url.pathExtension) else {
                Logger.info("[LocalBookService] 暂不支持导入该格式: \(url.pathExtension)")
                return nil
            }

            let uuid = UUID().uuidString
            let stagedURL = booksDirectory.appendingPathComponent("_import_\(uuid).\(url.pathExtension)")
            try await Self.stageImportFileOffMain(from: url, to: stagedURL)
            var stagedConsumed = false
            defer {
                if !stagedConsumed {
                    Task {
                        await BlockingIOExecutor.run {
                            try? FileManager.default.removeItem(at: stagedURL)
                        }
                    }
                }
            }

            var book = LocalBook(
                id: uuid,
                fileName: fileName,
                fileType: type,
                title: title,
                author: author,
                addedDate: Date(),
                chapterPattern: chapterPattern
            )

            // Parse staged file first so a corrupt replacement NEVER overwrites an existing valid book
            switch type {
            case .pdf:
                guard let parsed = await parsePdfBook(book, at: stagedURL, preferExistingMetadata: preferExistingMetadata) else { return nil }
                book = parsed
            case .txt:
                guard let parsed = await parseTxtBook(book, at: stagedURL) else { return nil }
                book = parsed
            case .epub:
                guard let parsed = await parseEpubBook(book, at: stagedURL, preferExistingMetadata: preferExistingMetadata) else { return nil }
                book = parsed
            }

            let destURL = booksDirectory.appendingPathComponent(fileName)
            try await BlockingIOExecutor.run {
                let fm = FileManager.default
                if fm.fileExists(atPath: destURL.path) {
                    _ = try fm.replaceItemAt(destURL, withItemAt: stagedURL)
                } else {
                    try fm.moveItem(at: stagedURL, to: destURL)
                }
            }
            stagedConsumed = true

            if let coverData {
                LocalBookCoverCache.shared.saveCover(data: coverData, for: uuid)
            }

            if let existing = localBooks.first(where: { $0.fileName == fileName }) {
                cleanupBookFiles(existing)
                localBooks.removeAll { $0.fileName == fileName }
            }
            localBooks.append(book)
            localBooks.sort { $0.addedDate > $1.addedDate }
            saveMetadata()
            return book
        } catch {
            Logger.info("[LocalBookService] 导入书籍失败: \(error)")
            return nil
        }
    }

    private nonisolated static func stageImportFileOffMain(from sourceURL: URL, to stagedURL: URL) async throws {
        try await BlockingIOExecutor.run {
            let accessing = sourceURL.startAccessingSecurityScopedResource()
            defer { if accessing { sourceURL.stopAccessingSecurityScopedResource() } }
            try FileManager.default.copyItem(at: sourceURL, to: stagedURL)
        }
    }

    // MARK: - 原生 Swift TXT 解析

    private func parseTxtBook(_ book: LocalBook, at fileURL: URL? = nil) async -> LocalBook? {
        let targetURL = fileURL ?? book.filePath
        let preferredEncoding = book.detectedEncoding
        let requestedPattern = book.chapterPattern
        let candidatePatterns = ChapterRuleManager.shared.allRules.map(\.pattern)

        let parsed: (text: String, encodingName: String, chosenPattern: String?, chapters: [LocalChapter])? =
            await BlockingIOExecutor.run {
                guard let (text, encodingName) = Self.readTextFileNative(at: targetURL, preferredEncodingName: preferredEncoding),
                      !text.isEmpty else {
                    return nil
                }
                let effectivePattern: String?
                if let p = requestedPattern, !p.isEmpty {
                    effectivePattern = p
                } else {
                    effectivePattern = Self.detectBestTxtPatternNative(in: text, patterns: candidatePatterns)
                }
                let chapters = Self.parseTxtChaptersNative(content: text, pattern: effectivePattern, fallbackChunkLength: 30_000)
                guard !chapters.isEmpty else { return nil }
                return (text, encodingName, effectivePattern, chapters)
            }

        guard let parsed else { return nil }

        var updated = book
        updated.chapterCount = parsed.chapters.count
        updated.detectedEncoding = parsed.encodingName
        updated.chapterPattern = parsed.chosenPattern
        updated.lastReadChapterTitle = parsed.chapters.first?.title

        fullTextCache.put(book.id, value: parsed.text)
        saveChapters(parsed.chapters, for: book.id)
        return updated
    }

    // MARK: - 原生 Swift EPUB 解析（SimpleEpubParser）

    private func parseEpubBook(_ book: LocalBook, at fileURL: URL? = nil, preferExistingMetadata: Bool = false) async -> LocalBook? {
        let targetURL = fileURL ?? book.filePath
        let parsed: ParsedEpubBook? = await BlockingIOExecutor.run {
            do {
                return try SimpleEpubParser.parse(epubURL: targetURL)
            } catch {
                Logger.info("[LocalBookService] SimpleEpubParser 失败: \(error)")
                return nil
            }
        }
        guard let parsed, !parsed.chapters.isEmpty else { return nil }

        let chapters = parsed.chapters.enumerated().map { idx, ch in
            LocalChapter(
                id: idx,
                title: ch.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "第\(idx + 1)章" : ch.title,
                startPosition: 0,
                endPosition: ch.content.count,
                url: "epub://\(idx)"
            )
        }

        var updated = book
        if !preferExistingMetadata {
            if let name = parsed.title, !name.isEmpty { updated.title = name }
            if let author = parsed.author, !author.isEmpty { updated.author = author }
        }
        updated.chapterCount = chapters.count
        updated.detectedEncoding = "UTF-8"
        updated.lastReadChapterTitle = chapters.first?.title

        saveChapters(chapters, for: book.id)
        saveEpubBodies(parsed.chapters.map(\.content), for: book.id)
        if let coverData = parsed.coverData, !LocalBookCoverCache.shared.coverExists(for: book.id) {
            LocalBookCoverCache.shared.saveCover(data: coverData, for: book.id)
        }
        return updated
    }

    // MARK: - 导入预览与全文辅助（100% 原生 Swift）

    func detectChapterPatternForImport(url: URL) async -> (content: String, pattern: String?, chapterCount: Int)? {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }

        let patterns = ChapterRuleManager.shared.allRules.map(\.pattern)
        return await BlockingIOExecutor.run {
            guard let (text, _) = Self.readTextFileNative(at: url, preferredEncodingName: nil), !text.isEmpty else { return nil }
            let pattern = Self.detectBestTxtPatternNative(in: text, patterns: patterns)
            let chapters = Self.parseTxtChaptersNative(content: text, pattern: pattern, fallbackChunkLength: 30_000)
            return (text, pattern, chapters.count)
        }
    }

    nonisolated func previewChapterTitles(content: String, pattern: String?) -> [String] {
        Self.parseTxtChaptersNative(content: content, pattern: pattern, fallbackChunkLength: 30_000).map(\.title)
    }

    nonisolated func previewChapterCount(content: String, pattern: String?) -> Int {
        Self.parseTxtChaptersNative(content: content, pattern: pattern, fallbackChunkLength: 30_000).count
    }

    func previewChapters(book: LocalBook, pattern: String) -> [LocalChapter] {
        guard book.fileType == .txt,
              let fullText = readFullContent(book: book), !fullText.isEmpty else { return [] }
        let pat: String? = pattern.isEmpty ? nil : pattern
        return Self.parseTxtChaptersNative(content: fullText, pattern: pat, fallbackChunkLength: 30_000)
    }

    func readFullContent(book: LocalBook) -> String? {
        switch book.fileType {
        case .txt:
            if let cached = fullTextCache.get(book.id) { return cached }
            guard let (text, _) = Self.readTextFileNative(at: book.filePath, preferredEncodingName: book.detectedEncoding) else {
                return nil
            }
            fullTextCache.put(book.id, value: text)
            return text
        case .epub:
            if let bodies = loadEpubBodies(for: book.id), !bodies.isEmpty {
                return bodies.joined(separator: "\n\n")
            }
            if let parsed = try? SimpleEpubParser.parse(epubURL: book.filePath) {
                let bodies = parsed.chapters.map(\.content)
                saveEpubBodies(bodies, for: book.id)
                return bodies.joined(separator: "\n\n")
            }
            return nil
        case .pdf:
            return nil
        }
    }

    // MARK: - 临时网页阅读书

    func createTemporaryBrowserReaderBook(title: String, author: String?, content: String) async -> LocalBook? {
        let normalizedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "网页正文" : title.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedContent = content.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedContent.isEmpty else { return nil }
        return await createTemporaryBrowserReaderBook(
            title: normalizedTitle, author: author,
            chapters: [TemporaryBrowserReaderChapter(title: normalizedTitle, content: normalizedContent)]
        )
    }

    func createTemporaryBrowserReaderBook(title: String, author: String?, chapters: [TemporaryBrowserReaderChapter]) async -> LocalBook? {
        let normalizedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "网页正文" : title.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedChapters: [TemporaryBrowserReaderChapter] = chapters.enumerated().compactMap { idx, ch in
            let t = ch.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let c = ch.content.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !c.isEmpty else { return nil }
            return TemporaryBrowserReaderChapter(title: t.isEmpty ? "第\(idx + 1)章" : t, content: c)
        }
        guard !normalizedChapters.isEmpty else { return nil }

        let bookId = UUID().uuidString
        let fileName = "\(temporaryBrowserReaderPrefix)\(bookId).txt"
        let bookURL = booksDirectory.appendingPathComponent(fileName)
        var mergedText = ""
        var mergedChapters: [LocalChapter] = []
        var cache: [Int: String] = [:]
        var utf16Cursor = 0
        let sep = "\n\n\n"
        let sepUTF16 = sep.utf16.count

        for (index, ch) in normalizedChapters.enumerated() {
            let startU16 = utf16Cursor
            let lenU16 = ch.content.utf16.count
            let endU16 = startU16 + lenU16
            mergedText.append(ch.content)
            mergedChapters.append(LocalChapter(
                id: index,
                title: ch.title,
                startPosition: startU16,
                endPosition: endU16,
                startUTF16: startU16,
                endUTF16: endU16
            ))
            cache[index] = ch.content
            utf16Cursor = endU16
            if index < normalizedChapters.count - 1 {
                mergedText.append(sep)
                utf16Cursor += sepUTF16
            }
        }

        let mergedData = Data(mergedText.utf8)
        let db = cacheDatabase
        let ok = await BlockingIOExecutor.run { [bookURL, mergedData, mergedChapters, bookId] in
            do {
                try mergedData.write(to: bookURL, options: .atomic)
                db.saveLocalChapters(mergedChapters, for: bookId)
                return true
            } catch {
                return false
            }
        }
        guard ok else { return nil }

        fullTextCache.put(bookId, value: mergedText)
        chapterContentCache.put(bookId, value: cache)
        chaptersCache.put(bookId, value: mergedChapters)
        return LocalBook(
            id: bookId, fileName: fileName, fileType: .txt, title: normalizedTitle, author: author,
            chapterCount: mergedChapters.count, lastReadChapter: 0, lastReadPosition: 0,
            addedDate: Date(), lastReadTime: Date(), detectedEncoding: "UTF-8",
            chapterPattern: nil, lastReadChapterTitle: mergedChapters.first?.title ?? normalizedTitle,
            useReplaceRule: 0, group: nil
        )
    }

    func cleanupTemporaryBrowserReaderBook(_ book: LocalBook) {
        guard book.fileName.hasPrefix(temporaryBrowserReaderPrefix) else { return }
        try? fileManager.removeItem(at: book.filePath)
        cleanupBookFiles(book)
    }

    // MARK: - 元数据更新、删除与进度

    func updateLocalBook(_ book: LocalBook, title: String, author: String?, coverData: Data?, coverChanged: Bool, chapterPattern: String?) async -> LocalBook? {
        let bookId = book.id
        guard let initialIdx = localBooks.firstIndex(where: { $0.id == bookId }) else { return nil }
        var updated = localBooks[initialIdx]
        updated.title = title
        updated.author = author

        if coverChanged {
            if let coverData { LocalBookCoverCache.shared.saveCover(data: coverData, for: bookId) }
            else { LocalBookCoverCache.shared.removeCover(for: bookId) }
        }

        if updated.fileType == .txt, updated.chapterPattern != chapterPattern {
            updated.chapterPattern = chapterPattern
            updated.lastReadChapter = nil
            updated.lastReadPosition = nil
            updated.lastReadChapterTitle = nil
            chapterContentCache.remove(bookId)
            chaptersCache.remove(bookId)
            if let reparsed = await parseTxtBook(updated) {
                updated = reparsed
            }
        }

        // Re-lookup index by stable `bookId` after `await` so concurrent reorder/delete never crashes or clobbers another book.
        guard let currentIdx = localBooks.firstIndex(where: { $0.id == bookId }) else {
            cleanupBookFiles(updated)
            return nil
        }
        updated.isPinned = localBooks[currentIdx].isPinned
        updated.group = localBooks[currentIdx].group
        if let liveLastRead = localBooks[currentIdx].lastReadTime {
            updated.lastReadTime = liveLastRead
        }
        localBooks[currentIdx] = updated
        persistSingleBook(updated)
        return updated
    }

    func deleteBook(_ book: LocalBook) {
        let pathToDelete = book.filePath
        let bookId = book.id
        localBooks.removeAll { $0.id == bookId }
        cleanupBookFiles(book)
        database.enqueueWrite { db in
            try? db.deleteLocalBook(id: bookId)
            try? db.deleteBookmarks(bookKey: bookId)
            try? FileManager.default.removeItem(at: pathToDelete)
        }
        BookmarkService.shared.purgeBookmarks(bookKey: bookId)
    }

    private func cleanupBookFiles(_ book: LocalBook) {
        let bookId = book.id
        fullTextCache.remove(bookId)
        chapterContentCache.remove(bookId)
        chaptersCache.remove(bookId)
        cacheDatabase.enqueueWrite { db in
            db.removeLocalBookCache(bookId: bookId)
        }
        LocalBookCoverCache.shared.removeCover(for: bookId)
    }

    func saveReadingProgress(book: LocalBook, chapterIndex: Int, position: Double = 0) {
        guard let idx = localBooks.firstIndex(where: { $0.id == book.id }) else { return }
        var updated = localBooks[idx]
        updated.lastReadChapter = chapterIndex
        updated.lastReadPosition = position
        if let chapters = chaptersCache.get(book.id) ?? loadChapters(for: book.id), chapterIndex < chapters.count {
            updated.lastReadChapterTitle = chapters[chapterIndex].title
        }
        localBooks[idx] = updated
        persistSingleBook(updated)
    }

    func markAsReading(bookId: String) {
        guard let idx = localBooks.firstIndex(where: { $0.id == bookId }) else { return }
        var updated = localBooks[idx]
        updated.lastReadTime = Date()
        localBooks.remove(at: idx)
        localBooks.insert(updated, at: 0)
        persistSingleBook(updated)
    }

    func updateBook(_ book: LocalBook) {
        guard let idx = localBooks.firstIndex(where: { $0.id == book.id }) else { return }
        localBooks[idx] = book
        persistSingleBook(book)
    }

    func setBookGroup(bookId: String, groupName: String?) {
        guard let idx = localBooks.firstIndex(where: { $0.id == bookId }) else { return }
        localBooks[idx].group = groupName
        persistSingleBook(localBooks[idx])
    }

    func ensureChaptersParsed(_ book: LocalBook) async -> LocalBook {
        let bookId = book.id
        if let chapters = await loadChaptersAsync(for: bookId), !chapters.isEmpty {
            let needsReparse: Bool
            switch book.fileType {
            case .pdf:
                needsReparse = false
            case .txt:
                needsReparse = chapters.first?.startUTF16 == nil
            case .epub:
                let db = cacheDatabase
                await db.flushPendingWrites()
                needsReparse = await BlockingIOExecutor.run {
                    db.getLocalEpubBody(bookId: bookId, chapterIndex: 0) == nil
                }
            }
            if !needsReparse {
                if book.chapterCount != chapters.count, let idx = localBooks.firstIndex(where: { $0.id == bookId }) {
                    localBooks[idx].chapterCount = chapters.count
                    persistSingleBook(localBooks[idx])
                }
                return book
            }
        }
        guard localBooks.contains(where: { $0.id == bookId }) else { return book }
        var updated: LocalBook
        switch book.fileType {
        case .pdf: updated = await parsePdfBook(book) ?? book
        case .txt: updated = await parseTxtBook(book) ?? book
        case .epub: updated = await parseEpubBook(book) ?? book
        }
        guard let currentIdx = localBooks.firstIndex(where: { $0.id == bookId }) else {
            cleanupBookFiles(updated)
            return updated
        }
        updated.isPinned = localBooks[currentIdx].isPinned
        updated.group = localBooks[currentIdx].group
        if let liveLastRead = localBooks[currentIdx].lastReadTime {
            updated.lastReadTime = liveLastRead
        }
        localBooks[currentIdx] = updated
        persistSingleBook(updated)
        return updated
    }

    func reparseChapters(_ book: LocalBook) async -> LocalBook {
        let bookId = book.id
        guard localBooks.contains(where: { $0.id == bookId }) else { return book }
        var updated = book
        updated.chapterCount = nil
        updated.lastReadChapter = nil
        updated.lastReadPosition = nil
        updated.lastReadChapterTitle = nil
        fullTextCache.remove(bookId)
        chapterContentCache.remove(bookId)
        chaptersCache.remove(bookId)
        cacheDatabase.enqueueWrite { db in
            db.removeLocalBookCache(bookId: bookId)
        }
        await cacheDatabase.flushPendingWrites()
        switch book.fileType {
        case .pdf:
            if let reparsed = await parsePdfBook(updated, preferExistingMetadata: true) { updated = reparsed }
        case .txt:
            if let reparsed = await parseTxtBook(updated) { updated = reparsed }
        case .epub:
            if let reparsed = await parseEpubBook(updated, preferExistingMetadata: true) { updated = reparsed }
        }
        guard let currentIdx = localBooks.firstIndex(where: { $0.id == bookId }) else {
            cleanupBookFiles(updated)
            return updated
        }
        updated.isPinned = localBooks[currentIdx].isPinned
        updated.group = localBooks[currentIdx].group
        if let liveLastRead = localBooks[currentIdx].lastReadTime {
            updated.lastReadTime = liveLastRead
        }
        localBooks[currentIdx] = updated
        persistSingleBook(updated)
        return updated
    }

    func updateChapterPattern(book: LocalBook, pattern: String?) {
        guard let idx = localBooks.firstIndex(where: { $0.id == book.id }) else { return }
        localBooks[idx].chapterPattern = pattern
        persistSingleBook(localBooks[idx])
    }

    // MARK: - PDF 解析（iOS 原生 PDFKit）

    private func parsePdfBook(_ book: LocalBook, at fileURL: URL? = nil, preferExistingMetadata: Bool = false) async -> LocalBook? {
        let sourceURL = fileURL ?? book.filePath
        let metadata = await BlockingIOExecutor.run {
            PDFPageImageSource.inspectDocument(at: sourceURL)
        }
        guard let metadata, metadata.pageCount > 0 else { return nil }
        let chapters = (0..<metadata.pageCount).map {
            LocalChapter(id: $0, title: "第\($0 + 1)页", startPosition: $0, endPosition: $0 + 1)
        }
        var updated = book
        if !preferExistingMetadata {
            if let t = metadata.title, !t.isEmpty { updated.title = t }
            if let a = metadata.author, !a.isEmpty { updated.author = a }
        }
        updated.chapterCount = metadata.pageCount
        updated.detectedEncoding = nil
        updated.chapterPattern = nil
        updated.lastReadChapterTitle = chapters.first?.title
        saveChapters(chapters, for: book.id)
        if let coverData = metadata.coverData, !LocalBookCoverCache.shared.coverExists(for: book.id) {
            LocalBookCoverCache.shared.saveCover(data: coverData, for: book.id)
        }
        return updated
    }

    // MARK: - 按章读取正文（100% 原生 Swift）

    func getChapterContent(book: LocalBook, chapterIndex: Int) -> String? {
        guard book.fileType == .txt || book.fileType == .epub else { return nil }
        if let cached = chapterContentCache.get(book.id)?[chapterIndex] { return cached }

        switch book.fileType {
        case .epub:
            if let body = cacheDatabase.getLocalEpubBody(bookId: book.id, chapterIndex: chapterIndex) {
                var map = chapterContentCache.get(book.id) ?? [:]
                map[chapterIndex] = body
                chapterContentCache.put(book.id, value: map)
                return body
            }
            if let parsed = try? SimpleEpubParser.parse(epubURL: book.filePath) {
                let bodies = parsed.chapters.map(\.content)
                saveEpubBodies(bodies, for: book.id)
                if chapterIndex >= 0, chapterIndex < bodies.count {
                    return bodies[chapterIndex]
                }
            }
            return nil

        case .txt:
            guard let chapters = loadChapters(for: book.id),
                  chapterIndex >= 0, chapterIndex < chapters.count,
                  let fullText = readFullContent(book: book) else { return nil }
            let text = Self.sliceTxtChapter(fullText: fullText, chapter: chapters[chapterIndex])
            var map = chapterContentCache.get(book.id) ?? [:]
            map[chapterIndex] = text
            chapterContentCache.put(book.id, value: map)
            return text

        case .pdf:
            return nil
        }
    }

    func getChapterContentAsync(book: LocalBook, chapterIndex: Int) async -> String? {
        guard book.fileType == .txt || book.fileType == .epub else { return nil }
        if let cached = chapterContentCache.get(book.id)?[chapterIndex] { return cached }

        switch book.fileType {
        case .epub:
            let db = cacheDatabase
            let bookId = book.id
            await db.flushPendingWrites()
            if let directBody = await BlockingIOExecutor.run({
                db.getLocalEpubBody(bookId: bookId, chapterIndex: chapterIndex)
            }) {
                var map = chapterContentCache.get(bookId) ?? [:]
                map[chapterIndex] = directBody
                chapterContentCache.put(bookId, value: map)
                return directBody
            }
            let epubURL = book.filePath
            let bodies: [String]? = await BlockingIOExecutor.run {
                (try? SimpleEpubParser.parse(epubURL: epubURL))?.chapters.map(\.content)
            }
            guard let bodies, chapterIndex >= 0, chapterIndex < bodies.count else { return nil }
            saveEpubBodies(bodies, for: book.id)
            return bodies[chapterIndex]

        case .txt:
            var chapters = await loadChaptersAsync(for: book.id)
            if chapters == nil || chapters?.first?.startUTF16 == nil {
                _ = await ensureChaptersParsed(book)
                chapters = await loadChaptersAsync(for: book.id)
            }
            guard let chapters, chapterIndex >= 0, chapterIndex < chapters.count else { return nil }
            let chapter = chapters[chapterIndex]
            let fullText: String?
            if let cached = fullTextCache.get(book.id) {
                fullText = cached
            } else {
                let fileURL = book.filePath
                let encoding = book.detectedEncoding
                let loaded = await BlockingIOExecutor.run {
                    Self.readTextFileNative(at: fileURL, preferredEncodingName: encoding)?.0
                }
                if let loaded { fullTextCache.put(book.id, value: loaded) }
                fullText = loaded
            }
            guard let fullText else { return nil }
            let text = Self.sliceTxtChapter(fullText: fullText, chapter: chapter)
            var map = chapterContentCache.get(book.id) ?? [:]
            map[chapterIndex] = text
            chapterContentCache.put(book.id, value: map)
            return text

        case .pdf:
            return nil
        }
    }

    func clearCache(fileName: String? = nil) {
        if let fn = fileName, let book = localBooks.first(where: { $0.fileName == fn }) {
            fullTextCache.remove(book.id)
            chapterContentCache.remove(book.id)
            chaptersCache.remove(book.id)
        } else {
            fullTextCache.clear()
            chapterContentCache.clear()
            chaptersCache.clear()
        }
    }

    // MARK: - 纯原生 Swift 文本编码检测与分章算法

    nonisolated static func readTextFileNative(at url: URL, preferredEncodingName: String?) -> (String, String)? {
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return nil }

        // 1. BOM detection
        if data.count >= 3, data[0] == 0xEF, data[1] == 0xBB, data[2] == 0xBF {
            let s = String(decoding: data.dropFirst(3), as: UTF8.self)
            return (s, "UTF-8")
        }
        if data.count >= 2, data[0] == 0xFF, data[1] == 0xFE {
            if let s = String(data: data, encoding: .utf16LittleEndian) { return (s, "UTF-16LE") }
        }
        if data.count >= 2, data[0] == 0xFE, data[1] == 0xFF {
            if let s = String(data: data, encoding: .utf16BigEndian) { return (s, "UTF-16BE") }
        }

        // 2. Preferred encoding if stored
        if let pref = preferredEncodingName?.uppercased(), !pref.isEmpty {
            if pref == "UTF-8", let s = String(data: data, encoding: .utf8) { return (s, "UTF-8") }
            if pref.contains("GB") || pref == "GB18030" || pref == "GBK" {
                let s = decodeGB18030Tolerant(data)
                if !s.isEmpty { return (s, "GB18030") }
            }
            if pref == "BIG5" {
                let enc = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.big5.rawValue)))
                if let s = String(data: data, encoding: enc) { return (s, "BIG5") }
            }
        }

        // 3. Strict UTF-8 first
        if let s = String(data: data, encoding: .utf8) {
            return (s, "UTF-8")
        }

        // 4. GB18030 (superset of GBK / GB2312) strict then tolerant
        let gb18030 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        if let s = String(data: data, encoding: gb18030) {
            return (s, "GB18030")
        }
        let tolerantGb = decodeGB18030Tolerant(data)
        if !tolerantGb.isEmpty {
            return (tolerantGb, "GB18030")
        }

        // 5. Big5 / Shift-JIS / lossy UTF-8 fallback
        let big5 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.big5.rawValue)))
        if let s = String(data: data, encoding: big5) { return (s, "BIG5") }
        return (String(decoding: data, as: UTF8.self), "UTF-8")
    }

    nonisolated private static func decodeGB18030Tolerant(_ data: Data) -> String {
        let gb18030 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        if let s = String(data: data, encoding: gb18030) { return s }

        // Line-by-line / byte-tolerant fallback so an isolated corrupt byte never fails the entire novel
        var result = ""
        result.reserveCapacity(data.count)
        let bytes = [UInt8](data)
        var lineStart = 0
        var i = 0
        while i <= bytes.count {
            if i == bytes.count || bytes[i] == 0x0A {
                let end = (i < bytes.count) ? (i + 1) : i
                if end > lineStart {
                    let slice = Data(bytes[lineStart..<end])
                    if let line = String(data: slice, encoding: gb18030) {
                        result.append(line)
                    } else {
                        // Drop invalid trailing/isolated bytes inside this line
                        var pos = lineStart
                        while pos < end {
                            let b = bytes[pos]
                            if b < 0x80 {
                                result.append(Character(UnicodeScalar(b)))
                                pos += 1
                            } else if pos + 1 < end, let ch = String(data: Data(bytes[pos..<(pos + 2)]), encoding: gb18030) {
                                result.append(ch)
                                pos += 2
                            } else if pos + 3 < end, let ch = String(data: Data(bytes[pos..<(pos + 4)]), encoding: gb18030) {
                                result.append(ch)
                                pos += 4
                            } else {
                                pos += 1
                            }
                        }
                    }
                }
                lineStart = i + 1
            }
            i += 1
        }
        return result
    }

    nonisolated static func detectBestTxtPatternNative(in content: String, patterns: [String]) -> String? {
        let ns = content as NSString
        let sampleLen = min(ns.length, 512_000)
        let sampleRange = NSRange(location: 0, length: sampleLen)

        var bestPattern: String?
        var bestScore = 0
        for pattern in patterns where !pattern.isEmpty {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines]) else { continue }
            let count = regex.numberOfMatches(in: content, options: [], range: sampleRange)
            if count >= 2, count > bestScore {
                bestScore = count
                bestPattern = pattern
            }
        }
        return bestPattern
    }

    nonisolated static func parseTxtChaptersNative(
        content: String,
        pattern: String?,
        fallbackChunkLength: Int = 30_000
    ) -> [LocalChapter] {
        let ns = content as NSString
        let totalLen = ns.length
        guard totalLen > 0 else { return [] }

        if let pattern, !pattern.isEmpty,
           let regex = try? NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines]) {
            let matches = regex.matches(in: content, options: [], range: NSRange(location: 0, length: totalLen))
            if !matches.isEmpty {
                var chapters: [LocalChapter] = []
                chapters.reserveCapacity(matches.count + 1)

                let firstLoc = matches[0].range.location
                if firstLoc > 0 {
                    let preface = ns.substring(with: NSRange(location: 0, length: firstLoc))
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if !preface.isEmpty {
                        chapters.append(LocalChapter(
                            id: 0, title: "前言",
                            startPosition: 0, endPosition: firstLoc,
                            startUTF16: 0, endUTF16: firstLoc
                        ))
                    }
                }

                for (idx, match) in matches.enumerated() {
                    let title = ns.substring(with: match.range).trimmingCharacters(in: .whitespacesAndNewlines)
                    let bodyStart = match.range.location + match.range.length
                    let bodyEnd = (idx + 1 < matches.count) ? matches[idx + 1].range.location : totalLen
                    let chId = chapters.count
                    chapters.append(LocalChapter(
                        id: chId,
                        title: title.isEmpty ? "第\(chId + 1)章" : title,
                        startPosition: bodyStart,
                        endPosition: max(bodyStart, bodyEnd),
                        startUTF16: bodyStart,
                        endUTF16: max(bodyStart, bodyEnd)
                    ))
                }
                if !chapters.isEmpty { return chapters }
            }
        }

        // Fixed-length fallback chunking (split cleanly at newline near chunk boundary)
        let chunkSize = max(fallbackChunkLength, 2_000)
        var chapters: [LocalChapter] = []
        var cursor = 0
        while cursor < totalLen {
            var end = min(cursor + chunkSize, totalLen)
            if end < totalLen {
                let searchStart = max(cursor, end - 500)
                let nlRange = ns.range(of: "\n", options: .backwards, range: NSRange(location: searchStart, length: end - searchStart))
                if nlRange.location != NSNotFound && nlRange.location > cursor {
                    end = nlRange.location + 1
                }
            }
            let idx = chapters.count
            chapters.append(LocalChapter(
                id: idx,
                title: "第\(idx + 1)节",
                startPosition: cursor,
                endPosition: end,
                startUTF16: cursor,
                endUTF16: end
            ))
            cursor = end
        }
        return chapters
    }

    nonisolated private static func sliceTxtChapter(fullText: String, chapter: LocalChapter) -> String {
        let ns = fullText as NSString
        let totalLen = ns.length
        let start = max(0, min(chapter.startUTF16 ?? chapter.startPosition, totalLen))
        let end = max(start, min(chapter.endUTF16 ?? chapter.endPosition, totalLen))
        return ns.substring(with: NSRange(location: start, length: end - start))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
