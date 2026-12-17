import SwiftUI

private struct ReaderChapterLoadTimeoutError: LocalizedError {
    let seconds: TimeInterval

    var errorDescription: String? {
        "章节加载超时（\(Int(seconds.rounded(.up)))秒）"
    }
}

func validatedReaderDisplayText(
    processedText: String,
    fallbackText: String,
    comments: [ParagraphComment]?,
    chapterIndex: Int? = nil,
    reason: String
) -> String {
    guard let comments, !comments.isEmpty else { return processedText }

    let processedMarkerCount = processedText.reduce(into: 0) { count, character in
        if character == "\u{200B}" { count += 1 }
    }
    guard processedMarkerCount != comments.count else { return processedText }

    let fallbackMarkerCount = fallbackText.reduce(into: 0) { count, character in
        if character == "\u{200B}" { count += 1 }
    }
    guard fallbackMarkerCount == comments.count else {
        Logger.warning(
            "[PARA-CMT-DISPLAY-GUARD] keep processed text despite mismatch reason=\(reason) ch=\(chapterIndex ?? -1) processedMarkers=\(processedMarkerCount) fallbackMarkers=\(fallbackMarkerCount) comments=\(comments.count)",
            module: .reader
        )
        return processedText
    }

    Logger.warning(
        "[PARA-CMT-DISPLAY-GUARD] fallback to unmodified text reason=\(reason) ch=\(chapterIndex ?? -1) processedMarkers=\(processedMarkerCount) fallbackMarkers=\(fallbackMarkerCount) comments=\(comments.count)",
        module: .reader
    )
    return fallbackText
}

// MARK: - Data Loading

extension ReaderViewModel {
    
    func loadBook(needRefresh: Bool = false, allowsCancellation: Bool = false) async {
        await loadBookWithProgress(nil, needRefresh: needRefresh, allowsCancellation: allowsCancellation)
    }
    
    func loadBookWithProgress(
        _ savedProgress: Int?,
        needRefresh: Bool = false,
        allowsCancellation: Bool = false,
        prepareBookInfoBeforeSourceParse: Bool = true,
        cacheOnly: Bool = false
    ) async {
        Logger.info("开始加载书籍: \(book.bookname)", module: .reader)
        let overallStart = CFAbsoluteTimeGetCurrent()

        isPreloadEnabled = true
        
        // ★ 先检查缓存状态，决定是否显示加载指示器
        chapterCache.updateBookMapping(bookUrl: chapterCacheKey)
        loadedChapterIndices = chapterCache.getCachedChapterIndices(bookUrl: chapterCacheKey)
        
        let targetChapter = savedProgress
            ?? (settings.pageMode == .verticalScroll ? book.webViewScrollProgress?.chapterIndex : nil)
            ?? book.durChapterIndex
            ?? 0
        let hasCachedList = !needRefresh && chapterCache.hasChapterListCache(bookUrl: chapterCacheKey)
        let hasCachedContent = !needRefresh && chapterCache.isChapterCached(bookUrl: chapterCacheKey, chapterIndex: targetChapter)
        isRestoringCachedBook = hasCachedList && hasCachedContent
        defer { isRestoringCachedBook = false }
        guard !cacheOnly || isRestoringCachedBook else { return }
        Logger.debug(
            "[ReaderTrace] loadBook target=ch\(targetChapter) needRefresh=\(needRefresh ? 1 : 0) listCache=\(hasCachedList ? 1 : 0) contentCache=\(hasCachedContent ? 1 : 0) loadedIndices=\(loadedChapterIndices.count) \(debugPersistentSourceStateSummary())",
            module: .reader
        )
        
        if hasCachedList && hasCachedContent {
            // ★ 章节列表和当前章节内容均有缓存，跳过加载指示器，避免给用户"重新获取"的感知
            clearLoadingIndicator()
            Logger.debug("缓存命中，跳过加载指示器", module: .reader)
        } else {
            showOperationLoadingIndicator("正在加载…", canCancel: allowsCancellation)
            pages = [PageData(
                chapterIndex: 0,
                pageIndex: 0,
                content: "",
                chapterTitle: "",
                isFirstPageOfChapter: true,
                chapterTotalPages: 1,
                isLoadingPlaceholder: true
            )]
            chapterPageMeta = [0: (start: 0, end: 0, count: 1)]
        }

        if prepareBookInfoBeforeSourceParse,
           shouldPrepareBookInfoBeforeSourceParse(needRefresh: needRefresh, hasCachedList: hasCachedList, hasCachedContent: hasCachedContent) {
            loadingIndicatorMessage = "正在加载书籍变量…"
            await runBookInfoIfNeeded()
            guard !Task.isCancelled else { return }
            if loadingIndicatorMessage != nil {
                loadingIndicatorMessage = "正在加载…"
            }
        }
        
        var chapterList: [Chapter]? = nil

        if book.bookSourceUrl != nil {
            if hasCachedList {
                // ★ 有磁盘缓存时直接读取，完全跳过 BookService 的网络路径，
                //   避免网络不可用/冷却期等状态导致缓存的章节列表被误判为失败。
                chapterList = await chapterCache.getChapterList(bookUrl: chapterCacheKey)
                Logger.debug("章节列表直接使用磁盘缓存: \(chapterList?.count ?? 0) 章", module: .reader)
            } else {
                Logger.debug("开始获取章节列表...", module: .reader)
                let listStart = CFAbsoluteTimeGetCurrent()
                chapterList = await bookService.getChapterList(for: book, needRefresh: needRefresh)
                let listElapsed = CFAbsoluteTimeGetCurrent() - listStart
                Logger.debug("章节列表获取完成: \(chapterList?.count ?? 0) 章, 耗时 \(String(format: "%.1f", listElapsed))s", module: .reader)
            }
        } else {
            chapterList = await chapterCache.getChapterList(bookUrl: chapterCacheKey)
            Logger.debug("无配置信息，尝试从缓存读取章节列表", module: .reader)
        }
        
        guard !Task.isCancelled else { return }
        
        if let chapterList = chapterList {
            if ProcessInfo.processInfo.environment["LEAFLOW_UI_DIAGNOSTICS"] == "1" {
                NSLog("LeaflowUIFlow ReaderLoad chapters-ready count=%ld current=%ld target=%ld cacheList=%d cacheContent=%d",
                      chapterList.count, currentChapterIndex, targetChapter, hasCachedList ? 1 : 0, hasCachedContent ? 1 : 0)
            }
            if chapterList.isEmpty {
                guard !cacheOnly else { return }
                Logger.warning("章节列表为空", module: .reader)
                loadError = "未能获取章节列表，此配置可能不可用"
                clearOperationLoadingIndicator()
                return
            }
            
            Logger.debug("获取到 \(chapterList.count) 个章节", module: .reader)
            chapters = chapterList
            
            var savedPageInChapter: Int? = nil
            var savedChapterProgress: Double? = nil
            if let progress = savedProgress {
                currentChapterIndex = min(progress, chapterList.count - 1)
            } else if settings.pageMode == .verticalScroll {
                currentChapterIndex = min(
                    max(book.webViewScrollProgress?.chapterIndex ?? book.durChapterIndex ?? 0, 0),
                    chapterList.count - 1
                )
                webViewScrollProgress = book.webViewScrollProgress ?? fallbackWebViewScrollProgress(chapterIndex: currentChapterIndex)
            } else if let savedIndex = book.durChapterIndex {
                currentChapterIndex = savedIndex
                if let pos = book.durChapterPos {
                    if book.webViewScrollProgress?.chapterIndex == savedIndex, pos >= 0, pos <= 1 {
                        savedChapterProgress = pos
                    } else {
                        savedPageInChapter = Int(pos)
                    }
                }
            }
            
            Logger.debug("开始加载章节内容: 第\(currentChapterIndex + 1)章 / 共\(chapterList.count)章", module: .reader)
            if ProcessInfo.processInfo.environment["LEAFLOW_UI_DIAGNOSTICS"] == "1" {
                let chapter = chapterList[safe: currentChapterIndex]
                NSLog("LeaflowUIFlow ReaderLoad request-content index=%ld count=%ld volume=%d url=%@",
                      currentChapterIndex, chapterList.count, chapter?.isVolumeHeader == true ? 1 : 0,
                      chapter?.url ?? "missing")
            }
            let contentStart = CFAbsoluteTimeGetCurrent()
            
            if cacheOnly {
                await performLoadChapterContent(currentChapterIndex, forceRefresh: false, cacheOnly: true)
            } else {
                await loadChapterContent(currentChapterIndex)
            }
            
            guard !Task.isCancelled else { return }
            
            let contentElapsed = CFAbsoluteTimeGetCurrent() - contentStart
            let hasContent = chapterContents[currentChapterIndex]?.isLoadedNonEmpty ?? false
            guard !cacheOnly || hasContent else { return }
            Logger.debug("章节内容加载完成: \(hasContent ? "成功" : "失败"), 耗时 \(String(format: "%.1f", contentElapsed))s", module: .reader)
            
            if !hasContent {
                Logger.warning("章节内容加载失败，进入阅读界面显示错误页", module: .reader)
            }

            if settings.pageMode == .verticalScroll {
                pages = []
                chapterPageMeta = [:]
                let overallElapsed = CFAbsoluteTimeGetCurrent() - overallStart
                Logger.info("WebView 竖滚书籍加载完成，当前章节 \(currentChapterIndex), 总耗时 \(String(format: "%.1f", overallElapsed))s", module: .reader)
                clearOperationLoadingIndicator()
                webViewPreloadAdjacentChapters(around: currentChapterIndex)
                return
            }
            
            isBuildingPages = true
            // 初始进入时 pages 里仍可能是全局 loading 占位页，不能拿它的 chapterIndex 当分页中心。
            await buildPages(
                centerChapter: currentChapterIndex,
                savedPageInChapter: savedPageInChapter,
                savedChapterProgress: savedChapterProgress
            )
            await finishExternalPageBuildAndDrainPendingRebuilds(reason: "loadBook.initialBuild")
            
            guard !Task.isCancelled else { return }
            
            let overallElapsed = CFAbsoluteTimeGetCurrent() - overallStart
            Logger.info("书籍加载完成，共 \(pages.count) 页, 总耗时 \(String(format: "%.1f", overallElapsed))s", module: .reader)
            
            clearOperationLoadingIndicator()
            guard !cacheOnly else { return }
            await syncVisiblePlaceholderIfNeeded(reason: "loadBook.afterBuild")
            
            Logger.debug("初始化完成，触发预加载并激活当前可见页, currentChapterIndex=\(currentChapterIndex)", module: .reader)
            preloadAdjacentChapters()
            activateCurrentVisiblePages(reason: "loadBook.afterBuild")
        } else {
            guard !cacheOnly else { return }
            Logger.warning("获取章节列表失败", module: .reader)
            if book.bookSourceUrl == nil {
                loadError = "书籍没有缓存数据，需要连接服务器后打开一次"
            } else {
                loadError = "获取章节列表失败，请检查网络或尝试其他配置"
            }
            clearOperationLoadingIndicator()
        }
    }

    private func debugPersistentSourceStateSummary() -> String {
        let sourceKey = book.bookSourceUrl ?? "none"
        let host = book.bookSourceUrl.flatMap(URL.init(string:))?.host ?? "-"
        return "sourceKey=\(String(sourceKey.suffix(24))) host=\(host)"
    }

    private func shouldPrepareBookInfoBeforeSourceParse(needRefresh: Bool, hasCachedList: Bool, hasCachedContent: Bool) -> Bool {
        guard needRefresh || !hasCachedList || !hasCachedContent else { return false }
        guard !bookService.hasCompletedBookInfo(for: book) else { return false }
        guard let source = currentBookSource else { return false }
        return source.ruleBookInfo != nil || source.ruleSearch != nil
    }

    /// Runs optional replace rules on verbatim upstream text, then derives in-memory render comments
    /// via `LegadoImgTagParser.extractRenderComments(from:)` right before rendering.
    private func prepareRenderChapterContent(
        rawVerbatim: String,
        chapterIndex: Int
    ) async -> (displayText: String, comments: [ParagraphComment]?) {
        var processed = rawVerbatim
        if book.isReplaceRuleEnabled {
            processed = await replaceService.processChapterContentAsync(
                rawContent: rawVerbatim,
                book: book,
                chapter: chapters[safe: chapterIndex],
                useReplace: true
            )
        }
        let extracted = LegadoImgTagParser.extractRenderComments(from: processed)
        return (extracted.displayText, extracted.comments.isEmpty ? nil : extracted.comments)
    }

    private func logChapterCacheProbe(reason: String, chapterIndex: Int) async {
        let cachedContent = await chapterCache.getChapterContent(bookUrl: chapterCacheKey, chapterIndex: chapterIndex)
        let cachedComments = await chapterCache.getChapterComments(bookUrl: chapterCacheKey, chapterIndex: chapterIndex)
        Logger.debug(
            "[ReaderTrace] \(reason) ch\(chapterIndex) cacheHit=\(cachedContent == nil ? 0 : 1) chars=\(cachedContent?.count ?? 0) comments=\(cachedComments?.count ?? 0) loadedIndex=\(loadedChapterIndices.contains(chapterIndex) ? 1 : 0) \(debugPersistentSourceStateSummary())",
            module: .reader
        )
    }

    private func loadValidatedCachedChapter(chapterIndex: Int) async -> (content: String, comments: [ParagraphComment]?, readerAccessURL: String?)? {
        await chapterCache.loadChapterPayload(bookUrl: chapterCacheKey, chapterIndex: chapterIndex)
    }

    private func updateReaderAccessURL(_ url: String?, for chapterIndex: Int) {
        let trimmed = url?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let trimmed, BrowserHelper.canOpen(trimmed) {
            chapterReaderAccessURLs[chapterIndex] = trimmed
        } else {
            chapterReaderAccessURLs.removeValue(forKey: chapterIndex)
        }
    }

    private func chapterLoadAttemptTimeout() -> TimeInterval {
        settings.parsingTimeout
    }

    private func loadChapterContentFromSourceWithTimeout(
        sourceUrl: String,
        chapterIndex: Int,
        forceRefresh: Bool
    ) async throws -> ChapterContent? {
        let timeout = chapterLoadAttemptTimeout()
        let bookService = self.bookService
        let book = self.book
        let chapterListSnapshot = self.chapters
        let operationTask = Task { @MainActor in
            _ = sourceUrl
            if ProcessInfo.processInfo.environment["LEAFLOW_UI_DIAGNOSTICS"] == "1" {
                NSLog("LeaflowUIFlow ReaderLoad bookservice-content index=%ld", chapterIndex)
            }
            return await bookService.getChapterContent(
                for: book,
                index: chapterIndex,
                needRefresh: forceRefresh,
                knownChapters: chapterListSnapshot
            )
        }
        defer {
            operationTask.cancel()
        }
        do {
            return try await sourceService.withTimeout(seconds: timeout, priority: .userInitiated) {
                await operationTask.value
            }
        } catch let error as URLError where error.code == .timedOut {
            throw ReaderChapterLoadTimeoutError(seconds: timeout)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw error
        }
    }

    func syncVisiblePlaceholderIfNeeded(reason: String) async {
        guard let currentPage = pages[safe: currentPageIndex],
              currentPage.isLoadingPlaceholder else {
            syncChapterLoadingIndicatorWithVisiblePage()
            return
        }

        if chapterContents[currentPage.chapterIndex]?.isLoading == true {
            syncChapterLoadingIndicatorWithVisiblePage()
            return
        }

        clearAutoLoadSuppression(reason: "visiblePlaceholder.\(reason)")
        await buildPages(preservePosition: true)
    }
    
    /// 加载章节内容（优先从本地缓存读取，单次尝试，失败由用户手动重试）
    ///
    /// ★ 同章节去重：如果当前章节已有进行中的 load 任务，直接 await 它，
    ///   避免 refresh/preload/boundary/bgLoad 并发清空 chapterPages[index] 形成瞬时空洞。
    ///   forceRefresh 会取消已有任务强制重新加载。
    func loadChapterContent(_ chapterIndex: Int, forceRefresh: Bool = false) async {
        if ProcessInfo.processInfo.environment["LEAFLOW_UI_DIAGNOSTICS"] == "1" {
            NSLog("LeaflowUIFlow ReaderLoad load-content index=%ld force=%d", chapterIndex, forceRefresh ? 1 : 0)
        }
        guard chapterIndex >= 0 && chapterIndex < chapters.count else { return }

        if let existing = inFlightChapterLoads[chapterIndex] {
            if forceRefresh {
                existing.cancel()
                inFlightChapterLoads.removeValue(forKey: chapterIndex)
            } else {
                await existing.value
                return
            }
        }

        let task: Task<Void, Never> = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performLoadChapterContent(chapterIndex, forceRefresh: forceRefresh)
        }
        inFlightChapterLoads[chapterIndex] = task
        defer {
            // ★ 身份校验：只在槽位仍指向"本次"任务时才清除，
            //   否则会误抹掉被 forceRefresh 替换进来的后续任务，
            //   让"同章节去重"退化成两路并发跑，反而造成 .loading 卡死。
            if inFlightChapterLoads[chapterIndex] == task {
                inFlightChapterLoads.removeValue(forKey: chapterIndex)
            }
        }
        await task.value
    }

    /// 加载章节内容的实际实现（与 loadChapterContent 原逻辑一致，仅下沉为私有入口以便同章节去重）
    private func performLoadChapterContent(_ chapterIndex: Int, forceRefresh: Bool, cacheOnly: Bool = false) async {
        if ProcessInfo.processInfo.environment["LEAFLOW_UI_DIAGNOSTICS"] == "1" {
            NSLog("LeaflowUIFlow ReaderLoad perform-content index=%ld force=%d cacheOnly=%d", chapterIndex,
                  forceRefresh ? 1 : 0, cacheOnly ? 1 : 0)
        }
        guard chapterIndex >= 0 && chapterIndex < chapters.count else { return }

        // 检测替换规则是否变更，若变更则清空内存缓存使所有章节重新应用规则
        let currentRulesVersion = replaceService.rulesVersion
        if lastAppliedRulesVersion != currentRulesVersion {
            lastAppliedRulesVersion = currentRulesVersion
            // 清空内存中的章节内容和分页，强制从磁盘缓存重新加载并应用新规则
            // 注意：不清空 loadedChapterIndices，因为磁盘缓存文件仍然存在
            chapterStore.clearAllChapters(keepLoadedIndices: true)
        }
        
        if !forceRefresh, let existingContent = chapterContents[chapterIndex],
           existingContent.isLoaded {
            return
        }
        
        if !forceRefresh, let cachedChapter = await loadValidatedCachedChapter(chapterIndex: chapterIndex) {
            let prepared = await prepareRenderChapterContent(rawVerbatim: cachedChapter.content, chapterIndex: chapterIndex)
            guard !Task.isCancelled else { return }
            chapterStore.markLoaded(chapterIndex: chapterIndex, text: prepared.displayText, comments: prepared.comments)
            updateReaderAccessURL(cachedChapter.readerAccessURL, for: chapterIndex)
            Logger.debug("从缓存读取章节 \(chapterIndex) comments=\(prepared.comments?.count ?? 0)", module: .reader)
            Logger.debug("[ReaderTrace] chapter \(chapterIndex) cache-hit chars=\(cachedChapter.content.count) comments=\(prepared.comments?.count ?? 0) \(debugPersistentSourceStateSummary())", module: .reader)
            let cachedImageTagCount = ReaderInlineImageSupport.imageTagCount(in: prepared.displayText)
            if cachedImageTagCount > 0 {
                Logger.warning(
                    "[ReaderInlineImage] chapter \(chapterIndex) cache-hit tags=\(cachedImageTagCount) chapterUrl=\(chapters[safe: chapterIndex]?.url ?? "-") first=\(ReaderInlineImageSupport.firstTagPreview(in: prepared.displayText) ?? "-")",
                    module: .reader
                )
            }
            return
        }

        guard !cacheOnly else { return }
        if chapterIndex == currentChapterIndex { isRestoringCachedBook = false }
        if forceRefresh {
            await chapterCache.removeChapterContent(bookUrl: chapterCacheKey, chapterIndex: chapterIndex)
            chapterReaderAccessURLs.removeValue(forKey: chapterIndex)
            if chapterContents[chapterIndex]?.isLoaded != true {
                chapterStore.loadedChapterIndices.remove(chapterIndex)
            }
        }
        
        guard let sourceUrl = book.bookSourceUrl else {
            Logger.warning("无配置信息，无法从网络加载章节 \(chapterIndex)", module: .reader)
            let errorText = makeChapterLoadErrorText(rawError: "配置信息缺失", chapterIndex: chapterIndex)
            chapterStore.markFailed(
                chapterIndex: chapterIndex,
                errorText: errorText,
                chapterTitle: chapters[safe: chapterIndex]?.name ?? "章节"
            )
            ensureAdjacentPlaceholders(around: chapterIndex)
            return
        }

        if ProcessInfo.processInfo.environment["LEAFLOW_UI_DIAGNOSTICS"] == "1" {
            NSLog("LeaflowUIFlow ReaderLoad source-content index=%ld url=%@", chapterIndex,
                  chapters[safe: chapterIndex]?.url ?? "missing")
        }

        // ★ 单次尝试：自动重试容易把瞬时错误掩盖成长时间转圈，反而拖慢 UX。
        //   失败后由用户手动点击"重试"按钮触发 forceRefresh 重新加载。
        guard !Task.isCancelled else {
            Logger.debug("章节 \(chapterIndex) 加载被取消，跳过加载", module: .reader)
            return
        }

        var lastError: String = "加载失败"
        let content: ChapterContent?
        do {
            content = try await loadChapterContentFromSourceWithTimeout(
                sourceUrl: sourceUrl,
                chapterIndex: chapterIndex,
                forceRefresh: forceRefresh
            )
        } catch is CancellationError {
            Logger.debug("章节 \(chapterIndex) 加载在 reader 外层超时包装中被取消", module: .reader)
            return
        } catch let error as ReaderChapterLoadTimeoutError {
            lastError = error.errorDescription ?? "章节加载超时"
            Logger.error(
                "[ReaderTrace] chapter \(chapterIndex) outer-timeout=\(Int(error.seconds.rounded(.up)))s source=\(sourceUrl) \(debugPersistentSourceStateSummary())",
                module: .reader
            )
            await logChapterCacheProbe(reason: "outer-timeout", chapterIndex: chapterIndex)
            content = nil
        } catch {
            lastError = error.localizedDescription
            Logger.error(
                "[ReaderTrace] chapter \(chapterIndex) outer-error=\(error)",
                module: .reader
            )
            content = nil
        }

        if let content {
            guard !Task.isCancelled else { return }
            let rawText = content.content
            updateReaderAccessURL(content.readerAccessURL, for: chapterIndex)

            // 缓存单真源原始正文（未经替换净化与段评拆解），确保规则变更后可重新应用
            chapterCache.saveChapterPayload(
                bookUrl: chapterCacheKey,
                chapterIndex: chapterIndex,
                content: rawText,
                comments: nil,
                readerAccessURL: content.readerAccessURL
            )
            Logger.debug(
                "[ReaderTrace] chapter \(chapterIndex) save-cache chars=\(rawText.count) \(debugPersistentSourceStateSummary())",
                module: .reader
            )

            let prepared = await prepareRenderChapterContent(rawVerbatim: rawText, chapterIndex: chapterIndex)
            guard !Task.isCancelled else { return }
            let text = prepared.displayText

            let rawImageTagCount = ReaderInlineImageSupport.imageTagCount(in: rawText)
            let displayImageTagCount = ReaderInlineImageSupport.imageTagCount(in: text)
            if rawImageTagCount > 0 || displayImageTagCount > 0 {
                Logger.warning(
                    "[ReaderInlineImage] chapter \(chapterIndex) source-load rawTags=\(rawImageTagCount) displayTags=\(displayImageTagCount) source=\(sourceUrl) chapterUrl=\(chapters[safe: chapterIndex]?.url ?? "-") first=\(ReaderInlineImageSupport.firstTagPreview(in: text) ?? ReaderInlineImageSupport.firstTagPreview(in: rawText) ?? "-")",
                    module: .reader
                )
            }

            if let mutatedBookVar = content.bookVariable {
                let normalized = mutatedBookVar.isEmpty ? nil : mutatedBookVar
                if book.variable != normalized {
                    book.variable = normalized
                    bookService.updateBook(book)
                }
            }
            if chapterIndex >= 0 && chapterIndex < chapters.count {
                var chapterMutated = false
                if let newTitle = content.chapterTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !newTitle.isEmpty, chapters[chapterIndex].name != newTitle {
                    chapters[chapterIndex].name = newTitle
                    chapterMutated = true
                }
                if let mutatedVar = content.chapterVariable, chapters[chapterIndex].variable != mutatedVar {
                    chapters[chapterIndex].variable = mutatedVar.isEmpty ? nil : mutatedVar
                    chapterMutated = true
                }
                if let mutatedResUrl = content.resourceUrl, !mutatedResUrl.isEmpty, chapters[chapterIndex].resourceUrl != mutatedResUrl {
                    chapters[chapterIndex].resourceUrl = mutatedResUrl
                    chapterMutated = true
                }
                if let mutatedImgUrl = content.imgUrl, !mutatedImgUrl.isEmpty, chapters[chapterIndex].imgUrl != mutatedImgUrl {
                    chapters[chapterIndex].imgUrl = mutatedImgUrl
                    chapterMutated = true
                }
                if let payFlag = content.isPay, chapters[chapterIndex].isPay != payFlag {
                    chapters[chapterIndex].isPay = payFlag
                    chapterMutated = true
                }
                if chapterMutated {
                    chapterCache.saveChapterList(bookUrl: chapterCacheKey, chapters: chapters)
                    LegadoHostEntityStore.updateChapters(bookUrl: book.bookUrl, chapters: chapters)
                }
            }
            chapterStore.markLoaded(chapterIndex: chapterIndex, text: text, comments: prepared.comments)

            if !isPreloadEnabled {
                isPreloadEnabled = true
                Logger.info("章节 \(chapterIndex) 加载成功，恢复预加载", module: .reader)
            }
            return
        }

        // ★ Task 被取消导致的加载返回 nil 时，不应记录错误也不应标记章节失败
        guard !Task.isCancelled else {
            Logger.debug("章节 \(chapterIndex) 加载被取消，不标记失败", module: .reader)
            return
        }

        if lastError == "加载失败" {
            lastError = sourceService.errorMessage ?? bookService.errorMessage ?? "加载失败"
        }
        Logger.warning("章节 \(chapterIndex) 加载失败: \(lastError)", module: .reader)
        
        // ★ 最终标记失败前再检查一次取消状态，防止竞态覆盖
        guard !Task.isCancelled else { return }

        // ★ 非强刷网络加载失败后，最后再检查一次磁盘缓存。
        //   解决竞态条件：前面的缓存检查可能因索引未初始化而漏判，
        //   或其他并发任务在加载期间已将内容写入磁盘。
        if !forceRefresh,
           let cachedChapter = await loadValidatedCachedChapter(chapterIndex: chapterIndex) {
            guard !Task.isCancelled else { return }
            let prepared = await prepareRenderChapterContent(rawVerbatim: cachedChapter.content, chapterIndex: chapterIndex)
            guard !Task.isCancelled else { return }
            chapterStore.markLoaded(chapterIndex: chapterIndex, text: prepared.displayText, comments: prepared.comments)
            Logger.debug("网络失败后从磁盘缓存恢复章节 \(chapterIndex)", module: .reader)
            Logger.debug("[ReaderTrace] chapter \(chapterIndex) fallback-cache chars=\(cachedChapter.content.count) comments=\(prepared.comments?.count ?? 0) \(debugPersistentSourceStateSummary())", module: .reader)
            let fallbackImageTagCount = ReaderInlineImageSupport.imageTagCount(in: prepared.displayText)
            if fallbackImageTagCount > 0 {
                Logger.warning(
                    "[ReaderInlineImage] chapter \(chapterIndex) fallback-cache tags=\(fallbackImageTagCount) chapterUrl=\(chapters[safe: chapterIndex]?.url ?? "-") first=\(ReaderInlineImageSupport.firstTagPreview(in: prepared.displayText) ?? "-")",
                    module: .reader
                )
            }
            return
        }

        guard !Task.isCancelled else { return }

        let errorText = makeChapterLoadErrorText(rawError: lastError, chapterIndex: chapterIndex)
        chapterStore.markFailed(
            chapterIndex: chapterIndex,
            errorText: errorText,
            chapterTitle: chapters[safe: chapterIndex]?.name ?? "章节"
        )
        isPreloadEnabled = false
        preloadDisabledAt = Date()
        preloadTask?.cancel()
        preloadTask = nil
        
        ensureAdjacentPlaceholders(around: chapterIndex)
    }

    func makeChapterLoadErrorText(rawError: String, chapterIndex: Int) -> String {
        let title = chapters.indices.contains(chapterIndex) ? chapters[chapterIndex].name : "章节"
        return "加载失败: \(title)\n\n\(rawError)\n\n翻页或点击菜单中「刷新页面」可重试"
    }

    func cancelChapterLoading(chapterIndex: Int) async {
        guard chapterIndex >= 0 && chapterIndex < chapters.count else { return }
        let wasShowingPlaceholder = chapterContents[chapterIndex]?.isLoading == true
            || chapterPages[chapterIndex]?.first?.isLoadingPlaceholder == true
            || pages[safe: currentPageIndex]?.chapterIndex == chapterIndex
            && pages[safe: currentPageIndex]?.isLoadingPlaceholder == true
        guard canCancelChapterLoading(chapterIndex: chapterIndex) || wasShowingPlaceholder else {
            clearChapterLoadingIndicator(for: chapterIndex)
            return
        }

        Logger.info("用户取消章节加载: \(chapterIndex)", module: .reader)

        indicatorGeneration += 1
        boundaryLoadTask?.cancel()
        boundaryLoadTask = nil
        backgroundLoadTasks[chapterIndex]?.cancel()
        backgroundLoadTasks.removeValue(forKey: chapterIndex)
        inFlightChapterLoads[chapterIndex]?.cancel()
        pendingJumpToLastPageChapter = nil
        clearChapterLoadingIndicator(for: chapterIndex)

        guard wasShowingPlaceholder else {
            Logger.debug("章节 \(chapterIndex) 刷新被取消，保留当前正文", module: .reader)
            return
        }

        let chapterTitle = chapters[chapterIndex].name
        let errorText = makeChapterLoadErrorText(rawError: "已取消本次加载", chapterIndex: chapterIndex)
        chapterStore.markFailed(
            chapterIndex: chapterIndex,
            errorText: errorText,
            chapterTitle: chapterTitle
        )

        await mergePages(preservePosition: true)
    }
    
    /// 刷新目录（章节列表）
    func refreshChapterList() async {
        guard !isBlockingOperationInProgress else { return }
        guard book.bookSourceUrl != nil else { return }

        showOperationLoadingIndicator("正在刷新目录…")

        let newList = await bookService.getChapterList(for: book, needRefresh: true)

        guard !Task.isCancelled else { return }

        if let newList, !newList.isEmpty {
            chapters = newList
        }

        clearOperationLoadingIndicator()
    }

    // MARK: - 购买操作
    
    /// 当前章节是否需要购买（VIP 未购买 + 配置有 payAction）
    var currentChapterNeedsPay: Bool {
        guard let chapter = chapters[safe: currentChapterIndex] else { return false }
        guard chapter.isVip, chapter.isPay != true else { return false }
        guard let source = currentBookSource,
              let payAction = source.ruleContent?.payAction,
              !payAction.isEmpty else { return false }
        return true
    }
    
    /// 执行购买操作（统一经 JVM `webBook.payAction`，同时兼容纯 JS 与 `{{js}}` URL 模板）
    /// - Returns: 购买结果 URL（需要打开 WebView）或 nil（购买成功/已刷新章节）
    func performPayAction() async -> String? {
        guard let source = currentBookSource,
              let payAction = source.ruleContent?.payAction,
              !payAction.isEmpty,
              let chapter = chapters[safe: currentChapterIndex] else { return nil }

        let currentIndex = currentChapterIndex
        showOperationLoadingIndicator("正在执行购买…")
        defer { clearOperationLoadingIndicator() }

        let bookCopy = book
        let chapterCopy = chapter
        let outcome: LegadoWebBookClient.PayActionOutcome? = try? await LegadoIO.run {
            try LegadoWebBookClient.executePayAction(
                source: source,
                book: bookCopy,
                chapter: chapterCopy,
                payAction: payAction
            )
        }

        guard !Task.isCancelled, let outcome else { return nil }

        if let updatedBook = outcome.updatedBook {
            mergeMutatedBookFields(from: updatedBook)
        }
        if let updatedChapter = outcome.updatedChapter, chapters.indices.contains(currentIndex) {
            chapters[currentIndex] = updatedChapter
            chapterCache.saveChapterList(bookUrl: chapterCacheKey, chapters: chapters)
            LegadoHostEntityStore.updateChapters(bookUrl: book.bookUrl, chapters: chapters)
        }

        if let url = outcome.url, BrowserHelper.canOpen(url) {
            return url
        }
        if outcome.paid {
            await refreshAfterPay(chapterIndex: currentIndex)
        }
        return nil
    }
    
    /// 购买成功后刷新目录和当前章节内容
    private func refreshAfterPay(chapterIndex: Int) async {
        chapterStore.forgetChapter(chapterIndex)
        chapterStore.loadedChapterIndices.remove(chapterIndex) // 明确移除

        // 刷新目录（更新 isPay 状态）
        if book.bookSourceUrl != nil {
            let newList = await bookService.getChapterList(for: book, needRefresh: true)
            if let newList, !newList.isEmpty {
                chapters = newList
            }
        }
        
        // 重新加载当前章节内容
        await loadChapterContent(chapterIndex, forceRefresh: true)
        guard !Task.isCancelled else { return }
        await buildPages(preservePosition: true)
    }
    
    /// 刷新当前章节
    func refreshCurrentChapter() async {
        if settings.pageMode == .verticalScroll {
            clearLoadingIndicator()
            let index = currentChapterIndex
            guard index >= 0 && index < chapters.count else { return }
            showChapterLoadingIndicator(for: index, message: "正在刷新本章…")
            _ = await webViewChapterPayload(for: index, forceRefresh: true)
            clearChapterLoadingIndicator(for: index)
            webViewSettingsVersion &+= 1
            return
        }

        // ★ 用户主动刷新：即使正在加载也允许重新触发，loadChapterInBackground 会取消旧任务
        clearLoadingIndicator()

        isPreloadEnabled = false

        let index = pages[safe: currentPageIndex]?.chapterIndex ?? currentChapterIndex
        guard index >= 0 && index < chapters.count else { return }
        // ★ 不再提前清空 chapterContents / chapterPages。
        //   提前清空会产生一个 "章节状态为 nil" 的窗口，此时若被其他并发任务
        //   （preload 收尾的 mergePages、pendingRebuildTask 等）
        //   抢先调用 mergePages/buildPages，contiguousChapterRange 会基于邻居章节
        //   重新拼装 pages，导致当前章节被从 pages 中挤出来：
        //     - 若任务成功但时序交错 → 正文闪一下又白。
        //     - 若任务中途被取消 → chapterContents[index] 残留为 nil，永远刷不出正文，
        //       必须重开 App 才能恢复。
        //   现在改为由 loadChapterContent(forceRefresh: true) 原子替换：
        //     - 网络成功：chapterContents[index] = .loaded(新文本)，chapterPages 会被移除，
        //       随后的 buildPages 重新分页并原子更新 pages。
        //     - 网络失败但磁盘有缓存：降级为 .loaded(旧文本)，用户看到旧正文，可再次重试。
        //     - 网络失败且无磁盘缓存：写入 .failed 错误页。
        //   任何中途取消都不会留下 nil 空洞。
        if chapterContents[index]?.isError == true {
            chapterStore.markLoading(
                chapterIndex: index,
                title: chapters[safe: index]?.name ?? "章节",
                installPlaceholderPage: true
            )
            await mergePages(preservePosition: true)
        }

        loadChapterInBackground(index, forceRefresh: true, indicatorMessage: "正在刷新本章…")
    }

    /// 清除整本书的章节正文磁盘缓存，并重新加载当前章节（对齐 Legado 的 `refreshContentAll`）
    /// 适用场景：怀疑全书缓存过期 / 替换规则大改 / 配置切换后想强刷所有章节。
    func refreshAllChapters() async {
        if settings.pageMode == .verticalScroll {
            clearLoadingIndicator()
            isPreloadEnabled = false
            let index = currentChapterIndex
            chapterCache.clearCache(bookUrl: chapterCacheKey)
            chapterStore.clearAllChapters()
            guard index >= 0 && index < chapters.count else { return }
            showChapterLoadingIndicator(for: index, message: "正在刷新全本…")
            _ = await webViewChapterPayload(for: index, forceRefresh: true)
            clearChapterLoadingIndicator(for: index)
            webViewNavigationVersion &+= 1
            webViewSettingsVersion &+= 1
            return
        }

        clearLoadingIndicator()
        isPreloadEnabled = false

        let index = pages[safe: currentPageIndex]?.chapterIndex ?? currentChapterIndex

        // 1) 清掉本书所有章节正文/段评的磁盘缓存
        chapterCache.clearCache(bookUrl: chapterCacheKey)

        // 2) 清掉内存中所有章节内容（包含 loadedChapterIndices），让后续翻页都走重新拉取
        chapterStore.clearAllChapters()

        guard index >= 0 && index < chapters.count else { return }

        // 3) 立刻为当前章节装上 loading 占位，避免白屏
        chapterStore.markLoading(
            chapterIndex: index,
            title: chapters[safe: index]?.name ?? "章节",
            installPlaceholderPage: true
        )
        await mergePages(preservePosition: true)

        // 4) 后台强刷当前章节，前后章节会按预加载策略陆续重拉
        loadChapterInBackground(index, forceRefresh: true, indicatorMessage: "正在刷新全本…")
    }
    func reloadCurrentChapterContent() async {
        if settings.pageMode == .verticalScroll {
            let index = currentChapterIndex
            guard index >= 0 && index < chapters.count else { return }
            _ = await webViewChapterPayload(for: index, forceRefresh: false)
            webViewSettingsVersion &+= 1
            return
        }

        let index = pages[safe: currentPageIndex]?.chapterIndex ?? currentChapterIndex
        guard index >= 0 && index < chapters.count else { return }
        
        // 尝试从磁盘缓存读取原始内容
        if let cachedChapter = await loadValidatedCachedChapter(chapterIndex: index) {
            guard !Task.isCancelled else { return }
            let prepared = await prepareRenderChapterContent(rawVerbatim: cachedChapter.content, chapterIndex: index)
            guard !Task.isCancelled else { return }
            
            chapterStore.markLoaded(chapterIndex: index, text: prepared.displayText, comments: prepared.comments)
            
            await buildPages(preservePosition: true)
        } else {
            // 磁盘无缓存，走强制刷新
            guard !Task.isCancelled else { return }
            chapterStore.forgetChapter(index)
            chapterStore.loadedChapterIndices.remove(index)
            await loadChapterContent(index, forceRefresh: true)
            guard !Task.isCancelled else { return }
            await buildPages(preservePosition: true)
        }
    }
    
    /// 重试加载
    func retryLoading() async {
        if settings.pageMode == .verticalScroll, !chapters.isEmpty {
            loadError = nil
            let retryIndex = currentChapterIndex
            guard retryIndex >= 0 && retryIndex < chapters.count else { return }
            showOperationLoadingIndicator("正在加载…")
            _ = await webViewChapterPayload(for: retryIndex, forceRefresh: true)
            clearOperationLoadingIndicator()
            webViewNavigationVersion &+= 1
            webViewSettingsVersion &+= 1
            return
        }

        loadError = nil
        showOperationLoadingIndicator("正在加载…", canCancel: chapters.isEmpty)
        
        if chapters.isEmpty {
            chapterStore.clearAllChapters()
            await loadBook(needRefresh: true, allowsCancellation: true)
        } else {
            let retryIndex = pages[safe: currentPageIndex]?.chapterIndex ?? currentChapterIndex
            guard retryIndex >= 0 && retryIndex < chapters.count else { return }
            chapterStore.forgetChapter(retryIndex)
            let chapterTitle = chapters[retryIndex].name
            chapterStore.markLoading(chapterIndex: retryIndex, title: chapterTitle, installPlaceholderPage: true)
            await buildPages(preservePosition: true)
            
            await loadChapterContent(retryIndex, forceRefresh: true)
            guard !Task.isCancelled else { return }
            
            await buildPages()
            guard !Task.isCancelled else { return }
            clearOperationLoadingIndicator()
            
            if chapterContents[retryIndex]?.isLoadedNonEmpty == true {
                preloadAdjacentChapters()
            }
        }
    }
    
    /// 为目标章节插入加载占位页，然后后台加载内容。
    /// 边界翻页必须先让 pages 里出现目标章节，否则 UIPageViewController 会认为没有下一页。
    func insertLoadingAndLoad(chapterIndex: Int) async {
        guard chapterIndex >= 0 && chapterIndex < chapters.count else { return }

        let isCached = chapterCache.isChapterCached(bookUrl: chapterCacheKey, chapterIndex: chapterIndex)
        Logger.debug(
            "[ReaderTrace] insertLoadingAndLoad start ch\(chapterIndex) visible=\(debugVisiblePageLabel()) state=\(debugChapterStateLabel(chapterIndex)) cached=\(isCached ? 1 : 0)",
            module: .reader
        )

        if chapterContents[chapterIndex]?.isLoaded == true {
            Logger.debug("[ReaderTrace] insertLoadingAndLoad skip-loaded ch\(chapterIndex)", module: .reader)
            return
        }

        let chapterTitle = chapters[chapterIndex].name
        Logger.debug("插入加载占位页: 章节 \(chapterIndex) - \(chapterTitle)", module: .reader)

        if chapterContents[chapterIndex]?.isError == true || failedChapterIndices.contains(chapterIndex) {
            chapterStore.forgetChapter(chapterIndex)
        }
        if chapterPages[chapterIndex]?.contains(where: { $0.isLoadingPlaceholder }) != true {
            chapterStore.markLoading(chapterIndex: chapterIndex, title: chapterTitle, installPlaceholderPage: true)
            await mergePages(preservePosition: true)
        } else if chapterPageMeta[chapterIndex] == nil {
            await mergePages(preservePosition: true)
        }

        let indicator = isCached ? nil : "正在加载 『\(chapterTitle)』…"
        loadChapterInBackground(chapterIndex, indicatorMessage: indicator)
    }
    
    func isLoadingContent(_ content: ChapterLoadState) -> Bool {
        return content.isLoading
    }

    func isErrorContent(_ content: ChapterLoadState) -> Bool {
        return content.isError
    }
    
    /// 在后台加载章节内容
    func loadChapterInBackground(_ chapterIndex: Int, forceRefresh: Bool = false, indicatorMessage: String? = nil) {
        Logger.debug(
            "[ReaderTrace] bgLoad start ch\(chapterIndex) force=\(forceRefresh ? 1 : 0) indicator=\(indicatorMessage == nil ? 0 : 1) visible=\(debugVisiblePageLabel()) state=\(debugChapterStateLabel(chapterIndex))",
            module: .reader
        )
        preloadTask?.cancel()
        boundaryLoadTask?.cancel()
        backgroundLoadTasks[chapterIndex]?.cancel()
        isPreloading = false
        let shouldManageChapterIndicator = indicatorMessage != nil && !isBlockingOperationInProgress
        if let msg = indicatorMessage, shouldManageChapterIndicator {
            showChapterLoadingIndicator(for: chapterIndex, message: msg)
        } else if indicatorMessage == nil {
            // ★ 无需指示器时，清除本章节残留的指示器（如缓存章节快速加载时不应显示指示条）
            clearChapterLoadingIndicator(for: chapterIndex)
        }
        self.indicatorGeneration += 1
        let myGeneration = self.indicatorGeneration

        // ★ TTS 后台朗读时申请后台执行时间，防止 iOS 因无活跃音频挂起 app
        let needsBgProtection = isAnySpeaking
        var bgTaskId = UIBackgroundTaskIdentifier.invalid
        if needsBgProtection {
            bgTaskId = UIApplication.shared.beginBackgroundTask(withName: "TTS-LoadChapter") {
                UIApplication.shared.endBackgroundTask(bgTaskId)
                bgTaskId = .invalid
            }
        }

        var task: Task<Void, Never>?
        task = Task {
            defer {
                if shouldManageChapterIndicator && indicatorGeneration == myGeneration {
                    clearChapterLoadingIndicator(for: chapterIndex)
                }
                if backgroundLoadTasks[chapterIndex] == task {
                    backgroundLoadTasks.removeValue(forKey: chapterIndex)
                }
                if bgTaskId != .invalid {
                    UIApplication.shared.endBackgroundTask(bgTaskId)
                }
            }
            await loadChapterContent(chapterIndex, forceRefresh: forceRefresh)
            if Task.isCancelled {
                Logger.debug(
                    "[ReaderTrace] bgLoad cancelled ch\(chapterIndex) state=\(debugChapterStateLabel(chapterIndex)) visible=\(debugVisiblePageLabel())",
                    module: .reader
                )
                return
            }
            Logger.debug(
                "[ReaderTrace] bgLoad fetched ch\(chapterIndex) state=\(debugChapterStateLabel(chapterIndex)) visible=\(debugVisiblePageLabel())",
                module: .reader
            )

            // pendingJumpToLastPageChapter 已在 buildPages 内部处理，无需额外跳转
            await buildPages(preservePosition: true, chapterToPaginate: chapterIndex)
            guard !Task.isCancelled else { return }
            let metaSummary = chapterPageMeta[chapterIndex].map { "\($0.start)-\($0.end)/\($0.count)" } ?? "nil"
            Logger.debug(
                "[ReaderTrace] bgLoad built ch\(chapterIndex) state=\(debugChapterStateLabel(chapterIndex)) visible=\(debugVisiblePageLabel()) meta=\(metaSummary)",
                module: .reader
            )
            
            if chapterContents[chapterIndex]?.isLoaded == true {
                isPreloadEnabled = true
                preloadAdjacentChapters()
            }
        }
        backgroundLoadTasks[chapterIndex] = task
    }
    
    /// 为指定章节的前后相邻章节插入加载占位页
    func ensureAdjacentPlaceholders(around chapterIndex: Int) {
        for adj in [chapterIndex - 1, chapterIndex + 1] {
            guard adj >= 0, adj < chapters.count else { continue }
            if chapterContents[adj] != nil { continue }

            let title = chapters[adj].name
            chapterStore.markLoading(chapterIndex: adj, title: title, installPlaceholderPage: true)
            Logger.debug("插入相邻占位页: 章节 \(adj) - \(title)", module: .reader)
        }
    }
    
    /// 当用户翻到加载占位页时触发实际加载
    /// ★ 有磁盘缓存时不显示加载指示器
    func triggerPlaceholderLoad(chapterIndex: Int) async {
        guard chapterIndex >= 0, chapterIndex < chapters.count else { return }
        guard chapterContents[chapterIndex]?.isLoading == true || loadedChapterNeedsPagination(chapterIndex) else { return }

        Logger.debug(
            "[ReaderTrace] triggerPlaceholderLoad ch\(chapterIndex) visible=\(debugVisiblePageLabel()) state=\(debugChapterStateLabel(chapterIndex))",
            module: .reader
        )
        let chapterName = chapters[chapterIndex].name
        let isCached = chapterCache.isChapterCached(bookUrl: chapterCacheKey, chapterIndex: chapterIndex)
        let indicator: String? = isCached ? nil : "正在加载 『\(chapterName)』…"
        loadChapterInBackground(chapterIndex, indicatorMessage: indicator)
    }
    
    func loadedChapterNeedsPagination(_ chapterIndex: Int) -> Bool {
        guard chapterContents[chapterIndex]?.isLoaded == true else { return false }
        guard let page = chapterPages[chapterIndex]?.first else { return true }
        return page.isLoadingPlaceholder
    }

    func preloadAdjacentChapters() {
        // ★ 预加载被禁用超过 10 秒后自动恢复，防止网络短暂抖动导致预加载永久失效
        if !isPreloadEnabled, let disabledAt = preloadDisabledAt,
           Date().timeIntervalSince(disabledAt) > 10 {
            isPreloadEnabled = true
            preloadDisabledAt = nil
            Logger.info("预加载自动恢复（禁用超时）", module: .reader)
        }
        guard isPreloadEnabled else { return }
        guard !isCurrentVisibleLoadingPlaceholderPending() else { return }
        let preloadCount = settings.chapterPreloadCount
        guard preloadCount > 0 else {
            preloadTask?.cancel()
            preloadTask = nil
            isPreloading = false
            return
        }
        // ★ TTS 朗读时，即使已有预加载任务也应允许启动新的预加载（确保下一章能加载）
        let ttsSpeaking = isAnySpeaking
        if !ttsSpeaking {
            guard !isPreloading else { return }
        }
        // ★ rebuildPages 正在运行时不要启动预加载，否则两者同时操作 chapterPages/pages 会冲突
        guard !isBuildingPages else { return }

        var indicesToLoad: [Int] = []
        
        // ★ 后台朗读时 currentChapterIndex 可能不更新（SwiftUI onChange 不触发），
        //   优先使用 TTS 追踪的章节坐标或 pages 中实际的章节索引
        let effectiveChapterIndex: Int
        if isAnySpeaking,
           readAloudCoordinator.owns(self),
           let speechChapter = readAloudCoordinator.currentAnchor?.location.chapterIndex {
            effectiveChapterIndex = speechChapter
        } else {
            effectiveChapterIndex = pages[safe: currentPageIndex]?.chapterIndex ?? currentChapterIndex
        }
        
        // ★ 向前预加载
        for i in 1...preloadCount {
            let nextIndex = effectiveChapterIndex + i
            if nextIndex >= 0 && nextIndex < chapters.count
                && (chapterContents[nextIndex] == nil || chapterContents[nextIndex]?.isLoading == true
                    || loadedChapterNeedsPagination(nextIndex))
                && !failedChapterIndices.contains(nextIndex) {
                indicesToLoad.append(nextIndex)
            }
        }
        
        // ★ 向后预加载：仅加载磁盘缓存中存在的章节（避免无意义的网络请求），
        //   使回翻时已缓存章节不再显示加载占位页
        let backwardCount = min(preloadCount, 2) // 向后最多预加载2章
        for i in 1...backwardCount {
            let prevIndex = effectiveChapterIndex - i
            if prevIndex >= 0 && prevIndex < chapters.count
                && !failedChapterIndices.contains(prevIndex)
                && (loadedChapterNeedsPagination(prevIndex)
                    || ((chapterContents[prevIndex] == nil || chapterContents[prevIndex]?.isLoading == true)
                        && chapterCache.isChapterCached(bookUrl: chapterCacheKey, chapterIndex: prevIndex))) {
                indicesToLoad.append(prevIndex)
            }
        }
        
        guard !indicesToLoad.isEmpty else { return }
        
        Logger.debug("预加载准备章节: \(indicesToLoad)", module: .reader)
        isPreloading = true
        
        preloadTask?.cancel()
        let myPreloadToken = UUID()
        preloadTaskToken = myPreloadToken

        // ★ TTS 后台朗读时申请后台执行时间，确保预加载网络请求能完成
        let bgLease: BackgroundTaskLease? = ttsSpeaking ? BackgroundTaskLease.begin(name: "TTS-Preload") : nil
        
        preloadTask = Task(priority: .utility) { [indicesToLoad] in
            defer {
                // ★ 仅当前任务令牌匹配时清零 isPreloading，避免被取消的旧任务误清活跃任务标志。
                if preloadTaskToken == myPreloadToken {
                    isPreloading = false
                }
                bgLease?.end()
            }
            var hasUnmergedChanges = false
            for index in indicesToLoad {
                if Task.isCancelled {
                    break
                }
                // ★ 单个章节失败不中断整个预加载循环，继续尝试后续章节
                await loadChapterContent(index)
                guard !Task.isCancelled else { break }
                
                if let loadedText = chapterContents[index]?.loadedText,
                   loadedChapterNeedsPagination(index),
                   index < chapters.count {
                    let chapterTitle = chapters[index].name
                    do {
                        let newPages = try await paginateContent(
                            content: loadedText,
                            chapterIndex: index,
                            chapterTitle: chapterTitle,
                            comments: chapterContents[index]?.loadedComments
                        )
                        guard !Task.isCancelled else { break }
                        chapterStore.setChapterPages(index, pages: newPages)
                        hasUnmergedChanges = true
                    } catch {
                        handlePaginationFailure(error, notify: false)
                    }
                    
                } else if chapterContents[index]?.isError == true, chapterPages[index] != nil {
                    // ★ 加载失败时，错误占位页已写入 chapterPages，也需要 merge 到 pages
                    hasUnmergedChanges = true
                }
                
                try? await Task.sleep(nanoseconds: 5_000_000) // 5ms
            }
            // ★ 所有预加载完成后统一 merge 一次，避免循环内多次 mergePages 导致的
            //   重复 pages 重建和 currentPageIndex 漂移
            guard !Task.isCancelled, preloadTaskToken == myPreloadToken else { return }
            if hasUnmergedChanges {
                await mergePages(preservePosition: true)
            }
            Logger.debug("预加载完成，当前总页数: \(pages.count)", module: .reader)
            // 主动裁剪远离当前位置的章节内存缓存，避免长时间阅读内存持续增长
            await trimDistantChapters()
        }
    }
    
    // MARK: - Chapter Cache Trimming
    
    /// 裁剪远离当前章节的**内存**缓存，不影响磁盘持久化。
    ///
    /// **缓存架构说明：**
    /// - 磁盘层 (`ChapterCacheService`)：每章节存为独立文件，跨 app 生命周期永久保留，仅换源时清空。
    /// - 内存层 (`chapterContents` 字典)：本次阅读 session 的工作集，此方法清理的就是这一层。
    /// - 裁剪后用户回翻时，`loadChapterContent()` 会从磁盘缓存秒加载，**无需联网**。
    ///
    /// **调用时机：**
    /// 预加载完成时主动调用，以及系统内存警告 (`didReceiveMemoryWarningNotification`)
    /// 时作为应急手段。换源时由 `handleSourceChanged()` 一次性清空全部内存和磁盘缓存。
    func trimDistantChapters() async {
        let windowSize = max(settings.chapterPreloadCount + 2, 10)
        
        // 缓存条目不多时无需裁剪
        guard chapterContents.count > windowSize * 2 else { return }
        guard !chapters.isEmpty else { return }

        let visibleChapterIndex = pages[safe: currentPageIndex]?.chapterIndex ?? currentChapterIndex
        let keepLeadingPagesForPageCurl = settings.pageMode == .pageCurl
        
        let lowerBound = max(0, currentChapterIndex - windowSize)
        let upperBound = min(chapters.count - 1, currentChapterIndex + windowSize)
        let keepRange = lowerBound...upperBound
        
        var trimmedCount = 0
        var retainedLeadingCount = 0
        for key in chapterContents.keys where !keepRange.contains(key) {
            // pageCurl 使用 UIPageViewController 的前后 dataSource 链。
            // 如果裁掉当前页前面的章节，pages 数组前缀会缩短，currentPageIndex 会从
            // 例如 143 跳到 132。即使内容仍是同一页，UIKit 也会被迫刷新翻页链条，
            // 连续翻页时就会出现顿挫/错位。pageCurl 下保留前缀，只裁掉远处后方章节。
            if keepLeadingPagesForPageCurl, key < visibleChapterIndex {
                retainedLeadingCount += 1
                continue
            }
            // ★ 仅移除加载失败的章节标记；磁盘缓存仍存在的章节保留在 loadedChapterIndices，
            //   否则 TOC 目录会错误显示云下载图标（实际内容已缓存在磁盘）。
            let wasFailed = failedChapterIndices.contains(key)
            chapterStore.forgetChapter(key)
            if wasFailed {
                chapterStore.loadedChapterIndices.remove(key)
            }
            trimmedCount += 1
        }
        
        if trimmedCount > 0 {
            Logger.debug(
                "清理远端章节缓存: 移除 \(trimmedCount) 章, 保留范围 \(lowerBound)...\(upperBound), pageCurlRetainedLeading=\(retainedLeadingCount)",
                module: .reader
            )
            await mergePages(preservePosition: true)
        } else if retainedLeadingCount > 0 {
            Logger.debug(
                "pageCurl 跳过前置章节裁剪: 保留 \(retainedLeadingCount) 章以避免 pageIndex 重排",
                module: .reader
            )
        }
    }
}
