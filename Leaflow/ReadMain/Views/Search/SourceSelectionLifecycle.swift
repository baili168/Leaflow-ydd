import SwiftUI

private struct SourceSelectionLifecycleModifier: ViewModifier {
    @Binding var isReady: Bool
    @Binding var selectedSource: Book?
    @Binding var lastSelectedSource: Book?
    @Binding var bookInBookshelf: Book?
    @Binding var sourceNameMap: [String: String]
    @Binding var headerCoverImage: UIImage?
    @Binding var didSendCompleteCallback: Bool
    let book: SearchResultBook
    let indexedSources: [SourceSelectionSheet.IndexedSource]
    @ObservedObject var sourceService: SourceService
    @ObservedObject var bookService: BookService
    let onComplete: (Bool) -> Void

    func body(content: Content) -> some View {
        content
            .onAppear {
                deferReadyRender()
            }
            .lfOnChange(of: selectedSource) { oldValue, newValue in
                handleSelectedSourceChange(oldValue: oldValue, newValue: newValue)
            }
            // ★ 搜索进行中父视图会不断更新 book（新配置加入），追加新配置的名称映射
            .lfOnChange(of: book.sources.count) { _, _ in
                appendMissingSourceNames()
            }
            .task {
                await loadInitialState()
            }
    }

    private func deferReadyRender() {
        // ★ 必须用延迟：.onAppear 在 UIKit 的
        //   _UIAfterCACommitBlock → _transitionWillBegin → layoutBelowIfNeeded
        //   过程中同步触发，此时仍处于有问题的 AG 更新周期内。
        //   如果同步设置 isReady=true，后续 body 求值会立即进入完整内容分支并崩溃。
        //   Task.sleep 确保在整个 UIKit presentation transition 完成后再渲染。
        Task { @MainActor in
            try? await RuntimeSleep.sleep(for: .milliseconds(50))
            isReady = true
        }
    }

    private func handleSelectedSourceChange(oldValue: Book?, newValue: Book?) {
        // ★ 当 selectedSource 从非 nil 变为 nil 时，说明 fullScreenCover 已 dismiss
        // .onChange 走的是正常 SwiftUI 状态 diff 路径（非 UIKit presentationDidDisappear 桥接），
        // 但仍需延迟操作以避免在 Update 周期内访问 @Observable 或修改 sheet binding
        guard oldValue != nil,
              newValue == nil,
              let source = lastSelectedSource,
              !didSendCompleteCallback else { return }

        didSendCompleteCallback = true
        Task { @MainActor [onComplete, bookService, book] in
            try? await RuntimeSleep.sleep(for: .milliseconds(150))
            let isInBookshelf = bookService.bookshelf.contains { $0.originKey == source.originKey }
            guard isInBookshelf else { return }

            // 自动补充封面：如果书架中的书没有封面，用搜索结果中获取的最佳封面
            if let displayCover = book.displayCoverUrl, !displayCover.isEmpty,
               let idx = bookService.bookshelf.firstIndex(where: { $0.originKey == source.originKey }) {
                var shelfBook = bookService.bookshelf[idx]
                if (shelfBook.coverUrl == nil || shelfBook.coverUrl?.isEmpty == true) &&
                   (shelfBook.customCoverUrl == nil || shelfBook.customCoverUrl?.isEmpty == true) {
                    shelfBook.customCoverUrl = displayCover
                    bookService.updateBook(shelfBook)
                }
            }
            onComplete(true)
        }
    }

    private func appendMissingSourceNames() {
        var nameMap = sourceNameMap
        for item in indexedSources where nameMap[item.id] == nil {
            nameMap[item.id] = resolvedSourceName(for: item)
        }
        sourceNameMap = nameMap
    }

    private func loadInitialState() async {
        // ★ 关键：先做同步数据计算（无 await），确保在任何挂起点之前完成
        // 避免 await 恢复时视图已被 dismiss 导致写 @State 崩溃
        bookInBookshelf = bookService.findBookInBookshelf(
            bookname: book.bookname,
            author: book.author
        )

        var nameMap: [String: String] = [:]
        for item in indexedSources {
            // ★ 使用 item.id（= bookUrl#bookSourceUrl）做 key，
            //   避免多个配置的 bookUrl 相同时覆盖配置名称
            nameMap[item.id] = resolvedSourceName(for: item)
        }
        sourceNameMap = nameMap

        await loadHeaderCoverIfNeeded()
    }

    private func resolvedSourceName(for item: SourceSelectionSheet.IndexedSource) -> String {
        if let url = item.source.bookSourceUrl,
           let bookSource = sourceService.getSource(byUrl: url) {
            return bookSource.bookSourceName
        }
        return item.source.bookSourceUrl ?? "未知配置"
    }

    private func loadHeaderCoverIfNeeded() async {
        // 图片加载放在最后（有 await 挂起点，恢复时视图可能已无效）
        guard !Task.isCancelled else { return }
        guard headerCoverImage == nil, let url = book.displayCoverUrl, !url.isEmpty else { return }

        let coverBook = book.sources.first(where: { $0.effectiveCoverUrl == url || $0.coverUrl == url })
            ?? book.sources.first
        guard let descriptor = ImageRequestDescriptor(
            urlString: url,
            sourceUrl: coverBook?.bookSourceUrl,
            baseUrl: coverBook?.bookUrl,
            isCover: true,
            book: coverBook
        ) else { return }

        if let cached = await ImageCacheService.shared.getImage(for: descriptor) {
            guard !Task.isCancelled else { return }
            headerCoverImage = cached
        } else if let downloaded = await ImageCacheService.shared.downloadAndCache(for: descriptor) {
            guard !Task.isCancelled else { return }
            headerCoverImage = downloaded
        }
    }
}

extension View {
    func sourceSelectionLifecycle(
        isReady: Binding<Bool>,
        selectedSource: Binding<Book?>,
        lastSelectedSource: Binding<Book?>,
        bookInBookshelf: Binding<Book?>,
        sourceNameMap: Binding<[String: String]>,
        headerCoverImage: Binding<UIImage?>,
        didSendCompleteCallback: Binding<Bool>,
        book: SearchResultBook,
        indexedSources: [SourceSelectionSheet.IndexedSource],
        sourceService: SourceService,
        bookService: BookService,
        onComplete: @escaping (Bool) -> Void
    ) -> some View {
        modifier(SourceSelectionLifecycleModifier(
            isReady: isReady,
            selectedSource: selectedSource,
            lastSelectedSource: lastSelectedSource,
            bookInBookshelf: bookInBookshelf,
            sourceNameMap: sourceNameMap,
            headerCoverImage: headerCoverImage,
            didSendCompleteCallback: didSendCompleteCallback,
            book: book,
            indexedSources: indexedSources,
            sourceService: sourceService,
            bookService: bookService,
            onComplete: onComplete
        ))
    }
}
