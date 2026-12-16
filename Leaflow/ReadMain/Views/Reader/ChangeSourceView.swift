import SwiftUI

struct ChangeSourceBootstrapPlan: Equatable {
    let shouldAutoStartSearch: Bool
    let shouldObserveSearchResultCache: Bool

    static func make(
        hasCompletedChangeSourceCache: Bool,
        hasMatchingSearchResultCache: Bool,
        isSearchResultCacheComplete: Bool
    ) -> ChangeSourceBootstrapPlan {
        if hasCompletedChangeSourceCache {
            return ChangeSourceBootstrapPlan(
                shouldAutoStartSearch: false,
                shouldObserveSearchResultCache: false
            )
        }
        if hasMatchingSearchResultCache {
            return ChangeSourceBootstrapPlan(
                shouldAutoStartSearch: false,
                shouldObserveSearchResultCache: !isSearchResultCacheComplete
            )
        }
        return ChangeSourceBootstrapPlan(
            shouldAutoStartSearch: true,
            shouldObserveSearchResultCache: false
        )
    }
}

struct ChangeSourceCacheIdentity {
    static func cacheKey(for book: Book) -> String {
        book.bookId
    }

    static func selectedBook(_ selected: Book, preservingIdentityFrom current: Book) -> Book {
        var normalized = selected
        normalized.bookId = current.bookId
        return normalized
    }
}

struct ChangeSourceView: View {
    @Environment(\.colorScheme) private var colorScheme

    let book: Book
    let onSourceChanged: (Book) -> Void
    /// 外部注入的缓存（由 ReaderView 持有，跨 sheet 生命周期保持）
    var cache: ChangeSourceCache?

    @ObservedObject private var sourceService = SourceService.shared
    @ObservedObject private var settings = ReadingSettings.shared
    @Environment(\.dismiss) private var dismiss

    @State private var isSearching = false
    @State private var isChanging = false
    @State private var searchResults: [Book] = []
    @State private var searchedCount = 0
    @State private var totalCount = 0
    @State private var sourceNameCache: [String: String] = [:]
    @State private var searchTask: Task<Void, Never>?
    @State private var searchResultCacheObservationTask: Task<Void, Never>?
    @State private var activeSearchRunID = UUID()
    @State private var seenBookIds: Set<String> = []

    private var cacheKey: String { ChangeSourceCacheIdentity.cacheKey(for: book) }

    private var bootstrapPlan: ChangeSourceBootstrapPlan {
        ChangeSourceBootstrapPlan.make(
            hasCompletedChangeSourceCache: cache?.entry(for: cacheKey)?.isCompleted == true,
            hasMatchingSearchResultCache: hasMatchingSearchResultCache,
            isSearchResultCacheComplete: SearchResultCache.shared.isComplete
        )
    }

    private var hasMatchingSearchResultCache: Bool {
        !Self.matchingChangeSources(
            from: SearchResultCache.shared.results,
            targetName: Self.changeSourceNameKey(book.bookname),
            targetAuthor: Self.changeSourceAuthorKey(book.author)
        ).isEmpty
    }

    var body: some View {
        LFNavigationStack {
            Group {
                List {
                    sourceListContent
                }
                .listStyle(.plain)
                .lfScrollContentBackground(.hidden)
            }
            .navigationTitle(book.bookname)
            .navigationBarTitleDisplayMode(.inline)
            .lfToolbarBackground(.hidden, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    leadingButtons
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    if isSearching {
                        Button {
                            stopCurrentSearch(updateUI: true)
                        } label: {
                            Image(systemName: "stop.circle")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(.red)
                        }
                    } else {
                        Button { dismiss() } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 16, weight: .semibold))
                                .appThemeText(.secondary)
                        }
                    }
                }
            }
        }
        .lfPresentationDetents([.medium, .large])
        .lfPresentationDragIndicator(.visible)
        .lfPresentationContentInteraction(.scrolls)
        .modifier(GlobalJSToastModifier())
        .task {
            buildSourceNameCache()
            restoreFromCache()
            restoreFromSearchCache()
            let plan = bootstrapPlan
            startObservingSearchResultCacheIfNeeded(plan)
            if plan.shouldAutoStartSearch {
                await searchSources()
            }
        }
        .onDisappear {
            stopObservingSearchResultCache()
            stopCurrentSearch(updateUI: true)
            saveToCacheOnExit()
            searchResults.removeAll()
            seenBookIds.removeAll()
            sourceNameCache.removeAll()
            clearSearchCachesInBackground()
        }
    }

    // MARK: - 工具栏按钮组

    @ViewBuilder
    private var leadingButtons: some View {
        HStack(spacing: 0) {
            refreshButton
        }
        .lfGlassEffect(in: .capsule)
    }

    private var refreshButton: some View {
        Button {
            cache?.clearEntry(for: cacheKey)
            stopObservingSearchResultCache()
            seenBookIds.removeAll()
            searchResults.removeAll()
            searchedCount = 0
            totalCount = 0
            stopCurrentSearch(updateUI: true)
            Task { await searchSources() }
        } label: {
            Image(systemName: "arrow.clockwise")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(isSearching ? .tertiary : .secondary)
                .frame(width: 40, height: 32)
        }
        .disabled(isSearching || isChanging)
    }

    // MARK: - 列表内容

    @ViewBuilder
    private var sourceListContent: some View {
        ChangeSourceListContent(
            searchResults: searchResults,
            isSearching: isSearching,
            isChanging: isChanging,
            searchedCount: searchedCount,
            totalCount: totalCount,
            sourceNameCache: sourceNameCache,
            isCurrentSource: isCurrentSource(_:),
            selectSource: selectSource(_:)
        )
    }

    private func isCurrentSource(_ result: Book) -> Bool {
        result.bookSourceUrl == book.bookSourceUrl
            && result.bookUrl == book.bookUrl
    }

    private func buildSourceNameCache() {
        var cache: [String: String] = [:]
        for source in sourceService.bookSources {
            cache[source.bookSourceUrl] = source.bookSourceName
        }
        sourceNameCache = cache
    }

    // MARK: - 缓存恢复/保存

    private func restoreFromCache() {
        guard let cache = cache, let entry = cache.entry(for: cacheKey) else { return }
        searchResults = entry.results.map { $0.toBook() }
        searchedCount = entry.searchedCount
        totalCount = entry.totalCount
        for book in searchResults {
            seenBookIds.insert(book.originKey)
        }
    }

    @discardableResult
    private func restoreFromSearchCache() -> Bool {
        let cachedSources = Self.matchingChangeSources(
            from: SearchResultCache.shared.results,
            targetName: Self.changeSourceNameKey(book.bookname),
            targetAuthor: Self.changeSourceAuthorKey(book.author)
        )
        guard !cachedSources.isEmpty else { return false }
        updateSearchResults(from: cachedSources, currentSourceUrl: book.bookSourceUrl)
        return true
    }

    private func startObservingSearchResultCacheIfNeeded(_ plan: ChangeSourceBootstrapPlan) {
        stopObservingSearchResultCache()
        guard plan.shouldObserveSearchResultCache else { return }
        searchResultCacheObservationTask = Task { @MainActor in
            guard !SearchResultCache.shared.isComplete else { return }
            for await _ in NotificationCenter.default.notifications(named: .searchResultCacheDidChange) {
                guard !Task.isCancelled else { break }
                _ = restoreFromSearchCache()
                if SearchResultCache.shared.isComplete { break }
            }
        }
    }

    private func stopObservingSearchResultCache() {
        searchResultCacheObservationTask?.cancel()
        searchResultCacheObservationTask = nil
    }

    private func saveToCacheOnExit() {
        guard let cache = cache, !searchResults.isEmpty else { return }
        var entry = ChangeSourceCache.CacheEntry()
        entry.results = searchResults.map { ChangeSourceCache.SourceItem(from: $0) }
        entry.searchedCount = searchedCount
        entry.totalCount = totalCount
        entry.isCompleted = true
        cache.updateEntry(for: cacheKey, entry)
    }

    private func stopCurrentSearch(updateUI: Bool) {
        activeSearchRunID = UUID()
        searchTask?.cancel()
        searchTask = nil
        if updateUI {
            isSearching = false
        }
    }

    private func clearSearchCachesInBackground() {
        Task(priority: .utility) {
            await BlockingIOExecutor.run {
                PlatformHTTP.clearSearchCaches()
            }
        }
    }

    // MARK: - 上游 JVM Flow.mapParallel 流式换源搜索

    private func searchSources() async {
        if let entry = cache?.entry(for: cacheKey), entry.isCompleted, !searchResults.isEmpty {
            return
        }

        if sourceService.bookSources.isEmpty {
            await sourceService.fetchBookSources()
        }
        let sources = sourceService.bookSources
            .filter(SearchViewModel.isSearchableSource)
            .sorted { ($0.customOrder ?? 0) < ($1.customOrder ?? 0) }

        let runID = UUID()
        activeSearchRunID = runID
        searchedCount = 0
        totalCount = sources.count
        isSearching = !sources.isEmpty
        guard !sources.isEmpty else { return }

        let sourceLookup = Dictionary(
            sources.map { ($0.bookSourceUrl, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let targetBookName = book.bookname
        let targetAuthor = book.author
        let currentSourceUrl = book.bookSourceUrl
        let threadCount = min(max(settings.threadCount, 1), 16)
        let timeout = settings.parsingTimeout

        struct CoalescedChangeSourceFrame: Sendable {
            let searchedCount: Int
            let totalCount: Int
            let isFinal: Bool
            var books: [Book]
        }

        let coalescer = MainActorCoalescer<CoalescedChangeSourceFrame>(
            minInterval: .milliseconds(120),
            merge: { prev, next in
                CoalescedChangeSourceFrame(
                    searchedCount: max(prev.searchedCount, next.searchedCount),
                    totalCount: max(prev.totalCount, next.totalCount),
                    isFinal: prev.isFinal || next.isFinal,
                    books: prev.books + next.books
                )
            },
            apply: { frame in
                guard activeSearchRunID == runID else { return }
                searchedCount = frame.searchedCount
                totalCount = max(totalCount, frame.totalCount)
                if !frame.books.isEmpty {
                    updateSearchResults(from: frame.books, currentSourceUrl: currentSourceUrl)
                }
            }
        )

        let onEvent: @Sendable (LegadoChangeSourceEvent) -> Void = { event in
            let books = event.books.map { $0.toBook(sourceLookup: sourceLookup) }
            coalescer.submit(
                CoalescedChangeSourceFrame(
                    searchedCount: event.searchedCount,
                    totalCount: event.totalCount,
                    isFinal: event.isFinal,
                    books: books
                ),
                immediate: event.isFinal
            )
        }

        let task = Task(priority: .userInitiated) {
            defer {
                Task { @MainActor in
                    coalescer.flushNowOnMainActor()
                    coalescer.reset()
                    if activeSearchRunID == runID {
                        isSearching = false
                        searchTask = nil
                    }
                }
            }
            _ = try? await LegadoIO.runBatch(lane: .search, timeout: nil) {
                try LegadoWebBookClient.searchChangeSources(
                    name: targetBookName,
                    author: targetAuthor,
                    sources: sources,
                    checkAuthor: true,
                    threadCount: threadCount,
                    timeout: timeout,
                    onEvent: onEvent
                )
            }
        }
        searchTask = task
        await task.value
    }

    // MARK: - 搜索缓存匹配辅助（供复用搜索页已找到的候选源）

    private static let changeSourceDecoratorScalars: CharacterSet = {
        var characterSet = CharacterSet.whitespacesAndNewlines
        for token in ["《", "》", "【", "】", "「", "」", "『", "』", "(", ")", "（", "）", "[", "]", "［", "］", "\u{00a0}"] {
            for scalar in token.unicodeScalars { characterSet.insert(scalar) }
        }
        return characterSet
    }()

    private static func formatBookField(_ field: String) -> String {
        let stripped = field.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        let unescaped = LegadoImgTagParser.decodeHtmlEntities(stripped)
        return unescaped
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func changeSourceNameKey(_ value: String) -> String {
        let formatted = formatBookField(value)
            .replacingOccurrences(of: "\\s+作\\s*者.*|\\s+\\S+\\s+著", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        var result = ""
        result.reserveCapacity(formatted.count)
        for scalar in formatted.unicodeScalars where !changeSourceDecoratorScalars.contains(scalar) {
            result.unicodeScalars.append(scalar)
        }
        return result
    }

    private static func changeSourceAuthorKey(_ value: String?) -> String {
        guard let value else { return "" }
        return formatBookField(value)
            .replacingOccurrences(of: "^\\s*作\\s*者[:：\\s]+|\\s+著", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
    }

    private static func isChangeSourceMatch(_ candidate: Book, targetName: String, targetAuthor: String) -> Bool {
        guard changeSourceNameKey(candidate.bookname) == targetName else { return false }
        let candidateAuthor = changeSourceAuthorKey(candidate.author)
        guard !targetAuthor.isEmpty, !candidateAuthor.isEmpty else { return true }
        return candidateAuthor.contains(targetAuthor) || targetAuthor.contains(candidateAuthor)
    }

    private static func matchingChangeSources(from results: [SearchResultBook], targetName: String, targetAuthor: String) -> [Book] {
        results.flatMap { result in
            result.sources.filter { source in
                isChangeSourceMatch(source, targetName: targetName, targetAuthor: targetAuthor)
            }
        }
    }

    private func updateSearchResults(from sources: [Book], currentSourceUrl: String?) {
        for source in sources {
            let dedupKey = source.originKey
            guard !seenBookIds.contains(dedupKey) else { continue }
            seenBookIds.insert(dedupKey)
            if source.bookSourceUrl == currentSourceUrl {
                searchResults.insert(source, at: 0)
            } else {
                searchResults.append(source)
            }
        }
    }

    private func selectSource(_ newBook: Book) {
        guard !isChanging else { return }
        isChanging = true
        let selectedBook = ChangeSourceCacheIdentity.selectedBook(newBook, preservingIdentityFrom: book)
        stopCurrentSearch(updateUI: true)
        saveToCacheOnExit()
        dismiss()
        Task {
            try? await Task.sleep(nanoseconds: 100_000_000)
            await MainActor.run {
                isChanging = false
                onSourceChanged(selectedBook)
            }
        }
    }
}

// MARK: - 配置选项行

struct SourceOptionRow: View {
    let book: Book
    let isCurrentSource: Bool
    let sourceName: String
    let isChanging: Bool
    let onSelect: () -> Void

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(sourceName)
                            .font(.body)
                            .appThemeText(.primary)

                        if isCurrentSource {
                            Text("当前")
                                .font(.caption2)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.blue)
                                .foregroundColor(.white)
                                .cornerRadius(4)
                        }
                    }

                    if let lastChapter = book.lastChapter, !lastChapter.isEmpty {
                        Text(lastChapter)
                            .font(.caption)
                            .appThemeText(.secondary)
                            .lineLimit(1)
                    }
                }

                Spacer()

                if book.coverUrl != nil && !(book.coverUrl?.isEmpty ?? true) {
                    Image(systemName: "photo")
                        .font(.caption2)
                        .foregroundColor(.green)
                }

                if isChanging {
                    ProgressView()
                        .scaleEffect(0.8)
                } else if !isCurrentSource {
                    Image(systemName: "chevron.right")
                        .font(.caption)
                        .appThemeText(.secondary)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isCurrentSource || isChanging)
    }
}
