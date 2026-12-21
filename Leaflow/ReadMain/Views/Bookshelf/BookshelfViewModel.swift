import SwiftUI
import Combine

/// 书架页 ViewModel
///
/// 封装导入流程和书籍增删逻辑，从 BookshelfView 中提取出来保持 MVVM 一致性。
/// 纯 UI 状态（isEditing / selectedGroup 等）仍留在 View 层。
@MainActor
final class BookshelfViewModel: ObservableObject {
    private var childObservations: Set<AnyCancellable> = []
    private var postMutationRefreshObservations: Set<AnyCancellable> = []

    private enum CachedItemIdentity: Hashable {
        case network(String)
        case local(String)
    }

    // MARK: - Services (构造器注入)
    // 使用具体类型以订阅服务的 ObservableObject 变更通知。
    let bookService: BookService
    let localBookService: LocalBookService
    
    // MARK: - 导入状态
    
    @Published var isImporting = false
    @Published var importTotal = 0
    @Published var importFinished = 0
    @Published var importSuccessCount = 0
    @Published var importFailedCount = 0
    @Published var showImportSummary = false
    @Published var importSummaryText = ""
    
    // MARK: - 刷新状态
    
    @Published var isRefreshing = false
    @Published var refreshProgress: Int = 0
    @Published var refreshTotal: Int = 0
    /// Explicit post-mutation redraw token for legacy SwiftUI observation.
    @Published private(set) var shelfRevision: Int = 0
    
    /// 上次刷新时间戳（URL → Date），避免短时间内重复刷新
    private var lastRefreshTimes: [String: Date] = [:]
    /// 刷新去重间隔（5分钟内不重复刷新同一本书）
    private static let refreshDebounceInterval: TimeInterval = 300
    
    // MARK: - Init
    
    @MainActor
    init(
        bookService: BookService = .shared,
        localBookService: LocalBookService = .shared
    ) {
        self.bookService = bookService
        self.localBookService = localBookService

        childObservations = forwardObservableChanges(
            from: [bookService.objectWillChange, localBookService.objectWillChange],
            to: objectWillChange
        )

        // ObservableObject / @Published invalidation is sent from willSet. On
        // iOS 15 SwiftUI can evaluate this view before the service's array has
        // been replaced, cache the empty ordering, and receive no later event.
        // Re-invalidate after the mutation has landed, then publish a second
        // coalescible update so the bookshelf materializes the committed item.
        postMutationRefreshObservations.insert(
            bookService.$bookshelf.dropFirst().sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    await Task.yield()
                    guard let self else { return }
                    self.invalidateCache()
                    self.shelfRevision &+= 1
                    if ProcessInfo.processInfo.environment["LEAFLOW_UI_DIAGNOSTICS"] == "1" {
                        NSLog("LeaflowUIFlow bookshelf post-mutation refresh networkCount=%d", self.bookService.bookshelf.count)
                    }
                }
            }
        )
        postMutationRefreshObservations.insert(
            localBookService.$localBooks.dropFirst().sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    await Task.yield()
                    guard let self else { return }
                    self.invalidateCache()
                    self.shelfRevision &+= 1
                    if ProcessInfo.processInfo.environment["LEAFLOW_UI_DIAGNOSTICS"] == "1" {
                        NSLog("LeaflowUIFlow bookshelf post-mutation refresh localCount=%d", self.localBookService.localBooks.count)
                    }
                }
            }
        )
    }
    
    // MARK: - 导入本地书籍
    
    /// 处理文件选择器的导入结果
    @MainActor
    func handleImport(_ result: Result<[CopiedImportFile], Error>) {
        switch result {
        case .success(let urls):
            guard !urls.isEmpty, !isImporting else { return }
            importTotal = urls.count
            importFinished = 0
            importSuccessCount = 0
            importFailedCount = 0
            isImporting = true
            
            Task {
                await withTaskGroup(of: Bool.self) { group in
                    let maxConcurrent = 2
                    var nextIndex = 0
                    while nextIndex < min(maxConcurrent, urls.count) {
                        let file = urls[nextIndex]
                        nextIndex += 1
                        group.addTask { [localBookService] in
                            defer { withExtendedLifetime(file) {} }
                            return await localBookService.importBook(from: file.url) != nil
                        }
                    }
                    
                    for await isSuccess in group {
                        importFinished += 1
                        if isSuccess {
                            importSuccessCount += 1
                        } else {
                            importFailedCount += 1
                        }
                        if nextIndex < urls.count {
                            let file = urls[nextIndex]
                            nextIndex += 1
                            group.addTask { [localBookService] in
                                defer { withExtendedLifetime(file) {} }
                                return await localBookService.importBook(from: file.url) != nil
                            }
                        }
                    }
                }
                
                isImporting = false
                importSummaryText = "成功导入 \(importSuccessCount) 本，失败 \(importFailedCount) 本。"
                showImportSummary = true
            }
        case .failure(let error):
            Logger.warning("导入失败: \(error)")
        }
    }
    
    // MARK: - 书籍操作
    
    /// 删除单本网络书籍
    @MainActor
    func deleteBook(_ book: Book) {
        _ = bookService.deleteBooks([book.id])
    }
    
    /// 批量删除选中的书籍
    /// - Returns: 是否有删除操作
    @discardableResult
    @MainActor
    func deleteSelectedBooks(selection: Set<String>, items: [BookshelfItem]) -> Bool {
        guard !selection.isEmpty else { return false }
        
        var networkBooks: [Book] = []
        for item in items {
            guard selection.contains(item.id) else { continue }
            switch item {
            case .network(let book):
                networkBooks.append(book)
            case .local(let book):
                localBookService.deleteBook(book)
            }
        }
        if !networkBooks.isEmpty {
            _ = bookService.deleteBooks(networkBooks.map(\.id))
        }
        return true
    }
    
    // MARK: - 缓存书架项（避免每帧重排）
    
    /// 缓存 key（分组名）与缓存的排序结果
    private var cachedGroup: String = ""
    private var cachedOrder: [CachedItemIdentity] = []
    /// 数据快照指纹，用于检测数据变化
    private var cachedFingerprint: Int = 0
    
    /// 获取书架项的置顶标识符
    @MainActor
    func pinnedIdentifier(for item: BookshelfItem) -> String {
        switch item {
        case .network(let book): return book.id
        case .local(let book): return book.id
        }
    }
    
    /// 稳定排序比较：置顶优先 → 阅读时间降序 → 书名升序 → id 兜底
    @MainActor
    private func stableCompare(_ a: BookshelfItem, _ b: BookshelfItem) -> Bool {
        let aPinned = isPinned(for: a)
        let bPinned = isPinned(for: b)
        if aPinned != bPinned { return aPinned }
        let aTime = lastReadTime(for: a)
        let bTime = lastReadTime(for: b)
        if aTime != bTime { return aTime > bTime }
        // 时间相同时按书名排序，保证稳定性
        let aName = sortName(for: a)
        let bName = sortName(for: b)
        if aName != bName { return aName < bName }
        return a.id < b.id
    }

    @MainActor
    private func isPinned(for item: BookshelfItem) -> Bool {
        switch item {
        case .network(let book): return book.isPinned
        case .local(let book): return book.isPinned
        }
    }
    
    /// 获取用于排序兜底的显示名称
    @MainActor
    private func sortName(for item: BookshelfItem) -> String {
        switch item {
        case .network(let book): return book.bookname
        case .local(let book): return book.title
        }
    }
    
    /// 混合书架项（网络书籍 + 本地书籍，置顶优先，再按最近阅读排序）
    /// 内部缓存排序结果，仅在数据或分组实际变化时重算
    @MainActor
    func allBookshelfItems(for group: String) -> [BookshelfItem] {
        let fingerprint = computeFingerprint(for: group)
        if group == cachedGroup && fingerprint == cachedFingerprint {
            return materializeCachedItems()
        }
        let result = buildSortedItems(for: group)
        cachedGroup = group
        cachedOrder = result.map(itemIdentity(for:))
        cachedFingerprint = fingerprint
        return result
    }

    @MainActor
    private func buildSortedItems(for group: String) -> [BookshelfItem] {
        
        // 过滤无效书籍，避免空白占位
        let validBooks = bookService.bookshelf.filter {
            !$0.bookUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            !$0.bookname.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        
        let result: [BookshelfItem]
        switch group {
        case "全部":
            let networkItems = validBooks.map { BookshelfItem.network($0) }
            let localItems = localBookService.localBooks.map { BookshelfItem.local($0) }
            let allItems = networkItems + localItems
            result = allItems.sorted { stableCompare($0, $1) }
        case "本地":
            result = localBookService.localBooks.map { .local($0) }
        default:
            let networkItems = validBooks.filter { $0.group == group }.map { BookshelfItem.network($0) }
            let localItems = localBookService.localBooks.filter { $0.group == group }.map { BookshelfItem.local($0) }
            let allItems = networkItems + localItems
            result = allItems.sorted { stableCompare($0, $1) }
        }

        return result
    }

    @MainActor
    private func materializeCachedItems() -> [BookshelfItem] {
        let networkBooks = Dictionary(bookService.bookshelf.map { ($0.id, $0) }, uniquingKeysWith: { _, rhs in rhs })
        let localBooks = Dictionary(localBookService.localBooks.map { ($0.id, $0) }, uniquingKeysWith: { _, rhs in rhs })

        let items = cachedOrder.compactMap { identity -> BookshelfItem? in
            switch identity {
            case .network(let id):
                guard let book = networkBooks[id],
                      !book.bookUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      !book.bookname.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    return nil
                }
                return .network(book)
            case .local(let id):
                guard let book = localBooks[id] else { return nil }
                return .local(book)
            }
        }

        guard items.count == cachedOrder.count else {
            let rebuiltItems = buildSortedItems(for: cachedGroup)
            cachedOrder = rebuiltItems.map(itemIdentity(for:))
            cachedFingerprint = computeFingerprint(for: cachedGroup)
            return rebuiltItems
        }

        return items
    }

    @MainActor
    private func itemIdentity(for item: BookshelfItem) -> CachedItemIdentity {
        switch item {
        case .network(let book):
            return .network(book.id)
        case .local(let book):
            return .local(book.id)
        }
    }
    
    /// 计算数据指纹：仅包含影响排序和过滤的字段
    /// 注意: durChapterIndex/variable 不影响排序，不参与指纹计算，避免阅读中频繁缓存失效
    @MainActor
    private func computeFingerprint(for group: String) -> Int {
        var hasher = Hasher()
        hasher.combine(group)
        hasher.combine(bookService.bookshelf.count)
        hasher.combine(localBookService.localBooks.count)
        hasher.combine(bookService.readTimesVersion)
        hasher.combine(bookService.pinnedBooksVersion)
        hasher.combine(localBookService.pinnedBooksVersion)
        for book in bookService.bookshelf {
            hasher.combine(book.id)
            hasher.combine(book.bookname)
            hasher.combine(book.group)
            hasher.combine(book.isPinned)
        }
        for book in localBookService.localBooks {
            hasher.combine(book.id)
            hasher.combine(book.lastReadTime)
            hasher.combine(book.title)
            hasher.combine(book.author)
            hasher.combine(book.group)
            hasher.combine(book.isPinned)
        }
        return hasher.finalize()
    }
    
    /// 强制失效缓存（下拉刷新后调用）
    @MainActor
    func invalidateCache() {
        cachedOrder = []
        cachedFingerprint = 0
    }
    
    /// 获取书架项的最后阅读时间（用于排序）
    @MainActor
    func lastReadTime(for item: BookshelfItem) -> Date {
        switch item {
        case .network(let book):
            return bookService.lastReadTime(for: book.id)
        case .local(let book):
            return book.lastReadTime ?? book.addedDate
        }
    }
    
    // MARK: - 下拉刷新
    
    /// 刷新结果
    struct RefreshResult {
        let total: Int
        let failed: Int
        let skipped: Int
    }
    
    /// 批量刷新当前分组书籍的章节列表
    @MainActor
    func refreshAllChapters(for group: String) async -> RefreshResult? {
        guard !isRefreshing else { return nil }
        let items = allBookshelfItems(for: group)
        let booksToRefresh = items.compactMap { item -> Book? in
            if case .network(let book) = item { return book }
            return nil
        }.filter { $0.bookSourceUrl != nil && $0.getVariable("skipUpdate") != "true" }
        
        guard !booksToRefresh.isEmpty else { return nil }
        
        let now = Date()
        // 跳过最近已刷新的书
        let (needRefresh, skipped) = booksToRefresh.reduce(into: ([Book](), [Book]())) { result, book in
            if let lastTime = lastRefreshTimes[book.bookUrl],
               now.timeIntervalSince(lastTime) < Self.refreshDebounceInterval {
                result.1.append(book)
            } else {
                result.0.append(book)
            }
        }
        
        guard !needRefresh.isEmpty else {
            return RefreshResult(total: booksToRefresh.count, failed: 0, skipped: skipped.count)
        }
        
        isRefreshing = true
        refreshTotal = needRefresh.count
        refreshProgress = 0
        
        let counter = RefreshCounter()
        let bookServiceRef = bookService

        defer {
            bookServiceRef.clearChapterListMemoryCache(reason: "bookshelf-refresh")
            PlatformHTTP.clearBatchRefreshCaches()
        }
        
        // 并发限制为5，避免网络拥塞
        let maxConcurrency = 5
        await withTaskGroup(of: (Bool, String?).self) { taskGroup in
            var running = 0
            for book in needRefresh {
                if Task.isCancelled {
                    taskGroup.cancelAll()
                    break
                }
                if running >= maxConcurrency {
                    if let (failed, refreshedUrl) = await taskGroup.next() {
                        refreshProgress += 1
                        if failed { await counter.incrementFailed() }
                        if let url = refreshedUrl { await counter.markRefreshed(bookUrl: url) }
                    }
                    running -= 1
                }
                taskGroup.addTask {
                    let result = await bookServiceRef.getChapterList(
                        bookSourceUrl: book.bookSourceUrl!,
                        bookUrl: book.bookUrl,
                        bookName: book.bookname,
                        needRefresh: true
                    )
                    let failed = result == nil || result?.isEmpty == true
                    return (failed, failed ? nil : book.bookUrl)
                }
                running += 1
            }
            // 收集剩余任务
            for await (failed, refreshedUrl) in taskGroup {
                refreshProgress += 1
                if failed { await counter.incrementFailed() }
                if let url = refreshedUrl { await counter.markRefreshed(bookUrl: url) }
            }
        }
        
        // 更新刷新时间戳
        let refreshedUrls = await counter.refreshedUrls
        for url in refreshedUrls {
            lastRefreshTimes[url] = now
        }
        
        let failed = await counter.failedCount
        refreshProgress = needRefresh.count
        isRefreshing = false
        
        // 失效缓存，触发视图重建
        invalidateCache()
        
        return RefreshResult(total: needRefresh.count, failed: failed, skipped: skipped.count)
    }
}

private actor RefreshCounter {
    var failedCount = 0
    var refreshedUrls: [String] = []
    
    func incrementFailed() { failedCount += 1 }
    func markRefreshed(bookUrl: String) { refreshedUrls.append(bookUrl) }
}
