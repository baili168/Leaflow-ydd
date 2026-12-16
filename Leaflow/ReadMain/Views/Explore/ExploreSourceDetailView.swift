import SwiftUI

// MARK: - 配置发现详情页（分类 + 书籍列表）

struct ExploreCategoryParseOutcome: Sendable {
    let categories: [ExploreCategory]
    let infoMap: [String: String]?
    let exception: String?
}

enum _ExploreCategoryApplicationAction: Equatable {
    case none
    case select(ExploreCategory)
    case updateSelection(ExploreCategory)
    case reload(ExploreCategory)
}

enum _ExploreBrowserRequestPresentationAction: Equatable {
    case presentNow
    case dismissFilterThenPresent
}

enum _ExploreBrowserDismissAction: Equatable {
    case completeOnly
    case reparseCategories
}

nonisolated func _exploreCategoryApplicationAction(
    selectedCategory: ExploreCategory?,
    categoryGroups: [ExploreCategoryGroup],
    isFilterRefresh: Bool
) -> _ExploreCategoryApplicationAction {
    let listCategories = categoryGroups.flatMap(\.categories).filter(\.isListEntry)
    let firstCategory = listCategories.first

    guard let selectedCategory else {
        if isFilterRefresh { return .none }
        return firstCategory.map { .select($0) } ?? .none
    }

    if let exactMatch = listCategories.first(where: { $0 == selectedCategory }) {
        return isFilterRefresh ? .updateSelection(exactMatch) : .reload(exactMatch)
    }

    if let matched = listCategories.first(where: { $0.title == selectedCategory.title }) {
        return .reload(matched)
    }

    if isFilterRefresh { return .none }
    return firstCategory.map { .select($0) } ?? .none
}

nonisolated func _exploreBrowserRequestPresentationAction(isFilterSheetPresented: Bool) -> _ExploreBrowserRequestPresentationAction {
    isFilterSheetPresented ? .dismissFilterThenPresent : .presentNow
}

nonisolated func _exploreBrowserDismissAction(presentationContext: JSBrowserPresentationContext) -> _ExploreBrowserDismissAction {
    presentationContext == .explore ? .reparseCategories : .completeOnly
}

nonisolated func _exploreHasMoreAfterPageLoad(resultCount: Int, appendedCount: Int, reset: Bool) -> Bool {
    guard resultCount > 0 else { return false }
    return reset || appendedCount > 0
}

struct ExploreSelectedBook: Identifiable, Equatable {
    let id = UUID()
    let book: Book
}

struct ExploreOpenRoute: Identifiable, Equatable {
    let id = UUID()
    let name: String
    let url: String
    let title: String?
    let origin: String?
    let presentationContext: JSBrowserPresentationContext

    var displayTitle: String {
        let trimmedTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmedTitle.isEmpty { return trimmedTitle }
        return name == "explore" ? "发现" : name
    }
}

struct ExploreSearchRoute: Identifiable, Equatable {
    let id = UUID()
    let keyword: String
    let scope: String?

    var displayTitle: String {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "搜索" : "搜索：\(trimmed)"
    }
}

struct ExploreSourceDetailView: View {
    @ObservedObject private var observedReadingSettings = ReadingSettings.shared

    let source: BookSource

    @EnvironmentObject private var sourceService: SourceService

    @StateObject private var engine: ExploreFilterEngine
    @State private var categoryGroups: [ExploreCategoryGroup] = []
    @State private var selectedCategory: ExploreCategory?
    @State private var books: [Book] = []
    @State private var currentPage = 1
    @State private var isLoading = false
    @State private var isParsingCategories = false
    @State private var hasMore = true
    @State private var parseError: String?
    @State private var errorMessage: String?
    @State private var loadMoreError: String?
    @State private var loadTask: Task<Void, Never>?
    @State private var parseCategoryTask: Task<Void, Never>?

    init(source: BookSource) {
        self.source = source
        _engine = StateObject(wrappedValue: ExploreFilterEngine(source: source))
    }

    var body: some View {
        List {
            if engine.hasFilterBar {
                ExploreFilterBar(engine: engine)
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
            }
            contentSection
        }
        .listStyle(.plain)
        .lfScrollContentBackground(.hidden)
        .background { ColorMixedBackground(tabPage: .explore).ignoresSafeArea() }
        .refreshable { await refreshExplore() }
        .explorePageShell(
            engine: engine,
            categoryGroups: categoryGroups,
            selectedCategory: selectedCategory,
            selectedCategoryTitle: selectedCategory?.title ?? "分类",
            onAppear: handleAppear,
            onDisappear: handleDisappear,
            onRefresh: { parseCategories(forceRefresh: true) },
            onSelectCategory: { selectCategory($0) }
        )
    }

    private func handleAppear() {
        engine.requestRefresh = { isControlRefresh in
            parseCategories(forceRefresh: true, isControlRefresh: isControlRefresh)
        }
        engine.onInfoMapUpdated = {
            if let category = selectedCategory {
                loadBooks(category: category, reset: true)
            }
        }
        engine.selectListCategory = { category in
            selectCategory(category)
            engine.showFilterSheet = false
        }
        parseCategories()
    }

    private func handleDisappear() {
        parseCategoryTask?.cancel()
        loadTask?.cancel()
    }

    @ViewBuilder
    private var contentSection: some View {
        if isParsingCategories {
            VStack(spacing: 16) {
                ProgressView().scaleEffect(1.2)
                Text("正在加载分类...").appThemeText(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 80)
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
        } else if categoryGroups.isEmpty && engine.actionControls.isEmpty {
            LFContentUnavailableView {
                Label("无法解析分类", systemImage: "exclamationmark.triangle")
            } description: {
                Text(parseError ?? "该配置的发现规则可能有误")
            } actions: {
                Button("重试") {
                    engine.clearSourceExploreCaches()
                    parseCategories(forceRefresh: true)
                }
                .buttonStyle(.borderedProminent)
            }
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
        } else if selectedCategory == nil {
            LFContentUnavailableView(
                engine.actionControls.isEmpty ? "选择分类" : "使用上方操作",
                systemImage: engine.actionControls.isEmpty ? "square.grid.2x2" : "slider.horizontal.3",
                description: Text(engine.actionControls.isEmpty ? "请选择上方的分类开始浏览" : "这个书签页包含动态操作，可先使用上方的筛选和按钮")
            )
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
        } else if isLoading && books.isEmpty {
            VStack(spacing: 16) {
                ProgressView().scaleEffect(1.2)
                Text("加载中...").appThemeText(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 80)
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
        } else if let error = errorMessage, books.isEmpty {
            LFContentUnavailableView {
                Label("加载失败", systemImage: "exclamationmark.triangle")
            } description: {
                Text(error)
            } actions: {
                Button("重试") {
                    if let category = selectedCategory { loadBooks(category: category, reset: true) }
                }
                .buttonStyle(.borderedProminent)
            }
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
        } else if books.isEmpty && !isLoading {
            LFContentUnavailableView("暂无内容", systemImage: "book.closed", description: Text("该分类下暂无书籍"))
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
        } else {
            ForEach(Array(books.enumerated()), id: \.offset) { _, book in
                ExploreBookCard(book: book) {
                    engine.selectedBook = ExploreSelectedBook(book: book)
                }
                .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            }

            if let loadMoreErr = loadMoreError {
                VStack(spacing: 8) {
                    Text(loadMoreErr)
                        .font(.themed(.caption))
                        .appThemeText(.secondary)
                        .multilineTextAlignment(.center)
                    Button { loadMore() } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.clockwise")
                            Text("点击重试")
                        }
                        .font(.themed(.subheadline).weight(.medium))
                        .foregroundStyle(.blue)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding()
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            } else if hasMore {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .padding()
                    .id(currentPage)
                    .onAppear { loadMore() }
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            } else if !books.isEmpty {
                Text("没有更多了")
                    .font(.themed(.caption))
                    .appThemeText(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding()
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            }
        }
    }

    // MARK: - 加载与刷新

    private func refreshExplore() async {
        let srcUrl = source.bookSourceUrl
        let rawExploreUrl = source.exploreUrl
        _ = try? await LegadoIO.run { LegadoWebBookClient.clearExploreKindsCache(sourceUrl: srcUrl, exploreUrl: rawExploreUrl) }
        ExploreFeedCacheStore.remove(for: source)
        ExploreListCacheStore.remove(for: source)
        parseCategories(forceRefresh: true, keepContent: true)
        await parseCategoryTask?.value
        await loadTask?.value
    }

    private func parseCategories(forceRefresh: Bool = false, isControlRefresh: Bool = false, keepContent: Bool = false) {
        guard let exploreUrl = source.exploreUrl, !exploreUrl.isEmpty else {
            categoryGroups = []
            parseError = nil
            return
        }

        if !forceRefresh && !isControlRefresh,
           let listCached = ExploreListCacheStore.entry(for: source, ttl: ReadingSettings.shared.exploreCacheTTLSeconds) {
            if let cachedInfo = listCached.infoMap {
                engine.filterSelections = cachedInfo
            }
            engine.applyControls(filters: listCached.filters, controls: listCached.actionControls)
            categoryGroups = listCached.groups
            isParsingCategories = false
            parseError = nil
            let listCategories = listCached.groups.flatMap(\.categories).filter(\.isListEntry)
            if let matched = listCategories.first(where: { $0.id == listCached.selectedCategoryID }) {
                selectedCategory = matched
                books = listCached.books
                currentPage = 1
                hasMore = true
                errorMessage = nil
                isLoading = false
            } else if let first = listCategories.first {
                selectedCategory = first
                loadBooks(category: first, reset: true)
            }
            return
        }

        if !keepContent || (categoryGroups.isEmpty && engine.actionControls.isEmpty) {
            isParsingCategories = true
        }
        parseError = nil
        parseCategoryTask?.cancel()

        let sourceSnapshot = source
        let shouldForceRefresh = forceRefresh || isControlRefresh
        let timeout = ReadingSettings.shared.parsingTimeout
        parseCategoryTask = Task {
            do {
                let outcome = try await LegadoIO.run(timeout: timeout) {
                    _parseExploreCategoryOutcome(exploreUrl, source: sourceSnapshot, forceRefresh: shouldForceRefresh)
                }
                guard !Task.isCancelled else { return }
                if let info = outcome.infoMap {
                    engine.filterSelections = info
                }
                parseError = outcome.exception
                applyCategoryResults(outcome.categories, isFilterRefresh: isControlRefresh)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                parseError = error.localizedDescription
                applyCategoryResults([], isFilterRefresh: isControlRefresh)
            }
        }
    }

    private func applyCategoryResults(_ allCategories: [ExploreCategory], isFilterRefresh: Bool) {
        let split = _splitExploreCategories(allCategories)
        engine.applyControls(filters: split.filters, controls: split.actionControls)
        categoryGroups = split.groups
        isParsingCategories = false

        switch _exploreCategoryApplicationAction(
            selectedCategory: selectedCategory,
            categoryGroups: split.groups,
            isFilterRefresh: isFilterRefresh
        ) {
        case .none:
            break
        case .select(let category):
            selectCategory(category)
        case .updateSelection(let category):
            selectedCategory = category
        case .reload(let category):
            selectedCategory = category
            loadBooks(category: category, reset: true)
        }
    }

    private func selectCategory(_ category: ExploreCategory) {
        guard category.isListEntry else {
            if category.isUrlActionEntry { engine.executeExploreUrlAction(category) }
            return
        }
        guard selectedCategory != category else { return }
        selectedCategory = category
        loadBooks(category: category, reset: true)
    }

    private func loadBooks(category: ExploreCategory, reset: Bool) {
        if reset {
            loadTask?.cancel()
            loadTask = nil
            currentPage = 1
            books = []
            hasMore = true
            errorMessage = nil
            loadMoreError = nil
            isLoading = false
        } else {
            guard !isLoading else { return }
        }

        let requestPage = reset ? 1 : currentPage + 1
        isLoading = true
        loadMoreError = nil

        loadTask = Task {
            if let result = await sourceService.exploreBook(source: source, exploreUrl: category.url, page: requestPage) {
                guard !Task.isCancelled else { return }
                let appendedCount: Int
                if reset {
                    books = result
                    appendedCount = result.count
                } else {
                    let existingKeys = Set(books.map { "\($0.bookname)@\($0.author ?? "")@\($0.bookUrl)" })
                    let newBooks = result.filter { !existingKeys.contains("\($0.bookname)@\($0.author ?? "")@\($0.bookUrl)") }
                    books.append(contentsOf: newBooks)
                    appendedCount = newBooks.count
                }
                currentPage = requestPage
                hasMore = _exploreHasMoreAfterPageLoad(resultCount: result.count, appendedCount: appendedCount, reset: reset)
                errorMessage = nil
                if reset, !books.isEmpty { updateListCache() }
            } else {
                guard !Task.isCancelled else { return }
                let errMsg = sourceService.errorMessage ?? "加载失败"
                if reset { errorMessage = errMsg } else { loadMoreError = errMsg }
            }
            isLoading = false
        }
    }

    private func loadMore() {
        guard !isLoading, hasMore, loadMoreError == nil, let category = selectedCategory else { return }
        loadBooks(category: category, reset: false)
    }

    private func updateListCache() {
        guard let selectedCategory, !books.isEmpty else { return }
        ExploreListCacheStore.put(
            ExploreListCacheEntry(
                groups: categoryGroups,
                filters: engine.selectFilters,
                actionControls: engine.actionControls,
                infoMap: engine.filterSelections,
                selectedCategoryID: selectedCategory.id,
                books: books,
                date: Date()
            ),
            for: source
        )
    }

    static nonisolated func parseExploreCategoryOutcome(
        _ exploreUrl: String,
        source: BookSource? = nil,
        forceRefresh: Bool = false
    ) -> ExploreCategoryParseOutcome {
        _parseExploreCategoryOutcome(exploreUrl, source: source, forceRefresh: forceRefresh)
    }

    static nonisolated func parseExploreCategories(
        _ exploreUrl: String,
        source: BookSource? = nil,
        forceRefresh: Bool = false
    ) -> [ExploreCategory] {
        parseExploreCategoryOutcome(exploreUrl, source: source, forceRefresh: forceRefresh).categories
    }
}

struct ActionControlChipModifier: ViewModifier {
    let isCompact: Bool
    let isActive: Bool
    let lightweight: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if isCompact {
            content.glassFilterStyle()
        } else {
            content.filterSheetChipStyle(isSelected: isActive, lightweight: lightweight)
        }
    }
}

// MARK: - 发现分类解析（100% 委派 JVM）

private nonisolated func _parseExploreCategoryOutcome(
    _ exploreUrl: String,
    source: BookSource? = nil,
    forceRefresh: Bool = false
) -> ExploreCategoryParseOutcome {
    let trimmed = exploreUrl.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
        return ExploreCategoryParseOutcome(categories: [], infoMap: nil, exception: nil)
    }
    let outcome = LegadoWebBookClient.evalExploreKindsOutcome(
        source: source,
        exploreUrl: trimmed,
        forceRefresh: forceRefresh
    )
    let exception = outcome.exception?.trimmingCharacters(in: .whitespacesAndNewlines)
    let nonEmptyException = (exception?.isEmpty == false) ? exception : nil
    if let nonEmptyException {
        Logger.warning("[发现] Java exploreUrl 异常: \(nonEmptyException)")
    }
    let categories: [ExploreCategory] = (outcome.kinds ?? []).compactMap { dto in
        guard let title = dto.title, !title.isEmpty else { return nil }
        var category = ExploreCategory(title: title, url: dto.url ?? "")
        category.type = dto.type
        category.chars = dto.chars
        category.defaultValue = dto.defaultValue
        category.action = dto.action
        category.viewName = dto.viewName
        category.isActionUrl = dto.isActionUrl
        category.style = dto.style
        return category
    }
    return ExploreCategoryParseOutcome(categories: categories, infoMap: outcome.infoMap, exception: nonEmptyException)
}

// MARK: - 共享分页书单视图（用于 Feed「查看全部」及 java.open('explore'/'search')）

struct ExploreOpenedBookListView: View {
    let source: BookSource
    let title: String
    let exploreUrl: String
    let keyword: String?

    @EnvironmentObject private var sourceService: SourceService
    @Environment(\.dismiss) private var dismiss

    @State private var books: [Book] = []
    @State private var currentPage = 0
    @State private var isLoading = false
    @State private var hasMore = true
    @State private var errorMessage: String?
    @State private var selectedBook: ExploreSelectedBook?
    @State private var readingBook: Book?
    @State private var pendingReadBook: Book?
    @State private var loadTask: Task<Void, Never>?
    @State private var loadGeneration: UInt64 = 0
    @State private var pendingReadTask: Task<Void, Never>?

    var body: some View {
        List { content }
            .listStyle(.plain)
            .lfScrollContentBackground(.hidden)
            .background { ColorMixedBackground(tabPage: .explore).ignoresSafeArea() }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .task {
                if books.isEmpty && !isLoading { loadBooks(reset: true) }
            }
            .onDisappear {
                loadTask?.cancel()
                loadTask = nil
                pendingReadTask?.cancel()
                pendingReadTask = nil
            }
            .sheet(item: $selectedBook) { selection in
                BookDetailView(book: selection.book) { readBook in
                    pendingReadBook = readBook
                    selectedBook = nil
                }
                .id(selection.id)
            }
            .fullScreenCover(item: $readingBook) { book in
                ReaderRouter(book: book).id(book.id)
            }
            .lfOnChange(of: selectedBook) { _, newValue in
                if newValue == nil, let book = pendingReadBook {
                    pendingReadBook = nil
                    pendingReadTask?.cancel()
                    pendingReadTask = Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 350_000_000)
                        guard !Task.isCancelled else { return }
                        readingBook = book
                    }
                }
            }
    }

    @ViewBuilder
    private var content: some View {
        if isLoading && books.isEmpty {
            VStack(spacing: 16) {
                ProgressView().scaleEffect(1.2)
                Text("加载中...").appThemeText(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 80)
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
        } else if let errorMessage, books.isEmpty {
            LFContentUnavailableView {
                Label("加载失败", systemImage: "exclamationmark.triangle")
            } description: {
                Text(errorMessage)
            } actions: {
                Button("重试") { loadBooks(reset: true) }
                    .buttonStyle(.borderedProminent)
            }
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
        } else if books.isEmpty {
            LFContentUnavailableView(
                "暂无内容",
                systemImage: "book.closed",
                description: Text(keyword == nil ? "该分类下暂无书籍" : "没有搜索结果")
            )
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
        } else {
            ForEach(Array(books.enumerated()), id: \.offset) { _, book in
                ExploreBookCard(book: book) { selectedBook = ExploreSelectedBook(book: book) }
                    .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            }

            if hasMore && errorMessage == nil {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .padding()
                    .id(currentPage)
                    .onAppear { loadBooks(reset: false) }
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            } else if !books.isEmpty && !hasMore {
                Text("没有更多了")
                    .font(.themed(.caption))
                    .appThemeText(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding()
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            }
        }
    }

    private func loadBooks(reset: Bool) {
        if reset {
            loadTask?.cancel()
            currentPage = 0
            books = []
            hasMore = true
            errorMessage = nil
        } else {
            guard hasMore, !isLoading else { return }
        }

        let requestPage = reset ? 1 : currentPage + 1
        loadGeneration &+= 1
        let generation = loadGeneration
        isLoading = true
        loadTask = Task { @MainActor in
            let result: [Book]?
            if let keyword, !keyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                result = await sourceService.searchBook(source: source, keyword: keyword, page: requestPage)
            } else {
                result = await sourceService.exploreBook(source: source, exploreUrl: exploreUrl, page: requestPage)
            }
            guard !Task.isCancelled, loadGeneration == generation else { return }
            if let result {
                let appendedCount: Int
                if reset {
                    books = result
                    appendedCount = result.count
                } else {
                    let existingKeys = Set(books.map { "\($0.bookname)@\($0.author ?? "")@\($0.bookUrl)" })
                    let newBooks = result.filter { !existingKeys.contains("\($0.bookname)@\($0.author ?? "")@\($0.bookUrl)") }
                    books.append(contentsOf: newBooks)
                    appendedCount = newBooks.count
                }
                currentPage = requestPage
                hasMore = _exploreHasMoreAfterPageLoad(resultCount: result.count, appendedCount: appendedCount, reset: reset)
                errorMessage = nil
            } else {
                errorMessage = sourceService.errorMessage ?? "加载失败"
            }
            isLoading = false
        }
    }
}

// MARK: - 发现书籍卡片与样式修饰器

struct ExploreBookCard: View {
    let book: Book
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(alignment: .top, spacing: 14) {
                CachedAsyncImage(url: book.effectiveCoverUrl, book: book, targetSize: Self.coverSize)
                    .aspectRatio(3/4, contentMode: .fill)
                    .frame(width: Self.coverSize.width, height: Self.coverSize.height)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .shadow(color: .black.opacity(0.08), radius: 4, x: 0, y: 2)

                VStack(alignment: .leading, spacing: 6) {
                    Text(book.bookname)
                        .font(.themed(.headline))
                        .appThemeText(.primary)
                        .lineLimit(2)

                    if let author = book.author, !author.isEmpty {
                        HStack(spacing: 4) {
                            Image(systemName: "person").font(.caption2)
                            Text(author).font(.themed(.subheadline))
                        }
                        .appThemeText(.secondary)
                        .lineLimit(1)
                    }

                    let tags = BookTagMetadata(kind: book.kind, wordCount: nil).tags
                    if !tags.isEmpty {
                        HStack(spacing: 4) {
                            ForEach(tags.prefix(3), id: \.self) { tag in
                                Text(tag)
                                    .font(.themed(.caption2).weight(.medium))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .foregroundStyle(tagColor(for: tag))
                                    .background(tagColor(for: tag).opacity(0.1), in: Capsule())
                            }
                        }
                    }

                    if let lastChapter = book.lastChapter, !lastChapter.isEmpty {
                        HStack(spacing: 4) {
                            Image(systemName: "clock").font(.caption2)
                            Text(lastChapter).font(.themed(.caption))
                        }
                        .appThemeText(.tertiary)
                        .lineLimit(1)
                    }

                    if let intro = book.intro, !intro.isEmpty {
                        Text(intro.trimmingCharacters(in: .whitespacesAndNewlines))
                            .font(.themed(.caption))
                            .appThemeText(.tertiary)
                            .lineLimit(2)
                            .lineSpacing(2)
                    }
                }

                Spacer(minLength: 0)
            }
            .padding(14)
            .glassListCardStyle()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private static let coverSize = CGSize(width: 80, height: 107)

    private func tagColor(for tag: String) -> Color {
        if tag.contains("完结") || tag.contains("完本") { return .green }
        if tag.contains("连载") { return .orange }
        if tag.contains("玄幻") || tag.contains("仙侠") { return .purple }
        if tag.contains("都市") || tag.contains("现代") { return .blue }
        if tag.contains("历史") || tag.contains("军事") { return .brown }
        if tag.contains("科幻") || tag.contains("未来") { return .cyan }
        if tag.contains("恐怖") || tag.contains("悬疑") { return .red }
        if tag.contains("言情") || tag.contains("女生") { return .pink }
        if tag.contains("游戏") || tag.contains("竞技") { return .mint }
        return .secondary
    }
}

struct GlassSheetBackground: ViewModifier {
    @ObservedObject private var observedAppThemeManager = AppThemeManager.shared

    func body(content: Content) -> some View {
        if AppThemeManager.shared.disableGlassEffect {
            content.lfPresentationBackground { ColorMixedBackground(tabPage: .explore) }
        } else {
            content.lfPresentationBackground { Color.clear.lfGlassEffect(interactive: false, in: .rect(cornerRadius: 20)) }
        }
    }
}

struct ExploreFilterSheetPanelModifier: ViewModifier {
    @ObservedObject private var observedAppThemeManager = AppThemeManager.shared

    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        if AppThemeManager.shared.disableGlassEffect {
            content.background(
                (colorScheme == .dark ? Color.white.opacity(0.08) : Color.white.opacity(0.62)),
                in: RoundedRectangle(cornerRadius: 24, style: .continuous)
            )
        } else {
            content.lfGlassEffect(interactive: false, in: .rect(cornerRadius: 24))
        }
    }
}

struct ExploreFilterSheetChipModifier: ViewModifier {
    @ObservedObject private var observedAppThemeManager = AppThemeManager.shared

    let isSelected: Bool
    let lightweight: Bool

    func body(content: Content) -> some View {
        if lightweight || AppThemeManager.shared.disableGlassEffect {
            content.background(isSelected ? Color.accentColor : Color(.secondarySystemFill), in: Capsule())
        } else {
            content
                .background { if isSelected { Capsule().fill(Color.accentColor) } }
                .clipShape(Capsule())
                .lfGlassEffect(interactive: false, tint: isSelected ? Color.accentColor : nil, in: .capsule)
        }
    }
}

extension View {
    func filterSheetPanelStyle() -> some View { modifier(ExploreFilterSheetPanelModifier()) }
    func filterSheetChipStyle(isSelected: Bool, lightweight: Bool = false) -> some View {
        modifier(ExploreFilterSheetChipModifier(isSelected: isSelected, lightweight: lightweight))
    }
}
