import SwiftUI
import Combine

// MARK: - 搜索 ViewModel（纯 UI 状态壳，多源并发与 4 级排序 100% 复用上游 Legado `SearchModel.kt`）

@MainActor
class SearchViewModel: ObservableObject {
    private var childObservations: Set<AnyCancellable> = []


    // MARK: - UI 状态
    @Published var searchText: String = ""
    @Published var searchResults: [SearchResultBook] = []
    @Published var filteredResults: [SearchResultBook] = []
    @Published var isSearching: Bool = false
    @Published var searchedCount: Int = 0
    @Published var totalCount: Int = 0
    @Published var searchProgress: String = ""
    @Published var searchHistory: [String] = []
    @Published var failedSourceCount: Int = 0

    // 分组与精确搜索
    @Published var selectedGroups: Set<String> = []
    @Published var showGroupPicker: Bool = false
    @Published var exactSearch: Bool = false
    @Published var cachedGroups: [String] = []
    @Published var cachedGroupedSources: [String: [BookSource]] = [:]

    // 单源搜索
    @Published var singleSource: BookSource?
    @Published var showSourcePicker: Bool = false

    // 结果展示
    @Published var aggregateResults: Bool = true

    // 本地展示窗口分页（纯内存切片，不触发网络）
    @Published var displayLimit: Int = 50
    let pageSize = 50

    // 远端搜索翻页（100% 驱动上游 SearchModel.searchPage）
    @Published var hasMorePages: Bool = false
    @Published var searchPage: Int = 1
    @Published var isManualStopSearch: Bool = false

    private var lastAutoLoadedPage: Int = 0
    private var lastSearchKeyword: String = ""
    private var activeSessionId: String?
    private var searchTask: Task<Void, Never>?
    private var searchId: UInt64 = 0
    private var hasInitialized = false
    private var lastBuiltSourceCount: Int = 0
    private var rebuildGroupsTask: Task<Void, Never>?
    private var booksByKey: [String: SearchResultBook] = [:]
    private var rankedKeys: [String] = []
    private var resultsRevision: UInt64 = 0
    private var searchCoalescer: MainActorCoalescer<CoalescedSearchFrame>?
    private let searchHistoryKey = "SearchHistory"
    private let maxHistoryCount = 15

    private struct CoalescedSearchFrame: Sendable {
        let searchId: UInt64
        let keyword: String
        let page: Int
        let searchedCount: Int
        let totalCount: Int
        let failedCount: Int
        let hasMore: Bool
        let isFinal: Bool
        let isDelta: Bool
        let rankedKeys: [String]?
        let orderedFallbackKeys: [String]
        let upsertedByKey: [String: SearchResultBook]
    }

    // MARK: - Dependencies
    let sourceService: SourceService
    let bookService: BookService
    let settings: ReadingSettings

    private var maxConcurrency: Int {
        min(max(settings.threadCount, 1), 16)
    }

    init(
        sourceService: SourceService = .shared,
        bookService: BookService = .shared,
        settings: ReadingSettings = .shared
    ) {
        self.sourceService = sourceService
        self.bookService = bookService
        self.settings = settings
        self.searchCoalescer = MainActorCoalescer<CoalescedSearchFrame>(
            minInterval: .milliseconds(120),
            merge: { prev, next in
                guard prev.searchId == next.searchId else { return next }
                var mergedUpserts = next.isDelta ? prev.upsertedByKey : [:]
                for (k, v) in next.upsertedByKey {
                    mergedUpserts[k] = v
                }
                return CoalescedSearchFrame(
                    searchId: next.searchId,
                    keyword: next.keyword,
                    page: max(prev.page, next.page),
                    searchedCount: max(prev.searchedCount, next.searchedCount),
                    totalCount: max(prev.totalCount, next.totalCount),
                    failedCount: max(prev.failedCount, next.failedCount),
                    hasMore: next.hasMore,
                    isFinal: prev.isFinal || next.isFinal,
                    isDelta: prev.isDelta && next.isDelta,
                    rankedKeys: next.rankedKeys ?? prev.rankedKeys,
                    orderedFallbackKeys: next.orderedFallbackKeys.isEmpty ? prev.orderedFallbackKeys : next.orderedFallbackKeys,
                    upsertedByKey: mergedUpserts
                )
            },
            apply: { [weak self] frame in
                self?.applyCoalescedFrame(frame)
            }
        )

        childObservations = forwardObservableChanges(
            from: [sourceService.objectWillChange, bookService.objectWillChange, settings.objectWillChange],
            to: objectWillChange
        )
    }

    func initializeIfNeeded() {
        guard !hasInitialized else { return }
        hasInitialized = true
        loadSearchHistory()
    }

    func loadSourcesIfNeeded() async {
        let newExact = settings.exactSearch
        if newExact != exactSearch {
            exactSearch = newExact
        }
        if sourceService.bookSources.isEmpty {
            await sourceService.fetchBookSources()
            guard !Task.isCancelled else { return }
        }

        let currentCount = sourceService.bookSources.count
        guard currentCount != lastBuiltSourceCount else { return }

        rebuildGroupsTask?.cancel()
        let sources = sourceService.bookSources
        rebuildGroupsTask = Task(priority: .userInitiated) { [weak self] in
            let (grouped, groups) = await Self.buildGroupsConcurrent(from: sources)
            guard let self, !Task.isCancelled else { return }

            let oldGroups = Set(self.cachedGroups)
            self.lastBuiltSourceCount = currentCount
            self.cachedGroupedSources = grouped
            if self.cachedGroups != groups {
                self.cachedGroups = groups
            }
            if self.selectedGroups.isEmpty || self.selectedGroups == oldGroups || self.selectedGroups.isSuperset(of: oldGroups) {
                self.selectedGroups = Set(groups)
            } else {
                self.selectedGroups = self.selectedGroups.intersection(Set(groups))
            }
        }
        await rebuildGroupsTask?.value
    }

    @concurrent
    private nonisolated static func buildGroupsConcurrent(from sources: [BookSource]) async -> ([String: [BookSource]], [String]) {
        buildGroups(from: sources)
    }

    func onSourcesChanged() {
        Task { await loadSourcesIfNeeded() }
    }

    // MARK: - 搜索核心（1:1 委托上游 SearchModel.kt 流式会话）

    func performSearch() {
        let keyword = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { return }

        rebuildSearchGroupsSynchronouslyIfNeeded()
        guard singleSource != nil || !selectedGroups.isEmpty else {
            searchProgress = "请先选择至少一个分组"
            return
        }

        addToSearchHistory(keyword)
        closeActiveSession()
        searchTask?.cancel()
        searchCoalescer?.reset()

        searchId &+= 1
        let mySearchId = searchId
        let sessionId = "search-\(UUID().uuidString)"
        activeSessionId = sessionId

        let sources = Self.selectSourcesToSearch(
            groupedSources: cachedGroupedSources,
            selectedGroups: selectedGroups,
            singleSource: singleSource
        )
        if ProcessInfo.processInfo.environment["LEAFLOW_UI_DIAGNOSTICS"] == "1" {
            let selected = sources.map { "\($0.bookSourceName)=\($0.bookSourceUrl)" }.joined(separator: ";")
            NSLog("LeaflowUIFlow search start keyword=%@ sourceCount=%d sources=%@", keyword, sources.count, selected)
        }
        let scopeSpec = buildScopeSpec()
        let sourceLookup = Dictionary(
            sources.map { ($0.bookSourceUrl, $0) },
            uniquingKeysWith: { first, _ in first }
        )

        isSearching = true
        isManualStopSearch = false
        searchedCount = 0
        failedSourceCount = 0
        totalCount = sources.count
        searchPage = 1
        lastAutoLoadedPage = 0
        lastSearchKeyword = keyword
        hasMorePages = false
        displayLimit = pageSize
        booksByKey.removeAll(keepingCapacity: true)
        rankedKeys.removeAll(keepingCapacity: true)
        resultsRevision &+= 1
        searchResults = []
        filteredResults = []
        searchProgress = sources.isEmpty ? "选中的分组没有可用配置" : "正在搜索 0/\(sources.count)"

        SearchResultCache.shared.update(keyword: keyword, results: [], isComplete: false, revision: resultsRevision)
        guard !sources.isEmpty else {
            isSearching = false
            return
        }

        let threadCount = maxConcurrency
        let precision = exactSearch
        let coalescer = searchCoalescer
        let onEvent: @Sendable (LegadoBatchSearchEvent) -> Void = { event in
            let frame = Self.buildCoalescedFrame(
                event: event,
                searchId: mySearchId,
                keyword: keyword,
                sourceLookup: sourceLookup
            )
            coalescer?.submit(frame, immediate: event.isFinal)
        }

        searchTask = Task(priority: .userInitiated) { [weak self] in
            do {
                let summary = try await LegadoIO.runBatch(lane: .search, timeout: nil) {
                    try LegadoWebBookClient.startSearchSession(
                        sessionId: sessionId,
                        keyword: keyword,
                        scope: scopeSpec,
                        sources: sources,
                        threadCount: threadCount,
                        precision: precision,
                        onEvent: onEvent
                    )
                }
                await MainActor.run { [weak self] in
                    guard let self, self.searchId == mySearchId else { return }
                    self.searchCoalescer?.flushNowOnMainActor()
                    self.finishSearchPage(summary: summary, keyword: keyword)
                    if ProcessInfo.processInfo.environment["LEAFLOW_UI_DIAGNOSTICS"] == "1" {
                        NSLog("LeaflowUIFlow search finish keyword=%@ total=%d searched=%d failed=%d empty=%d exact=%d aggregate=%d results=%d filtered=%d first=%@ error=%@",
                              keyword, summary.totalCount ?? -1, summary.searchedCount ?? -1,
                              summary.failedCount ?? -1, summary.isEmpty ? 1 : 0, self.exactSearch ? 1 : 0,
                              self.aggregateResults ? 1 : 0, self.searchResults.count, self.filteredResults.count,
                              self.searchResults.first?.bookname ?? "",
                              summary.error ?? "")
                    }
                }
            } catch is CancellationError {
                return
            } catch {
                await MainActor.run { [weak self] in
                    guard let self, self.searchId == mySearchId else { return }
                    Logger.warning("[搜索] SearchModel 会话异常: \(error.localizedDescription)", module: .search)
                    self.isSearching = false
                    self.searchProgress = ""
                    if !self.searchResults.isEmpty {
                        SearchResultCache.shared.markComplete()
                    }
                }
            }
        }
    }

    func pauseSearch() {
        guard isSearching, let sessionId = activeSessionId else { return }
        LegadoWebBookClient.controlSearchSession(sessionId: sessionId, op: "pause")
    }

    func resumeSearch() {
        guard isSearching, let sessionId = activeSessionId else { return }
        LegadoWebBookClient.controlSearchSession(sessionId: sessionId, op: "resume")
    }

    func stopSearch() {
        searchId &+= 1
        searchCoalescer?.reset()
        searchTask?.cancel()
        searchTask = nil
        closeActiveSession()
        isManualStopSearch = true
        isSearching = false
        searchProgress = ""
        if !searchResults.isEmpty {
            SearchResultCache.shared.markComplete()
        }
    }

    // MARK: - 翻页（100% 驱动上游 SearchModel.search(sameId, key)）

    func expandLocalDisplayIfNeeded() {
        guard displayLimit < filteredResults.count else { return }
        displayLimit = min(displayLimit + pageSize, filteredResults.count)
    }

    func loadNextSearchPageIfEligibleFromScroll() {
        if displayLimit < filteredResults.count {
            expandLocalDisplayIfNeeded()
            return
        }
        guard !isManualStopSearch,
              !isSearching,
              hasMorePages,
              filteredResults.count >= 15,
              lastAutoLoadedPage < searchPage else {
            return
        }
        lastAutoLoadedPage = searchPage
        loadNextSearchPage(userInitiated: false)
    }

    func loadNextSearchPage(userInitiated: Bool = true) {
        let maxPages = settings.searchMaxPages
        guard !isSearching,
              hasMorePages,
              searchPage < maxPages,
              let sessionId = activeSessionId,
              !lastSearchKeyword.isEmpty else {
            hasMorePages = false
            return
        }

        if userInitiated {
            isManualStopSearch = false
        }

        let mySearchId = searchId
        let nextPage = searchPage + 1
        let keyword = lastSearchKeyword
        let sourceLookup = Dictionary(
            sourceService.bookSources.map { ($0.bookSourceUrl, $0) },
            uniquingKeysWith: { first, _ in first }
        )

        isSearching = true
        searchPage = nextPage
        searchedCount = 0
        failedSourceCount = 0
        searchProgress = "第 \(nextPage) 页：0/\(totalCount)"

        let coalescer = searchCoalescer
        let onEvent: @Sendable (LegadoBatchSearchEvent) -> Void = { event in
            let frame = Self.buildCoalescedFrame(
                event: event,
                searchId: mySearchId,
                keyword: keyword,
                sourceLookup: sourceLookup
            )
            coalescer?.submit(frame, immediate: event.isFinal)
        }

        searchTask = Task(priority: .userInitiated) { [weak self] in
            do {
                let summary = try await LegadoIO.runBatch(lane: .search, timeout: nil) {
                    try LegadoWebBookClient.nextSearchPage(sessionId: sessionId, onEvent: onEvent)
                }
                await MainActor.run { [weak self] in
                    guard let self, self.searchId == mySearchId else { return }
                    self.searchCoalescer?.flushNowOnMainActor()
                    if summary.expired == true {
                        self.hasMorePages = false
                        self.isSearching = false
                        self.searchProgress = ""
                        return
                    }
                    self.finishSearchPage(summary: summary, keyword: keyword)
                }
            } catch is CancellationError {
                return
            } catch {
                await MainActor.run { [weak self] in
                    guard let self, self.searchId == mySearchId else { return }
                    self.isSearching = false
                    self.hasMorePages = false
                    self.searchProgress = ""
                }
            }
        }
    }

    func clearResults() {
        searchId &+= 1
        searchCoalescer?.reset()
        searchTask?.cancel()
        searchTask = nil
        closeActiveSession()
        isSearching = false
        searchProgress = ""
        booksByKey.removeAll(keepingCapacity: false)
        rankedKeys.removeAll(keepingCapacity: false)
        resultsRevision &+= 1
        searchResults = []
        filteredResults = []
        hasMorePages = false
        searchPage = 1
        lastAutoLoadedPage = 0
        isManualStopSearch = false
        cachedGroupedSources = [:]
        lastBuiltSourceCount = 0
        SearchResultCache.shared.clear()
    }

    func releaseDisplayArrays() {
        booksByKey.removeAll(keepingCapacity: false)
        rankedKeys.removeAll(keepingCapacity: false)
        searchResults = []
        filteredResults = []
        cachedGroupedSources = [:]
        lastBuiltSourceCount = 0
    }

    func restoreFromCacheIfNeeded() {
        guard searchResults.isEmpty, !isSearching else { return }
        let cache = SearchResultCache.shared
        guard !cache.results.isEmpty else { return }
        searchResults = cache.results
        if searchText.isEmpty { searchText = cache.keyword }
        updateFilteredResults()
    }

    // MARK: - 增量合帧事件应用与过滤

    private nonisolated static func buildCoalescedFrame(
        event: LegadoBatchSearchEvent,
        searchId: UInt64,
        keyword: String,
        sourceLookup: [String: BookSource]
    ) -> CoalescedSearchFrame {
        let upserts = event.effectiveUpserts
        var map: [String: SearchResultBook] = [:]
        map.reserveCapacity(upserts.count)
        var fallbackKeys: [String] = []
        let isDelta = event.isDelta ?? (event.rankedKeys != nil)
        if !isDelta {
            fallbackKeys.reserveCapacity(upserts.count)
        }
        for (idx, dto) in upserts.enumerated() {
            let key = dto.resolvedKey
            map[key] = dto.toSearchResultBook(sourceLookup: sourceLookup, insertionOrder: idx)
            if !isDelta {
                fallbackKeys.append(key)
            }
        }
        return CoalescedSearchFrame(
            searchId: searchId,
            keyword: keyword,
            page: event.page,
            searchedCount: event.searchedCount,
            totalCount: event.totalCount,
            failedCount: event.failedCount,
            hasMore: event.hasMore,
            isFinal: event.isFinal,
            isDelta: isDelta,
            rankedKeys: event.rankedKeys,
            orderedFallbackKeys: fallbackKeys,
            upsertedByKey: map
        )
    }

    private func applyCoalescedFrame(_ frame: CoalescedSearchFrame) {
        guard frame.searchId == searchId else { return }
        totalCount = max(totalCount, frame.totalCount)
        searchedCount = frame.searchedCount
        failedSourceCount = frame.failedCount
        if frame.page > 1 {
            searchProgress = "第 \(frame.page) 页：\(frame.searchedCount)/\(max(frame.totalCount, 1))"
        } else {
            searchProgress = "正在搜索 \(frame.searchedCount)/\(max(frame.totalCount, 1))"
        }

        if !frame.isDelta {
            booksByKey = frame.upsertedByKey
            rankedKeys = frame.orderedFallbackKeys
        } else {
            for (k, v) in frame.upsertedByKey {
                booksByKey[k] = v
            }
            if let keys = frame.rankedKeys {
                rankedKeys = keys
            }
        }

        let hasBookChanges = !frame.upsertedByKey.isEmpty || frame.rankedKeys != nil || frame.isFinal
        if hasBookChanges {
            var projected: [SearchResultBook] = []
            projected.reserveCapacity(rankedKeys.count)
            for (idx, key) in rankedKeys.enumerated() {
                if var item = booksByKey[key] {
                    item.insertionOrder = idx
                    projected.append(item)
                }
            }
            searchResults = projected
            resultsRevision &+= 1
            updateFilteredResults()
            if frame.isFinal {
                displayLimit = max(displayLimit, min(filteredResults.count, pageSize * max(frame.page, 1)))
            }
            SearchResultCache.shared.update(
                keyword: frame.keyword,
                results: projected,
                isComplete: frame.isFinal,
                revision: resultsRevision
            )
        }
    }

    private func finishSearchPage(summary: LegadoBatchSearchSummary, keyword: String) {
        if let total = summary.totalCount { totalCount = total }
        if let searched = summary.searchedCount { searchedCount = searched }
        if let failed = summary.failedCount { failedSourceCount = failed }
        isSearching = false
        searchProgress = ""
        hasMorePages = summary.hasMore && searchPage < settings.searchMaxPages
        if !hasMorePages {
            activeSessionId = nil
        }
        resultsRevision &+= 1
        SearchResultCache.shared.update(keyword: keyword, results: searchResults, isComplete: true, revision: resultsRevision)
    }

    private func closeActiveSession() {
        if let oldSession = activeSessionId {
            activeSessionId = nil
            LegadoWebBookClient.controlSearchSession(sessionId: oldSession, op: "close")
        }
    }

    private func buildScopeSpec() -> String {
        if let single = singleSource {
            return "\(single.bookSourceName.replacingOccurrences(of: ":", with: ""))::\(single.bookSourceUrl)"
        }
        if selectedGroups.isEmpty || selectedGroups.count == cachedGroups.count {
            return ""
        }
        return selectedGroups.sorted().joined(separator: ",")
    }

    private func rebuildSearchGroupsSynchronouslyIfNeeded() {
        guard cachedGroupedSources.isEmpty, !sourceService.bookSources.isEmpty else { return }
        let (grouped, groups) = Self.buildGroups(from: sourceService.bookSources)
        cachedGroupedSources = grouped
        cachedGroups = groups
        lastBuiltSourceCount = sourceService.bookSources.count
        if selectedGroups.isEmpty {
            selectedGroups = Set(groups)
        }
    }

    func updateFilteredResults() {
        let activeKeyword = (lastSearchKeyword.isEmpty ? searchText : lastSearchKeyword)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        filteredResults = Self.buildDisplayResults(
            results: searchResults,
            exact: exactSearch,
            keyword: activeKeyword,
            aggregateResults: aggregateResults
        )
    }

    func toggleAggregateResults() {
        aggregateResults.toggle()
        updateFilteredResults()
    }

    func toggleExactSearch() {
        exactSearch.toggle()
        settings.exactSearch = exactSearch
        updateFilteredResults()
    }

    func sourcesForDisplayResult(_ result: SearchResultBook) -> [Book] {
        if result.sources.count > 1 {
            return result.sources
        }
        let matchedSources = searchResults.first(where: {
            $0.booknameLower == result.booknameLower && $0.authorLower == result.authorLower
        })?.sources
        return matchedSources ?? result.sources
    }

    nonisolated static func selectSourcesToSearch(
        groupedSources: [String: [BookSource]],
        selectedGroups: Set<String>,
        singleSource: BookSource?
    ) -> [BookSource] {
        if let single = singleSource {
            return Self.isSearchableSource(single) ? [single] : []
        }
        var seenUrls = Set<String>()
        var deduplicated: [BookSource] = []
        for group in selectedGroups {
            for source in groupedSources[group] ?? [] {
                guard Self.isSearchableSource(source) else { continue }
                if seenUrls.insert(source.bookSourceUrl).inserted {
                    deduplicated.append(source)
                }
            }
        }
        return deduplicated.sorted { a, b in
            let orderA = a.customOrder ?? 0
            let orderB = b.customOrder ?? 0
            if orderA != orderB { return orderA < orderB }
            return a.bookSourceName < b.bookSourceName
        }
    }

    nonisolated static func isSearchableSource(_ source: BookSource) -> Bool {
        guard source.enabled != false else { return false }
        guard let searchUrl = source.searchUrl?.trimmingCharacters(in: .whitespacesAndNewlines),
              !searchUrl.isEmpty, searchUrl != "#" else {
            return false
        }
        return true
    }

    nonisolated static func buildDisplayResults(
        results: [SearchResultBook],
        exact: Bool,
        keyword: String,
        aggregateResults: Bool
    ) -> [SearchResultBook] {
        let filtered = applyFilter(results: results, exact: exact, keyword: keyword)
        guard !aggregateResults else { return filtered }
        return flattenResults(filtered)
    }

    nonisolated static func applyFilter(
        results: [SearchResultBook],
        exact: Bool,
        keyword: String
    ) -> [SearchResultBook] {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard exact, !trimmed.isEmpty else { return results }
        return results.filter { book in
            if book.booknameLower.contains(trimmed) { return true }
            if book.authorLower.contains(trimmed) { return true }
            if let kind = (book.displayKind ?? book.kind)?.lowercased(), kind.contains(trimmed) {
                return true
            }
            return false
        }
    }

    nonisolated private static func flattenResults(_ results: [SearchResultBook]) -> [SearchResultBook] {
        results.flatMap { groupedResult in
            groupedResult.sources.map { source in
                let author = source.author ?? groupedResult.author
                return SearchResultBook(
                    bookname: groupedResult.bookname,
                    author: author,
                    booknameLower: groupedResult.booknameLower,
                    authorLower: (author ?? "").lowercased(),
                    coverUrl: source.coverUrl ?? groupedResult.coverUrl,
                    lastChapter: source.lastChapter ?? groupedResult.lastChapter,
                    kind: source.kind ?? groupedResult.kind,
                    wordCount: source.wordCount ?? groupedResult.wordCount,
                    intro: source.intro ?? groupedResult.intro,
                    sources: [source],
                    insertionOrder: groupedResult.insertionOrder,
                    displayCoverUrl: source.coverUrl ?? groupedResult.displayCoverUrl ?? groupedResult.coverUrl,
                    displayAuthor: author ?? groupedResult.displayAuthor,
                    displayLastChapter: source.lastChapter ?? groupedResult.displayLastChapter ?? groupedResult.lastChapter,
                    displayKind: source.kind ?? groupedResult.displayKind ?? groupedResult.kind,
                    displayWordCount: source.wordCount ?? groupedResult.displayWordCount ?? groupedResult.wordCount,
                    displayIntro: source.intro ?? groupedResult.displayIntro ?? groupedResult.intro
                )
            }
        }
    }

    // MARK: - 配置分组

    nonisolated static func parsedGroups(from rawGroup: String?) -> [String] {
        guard let raw = rawGroup?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return ["未分组"]
        }
        let separators = CharacterSet(charactersIn: ",，;；")
        let parts = raw.components(separatedBy: separators)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return parts.isEmpty ? ["未分组"] : parts
    }

    nonisolated static func buildGroups(from sources: [BookSource]) -> ([String: [BookSource]], [String]) {
        guard !sources.isEmpty else { return ([:], []) }
        var grouped: [String: [BookSource]] = [:]
        for source in sources where isSearchableSource(source) {
            var seenGroups = Set<String>()
            for groupName in parsedGroups(from: source.bookSourceGroup) {
                if seenGroups.insert(groupName).inserted {
                    grouped[groupName, default: []].append(source)
                }
            }
        }
        return (grouped, grouped.keys.sorted())
    }

    // MARK: - 搜索历史

    func loadSearchHistory() {
        searchHistory = UserDefaults.standard.stringArray(forKey: searchHistoryKey) ?? []
    }

    func addToSearchHistory(_ keyword: String) {
        searchHistory.removeAll { $0 == keyword }
        searchHistory.insert(keyword, at: 0)
        if searchHistory.count > maxHistoryCount {
            searchHistory = Array(searchHistory.prefix(maxHistoryCount))
        }
        UserDefaults.standard.set(searchHistory, forKey: searchHistoryKey)
    }

    func removeFromHistory(_ keyword: String) {
        searchHistory.removeAll { $0 == keyword }
        UserDefaults.standard.set(searchHistory, forKey: searchHistoryKey)
    }

    func clearSearchHistory() {
        searchHistory = []
        UserDefaults.standard.set(searchHistory, forKey: searchHistoryKey)
    }
}
