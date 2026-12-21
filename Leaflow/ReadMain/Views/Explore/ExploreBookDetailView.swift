import SwiftUI

enum BookDetailAutoFetchPolicy {
    @MainActor
    static func shouldAutoFetchBookInfo(for book: Book, source: BookSource?) -> Bool {
        guard let source else { return false }
        let supportsBookInfoRequest = source.ruleBookInfo != nil || source.ruleSearch != nil
        guard supportsBookInfoRequest else { return false }
        return !BookService.shared.hasCompletedBookInfo(for: book)
    }
}

/// 书籍详情页（全屏 sheet，通用组件：发现/搜索/阅读器均可使用）
/// 采用液态玻璃设计风格：封面居左 + 玻璃信息卡片 + 丰富书籍元数据
struct BookDetailView: View {
    let book: Book
    let onRead: (Book) -> Void
    var initialChapters: [Chapter]? = nil
    var availableSources: [Book] = []
    private static let inlineSourcePreviewLimit = 12

    init(
        book: Book,
        availableSources: [Book] = [],
        onRead: @escaping (Book) -> Void,
        initialChapters: [Chapter]? = nil
    ) {
        let deduplicatedSources = Self.deduplicatedSourceCandidates(availableSources)
        self.book = book
        self.availableSources = availableSources
        self.onRead = onRead
        self.initialChapters = initialChapters
        _trackedAvailableSources = State(initialValue: Array(deduplicatedSources.prefix(Self.inlineSourcePreviewLimit)))
        _trackedAvailableSourceCount = State(initialValue: deduplicatedSources.count)
    }

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var bookService: BookService
    @EnvironmentObject private var sourceService: SourceService
    @State private var showFullIntro = false
    @State private var addedToShelf = false
    @State private var isRefreshing = false
    @State private var refreshedBook: Book?
    @State private var loginSource: BookSource?
    @State private var showVariableEditor = false
    @State private var showBookVariableEditor = false
    @State private var showSourceEditor = false
    @State private var sourceVariable: String = ""
    @State private var bookVariable: String = ""
    @State private var showChangeSource = false
    @State private var showAllChapters = false
    @State private var chapters: [Chapter] = []
    @State private var isLoadingChapters = false
    @State private var chaptersLoaded = false
    @State private var selectedBookType: Int = 0  // 0=文本 1=音频 2=漫画
    @State private var skipUpdate = false
    @State private var showBookTypePicker = false
    @State private var switchingSourceKey: String?
    @State private var trackedAvailableSources: [Book] = []
    @State private var trackedAvailableSourceCount: Int = 0
    @State private var showBookshelfGroupPicker = false
    @StateObject private var changeSourceCache = ChangeSourceCache()
    @State private var refreshTask: Task<Void, Never>?

    private struct InlineSourceRowItem: Identifiable {
        let id: String
        let book: Book
        let isLast: Bool
    }

    private var displayBook: Book { refreshedBook ?? book }

    private var shelfService: BookService { .shared }

    private var bookshelfBook: Book? {
        shelfService.bookshelf.first { $0.originKey == displayBook.originKey }
    }

    private var isInBookshelf: Bool {
        addedToShelf || shelfService.bookshelf.contains { $0.originKey == displayBook.originKey }
    }

    private var bookshelfGroupPickerTitle: String {
        isInBookshelf ? "调整书架分组" : "选择分组加入书架"
    }

    private var currentGroupValue: String {
        normalizedBookshelfGroupName((bookshelfBook ?? displayBook).group) ?? "未分组"
    }

    private var updateToggleValue: String {
        skipUpdate ? "开启更新" : "关闭更新"
    }

    private var bookSource: BookSource? {
        guard let url = displayBook.bookSourceUrl else { return nil }
        return sourceService.getSource(byUrl: url)
    }

    private func currentSourceVariable() -> String {
        guard let url = displayBook.bookSourceUrl else { return "" }
        return BookSource.sourceVariable(forUrl: url) ?? ""
    }

    private var sourceName: String? { bookSource?.bookSourceName }

    private var hasLogin: Bool {
        guard let source = bookSource else { return false }
        return source.loginUrl != nil && !(source.loginUrl?.isEmpty ?? true)
    }

    private var shouldTrackSearchSources: Bool {
        !availableSources.isEmpty
    }

    private var trackedSourceBookname: String {
        book.bookname
    }

    private var trackedSourceAuthor: String? {
        book.author
    }

    private var trackedSearchObservationKey: String {
        guard shouldTrackSearchSources else { return "" }
        return "\(trackedSourceBookname.lowercased())#\((trackedSourceAuthor ?? "").lowercased())"
    }

    private var trackedSourceBaseCandidates: [Book] {
        if displayBook.bookSourceUrl?.isEmpty == false {
            return availableSources + [displayBook]
        }
        return availableSources
    }

    private var inlineSourceOptions: [Book] {
        var candidates = trackedAvailableSources
        let currentKey = sourceIdentity(for: displayBook)

        if let index = candidates.firstIndex(where: { sourceIdentity(for: $0) == currentKey }) {
            candidates[index] = displayBook
        } else if displayBook.bookSourceUrl?.isEmpty == false {
            candidates.insert(displayBook, at: 0)
        }

        var seen = Set<String>()
        var deduped: [Book] = []
        for candidate in candidates {
            let key = sourceIdentity(for: candidate)
            if seen.insert(key).inserted {
                deduped.append(candidate)
            }
        }

        if let currentIndex = deduped.firstIndex(where: { sourceIdentity(for: $0) == currentKey }), currentIndex > 0 {
            let current = deduped.remove(at: currentIndex)
            deduped.insert(current, at: 0)
        }

        return deduped
    }

    private var inlineSourceTotalCount: Int {
        max(trackedAvailableSourceCount, inlineSourceOptions.count)
    }

    private var shouldShowInlineSources: Bool {
        shouldTrackSearchSources || inlineSourceTotalCount > 1 || inlineSourceOptions.count > 1
    }

    private var inlineSourceRows: [InlineSourceRowItem] {
        let options = inlineSourceOptions
        return options.enumerated().map { index, candidate in
            InlineSourceRowItem(
                id: sourceIdentity(for: candidate),
                book: candidate,
                isLast: index == options.count - 1
            )
        }
    }

    private var shouldShowInlineSourceOverflowButton: Bool {
        inlineSourceTotalCount > inlineSourceRows.count
    }

    var body: some View {
        LFNavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    headerSection
                    actionButtonsRow
                    if ProcessInfo.processInfo.environment["LEAFLOW_UI_DIAGNOSTICS"] == "1" {
                    Text("In bookshelf: \(isInBookshelf ? "yes" : "no") · count: \(shelfService.bookshelf.count)")
                        .accessibilityIdentifier("book.detail.testShelfState")
                        .accessibilityValue("\(isInBookshelf ? 1 : 0)|\(shelfService.bookshelf.count)|\(displayBook.originKey)|\(String(describing: ObjectIdentifier(shelfService)))")
                    }

                    metadataBar

                    if let intro = displayBook.intro, !intro.isEmpty {
                        introCard(intro)
                    }

                    // 目录概览（第一章 + 最新章节）
                    chapterOverview

                    // 来源（可换源）
                    sourceCard
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 40)
            }
            .lfScrollContentBackground(.hidden)
            .background { ColorMixedBackground(tabPage: .explore).ignoresSafeArea() }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Text("作品详情")
                        .font(.themed(.headline).weight(.semibold))
                        .appThemeText(.secondary)
                        .lineLimit(1)
                }
                ToolbarItem(placement: .navigationBarLeading) {
                    Button { dismiss() } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 17, weight: .semibold))
                            .appThemeText(.secondary)
                    }
                    .accessibilityIdentifier("book.detail.close")
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    moreMenu
                }
            }
        }
        .modifier(GlassSheetBackground())
        .onAppear {
            if ProcessInfo.processInfo.environment["LEAFLOW_UI_DIAGNOSTICS"] == "1" {
                NSLog("LeaflowUIFlow detail appeared service=%@ count=%d inBookshelf=%d addedState=%d book=%@ key=%@",
                          String(describing: ObjectIdentifier(shelfService)), shelfService.bookshelf.count,
                      isInBookshelf ? 1 : 0, addedToShelf ? 1 : 0, displayBook.bookname, displayBook.originKey)
            }
        }
        .sourceLogin(source: $loginSource)
        .sheet(isPresented: $showVariableEditor) {
            variableEditorSheet
        }
        .sheet(isPresented: $showSourceEditor) {
            if let source = bookSource {
                EditableSourceView(source: source, dismissOnSave: true)
            }
        }
        .sheet(isPresented: $showBookshelfGroupPicker) {
            SourceGroupPickerSheet(
                existingGroups: bookService.groups.map(\.name),
                onSelect: applyBookshelfGroupSelection,
                currentGroup: bookshelfBook?.group,
                title: bookshelfGroupPickerTitle
            )
        }
        .sheet(isPresented: $showBookVariableEditor) {
            bookVariableEditorSheet
        }
        .sheet(isPresented: $showChangeSource) {
            ChangeSourceView(book: displayBook, onSourceChanged: { newBook in
                refreshedBook = newBook
                startSourceChangeRefresh(newBook)
            }, cache: changeSourceCache)
        }
        .sheet(isPresented: $showAllChapters) {
            ReaderChapterListView(
                chapters: chapters,
                currentIndex: -1
            ) { selectedIndex in
                if let chapter = chapters.first(where: { $0.index == selectedIndex }) {
                    readFromChapter(chapter)
                }
            }
        }
        .lfPresentationDetents([.large])
        .lfPresentationDragIndicator(.hidden)
        .lfPresentationContentInteraction(.scrolls)
        .confirmationDialog("选择书籍类型", isPresented: $showBookTypePicker, titleVisibility: .visible) {
            ForEach(bookTypeOptions, id: \.value) { item in
                Button(item.title) {
                    applyBookTypeSelection(item.value)
                }
            }
        }
        .modifier(GlobalJSToastModifier())
        .task {
            let source = bookSource
            var didFetchBookInfo = false
            let shouldAutoFetchBookInfo = refreshedBook == nil && BookDetailAutoFetchPolicy.shouldAutoFetchBookInfo(for: book, source: source)
            if shouldAutoFetchBookInfo, let source {
                if let updated = await sourceService.getBookInfo(source: source, book: book) {
                    let merged = mergedFetchedBookWithLocalState(updated, base: book)
                    bookService.markBookInfoCompleted(for: merged)
                    refreshedBook = merged
                    syncAuxiliaryState(with: merged)
                    didFetchBookInfo = true
                }
            }
            if let cached = initialChapters, !cached.isEmpty {
                chapters = cached
                chaptersLoaded = true
            } else {
                await loadChapters(isFromBookInfo: didFetchBookInfo)
            }
        }
        .task(id: trackedSearchObservationKey) {
            await observeTrackedSearchSourcesIfNeeded()
        }
        .onAppear {
            replaceTrackedAvailableSourcesIfNeeded(trackedSourceBaseCandidates)
            syncAuxiliaryState(with: displayBook)
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("JSBridge_refreshBookInfo"))) { notification in
            guard let currentKey = bookSource?.bookSourceUrl,
                  let key = notification.userInfo?["sourceKey"] as? String,
                  key == currentKey else { return }
            refreshBookInfo()
        }
        .onDisappear {
            refreshTask?.cancel()
            refreshTask = nil
        }
    }

    // MARK: - 书籍类型

    private var bookTypeOptions: [(value: Int, title: String, icon: String, color: Color)] {
        [
            (0, "文本", "doc.plaintext", .teal),
            (1, "音频", "headphones", .orange),
            (2, "漫画", "photo.on.rectangle", .pink)
        ]
    }

    private var currentBookTypeOption: (value: Int, title: String, icon: String, color: Color) {
        bookTypeOptions.first(where: { $0.value == selectedBookType }) ?? bookTypeOptions[0]
    }

    private func applyBookTypeSelection(_ value: Int) {
        guard selectedBookType != value else { return }

        selectedBookType = value

        var bookToUpdate = displayBook
        bookToUpdate.putVariable("bookType", String(value))
        refreshedBook = bookToUpdate
        if isInBookshelf {
            bookService.updateBook(bookToUpdate)
        }
    }

    private func toggleSkipUpdate() {
        skipUpdate.toggle()
        var bookToUpdate = displayBook
        bookToUpdate.putVariable("skipUpdate", skipUpdate ? "true" : nil)
        refreshedBook = bookToUpdate
        if isInBookshelf {
            bookService.updateBook(bookToUpdate)
        }
    }

    // MARK: - 更多菜单（单按钮）

    private var moreMenu: some View {
        Menu {
            // 刷新书籍
            Button {
                refreshBookInfo()
            } label: {
                Label("刷新书籍信息", systemImage: "arrow.clockwise")
            }
            .disabled(isRefreshing)

            // 登录（仅配置有 loginUrl 时显示）
            if hasLogin {
                Button {
                    loginSource = bookSource
                } label: {
                    Label("配置登录", systemImage: "person.crop.circle")
                }
            }

            // 源变量
            if bookSource != nil {
                Button {
                    showVariableEditor = true
                } label: {
                    Label("源变量", systemImage: "curlybraces")
                }
            }

            // 书籍变量
            Button {
                showBookVariableEditor = true
            } label: {
                Label("书籍变量", systemImage: "curlybraces.square")
            }

            Button {
                showBookshelfGroupPicker = true
            } label: {
                Label(bookshelfGroupPickerTitle, systemImage: isInBookshelf ? "folder" : "folder.badge.plus")
            }

            // 编辑配置
            if bookSource != nil {
                Button {
                    showSourceEditor = true
                } label: {
                    Label("编辑配置", systemImage: "pencil.and.list.clipboard")
                }
            }

            // 在浏览器中打开（优先 bookUrl，降级到 bookSourceUrl）
            let explorerOpenUrl = BrowserHelper.canOpen(displayBook.bookUrl) ? displayBook.bookUrl
                : BrowserHelper.canOpen(displayBook.bookSourceUrl ?? "") ? displayBook.bookSourceUrl : nil
            if let explorerOpenUrl {
                Button {
                    BrowserHelper.open(explorerOpenUrl)
                } label: {
                    Label("在浏览器中打开", systemImage: "safari")
                }
            }
        } label: {
            if isRefreshing {
                ProgressView()
                    .scaleEffect(0.8)
            } else {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 18))
                    .symbolRenderingMode(.hierarchical)
                    .appThemeText(.secondary)
            }
        }
        .appThemeTint(.secondary)
    }

    // MARK: - 顶部封面 + 信息卡片

    private var headerSection: some View {
        let coverWidth: CGFloat = 88
        let coverHeight: CGFloat = 118

        return HStack(alignment: .top, spacing: 14) {
            CachedAsyncImage(url: displayBook.effectiveCoverUrl, book: displayBook)
                .aspectRatio(3/4, contentMode: .fill)
                .frame(width: coverWidth, height: coverHeight)
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                .shadow(color: .black.opacity(0.2), radius: 8, x: 0, y: 4)
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(.white.opacity(0.15), lineWidth: 0.5)
                )

            VStack(alignment: .leading, spacing: 0) {
                Spacer(minLength: 0)

                VStack(alignment: .leading, spacing: 6) {
                    Text(displayBook.bookname)
                        .font(.themed(.title3).weight(.semibold))
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    if let author = displayBook.author, !author.isEmpty {
                        Label(author, systemImage: "person.fill")
                            .font(.themed(.footnote))
                            .appThemeText(.secondary)
                            .lineLimit(1)
                    }

                    let metadata = BookTagMetadata(book: displayBook)
                    if !metadata.isEmpty {
                        BookMetadataTagWrap(metadata: metadata)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, minHeight: coverHeight, alignment: .leading)
        }
        .padding(12)
        .glassBookCardStyle()
    }

    // MARK: - 操作按钮行

    private var actionButtonsRow: some View {
        HStack(spacing: 12) {
            Button {
                onRead(displayBook)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "book.fill")
                        .font(.system(size: 14))
                    Text("开始阅读")
                        .font(.themed(.subheadline).weight(.semibold))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .glassChipStyle(isSelected: true)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("book.detail.read")

            Button {
                if ProcessInfo.processInfo.environment["LEAFLOW_UI_DIAGNOSTICS"] == "1" {
                    NSLog("LeaflowUIFlow detail addShelf tapped inBookshelf=%d book=%@ originKey=%@ service=%@",
                          isInBookshelf ? 1 : 0, displayBook.bookname, displayBook.originKey,
                          String(describing: ObjectIdentifier(shelfService)))
                }
                if !isInBookshelf {
                    addedToShelf = shelfService.addBook(displayBook)
                    if ProcessInfo.processInfo.environment["LEAFLOW_UI_DIAGNOSTICS"] == "1" {
                        NSLog("LeaflowUIFlow detail addShelf result=%d count=%d",
                              addedToShelf ? 1 : 0, shelfService.bookshelf.count)
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: isInBookshelf ? "checkmark" : "plus")
                        .font(.system(size: 13, weight: .semibold))
                    Text(isInBookshelf ? "已在书架" : "加入书架")
                        .font(.themed(.subheadline).weight(.medium))
                        .accessibilityIdentifier("book.detail.addShelf.label")
                        .accessibilityValue(isInBookshelf ? "in-bookshelf" : "not-in-bookshelf")
                }
                .appThemeText(isInBookshelf ? .secondary : .primary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .glassChipStyle(isSelected: false)
            }
            .buttonStyle(.plain)
            .disabled(isInBookshelf)
            .accessibilityIdentifier("book.detail.addShelf")
        }
    }

    private func applyBookshelfGroupSelection(_ groupName: String?) {
        let normalizedGroupName = normalizedBookshelfGroupName(groupName)

        if let normalizedGroupName,
           !bookService.groups.contains(where: { $0.name == normalizedGroupName }) {
            _ = bookService.addGroup(name: normalizedGroupName)
        }

        if let bookshelfBook {
            bookService.setBookGroup(bookId: bookshelfBook.id, groupName: normalizedGroupName)
            addedToShelf = true
            return
        }

        let added = bookService.addBook(displayBook)
        addedToShelf = added

        guard added,
              let addedBook = self.bookshelfBook else {
            return
        }

        bookService.setBookGroup(bookId: addedBook.id, groupName: normalizedGroupName)
    }

    private func normalizedBookshelfGroupName(_ groupName: String?) -> String? {
        guard let groupName else { return nil }
        let trimmed = groupName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    // MARK: - 元信息条

    private var metadataBar: some View {
        HStack(spacing: 0) {
            groupMetadataItem

            metadataDivider

            bookTypeMetadataItem

            metadataDivider

            updateMetadataItem
        }
        .padding(.vertical, 14)
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity)
        .glassBookCardStyle()
    }

    private var metadataDivider: some View {
        Divider()
            .frame(height: 30)
            .padding(.horizontal, 2)
    }

    private var groupMetadataItem: some View {
        Button {
            showBookshelfGroupPicker = true
        } label: {
            metadataLabel(
                icon: "folder.fill",
                title: "分组",
                value: currentGroupValue,
                color: .blue
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var bookTypeMetadataItem: some View {
        let option = currentBookTypeOption

        return Button {
            showBookTypePicker = true
        } label: {
            VStack(spacing: 5) {
                Image(systemName: option.icon)
                    .font(.system(size: 18))
                    .foregroundStyle(option.color)
                Text("类型")
                    .font(.themed(.caption2))
                    .appThemeText(.tertiary)
                Text(option.title)
                    .font(.themed(.caption).weight(.semibold))
                    .appThemeText(.primary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var updateMetadataItem: some View {
        Button {
            toggleSkipUpdate()
        } label: {
            metadataLabel(
                icon: skipUpdate ? "bell.slash.fill" : "bell.fill",
                title: "更新",
                value: updateToggleValue,
                color: skipUpdate ? .secondary : .orange
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func metadataLabel(icon: String, title: String, value: String, color: Color) -> some View {
        VStack(spacing: 5) {
            Image(systemName: icon)
                .font(.system(size: 18))
                .foregroundStyle(color)
            Text(title)
                .font(.themed(.caption2))
                .appThemeText(.tertiary)
            Text(value)
                .font(.themed(.caption).weight(.semibold))
                .appThemeText(.primary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - 通用信息卡片

    private func infoCard<Content: View>(
        icon: String,
        title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: icon)
                .font(.themed(.caption).weight(.semibold))
                .appThemeText(.secondary)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .glassBookCardStyle()
    }

    // MARK: - 简介卡片

    private func introCard(_ intro: String) -> some View {
        let trimmed = intro.trimmingCharacters(in: .whitespacesAndNewlines)
        let isLong = trimmed.count > 100

        return infoCard(icon: "text.alignleft", title: "简介") {
            VStack(alignment: .leading, spacing: 8) {
                Text(trimmed)
                    .font(.themed(.subheadline))
                    .appThemeText(.primary)
                    .lineSpacing(5)
                    .lineLimit(showFullIntro ? nil : 4)

                if isLong {
                    Button {
                        showFullIntro.toggle()
                    } label: {
                        HStack(spacing: 4) {
                            Text(showFullIntro ? "收起" : "展开全部")
                                .font(.themed(.caption).weight(.medium))
                            Image(systemName: showFullIntro ? "chevron.up" : "chevron.down")
                                .font(.caption2)
                        }
                        .foregroundStyle(Color.accentColor)
                    }
                }
            }
        }
    }

    // MARK: - 目录概览（第一章 + 最新章节）

    private var chapterOverview: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("目录", systemImage: "list.bullet")
                    .font(.themed(.caption).weight(.semibold))
                    .appThemeText(.secondary)

                Spacer()

                if chapters.count > 1 {
                    Button {
                        showAllChapters = true
                    } label: {
                        HStack(spacing: 3) {
                            Text("共\(chapters.count)章")
                                .font(.themed(.caption))
                            Image(systemName: "chevron.right")
                                .font(.caption2)
                        }
                        .foregroundStyle(Color.accentColor)
                    }
                }
            }

            if isLoadingChapters {
                HStack(spacing: 8) {
                    ProgressView().scaleEffect(0.8)
                    Text("加载目录中...")
                        .font(.themed(.subheadline))
                        .appThemeText(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.vertical, 6)
            } else if chapters.isEmpty {
                Text(chaptersLoaded ? "暂无目录信息" : "获取目录失败")
                    .font(.themed(.subheadline))
                    .appThemeText(.tertiary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 6)
            } else {
                VStack(spacing: 0) {
                    Button {
                        readFromChapter(chapters.first!)
                    } label: {
                        chapterRow(chapters.first!, label: "首章", color: .secondary)
                    }
                    .buttonStyle(.plain)

                    if chapters.count > 1 {
                        Divider().padding(.vertical, 4)

                        Button {
                            readFromChapter(chapters.last!)
                        } label: {
                            chapterRow(chapters.last!, label: "最新", color: .accentColor)
                        }
                        .buttonStyle(.plain)
                    }

                    if let updateTime = chapters.last?.updateTime, !updateTime.isEmpty {
                        Divider().padding(.vertical, 4)
                        HStack(spacing: 4) {
                            Image(systemName: "clock")
                                .font(.caption2)
                            Text("更新于 \(updateTime)")
                                .font(.themed(.caption))
                        }
                        .appThemeText(.tertiary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 2)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .glassBookCardStyle()
    }

    private func chapterRow(_ chapter: Chapter, label: String, color: Color) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.themed(size: 10, weight: .semibold))
                .foregroundStyle(color)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(color.opacity(0.12), in: Capsule())

            Text(chapter.name)
                .font(.themed(.subheadline))
                .appThemeText(.primary)
                .lineLimit(1)

            Spacer(minLength: 0)

            if chapter.showsLockedIndicator {
                Image(systemName: "lock.fill")
                    .font(.caption2)
                    .foregroundStyle(.orange)
            }
        }
        .padding(.vertical, 5)
    }

    private func readFromChapter(_ chapter: Chapter) {
        var targetBook = displayBook
        targetBook.durChapterIndex = chapter.index
        targetBook.durChapterPos = 0
        targetBook.durChapterTitle = chapter.name
        targetBook.webViewScrollProgress = nil

        if isInBookshelf {
            bookService.updateBook(targetBook)
        }

        // 如果从章节列表 sheet 跳转，需要先关闭章节列表再触发 onRead，
        // 避免嵌套 sheet 同时 dismiss 导致回调丢失
        if showAllChapters {
            showAllChapters = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                onRead(targetBook)
            }
        } else {
            onRead(targetBook)
        }
    }

    // MARK: - 来源卡片（搜索结果页可直接切换来源）

    @ViewBuilder
    private var sourceCard: some View {
        if shouldShowInlineSources {
            inlineSourcesCard
        } else if let sourceUrl = displayBook.bookSourceUrl, !sourceUrl.isEmpty {
            Button {
                showChangeSource = true
            } label: {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("来源", systemImage: "globe")
                            .font(.themed(.caption).weight(.semibold))
                            .appThemeText(.secondary)

                        if let name = sourceName {
                            Text(name)
                                .font(.themed(.subheadline).weight(.medium))
                                .appThemeText(.primary)
                        }
                        Text(simplifiedBookSourceUrl(sourceUrl))
                            .font(.themed(.caption))
                            .appThemeText(.tertiary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 0)

                    // 换源指示
                    HStack(spacing: 4) {
                        Text("换源")
                            .font(.themed(.caption).weight(.medium))
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .foregroundStyle(Color.accentColor)
                }
                .padding(14)
                .glassBookCardStyle()
            }
            .buttonStyle(.plain)
        }
    }

    private var inlineSourcesCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Label("来源", systemImage: "globe")
                    .font(.themed(.caption).weight(.semibold))
                    .appThemeText(.secondary)

                Spacer(minLength: 0)

                Text("共 \(inlineSourceTotalCount) 个来源")
                    .font(.themed(.caption))
                    .appThemeText(.tertiary)
            }
            .padding(.horizontal, 14)
            .padding(.top, 14)
            .padding(.bottom, 6)

            LazyVStack(spacing: 0) {
                ForEach(inlineSourceRows) { item in
                    inlineSourceRow(item.book, isLast: item.isLast)
                }
            }
            .transaction { transaction in
                transaction.animation = nil
            }

            if shouldShowInlineSourceOverflowButton {
                Divider()
                    .padding(.leading, 14)

                Button {
                    showChangeSource = true
                } label: {
                    HStack(spacing: 8) {
                        Text("查看全部 \(inlineSourceTotalCount) 个来源")
                            .font(.themed(.subheadline).weight(.medium))
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                }
                .buttonStyle(.plain)
            }
        }
        .glassBookCardStyle()
    }

    @ViewBuilder
    private func inlineSourceRow(_ candidate: Book, isLast: Bool) -> some View {
        let isCurrent = sourceIdentity(for: candidate) == sourceIdentity(for: displayBook)
        let isSwitching = switchingSourceKey == sourceIdentity(for: candidate)

        Button {
            guard !isCurrent, switchingSourceKey == nil else { return }
            let switchedBook = ChangeSourceCacheIdentity.selectedBook(candidate, preservingIdentityFrom: displayBook)
            switchingSourceKey = sourceIdentity(for: candidate)
            refreshedBook = switchedBook
            syncAuxiliaryState(with: switchedBook)
            startSourceChangeRefresh(switchedBook) {
                switchingSourceKey = nil
            }
        } label: {
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 6) {
                            Text(sourceName(for: candidate))
                                .font(.themed(.subheadline).weight(.medium))
                                .appThemeText(.primary)
                                .lineLimit(1)

                            if isCurrent {
                                Text("当前")
                                    .font(.caption2)
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                            }
                        }

                        if let sourceUrl = candidate.bookSourceUrl, !sourceUrl.isEmpty {
                            Text(simplifiedBookSourceUrl(sourceUrl))
                                .font(.themed(.caption))
                                .appThemeText(.tertiary)
                                .lineLimit(1)
                        }

                        if let lastChapter = candidate.lastChapter, !lastChapter.isEmpty {
                            Text(lastChapter)
                                .font(.themed(.caption))
                                .appThemeText(.secondary)
                                .lineLimit(1)
                        }
                    }

                    Spacer(minLength: 0)

                    if isSwitching {
                        ProgressView()
                            .scaleEffect(0.85)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)

                if !isLast {
                    Divider()
                        .padding(.leading, 14)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isCurrent || switchingSourceKey != nil)
    }

    // MARK: - 源变量编辑 Sheet

    private var variableEditorSheet: some View {
        LFNavigationStack {
            List {
                // 变量说明
                if let comment = bookSource?.variableComment, !comment.isEmpty {
                    Section {
                        Text(comment)
                            .font(.caption)
                            .appThemeText(.secondary)
                    }
                }

                Section(header: Text("源变量 (sourceVariable)").textCase(nil)) {
                    LFTextField("可在 JS 中通过 source.getVariable() 获取", text: $sourceVariable, axis: .vertical)
                        .font(.system(.body, design: .monospaced))
                        .lfLineLimit(3...10)
                        .disableAutocorrection(true)
                        .textInputAutocapitalization(.never)
                }

                Section {
                    Button(role: .destructive) {
                        sourceVariable = ""
                    } label: {
                        Label("清除源变量", systemImage: "trash")
                    }
                    .disabled(sourceVariable.isEmpty)
                }
            }
            .navigationTitle("源变量")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") {
                        // 恢复原值
                        sourceVariable = currentSourceVariable()
                        showVariableEditor = false
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("保存") {
                        saveSourceVariable()
                        showVariableEditor = false
                    }
                    .lfFontWeight(.semibold)
                }
            }
        }
        .lfPresentationDetents([.medium])
    }

    // MARK: - 书籍变量编辑 Sheet

    private var bookVariableEditorSheet: some View {
        LFNavigationStack {
            List {
                // 变量说明
                if let comment = bookSource?.variableComment, !comment.isEmpty {
                    Section {
                        Text(comment)
                            .font(.caption)
                            .appThemeText(.secondary)
                    }
                }

                Section(header: Text("书籍变量 (bookVariable)").textCase(nil)) {
                    LFTextField("可在 JS 中通过 book.getVariable(\"custom\") 获取", text: $bookVariable, axis: .vertical)
                        .font(.system(.body, design: .monospaced))
                        .lfLineLimit(3...10)
                        .disableAutocorrection(true)
                        .textInputAutocapitalization(.never)
                }

                Section {
                    Button(role: .destructive) {
                        bookVariable = ""
                    } label: {
                        Label("清除书籍变量", systemImage: "trash")
                    }
                    .disabled(bookVariable.isEmpty)
                }
            }
            .navigationTitle("书籍变量")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") {
                        // 恢复原值
                        bookVariable = displayBook.getVariable("custom") ?? ""
                        showBookVariableEditor = false
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("保存") {
                        saveBookVariable()
                        showBookVariableEditor = false
                    }
                    .lfFontWeight(.semibold)
                }
            }
        }
        .lfPresentationDetents([.medium])
    }

    // MARK: - 保存书籍变量

    private func saveBookVariable() {
        var bookToUpdate = displayBook
        if bookVariable.isEmpty {
            bookToUpdate.putVariable("custom", nil)
        } else {
            bookToUpdate.putVariable("custom", bookVariable)
        }
        refreshedBook = bookToUpdate
        // 如果已在书架，持久化保存
        if isInBookshelf {
            bookService.updateBook(bookToUpdate)
        }
    }

    private func mergedFetchedBookWithLocalState(_ fetchedBook: Book, base: Book) -> Book {
        let localState = bookshelfBook ?? base
        var merged = fetchedBook
        merged.customCoverUrl = localState.customCoverUrl
        merged.durChapterIndex = localState.durChapterIndex
        merged.durChapterPos = localState.durChapterPos
        merged.durChapterTitle = localState.durChapterTitle
        merged.webViewScrollProgress = localState.webViewScrollProgress
        merged.group = localState.group
        merged.useReplaceRule = localState.useReplaceRule
        if fetchedBook.bookType != nil {
            merged.bookType = fetchedBook.bookType
        } else if merged.bookType == nil {
            merged.bookType = localState.bookType
        }
        if merged.variable == nil, let variable = localState.variable {
            merged.variable = variable
        }
        bookService.markBookInfoCompleted(for: merged)
        return merged
    }

    // MARK: - 保存源变量

    private func saveSourceVariable() {
        guard let url = displayBook.bookSourceUrl else { return }
        BookSource.setSourceVariable(sourceVariable, forUrl: url)
    }

    // MARK: - 换源后刷新

    private func startSourceChangeRefresh(_ newBook: Book, completion: (() -> Void)? = nil) {
        refreshTask?.cancel()
        refreshTask = Task {
            await refreshAfterSourceChange(newBook)
            completion?()
        }
    }

    private func refreshAfterSourceChange(_ newBook: Book) async {
        syncAuxiliaryState(with: newBook)
        var didFetchBookInfo = false
        if let url = newBook.bookSourceUrl,
           let source = sourceService.getSource(byUrl: url) {
            if let updated = await sourceService.getBookInfo(source: source, book: newBook) {
                guard !Task.isCancelled else { return }
                let merged = mergedFetchedBookWithLocalState(updated, base: newBook)
                refreshedBook = merged
                syncAuxiliaryState(with: merged)
                didFetchBookInfo = true
            }
        }
        guard !Task.isCancelled else { return }
        chapters = []
        chaptersLoaded = false
        await loadChapters(needRefresh: true, isFromBookInfo: didFetchBookInfo)
    }

    // MARK: - 刷新书籍信息

    private func refreshBookInfo() {
        guard let source = bookSource, !isRefreshing else { return }
        isRefreshing = true
        refreshTask?.cancel()
        refreshTask = Task {
            defer { isRefreshing = false }
            var didFetchBookInfo = false
            if let updated = await sourceService.getBookInfo(source: source, book: displayBook) {
                guard !Task.isCancelled else { return }
                let merged = mergedFetchedBookWithLocalState(updated, base: displayBook)
                refreshedBook = merged
                syncAuxiliaryState(with: merged)
                didFetchBookInfo = true
            }
            guard !Task.isCancelled else { return }
            await loadChapters(needRefresh: true, isFromBookInfo: didFetchBookInfo)
        }
    }

    // MARK: - 加载目录

    private func loadChapters(needRefresh: Bool = false, isFromBookInfo: Bool = false) async {
        guard let source = bookSource, !isLoadingChapters else { return }
        let requestedBook = displayBook
        let requestKey = sourceIdentity(for: requestedBook)
        isLoadingChapters = true
        defer { isLoadingChapters = false }
        if let (list, updatedBook) = await sourceService.getChapterListWithBook(
            source: source,
            book: requestedBook,
            needRefresh: needRefresh,
            isFromBookInfo: isFromBookInfo
        ) {
            guard !Task.isCancelled else { return }
            if sourceIdentity(for: displayBook) == requestKey {
                chapters = list
                refreshedBook = mergedFetchedBookWithLocalState(updatedBook, base: requestedBook)
            }
        }
        if !Task.isCancelled {
            chaptersLoaded = true
        }
    }

    // MARK: - 辅助方法

    private func simplifiedBookSourceUrl(_ url: String) -> String {
        var simplified = url
        if simplified.hasPrefix("https://") { simplified = String(simplified.dropFirst(8)) }
        else if simplified.hasPrefix("http://") { simplified = String(simplified.dropFirst(7)) }
        if simplified.hasSuffix("/") { simplified = String(simplified.dropLast()) }
        return simplified
    }

    private func sourceIdentity(for book: Book) -> String {
        Self.makeSourceIdentity(for: book)
    }

    private static func makeSourceIdentity(for book: Book) -> String {
        "\(book.bookUrl)#\(book.bookSourceUrl ?? "")"
    }

    private static func deduplicatedSourceCandidates(_ sources: [Book]) -> [Book] {
        var seen = Set<String>()
        var deduped: [Book] = []
        for source in sources {
            let key = makeSourceIdentity(for: source)
            if seen.insert(key).inserted {
                deduped.append(source)
            }
        }
        return deduped
    }

    private func sourceName(for book: Book) -> String {
        guard let url = book.bookSourceUrl else { return "未知来源" }
        let source = sourceService.getSource(byUrl: url)
        return source?.bookSourceName ?? simplifiedBookSourceUrl(url)
    }

    private func syncAuxiliaryState(with book: Book) {
        sourceVariable = book.bookSourceUrl.flatMap { BookSource.sourceVariable(forUrl: $0) } ?? ""

        bookVariable = book.getVariable("custom") ?? ""
        skipUpdate = book.getVariable("skipUpdate") == "true"

        if let typeStr = book.getVariable("bookType"), let type = Int(typeStr) {
            selectedBookType = type
        } else {
            switch book.displayFormat {
            case "AUDIO": selectedBookType = 1
            case "MANGA": selectedBookType = 2
            default: selectedBookType = 0
            }
        }
    }

    @MainActor
    private func observeTrackedSearchSourcesIfNeeded() async {
        guard shouldTrackSearchSources else { return }

        replaceTrackedAvailableSourcesIfNeeded(trackedSourceBaseCandidates)
        refreshTrackedSearchSourcesFromCache()

        guard !SearchResultCache.shared.isComplete else { return }

        for await _ in NotificationCenter.default.notifications(named: .searchResultCacheDidChange) {
            guard !Task.isCancelled else { break }
            refreshTrackedSearchSourcesFromCache()
            if SearchResultCache.shared.isComplete {
                break
            }
        }
    }

    @MainActor
    private func refreshTrackedSearchSourcesFromCache() {
        let cachedSources = SearchResultCache.shared.sourcesForBook(
            bookname: trackedSourceBookname,
            author: trackedSourceAuthor
        )
        guard !cachedSources.isEmpty else {
            replaceTrackedAvailableSourcesIfNeeded(trackedSourceBaseCandidates)
            return
        }

        replaceTrackedAvailableSourcesIfNeeded(trackedSourceBaseCandidates + cachedSources)
    }

    @MainActor
    private func replaceTrackedAvailableSourcesIfNeeded(_ sources: [Book]) {
        let deduped = deduplicatedSources(sources)
        let previewSources = Array(deduped.prefix(Self.inlineSourcePreviewLimit))
        guard trackedAvailableSourceCount != deduped.count || trackedSourcesFingerprint(previewSources) != trackedSourcesFingerprint(trackedAvailableSources) else {
            return
        }

        var transaction = Transaction()
        transaction.animation = nil
        withTransaction(transaction) {
            trackedAvailableSources = previewSources
            trackedAvailableSourceCount = deduped.count
        }
    }

    private func deduplicatedSources(_ sources: [Book]) -> [Book] {
        Self.deduplicatedSourceCandidates(sources)
    }

    private func trackedSourcesFingerprint(_ sources: [Book]) -> [String] {
        sources.map { source in
            [
                sourceIdentity(for: source),
                source.lastChapter ?? "",
                source.bookId,
                source.bookSourceUrl ?? ""
            ].joined(separator: "|")
        }
    }

}
