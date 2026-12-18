import SwiftUI
import Combine
import AVFoundation

func shouldConsumeInitialReaderRepaginationRequest(
    needsRepagination: Bool,
    pages: [PageData]
) -> Bool {
    guard needsRepagination else { return false }
    return !pages.contains { page in
        !page.isLoadingPlaceholder && !page.isErrorPlaceholder
    }
}

/// 章节内容状态（替代之前的字符串前缀约定，提供类型安全的状态区分）
enum ChapterLoadState {
    /// 正在加载中
    case loading(title: String)
    /// 加载成功，包含实际文本
    case loaded(text: String, comments: [ParagraphComment]?)
    /// 加载失败，包含错误提示文本
    case failed(displayText: String)
    
    /// 获取已加载的文本内容（仅 .loaded 返回非 nil）
    var loadedText: String? {
        if case .loaded(let text, _) = self { return text }
        return nil
    }

    var loadedComments: [ParagraphComment]? {
        if case .loaded(_, let comments) = self { return comments }
        return nil
    }
    
    var isLoading: Bool {
        if case .loading = self { return true }
        return false
    }
    
    var isLoaded: Bool {
        if case .loaded = self { return true }
        return false
    }
    
    var isError: Bool {
        if case .failed = self { return true }
        return false
    }
    
    /// 是否为已加载且内容非空
    var isLoadedNonEmpty: Bool {
        if case .loaded(let text, _) = self, !text.isEmpty { return true }
        return false
    }
}

private enum LoadingIndicatorOwner: Equatable {
    case operation(canCancel: Bool)
    case chapter(Int)
}

/// ReaderView 的 ViewModel
///
/// 方法按职责拆分到扩展文件中：
/// - `ReaderViewModel+Loading.swift`    — 数据加载与预加载
/// - `ReaderViewModel+Pagination.swift` — 分页与页面构建
/// - `ReaderViewModel+Navigation.swift` — 章节导航与换源
/// - `ReaderViewModel+Speech.swift`     — 语音朗读控制
@MainActor
class ReaderViewModel: ObservableObject {
    private var childObservations: Set<AnyCancellable> = []

    
    // MARK: - Services (构造器注入，默认使用 shared 单例)
    // 使用具体类型以订阅服务的 ObservableObject 变更通知。
    // 测试时通过子类覆写注入 Mock（见 ServiceProtocols.swift 说明）。
    
    let bookService: BookService
    let sourceService: SourceService
    let settings: ReadingSettings
    let replaceService: ReplaceRuleService
    let chapterCache: ChapterCacheService
    let readAloudCoordinator: ReadAloudCoordinator
    
    // MARK: - Book & Chapter State
    
    @Published var book: Book
    @Published var chapterReaderAccessURLs: [Int: String] = [:]
    private var cachedDisplayTitles: [Int: (rulesVersion: Int, title: String)] = [:]
    @Published var chapters: [Chapter] = [] {
        didSet {
            chapterReaderAccessURLs.removeAll()
            cachedDisplayTitles.removeAll()
        }
    }
    var chapterCacheKey: String { book.chapterCacheKey }

    /// 非阻塞读取已缓存的替换后章节标题（未命中时回退原始标题，严禁在主线程同步穿 JNI）
    func cachedOrRawDisplayTitle(for chapterIndex: Int) -> String {
        let rawTitle = chapters[safe: chapterIndex]?.name ?? "章节"
        guard book.isReplaceRuleEnabled else { return rawTitle }
        if let entry = cachedDisplayTitles[chapterIndex], entry.rulesVersion == replaceService.rulesVersion {
            return entry.title
        }
        return rawTitle
    }

    /// 异步解析并缓存替换后章节标题（所有 JVM 正则替换在后台线程执行）
    func resolveDisplayTitleAsync(for chapterIndex: Int) async -> String {
        let rawTitle = chapters[safe: chapterIndex]?.name ?? "章节"
        guard book.isReplaceRuleEnabled else { return rawTitle }
        let version = replaceService.rulesVersion
        if let entry = cachedDisplayTitles[chapterIndex], entry.rulesVersion == version {
            return entry.title
        }
        let resolved = await replaceService.applyRulesAsync(
            to: rawTitle,
            bookName: book.bookname,
            origin: book.bookSourceUrl,
            isTitle: true
        )
        if replaceService.rulesVersion == version {
            cachedDisplayTitles[chapterIndex] = (version, resolved)
        }
        return resolved
    }

    // MARK: - Chapter/Page State Store
    //
    // 所有与「章节加载 / 分页 / 当前页 / 渲染输出」相关的状态都归属于 store。
    // ReaderViewModel 通过计算属性代理 (下方) 向外保持旧 API 不变，
    // 但代码应尽量通过 store 的原子方法写入，以保证状态一致性。
    let chapterStore: ChapterStateStore

    // MARK: - Proxy properties (向后兼容旧访问点)
    var currentChapterIndex: Int {
        get { chapterStore.currentChapterIndex }
        set { chapterStore.currentChapterIndex = newValue }
    }
    var currentPageIndex: Int {
        get { chapterStore.currentPageIndex }
        set { chapterStore.currentPageIndex = newValue }
    }
    var pages: [PageData] {
        get { chapterStore.pages }
        set { chapterStore.pages = newValue }
    }
    var chapterPageMeta: [Int: (start: Int, end: Int, count: Int)] {
        get { chapterStore.chapterPageMeta }
        set { chapterStore.chapterPageMeta = newValue }
    }
    var chapterContents: [Int: ChapterLoadState] {
        get { chapterStore.chapterContents }
        set { chapterStore.chapterContents = newValue }
    }
    var chapterPages: [Int: [PageData]] {
        get { chapterStore.chapterPages }
        set { chapterStore.chapterPages = newValue }
    }
    var loadedChapterIndices: Set<Int> {
        get { chapterStore.loadedChapterIndices }
        set { chapterStore.loadedChapterIndices = newValue }
    }
    var failedChapterIndices: Set<Int> {
        get { chapterStore.failedChapterIndices }
        set { chapterStore.failedChapterIndices = newValue }
    }

    // MARK: - WebView Vertical Scroll State

    @Published var webViewScrollProgress: WebViewScrollProgress?
    @Published var webViewNavigationVersion = 0
    @Published var webViewSettingsVersion = 0
    @Published var webViewRequestedChapterIndex: Int?
    
    // MARK: - Loading State
    
    @Published var loadingIndicatorMessage: String? = nil
    @Published var isBlockingOperationInProgress = false
    @Published var isRestoringCachedBook = false
    var indicatorGeneration: Int = 0
    private var loadingIndicatorOwner: LoadingIndicatorOwner? = nil
    var isPreloading = false
    /// 初始加载或重分页期间为 true，用于合并重分页请求
    var isBuildingPages = false
    var pageBuildGeneration: UInt64 = 0
    /// 渲染层重建已排队或执行中。用于延后颜色/样式-only 刷新，避免先重画旧分页再重分页。
    @Published var isRenderRebuildPending = false
    /// 渲染层完成提交后递增，用于让新分页提交时同步刷新颜色和背景。
    @Published var renderCommitVersion = 0
    @Published var paginationFailure: String?
    var paginationNeedsForegroundRetry = false
    @Published var loadError: String? = nil
    
    // MARK: - Page Navigation State (内部追踪，不驱动 UI 渲染)
    
    var suppressedAutoLoadTargetPageIndex: Int?
    var isPreloadEnabled = true
    /// 预加载被禁用的时间戳，用于定时自动恢复
    var preloadDisabledAt: Date?
    var lastPageIndex = 0
    var lastPageMoveWasBackward = false
    var lastPageMoveWasForward = false
    /// 回翻到占位页后加载完成时，应跳到该章节的最后一页（而非首页）
    var pendingJumpToLastPageChapter: Int? = nil
    
    // MARK: - Task Management (内部引用，不驱动 UI 渲染)
    
    var boundaryLoadTask: Task<Void, Never>?
    var preloadTask: Task<Void, Never>?
    var preloadTaskToken = UUID()
    var backgroundLoadTasks: [Int: Task<Void, Never>] = [:]
    var sourceChangeTask: Task<Void, Never>?
    var initialLoadTask: Task<Void, Never>?
    private var hasPreparedInitialContent = false
    var preparedOpeningPage: WebPageCurlViewController.OpeningPage?
    var bookInfoTask: Task<Void, Never>?
    /// 每个章节当前正在执行的 loadChapterContent Task，用于同章节去重，
    /// 避免 refresh/preload/boundary/bgLoad 并发清空 chapterPages 形成瞬时空洞。
    var inFlightChapterLoads: [Int: Task<Void, Never>] = [:]
    
    // MARK: - Misc State
    
    @Published var isBookInBookshelf = false
    @Published var changeSourceCache = ChangeSourceCache()
    
    /// 上次应用替换规则时的版本号，用于检测规则是否变更
    var lastAppliedRulesVersion: Int = -1
    
    /// 替换净化开关切换时的 Task，避免多次切换并发冲突
    var toggleReplaceRuleTask: Task<Void, Never>?

    /// 防抖合并多次重建请求的 Task
    var pendingRebuildTask: Task<Void, Never>?
    var pendingRebuildResyncSpeech = false
    var pendingFullRebuildRequested = false
    var pendingRebuildDrainAfterBuild = false

    /// 翻页后防抖保存进度的 Task（3 秒无新翻页则自动保存，精确到页）
    var debouncedSaveTask: Task<Void, Never>?

    /// 阅读器原始容器尺寸，用于根据当前设置推导单页/双页下的逻辑分页尺寸。
    var paginationContainerBounds: CGRect?

    /// 分页使用的逻辑单页尺寸（与 WebView 翻页实际渲染尺寸保持一致）
    var paginationScreenBounds: CGRect?
    
    /// 内存警告通知观察者（系统内存压力时触发 trimDistantChapters）
    nonisolated private let memoryWarningObserver = UncheckedLockedState<(any NSObjectProtocol)?>(nil)
    
    // MARK: - Computed Properties
    
    /// 当前章节的页面范围
    var currentChapterPageRange: (start: Int, end: Int, count: Int) {
        chapterPageMeta[currentChapterIndex] ?? (0, 0, 1)
    }
    
    /// 当前页在章节内的索引
    var currentPageInChapter: Int {
        let range = currentChapterPageRange
        return max(0, currentPageIndex - range.start)
    }

    // MARK: - Page Change Suppression

    func armAutoLoadSuppression(for targetPageIndex: Int, reason: String) {
        suppressedAutoLoadTargetPageIndex = targetPageIndex
        Logger.debug(
            "[ReaderTrace] autoLoadSuppress arm target=\(targetPageIndex) current=\(currentPageIndex) same=\(targetPageIndex == currentPageIndex ? 1 : 0) reason=\(reason)",
            module: .reader
        )
    }

    func clearAutoLoadSuppression(reason: String) {
        guard let target = suppressedAutoLoadTargetPageIndex else { return }
        suppressedAutoLoadTargetPageIndex = nil
        Logger.debug(
            "[ReaderTrace] autoLoadSuppress clear target=\(target) reason=\(reason)",
            module: .reader
        )
    }

    func consumeAutoLoadSuppressionIfNeeded(newIndex: Int) -> Bool {
        guard let target = suppressedAutoLoadTargetPageIndex else { return false }
        suppressedAutoLoadTargetPageIndex = nil

        guard target == newIndex else {
            Logger.warning(
                "[ReaderTrace] autoLoadSuppress stale target=\(target) actual=\(newIndex), ignored",
                module: .reader
            )
            return false
        }

        Logger.debug(
            "[ReaderTrace] autoLoadSuppress consume target=\(target)",
            module: .reader
        )
        return true
    }
    
    // MARK: - 配置查询（供 View 使用，避免 View 直接访问 SourceService.shared）
    
    /// 当前书籍的配置（用于登录/详情等场景）
    var currentBookSource: BookSource? {
        guard let sourceUrl = book.bookSourceUrl else { return nil }
        return sourceService.getSource(byUrl: sourceUrl)
    }
    
    /// 当前配置是否需要登录
    var currentSourceNeedsLogin: Bool {
        currentBookSource?.loginUrl != nil
    }


    @discardableResult
    nonisolated static func executeParagraphImageAction(
        _ comment: ParagraphComment, source: BookSource, book: Book, chapter: Chapter
    ) -> LegadoWebBookClient.JavaScriptOutcome? {
        guard let action = comment.clickActionScript, !action.isEmpty else { return nil }
        var vars = book.variableMap
        for (key, value) in chapter.variableMap { vars[key] = value }
        // Android clickImg binds result to the original image src, including URL options.
        return LegadoWebBookClient.evalJavaScriptOutcome(
            action,
            source: source,
            book: book,
            chapter: chapter,
            variableMap: vars,
            result: comment.imageSource,
            baseUrl: chapter.url,
            presentationContext: .reader
        )
    }

    func handleParagraphCommentTap(_ comment: ParagraphComment, chapterIndex: Int) {
        guard let source = currentBookSource,
              let chapter = chapters[safe: chapterIndex] else { return }
        let bookSnapshot = book
        let expectedCacheKey = bookSnapshot.chapterCacheKey
        Task(priority: .userInitiated) { [weak self] in
            do {
                let outcome = try await LegadoIO.run {
                    Self.executeParagraphImageAction(comment, source: source, book: bookSnapshot, chapter: chapter)
                }
                guard let self, !Task.isCancelled, let outcome else { return }
                await MainActor.run {
                    guard self.book.chapterCacheKey == expectedCacheKey else { return }
                    if let updatedBook = outcome.updatedBook {
                        self.mergeMutatedBookFields(from: updatedBook)
                    }
                    if let updatedChapter = outcome.updatedChapter, self.chapters.indices.contains(chapterIndex) {
                        self.chapters[chapterIndex] = updatedChapter
                        self.chapterCache.saveChapterList(bookUrl: self.chapterCacheKey, chapters: self.chapters)
                        LegadoHostEntityStore.updateChapters(bookUrl: self.book.bookUrl, chapters: self.chapters)
                    }
                }
            } catch is CancellationError {
                return
            } catch {
                Logger.error("[PARA-CMT-TAP] execute failed: \(error)", module: .reader)
            }
        }
    }

    /// Merges engine-mutated book fields onto the live `book` without clobbering local identity,
    /// reading progress, group assignment, replace-rule toggle, or custom cover.
    func mergeMutatedBookFields(from updated: Book) {
        var merged = updated
        merged.bookId = book.bookId
        merged.durChapterIndex = book.durChapterIndex
        merged.durChapterPos = book.durChapterPos
        merged.durChapterTitle = book.durChapterTitle
        merged.webViewScrollProgress = book.webViewScrollProgress
        merged.group = book.group ?? updated.group
        merged.useReplaceRule = book.useReplaceRule ?? updated.useReplaceRule
        if let existingCustomCover = book.customCoverUrl, !existingCustomCover.isEmpty {
            merged.customCoverUrl = existingCustomCover
        }
        book = merged
        bookService.updateBook(merged)
    }

    var isAnySpeaking: Bool { readAloudCoordinator.owns(self) && readAloudCoordinator.isSpeaking }
    var isSpeechPreparing: Bool { readAloudCoordinator.owns(self) && readAloudCoordinator.isPreparing }
    var isAnyPaused: Bool { readAloudCoordinator.owns(self) && readAloudCoordinator.isPaused }
    var activeReadAloudAnchor: ReadAloudAnchor? {
        readAloudCoordinator.owns(self) ? readAloudCoordinator.currentAnchor : nil
    }
    
    // MARK: - Initialization
    
    init(
        book: Book,
        bookService: BookService = .shared,
        sourceService: SourceService = .shared,
        settings: ReadingSettings = .shared,
        replaceService: ReplaceRuleService = .shared,
        chapterCache: ChapterCacheService = .shared,
        readAloudCoordinator: ReadAloudCoordinator = .shared
    ) {
        self.book = book
        self.bookService = bookService
        self.sourceService = sourceService
        self.settings = settings
        self.replaceService = replaceService
        self.chapterCache = chapterCache
        self.readAloudCoordinator = readAloudCoordinator
        self.chapterStore = ChapterStateStore()
        self.webViewScrollProgress = book.webViewScrollProgress
        let chapter = settings.pageMode == .verticalScroll
            ? book.webViewScrollProgress?.chapterIndex ?? book.durChapterIndex ?? 0
            : book.durChapterIndex ?? 0
        isRestoringCachedBook = chapterCache.hasChapterListCache(bookUrl: book.chapterCacheKey)
            && chapterCache.isChapterCached(bookUrl: book.chapterCacheKey, chapterIndex: chapter)
        
        // 监听系统内存警告，触发内存层章节缓存裁剪
        memoryWarningObserver.value = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.trimDistantChapters()
            }
        }

        childObservations = forwardObservableChanges(
            from: [bookService.objectWillChange, sourceService.objectWillChange, settings.objectWillChange, replaceService.objectWillChange, chapterCache.objectWillChange, readAloudCoordinator.objectWillChange, chapterStore.objectWillChange, changeSourceCache.objectWillChange, ReadAloudPreferences.shared.objectWillChange, HttpTtsSourceRepository.shared.objectWillChange],
            to: objectWillChange
        )
        if ProcessInfo.processInfo.environment["LEAFLOW_UI_DIAGNOSTICS"] == "1" {
            NSLog("LeaflowUIFlow ReaderViewModel observations-ready")
        }
    }
    
    deinit {
        // Task 取消由 View 的 .onDisappear 调用 cancelAllTasks() 完成。
        // deinit 是 nonisolated 的，无法访问 @MainActor 属性。
        if let observer = memoryWarningObserver.value {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    // MARK: - Loading Indicator

    func debugChapterStateLabel(_ chapterIndex: Int) -> String {
        guard chapterIndex >= 0 else { return "invalid" }
        guard let state = chapterContents[chapterIndex] else { return "nil" }
        switch state {
        case .loading(let title):
            return "loading(title=\(String(title.prefix(18))))"
        case .loaded(let text, let comments):
            return "loaded(text=\(text.count),comments=\(comments?.count ?? 0))"
        case .failed(let displayText):
            return "failed(\(String(displayText.prefix(24))))"
        }
    }

    func debugPageLabel(at pageIndex: Int) -> String {
        guard let page = pages[safe: pageIndex] else { return "idx\(pageIndex)=nil" }
        return "idx\(pageIndex)=ch\(page.chapterIndex)p\(page.pageIndex)[L\(page.isLoadingPlaceholder ? 1 : 0) E\(page.isErrorPlaceholder ? 1 : 0)]"
    }

    func debugVisiblePageLabel() -> String {
        debugPageLabel(at: currentPageIndex)
    }

    func debugRenderSnapshot() -> String {
        let pendingKind: String
        if pendingFullRebuildRequested {
            pendingKind = "full"
        } else if pendingRebuildDrainAfterBuild {
            pendingKind = "drain"
        } else {
            pendingKind = "none"
        }
        return "visible=\(debugVisiblePageLabel()) currentChapter=\(currentChapterIndex) pages=\(pages.count) loading=\(loadingIndicatorMessage == nil ? 0 : 1) needsReflow=\(settings.needsRepagination ? 1 : 0) building=\(isBuildingPages ? 1 : 0) pending=\(pendingKind)"
    }

    func showOperationLoadingIndicator(_ message: String, canCancel: Bool = false) {
        loadingIndicatorOwner = .operation(canCancel: canCancel)
        isBlockingOperationInProgress = true
        loadingIndicatorMessage = message
    }

    func showChapterLoadingIndicator(for chapterIndex: Int, message: String) {
        loadingIndicatorOwner = .chapter(chapterIndex)
        isBlockingOperationInProgress = false
        loadingIndicatorMessage = message
        Logger.debug(
            "[ReaderIndicator] show ch\(chapterIndex) msg=\(message) visible=\(debugVisiblePageLabel()) state=\(debugChapterStateLabel(chapterIndex))",
            module: .reader
        )
    }

    func updateContentLoadingIndicator(for chapterIndex: Int, message: String) {
        switch loadingIndicatorOwner {
        case .chapter(let activeChapter) where activeChapter == chapterIndex:
            break
        case .operation where loadingIndicatorMessage?.contains("加载") == true:
            break
        default:
            return
        }
        guard loadingIndicatorMessage != message else { return }
        loadingIndicatorMessage = message
        Logger.debug(
            "[ReaderIndicator] update ch\(chapterIndex) msg=\(message) visible=\(debugVisiblePageLabel()) state=\(debugChapterStateLabel(chapterIndex))",
            module: .reader
        )
    }

    func clearLoadingIndicator() {
        loadingIndicatorOwner = nil
        isBlockingOperationInProgress = false
        loadingIndicatorMessage = nil
    }

    func clearOperationLoadingIndicator() {
        guard case .operation(_) = loadingIndicatorOwner else { return }
        clearLoadingIndicator()
    }

    func clearChapterLoadingIndicator(for chapterIndex: Int? = nil) {
        guard case .chapter(let activeChapter) = loadingIndicatorOwner else { return }
        guard chapterIndex == nil || chapterIndex == activeChapter else { return }
        Logger.debug(
            "[ReaderIndicator] clear active=\(activeChapter) requested=\(chapterIndex.map(String.init) ?? "nil") visible=\(debugVisiblePageLabel()) state=\(debugChapterStateLabel(activeChapter))",
            module: .reader
        )
        clearLoadingIndicator()
    }

    var canCancelLoadingIndicator: Bool {
        switch loadingIndicatorOwner {
        case .operation(let canCancel):
            return canCancel && initialLoadTask != nil
        case .chapter(let activeChapter):
            return canCancelChapterLoading(chapterIndex: activeChapter)
        case nil:
            return false
        }
    }

    func handleLoadingIndicatorTap() {
        switch loadingIndicatorOwner {
        case .operation(let canCancel) where canCancel:
            cancelInitialLoad()
        case .chapter(let activeChapter):
            Task { @MainActor in
                await cancelChapterLoading(chapterIndex: activeChapter)
            }
        default:
            return
        }
    }

    func canCancelChapterLoading(chapterIndex: Int) -> Bool {
        if chapterContents[chapterIndex]?.isLoading == true {
            return true
        }
        if inFlightChapterLoads[chapterIndex] != nil {
            return true
        }
        if backgroundLoadTasks[chapterIndex] != nil {
            return true
        }
        if boundaryLoadTask != nil, loadingIndicatorMessage != nil {
            return true
        }
        return false
    }

    func runInitialLoadTask() async {
        initialLoadTask?.cancel()
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.initialLoad(allowsCancellation: true)
        }
        initialLoadTask = task
        await task.value
        if initialLoadTask == task {
            initialLoadTask = nil
        }
    }

    func cancelInitialLoad() {
        guard initialLoadTask != nil else { return }
        Logger.info("用户取消书籍加载: \(book.bookname)", module: .reader)
        initialLoadTask?.cancel()
        initialLoadTask = nil
        cancelAllTasks()
        loadError = "已取消加载，可重试或返回书架"
    }

    func syncChapterLoadingIndicatorWithVisiblePage() {
        guard case .chapter(let activeChapter) = loadingIndicatorOwner else { return }
        guard let currentPage = pages[safe: currentPageIndex] else {
            clearChapterLoadingIndicator(for: activeChapter)
            return
        }

        let stillShowingPlaceholder = currentPage.chapterIndex == activeChapter && currentPage.isLoadingPlaceholder
        let chapterStillLoading = chapterContents[activeChapter]?.isLoading == true
        Logger.debug(
            "[ReaderIndicator] sync active=\(activeChapter) visible=\(debugVisiblePageLabel()) placeholder=\(stillShowingPlaceholder ? 1 : 0) loading=\(chapterStillLoading ? 1 : 0)",
            module: .reader
        )
        if !stillShowingPlaceholder || !chapterStillLoading {
            clearChapterLoadingIndicator(for: activeChapter)
        }
    }
    
    // MARK: - Lifecycle
    
    /// 初始化时调用，从书架获取最新数据
    func onAppear() {
        isBookInBookshelf = bookService.bookshelf.contains {
            $0.matchesBookshelfIdentity(as: book)
        }
    }
    
    /// 初始化加载（从 .task 调用）
    func initialLoad(allowsCancellation: Bool = false) async {
        consumeInitialRepaginationRequestIfNeeded()

        // 从书架获取最新的书籍数据
        // 优先按 bookUrl + bookSourceUrl 精确匹配，再按内容匹配同一来源域
        if let latestBook = bookService.bookshelf.first(where: { $0.matchesBookshelfIdentity(as: book) })
            ?? bookService.bookshelf.first(where: { $0.isSameContent(as: book) && $0.matchesSourceScope(as: book) }) {
            book = latestBook
            webViewScrollProgress = latestBook.webViewScrollProgress
            Logger.debug("使用书架最新数据, durChapterIndex=\(latestBook.durChapterIndex ?? 0)", module: .reader)
        }
        
        // ★ 先加载书籍内容（优先从缓存秒进），再后台执行 bookInfo
        //   避免 runBookInfoIfNeeded 的网络请求阻塞已缓存书籍的打开速度
        if hasPreparedInitialContent {
            hasPreparedInitialContent = false
            preloadAdjacentChapters()
            activateCurrentVisiblePages(reason: "initialLoad.prepared")
        } else {
            await loadBook(allowsCancellation: allowsCancellation)
        }
        guard !Task.isCancelled else { return }
        
        // bookInfo 在内容加载完成后再异步执行（不阻塞阅读）
        scheduleBookInfoIfNeeded()
    }

    func prepareCachedBookForPresentation() async {
        guard isRestoringCachedBook, settings.pageMode != .verticalScroll,
              !Task.isCancelled else { return }
        consumeInitialRepaginationRequestIfNeeded()
        ReaderLayoutCalculator.invalidateCache()
        guard let window = ReaderLayoutCalculator.readerWindow, !window.bounds.isEmpty else { return }
        updatePaginationBoundsIfNeeded(size: window.bounds.size)
        await loadBookWithProgress(nil, prepareBookInfoBeforeSourceParse: false, cacheOnly: true)
        guard !Task.isCancelled else {
            cancelAllTasks()
            return
        }
        if let page = pages[safe: currentPageIndex] {
            hasPreparedInitialContent = !page.isLoadingPlaceholder && !page.isErrorPlaceholder
        }
        if hasPreparedInitialContent {
            preparedOpeningPage = await WebPageCurlViewController.prepareOpeningPage(
                pages: pages, index: currentPageIndex, settings: settings, in: window
            )
        }
    }

    private func consumeInitialRepaginationRequestIfNeeded() {
        guard shouldConsumeInitialReaderRepaginationRequest(
            needsRepagination: settings.needsRepagination,
            pages: pages
        ) else { return }
        settings.needsRepagination = false
        Logger.debug("[ReaderRebuild] consume initial repagination request before first render", module: .reader)
    }

    func scheduleBookInfoIfNeeded() {
        bookInfoTask?.cancel()
        var task: Task<Void, Never>?
        task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.bookInfoTask == task {
                    self.bookInfoTask = nil
                }
            }
            await self.runBookInfoIfNeeded()
        }
        bookInfoTask = task
    }
    
    /// 在首次阅读时执行 getBookInfo，使 ruleBookInfo 中 JS 设置的变量
    /// （如段评开关、API token 等）能通过 book.variable 持久化并流转到 content 阶段。
    /// 参考 legado: WebBook.getBookInfo() → book.putVariable() → 变量随 book 对象传递。
    /// iOS 等效：getBookInfo → 变量累积到 book.variable → 保存到书架 → content 阶段从书架读取。
    func runBookInfoIfNeeded() async {
        guard !bookService.hasCompletedBookInfo(for: book),
              let source = currentBookSource,
              source.ruleBookInfo != nil || source.ruleSearch != nil else {
            return
        }
        let requestedBook = book
        let requestedChapterCacheKey = requestedBook.chapterCacheKey
        if let updated = await sourceService.getBookInfo(source: source, book: requestedBook, canReName: false) {
            guard !Task.isCancelled else { return }
            guard book.chapterCacheKey == requestedChapterCacheKey else {
                Logger.debug(
                    "跳过过期的 bookInfo 回写: requested=\(requestedChapterCacheKey) current=\(book.chapterCacheKey)",
                    module: .reader
                )
                return
            }
            mergeMutatedBookFields(from: updated)
            bookService.markBookInfoCompleted(for: book)
        }
    }
    
    /// 判断是否应该弹出加入书架确认（返回 true 时由 View 显示 alert）
    func shouldPromptAddToBookshelf() -> Bool {
        // ★ 仅在首次加载失败（章节列表都拿不到）时跳过提示
        // loadError 表示初始加载彻底失败（无可用内容），此时不适合提示
        // 注意：换源后 chapters 会临时清空再重新加载，不应因此跳过提示
        if loadError != nil {
            return false
        }
        let inBookshelf = bookService.bookshelf.contains { $0.matchesBookshelfIdentity(as: book) }
        return !inBookshelf
    }
    
    func addBookToBookshelf() {
        _ = bookService.addBook(book)
    }
    
    /// 取消所有后台任务
    func cancelAllTasks() {
        hasPreparedInitialContent = false
        preparedOpeningPage = nil
        initialLoadTask?.cancel()
        initialLoadTask = nil
        bookInfoTask?.cancel()
        bookInfoTask = nil
        pendingRebuildTask?.cancel()
        pendingRebuildTask = nil
        pendingRebuildResyncSpeech = false
        pendingFullRebuildRequested = false
        pendingRebuildDrainAfterBuild = false
        isRenderRebuildPending = false
        boundaryLoadTask?.cancel()
        boundaryLoadTask = nil
        preloadTask?.cancel()
        preloadTask = nil
        isPreloading = false
        for (_, task) in backgroundLoadTasks { task.cancel() }
        backgroundLoadTasks.removeAll()
        sourceChangeTask?.cancel()
        sourceChangeTask = nil
        for (_, task) in inFlightChapterLoads { task.cancel() }
        inFlightChapterLoads.removeAll()
        isPreloadEnabled = false
        isRestoringCachedBook = false
        clearLoadingIndicator()
    }
}
