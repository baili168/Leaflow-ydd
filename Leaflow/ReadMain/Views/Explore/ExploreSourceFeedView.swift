import SwiftUI
import Combine

/// 单个榜单/分类在 feed 中的渲染数据
struct ExploreFeedSection: Identifiable, Equatable {
    let category: ExploreCategory
    var books: [Book] = []
    var phase: Phase = .idle
    var error: String?
    var isRanked: Bool = false

    enum Phase: Equatable {
        case idle
        case loading
        case loaded
        case failed
    }

    var id: String { category.id }
}

/// feed「查看全部」的路由
struct ExploreFeedSeeAllRoute: Identifiable, Equatable {
    let id = UUID()
    let title: String
    let url: String
}

/// 配置发现页 - 杂志式聚合布局（榜单 feed）
struct ExploreSourceFeedView: View {
    let source: BookSource

    @EnvironmentObject private var sourceService: SourceService
    @EnvironmentObject private var settings: ReadingSettings

    @StateObject private var engine: ExploreFilterEngine
    @State private var sections: [ExploreFeedSection] = []
    @State private var categoryGroups: [ExploreCategoryGroup] = []
    @State private var isParsing = true
    @State private var parseError: String?
    @State private var seeAllRoute: ExploreFeedSeeAllRoute?
    @State private var loadTask: Task<Void, Never>?
    @State private var sectionLoadTasks: [String: Task<Void, Never>] = [:]
    @State private var sectionLoadTokens: [String: UUID] = [:]
    @State private var loadGate = AsyncPermitGate(maxConcurrent: 5)

    private static let initialPreloadCount = 6

    private var maxStoredBooksPerSection: Int {
        max(settings.exploreFeedRankCount, settings.exploreFeedTrackCount)
    }

    init(source: BookSource) {
        self.source = source
        _engine = StateObject(wrappedValue: ExploreFilterEngine(source: source))
    }

    var body: some View {
        content
            .background { ColorMixedBackground(tabPage: .explore).ignoresSafeArea() }
            .sheet(item: $seeAllRoute) { route in
                LFNavigationStack {
                    ExploreOpenedBookListView(source: source, title: route.title, exploreUrl: route.url, keyword: nil)
                }
            }
            .explorePageShell(
                engine: engine,
                categoryGroups: categoryGroups,
                selectedCategory: nil,
                selectedCategoryTitle: "分类",
                onAppear: handleAppear,
                onDisappear: handleDisappear,
                onRefresh: { loadFeed(forceReload: true) },
                onSelectCategory: { category in
                    seeAllRoute = ExploreFeedSeeAllRoute(title: category.title, url: category.url)
                }
            )
    }

    private func handleAppear() {
        engine.requestRefresh = { isControlRefresh in
            if isControlRefresh {
                refreshFilterControls()
            } else {
                loadFeed(forceReload: true)
            }
        }
        engine.onInfoMapUpdated = {
            loadTask?.cancel()
            loadTask = Task { await reloadVisibleSectionsInPlace() }
        }
        engine.selectListCategory = { category in
            engine.showFilterSheet = false
            seeAllRoute = ExploreFeedSeeAllRoute(title: category.title, url: category.url)
        }
        if sections.isEmpty && loadTask == nil {
            loadFeed()
        }
    }

    private func handleDisappear() {
        loadTask?.cancel()
        cancelAllSectionTasks()
    }

    @ViewBuilder
    private var content: some View {
        if isParsing {
            VStack(spacing: 16) {
                ProgressView().scaleEffect(1.2)
                Text("正在加载书签...").appThemeText(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let parseError {
            LFContentUnavailableView {
                Label("加载失败", systemImage: "exclamationmark.triangle")
            } description: {
                Text(parseError)
            } actions: {
                Button("重试") { loadFeed(forceReload: true) }
                    .buttonStyle(.borderedProminent)
            }
        } else if sections.isEmpty {
            LFContentUnavailableView {
                Label("无法解析分类", systemImage: "square.grid.2x2")
            } description: {
                Text("该配置的发现规则可能有误")
            } actions: {
                Button("重试") { loadFeed(forceReload: true) }
                    .buttonStyle(.borderedProminent)
            }
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if engine.hasFilterBar {
                        ExploreFilterBar(engine: engine)
                    }

                    LazyVStack(alignment: .leading, spacing: 28) {
                        ForEach(sections) { section in
                            ExploreFeedSectionView(
                                section: section,
                                rankPreviewLimit: settings.exploreFeedRankCount,
                                trackPreviewLimit: settings.exploreFeedTrackCount,
                                onSelectBook: { engine.selectedBook = ExploreSelectedBook(book: $0) },
                                onSeeAll: {
                                    seeAllRoute = ExploreFeedSeeAllRoute(title: section.category.title, url: section.category.url)
                                },
                                onRetry: { reloadSection(id: section.id) },
                                onAppearLoad: { loadSectionIfNeeded(id: section.id) }
                            )
                            .equatable()
                        }
                    }
                    .padding(.top, engine.hasFilterBar ? 8 : 16)
                    .padding(.bottom, 16)
                }
            }
            .lfScrollContentBackground(.hidden)
            .refreshable { await refreshFeed() }
        }
    }

    // MARK: - 加载

    private func refreshFeed() async {
        loadFeed(forceReload: true, keepContent: true)
        await loadTask?.value
    }

    private func refreshFilterControls() {
        loadTask?.cancel()
        loadTask = Task {
            let outcome = await resolveCategories(forceRefresh: true)
            guard !Task.isCancelled else { return }
            if let info = outcome.infoMap { engine.filterSelections = info }
            parseError = outcome.exception
            let split = _splitExploreCategories(outcome.categories)
            engine.applyControls(filters: split.filters, controls: split.actionControls)
            categoryGroups = split.groups
            ExploreFeedCacheStore.remove(for: source)
        }
    }

    private func loadFeed(forceReload: Bool = false, keepContent: Bool = false) {
        if !forceReload, let cached = ExploreFeedCacheStore.entry(for: source, ttl: settings.exploreCacheTTLSeconds) {
            cancelAllSectionTasks()
            loadTask?.cancel()
            loadTask = nil
            if let cachedInfo = cached.infoMap { engine.filterSelections = cachedInfo }
            engine.applyControls(filters: cached.filters, controls: cached.actionControls)
            categoryGroups = cached.groups
            let listCategories = cached.groups.flatMap(\.categories).filter(\.isListEntry)
            sections = makeSections(from: listCategories, preservingBooks: cached.sectionBooks)
            isParsing = false
            parseError = nil
            return
        }

        cancelAllSectionTasks()
        loadTask?.cancel()
        if forceReload {
            engine.clearSourceExploreCaches()
        }
        if !keepContent {
            isParsing = true
            sections = []
        }
        parseError = nil

        loadTask = Task {
            let outcome = await resolveCategories(forceRefresh: forceReload)
            guard !Task.isCancelled else { return }

            if let info = outcome.infoMap { engine.filterSelections = info }
            parseError = outcome.exception

            let split = _splitExploreCategories(outcome.categories)
            engine.applyControls(filters: split.filters, controls: split.actionControls)
            categoryGroups = split.groups

            let listCategories = split.groups.flatMap(\.categories).filter(\.isListEntry)
            let previousBooks: [String: [Book]] = keepContent
                ? Dictionary(sections.map { ($0.id, $0.books) }, uniquingKeysWith: { a, _ in a })
                : [:]
            sections = makeSections(from: listCategories, preservingBooks: previousBooks)
            isParsing = false

            if keepContent {
                await reloadVisibleSectionsInPlace()
            } else {
                preloadInitialSections()
            }
        }
    }

    private func reloadVisibleSectionsInPlace() async {
        let targets = sections.prefix(Self.initialPreloadCount).map(\.category)
        await withTaskGroup(of: (String, [Book]?).self) { group in
            for category in targets {
                group.addTask {
                    let books = try? await loadGate.withPermit {
                        await sourceService.exploreBook(source: source, exploreUrl: category.url, page: 1)
                    }
                    return (category.id, books ?? nil)
                }
            }
            for await (id, books) in group {
                guard !Task.isCancelled else { return }
                if let books, !books.isEmpty { applySectionResult(id: id, books: books) }
            }
        }
        guard !Task.isCancelled else { return }
        updateFeedCache()
    }

    private func resolveCategories(forceRefresh: Bool) async -> ExploreCategoryParseOutcome {
        let exploreUrl = source.exploreUrl ?? ""
        let sourceSnapshot = source
        let timeout = ReadingSettings.shared.parsingTimeout
        do {
            return try await LegadoIO.run(timeout: timeout) {
                ExploreSourceDetailView.parseExploreCategoryOutcome(
                    exploreUrl,
                    source: sourceSnapshot,
                    forceRefresh: forceRefresh
                )
            }
        } catch is CancellationError {
            return ExploreCategoryParseOutcome(categories: [], infoMap: nil, exception: nil)
        } catch {
            return ExploreCategoryParseOutcome(categories: [], infoMap: nil, exception: error.localizedDescription)
        }
    }

    private func loadSectionIfNeeded(id: String) {
        guard let index = sections.firstIndex(where: { $0.id == id }) else { return }
        let prefetch = min(max(settings.exploreFeedPrefetchCount, 2), 10)
        let upperBound = min(index + prefetch + 1, sections.count)
        for i in index..<upperBound { startSectionLoad(id: sections[i].id) }
    }

    private func startSectionLoad(id: String) {
        guard let index = sections.firstIndex(where: { $0.id == id }),
              sections[index].phase == .idle,
              sectionLoadTasks[id] == nil else {
            return
        }
        let category = sections[index].category
        sections[index].phase = .loading
        sections[index].error = nil

        let token = UUID()
        sectionLoadTokens[id] = token
        sectionLoadTasks[id] = Task {
            defer {
                if sectionLoadTokens[id] == token {
                    sectionLoadTasks[id] = nil
                    sectionLoadTokens[id] = nil
                }
            }
            let books: [Book]?
            do {
                books = try await loadGate.withPermit {
                    await sourceService.exploreBook(source: source, exploreUrl: category.url, page: 1)
                }
            } catch {
                return
            }
            guard !Task.isCancelled, sectionLoadTokens[id] == token else {
                return
            }
            applySectionResult(id: id, books: books)
            updateFeedCache()
        }
    }

    private func preloadInitialSections() {
        for section in sections.prefix(Self.initialPreloadCount) {
            startSectionLoad(id: section.id)
        }
    }

    private func applySectionResult(id: String, books: [Book]?) {
        guard let index = sections.firstIndex(where: { $0.id == id }) else { return }
        if let books {
            sections[index].books = Array(books.prefix(maxStoredBooksPerSection))
            sections[index].error = nil
            sections[index].phase = .loaded
        } else {
            sections[index].error = "加载失败，点击重试"
            sections[index].phase = .failed
        }
    }

    private func updateFeedCache() {
        var sectionBooks: [String: [Book]] = [:]
        for section in sections where section.phase == .loaded && !section.books.isEmpty {
            sectionBooks[section.id] = section.books
        }
        guard !sectionBooks.isEmpty else { return }
        ExploreFeedCacheStore.put(
            ExploreFeedCacheEntry(
                filters: engine.selectFilters,
                actionControls: engine.actionControls,
                groups: categoryGroups,
                infoMap: engine.filterSelections,
                sectionBooks: sectionBooks,
                date: Date()
            ),
            for: source
        )
    }

    private func reloadSection(id: String) {
        sectionLoadTasks[id]?.cancel()
        sectionLoadTasks[id] = nil
        guard let index = sections.firstIndex(where: { $0.id == id }) else { return }
        sections[index].phase = .idle
        sections[index].error = nil
        startSectionLoad(id: id)
    }

    private func cancelAllSectionTasks() {
        for task in sectionLoadTasks.values { task.cancel() }
        sectionLoadTasks = [:]
    }

    private func makeSections(from categories: [ExploreCategory], preservingBooks: [String: [Book]] = [:]) -> [ExploreFeedSection] {
        let mode = settings.exploreSectionRankingMode
        let keywords = settings.exploreRankKeywords
        return categories.enumerated().map { index, category in
            var section = ExploreFeedSection(category: category)
            if let books = preservingBooks[category.id], !books.isEmpty {
                section.books = books
                section.phase = .loaded
            }
            section.isRanked = shouldBeRanked(title: category.title, index: index, mode: mode, keywords: keywords)
            return section
        }
    }

    private func shouldBeRanked(title: String, index: Int, mode: ExploreSectionRankingMode, keywords: [String]) -> Bool {
        switch mode {
        case .keyword:
            return keywords.contains { title.contains($0) }
        case .random:
            return Bool.random()
        case .alternate:
            let ranked = max(1, settings.exploreAlternateRankedCount)
            let cover = max(1, settings.exploreAlternateCoverCount)
            return (index % (ranked + cover)) < ranked
        }
    }
}

// MARK: - 单个榜单区块与卡片

private struct ExploreFeedSectionView: View, Equatable {
    let section: ExploreFeedSection
    let rankPreviewLimit: Int
    let trackPreviewLimit: Int
    let onSelectBook: (Book) -> Void
    let onSeeAll: () -> Void
    let onRetry: () -> Void
    let onAppearLoad: () -> Void

    static func == (lhs: ExploreFeedSectionView, rhs: ExploreFeedSectionView) -> Bool {
        lhs.section == rhs.section
            && lhs.rankPreviewLimit == rhs.rankPreviewLimit
            && lhs.trackPreviewLimit == rhs.trackPreviewLimit
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text(section.category.title)
                    .font(.themed(.title3).weight(.bold))
                    .appThemeText(.primary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Button(action: onSeeAll) {
                    HStack(spacing: 2) {
                        Text("查看全部").font(.themed(.subheadline))
                        Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold))
                    }
                    .appThemeText(.secondary)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)

            switch section.phase {
            case .idle, .loading:
                HStack { Spacer(); ProgressView(); Spacer() }.frame(height: 120)
            case .failed:
                Button(action: onRetry) {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.clockwise")
                        Text(section.error ?? "加载失败，点击重试").lineLimit(1)
                    }
                    .font(.themed(.caption))
                    .appThemeText(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 16)
            case .loaded:
                if section.books.isEmpty {
                    Text("暂无内容").font(.themed(.caption)).appThemeText(.tertiary).padding(.horizontal, 16)
                } else if section.isRanked {
                    GlassBatchContainer(spacing: 10) {
                        VStack(spacing: 10) {
                            ForEach(Array(section.books.prefix(rankPreviewLimit).enumerated()), id: \.offset) { index, book in
                                ExploreFeedRankRow(rank: index + 1, book: book) { onSelectBook(book) }
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        GlassBatchContainer(spacing: 8) {
                            HStack(alignment: .top, spacing: 8) {
                                ForEach(Array(section.books.prefix(trackPreviewLimit).enumerated()), id: \.offset) { _, book in
                                    ExploreFeedCoverCard(book: book) { onSelectBook(book) }
                                }
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 6)
                    }
                    .lfScrollClipDisabled()
                }
            }
        }
        .onAppear(perform: onAppearLoad)
    }
}

private struct ExploreFeedRankRow: View {
    let rank: Int
    let book: Book
    let onTap: () -> Void

    private var rankColor: Color {
        switch rank {
        case 1: return .red
        case 2: return .orange
        case 3: return .yellow
        default: return .secondary
        }
    }

    var body: some View {
        Button(action: onTap) {
            HStack(alignment: .center, spacing: 12) {
                Text("\(rank)")
                    .font(.themed(.subheadline).weight(.bold))
                    .foregroundStyle(rank <= 3 ? .white : Color.secondary)
                    .frame(width: 22, height: 22)
                    .background {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(rank <= 3 ? rankColor : Color.secondary.opacity(0.12))
                    }

                CachedAsyncImage(url: book.effectiveCoverUrl, book: book, targetSize: Self.coverSize)
                    .aspectRatio(3/4, contentMode: .fill)
                    .frame(width: Self.coverSize.width, height: Self.coverSize.height)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .shadow(color: .black.opacity(0.08), radius: 3, x: 0, y: 1)

                VStack(alignment: .leading, spacing: 4) {
                    Text(book.bookname).font(.themed(.body).weight(.semibold)).appThemeText(.primary).lineLimit(1)
                    if let author = book.author, !author.isEmpty {
                        Text(author).font(.themed(.caption)).appThemeText(.secondary).lineLimit(1)
                    }
                    if let intro = book.intro?.trimmingCharacters(in: .whitespacesAndNewlines), !intro.isEmpty {
                        Text(intro).font(.themed(.caption)).appThemeText(.tertiary).lineLimit(2).lineSpacing(2)
                    } else if let lastChapter = book.lastChapter, !lastChapter.isEmpty {
                        Text(lastChapter).font(.themed(.caption)).appThemeText(.tertiary).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(12)
            .glassListCardStyle()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private static let coverSize = CGSize(width: 56, height: 75)
}

private struct ExploreFeedCoverCard: View {
    let book: Book
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            VStack(alignment: .center, spacing: 6) {
                CachedAsyncImage(url: book.effectiveCoverUrl, book: book, targetSize: Self.coverSize)
                    .aspectRatio(3/4, contentMode: .fill)
                    .frame(width: Self.coverSize.width, height: Self.coverSize.height)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                VStack(alignment: .center, spacing: 3) {
                    Text(book.bookname)
                        .font(.themed(.caption).weight(.medium))
                        .appThemeText(.primary)
                        .multilineTextAlignment(.center)
                        .lineLimit(1)

                    let introText = book.intro?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    Text(introText.isEmpty ? " " : introText)
                        .font(.themed(.caption2))
                        .appThemeText(.tertiary)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .lineSpacing(1)
                        .frame(maxWidth: .infinity, minHeight: 28, alignment: .top)
                }
            }
            .padding(4)
            .frame(width: Self.coverWidth + 8)
            .glassListCardStyle()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private static let coverWidth: CGFloat = 116
    private static let coverSize = CGSize(width: coverWidth, height: coverWidth * 4 / 3)
}
