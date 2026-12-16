import SwiftUI
import Combine

/// 漫画阅读器 ViewModel
///
/// 职责：加载章节列表 → 获取章节内容 → 提取图片 URL → 管理阅读状态
/// 复用现有 BookService / SourceService / ChapterCacheService，不涉及文字分页、TTS、段评。
@MainActor
class MangaReaderViewModel: ObservableObject {
    private var childObservations: Set<AnyCancellable> = []


    // MARK: - Services

    let bookService: BookService
    let sourceService: SourceService
    let chapterCache: ChapterCacheService
    let imageCache: MangaImageCacheService

    // MARK: - Book & Chapter

    @Published var book: Book
    @Published var chapters: [Chapter] = []
    @Published var currentChapterIndex: Int = 0
    @Published var currentPageIndex: Int = 0

    /// 各章节的图片页列表（key = chapterIndex）
    @Published var chapterPages: [Int: [MangaPage]] = [:]

    // MARK: - 阅读模式

    @Published var readingMode: MangaReadingMode {
        didSet { ReadingSettings.shared.mangaReadingMode = readingMode }
    }

    // MARK: - Loading State

    @Published var loadingMessage: String? = "正在加载…"
    @Published var loadError: String?
    @Published var isBookInBookshelf = false
    @Published var changeSourceCache = ChangeSourceCache()

    var isPreloading = false
    var preloadTask: Task<Void, Never>?
    private var currentImagePreloadTask: Task<Void, Never>?
    private var webtoonAppendTask: Task<Void, Never>?
    private var jumpTask: Task<Void, Never>?
    private(set) var sessionGeneration: UInt64 = 0

    // MARK: - Computed

    var currentChapterPageList: [MangaPage] {
        chapterPages[currentChapterIndex] ?? []
    }

    var totalPagesInChapter: Int {
        currentChapterPageList.count
    }

    var currentBookSource: BookSource? {
        guard let sourceUrl = book.bookSourceUrl else { return nil }
        return sourceService.getSource(byUrl: sourceUrl)
    }

    // MARK: - Init

    init(
        book: Book,
        bookService: BookService = .shared,
        sourceService: SourceService = .shared,
        chapterCache: ChapterCacheService = .shared,
        imageCache: MangaImageCacheService = .shared
    ) {
        self.book = book
        self.bookService = bookService
        self.sourceService = sourceService
        self.chapterCache = chapterCache
        self.imageCache = imageCache
        self.readingMode = ReadingSettings.shared.mangaReadingMode

        childObservations = forwardObservableChanges(
            from: [bookService.objectWillChange, sourceService.objectWillChange, chapterCache.objectWillChange, changeSourceCache.objectWillChange, ReadingSettings.shared.objectWillChange],
            to: objectWillChange
        )
    }

    // MARK: - Lifecycle

    func onAppear() {
        isBookInBookshelf = bookService.bookshelf.contains {
            $0.matchesBookshelfIdentity(as: book)
        }
    }

    func initialLoad() async {
        // 从书架获取最新数据
        if let latestBook = bookService.bookshelf.first(where: { $0.matchesBookshelfIdentity(as: book) })
            ?? bookService.bookshelf.first(where: { $0.isSameContent(as: book) && $0.matchesSourceScope(as: book) }) {
            book = latestBook
        }

        await loadBook()
    }

    // MARK: - 加载书籍

    func loadBook() async {
        loadingMessage = "正在加载…"
        loadError = nil

        chapterCache.updateBookMapping(bookUrl: book.chapterCacheKey)

        var chapterList: [Chapter]?

        if let sourceUrl = book.bookSourceUrl {
            if let source = sourceService.getSource(byUrl: sourceUrl),
               book.tocUrl?.isEmpty != false,
               !bookService.hasCompletedBookInfo(for: book) {
                if let updated = await sourceService.getBookInfo(source: source, book: book) {
                    book = updated
                    bookService.markBookInfoCompleted(for: updated)
                }
            }
            chapterList = await bookService.getChapterList(for: book)
        } else {
            chapterList = await chapterCache.getChapterList(bookUrl: book.chapterCacheKey)
        }

        guard !Task.isCancelled else { return }

        guard let chapterList, !chapterList.isEmpty else {
            loadError = "未能获取章节列表，此配置可能不可用"
            loadingMessage = nil
            return
        }

        chapters = chapterList

        // 恢复进度
        if let savedIndex = book.durChapterIndex {
            currentChapterIndex = min(savedIndex, chapterList.count - 1)
        }
        if let savedPage = book.durChapterPos {
            currentPageIndex = Int(savedPage)
        }

        await loadChapterImages(currentChapterIndex)

        guard !Task.isCancelled else { return }

        // 校正页码
        if currentPageIndex >= totalPagesInChapter {
            currentPageIndex = max(0, totalPagesInChapter - 1)
        }

        loadingMessage = nil
        preloadAdjacentChapters()

        // 条漫模式：构建连续页面列表
        if readingMode == .webtoon {
            buildWebtoonPages(from: currentChapterIndex)
        }
    }

    // MARK: - 加载章节图片

    func loadChapterImages(_ chapterIndex: Int) async {
        guard chapterIndex >= 0, chapterIndex < chapters.count else { return }
        if chapterPages[chapterIndex] != nil { return }

        let myGeneration = sessionGeneration
        let capturedBook = book
        let capturedCacheKey = capturedBook.chapterCacheKey
        let chapter = chapters[chapterIndex]
        let imageRequestContext = MangaImageRequestContext(source: currentBookSource, book: capturedBook, chapter: chapter)

        // 优先从磁盘缓存加载
        if let cachedContent = await chapterCache.getChapterContent(
            bookUrl: capturedCacheKey,
            chapterIndex: chapterIndex
        ) {
            guard !Task.isCancelled, sessionGeneration == myGeneration, book.chapterCacheKey == capturedCacheKey else { return }
            let imageData = LegadoImgTagParser.extractMangaImageUrls(cachedContent, allowBareUrlLines: true)
            if !imageData.isEmpty {
                let pages = imageData.enumerated().map { (i, imageURL) in
                    return MangaPage(
                        chapterIndex: chapterIndex,
                        pageIndex: i,
                        imageURL: imageURL,
                        imageRequestContext: imageRequestContext,
                        chapterTitle: chapter.name
                    )
                }
                chapterPages[chapterIndex] = pages
                return
            }
        }

        guard !Task.isCancelled, sessionGeneration == myGeneration, book.chapterCacheKey == capturedCacheKey else { return }

        // 缓存未命中，从网络获取章节内容
        guard let result = await bookService.getChapterContent(
            for: capturedBook,
            index: chapter.index,
            useReplaceRule: false,
            type: currentBookSource?.bookSourceType ?? 2,
            rawImageMode: true,
            knownChapters: chapters
        ) else {
            if sessionGeneration == myGeneration, chapterIndex == currentChapterIndex {
                loadError = "章节加载失败"
            }
            return
        }

        // 切源/取消守卫：绝不把旧源正文写入新源内存或磁盘缓存键，杜绝换源缓存投毒。
        guard !Task.isCancelled, sessionGeneration == myGeneration, book.chapterCacheKey == capturedCacheKey else { return }

        // 优先直接使用 JVM 返回的 mangaUrls，避免二次回查
        let imageData: [String] = {
            if let direct = result.mangaUrls, !direct.isEmpty { return direct }
            return LegadoImgTagParser.extractMangaImageUrls(result.content, allowBareUrlLines: true)
        }()

        guard !imageData.isEmpty else {
            if chapterIndex == currentChapterIndex {
                loadError = "未能解析到图片"
            }
            return
        }

        // 构建 MangaPage 列表
        let pages = imageData.enumerated().map { (i, imageURL) in
            return MangaPage(
                chapterIndex: chapterIndex,
                pageIndex: i,
                imageURL: imageURL,
                imageRequestContext: imageRequestContext,
                chapterTitle: chapter.name
            )
        }

        chapterPages[chapterIndex] = pages

        // 缓存原始内容到捕获的源缓存键（而非 live `book.chapterCacheKey`）
        chapterCache.saveChapterContent(
            bookUrl: capturedCacheKey,
            chapterIndex: chapterIndex,
            content: result.content
        )
    }

    // MARK: - 章节导航

    func requestJumpToChapter(_ index: Int) {
        jumpTask?.cancel()
        jumpTask = Task { [weak self] in
            await self?.jumpToChapter(index)
        }
    }

    func switchSource(to newBook: Book) {
        cancelAllTasks()
        sessionGeneration &+= 1
        book = newBook
        chapterPages.removeAll()
        webtoonPages.removeAll()
        isLoadingNextForWebtoon = false
        jumpTask = Task { [weak self] in
            await self?.loadBook()
        }
    }

    func jumpToChapter(_ index: Int) async {
        guard index >= 0, index < chapters.count else { return }
        let myGeneration = sessionGeneration
        preloadTask?.cancel()
        webtoonAppendTask?.cancel()
        webtoonAppendTask = nil
        isLoadingNextForWebtoon = false
        loadingMessage = "正在加载…"
        currentChapterIndex = index
        currentPageIndex = 0

        await loadChapterImages(index)
        guard !Task.isCancelled, sessionGeneration == myGeneration, currentChapterIndex == index else { return }
        loadingMessage = nil
        preloadAdjacentChapters()

        // 条漫模式：重建连续列表
        if readingMode == .webtoon {
            buildWebtoonPages(from: index, initialPageIndex: 0)
        }
    }

    func goNextChapter() async {
        let next = currentChapterIndex + 1
        guard next < chapters.count else { return }
        await jumpToChapter(next)
    }

    func goPreviousChapter() async {
        let prev = currentChapterIndex - 1
        guard prev >= 0 else { return }
        await jumpToChapter(prev)
    }

    // MARK: - 预加载

    func preloadAdjacentChapters() {
        preloadTask?.cancel()
        preloadTask = Task {
            let indices = [currentChapterIndex + 1, currentChapterIndex - 1]
            for idx in indices {
                guard !Task.isCancelled else { return }
                guard idx >= 0, idx < chapters.count else { continue }
                await loadChapterImages(idx)

                // 预加载图片到磁盘缓存
                if let pages = chapterPages[idx] {
                    await imageCache.preloadImages(pages: Array(pages.prefix(3)))
                }
            }
        }
    }

    /// 预加载当前章节指定范围的图片
    func preloadCurrentChapterImages(around pageIndex: Int) {
        let pages = currentChapterPageList
        guard !pages.isEmpty else { return }
        let start = max(0, pageIndex - 1)
        let end = min(pages.count - 1, pageIndex + 3)
        guard start <= end else { return }
        let slice = (start...end).map { pages[$0] }
        currentImagePreloadTask?.cancel()
        currentImagePreloadTask = Task { [imageCache] in
            guard !Task.isCancelled else { return }
            await imageCache.preloadImages(pages: slice)
        }
    }

    // MARK: - 进度保存

    // MARK: - 条漫无缝翻页

    /// 条漫模式连续页面列表（跨章节拼接）
    @Published var webtoonPages: [MangaPage] = []

    /// 防止并发重复加载下一章
    private var isLoadingNextForWebtoon = false

    /// 初始化条漫连续列表（切换模式或跳转章节时调用）
    func buildWebtoonPages(from chapterIndex: Int, initialPageIndex: Int? = nil) {
        webtoonPages = chapterPages[chapterIndex] ?? []
        currentChapterIndex = chapterIndex
        let targetPageIndex = initialPageIndex ?? currentPageIndex
        currentPageIndex = min(max(targetPageIndex, 0), max(0, webtoonPages.count - 1))
        // 不在此处预加载下一章，由滚动驱动的 saveWebtoonProgress 触发
        // 避免初始布局期对尚未稳定的 collection view 做 batch update
    }

    /// 加载下一章并直接追加到 webtoonPages，实现无缝拼接
    func loadAndAppendNextForWebtoon() {
        guard !isLoadingNextForWebtoon else {
            Logger.warning("[webtoon] loadNext skip (already loading)", module: .reader)
            return
        }
        let lastChapterIndex = webtoonPages.last?.chapterIndex ?? currentChapterIndex
        let next = lastChapterIndex + 1
        guard next < chapters.count else { return }
        let myGeneration = sessionGeneration
        Logger.warning("[webtoon] loadNext start ch=\(next) lastCh=\(lastChapterIndex)", module: .reader)
        isLoadingNextForWebtoon = true
        webtoonAppendTask?.cancel()
        webtoonAppendTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.sessionGeneration == myGeneration {
                    self.isLoadingNextForWebtoon = false
                    self.webtoonAppendTask = nil
                }
            }
            let t0 = CFAbsoluteTimeGetCurrent()
            await self.loadChapterImages(next)
            guard !Task.isCancelled, self.sessionGeneration == myGeneration else { return }
            let t1 = CFAbsoluteTimeGetCurrent()
            guard let newPages = self.chapterPages[next], !newPages.isEmpty else {
                Logger.warning("[webtoon] loadNext fail ch=\(next) elapsed=\((CFAbsoluteTimeGetCurrent()-t0)*1000)ms", module: .reader)
                return
            }
            let currentLastChapter = self.webtoonPages.last?.chapterIndex ?? self.currentChapterIndex
            guard next == currentLastChapter + 1 else {
                Logger.warning("[webtoon] loadNext stale ch=\(next) curLast=\(currentLastChapter)", module: .reader)
                return
            }
            Logger.warning("[webtoon] loadNext done ch=\(next) pages=\(newPages.count) fetch=\((t1-t0)*1000)ms tot=\(self.webtoonPages.count+newPages.count)", module: .reader)
            self.webtoonPages.append(contentsOf: newPages)
        }
    }

    /// 条漫模式下根据连续列表索引保存进度
    func saveWebtoonProgress(at combinedIndex: Int) {
        guard combinedIndex >= 0, combinedIndex < webtoonPages.count else { return }
        let page = webtoonPages[combinedIndex]
        currentChapterIndex = page.chapterIndex
        currentPageIndex = page.pageIndex
        if combinedIndex >= webtoonPages.count - 5 {
            loadAndAppendNextForWebtoon()
        }
    }

    /// 将当前章节+页数映射到条漫连续列表索引
    func webtoonIndexForCurrentPosition() -> Int? {
        webtoonPages.firstIndex { $0.chapterIndex == currentChapterIndex && $0.pageIndex == currentPageIndex }
    }

    func saveProgress() {
        book.durChapterIndex = currentChapterIndex
        book.durChapterPos = Double(currentPageIndex)
        book.durChapterTitle = chapters[safe: currentChapterIndex]?.name
        bookService.updateBook(book)
    }

    // MARK: - 书架

    func shouldPromptAddToBookshelf() -> Bool {
        if loadError != nil { return false }
        return !bookService.bookshelf.contains { $0.matchesBookshelfIdentity(as: book) }
    }

    func addBookToBookshelf() {
        _ = bookService.addBook(book)
    }

    // MARK: - 刷新

    func refreshCurrentChapter() async {
        guard loadingMessage == nil else { return }
        loadingMessage = "正在刷新…"

        // 清除当前章节缓存（内存 + 磁盘），强制重新加载
        chapterPages[currentChapterIndex] = nil
        await chapterCache.removeChapterContent(bookUrl: book.chapterCacheKey, chapterIndex: currentChapterIndex)

        await loadChapterImages(currentChapterIndex)

        if currentPageIndex >= totalPagesInChapter {
            currentPageIndex = max(0, totalPagesInChapter - 1)
        }

        loadingMessage = nil

        // 条漫模式重建连续列表
        if readingMode == .webtoon {
            buildWebtoonPages(from: currentChapterIndex)
        }
    }

    func refreshChapterList() async {
        guard loadingMessage == nil else { return }
        guard let sourceUrl = book.bookSourceUrl else { return }
        loadingMessage = "正在刷新目录…"

        // 清除所有缓存
        chapterPages.removeAll()

        _ = sourceUrl
        let chapterList = await bookService.getChapterList(for: book, needRefresh: true)

        guard !Task.isCancelled else { return }

        guard let chapterList, !chapterList.isEmpty else {
            loadingMessage = nil
            return
        }

        chapters = chapterList

        // 校正当前章节索引
        if currentChapterIndex >= chapters.count {
            currentChapterIndex = max(0, chapters.count - 1)
        }

        await loadChapterImages(currentChapterIndex)

        if currentPageIndex >= totalPagesInChapter {
            currentPageIndex = max(0, totalPagesInChapter - 1)
        }

        loadingMessage = nil
        preloadAdjacentChapters()

        // 条漫模式重建连续列表
        if readingMode == .webtoon {
            buildWebtoonPages(from: currentChapterIndex)
        }
    }

    // MARK: - Cleanup

    func cancelAllTasks() {
        sessionGeneration &+= 1
        preloadTask?.cancel()
        preloadTask = nil
        currentImagePreloadTask?.cancel()
        currentImagePreloadTask = nil
        webtoonAppendTask?.cancel()
        webtoonAppendTask = nil
        jumpTask?.cancel()
        jumpTask = nil
        isLoadingNextForWebtoon = false
    }
}
