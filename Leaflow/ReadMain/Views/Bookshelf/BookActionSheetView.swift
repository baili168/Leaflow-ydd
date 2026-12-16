import Combine
import SwiftUI

// MARK: - 缓存下载管理器（独立于视图生命周期，关闭半屏后继续缓存）

struct CacheDownloadRequest {
    let sourceUrl: String
    let bookUrl: String
    let bookName: String
}

@MainActor
protocol CacheDownloadBookProviding: AnyObject {
    func getChapterList(for request: CacheDownloadRequest) async -> [Chapter]?
    func getChapterContent(
        for request: CacheDownloadRequest,
        index: Int,
        knownChapters: [Chapter],
        needRefresh: Bool
    ) async -> ChapterContent?
}

@MainActor
protocol CacheDownloadStoring: AnyObject {
    func getChapterList(bookUrl: String) async -> [Chapter]?
    func isChapterCached(bookUrl: String, chapterIndex: Int) -> Bool
    func saveChapterPayload(
        bookUrl: String,
        chapterIndex: Int,
        content: String,
        comments: [ParagraphComment]?,
        readerAccessURL: String?
    )
}

extension BookService: CacheDownloadBookProviding {
    func getChapterList(for request: CacheDownloadRequest) async -> [Chapter]? {
        await getChapterList(
            bookSourceUrl: request.sourceUrl,
            bookUrl: request.bookUrl,
            bookName: request.bookName,
            needRefresh: true
        )
    }

    func getChapterContent(
        for request: CacheDownloadRequest,
        index: Int,
        knownChapters: [Chapter],
        needRefresh: Bool
    ) async -> ChapterContent? {
        await getChapterContent(
            bookSourceUrl: request.sourceUrl,
            bookUrl: request.bookUrl,
            index: index,
            bookName: request.bookName,
            needRefresh: needRefresh,
            knownChapters: knownChapters
        )
    }
}

extension ChapterCacheService: CacheDownloadStoring { }

@MainActor
final class CacheDownloadManager: ObservableObject {
    static let shared = CacheDownloadManager()

    @Published private(set) var activeBookKey: String?
    @Published private(set) var isDownloading = false
    @Published private(set) var progress: Int = 0
    @Published private(set) var total: Int = 0
    @Published private var task: Task<Void, Never>?

    func start(
        book: Book,
        bookService: BookService,
        chapterCache: ChapterCacheService
    ) {
        start(book: book, bookProvider: bookService, cacheStore: chapterCache)
    }

    func start(
        book: Book,
        bookProvider: CacheDownloadBookProviding,
        cacheStore: CacheDownloadStoring
    ) {
        guard let sourceUrl = book.bookSourceUrl, !isDownloading else { return }

        task?.cancel()
        isDownloading = true
        progress = 0
        total = 0
        let cacheKey = book.chapterCacheKey
        activeBookKey = cacheKey

        let request = CacheDownloadRequest(
            sourceUrl: sourceUrl,
            bookUrl: book.bookUrl,
            bookName: book.bookname
        )
        let startChapterIndex = book.durChapterIndex ?? 0

        task = Task {
            let chapterList: [Chapter]?
            if let cached = await cacheStore.getChapterList(bookUrl: cacheKey) {
                chapterList = cached
            } else {
                chapterList = await bookProvider.getChapterList(for: request)
            }

            guard let chapters = chapterList, !chapters.isEmpty else {
                isDownloading = false
                return
            }

            let chapterCount = chapters.count
            total = chapterCount

            // 从当前阅读进度开始，先缓存当前及之后章节，再回头缓存之前的
            let currentIndex = max(0, min(startChapterIndex, chapterCount - 1))
            let orderedIndices = Array(currentIndex..<chapterCount) + Array(0..<currentIndex)
            var completedCount = 0

            for i in orderedIndices {
                guard !Task.isCancelled else { break }

                // 跳过已缓存的章节
                if cacheStore.isChapterCached(bookUrl: cacheKey, chapterIndex: i) {
                    completedCount += 1
                    progress = completedCount
                    continue
                }

                let content = await bookProvider.getChapterContent(
                    for: request,
                    index: i,
                    knownChapters: chapters,
                    needRefresh: false
                )

                guard !Task.isCancelled else { break }

                if let content {
                    cacheStore.saveChapterPayload(
                        bookUrl: cacheKey,
                        chapterIndex: i,
                        content: content.content,
                        comments: content.comments,
                        readerAccessURL: content.readerAccessURL
                    )
                }
                completedCount += 1
                progress = completedCount
            }

            isDownloading = false
            if Task.isCancelled {
                activeBookKey = nil
            }
        }
    }

    func cancel() {
        task?.cancel()
        isDownloading = false
        activeBookKey = nil
    }
}

/// 书架长按书籍弹出的半屏操作面板
/// 包含：书籍信息卡片 + 快捷操作按钮 + 高级功能列表
struct BookActionSheetView: View {
    let book: Book
    let onDelete: () -> Void
    let onOpenReader: (Book) -> Void

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var bookService: BookService
    @EnvironmentObject private var sourceService: SourceService
    @EnvironmentObject private var chapterCache: ChapterCacheService
    @ObservedObject private var cacheDownloader = CacheDownloadManager.shared

    // MARK: - 子面板状态

    @State private var showEditBook = false
    @State private var showChangeCover = false
    @State private var showChangeSource = false
    @State private var showBingSearch = false
    @State private var showGroupPicker = false
    @State private var showBookDetail = false
    @State private var showSourceEditor = false
    @State private var showVariableEditor = false
    @State private var showBookVariableEditor = false
    @State private var loginSource: BookSource?
    @State private var sourceVariable: String = ""
    @State private var bookVariable: String = ""
    @State private var isRefreshing = false
    @State private var isRefreshingInfo = false
    @State private var showDeleteConfirm = false
    @State private var showClearCacheConfirm = false
    @State private var showDownloadAllConfirm = false
    @State private var skipUpdate: Bool = false
    @State private var selectedBookType: Int = 0  // 0=文本 1=音频 2=漫画
    @StateObject private var changeSourceCache = ChangeSourceCache()

    private var bookSource: BookSource? {
        guard let url = book.bookSourceUrl else { return nil }
        return sourceService.getSource(byUrl: url)
    }

    private func currentSourceVariable() -> String {
        guard let url = book.bookSourceUrl else { return "" }
        return BookSource.sourceVariable(forUrl: url) ?? ""
    }

    private var hasLogin: Bool {
        guard let source = bookSource else { return false }
        return source.loginUrl != nil && !(source.loginUrl?.isEmpty ?? true)
    }

    /// 从书架获取最新书籍数据，确保读-修改-写操作不会互相覆盖
    private var latestBook: Book {
        bookService.bookshelf.first(where: { $0.matchesBookshelfIdentity(as: book) })
            ?? bookService.bookshelf.first(where: { $0.isSameContent(as: book) && $0.matchesSourceScope(as: book) })
            ?? book
    }

    var body: some View {
        VStack(spacing: 0) {
            // 拖拽指示器
            Capsule()
                .fill(Color(.systemGray4))
                .frame(width: 36, height: 5)
                .padding(.top, 8)
                .padding(.bottom, 12)

            ScrollView {
                VStack(spacing: 10) {
                    bookInfoCard
                    bookTypePicker
                    actionButtons
                    downloadAllSection
                    advancedOptions
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 20)
            }
        }
        .modifier(ActionSheetGlassBackground())
        .sourceLogin(source: $loginSource)
        .sheet(isPresented: $showEditBook) {
            BookEditView(book: book) { updatedBook in
                bookService.updateBook(updatedBook)
            }
        }
        .sheet(isPresented: $showChangeCover) {
            ChangeCoverView(book: book) { newCoverUrl in
                var updatedBook = book
                updatedBook.customCoverUrl = newCoverUrl
                bookService.updateBook(updatedBook)
            }
        }
        .sheet(isPresented: $showChangeSource) {
            ChangeSourceView(book: book, onSourceChanged: { newBook in
                let currentBook = latestBook
                dismiss()
                Task { @MainActor in
                    try? await RuntimeSleep.sleep(for: .milliseconds(300))
                    chapterCache.clearCache(bookUrl: currentBook.chapterCacheKey)
                    let switchedBook = bookService.changeBookSource(oldBook: currentBook, newBook: newBook) ?? newBook
                    chapterCache.clearCache(bookUrl: switchedBook.chapterCacheKey)
                    onOpenReader(switchedBook)
                }
            }, cache: changeSourceCache)
        }
        .sheet(isPresented: $showGroupPicker) {
            GroupPickerView(bookIds: [book.id]) {
                showGroupPicker = false
            }
        }
        .sheet(isPresented: $showBookDetail) {
            BookDetailView(book: latestBook) { selectedBook in
                dismiss()
                Task { @MainActor in
                    try? await RuntimeSleep.sleep(for: .milliseconds(300))
                    onOpenReader(selectedBook)
                }
            }
        }
        .sheet(isPresented: $showVariableEditor) {
            variableEditorSheet
        }
        .sheet(isPresented: $showBookVariableEditor) {
            bookVariableEditorSheet
        }
        .sheet(isPresented: $showSourceEditor) {
            if let source = bookSource {
                EditableSourceView(source: source, dismissOnSave: true)
            }
        }
        .sheet(isPresented: $showBingSearch) {
            BingImageSearchView(query: book.bookname) { image in
                if let savedUrl = saveBingCoverLocally(image, bookId: book.id) {
                    var updatedBook = book
                    updatedBook.customCoverUrl = savedUrl
                    bookService.updateBook(updatedBook)
                }
            }
        }
        .alert("确认删除", isPresented: $showDeleteConfirm) {
            Button("取消", role: .cancel) { }
            Button("删除", role: .destructive) {
                onDelete()
                dismiss()
            }
        } message: {
            Text("确定要从书架中删除《\(book.bookname)》吗？")
        }
        .alert("清除缓存", isPresented: $showClearCacheConfirm) {
            Button("取消", role: .cancel) { }
            Button("清除", role: .destructive) {
                clearBookCache()
            }
        } message: {
            Text("将清除《\(book.bookname)》的目录和章节缓存，下次阅读时需重新加载")
        }
        .alert("缓存", isPresented: $showDownloadAllConfirm) {
            Button("取消", role: .cancel) {
                CacheDownloadManager.shared.cancel()
            }
            Button("开始") {
                downloadAllChapters()
            }
        } message: {
            let total = chapterCache.getCachedSummary(bookUrl: book.chapterCacheKey)?.count ?? 0
            let cached = chapterCache.getCachedChapterIndices(bookUrl: book.chapterCacheKey).count
            let remaining = max(0, total - cached)
            let startChapter = (latestBook.durChapterIndex ?? 0) + 1
            if total > 0 {
                Text("从第 \(startChapter) 章开始，剩余 \(remaining)/\(total) 章未缓存。")
            } else {
                Text("将获取目录并逐章下载。可能需要较长时间。")
            }
        }
        .modifier(GlobalJSToastModifier())
        .onAppear {
            sourceVariable = currentSourceVariable()
            bookVariable = book.getVariable("custom") ?? ""
            skipUpdate = book.getVariable("skipUpdate") == "true"
            if let typeStr = book.getVariable("bookType"), let t = Int(typeStr) {
                selectedBookType = t
            } else {
                // 从 displayFormat 推断默认值（包含源类型 + 源变量 tab）
                switch book.displayFormat {
                case "AUDIO": selectedBookType = 1
                case "MANGA": selectedBookType = 2
                default: selectedBookType = 0
                }
            }
        }
    }

    // MARK: - 书籍信息卡片

    private var bookInfoCard: some View {
        HStack(spacing: 10) {
            // 封面
            Rectangle()
                .fill(Color(.systemGray6))
                .frame(width: 64, height: 90)
                .overlay {
                    CachedAsyncImage(url: book.effectiveCoverUrl, book: book)
                        .scaledToFill()
                }
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .shadow(color: .black.opacity(0.1), radius: 3, x: 0, y: 1)

            VStack(alignment: .leading, spacing: 4) {
                Text(book.bookname)
                    .font(.themed(size: 16, weight: .bold))
                    .lineLimit(2)
                    .appThemeText(.primary)

                Text(book.author ?? "")
                    .font(.themed(size: 13))
                    .appThemeText(.secondary)
                    .lineLimit(1)

                if let sourceName = bookSource?.bookSourceName {
                    HStack(spacing: 4) {
                        Image(systemName: "building.columns")
                            .font(.system(size: 10))
                        Text(sourceName)
                            .lineLimit(1)
                    }
                    .font(.themed(size: 12))
                    .appThemeText(.secondary)
                }

                HStack(spacing: 4) {
                    Image(systemName: "folder")
                        .font(.system(size: 10))
                    Text((latestBook.group?.isEmpty == false ? latestBook.group : nil) ?? "默认（无分组）")
                        .lineLimit(1)
                }
                .font(.themed(size: 12))
                .appThemeText(.secondary)

                if let progress = progressText {
                    HStack(spacing: 4) {
                        Text(progress)
                            .font(.themed(size: 12, weight: .semibold))
                            .foregroundColor(.accentColor)

                        if let chapterTitle = book.durChapterTitle, !chapterTitle.isEmpty {
                            Text("·")
                                .appThemeText(.secondary)
                            Text(chapterTitle)
                                .lineLimit(1)
                                .appThemeText(.secondary)
                        }
                    }
                    .font(.themed(size: 12))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(10)
        .glassListCardStyle()
    }

    private var progressText: String? {
        guard let idx = book.durChapterIndex, idx >= 0 else { return nil }
        let total = chapterCache.getCachedSummary(bookUrl: book.chapterCacheKey)?.count ?? 0
        if total > 0 {
            let percent = Int(min(Double(idx + 1) / Double(total) * 100, 100))
            return "\(percent)%"
        }
        return nil
    }

    // MARK: - 书籍类型选择器

    @ViewBuilder
    private var bookTypePicker: some View {
        let types: [(Int, String, String)] = [
            (0, "文本", "doc.plaintext"),
            (1, "音频", "headphones"),
            (2, "漫画", "photo.on.rectangle")
        ]
        HStack(spacing: 0) {
            ForEach(types, id: \.0) { type in
                Button {
                    withAnimation(.lfSmooth(duration: 0.25)) {
                        selectedBookType = type.0
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: type.2)
                            .font(.system(size: 12))
                        Text(type.1)
                            .font(.themed(.subheadline).weight(.medium))
                    }
                    .foregroundStyle(selectedBookType == type.0 ? Color.accentColor : .secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                }
                .buttonStyle(.plain)
            }
        }
        .glassListCardStyle()
        .lfOnChange(of: selectedBookType) { _, newValue in
            var bookToUpdate = latestBook
            bookToUpdate.putVariable("bookType", String(newValue))
            bookService.updateBook(bookToUpdate)
        }
    }

    private var isPinned: Bool {
        bookService.isPinned(book.id)
    }

    // MARK: - 快捷操作按钮

    private var actionButtons: some View {
        VStack(spacing: 8) {
            // 第一行按钮
            HStack(spacing: 0) {
                actionButton(
                    icon: isPinned ? "pin.slash" : "pin",
                    title: isPinned ? "取消置顶" : "置顶",
                    color: .orange
                ) {
                    bookService.togglePinned(book.id)
                }
                actionButton(icon: "info.circle", title: "详情", color: .blue) {
                    showBookDetail = true
                }
                actionButton(icon: "arrow.triangle.2.circlepath", title: "换源", color: .purple) {
                    showChangeSource = true
                }
                actionButton(icon: "photo.on.rectangle", title: "换封面", color: .indigo) {
                    showChangeCover = true
                }
                actionButton(icon: "magnifyingglass", title: "搜索封面", color: .indigo) {
                    showBingSearch = true
                }
                actionButton(icon: "pencil", title: "编辑", color: .cyan) {
                    showEditBook = true
                }
            }

            // 第二行按钮
            HStack(spacing: 0) {
                actionButton(icon: "folder", title: "分组", color: .blue) {
                    showGroupPicker = true
                }
                actionButton(icon: "arrow.clockwise", title: "刷新目录", color: .green, isLoading: isRefreshing) {
                    refreshChapterList()
                }
                actionButton(icon: "arrow.down.doc", title: "刷新章节", color: .teal, isLoading: isRefreshingInfo) {
                    refreshBookInfo()
                }
                actionButton(
                    icon: skipUpdate ? "bell.slash" : "bell",
                    title: skipUpdate ? "已关更新" : "关闭更新",
                    color: skipUpdate ? .secondary : .orange
                ) {
                    toggleSkipUpdate()
                }
                actionButton(icon: "xmark.bin", title: "清除缓存", color: .pink) {
                    showClearCacheConfirm = true
                }
                actionButton(icon: "trash", title: "删除", color: .red) {
                    showDeleteConfirm = true
                }
            }
        }
        .padding(10)
        .glassListCardStyle()
    }

    private func actionButton(icon: String, title: String, color: Color, isLoading: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                ZStack {
                    Circle()
                        .fill(color.opacity(0.12))
                        .frame(width: 40, height: 40)

                    if isLoading {
                        ProgressView()
                            .scaleEffect(0.7)
                    } else {
                        Image(systemName: icon)
                            .font(.system(size: 18))
                            .foregroundColor(color)
                    }
                }

                Text(title)
                    .font(.themed(size: 11))
                    .appThemeText(.primary)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
        .disabled(isLoading)
    }

    // MARK: - 缓存区域

    private var downloadAllSection: some View {
        let downloader = CacheDownloadManager.shared
        let isActive = downloader.activeBookKey == book.chapterCacheKey && downloader.isDownloading
        let currentProgress = downloader.progress
        let currentTotal = downloader.total
        return VStack(spacing: 0) {
            if isActive {
                VStack(spacing: 8) {
                    ProgressView(value: Double(currentProgress), total: Double(max(currentTotal, 1)))
                        .progressViewStyle(.linear)
                        .tint(.accentColor)

                    HStack {
                        Text("正在缓存…")
                            .font(.themed(size: 13))
                            .appThemeText(.secondary)
                        Spacer()
                        Text("\(currentProgress)/\(currentTotal)")
                            .font(.themed(size: 13, weight: .semibold))
                            .foregroundColor(.accentColor)
                            .monospacedDigit()
                        Button {
                            downloader.cancel()
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 16))
                                .appThemeText(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(10)
            } else {
                Button {
                    showDownloadAllConfirm = true
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "arrow.down.circle")
                            .font(.system(size: 16))
                            .foregroundColor(.accentColor)
                            .frame(width: 24)

                        Text("缓存")
                            .font(.themed(.subheadline).weight(.medium))
                            .appThemeText(.primary)

                        Spacer()

                        if let summary = chapterCache.getCachedSummary(bookUrl: book.chapterCacheKey), summary.count > 0 {
                            let cached = chapterCache.getCachedChapterIndices(bookUrl: book.chapterCacheKey).count
                            Text(cached >= summary.count ? "已完成" : "已缓存 \(cached)/\(summary.count)")
                                .font(.themed(size: 12))
                                .appThemeText(.secondary)
                        }

                        Image(systemName: "chevron.right")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(Color(.systemGray3))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .glassListCardStyle()
    }

    // MARK: - 高级功能列表

    private var advancedOptions: some View {
        VStack(spacing: 0) {
            if hasLogin {
                advancedRow(icon: "person.crop.circle", title: "配置登录", color: .red) {
                    loginSource = bookSource
                }
                Divider().padding(.leading, 46)
            }

            if bookSource != nil {
                advancedRow(icon: "curlybraces", title: "源变量", color: .secondary) {
                    showVariableEditor = true
                }
                Divider().padding(.leading, 46)
            }

            advancedRow(icon: "curlybraces.square", title: "书籍变量", color: .secondary) {
                showBookVariableEditor = true
            }

            if bookSource != nil {
                Divider().padding(.leading, 46)
                advancedRow(icon: "pencil.and.list.clipboard", title: "编辑配置", color: .secondary) {
                    showSourceEditor = true
                }
            }
        }
        .padding(.vertical, 2)
        .glassListCardStyle()
    }

    private func advancedRow(icon: String, title: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 15))
                    .foregroundColor(color)
                    .frame(width: 24)

                Text(title)
                    .font(.themed(size: 14))
                    .appThemeText(.primary)

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(Color(.systemGray3))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - 刷新目录

    private func refreshChapterList() {
        guard let source = bookSource, !isRefreshing else { return }
        isRefreshing = true
        Task {
            _ = await bookService.getChapterList(
                bookSourceUrl: source.bookSourceUrl,
                bookUrl: book.bookUrl,
                bookName: book.bookname,
                needRefresh: true
            )
            isRefreshing = false
        }
    }

    // MARK: - 刷新章节（重新获取书籍信息）

    private func refreshBookInfo() {
        guard let source = bookSource, !isRefreshingInfo else { return }
        isRefreshingInfo = true
        Task {
            let current = latestBook
            if let updated = await sourceService.getBookInfo(source: source, book: current) {
                // 保留用户自定义封面和阅读进度
                var merged = updated
                merged.customCoverUrl = current.customCoverUrl
                merged.durChapterIndex = current.durChapterIndex
                merged.durChapterPos = current.durChapterPos
                merged.durChapterTitle = current.durChapterTitle
                merged.webViewScrollProgress = current.webViewScrollProgress
                merged.group = current.group
                merged.useReplaceRule = current.useReplaceRule
                // 保留书籍变量
                if let v = current.variable { merged.variable = v }
                bookService.updateBook(merged)
            }
            isRefreshingInfo = false
        }
    }

    // MARK: - 关闭/开启更新

    private func toggleSkipUpdate() {
        skipUpdate.toggle()
        var bookToUpdate = latestBook
        bookToUpdate.putVariable("skipUpdate", skipUpdate ? "true" : nil)
        bookService.updateBook(bookToUpdate)
    }

    // MARK: - 清除缓存

    private func clearBookCache() {
        chapterCache.clearCache(bookUrl: book.chapterCacheKey)
    }

    // MARK: - 缓存（从当前进度开始逐章下载，关闭半屏后继续）

    private func downloadAllChapters() {
        CacheDownloadManager.shared.start(
            book: latestBook,
            bookService: bookService,
            chapterCache: chapterCache
        )
    }

    // MARK: - 源变量编辑 Sheet

    private var variableEditorSheet: some View {
        LFNavigationStack {
            List {
                if let comment = bookSource?.variableComment, !comment.isEmpty {
                    Section {
                        Text(comment)
                            .font(.themed(.caption))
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
                if let comment = bookSource?.variableComment, !comment.isEmpty {
                    Section {
                        Text(comment)
                            .font(.themed(.caption))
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
                        bookVariable = book.getVariable("custom") ?? ""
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

    // MARK: - 保存变量

    private func saveSourceVariable() {
        guard let url = book.bookSourceUrl else { return }
        BookSource.setSourceVariable(sourceVariable, forUrl: url)
    }

    private func saveBingCoverLocally(_ image: UIImage, bookId: String) -> String? {
        guard let data = image.jpegData(compressionQuality: 0.8) else { return nil }
        let fm = FileManager.default
        guard let documentsDir = fm.urls(for: .documentDirectory, in: .userDomainMask).first else { return nil }
        let coversDir = documentsDir.appendingPathComponent("BookCovers", isDirectory: true)
        try? fm.createDirectory(at: coversDir, withIntermediateDirectories: true)
        let filename = "\(ImageCacheService.stableCacheKey(for: bookId)).jpg"
        let fileUrl = coversDir.appendingPathComponent(filename)
        do {
            try data.write(to: fileUrl)
            return fileUrl.absoluteString
        } catch {
            return nil
        }
    }

    private func saveBookVariable() {
        var bookToUpdate = latestBook
        if bookVariable.isEmpty {
            bookToUpdate.variable = nil
        } else {
            bookToUpdate.putVariable("custom", bookVariable)
        }
        bookService.updateBook(bookToUpdate)
    }
}
