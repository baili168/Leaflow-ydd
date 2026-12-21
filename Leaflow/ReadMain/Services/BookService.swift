import Foundation
import Combine

@MainActor
class BookService: ObservableObject {
    private var childObservations: Set<AnyCancellable> = []
    /// True once a user-visible mutation happened before the asynchronous
    /// initial DB load completed. The old loader could overwrite that in-memory
    /// book with its stale empty snapshot on iOS 15.
    private var hasInMemoryMutation = false

    static let shared = BookService()

    let database: AppDatabase

    @Published var bookshelf: [Book] = []
    @Published var groups: [BookGroup] = []
    @Published var isLoading = false
    @Published var errorMessage: String?

    private let readySignal = AsyncReadySignal()
    @Published private(set) var isReady = false

    func waitUntilReady() async {
        if isReady { return }
        await readySignal.wait()
    }

    @discardableResult
    private func reportError(_ appError: AppError) -> AppError {
        errorMessage = appError.errorDescription
        return appError
    }

    @Published private(set) var readTimesVersion: Int = 0
    @Published private(set) var pinnedBooksVersion: Int = 0
    @Published private(set) var pinnedExploreSources: Set<String> = []
    @Published private(set) var pinnedExploreVersion: Int = 0
    /// In-memory tracking of books that already ran `getBookInfo` this session.
    @Published private var completedBookInfoKeys: Set<String> = []

    func hasCompletedBookInfo(for book: Book) -> Bool {
        completedBookInfoKeys.contains(book.chapterCacheKey)
    }

    func markBookInfoCompleted(for book: Book) {
        completedBookInfoKeys.insert(book.chapterCacheKey)
    }

    private let chapterCache: ChapterCacheService
    private let sourceService: SourceService
    private let chapterListMemoryCache = LRUCache<String, [Chapter]>(maxSize: 15)

    init(
        database: AppDatabase = .shared,
        chapterCache: ChapterCacheService = .shared,
        sourceService: SourceService = .shared
    ) {
        self.database = database
        self.chapterCache = chapterCache
        self.sourceService = sourceService
        isLoading = true
        Task {
            await loadLocalBookshelf()
            isLoading = false
            isReady = true
            await readySignal.signal()
            Logger.info("BookService 就绪, 书架: \(bookshelf.count) 本", module: .bookService)
        }

        childObservations = forwardObservableChanges(
            from: [chapterCache.objectWillChange, sourceService.objectWillChange],
            to: objectWillChange
        )
    }

    // MARK: - SQLite 书架存储 & JVM appDb.bookDao 同步

    private func loadLocalBookshelf(replaceMemory: Bool = false) async {
        let db = database
        await db.flushPendingWrites()
        let snapshot: (books: [Book], groups: [BookGroup], pinnedExplore: Set<String>) = await BlockingIOExecutor.run {
            (db.fetchAllBooks(), db.fetchAllBookGroups(), db.fetchPinnedExploreSources())
        }

        if replaceMemory || self.groups.isEmpty {
            self.groups = snapshot.groups
        } else {
            let existingNames = Set(self.groups.map(\.name))
            self.groups.append(contentsOf: snapshot.groups.filter { !existingNames.contains($0.name) })
        }
        if replaceMemory {
            self.pinnedExploreSources = snapshot.pinnedExplore
        } else {
            self.pinnedExploreSources.formUnion(snapshot.pinnedExplore)
        }

        var seenIds = Set<String>()
        var uniqueBooks: [Book] = []
        var needsResave = false
        // Preserve any in-memory books mutated before initial startup load finished.
        if !replaceMemory && (self.hasInMemoryMutation || !self.bookshelf.isEmpty) {
            for var existing in self.bookshelf {
                if existing.normalizeBookIdIfNeeded() { needsResave = true }
                if seenIds.insert(existing.id).inserted {
                    uniqueBooks.append(existing)
                }
            }
        }
        for var book in snapshot.books {
            if book.normalizeBookIdIfNeeded() { needsResave = true }
            guard !book.bookUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !book.bookname.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  seenIds.insert(book.id).inserted else {
                if replaceMemory { needsResave = true }
                continue
            }
            uniqueBooks.append(book)
        }
        self.bookshelf = uniqueBooks
        if needsResave {
            let toSave = uniqueBooks
            database.enqueueWrite { db in
                try? db.replaceAllBooks(toSave)
            }
        }
        LegadoHostEntityStore.updateBooks(uniqueBooks)
        readTimesVersion &+= 1
        pinnedBooksVersion &+= 1
        pinnedExploreVersion &+= 1

        // One-time migration of legacy file-based ChapterCache directories into ChapterCache.sqlite
        if database === AppDatabase.shared {
            chapterCache.migrateLegacyFilesIfNeeded(knownBooks: uniqueBooks)
        }
    }

    func flushPendingWrites() async {
        await database.flushPendingWrites()
    }

    /// 备份恢复写入 SQLite 后热重载书架、分组、置顶状态与 JVM 宿主书架快照。
    func reloadFromDiskAfterRestore() async {
        completedBookInfoKeys.removeAll()
        chapterListMemoryCache.clear()
        LegadoHostEntityStore.clearChaptersCache()
        await loadLocalBookshelf(replaceMemory: true)
    }

    // MARK: - 置顶与阅读时间（一等公民字段，单行 SQLite UPDATE，零跨服务寄生）

    func isPinned(_ bookId: String) -> Bool {
        bookshelf.first(where: { $0.id == bookId })?.isPinned ?? false
    }

    func togglePinned(_ bookId: String) {
        guard let index = bookshelf.firstIndex(where: { $0.id == bookId }) else { return }
        let next = !bookshelf[index].isPinned
        bookshelf[index].isPinned = next
        pinnedBooksVersion &+= 1
        database.enqueueWrite { db in
            do {
                try db.updateBookPinned(bookId: bookId, isPinned: next)
            } catch {
                Logger.error(error, context: "更新书籍置顶状态", module: .bookService)
            }
        }
    }

    func isExplorePinned(_ source: BookSource) -> Bool {
        pinnedExploreSources.contains(source.bookSourceUrl)
    }

    func toggleExplorePinned(_ source: BookSource) {
        let url = source.bookSourceUrl
        let nextPinned = !pinnedExploreSources.contains(url)
        if nextPinned {
            pinnedExploreSources.insert(url)
        } else {
            pinnedExploreSources.remove(url)
        }
        pinnedExploreVersion &+= 1
        database.enqueueWrite { db in
            do {
                try db.setExplorePinned(url: url, pinned: nextPinned)
            } catch {
                Logger.error(error, context: "更新发现页置顶状态", module: .bookService)
            }
        }
    }

    func lastReadTime(for bookId: String) -> Date {
        bookshelf.first(where: { $0.id == bookId })?.lastReadTime ?? .distantPast
    }

    func setLastReadTime(_ date: Date, for bookId: String) {
        guard let index = bookshelf.firstIndex(where: { $0.id == bookId }) else { return }
        if let existing = bookshelf[index].lastReadTime, existing >= date { return }
        bookshelf[index].lastReadTime = date
        readTimesVersion &+= 1
        database.enqueueWrite { db in
            do {
                try db.updateBookLastReadTime(bookId: bookId, date: date)
            } catch {
                Logger.error(error, context: "更新最后阅读时间", module: .bookService)
            }
        }
    }

    func clearLocalBookshelf() {
        let removedBooks = bookshelf
        bookshelf = []
        groups = []
        database.enqueueWrite { db in
            do {
                try db.deleteAllBooksAndGroups()
            } catch {
                Logger.error(error, context: "清空书架", module: .bookService)
            }
        }
        LegadoHostEntityStore.updateBooks([])
        LegadoHostEntityStore.clearChaptersCache()
        for book in removedBooks {
            chapterCache.clearCache(bookUrl: book.chapterCacheKey)
        }
    }

    // MARK: - 书架管理 & SourceCallBack 联动

    private func fireShelfCallback(event: String, book: Book) {
        guard let sourceUrl = book.bookSourceUrl,
              let source = sourceService.getSource(byUrl: sourceUrl),
              source.eventListener == true,
              let js = source.ruleContent?.callBackJs, !js.isEmpty else { return }
        LegadoIO.dispatch {
            _ = LegadoWebBookClient.executeSourceCallback(source: source, event: event, book: book)
        }
    }

    func addBook(_ book: Book, useReplaceRule: Bool = true, preferredCoverUrl: String? = nil) -> Bool {
        hasInMemoryMutation = true
        if ProcessInfo.processInfo.environment["LEAFLOW_UI_DIAGNOSTICS"] == "1" {
            NSLog("LeaflowUIFlow addBook request service=%@ bookname=%@ url=%@ origin=%@ originKey=%@ currentCount=%d",
                  String(describing: ObjectIdentifier(self)), book.bookname, book.bookUrl, book.bookSourceUrl ?? "", book.originKey, bookshelf.count)
        }
        guard !book.bookUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !book.bookname.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            if ProcessInfo.processInfo.environment["LEAFLOW_UI_DIAGNOSTICS"] == "1" {
                NSLog("LeaflowUIFlow addBook rejected for empty URL or title")
            }
            return false
        }
        var bookToAdd = book
        bookToAdd.normalizeBookIdIfNeeded()
        if bookToAdd.useReplaceRule == nil {
            bookToAdd.useReplaceRule = useReplaceRule ? 1 : 0
        }
        if let preferred = preferredCoverUrl, !preferred.isEmpty,
           (book.coverUrl?.isEmpty ?? true), (book.customCoverUrl?.isEmpty ?? true) {
            bookToAdd.customCoverUrl = preferred
        }
        if bookshelf.contains(where: { $0.originKey == bookToAdd.originKey }) {
            if ProcessInfo.processInfo.environment["LEAFLOW_UI_DIAGNOSTICS"] == "1" {
                NSLog("LeaflowUIFlow addBook found duplicate title=%@ originKey=%@", bookToAdd.bookname, bookToAdd.originKey)
            }
            return false
        }
        bookToAdd.lastReadTime = bookToAdd.lastReadTime ?? Date()
        // Assign a new published value rather than mutating the wrapped array
        // in place. SwiftUI 15 may otherwise miss the @Published writeback and
        // keep the bookshelf VM's cached empty ordering visible.
        bookshelf = [bookToAdd] + bookshelf
        readTimesVersion &+= 1
        let snapshot = bookshelf
        database.enqueueWrite { db in
            do {
                try db.replaceAllBooks(snapshot)
            } catch {
                Logger.error(error, context: "加入书架", module: .bookService)
            }
        }
        LegadoHostEntityStore.updateBooks(bookshelf)
        fireShelfCallback(event: "addBookShelf", book: bookToAdd)
        if ProcessInfo.processInfo.environment["LEAFLOW_UI_DIAGNOSTICS"] == "1" {
            NSLog("LeaflowUIFlow addBook accepted title=%@ normalizedId=%@ originKey=%@ newCount=%d",
                  bookToAdd.bookname, bookToAdd.id, bookToAdd.originKey, bookshelf.count)
        }
        return true
    }

    func deleteBook(_ book: Book) -> Bool {
        hasInMemoryMutation = true
        let removed = bookshelf.filter { $0.matchesBookshelfIdentity(as: book) }
        bookshelf.removeAll { $0.matchesBookshelfIdentity(as: book) }
        let remainingFingerprints = Set(bookshelf.map(\.contentFingerprint))
        let orphanFps = removed.map(\.contentFingerprint).filter { !remainingFingerprints.contains($0) }
        let bookUrl = book.bookUrl
        let origin = book.bookSourceUrl ?? ""
        let orphanFp = orphanFps.first
        database.enqueueWrite { db in
            do {
                try db.deleteBook(
                    bookUrl: bookUrl,
                    origin: origin,
                    orphanFingerprint: orphanFp
                )
            } catch {
                Logger.error(error, context: "删除书籍", module: .bookService)
            }
        }
        for fp in orphanFps {
            BookmarkService.shared.purgeBookmarks(bookKey: fp)
        }
        for item in removed {
            chapterCache.clearCache(bookUrl: item.chapterCacheKey)
        }
        LegadoHostEntityStore.updateBooks(bookshelf)
        fireShelfCallback(event: "delBookShelf", book: book)
        return true
    }

    func deleteBooks(_ bookIds: [String]) -> Bool {
        hasInMemoryMutation = true
        let idSet = Set(bookIds)
        let removed = bookshelf.filter { idSet.contains($0.id) }
        bookshelf.removeAll { idSet.contains($0.id) }
        let remainingFingerprints = Set(bookshelf.map(\.contentFingerprint))
        let orphanFps = Array(Set(removed.map(\.contentFingerprint)).subtracting(remainingFingerprints))
        database.enqueueWrite { db in
            do {
                try db.deleteBooks(bookIds: bookIds, orphanFingerprints: orphanFps)
            } catch {
                Logger.error(error, context: "批量删除书籍", module: .bookService)
            }
        }
        for fp in orphanFps {
            BookmarkService.shared.purgeBookmarks(bookKey: fp)
        }
        for book in removed {
            chapterCache.clearCache(bookUrl: book.chapterCacheKey)
            fireShelfCallback(event: "delBookShelf", book: book)
        }
        LegadoHostEntityStore.updateBooks(bookshelf)
        return true
    }

    func updateBook(_ book: Book) {
        var normalizedBook = book
        normalizedBook.normalizeBookIdIfNeeded()
        let exactIndex = bookshelf.firstIndex(where: { $0.matchesBookshelfIdentity(as: normalizedBook) })
        let uniqueIdIndex: Int? = {
            let matches = bookshelf.indices.filter { bookshelf[$0].id == book.id || bookshelf[$0].id == normalizedBook.id }
            return matches.count == 1 ? matches[0] : nil
        }()
        if let index = exactIndex ?? uniqueIdIndex {
            let existing = bookshelf[index]
            normalizedBook.group = Book.normalizedIdentifier(normalizedBook.group) ?? Book.normalizedIdentifier(existing.group)
            // Preserve first-class shelf metadata when callers pass a freshly fetched Book
            if !normalizedBook.isPinned && existing.isPinned {
                normalizedBook.isPinned = existing.isPinned
            }
            if normalizedBook.lastReadTime == nil {
                normalizedBook.lastReadTime = existing.lastReadTime
            }
            bookshelf[index] = normalizedBook
            let updatedSnapshot = normalizedBook
            database.enqueueWrite { db in
                do {
                    try db.upsertBook(updatedSnapshot, sortOrder: index)
                } catch {
                    Logger.error(error, context: "更新书籍", module: .bookService)
                }
            }
            LegadoHostEntityStore.updateBooks(bookshelf)
        }
    }

    // MARK: - 章节管理

    func resolveFetchedChapterList(_ chapters: [Chapter], cacheKey: String, bookUrl: String? = nil) async -> [Chapter] {
        if !chapters.isEmpty {
            chapterListMemoryCache.put(cacheKey, value: chapters)
            chapterCache.saveChapterList(bookUrl: cacheKey, chapters: chapters)
            if let bookUrl, !bookUrl.isEmpty {
                LegadoHostEntityStore.updateChapters(bookUrl: bookUrl, chapters: chapters)
            }
            return chapters
        }
        chapterListMemoryCache.remove(cacheKey)
        if let cached = await chapterCache.getChapterList(bookUrl: cacheKey), !cached.isEmpty {
            chapterListMemoryCache.put(cacheKey, value: cached)
            return cached
        }
        return chapters
    }

    func clearChapterListMemoryCache(reason: String) {
        chapterListMemoryCache.clear()
    }

    private func storedBook(bookSourceUrl: String, bookUrl: String) -> Book? {
        bookshelf.first(where: { $0.bookUrl == bookUrl && $0.bookSourceUrl == bookSourceUrl })
    }

    func getChapterList(bookSourceUrl: String, bookUrl: String, bookName: String, useReplaceRule: Bool = true, needRefresh: Bool = false) async -> [Chapter]? {
        var book = storedBook(bookSourceUrl: bookSourceUrl, bookUrl: bookUrl)
            ?? Book(bookUrl: bookUrl, bookname: bookName, bookSourceUrl: bookSourceUrl)
        if book.useReplaceRule == nil {
            book.useReplaceRule = useReplaceRule ? 1 : 0
        }
        return await getChapterListInternal(bookSourceUrl: bookSourceUrl, book: book, needRefresh: needRefresh)
    }

    func getChapterList(for book: Book, useReplaceRule: Bool = true, needRefresh: Bool = false) async -> [Chapter]? {
        guard let bookSourceUrl = book.bookSourceUrl else {
            return await chapterCache.getChapterList(bookUrl: book.chapterCacheKey)
        }
        var effectiveBook = book
        if effectiveBook.useReplaceRule == nil {
            effectiveBook.useReplaceRule = useReplaceRule ? 1 : 0
        }
        return await getChapterListInternal(bookSourceUrl: bookSourceUrl, book: effectiveBook, needRefresh: needRefresh)
    }

    private func getChapterListInternal(bookSourceUrl: String, book: Book, needRefresh: Bool = false) async -> [Chapter]? {
        let cacheKey = Book.chapterCacheKey(bookUrl: book.bookUrl, bookSourceUrl: bookSourceUrl)
        if !needRefresh, let mem = chapterListMemoryCache.get(cacheKey) { return mem }
        if !needRefresh, let cached = await chapterCache.getChapterList(bookUrl: cacheKey) {
            chapterListMemoryCache.put(cacheKey, value: cached)
            LegadoHostEntityStore.updateChapters(bookUrl: book.bookUrl, chapters: cached)
            return cached
        }
        guard let source = sourceService.getSource(byUrl: bookSourceUrl) else {
            reportError(.sourceNotFound(url: bookSourceUrl))
            return await chapterCache.getChapterList(bookUrl: cacheKey)
        }
        if let (chapters, updatedBook) = await sourceService.getChapterListWithBook(source: source, book: book, needRefresh: needRefresh) {
            if let existing = bookshelf.first(where: { $0.matchesBookshelfIdentity(as: updatedBook) }) {
                var merged = existing
                if let v = updatedBook.tocUrl, !v.isEmpty { merged.tocUrl = v }
                if let v = updatedBook.variable { merged.variable = v }
                if let v = updatedBook.tocHtml, !v.isEmpty { merged.tocHtml = v }
                if let v = updatedBook.reverseToc { merged.reverseToc = v }
                if let v = updatedBook.downloadUrls, !v.isEmpty { merged.downloadUrls = v }
                if !chapters.isEmpty { merged.totalChapterCount = chapters.count }
                updateBook(merged)
            }
            return await resolveFetchedChapterList(chapters, cacheKey: cacheKey, bookUrl: book.bookUrl)
        }
        if !needRefresh, let cached = await chapterCache.getChapterList(bookUrl: cacheKey) {
            chapterListMemoryCache.put(cacheKey, value: cached)
            return cached
        }
        return nil
    }

    func getChapterContent(
        bookSourceUrl: String,
        bookUrl: String,
        index: Int,
        bookName: String,
        useReplaceRule: Bool = true,
        type: Int = 0,
        needRefresh: Bool = false,
        rawImageMode: Bool = false,
        knownChapters: [Chapter]? = nil
    ) async -> ChapterContent? {
        var book = storedBook(bookSourceUrl: bookSourceUrl, bookUrl: bookUrl)
            ?? Book(bookUrl: bookUrl, bookname: bookName, bookSourceUrl: bookSourceUrl)
        if book.useReplaceRule == nil {
            book.useReplaceRule = useReplaceRule ? 1 : 0
        }
        return await getChapterContentInternal(
            bookSourceUrl: bookSourceUrl, book: book, index: index,
            type: type, needRefresh: needRefresh, rawImageMode: rawImageMode, knownChapters: knownChapters
        )
    }

    func getChapterContent(
        for book: Book,
        index: Int,
        useReplaceRule: Bool = true,
        type: Int = 0,
        needRefresh: Bool = false,
        rawImageMode: Bool = false,
        knownChapters: [Chapter]? = nil
    ) async -> ChapterContent? {
        guard let bookSourceUrl = book.bookSourceUrl else { return nil }
        var effectiveBook = book
        if effectiveBook.useReplaceRule == nil {
            effectiveBook.useReplaceRule = useReplaceRule ? 1 : 0
        }
        return await getChapterContentInternal(
            bookSourceUrl: bookSourceUrl, book: effectiveBook, index: index,
            type: type, needRefresh: needRefresh, rawImageMode: rawImageMode, knownChapters: knownChapters
        )
    }

    private func getChapterContentInternal(
        bookSourceUrl: String,
        book: Book,
        index: Int,
        type: Int = 0,
        needRefresh: Bool = false,
        rawImageMode: Bool = false,
        knownChapters: [Chapter]? = nil
    ) async -> ChapterContent? {
        if ProcessInfo.processInfo.environment["LEAFLOW_UI_DIAGNOSTICS"] == "1" {
            NSLog("LeaflowUIFlow BookService content-enter index=%ld known=%ld source=%d", index,
                  knownChapters?.count ?? -1, book.bookSourceUrl == nil ? 0 : 1)
        }
        guard let source = sourceService.getSource(byUrl: bookSourceUrl) else { return nil }
        let chaptersForContent: [Chapter]?
        if let knownChapters, knownChapters.indices.contains(index) {
            chaptersForContent = knownChapters
        } else {
            chaptersForContent = await getChapterList(for: book, needRefresh: needRefresh)
        }
        guard let chapters = chaptersForContent, index < chapters.count else { return nil }
        let chapter = chapters[index]
        if ProcessInfo.processInfo.environment["LEAFLOW_UI_DIAGNOSTICS"] == "1" {
            NSLog("LeaflowUIFlow BookService content-resolved index=%ld count=%ld volume=%d url=%@", index,
                  chapters.count, chapter.isVolumeHeader ? 1 : 0, chapter.url)
        }
        let nextChapterUrl = index + 1 < chapters.count ? chapters[index + 1].url : nil
        return await sourceService.getChapterContent(
            source: source, book: book, chapter: chapter,
            nextChapterUrl: nextChapterUrl, type: type,
            needRefresh: needRefresh, rawImageMode: rawImageMode
        )
    }

    // MARK: - 阅读进度（单行 SQLite 更新，零整文件重编码）

    func saveReadProgress(
        book: Book,
        chapterIndex: Int,
        chapterTitle: String,
        position: Double,
        totalChapters: Int? = nil,
        webViewProgress: WebViewScrollProgress? = nil
    ) {
        guard let index = bookshelf.firstIndex(where: { $0.matchesBookshelfIdentity(as: book) }) else { return }
        applyProgress(at: index, chapterIndex: chapterIndex, chapterTitle: chapterTitle, position: position, totalChapters: totalChapters, webViewProgress: webViewProgress)
    }

    func saveReadProgress(bookId: String, chapterIndex: Int, chapterTitle: String, position: Double, totalChapters: Int? = nil) {
        let matches = bookshelf.indices.filter { bookshelf[$0].id == bookId }
        guard matches.count == 1, let index = matches.first else { return }
        applyProgress(at: index, chapterIndex: chapterIndex, chapterTitle: chapterTitle, position: position, totalChapters: totalChapters, webViewProgress: nil)
    }

    private func applyProgress(
        at index: Int,
        chapterIndex: Int,
        chapterTitle: String,
        position: Double,
        totalChapters: Int?,
        webViewProgress: WebViewScrollProgress?
    ) {
        bookshelf[index].durChapterIndex = chapterIndex
        bookshelf[index].durChapterTitle = chapterTitle
        bookshelf[index].durChapterPos = position
        if let webViewProgress { bookshelf[index].webViewScrollProgress = webViewProgress }
        if let total = totalChapters { bookshelf[index].totalChapterCount = total }
        bookshelf[index].normalizeBookIdIfNeeded()
        let updated = bookshelf[index]
        database.enqueueWrite { db in
            do {
                try db.upsertBook(updated, sortOrder: index)
            } catch {
                Logger.error(error, context: "保存阅读进度", module: .bookService)
            }
        }
        LegadoHostEntityStore.updateBooks(bookshelf)
    }

    // MARK: - 分组管理

    func addGroup(name: String) -> Bool {
        if groups.contains(where: { $0.name == name }) { return false }
        let sortOrder = groups.count
        let group = BookGroup(name: name, order: sortOrder)
        groups.append(group)
        database.enqueueWrite { db in
            do {
                try db.upsertBookGroup(group, sortOrder: sortOrder)
            } catch {
                Logger.error(error, context: "新增分组", module: .bookService)
            }
        }
        return true
    }

    func deleteGroup(name: String) {
        groups.removeAll { $0.name == name }
        for i in bookshelf.indices where bookshelf[i].group == name {
            bookshelf[i].group = nil
        }
        database.enqueueWrite { db in
            do {
                try db.deleteBookGroup(name: name)
            } catch {
                Logger.error(error, context: "删除分组", module: .bookService)
            }
        }
    }

    func setBookGroup(bookId: String, groupName: String?) {
        guard let index = bookshelf.firstIndex(where: { $0.id == bookId }) else { return }
        bookshelf[index].group = groupName
        database.enqueueWrite { db in
            do {
                try db.updateBookGroup(bookId: bookId, groupName: groupName)
            } catch {
                Logger.error(error, context: "更新书籍分组", module: .bookService)
            }
        }
    }

    // MARK: - 换源

    func findBookInBookshelf(bookname: String, author: String?) -> Book? {
        bookshelf.first { book in
            let nameMatch = book.bookname.lowercased() == bookname.lowercased()
            let authorMatch: Bool
            if let author, !author.isEmpty, let bookAuthor = book.author, !bookAuthor.isEmpty {
                authorMatch = bookAuthor.lowercased() == author.lowercased()
            } else {
                authorMatch = true
            }
            return nameMatch && authorMatch
        }
    }

    @discardableResult
    func changeBookSource(oldBook: Book, newBook: Book) -> Book? {
        var updatedBook = newBook
        updatedBook.bookId = oldBook.bookId
        updatedBook.durChapterIndex = oldBook.durChapterIndex
        updatedBook.durChapterPos = oldBook.durChapterPos
        updatedBook.durChapterTitle = oldBook.durChapterTitle
        updatedBook.webViewScrollProgress = oldBook.webViewScrollProgress
        updatedBook.group = oldBook.group
        updatedBook.isPinned = oldBook.isPinned
        updatedBook.lastReadTime = oldBook.lastReadTime

        if let oldCustom = oldBook.customCoverUrl, !oldCustom.isEmpty {
            updatedBook.customCoverUrl = oldCustom
        } else if let oldCover = oldBook.coverUrl, !oldCover.isEmpty, (newBook.coverUrl?.isEmpty ?? true) {
            updatedBook.customCoverUrl = oldCover
        }

        if let shelfBook = bookshelf.first(where: { $0.originKey == oldBook.originKey }) {
            updatedBook.bookId = shelfBook.bookId
            updatedBook.isPinned = shelfBook.isPinned
            updatedBook.lastReadTime = shelfBook.lastReadTime ?? oldBook.lastReadTime
            updatedBook.normalizeBookIdIfNeeded()
            bookshelf.removeAll { $0.id == shelfBook.id }
            bookshelf.insert(updatedBook, at: 0)
            let snapshot = bookshelf
            database.enqueueWrite { db in
                do {
                    try db.replaceAllBooks(snapshot)
                } catch {
                    Logger.error(error, context: "换源保存", module: .bookService)
                }
            }
            LegadoHostEntityStore.updateBooks(bookshelf)
        }
        return updatedBook
    }
}
