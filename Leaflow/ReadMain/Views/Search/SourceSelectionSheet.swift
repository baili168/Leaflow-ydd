import SwiftUI

// MARK: - 配置选择底部弹窗
struct SourceSelectionSheet: View {
    /// ★ 使用 var 而非 let：搜索过程中父视图会用新快照更新此属性，
    ///   SwiftUI 检测到输入变化后重新求值 body，indexedSources 自动反映新配置
    var book: SearchResultBook
    let onComplete: (Bool) -> Void
    let onCancel: () -> Void

    @EnvironmentObject private var sourceService: SourceService
    @EnvironmentObject private var bookService: BookService
    @State private var selectedSource: Book?
    /// 保存上一次选中的 source（fullScreenCover(item:) dismiss 时会将 selectedSource 置 nil，
    /// 但 onDismiss 需要知道刚才读的是哪个配置）
    @State private var lastSelectedSource: Book?
    @State private var bookInBookshelf: Book?
    /// 预计算的配置名称映射（避免在 body 中访问 @Observable SourceService 导致布局崩溃）
    @State private var sourceNameMap: [String: String] = [:]
    /// 预加载封面图（避免在 body 中使用 CachedAsyncImage：它在 body 求值时创建子 @State，
    /// 而 body 求值发生在 SheetBridge.present → AttributeGraph 更新周期内，
    /// 新建 @State 节点与正在进行的图更新冲突导致崩溃）
    @State private var headerCoverImage: UIImage?
    /// ★ 延迟渲染标志：SheetBridge.present → setupDelayIfNeeded 会在 AG 更新周期内
    /// 急迫求值 sheet 的 body，任何复杂视图树（@State/@Environment/computed property）
    /// 都可能与正在进行的图更新冲突导致崩溃。
    /// 首帧只返回 Color.clear，onAppear 后设置 isReady=true 触发真正内容渲染。
    @State private var isReady = false
    /// 防止 fullScreenCover dismiss 过程中重复触发 onComplete，导致同帧多次导航更新
    @State private var didSendCompleteCallback = false

    init(book: SearchResultBook, onComplete: @escaping (Bool) -> Void, onCancel: @escaping () -> Void) {
        self.book = book
        self.onComplete = onComplete
        self.onCancel = onCancel
        // ★ 仅查内存缓存（NSCache 线程安全，零 I/O）——
        // View init 阶段创建 @State 是安全的，而 body 求值阶段创建子 View 的 @State 不安全
        if let url = book.displayCoverUrl, !url.isEmpty {
            _headerCoverImage = State(initialValue:
                ImageCacheService.shared.memoryCachedImage(for: url))
        } else {
            _headerCoverImage = State(initialValue: nil)
        }
    }

    /// 去重后的配置列表（保留原顺序），避免重复条目触发列表身份冲突
    /// ★ 每个元素附带稳定 id，避免 ForEach 使用 enumerated+offset 模式在视图重渲染时崩溃
    struct IndexedSource: Identifiable {
        let id: String   // bookUrl#bookSourceUrl
        let source: Book
        let isLast: Bool
    }

    private var indexedSources: [IndexedSource] {
        var seen = Set<String>()
        var result: [IndexedSource] = []
        result.reserveCapacity(book.sources.count)

        for source in book.sources {
            let key = "\(source.bookUrl)#\(source.bookSourceUrl ?? "")"
            if seen.insert(key).inserted {
                result.append(IndexedSource(id: key, source: source, isLast: false))
            }
        }
        // 标记最后一个
        if !result.isEmpty {
            result[result.count - 1] = IndexedSource(
                id: result[result.count - 1].id,
                source: result[result.count - 1].source,
                isLast: true
            )
        }
        return result
    }

    var body: some View {
        // ★ 延迟渲染：SheetBridge.present 在 AG 更新周期内急迫求值 body，
        //   首帧返回空白 Color.clear 绕过冲突，onAppear 后再渲染真正内容
        Group {
            if isReady {
                SourceSelectionReadyContent(
                    book: book,
                    indexedSources: indexedSources,
                    bookInBookshelf: bookInBookshelf,
                    sourceNameMap: sourceNameMap,
                    headerCoverImage: headerCoverImage,
                    selectedSource: $selectedSource,
                    lastSelectedSource: $lastSelectedSource,
                    onCancel: onCancel
                )
            } else {
                Color.clear
            }
        }
        .sourceSelectionLifecycle(
            isReady: $isReady,
            selectedSource: $selectedSource,
            lastSelectedSource: $lastSelectedSource,
            bookInBookshelf: $bookInBookshelf,
            sourceNameMap: $sourceNameMap,
            headerCoverImage: $headerCoverImage,
            didSendCompleteCallback: $didSendCompleteCallback,
            book: book,
            indexedSources: indexedSources,
            sourceService: sourceService,
            bookService: bookService,
            onComplete: onComplete
        )
    }

}

private struct SourceSelectionReadyContent: View {
    let book: SearchResultBook
    let indexedSources: [SourceSelectionSheet.IndexedSource]
    let bookInBookshelf: Book?
    let sourceNameMap: [String: String]
    let headerCoverImage: UIImage?
    @Binding var selectedSource: Book?
    @Binding var lastSelectedSource: Book?
    let onCancel: () -> Void

    var body: some View {
        readyContent
            .sourceSelectionReaderCover(selectedSource: $selectedSource)
    }

    private var readyContent: some View {
        VStack(spacing: 0) {
            sheetTitleBar
            bookHeader
            Divider()
            sourceList
        }
    }

    private var sourceList: some View {
        SourceSelectionSourceList(
            indexedSources: indexedSources,
            bookInBookshelf: bookInBookshelf,
            sourceNameMap: sourceNameMap,
            onSelect: selectSource(_:)
        )
    }

    private func selectSource(_ item: SourceSelectionSheet.IndexedSource) {
        // 携带搜索结果中的最佳封面，确保加入书架时封面不丢失
        var sourceWithCover = item.source
        if (sourceWithCover.coverUrl == nil || sourceWithCover.coverUrl?.isEmpty == true) &&
           (sourceWithCover.customCoverUrl == nil || sourceWithCover.customCoverUrl?.isEmpty == true),
           let displayCover = book.displayCoverUrl, !displayCover.isEmpty {
            sourceWithCover.customCoverUrl = displayCover
        }
        lastSelectedSource = sourceWithCover
        selectedSource = sourceWithCover
    }

    /// 自定义标题栏（替代 LFNavigationStack 的 navigationTitle + toolbar）
    private var sheetTitleBar: some View {
        HStack {
            // 左侧占位，保持标题居中
            Color.clear
                .frame(width: 50, height: 1)

            Spacer()

            Text("选择配置")
                .font(.headline)

            Spacer()

            Button("取消") { onCancel() }
                .frame(width: 50, alignment: .trailing)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var bookHeader: some View {
        HStack(spacing: 12) {
            // ★ 不使用 CachedAsyncImage（它会在 body 求值时创建 @State，触发 AttributeGraph 崩溃）
            Group {
                if let image = headerCoverImage {
                    Image(uiImage: image)
                        .resizable()
                } else {
                    Image(systemName: "book.closed")
                        .resizable()
                        .foregroundColor(.gray)
                }
            }
            .aspectRatio(3/4, contentMode: .fill)
            .frame(width: 50, height: 67)
            .clipShape(RoundedRectangle(cornerRadius: 6))

            VStack(alignment: .leading, spacing: 4) {
                Text(book.bookname)
                    .font(.headline)

                if let author = book.displayAuthor {
                    Text(author)
                        .font(.subheadline)
                        .appThemeText(.secondary)
                }

                if bookInBookshelf != nil {
                    Label("已在书架", systemImage: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundColor(.green)
                }
            }

            Spacer()
        }
        .padding(16)
    }

}

private struct SourceSelectionSourceList: View {
    let indexedSources: [SourceSelectionSheet.IndexedSource]
    let bookInBookshelf: Book?
    let sourceNameMap: [String: String]
    let onSelect: (SourceSelectionSheet.IndexedSource) -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                ForEach(indexedSources) { item in
                    SourceRow(
                        source: item.source,
                        isCurrentSource: isCurrentSource(item),
                        sourceName: sourceNameMap[item.id] ?? item.source.bookSourceUrl ?? "未知配置",
                        onTap: {
                            onSelect(item)
                        }
                    )

                    if !item.isLast {
                        Divider().padding(.leading, 16)
                    }
                }
            }
        }
    }

    private func isCurrentSource(_ item: SourceSelectionSheet.IndexedSource) -> Bool {
        guard let bookInBookshelf else { return false }
        return bookInBookshelf.bookSourceUrl == item.source.bookSourceUrl
    }
}

private struct SourceSelectionReaderCoverModifier: ViewModifier {
    @Binding var selectedSource: Book?

    func body(content: Content) -> some View {
        content.fullScreenCover(item: $selectedSource) { source in
            ReaderRouter(book: source)
                // ★ 强制按书籍 id 重建 ReaderView，避免 SwiftUI 复用旧 fullScreenCover
                //   导致 @State 残留（上一次打开的书数据泄漏到本次）
                .id(source.id)
                .onAppear {
                    // ★ 进入阅读后释放搜索结果占用的内存（图片缓存 + URL缓存）
                    // 搜索结果由 SearchView 的 .lfOnChange(selectedBook) 清理
                    ImageCacheService.shared.trimMemoryCache()
                }
        }
    }
}

private extension View {
    func sourceSelectionReaderCover(selectedSource: Binding<Book?>) -> some View {
        modifier(SourceSelectionReaderCoverModifier(selectedSource: selectedSource))
    }
}

// MARK: - 配置行
struct SourceRow: View {
    let source: Book
    let isCurrentSource: Bool
    let sourceName: String
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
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
                                .background(Color.green.opacity(0.2))
                                .foregroundColor(.green)
                                .clipShape(RoundedRectangle(cornerRadius: 4))
                        }
                    }

                    if let lastChapter = source.lastChapter, !lastChapter.isEmpty {
                        Text(lastChapter)
                            .font(.caption)
                            .appThemeText(.secondary)
                            .lineLimit(1)
                    }
                }

                Spacer()

                Image(systemName: "book.pages")
                    .foregroundColor(.blue)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
