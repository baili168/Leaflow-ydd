import SwiftUI
import Combine

/// LocalReaderView 的 ViewModel
/// 将所有业务逻辑（数据加载、分页、导航、朗读）从 View 中抽离
@MainActor
class LocalReaderViewModel: ReadAloudSessionOwner, ObservableObject {
    private var childObservations: Set<AnyCancellable> = []

    
    // MARK: - Services (构造器注入，默认使用 shared 单例)
    
    let settings: ReadingSettings
    let localBookService: LocalBookService
    let readAloudCoordinator: ReadAloudCoordinator
    let replaceService: ReplaceRuleService
    
    // MARK: - Book & Chapter State
    
    @Published var book: LocalBook
    private var storedRenderSnapshot = ReaderRenderSnapshot()
    @Published private(set) var renderSnapshotRevision: UInt64 = 0

    var renderSnapshot: ReaderRenderSnapshot {
        get {
            _ = renderSnapshotRevision
            return storedRenderSnapshot
        }
        set {
            storedRenderSnapshot = newValue
            renderSnapshotRevision = newValue.revision
        }
    }

    var currentChapterIndex: Int {
        get { renderSnapshot.currentChapterIndex }
        set { renderSnapshot = renderSnapshot.replacing(currentChapterIndex: newValue) }
    }
    var currentPageIndex: Int {
        get { renderSnapshot.currentPageIndex }
        set { renderSnapshot = renderSnapshot.replacing(currentPageIndex: newValue) }
    }
    var pages: [PageData] {
        get { renderSnapshot.pages }
        set { renderSnapshot = renderSnapshot.replacing(pages: newValue) }
    }
    var chapterPageMeta: [Int: (start: Int, end: Int, count: Int)] {
        get { renderSnapshot.chapterPageMeta }
        set { renderSnapshot = renderSnapshot.replacing(chapterPageMeta: newValue) }
    }
    @Published var chapterContents: [Int: String] = [:]
    @Published var chapterPages: [Int: [PageData]] = [:]

    // MARK: - WebView Vertical Scroll State

    @Published var webViewScrollProgress: WebViewScrollProgress?
    @Published var webViewNavigationVersion = 0
    @Published var webViewSettingsVersion = 0
    @Published var webViewRequestedChapterIndex: Int?
    
    // MARK: - Loading State
    
    @Published var isLoading = true
    @Published var isLoadingChapter = false
    @Published var loadingIndicatorMessage: String? = nil
    @Published var loadingIndicatorChapterIndex: Int? = nil
    /// 渲染层重建已排队或执行中。用于延后颜色/样式-only 刷新，避免先重画旧分页再重分页。
    @Published var isRenderRebuildPending = false
    @Published var paginationFailure: String?
    var paginationNeedsForegroundRetry = false
    @Published var loadError: String? = nil
    
    // MARK: - Task Management
    
    var boundaryLoadTask: Task<Void, Never>?

    /// 后台预加载任务
    var preloadTask: Task<Void, Never>?
    var pageBuildGeneration: UInt64 = 0
    private var rebuildGeneration: UInt64 = 0

    /// 翻页后防抖保存进度的 Task（3 秒无新翻页则自动保存，精确到页）
    var debouncedSaveTask: Task<Void, Never>?

    /// 阅读器原始容器尺寸，用于根据当前设置推导单页/双页下的逻辑分页尺寸。
    var paginationContainerBounds: CGRect?

    /// 分页使用的逻辑单页尺寸（与 WebView 翻页实际渲染尺寸保持一致）
    var paginationScreenBounds: CGRect?
    
    /// 内存警告通知观察者（系统内存压力时触发 trimDistantChapters）
    nonisolated private let memoryWarningObserver = UncheckedLockedState<(any NSObjectProtocol)?>(nil)
    
    // MARK: - Page Navigation State
    
    var lastPageIndex = 0
    
    // MARK: - Computed

    @Published private(set) var chapters: [LocalChapter] = []

    var currentChapterPageRange: (start: Int, end: Int, count: Int) {
        chapterPageMeta[currentChapterIndex] ?? (0, 0, 1)
    }
    
    var currentPageInChapter: Int {
        let range = currentChapterPageRange
        return max(0, currentPageIndex - range.start)
    }
    
    var isAnySpeaking: Bool { readAloudCoordinator.owns(self) && readAloudCoordinator.isSpeaking }
    var isSpeechPreparing: Bool { readAloudCoordinator.owns(self) && readAloudCoordinator.isPreparing }
    var isAnyPaused: Bool { readAloudCoordinator.owns(self) && readAloudCoordinator.isPaused }
    var activeReadAloudAnchor: ReadAloudAnchor? {
        readAloudCoordinator.owns(self) ? readAloudCoordinator.currentAnchor : nil
    }
    
    // MARK: - Initialization
    
    init(
        book: LocalBook,
        settings: ReadingSettings = .shared,
        localBookService: LocalBookService = .shared,
        readAloudCoordinator: ReadAloudCoordinator = .shared,
        replaceService: ReplaceRuleService = .shared
    ) {
        self.book = book
        self.settings = settings
        self.localBookService = localBookService
        self.readAloudCoordinator = readAloudCoordinator
        self.replaceService = replaceService
        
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
            from: [settings.objectWillChange, localBookService.objectWillChange, readAloudCoordinator.objectWillChange, replaceService.objectWillChange, ReadAloudPreferences.shared.objectWillChange, HttpTtsSourceRepository.shared.objectWillChange],
            to: objectWillChange
        )
    }
    
    @Published private var postJumpBuildTask: Task<Void, Never>?

    isolated deinit {
        if let observer = memoryWarningObserver.value {
            NotificationCenter.default.removeObserver(observer)
        }
        postJumpBuildTask?.cancel()
        storedRenderSnapshot = ReaderRenderSnapshot()
    }
    
    // MARK: - Lifecycle
    
    func cancelAllTasks() {
        preloadTask?.cancel()
        preloadTask = nil
        boundaryLoadTask?.cancel()
        boundaryLoadTask = nil
        postJumpBuildTask?.cancel()
        postJumpBuildTask = nil
        isRenderRebuildPending = false
    }
    
    // MARK: - Page Index Change (from View's .onChange)
    
    func onPageIndexChanged(from oldIndex: Int, to newIndex: Int) {
        lastPageIndex = newIndex
        updateCurrentChapter(from: newIndex)
        // 防抖保存：翻页后 3 秒无新翻页则自动保存进度（精确到页）
        scheduleDebouncedSave()
    }

    func onVisiblePageIndicesChanged(_ indices: [Int]) {
        guard !indices.isEmpty else { return }
        let isNearEnd = (indices.max() ?? currentPageIndex) >= pages.count - 5
        let isNearStart = (indices.min() ?? currentPageIndex) <= 3
        if isNearEnd || isNearStart {
            scheduleBoundaryLoad()
        }
    }
    
    // MARK: - Data Loading
    
    func loadBook() async {
        consumeInitialRepaginationRequestIfNeeded()

        // 始终从 service 获取最新数据，避免书架缓存导致阅读进度丢失
        if let fresh = localBookService.localBooks.first(where: { $0.id == book.id }) {
            book = fresh
        }
        let parsed = await localBookService.ensureChaptersParsed(book)
        book = parsed

        // 从磁盘加载章节列表
        chapters = await localBookService.loadChaptersAsync(for: book.id) ?? []

        guard !chapters.isEmpty else {
            loadError = "无法解析章节内容"
            isLoading = false
            return
        }
        
        // 恢复阅读进度
        var savedPageInChapter: Int? = nil
        if let savedIndex = book.lastReadChapter, savedIndex < chapters.count {
            currentChapterIndex = savedIndex
            if let pos = book.lastReadPosition {
                savedPageInChapter = Int(pos)
            }
        }
        
        await loadChapterContent(currentChapterIndex)
        
        guard chapterContents[currentChapterIndex] != nil else {
            loadError = "无法读取章节内容"
            isLoading = false
            return
        }
        
        // 先只对当前章节分页，立即显示内容
        await buildPages(savedPageInChapter: savedPageInChapter)
        
        isLoading = false
        
        // 后台预加载相邻章节
        preloadTask?.cancel()
        preloadTask = Task { @MainActor in
            await preloadAdjacentChapters()
            guard !Task.isCancelled else { return }
            await buildPages(preservePosition: true)
        }
    }

    private func consumeInitialRepaginationRequestIfNeeded() {
        guard shouldConsumeInitialReaderRepaginationRequest(
            needsRepagination: settings.needsRepagination,
            pages: pages
        ) else { return }
        settings.needsRepagination = false
        Logger.debug("[LocalReaderRebuild] consume initial repagination request before first render", module: .reader)
    }
    
    func loadChapterContent(_ chapterIndex: Int) async {
        guard chapterIndex >= 0 && chapterIndex < chapters.count else { return }
        guard chapterContents[chapterIndex] == nil else { return }

        if let content = await loadProcessedChapterText(chapterIndex) {
            chapterContents[chapterIndex] = content
        }
    }

    private func loadProcessedChapterText(_ chapterIndex: Int) async -> String? {
        guard chapterIndex >= 0 && chapterIndex < chapters.count else { return nil }
        guard var content = await localBookService.getChapterContentAsync(book: book, chapterIndex: chapterIndex) else { return nil }
        if (book.useReplaceRule ?? 0) != 0 {
            content = await replaceService.applyRulesAsync(to: content, bookName: book.title)
        }
        return content
    }
    
    /// 重新加载当前章节内容（用于替换净化开关切换后刷新）
    func reloadCurrentChapterContent() async {
        let index = currentChapterIndex
        guard index >= 0 && index < chapters.count else { return }

        guard let content = await loadProcessedChapterText(index) else { return }
        chapterContents[index] = content
        chapterPages.removeValue(forKey: index)
        if settings.pageMode == .verticalScroll {
            webViewSettingsVersion &+= 1
            return
        }
        await buildPages(preservePosition: true)
    }
    
    func preloadAdjacentChapters() async {
        let preloadCount = 3
        for i in 1...preloadCount {
            let nextIndex = currentChapterIndex + i
            if nextIndex < chapters.count {
                await loadChapterContent(nextIndex)
            }
            let prevIndex = currentChapterIndex - i
            if prevIndex >= 0 {
                await loadChapterContent(prevIndex)
            }
        }
    }
    
    func retryLoading() async {
        loadError = nil
        isLoading = true
        if chapters.isEmpty {
            chapterContents.removeAll()
            chapterPages.removeAll()
            resetRenderState(currentChapterIndex: currentChapterIndex)
            await loadBook()
        } else {
            chapterContents.removeValue(forKey: currentChapterIndex)
            chapterPages.removeValue(forKey: currentChapterIndex)
            resetRenderState(currentChapterIndex: currentChapterIndex)
            await loadChapterContent(currentChapterIndex)
            if chapterContents[currentChapterIndex] != nil {
                await buildPages()
                isLoading = false
                await preloadAdjacentChapters()
            } else {
                loadError = "无法读取章节内容"
                isLoading = false
            }
        }
    }
    
    func handleChapterRuleChanged(_ updatedBook: LocalBook) {
        book = updatedBook
        chapters = localBookService.loadChapters(for: updatedBook.id) ?? []
        chapterContents.removeAll()
        chapterPages.removeAll()
        resetRenderState(currentChapterIndex: 0)
        boundaryLoadTask?.cancel()
        boundaryLoadTask = Task {
            await loadChapterContent(0)
            await buildPages()
            await preloadAdjacentChapters()
        }
    }
    
    // MARK: - Pagination
    
    func buildPages(preservePosition: Bool = false, savedPageInChapter: Int? = nil) async {
        pageBuildGeneration &+= 1
        let generation = pageBuildGeneration
        let paginationRevision = settings.paginationRevision
        let sortedChapters = chapterContents.keys.sorted()
        var updatedChapterPages: [Int: [PageData]] = [:]
        do {
            try await withThrowingTaskGroup(of: (Int, [PageData]).self) { group in
                for chapterIndex in sortedChapters {
                    if chapterPages[chapterIndex] != nil { continue }
                    guard let content = chapterContents[chapterIndex] else { continue }
                    let chapterTitle = chapters[safe: chapterIndex]?.title ?? "第\(chapterIndex + 1)章"
                    group.addTask { [self] in
                        try await paginateChapterForBuild(content: content, chapterIndex: chapterIndex, chapterTitle: chapterTitle, paginationRevision: paginationRevision)
                    }
                }
                for try await (chapterIndex, paged) in group {
                    updatedChapterPages[chapterIndex] = paged
                }
            }
        } catch {
            guard generation == pageBuildGeneration, paginationRevision == settings.paginationRevision else { return }
            handlePaginationFailure(error)
            return
        }

        guard !Task.isCancelled,
              generation == pageBuildGeneration,
              paginationRevision == settings.paginationRevision else { return }
        for (chapterIndex, paged) in updatedChapterPages {
            chapterPages[chapterIndex] = paged
        }

        let oldChapterIndex: Int
        let oldPageInChapter: Int
        if let page = pages[safe: currentPageIndex] {
            oldChapterIndex = page.chapterIndex
            oldPageInChapter = page.pageIndex
        } else {
            oldChapterIndex = currentChapterIndex
            oldPageInChapter = 0
        }
        
        var newPages: [PageData] = []
        for chapterIndex in chapterContents.keys.sorted() {
            if let pgs = chapterPages[chapterIndex] {
                newPages.append(contentsOf: pgs)
            }
        }
        
        let newMeta = ReaderPaginator.buildChapterPageMeta(from: newPages)
        
        var targetIndex: Int
        if preservePosition {
            if let page = pages[safe: currentPageIndex],
               let newIndex = ReaderPaginator.pageIndex(preserving: page, in: newPages) {
                targetIndex = newIndex
            } else if let newIndex = newPages.firstIndex(where: {
                $0.chapterIndex == oldChapterIndex && $0.pageIndex == oldPageInChapter
            }) {
                targetIndex = newIndex
            } else {
                targetIndex = min(max(currentPageIndex, 0), max(newPages.count - 1, 0))
            }
        } else {
            if let firstPageOfChapter = newMeta[oldChapterIndex]?.start {
                targetIndex = firstPageOfChapter
            } else {
                targetIndex = 0
            }
        }
        
        // ★ 初始加载恢复章内页码：与 pages/currentPageIndex 原子设置
        if let savedPage = savedPageInChapter, savedPage > 0 {
            if let exactIndex = newPages.firstIndex(where: {
                $0.chapterIndex == oldChapterIndex && $0.pageIndex == savedPage
            }) {
                targetIndex = exactIndex
            } else if let meta = newMeta[oldChapterIndex] {
                let clampedPage = min(savedPage, meta.count - 1)
                targetIndex = meta.start + clampedPage
            }
        }
        
        if paginationFailure != nil { loadError = nil }
        paginationFailure = nil
        paginationNeedsForegroundRetry = false
        commitPages(newPages: newPages, targetIndex: targetIndex, newMeta: newMeta)
    }

    func handlePaginationFailure(_ error: Error, notify: Bool = true) {
        guard !Task.isCancelled, !(error is CancellationError) else { return }
        let message = error.localizedDescription
        if notify, isRenderRebuildPending || settings.needsRepagination {
            paginationFailure = message
        }
        if let error = error as? ReaderPaginationError,
           error == .titleNotMeasured, UIApplication.shared.applicationState != .active {
            paginationNeedsForegroundRetry = true
            return
        }
        Logger.error("[ReaderPagination] failed: \(message)", module: .reader)
        guard notify else { return }
        if pages.allSatisfy({ $0.isLoadingPlaceholder || $0.isErrorPlaceholder }) {
            paginationFailure = message
            loadError = message
        } else {
            AppErrorPresenter.shared.error(message)
        }
    }

    private func paginateChapterForBuild(
        content: String,
        chapterIndex: Int,
        chapterTitle: String,
        paginationRevision: UInt64
    ) async throws -> (Int, [PageData]) {
        guard !Task.isCancelled, settings.paginationRevision == paginationRevision else {
            throw CancellationError()
        }
        return (chapterIndex, try await paginateContent(content: content, chapterIndex: chapterIndex, chapterTitle: chapterTitle))
    }

    private func commitPages(
        newPages: [PageData],
        targetIndex: Int,
        newMeta: [Int: (start: Int, end: Int, count: Int)]
    ) {
        let clampedIndex = max(0, min(targetIndex, max(0, newPages.count - 1)))
        let oldSnapshot = renderSnapshot
        let resolvedChapterIndex = newPages[safe: clampedIndex]?.chapterIndex ?? oldSnapshot.currentChapterIndex
        renderSnapshot = ReaderRenderSnapshot(
            pages: newPages,
            currentPageIndex: clampedIndex,
            chapterPageMeta: newMeta,
            currentChapterIndex: resolvedChapterIndex,
            revision: oldSnapshot.revision &+ 1
        )
        #if DEBUG
        TTSHighlightDiagnostics.logPaginationCommit(
            source: "local.commitPages",
            applied: true,
            revision: renderSnapshot.revision,
            currentPageIndex: clampedIndex,
            pages: newPages,
            publishedAnchor: activeReadAloudAnchor
        )
        #endif
    }

    private func resetRenderState(currentChapterIndex: Int = 0) {
        renderSnapshot = ReaderRenderSnapshot(
            currentChapterIndex: currentChapterIndex,
            revision: renderSnapshot.revision &+ 1
        )
    }
    
    func rebuildPages(resyncSpeech: Bool = false) async {
        if settings.pageMode == .verticalScroll {
            noteWebViewSettingsChanged()
            return
        }

        isRenderRebuildPending = true
        rebuildGeneration &+= 1
        let generation = rebuildGeneration
        defer {
            if generation == rebuildGeneration {
                isRenderRebuildPending = false
            }
        }
        let shouldResyncSpeech = resyncSpeech && isAnySpeaking
        preloadTask?.cancel()
        boundaryLoadTask?.cancel()
        ReaderLayoutCalculator.invalidateCache()
        chapterPages.removeAll()
        await buildPages(preservePosition: true)
        guard !Task.isCancelled, generation == rebuildGeneration else { return }
        isRenderRebuildPending = false
        if shouldResyncSpeech {
            readAloudCoordinator.rebuildQueuePreservingLocation(owner: self)
        } else {
            await readAloudCoordinator.paginationDidChange(owner: self)
        }
    }

    @discardableResult
    func updatePaginationBoundsIfNeeded(size: CGSize) -> Bool {
        guard size.width > 0, size.height > 0 else { return false }
        let containerBounds = CGRect(origin: .zero, size: size)
        paginationContainerBounds = containerBounds
        let newBounds: CGRect?
        if ReaderDoublePagePolicy.isEffective(settings: settings, containerSize: containerBounds.size) {
            guard let renderBounds = try? ReaderLayoutCalculator.getScreenBounds() else { return false }
            newBounds = ReaderDoublePagePolicy.logicalPageBounds(
                for: containerBounds,
                renderBounds: renderBounds,
                settings: settings
            )
        } else {
            newBounds = nil
        }

        if paginationScreenBounds == nil, newBounds == nil {
            return false
        }

        if let old = paginationScreenBounds, let newBounds {
            let dw = abs(old.width - newBounds.width)
            let dh = abs(old.height - newBounds.height)
            if dw < 0.5, dh < 0.5 {
                return false
            }
        }

        paginationScreenBounds = newBounds
        return true
    }

    func effectiveDoublePagePaginationBounds() -> CGRect? {
        guard let containerBounds = paginationContainerBounds,
              ReaderDoublePagePolicy.isEffective(
                  settings: settings,
                  containerSize: containerBounds.size
              ) else {
            return nil
        }
        return paginationScreenBounds
    }
    
    /// 使用与卷页容器一致的尺寸进行 WebView 分页
    func paginateContent(content: String, chapterIndex: Int, chapterTitle: String) async throws -> [PageData] {
        try await ReaderLayoutCalculator.waitForWindowMetrics()
        try Task.checkCancellation()
        let imageContext = ReaderInlineImageContext(
            sourceUrl: nil,
            baseUrl: nil,
            defaultStyle: nil
        )
        let screenBounds = effectiveDoublePagePaginationBounds()
        return try await WebPageCurlPaginator.shared.paginate(
            content: content, chapterIndex: chapterIndex, chapterTitle: chapterTitle,
            settings: settings, screenBounds: screenBounds, imageContext: imageContext, comments: []
        )
    }
    
    // MARK: - Chapter Navigation
    
    func updateCurrentChapter(from pageIndex: Int) {
        guard pageIndex >= 0 && pageIndex < pages.count else { return }
        let newChapterIndex = pages[pageIndex].chapterIndex
        if newChapterIndex != currentChapterIndex {
            currentChapterIndex = newChapterIndex
            // 记录章节变更统计
            ReadingDurationTracker.shared.recordChapterChange()
            // 切换章节时立即保存进度，防止 App 被系统杀死后丢失多章阅读记录
            saveProgress()
            // NOTE: 不在章节切换时清理内存缓存。
            // 本地书籍章节始终可从本地文件重新解析，保留内存以支持快速回翻。
            // 即使被清理也能从本地秒加载，无需联网。
        }
        
        let isNearEnd = pageIndex >= pages.count - 5
        let isNearStart = pageIndex <= 3
        
        if isNearEnd || isNearStart {
            scheduleBoundaryLoad()
        }
    }
    
    func scheduleBoundaryLoad() {
        boundaryLoadTask?.cancel()
        boundaryLoadTask = Task { @MainActor in
            await Task.yield()
            guard !Task.isCancelled else { return }
            await loadBoundaryChaptersIfNeeded()
        }
    }
    
    func loadBoundaryChaptersIfNeeded() async {
        var needsRebuild = false
        
        let preloadAhead = 3
        for offset in 1...preloadAhead {
            let nextChapter = currentChapterIndex + offset
            if nextChapter < chapters.count && chapterContents[nextChapter] == nil {
                await loadChapterContent(nextChapter)
                needsRebuild = true
            }
        }
        
        let preloadBehind = 2
        for offset in 1...preloadBehind {
            let prevChapter = currentChapterIndex - offset
            if prevChapter >= 0 && chapterContents[prevChapter] == nil {
                await loadChapterContent(prevChapter)
                needsRebuild = true
            }
        }
        
        if needsRebuild {
            await buildPages(preservePosition: true)
        }
    }
    
    // MARK: - Chapter Cache Trimming
    
    /// 裁剪远离当前章节的**内存**缓存，不影响磁盘持久化。
    ///
    /// 本地书籍的章节内容始终可从本地文件重新解析加载，裁剪内存后回翻无需联网。
    /// 正常阅读流程中不主动调用，仅作为系统内存警告的应急手段保留。
    func trimDistantChapters() async {
        let windowSize = 10
        
        // 缓存条目不多时无需裁剪
        guard chapterContents.count > windowSize * 2 else { return }
        guard !chapters.isEmpty else { return }
        
        let lowerBound = max(0, currentChapterIndex - windowSize)
        let upperBound = min(chapters.count - 1, currentChapterIndex + windowSize)
        let keepRange = lowerBound...upperBound
        
        var trimmedCount = 0
        for key in chapterContents.keys where !keepRange.contains(key) {
            chapterContents.removeValue(forKey: key)
            chapterPages.removeValue(forKey: key)
            trimmedCount += 1
        }
        
        if trimmedCount > 0 {
            Logger.debug("本地阅读器清理远端章节缓存: 移除 \(trimmedCount) 章, 保留范围 \(lowerBound)...\(upperBound)", module: .reader)
            await buildPages(preservePosition: true)
        }
    }
    
    func refreshCurrentChapter() async {
        let index = currentChapterIndex
        guard index >= 0 && index < chapters.count else { return }

        guard let content = await loadProcessedChapterText(index) else { return }
        chapterContents[index] = content
        chapterPages.removeValue(forKey: index)
        if settings.pageMode == .verticalScroll {
            webViewSettingsVersion &+= 1
            await preloadAdjacentChapters()
            return
        }
        await buildPages(preservePosition: true)
        await preloadAdjacentChapters()
    }
    
    func jumpToChapter(
        _ chapterIndex: Int,
        coordinateReadAloud: Bool = true
    ) async {
        guard chapterIndex >= 0 && chapterIndex < chapters.count else { return }
        if settings.pageMode == .verticalScroll {
            await webViewJumpToChapter(chapterIndex)
            return
        }
        if coordinateReadAloud, isAnySpeaking || isAnyPaused {
            readAloudCoordinator.changeChapter(by: chapterIndex - currentChapterIndex)
            return
        }
        
        preloadTask?.cancel()
        preloadTask = nil
        boundaryLoadTask?.cancel()
        boundaryLoadTask = nil
        postJumpBuildTask?.cancel()
        postJumpBuildTask = nil
        currentChapterIndex = chapterIndex
        
        if chapterContents[chapterIndex] == nil {
            isLoadingChapter = true
            await loadChapterContent(chapterIndex)
            guard !Task.isCancelled, currentChapterIndex == chapterIndex else {
                isLoadingChapter = false
                return
            }
            await buildPages()
            isLoadingChapter = false
            guard !Task.isCancelled, currentChapterIndex == chapterIndex else { return }
            
            if let firstPageIndex = chapterPageMeta[chapterIndex]?.start {
                currentPageIndex = firstPageIndex
            }
            
            await preloadAdjacentChapters()
            guard !Task.isCancelled, currentChapterIndex == chapterIndex else { return }
            postJumpBuildTask = Task { @MainActor [weak self] in
                guard let self, !Task.isCancelled, self.currentChapterIndex == chapterIndex else { return }
                await self.buildPages(preservePosition: true)
            }
        } else {
            if let firstPageIndex = chapterPageMeta[chapterIndex]?.start {
                currentPageIndex = firstPageIndex
            }
        }
    }
    
    func saveProgress() {
        if settings.pageMode == .verticalScroll {
            saveWebViewScrollProgressNow()
            return
        }

        // 立即保存时取消待执行的防抖保存，避免重复写入
        debouncedSaveTask?.cancel()
        debouncedSaveTask = nil
        
        guard currentChapterIndex >= 0 && currentChapterIndex < chapters.count else { return }
        let chapterPageIndex = pages[safe: currentPageIndex]?.pageIndex ?? 0
        localBookService.saveReadingProgress(
            book: book,
            chapterIndex: currentChapterIndex,
            position: Double(chapterPageIndex)
        )
        
        // 增量保存阅读统计
        ReadingDurationTracker.shared.saveIncremental()
        ListeningDurationTracker.shared.saveIncremental()
    }
    
    /// 防抖保存进度：翻页后 3 秒无新翻页则自动保存，精确到页
    func scheduleDebouncedSave() {
        debouncedSaveTask?.cancel()
        debouncedSaveTask = Task { @MainActor [weak self] in
            try? await RuntimeSleep.sleep(for: .seconds(3))
            guard !Task.isCancelled, let self else { return }
            self.saveProgress()
        }
    }
    
    // MARK: - Read Aloud

    func toggleSpeech() {
        guard settings.pageMode != .verticalScroll else {
            ReaderSpeechSupport.showVerticalScrollUnsupportedToast()
            return
        }
        readAloudCoordinator.toggle(owner: self)
    }

    func stopSpeech() {
        readAloudCoordinator.stop(owner: self)
    }

    func commitPageTurn(_ commit: ReaderPageCommit) {
        guard commit.shouldApply(currentIndex: currentPageIndex, pageCount: pages.count) else { return }
        ReadingDurationTracker.shared.recordPageTurn(charCount: commit.characterCount)
        syncSpeechForPageChange(to: commit.index)
    }

    func handleSliderPageChange(_ newIndex: Int) {
        syncSpeechForPageChange(to: newIndex)
    }

    func syncSpeechForPageChange(to newIndex: Int) {
        guard pages.indices.contains(newIndex) else { return }
        currentPageIndex = newIndex
        updateCurrentChapter(from: newIndex)
        readAloudCoordinator.seekToCurrentPage(owner: self)
    }

    var readAloudPages: [PageData] { pages }
    var readAloudCurrentPageIndex: Int { currentPageIndex }
    var readAloudMetadata: ReadAloudMetadata {
        ReadAloudMetadata(
            bookFingerprint: book.fileName,
            bookName: book.title,
            author: book.author,
            chapterName: pages[safe: currentPageIndex]?.chapterTitle ?? "",
            coverURL: nil
        )
    }

    func readAloudShow(location: ReadAloudLocation) {
        guard let absoluteIndex = pages.firstIndex(where: {
            $0.chapterIndex == location.chapterIndex && $0.pageIndex == location.pageIndex
        }) else { return }
        if absoluteIndex != currentPageIndex {
            let charCount = pages[safe: absoluteIndex]?.charCount ?? 0
            ReadingDurationTracker.shared.recordPageTurn(charCount: charCount)
            currentPageIndex = absoluteIndex
            updateCurrentChapter(from: absoluteIndex)
        }
    }

    func readAloudSaveProgress() {
        saveProgress()
    }

    func readAloudAdvanceChapter() async -> ReadAloudChapterAdvanceResult {
        if TtsSleepTimer.shared.consumeChapterEndIfNeeded() { return .stopped }
        let nextChapter = currentChapterIndex + 1
        guard nextChapter < chapters.count else { return .reachedEnd }
        await jumpToChapter(nextChapter, coordinateReadAloud: false)
        guard let page = pages[safe: currentPageIndex],
              page.chapterIndex == nextChapter,
              ReadAloudQueueBuilder.isReadable(page) else {
            let chapterName = chapters[safe: nextChapter]?.title ?? "第 \(nextChapter + 1) 章"
            return .failed(message: "下一章加载失败：\(chapterName)")
        }
        return .advanced
    }

    func readAloudChangeChapter(by offset: Int) async -> ReadAloudChapterChangeResult {
        let target = currentChapterIndex + offset
        guard target >= 0, target < chapters.count else { return .outOfBounds }
        await jumpToChapter(target, coordinateReadAloud: false)
        guard currentChapterIndex == target,
              let page = pages[safe: currentPageIndex],
              page.chapterIndex == target,
              ReadAloudQueueBuilder.isReadable(page) else {
            let chapterName = chapters[safe: target]?.title ?? "第 \(target + 1) 章"
            return .failed(message: "章节加载失败：\(chapterName)")
        }
        return .changed
    }

    func readAloudSessionDidFinish() {
        Logger.info("本地书朗读完成（已到最后一章）", module: .reader)
    }
}
