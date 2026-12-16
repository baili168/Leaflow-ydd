import SwiftUI

// MARK: - Chapter Navigation

extension ReaderViewModel {
    
    /// 页码变化时的统一处理入口（从 View 的 .onChange 调用）
    @discardableResult
    func onPageIndexChanged(from oldIndex: Int, to newIndex: Int) -> Bool {
        ReaderPageDebug.logDisplay(
            event: "readerVM.onPageIndexChanged",
            index: newIndex,
            pages: pages,
            extra: "old=\(oldIndex) speaking=\(isAnySpeaking ? 1 : 0) lastPageIndex=\(lastPageIndex)"
        )
        if chapterStore.consumePendingLogicalPageRebase(oldIndex: oldIndex, newIndex: newIndex) {
            lastPageMoveWasBackward = false
            lastPageMoveWasForward = false
            lastPageIndex = newIndex
            updateCurrentChapter(from: newIndex)
            syncChapterLoadingIndicatorWithVisiblePage()
            ReaderPageDebug.logDisplay(
                event: "readerVM.onPageIndexChanged.logicalRebase",
                index: newIndex,
                pages: pages,
                extra: "old=\(oldIndex)"
            )
            return false
        }
        lastPageMoveWasBackward = newIndex < lastPageIndex
        lastPageMoveWasForward = newIndex > lastPageIndex
        lastPageIndex = newIndex
        
        updateCurrentChapter(from: newIndex)
        
        // 防抖保存：翻页后 3 秒无新翻页则自动保存进度（精确到页）
        scheduleDebouncedSave()
        
        // 当前页是加载占位页时，如果该章节未缓存在磁盘则显示指示条
        // ★ 已有磁盘缓存的章节跳过指示条，避免从缓存加载时闪一下"正在加载"
        if let page = pages[safe: newIndex], page.isLoadingPlaceholder {
            if chapterCache.isChapterCached(bookUrl: chapterCacheKey, chapterIndex: page.chapterIndex) {
                clearChapterLoadingIndicator(for: page.chapterIndex)
            } else if !isBlockingOperationInProgress {
                let name = chapters[safe: page.chapterIndex]?.name ?? ""
                showChapterLoadingIndicator(for: page.chapterIndex, message: "正在加载 『\(name)』…")
            }
        } else {
            syncChapterLoadingIndicatorWithVisiblePage()
        }
        
        preloadAdjacentChapters()
        return true
    }

    func onVisiblePageIndicesChanged(_ indices: [Int]) {
        guard !indices.isEmpty else { return }
        for index in indices where index != currentPageIndex {
            guard let page = pages[safe: index] else { continue }
            if page.isLoadingPlaceholder {
                let chapterIndex = page.chapterIndex
                guard backgroundLoadTasks[chapterIndex] == nil else { continue }
                backgroundLoadTasks[chapterIndex] = Task { @MainActor [weak self] in
                    guard let self else { return }
                    defer { self.backgroundLoadTasks.removeValue(forKey: chapterIndex) }
                    guard !Task.isCancelled else { return }
                    await self.triggerPlaceholderLoad(chapterIndex: chapterIndex)
                }
            } else if page.isErrorPlaceholder {
                continue
            }
        }

        if let maxVisible = indices.max(), maxVisible >= pages.count - 3 {
            scheduleBoundaryLoad()
        }

        if let minVisible = indices.min(),
           minVisible <= 1,
           pages[safe: minVisible]?.pageIndex == 0 {
            scheduleBoundaryLoad(loadPrevious: true)
        }
    }

    func activateCurrentVisiblePages(_ indices: [Int]? = nil, reason: String) {
        guard !pages.isEmpty else { return }
        guard pages.indices.contains(currentPageIndex) else { return }

        let visibleIndices = normalizedVisiblePageIndices(indices)
        ReaderPageDebug.logDisplay(
            event: "readerVM.visiblePagesActivated",
            index: currentPageIndex,
            pages: pages,
            extra: "reason=\(reason) visible=\(visibleIndices)"
        )

        syncChapterLoadingIndicatorWithVisiblePage()
        onVisiblePageIndicesChanged(visibleIndices)
    }

    private func normalizedVisiblePageIndices(_ indices: [Int]?) -> [Int] {
        let rawIndices: [Int]
        if let indices, !indices.isEmpty {
            rawIndices = indices
        } else {
            rawIndices = [currentPageIndex]
        }
        let validIndices = rawIndices
            .map { min(max($0, 0), pages.count - 1) }
            .filter { pages.indices.contains($0) }
        return Array(Set(validIndices)).sorted()
    }

    func isCurrentVisibleLoadingPlaceholderPending() -> Bool {
        guard let page = pages[safe: currentPageIndex],
              page.isLoadingPlaceholder else {
            return false
        }
        return chapterContents[page.chapterIndex]?.isLoading == true
    }
    
    func updateCurrentChapter(from pageIndex: Int) {
        guard pageIndex >= 0 && pageIndex < pages.count else { return }
        let currentPage = pages[pageIndex]
        let newChapterIndex = currentPage.chapterIndex
        if newChapterIndex != currentChapterIndex {
            currentChapterIndex = newChapterIndex
            // 记录章节变更统计
            ReadingDurationTracker.shared.recordChapterChange()
            // 切换章节时仍由 onPageIndexChanged 的防抖保存落盘，避免滚动边界抖动时反复写书架。

            // 段评与正文在同一趟解析里产出（与参考项目一致），正文定型后不再回填改写，
            // 因此这里不做任何段评补拉。
            // NOTE: 不在章节切换时清理内存缓存。
            // 章节内容已由 ChapterCacheService 持久化到磁盘，内存中保留全部已加载章节
            // 以支持快速回翻。即使内存被清理，回翻时也能从磁盘缓存秒加载，无需联网。
            // 换源时由 handleSourceChanged() 一次性清空内存+磁盘缓存。
        }

        if consumeAutoLoadSuppressionIfNeeded(newIndex: pageIndex) {
            lastPageMoveWasBackward = false
            lastPageMoveWasForward = false
            return
        }

        if currentPage.isErrorPlaceholder {
            if lastPageMoveWasForward {
                let nextChapter = newChapterIndex + 1
                if nextChapter < chapters.count {
                    boundaryLoadTask?.cancel()
                    boundaryLoadTask = Task { await insertLoadingAndLoad(chapterIndex: nextChapter) }
                }
            } else if lastPageMoveWasBackward {
                let prevChapter = newChapterIndex - 1
                if prevChapter >= 0 {
                    boundaryLoadTask?.cancel()
                    boundaryLoadTask = Task { await insertLoadingAndLoad(chapterIndex: prevChapter) }
                }
            }
            return
        }
        
        if currentPage.isLoadingPlaceholder {
            // ★ 记录回翻方向：加载完成后应跳到该章节的最后一页而非首页
            if lastPageMoveWasBackward {
                pendingJumpToLastPageChapter = newChapterIndex
            } else {
                pendingJumpToLastPageChapter = nil
            }
            // ★ 对已有磁盘缓存的章节，不显示加载指示器（避免从缓存加载时闪一下"正在加载"）
            let isCached = chapterCache.isChapterCached(bookUrl: chapterCacheKey, chapterIndex: newChapterIndex)
            Logger.debug(
                "[ReaderTrace] visiblePlaceholder \(debugPageLabel(at: pageIndex)) cached=\(isCached ? 1 : 0) state=\(debugChapterStateLabel(newChapterIndex)) forward=\(lastPageMoveWasForward ? 1 : 0) backward=\(lastPageMoveWasBackward ? 1 : 0)",
                module: .reader
            )
            let indicator: String? = isCached ? nil : "正在加载 『\(chapters[safe: newChapterIndex]?.name ?? "")』…"
            loadChapterInBackground(newChapterIndex, indicatorMessage: indicator)
            return
        }
        
        let isNearEnd = pageIndex >= pages.count - 3
        let isAtEnd = pageIndex >= pages.count - 1

        if lastPageMoveWasForward, isAtEnd {
            scheduleBoundaryLoad()
        } else if lastPageMoveWasForward, isNearEnd {
            scheduleBoundaryLoad()
        } else if lastPageMoveWasBackward, currentPage.pageIndex == 0 {
            scheduleBoundaryLoad(loadPrevious: true)
        }
    }

    func scheduleBoundaryLoad(loadPrevious: Bool = false) {
        boundaryLoadTask?.cancel()
        boundaryLoadTask = Task { @MainActor in
            await Task.yield()
            guard !Task.isCancelled else { return }
            if loadPrevious {
                await loadPreviousChapterIfNeeded()
            } else {
                await loadBoundaryChaptersIfNeeded()
            }
        }
    }
    
    func loadBoundaryChaptersIfNeeded() async {
        guard !isCurrentVisibleLoadingPlaceholderPending() else { return }
        let visibleChapter = pages[safe: currentPageIndex]?.chapterIndex ?? currentChapterIndex
        let nextChapter = visibleChapter + 1
        guard nextChapter < chapters.count,
              chapterContents[nextChapter] == nil
                || chapterContents[nextChapter]?.isLoading == true
                || chapterContents[nextChapter]?.isError == true
                || loadedChapterNeedsPagination(nextChapter)
                || failedChapterIndices.contains(nextChapter)
        else { return }

        await ensureBoundaryLoadingPlaceholder(chapterIndex: nextChapter, reason: "forward")
        let indicator = chapterCache.isChapterCached(bookUrl: chapterCacheKey, chapterIndex: nextChapter)
            ? nil
            : "正在加载 『\(chapters[safe: nextChapter]?.name ?? "")』…"
        loadChapterInBackground(nextChapter, indicatorMessage: indicator)
    }

    func loadPreviousChapterIfNeeded() async {
        guard !isCurrentVisibleLoadingPlaceholderPending() else { return }
        let visibleChapter = pages[safe: currentPageIndex]?.chapterIndex ?? currentChapterIndex
        let prevChapter = visibleChapter - 1
        guard prevChapter >= 0,
              chapterContents[prevChapter] == nil
                || chapterContents[prevChapter]?.isLoading == true
                || chapterContents[prevChapter]?.isError == true
                || loadedChapterNeedsPagination(prevChapter)
                || failedChapterIndices.contains(prevChapter)
        else { return }

        await ensureBoundaryLoadingPlaceholder(chapterIndex: prevChapter, reason: "backward")
        let indicator = chapterCache.isChapterCached(bookUrl: chapterCacheKey, chapterIndex: prevChapter)
            ? nil
            : "正在加载 『\(chapters[safe: prevChapter]?.name ?? "")』…"
        loadChapterInBackground(prevChapter, indicatorMessage: indicator)
    }

    @discardableResult
    private func ensureBoundaryLoadingPlaceholder(chapterIndex: Int, reason: String) async -> Bool {
        guard chapterIndex >= 0, chapterIndex < chapters.count else { return false }
        if chapterContents[chapterIndex]?.isLoaded == true { return false }

        let hasLoadingPlaceholder = chapterPages[chapterIndex]?.contains { $0.isLoadingPlaceholder } == true
        if hasLoadingPlaceholder {
            if chapterPageMeta[chapterIndex] == nil {
                await mergePages(preservePosition: true)
            }
            return true
        }

        if chapterContents[chapterIndex]?.isError == true || failedChapterIndices.contains(chapterIndex) {
            chapterStore.forgetChapter(chapterIndex)
        }

        let title = chapters[safe: chapterIndex]?.name ?? "章节"
        chapterStore.markLoading(chapterIndex: chapterIndex, title: title, installPlaceholderPage: true)
        Logger.debug(
            "[ReaderTrace] boundary placeholder inserted reason=\(reason) ch\(chapterIndex) visible=\(debugVisiblePageLabel())",
            module: .reader
        )
        await mergePages(preservePosition: true)
        return true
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

        // 跳章属于显式导航，先取消旧的预加载/回填/重建任务，避免旧任务稍后回写 pages
        // 把刚跳转过去的目标章节又覆盖回去，表现为当前会话卡在 loading，重进后才从缓存恢复。
        let canUsePublishedPages = !isRenderRebuildPending && !settings.needsRepagination && paginationFailure == nil
        cancelAllTasks()
        isPreloadEnabled = true

        currentChapterIndex = chapterIndex
        defer {
            if currentChapterIndex == chapterIndex,
               let visibleChapter = pages[safe: currentPageIndex]?.chapterIndex,
               visibleChapter != chapterIndex {
                currentChapterIndex = visibleChapter
            }
        }
        // 清除回翻待跳转标记，防止 buildPages 中被消费导致跳到错误位置
        pendingJumpToLastPageChapter = nil

        let targetState = chapterContents[chapterIndex]
        let targetHasFailed = failedChapterIndices.contains(chapterIndex)
        let needsLoad = targetState == nil
            || targetState?.isLoading == true
            || targetHasFailed
        Logger.debug(
            "[ReaderTrace] jumpToChapter ch\(chapterIndex) state=\(debugChapterStateLabel(chapterIndex)) needsLoad=\(needsLoad ? 1 : 0) failed=\(targetHasFailed ? 1 : 0) inflight=\(inFlightChapterLoads[chapterIndex] == nil ? 0 : 1)",
            module: .reader
        )

        if needsLoad {
            if targetHasFailed {
                chapterStore.forgetChapter(chapterIndex)
            }
            
            // ★ 优先从磁盘缓存加载（跳章到之前读过的章节时避免闪加载占位页）
            let isCached = chapterCache.isChapterCached(bookUrl: chapterCacheKey, chapterIndex: chapterIndex)
            if isCached {
                // 从磁盘缓存直接加载内容，不显示占位页
                await loadChapterContent(chapterIndex)
                guard !Task.isCancelled, currentChapterIndex == chapterIndex else { return }
                await buildPages(centerChapter: chapterIndex)
                guard !Task.isCancelled, pages[safe: currentPageIndex]?.chapterIndex == chapterIndex else { return }
                preloadAdjacentChapters()
            } else {
                let chapterTitle = chapters[chapterIndex].name
                showChapterLoadingIndicator(for: chapterIndex, message: "正在加载 『\(chapterTitle)』…")
                chapterStore.markLoading(chapterIndex: chapterIndex, title: chapterTitle, installPlaceholderPage: true)
                await buildPages(centerChapter: chapterIndex)
                guard !Task.isCancelled, pages[safe: currentPageIndex]?.chapterIndex == chapterIndex else {
                    clearChapterLoadingIndicator(for: chapterIndex)
                    return
                }
                
                loadChapterInBackground(chapterIndex, indicatorMessage: "正在加载 『\(chapterTitle)』…")
            }
        } else {
            if canUsePublishedPages,
               let firstPageIndex = chapterPageMeta[chapterIndex]?.start,
               let firstPage = chapterPages[chapterIndex]?.first,
               firstPage.webDocument != nil,
               pages[safe: firstPageIndex]?.hasSameRenderableState(as: firstPage) == true {
                pageBuildGeneration &+= 1
                armAutoLoadSuppression(for: firstPageIndex, reason: "jumpToChapter.published")
                currentPageIndex = firstPageIndex
                return
            }

            await buildPages(centerChapter: chapterIndex)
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
        let chapter = chapters[currentChapterIndex]
        let chapterPageIndex = pages[safe: currentPageIndex]?.pageIndex ?? 0

        Logger.debug("保存阅读进度: 章节\(currentChapterIndex), 标题: \(chapter.name), 页面: \(chapterPageIndex)", module: .reader)

        bookService.saveReadProgress(
            book: book,
            chapterIndex: currentChapterIndex,
            chapterTitle: chapter.name,
            position: Double(chapterPageIndex),
            totalChapters: chapters.count
        )

        // 增量保存阅读统计（防止 App 崩溃丢失数据，也让语音朗读的统计及时写入）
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
    
    // MARK: - Change Source
    
    func handleSourceChanged(newBook: Book) {
        let savedIndex = self.currentChapterIndex
        let oldBookCacheKey = self.book.chapterCacheKey
        
        self.loadError = nil
        
        // 取消所有进行中的任务，防止与新加载竞态
        cancelAllTasks()
        isPreloadEnabled = true
        
        var task: Task<Void, Never>?
        task = Task {
            defer {
                if sourceChangeTask == task {
                    sourceChangeTask = nil
                }
            }
            // 换源并获取更新后的书籍（含保留的封面、进度等）
            let updatedBook = bookService.changeBookSource(oldBook: self.book, newBook: newBook) ?? newBook
            
            chapterCache.clearCache(bookUrl: oldBookCacheKey)
            
            self.book = updatedBook
            self.chapters = []
            self.chapterStore.clearAllChapters()
            self.chapterStore.resetRenderState()
            
            await loadBookWithProgress(savedIndex, prepareBookInfoBeforeSourceParse: false)
            guard !Task.isCancelled else { return }
            if self.currentBookSource != nil {
                self.scheduleBookInfoIfNeeded()
            }
        }
        sourceChangeTask = task
    }
}
