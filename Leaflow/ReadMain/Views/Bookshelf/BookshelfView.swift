import SwiftUI
import UniformTypeIdentifiers
import Combine

extension UTType {
    static let qireaderEPUB = UTType(filenameExtension: "epub")
        ?? UTType(importedAs: "org.idpf.epub-container", conformingTo: .data)
}

/// 统一书架项类型，用于混合显示网络书籍和本地书籍
enum BookshelfItem: Identifiable {
    case network(Book)
    case local(LocalBook)

    var id: String {
        switch self {
        case .network(let book): return "network_\(book.id)"
        case .local(let book): return "local_\(book.id)"
        }
    }

    var defaultCoverKey: String {
        switch self {
        case .network(let book): return book.id
        case .local(let book): return book.id
        }
    }

    // MARK: - 统一显示属性

    var displayTitle: String {
        switch self {
        case .network(let b): return b.bookname
        case .local(let b): return b.title
        }
    }

    var displayAuthor: String? {
        switch self {
        case .network(let b): return b.author
        case .local(let b): return b.author
        }
    }

    var displayLanguage: String {
        switch self {
        case .network(let b): return b.displayLanguage
        case .local(let b): return b.displayLanguage
        }
    }

    var displayFormat: String {
        switch self {
        case .network(let b): return b.displayFormat
        case .local(let b): return b.displayFormat
        }
    }

    var displayStatus: String {
        switch self {
        case .network(let b): return b.displayStatus
        case .local(let b): return b.displayStatus
        }
    }

    var readingProgressText: String {
        switch self {
        case .network(let b): return b.readingProgressText
        case .local(let b): return b.readingProgressText
        }
    }

    var readingProgress: Double {
        switch self {
        case .network(let b): return b.readingProgress
        case .local(let b): return b.readingProgress
        }
    }
}

/// 书架显示行：网格模式一行多个 item，列表模式一行一个
private struct BookshelfDisplayRow: Identifiable {
    let id: String
    let items: [BookshelfDisplayItem]
}

private struct BookshelfDisplayItem: Identifiable {
    let item: BookshelfItem
    let defaultCoverVariant: Int?

    var id: String { item.id }
}

private struct BookshelfItemFramePreferenceKey: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]

    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

/// 仅缓存布局坐标，不参与 SwiftUI 状态发布，避免滚动时反复触发书架重绘。
private final class BookshelfItemFrameStore: ObservableObject {
    var frames: [String: CGRect] = [:]
}

struct BookshelfView: View {
    @EnvironmentObject private var bookService: BookService
    @EnvironmentObject private var localBookService: LocalBookService
    @Environment(\.colorScheme) private var colorScheme
    @StateObject private var vm = BookshelfViewModel()
    @ObservedObject private var themeManager = AppThemeManager.shared

    @AppStorage("BookshelfIsGridMode") private var isGridMode = false
    @AppStorage("BookshelfSelectedGroup") private var selectedGroup: String = "全部"
    @State private var showingImport = false
    @State private var isEditing = false
    @State private var selectedBooks: Set<String> = []
    @State private var readingItem: BookshelfItem? = nil
    @State private var readerSourceFrame: CGRect?
    @StateObject private var itemFrameStore = BookshelfItemFrameStore()
    @State private var refreshFailed: (total: Int, failed: Int)?
    @State private var showRefreshResult = false
    @State private var showAddGroup = false
    @State private var newGroupName = ""
    @State private var showGroupPicker = false
    @State private var showUITestImportActions = false
    @State private var importFile: CopiedImportFile?
    /// 多文件逐本编辑队列
    @State private var pendingImportFiles: [CopiedImportFile] = []
    @State private var showMultiImportChoice = false
    @State private var searchText = ""
    @State private var shelfRefreshToken = 0
    @EnvironmentObject private var tabSelection: TabSelection

    private var resolvedGridColumnCount: Int {
        BookshelfGridColumnSetting.sanitize(themeManager.currentTheme.bookshelfGridColumnCount)
    }

    private var gridItemSpacing: CGFloat {
        switch resolvedGridColumnCount {
        case 2...3: 16
        case 4: 12
        case 5: 8
        default: 6
        }
    }

    private var bookshelfHeaderStyle: BookshelfHeaderStyle {
        themeManager.currentTheme.bookshelfHeaderStyle
    }

    private var bookshelfListCardHeight: CGFloat {
        BookshelfListCardSizing.clampedHeight(themeManager.currentTheme.bookshelfListCardHeight)
    }

    private var bookshelfShowsTags: Bool {
        themeManager.currentTheme.bookshelfShowsTags
    }

    private var bookshelfUsesSearchHeader: Bool {
        bookshelfUsesGroupSearchHeader || bookshelfUsesLibrarySearchHeader
    }

    private var bookshelfUsesGroupSearchHeader: Bool {
        bookshelfHeaderStyle == .groupSearch
    }

    private var bookshelfUsesLibrarySearchHeader: Bool {
        bookshelfHeaderStyle == .librarySearch
    }

    private var bookshelfUsesContinueReadingHeader: Bool {
        bookshelfHeaderStyle == .continueReading
    }

    var body: some View {
        LFNavigationStack {
            bookshelfChrome
            .id(shelfRefreshToken)
            .onPreferenceChange(BookshelfItemFramePreferenceKey.self) { frames in
                itemFrameStore.frames = frames
            }
            #if targetEnvironment(simulator)
            .onAppear {
                LaunchProbe.record("shelf")
                if isUITestDiagnosticsEnabled {
                    NSLog("LeaflowUIFlow bookshelf appear service=%@ count=%d visible=%d",
                          String(describing: ObjectIdentifier(bookService)), bookService.bookshelf.count,
                          allBookshelfItems.count)
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 8) {
                    LaunchProbe.record("responsive")
                }
            }
            #endif
            .background { ColorMixedBackground(tabPage: .bookshelf).ignoresSafeArea() }
            .onReceive(bookService.$bookshelf) { _ in
                Task { @MainActor in
                    await Task.yield()
                    vm.invalidateCache()
                    shelfRefreshToken &+= 1
                }
            }
            .bookshelfPresentations(
                vm: vm,
                bookService: bookService,
                localBookService: localBookService,
                tabSelection: tabSelection,
                showingImport: $showingImport,
                isEditing: $isEditing,
                selectedBooks: $selectedBooks,
                readingItem: $readingItem,
                readerSourceFrame: $readerSourceFrame,
                refreshFailed: $refreshFailed,
                showRefreshResult: $showRefreshResult,
                showAddGroup: $showAddGroup,
                newGroupName: $newGroupName,
                showGroupPicker: $showGroupPicker,
                importFile: $importFile,
                pendingImportFiles: $pendingImportFiles,
                showMultiImportChoice: $showMultiImportChoice,
                selectedNetworkBookIds: selectedNetworkBookIds,
                selectedLocalBookIds: selectedLocalBookIds,
                selectedCount: selectedBooks.count,
                totalCount: allBookshelfItems.count,
                isTxtImport: isTxtImport,
                showNextPendingImport: showNextPendingImport,
                deleteSelectedBooks: deleteSelectedBooks,
                selectAll: selectAll
            )
            .overlay(alignment: .bottomTrailing) {
                if isUITestDiagnosticsEnabled {
                    VStack(alignment: .trailing, spacing: 4) {
                        Text("Books: \(bookService.bookshelf.count) / visible: \(allBookshelfItems.count)")
                            .accessibilityIdentifier("bookshelf.testControl.counts")
                            .accessibilityValue("\(bookService.bookshelf.count)|\(allBookshelfItems.count)|\(selectedGroup)|\(String(describing: ObjectIdentifier(bookService)))")
                        Button("测试切换网格") { isGridMode.toggle() }
                            .accessibilityIdentifier("bookshelf.testControl.toggleGrid")
                            .accessibilityValue(isGridMode ? "grid" : "list")
                        Button("测试选中新分组") { selectedGroup = "UI regression group" }
                            .accessibilityIdentifier("bookshelf.testControl.selectGroup")
                            .accessibilityValue(selectedGroup)
                        Button("测试显示全部书籍") { selectedGroup = "全部" }
                            .accessibilityIdentifier("bookshelf.testControl.selectAllGroups")
                            .accessibilityValue(selectedGroup)
                        if showUITestImportActions {
                            Button("测试 TXT") {
                                NSLog("LeaflowUIFlow diagnostic import button TXT dispatched")
                                importUITestLocalBook(fileName: "《Local UI Book》作者：Fixture.txt")
                            }
                            .accessibilityIdentifier("bookshelf.testControl.import.localFixture")
                            Button("测试 EPUB") {
                                NSLog("LeaflowUIFlow diagnostic import button EPUB dispatched")
                                importUITestLocalBook(fileName: "《UI EPUB Book》作者：Fixture.epub")
                            }
                            .accessibilityIdentifier("bookshelf.testControl.import.epubFixture")
                            Button("测试 PDF") {
                                NSLog("LeaflowUIFlow diagnostic import button PDF dispatched")
                                importUITestLocalBook(fileName: "《UI PDF Book》作者：Fixture.pdf")
                            }
                            .accessibilityIdentifier("bookshelf.testControl.import.pdfFixture")
                        } else {
                            Button("导入测试书") { showUITestImportActions = true }
                                .accessibilityIdentifier("bookshelf.testControl.import")
                        }
                    }
                    .font(.caption2)
                    .buttonStyle(.borderedProminent)
                    .padding(6)
                    .padding(.bottom, 72)
                    .padding(.trailing, 8)
                    .background(Color(uiColor: .secondarySystemBackground).opacity(0.95), in: RoundedRectangle(cornerRadius: 10))
                }
            }
        }
    }

    @ViewBuilder
    private var bookshelfChrome: some View {
        if bookshelfUsesGroupSearchHeader {
            bookshelfContent
                .safeAreaInset(edge: .top, spacing: 0) {
                    BookshelfGlassSearchField(text: $searchText)
                        .padding(.horizontal, 16)
                        .padding(.top, 4)
                        .padding(.bottom, 8)
                }
                .lfToolbarBackground(.visible, for: .tabBar)
                .navigationTitle(selectedGroup)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    groupSearchToolbarContent
                }
        } else if bookshelfUsesLibrarySearchHeader {
            bookshelfContent
                .searchable(
                    text: $searchText,
                    placement: .navigationBarDrawer(displayMode: .automatic),
                    prompt: "搜索书名或作者"
                )
                .lfToolbarBackground(.visible, for: .tabBar)
                .navigationTitle("书库")
                .toolbar {
                    standardToolbarContent
                }
        } else {
            bookshelfContent
                .lfToolbarBackground(.visible, for: .tabBar)
                .navigationTitle("")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    standardToolbarContent
                }
        }
    }

    @ToolbarContentBuilder
    private var groupSearchToolbarContent: some ToolbarContent {
        ToolbarItem(placement: .navigationBarLeading) {
            Button(action: toggleEditing) {
                Image(systemName: isEditing ? "checkmark" : "pencil")
                    .font(.system(size: 15, weight: .semibold))
            }
            .accessibilityLabel(isEditing ? "完成编辑" : "编辑书架")
            .accessibilityIdentifier("bookshelf.edit")
        }

        ToolbarItem(placement: .navigationBarTrailing) {
            groupSearchOverflowMenu
        }
    }

    private var groupSearchOverflowMenu: some View {
        Menu {
            Button {
                isGridMode.toggle()
            } label: {
                Label(isGridMode ? "切换列表" : "切换网格", systemImage: isGridMode ? "list.bullet" : "square.grid.2x2")
            }
            .accessibilityIdentifier(isUITestDiagnosticsEnabled ? "bookshelf.toggleGrid.menuAction" : "bookshelf.toggleGrid")

            Button {
                showingImport = true
            } label: {
                Label("导入书籍", systemImage: "plus")
            }
            .accessibilityIdentifier("bookshelf.import")

            if isUITestDiagnosticsEnabled {
                Button(action: { importUITestLocalBook(fileName: "《Local UI Book》作者：Fixture.txt") }) {
                    Label("导入测试 TXT", systemImage: "doc.text")
                }
                .accessibilityIdentifier("bookshelf.import.localFixture")
                Button(action: { importUITestLocalBook(fileName: "《UI EPUB Book》作者：Fixture.epub") }) {
                    Label("导入测试 EPUB", systemImage: "book.closed")
                }
                .accessibilityIdentifier("bookshelf.import.epubFixture")
                Button(action: { importUITestLocalBook(fileName: "《UI PDF Book》作者：Fixture.pdf") }) {
                    Label("导入测试 PDF", systemImage: "doc.richtext")
                }
                .accessibilityIdentifier("bookshelf.import.pdfFixture")
            }

            if showGroupFilter {
                Divider()

                Section("分组") {
                    groupSelectionMenuItems
                }

                Divider()

                Section("分组管理") {
                    groupManagementMenuItems
                }
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 16, weight: .semibold))
        }
        .accessibilityLabel("更多书架操作")
    }

    @ToolbarContentBuilder
    private var standardToolbarContent: some ToolbarContent {
        ToolbarItem(placement: .navigationBarLeading) {
            Button(action: toggleEditing) {
                Text(isEditing ? "完成" : "编辑")
            }
            .accessibilityLabel(isEditing ? "完成编辑" : "编辑书架")
            .accessibilityIdentifier("bookshelf.edit")
        }

        ToolbarItemGroup(placement: .navigationBarTrailing) {
            if showGroupFilter {
                groupSelectorMenu
            }

            Button(action: { isGridMode.toggle() }) {
                Image(systemName: isGridMode ? "list.bullet" : "square.grid.2x2")
            }
            .accessibilityLabel(isGridMode ? "切换列表" : "切换网格")
            .accessibilityIdentifier(isUITestDiagnosticsEnabled ? "bookshelf.toggleGrid.toolbar" : "bookshelf.toggleGrid")

            if isUITestDiagnosticsEnabled {
                Menu {
                    Button("导入书籍") { showingImport = true }
                        .accessibilityIdentifier("bookshelf.import.picker")
                    Button("导入测试 TXT") { importUITestLocalBook(fileName: "《Local UI Book》作者：Fixture.txt") }
                        .accessibilityIdentifier("bookshelf.import.localFixture")
                    Button("导入测试 EPUB") { importUITestLocalBook(fileName: "《UI EPUB Book》作者：Fixture.epub") }
                        .accessibilityIdentifier("bookshelf.import.epubFixture")
                    Button("导入测试 PDF") { importUITestLocalBook(fileName: "《UI PDF Book》作者：Fixture.pdf") }
                        .accessibilityIdentifier("bookshelf.import.pdfFixture")
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("导入书籍")
                .accessibilityIdentifier("bookshelf.import")
            } else {
                Button(action: { showingImport = true }) {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("导入书籍")
                .accessibilityIdentifier("bookshelf.import")
            }
        }
    }

    // MARK: - 分组筛选栏

    private var showGroupFilter: Bool {
        !bookService.isLoading && (!bookService.groups.isEmpty || !localBookService.localBooks.isEmpty)
    }

    private var groupSelectorMenu: some View {
        Menu {
            groupSelectionMenuItems

            Divider()

            groupManagementMenuItems
        } label: {
            HStack(spacing: 4) {
                Text(selectedGroup)
                    .font(.themed(.subheadline))
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .semibold))
            }
        }
        .accessibilityLabel("当前分组：\(selectedGroup)")
        .accessibilityIdentifier(isUITestDiagnosticsEnabled ? "bookshelf.groupPicker.menu" : "bookshelf.groupPicker")
    }

    @ViewBuilder
    private var groupSelectionMenuItems: some View {
        Button {
            // Menu dismiss 动画与显式动画冲突时，@AppStorage 写入可能丢失。
            selectedGroup = "全部"
        } label: {
            HStack {
                Text("全部")
                if selectedGroup == "全部" { Image(systemName: "checkmark") }
            }
        }

        ForEach(bookService.groups) { group in
            Button {
                selectedGroup = group.name
            } label: {
                HStack {
                    Text(group.name)
                    if selectedGroup == group.name { Image(systemName: "checkmark") }
                }
            }
            .accessibilityIdentifier("bookshelf.group.\(group.name)")
        }

        if !localBookService.localBooks.isEmpty {
            Button {
                selectedGroup = "本地"
            } label: {
                HStack {
                    Text("本地")
                    if selectedGroup == "本地" { Image(systemName: "checkmark") }
                }
            }
        }
    }

    @ViewBuilder
    private var groupManagementMenuItems: some View {
        Button { showAddGroup = true } label: {
            Label("新建分组", systemImage: "folder.badge.plus")
        }

        if !bookService.groups.isEmpty {
            Menu {
                ForEach(bookService.groups) { group in
                    Button(role: .destructive) {
                        if selectedGroup == group.name { selectedGroup = "全部" }
                        bookService.deleteGroup(name: group.name)
                    } label: {
                        Label(group.name, systemImage: "trash")
                    }
                }
            } label: {
                Label("删除分组", systemImage: "trash")
            }
        }
    }

    private func toggleEditing() {
        isEditing.toggle()
        if !isEditing { selectedBooks.removeAll() }
    }

    private var isUITestDiagnosticsEnabled: Bool {
        ProcessInfo.processInfo.environment["LEAFLOW_UI_DIAGNOSTICS"] == "1"
    }

    private func importUITestLocalBook(fileName: String) {
        guard isUITestDiagnosticsEnabled,
              let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let fixture = documents.appendingPathComponent(fileName)
        guard FileManager.default.fileExists(atPath: fixture.path) else {
            AppErrorPresenter.shared.error("本地 TXT UI fixture 不存在")
            return
        }
        NSLog("LeaflowUIFlow test local import fixture=%@ exists=%d", fileName, FileManager.default.fileExists(atPath: fixture.path) ? 1 : 0)
        // Reuse the production importFile binding so diagnostics cannot compete
        // with the real LocalBookImportView sheet presentation.
        NSLog("LeaflowUIFlow dispatching production local editor path=%@", fixture.path)
        importFile = CopiedImportFile(pickerCopy: fixture)
    }

    // MARK: - 书架内容

    /// 网格行模型（每行多个 item），加载中返回空避免闪烁
    private var gridRows: [BookshelfDisplayRow] {
        guard !bookService.isLoading else { return [] }
        let items = displayItems
        let columnCount = resolvedGridColumnCount
        var rows: [BookshelfDisplayRow] = []
        for i in stride(from: 0, to: items.count, by: columnCount) {
            let end = min(i + columnCount, items.count)
            let rowItems = Array(items[i..<end])
            let rowId = "grid_" + rowItems.map(\.id).joined(separator: "_")
            rows.append(BookshelfDisplayRow(id: rowId, items: rowItems))
        }
        return rows
    }

    private var listItems: [BookshelfDisplayItem] {
        guard !bookService.isLoading else { return [] }
        return displayItems
    }

    private var displayItems: [BookshelfDisplayItem] {
        let items = allBookshelfItems
        let variants = defaultCoverVariants(for: items)
        return Array(zip(items, variants)).map { item, variant in
            BookshelfDisplayItem(item: item, defaultCoverVariant: variant)
        }
    }

    private var recommendedItems: [BookshelfDisplayItem] {
        guard !bookService.isLoading else { return [] }
        return displayItems
            .sorted { recommendationScore(for: $0.item) < recommendationScore(for: $1.item) }
            .prefix(4)
            .map { $0 }
    }

    private var bookshelfContent: some View {
        List {
            if bookshelfUsesContinueReadingHeader, !isEditing, !recommendedItems.isEmpty {
                recommendationSection(items: recommendedItems)
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
            }

            if isGridMode {
                ForEach(gridRows) { row in
                    gridRowView(items: row.items)
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))
                }
            } else {
                ForEach(listItems) { item in
                    listItemView(for: item)
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                }
            }
        }
        .listStyle(.plain)
        .lfScrollContentBackground(.hidden)
        // ★ animation 仅包裹 overlay 内容，避免 isLoading 翻转时 List 行插入也被动画化（闪烁根因）
        // ★ allowsHitTesting(false)：空书架 / 加载中遮罩仅作装饰，不可拦截穿透触摸。
        .overlay {
            if bookService.isLoading {
                VStack(spacing: 16) {
                    ProgressView().scaleEffect(1.2)
                    Text("加载中...")
                        .appThemeText(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background { ColorMixedBackground(tabPage: .bookshelf).ignoresSafeArea() }
                .allowsHitTesting(false)
            } else if allBookshelfItems.isEmpty {
                VStack(spacing: 16) {
                    Image(systemName: "books.vertical")
                        .font(.system(size: 50))
                        .appThemeText(.secondary)
                    Text("书架是空的")
                        .font(.themed(.headline))
                        .appThemeText(.secondary)
                    Text("去搜索添加一些书籍吧")
                        .font(.themed(.subheadline))
                        .appThemeText(.secondary, opacity: 0.8)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background { ColorMixedBackground(tabPage: .bookshelf).ignoresSafeArea() }
                .allowsHitTesting(false)
            }
        }
        .refreshable {
            guard !vm.isRefreshing else { return }
            let group = selectedGroup
            Task { @MainActor in
                if let result = await vm.refreshAllChapters(for: group) {
                    if result.failed > 0 {
                        refreshFailed = (total: result.total, failed: result.failed)
                        showRefreshResult = true
                    }
                }
            }
        }
        .overlay(alignment: .top) {
            if vm.isRefreshing {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("刷新中 \(vm.refreshProgress)/\(vm.refreshTotal)")
                        .font(.themed(.caption))
                        .appThemeText(.secondary)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(AppThemeSurface.fill(), in: Capsule())
                .padding(.top, 8)
                .transition(.move(edge: .top).combined(with: .opacity))
                .animation(.easeInOut, value: vm.isRefreshing)
            }
        }
        .lfScrollIndicators(.hidden)
    }

    private func recommendationSection(items: [BookshelfDisplayItem]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("之前读过")
                    .font(.themed(size: 22, weight: .bold, design: .rounded))
                    .appThemeText(.primary)

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 20)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 14) {
                    ForEach(items) { displayItem in
                        recommendationCard(for: displayItem)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 8)
            }
        }
        .padding(.top, bookshelfUsesSearchHeader ? 0 : 6)
    }

    @ViewBuilder
    private func recommendationCard(for displayItem: BookshelfDisplayItem) -> some View {
        Group {
            switch displayItem.item {
            case .network(let book):
                BookCardItem(
                    book: book,
                    defaultCoverVariant: displayItem.defaultCoverVariant,
                    isSelected: false,
                    isEditing: false,
                    reservesDetailRowSpace: true,
                    listCardHeight: bookshelfListCardHeight,
                    showsTags: bookshelfShowsTags,
                    onDelete: { deleteBook(book) },
                    onOpenReader: { openReader(item: .network($0)) }
                ) {}
                .modifier(ContinueReadingCardScaleModifier(cardHeight: bookshelfListCardHeight))
            case .local(let book):
                LocalBookCardItem(
                    book: book,
                    defaultCoverVariant: displayItem.defaultCoverVariant,
                    isSelected: false,
                    isEditing: false,
                    reservesDetailRowSpace: true,
                    listCardHeight: bookshelfListCardHeight,
                    showsTags: bookshelfShowsTags,
                    onTap: nil,
                    onOpenReader: { openReader(item: .local(book)) }
                )
                .modifier(ContinueReadingCardScaleModifier(cardHeight: bookshelfListCardHeight))
            }
        }
        .trackingBookshelfFrame(for: displayItem.id)
    }

    /// 网格行视图
    @ViewBuilder
    private func gridRowView(items: [BookshelfDisplayItem]) -> some View {
        HStack(alignment: .top, spacing: gridItemSpacing) {
            ForEach(items, id: \.id) { item in
                gridItemView(for: item)
                    .frame(maxWidth: .infinity)
            }
            if items.count < resolvedGridColumnCount {
                ForEach(0..<(resolvedGridColumnCount - items.count), id: \.self) { _ in
                    Color.clear.frame(maxWidth: .infinity)
                }
            }
        }
    }

    // MARK: - 打开阅读器（进入前更新排序，退出时不再重排）

    private func openReader(item: BookshelfItem) {
        readerSourceFrame = itemFrameStore.frames[item.id]
        // 如果上次 readingItem 未被正确清除（换源后 sheet 动画冲突导致 fullScreenCover 未弹出），
        // 先重置为 nil，再延迟设置新值以确保 SwiftUI 检测到变化
        if readingItem != nil {
            readingItem = nil
            Task { @MainActor in
                try? await RuntimeSleep.sleep(for: .milliseconds(50))
                setReadingItem(item)
            }
            return
        }
        setReadingItem(item)
    }

    private func setReadingItem(_ item: BookshelfItem) {
        switch item {
        case .network(let book):
            // 进入前先更新阅读时间，触发书架重排
            bookService.setLastReadTime(Date(), for: book.id)
            readingItem = .network(book)
        case .local(let book):
            localBookService.markAsReading(bookId: book.id)
            readingItem = .local(book)
        }
    }

    /// 网格单元格
    @ViewBuilder
    private func gridItemView(for displayItem: BookshelfDisplayItem) -> some View {
        Group {
            switch displayItem.item {
            case .network(let book):
                BookGridItem(
                    book: book,
                    defaultCoverVariant: displayItem.defaultCoverVariant,
                    isSelected: selectedBooks.contains(displayItem.id),
                    isEditing: isEditing,
                    onDelete: { deleteBook(book) },
                    onOpenReader: { openReader(item: .network($0)) }
                ) {
                    if isEditing { toggleSelection(displayItem.id) }
                }
                .accessibilityIdentifier("bookshelf.book." + book.bookname)
            case .local(let book):
                LocalBookGridItem(
                    book: book,
                    defaultCoverVariant: displayItem.defaultCoverVariant,
                    isSelected: selectedBooks.contains(displayItem.id),
                    isEditing: isEditing,
                    onTap: { if isEditing { toggleSelection(displayItem.id) } },
                    onOpenReader: { openReader(item: .local(book)) }
                )
                .accessibilityIdentifier("bookshelf.book." + book.title)
            }
        }
        .trackingBookshelfFrame(for: displayItem.id)
    }

    /// 列表单元格
    @ViewBuilder
    private func listItemView(for displayItem: BookshelfDisplayItem) -> some View {
        Group {
            switch displayItem.item {
            case .network(let book):
                BookCardItem(
                    book: book,
                    defaultCoverVariant: displayItem.defaultCoverVariant,
                    isSelected: selectedBooks.contains(displayItem.id),
                    isEditing: isEditing,
                    reservesDetailRowSpace: true,
                    listCardHeight: bookshelfListCardHeight,
                    showsTags: bookshelfShowsTags,
                    onDelete: { deleteBook(book) },
                    onOpenReader: { openReader(item: .network($0)) }
                ) {
                    if isEditing { toggleSelection(displayItem.id) }
                }
                .accessibilityIdentifier("bookshelf.book." + book.bookname)
            case .local(let book):
                LocalBookCardItem(
                    book: book,
                    defaultCoverVariant: displayItem.defaultCoverVariant,
                    isSelected: selectedBooks.contains(displayItem.id),
                    isEditing: isEditing,
                    reservesDetailRowSpace: true,
                    listCardHeight: bookshelfListCardHeight,
                    showsTags: bookshelfShowsTags,
                    onTap: { if isEditing { toggleSelection(displayItem.id) } },
                    onOpenReader: { openReader(item: .local(book)) }
                )
                .accessibilityIdentifier("bookshelf.book." + book.title)
            }
        }
        .trackingBookshelfFrame(for: displayItem.id)
    }

    private func defaultCoverVariants(for items: [BookshelfItem]) -> [Int?] {
        var previousVariant: Int?
        return items.map { item in
            let variant = AppThemeManager.shared.stableDefaultCoverVariant(
                for: item.defaultCoverKey,
                colorScheme: colorScheme,
                avoiding: previousVariant
            )
            if let variant {
                previousVariant = variant
            }
            return variant
        }
    }

    private func recommendationScore(for item: BookshelfItem) -> Int {
        let daySeed = Calendar.current.ordinality(of: .day, in: .era, for: Date()) ?? 0
        var hasher = Hasher()
        hasher.combine(daySeed)
        hasher.combine(selectedGroup)
        hasher.combine(item.id)
        return hasher.finalize()
    }

    // MARK: - 辅助方法

    /// 混合书架项（网络书籍 + 本地书籍，按最近阅读排序，支持搜索过滤）
    private var allBookshelfItems: [BookshelfItem] {
        // Read the explicit redraw token so iOS 15 invalidates this computed
        // view even when nested @Published delivery races with a list snapshot.
        let _ = vm.shelfRevision
        let items = vm.allBookshelfItems(for: selectedGroup)
        guard bookshelfUsesSearchHeader else { return items }
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return items }
        return items.filter { item in
            item.displayTitle.lowercased().contains(query)
            || (item.displayAuthor?.lowercased().contains(query) ?? false)
        }
    }

    /// 从选中集合中提取网络书籍的原始 ID（用于分组操作）
    private var selectedNetworkBookIds: [String] {
        allBookshelfItems.compactMap { item in
            guard selectedBooks.contains(item.id) else { return nil }
            if case .network(let book) = item { return book.id }
            return nil
        }
    }

    /// 从选中集合中提取本地书籍的原始 ID（用于分组操作）
    private var selectedLocalBookIds: [String] {
        allBookshelfItems.compactMap { item in
            guard selectedBooks.contains(item.id) else { return nil }
            if case .local(let book) = item { return book.id }
            return nil
        }
    }

    private func toggleSelection(_ id: String) {
        if selectedBooks.contains(id) {
            selectedBooks.remove(id)
        } else {
            selectedBooks.insert(id)
        }
    }

    /// 从多文件队列中取出下一个 URL 弹出编辑界面
    private func showNextPendingImport() {
        guard !pendingImportFiles.isEmpty else { return }
        let next = pendingImportFiles.removeFirst()
        // 延迟一点确保上一个 sheet 已关闭
        Task { @MainActor in
            try? await RuntimeSleep.sleep(for: .milliseconds(350))
            importFile = next
        }
    }

    private func isTxtImport(_ url: URL) -> Bool {
        url.pathExtension.lowercased() == "txt"
    }

    private func selectAll() {
        let allIds = allBookshelfItems.map { $0.id }
        if selectedBooks.count == allIds.count {
            selectedBooks.removeAll()
        } else {
            selectedBooks = Set(allIds)
        }
    }

    private func deleteSelectedBooks() {
        vm.deleteSelectedBooks(selection: selectedBooks, items: allBookshelfItems)
        selectedBooks.removeAll()
        isEditing = false
    }

    private func deleteBook(_ book: Book) {
        vm.deleteBook(book)
    }
}

private struct BookshelfGlassSearchField: View {
    @Binding var text: String
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 16, weight: .medium))
                .appThemeText(.secondary)

            TextField("搜索书名或作者", text: $text)
                .focused($isFocused)
                .textFieldStyle(.plain)
                .textInputAutocapitalization(.never)
                .disableAutocorrection(true)
                .submitLabel(.search)
                .font(.themed(.body))

            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 16, weight: .medium))
                        .appThemeText(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清空搜索")
            }
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity)
        .frame(height: 46)
        .contentShape(Capsule())
        .onTapGesture { isFocused = true }
        .lfGlassEffect(in: .capsule)
    }
}

private struct ContinueReadingCardScaleModifier: ViewModifier {
    private let sourceWidth: CGFloat = 340
    private let scale: CGFloat = 0.82
    private let cornerRadius: CGFloat = 14
    let cardHeight: CGFloat

    func body(content: Content) -> some View {
        let sourceHeight = BookshelfListCardSizing.clampedHeight(cardHeight)
        content
            .frame(width: sourceWidth, height: sourceHeight, alignment: .topLeading)
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .scaleEffect(scale, anchor: .topLeading)
            .frame(width: sourceWidth * scale, height: sourceHeight * scale, alignment: .topLeading)
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius * scale, style: .continuous))
    }
}

private extension View {
    func trackingBookshelfFrame(for id: String) -> some View {
        background(
            GeometryReader { proxy in
                Color.clear.preference(
                    key: BookshelfItemFramePreferenceKey.self,
                    value: [id: proxy.frame(in: .global)]
                )
            }
        )
    }
}

#Preview {
    BookshelfView()
        .environmentObject(BookService.shared)
        .environmentObject(LocalBookService.shared)
        .environmentObject(ChapterCacheService.shared)
}
