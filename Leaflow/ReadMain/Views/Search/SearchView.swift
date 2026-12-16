import SwiftUI

// MARK: - 搜索视图
struct SearchView: View {
    @EnvironmentObject private var tabSelection: TabSelection
    @EnvironmentObject private var sourceService: SourceService
    @EnvironmentObject private var bookService: BookService
    @EnvironmentObject private var localBookService: LocalBookService
    @StateObject private var vm = SearchViewModel()
    /// ★ selectedBook 独立于 @Observable VM，避免搜索进度更新触发 sheet re-evaluation 导致 AttributeGraph 崩溃
    @State private var selectedBook: Book?
    @State private var selectedBookSources: [Book] = []
    @State private var pendingReadBook: Book?  // 等待 sheet 关闭后打开阅读器
    @State private var readingBook: Book?
    @State private var bookshelfReadingItem: BookshelfItem?
    @State private var sourceReloadTask: Task<Void, Never>?
    @State private var isSearchFieldReady = false

    private var usesSourceSearch: Bool {
        !sourceService.bookSources.isEmpty
    }

    private var searchPrompt: String {
        "书名或作者"
    }

    private var bookshelfSearchResults: [BookshelfItem] {
        let validNetworkBooks = bookService.bookshelf.filter {
            !$0.bookUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            !$0.bookname.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        let items = validNetworkBooks.map(BookshelfItem.network) + localBookService.localBooks.map(BookshelfItem.local)
        let query = vm.searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return items }

        return items.filter { item in
            item.displayTitle.lowercased().contains(query)
                || (item.displayAuthor?.lowercased().contains(query) ?? false)
        }
    }

    var body: some View {
        LFNavigationStack {
            Group {
                searchContent
                    .navigationTitle("搜索")
                    .navigationBarTitleDisplayMode(.inline)
                    .searchableIfReady(isSearchFieldReady, text: $vm.searchText, prompt: searchPrompt)
                    .toolbar {
                        ToolbarItem(placement: .navigationBarTrailing) {
                            if usesSourceSearch && vm.isSearching {
                                Button("停止") { vm.stopSearch() }
                                    .foregroundColor(.red)
                            }
                        }
                    }
            }
            .background { ColorMixedBackground(tabPage: .search).ignoresSafeArea() }
            .lfToolbarBackground(.visible, for: .tabBar)
            .onSubmit(of: .search) {
                submitSourceSearch()
            }
            .onSubmit(of: .text) {
                submitSourceSearch()
            }
            .sheet(isPresented: $vm.showGroupPicker) {
                GroupPickerSheet(
                    allGroups: vm.cachedGroups,
                    selectedGroups: $vm.selectedGroups
                )
            }
            .sheet(isPresented: $vm.showSourcePicker) {
                SingleSourcePickerSheet(
                    sources: vm.sourceService.bookSources.filter { SearchViewModel.isSearchableSource($0) },
                    onSelect: { source in
                        vm.singleSource = source
                    }
                )
            }
            .sheet(item: $selectedBook) { book in
                BookDetailView(book: book, availableSources: selectedBookSources) { readBook in
                    pendingReadBook = readBook
                    selectedBook = nil
                }
                .id(book.id)
            }
        }
        .onAppear {
            vm.initializeIfNeeded()
            vm.restoreFromCacheIfNeeded()
            consumePendingSingleSourceIfNeeded()
            scheduleSourceReload()
            scheduleSearchFieldReady()
        }
        .fullScreenCover(item: $readingBook) { book in
            ReaderRouter(book: book)
                .id(book.id)
        }
        .fullScreenCover(item: $bookshelfReadingItem) { item in
            switch item {
            case .network(let book):
                ReaderRouter(book: book)
                    .id(book.id)
            case .local(let book):
                LocalReaderView(book: book)
                    .id(book.id)
            }
        }
        .lfOnChange(of: selectedBook) { _, newValue in
            // 等待 sheet 关闭动画完成后打开全屏阅读器，避免转场冲突
            if newValue == nil, let book = pendingReadBook {
                selectedBookSources = []
                pendingReadBook = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    readingBook = book
                }
            } else if newValue == nil {
                selectedBookSources = []
            }
        }
        .lfOnChange(of: usesSourceSearch) { _, newValue in
            if !newValue {
                vm.stopSearch()
            }
        }
        // ★ 搜索结果不再随 Tab 切换清理——保留结果供换源复用
        // 但切换离开搜索 Tab 时释放 ViewModel 的显示数组（占用内存的是 filteredResults 副本）
        // SearchResultCache 保留数据供换源使用，ViewModel 下次回来从缓存恢复
        .lfOnChange(of: tabSelection.selectedTab) { _, newTab in
            if newTab == .search {
                consumePendingSingleSourceIfNeeded()
                vm.resumeSearch()
            } else {
                if vm.isSearching {
                    vm.pauseSearch()
                } else if !vm.searchResults.isEmpty {
                    vm.releaseDisplayArrays()
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .sourcesDidChange)) { _ in
            scheduleSourceReload()
        }
    }

    private func scheduleSourceReload() {
        sourceReloadTask?.cancel()
        sourceReloadTask = Task { @MainActor in
            // 合并同一帧内的重复触发，避免首次打开搜索页时卡顿
            await Task.yield()
            guard !Task.isCancelled else { return }
            await vm.loadSourcesIfNeeded()
        }
    }

    private func scheduleSearchFieldReady() {
        guard !isSearchFieldReady else { return }
        Task { @MainActor in
            // 让 searchable 在首帧之后挂载，降低与系统输入法候选服务初始化的竞争
            try? await Task.sleep(nanoseconds: 220_000_000)
            isSearchFieldReady = true
        }
    }

    @ViewBuilder
    private var searchContent: some View {
        if usesSourceSearch {
            VStack(spacing: 0) {
                filterBar

                Group {
                    if vm.searchText.isEmpty && vm.searchResults.isEmpty && !vm.isSearching {
                        searchHistoryView
                    } else if vm.isSearching || !vm.searchResults.isEmpty {
                        searchResultsView
                    } else if vm.failedSourceCount > 0 && vm.failedSourceCount == vm.totalCount {
                        LFContentUnavailableView(
                            "搜索失败",
                            systemImage: "exclamationmark.triangle",
                            description: Text("全部 \(vm.totalCount) 个配置均搜索失败\n请检查网络连接或更换关键词")
                        )
                    } else if vm.failedSourceCount > 0 {
                        LFContentUnavailableView(
                            "未找到结果",
                            systemImage: "magnifyingglass",
                            description: Text("\(vm.totalCount - vm.failedSourceCount)/\(vm.totalCount) 个配置搜索成功，但未找到匹配结果\n\(vm.failedSourceCount) 个配置搜索失败")
                        )
                    } else {
                        LFContentUnavailableView {
                            Label("未找到结果", systemImage: "magnifyingglass")
                        } description: {
                            Text("尝试其他关键词、关闭精准搜索或选择更多分组")
                        } actions: {
                            if vm.exactSearch {
                                Button("关闭精准搜索并重搜") {
                                    vm.toggleExactSearch()
                                    vm.performSearch()
                                }
                                .buttonStyle(.borderedProminent)
                            }
                            if vm.singleSource != nil || vm.selectedGroups.count < vm.cachedGroups.count {
                                Button("在全部分组重搜") {
                                    vm.singleSource = nil
                                    vm.selectedGroups = Set(vm.cachedGroups)
                                    vm.performSearch()
                                }
                                .buttonStyle(.bordered)
                            }
                        }
                    }
                }
            }
        } else {
            bookshelfSearchView
        }
    }

    private func submitSourceSearch() {
        guard usesSourceSearch else { return }
        vm.performSearch()
    }

    private func consumePendingSingleSourceIfNeeded() {
        guard let source = tabSelection.pendingSingleSource else { return }
        tabSelection.pendingSingleSource = nil
        vm.singleSource = source
    }

    // MARK: - 筛选栏
    private var filterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                // 分组选择
                Button {
                    vm.showGroupPicker = true
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "line.3.horizontal.decrease.circle")
                            .font(.system(size: 12))
                        if vm.selectedGroups.isEmpty {
                            Text("选择分组")
                        } else if vm.selectedGroups.count == vm.cachedGroups.count {
                            Text("全部分组")
                        } else {
                            Text("\(vm.selectedGroups.count)个分组")
                        }
                    }
                    .font(.themed(.subheadline))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .glassChipStyle(isSelected: !vm.selectedGroups.isEmpty)
                }
                .disabled(vm.singleSource != nil)
                .opacity(vm.singleSource != nil ? 0.5 : 1)

                // 精确搜索
                Button {
                    vm.toggleExactSearch()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: vm.exactSearch ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 12))
                        Text("精确")
                    }
                    .font(.themed(.subheadline))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .glassChipStyle(isSelected: vm.exactSearch)
                }

                // 单源搜索
                if let source = vm.singleSource {
                    HStack(spacing: 4) {
                        Button {
                            vm.showSourcePicker = true
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "scope")
                                    .font(.system(size: 12))
                                Text(source.bookSourceName)
                                    .lineLimit(1)
                            }
                            .font(.themed(.subheadline))
                            .padding(.leading, 12)
                            .padding(.vertical, 7)
                        }
                        Button {
                            vm.singleSource = nil
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.caption)
                                .appThemeText(.secondary)
                                .padding(.trailing, 8)
                                .padding(.vertical, 7)
                        }
                    }
                    .glassChipStyle(isSelected: true)
                } else {
                    Button {
                        vm.showSourcePicker = true
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "1.circle")
                                .font(.system(size: 12))
                            Text("单源")
                        }
                        .font(.themed(.subheadline))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .glassChipStyle(isSelected: false)
                    }
                }

                Button {
                    vm.toggleAggregateResults()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: vm.aggregateResults ? "square.stack.3d.up" : "square.grid.2x2")
                            .font(.system(size: 12))
                        Text("不聚合")
                    }
                    .font(.themed(.subheadline))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .glassChipStyle(isSelected: !vm.aggregateResults)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
    }

    // MARK: - 搜索历史视图
    private var searchHistoryView: some View {
        ScrollView {
            if !vm.searchHistory.isEmpty {
                SearchHistoryFlowView(
                    keywords: vm.searchHistory,
                    onTap: { keyword in
                        vm.searchText = keyword
                        vm.performSearch()
                    },
                    onDelete: { keyword in vm.removeFromHistory(keyword) },
                    onClearAll: { vm.clearSearchHistory() }
                )
            } else {
                VStack(spacing: 16) {
                    Spacer().frame(height: 80)
                    Image(systemName: "text.magnifyingglass")
                        .font(.system(size: 48, weight: .light))
                        .appThemeText(.tertiary, opacity: 0.7)
                    Text("输入书名或作者开始搜索")
                        .font(.themed(.subheadline))
                        .appThemeText(.secondary)
                }
                .frame(maxWidth: .infinity)
            }
        }
    }

    // MARK: - 搜索结果视图
    private var searchResultsView: some View {
        VStack(spacing: 0) {
            // 进度条
            if vm.isSearching {
                SearchProgressBar(
                    progress: Double(vm.searchedCount) / Double(max(vm.totalCount, 1)),
                    message: vm.searchProgress,
                    onStop: { vm.stopSearch() }
                )
            }

            // 统计栏
            if !vm.searchResults.isEmpty {
                HStack {
                    if !vm.aggregateResults {
                        Label(
                            vm.exactSearch ? "精确匹配 \(vm.filteredResults.count) 条结果" : "找到 \(vm.filteredResults.count) 条结果",
                            systemImage: "list.bullet.rectangle"
                        )
                        .font(.themed(.caption))
                        .appThemeText(.secondary)
                    } else if vm.exactSearch && vm.filteredResults.count < vm.searchResults.count {
                        Label("精确匹配 \(vm.filteredResults.count) 本（共 \(vm.searchResults.count) 本）",
                              systemImage: "text.badge.checkmark")
                            .font(.themed(.caption))
                            .appThemeText(.secondary)
                    } else {
                        Label("找到 \(vm.filteredResults.count) 本书",
                              systemImage: "books.vertical")
                            .font(.themed(.caption))
                            .appThemeText(.secondary)
                    }
                    Spacer()
                    if !vm.isSearching {
                        Button("清空") { vm.clearResults() }
                            .font(.themed(.caption))
                            .foregroundStyle(.blue)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
            }

            if !vm.isSearching && vm.filteredResults.isEmpty && !vm.searchResults.isEmpty {
                LFContentUnavailableView {
                    Label("暂无精准匹配结果", systemImage: "text.badge.checkmark")
                } description: {
                    Text("已搜索到 \(vm.searchResults.count) 本相关书籍，但均未匹配精准条件")
                } actions: {
                    if vm.exactSearch {
                        Button("关闭精准搜索") {
                            vm.toggleExactSearch()
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                // 结果列表（Equatable 视图，搜索进度更新时跳过列表 diff）
                SearchResultListContent(
                    displaySlice: Array(vm.filteredResults.prefix(vm.displayLimit)),
                    isSearching: vm.isSearching,
                    hasMoreLocal: vm.displayLimit < vm.filteredResults.count,
                    hasMoreRemotePage: !vm.isSearching && vm.hasMorePages,
                    nextPageNumber: vm.searchPage + 1,
                    totalFilteredCount: vm.filteredResults.count,
                    onSelect: { result in
                        // 使用搜索结果的第一个配置打开详情页
                        guard let book = result.sources.first else { return }
                        selectedBookSources = vm.sourcesForDisplayResult(result)
                        selectedBook = book
                    },
                    onExpandLocal: { vm.expandLocalDisplayIfNeeded() },
                    onScrollReachBottom: { vm.loadNextSearchPageIfEligibleFromScroll() },
                    onTapLoadNextPage: { vm.loadNextSearchPage(userInitiated: true) }
                )
                .equatable()
            }
        }
    }

    private var bookshelfSearchView: some View {
        VStack(spacing: 0) {
            HStack {
                let hasQuery = !vm.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                Label(
                    hasQuery ? "找到 \(bookshelfSearchResults.count) 本书" : "共 \(bookshelfSearchResults.count) 本书",
                    systemImage: "books.vertical"
                )
                .font(.themed(.caption))
                .appThemeText(.secondary)

                Spacer()

                if hasQuery {
                    Button("清空") {
                        vm.searchText = ""
                    }
                    .font(.themed(.caption))
                    .foregroundStyle(.blue)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 6)

            if bookshelfSearchResults.isEmpty {
                LFContentUnavailableView(
                    vm.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "暂无书籍" : "未找到结果",
                    systemImage: vm.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "books.vertical" : "magnifyingglass",
                    description: Text(
                        vm.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? "添加书籍后再试"
                        : "尝试其他书名或作者"
                    )
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(bookshelfSearchResults, id: \.id) { item in
                        bookshelfSearchRow(for: item)
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                            .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                    }
                }
                .listStyle(.plain)
                .lfScrollContentBackground(.hidden)
            }
        }
    }

    @ViewBuilder
    private func bookshelfSearchRow(for item: BookshelfItem) -> some View {
        switch item {
        case .network(let book):
            BookCardItem(
                book: book,
                defaultCoverVariant: nil,
                isSelected: false,
                isEditing: false,
                onDelete: {},
                onOpenReader: { openBookshelfReader(.network($0)) }
            ) {}
        case .local(let book):
            LocalBookCardItem(
                book: book,
                defaultCoverVariant: nil,
                onOpenReader: { openBookshelfReader(.local(book)) }
            )
        }
    }

    private func openBookshelfReader(_ item: BookshelfItem) {
        if bookshelfReadingItem != nil {
            bookshelfReadingItem = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                setBookshelfReadingItem(item)
            }
            return
        }
        setBookshelfReadingItem(item)
    }

    private func setBookshelfReadingItem(_ item: BookshelfItem) {
        switch item {
        case .network(let book):
            bookService.setLastReadTime(Date(), for: book.id)
            bookshelfReadingItem = .network(book)
        case .local(let book):
            localBookService.markAsReading(bookId: book.id)
            bookshelfReadingItem = .local(book)
        }
    }
}

#Preview {
    SearchView()
        .environmentObject(TabSelection())
        .environmentObject(SourceService.shared)
        .environmentObject(BookService.shared)
        .environmentObject(LocalBookService.shared)
        .environmentObject(ChapterCacheService.shared)
}
