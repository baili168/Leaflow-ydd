import SwiftUI
import Combine

struct LocalPDFReaderView: View {
    @ObservedObject private var observedReadingSettings = ReadingSettings.shared

    @StateObject private var vm: LocalPDFReaderViewModel
    @State private var showMenu = false
    @State private var showChapterList = false
    @State private var sliderValue: Double = 0
    @State private var sliderDraftValue: Double?
    @State private var isSliderChanging = false
    @State private var showTopMoreActions = false
    @State private var menuOverlayResetID = 0

    @Environment(\.dismiss) private var dismiss
    @Environment(\.readerCoverDismiss) private var readerCoverDismiss

    private var uiTestMenuActions: [ReaderUITestAction] {
        guard ProcessInfo.processInfo.environment["LEAFLOW_UI_DIAGNOSTICS"] == "1" else { return [] }
        return [ReaderUITestAction(id: "reader.pdf.test.menuVisible", title: "PDF 工具栏已打开") {}]
    }

    init(book: LocalBook) {
        _vm = StateObject(wrappedValue: LocalPDFReaderViewModel(book: book))
    }

    var body: some View {
        let chromeState = ReaderSystemChromeState.reading(
            showStatusBar: ReadingSettings.shared.showStatusBar,
            showMenu: showMenu
        )

        GeometryReader { geometry in
            ZStack {
                Color.black.ignoresSafeArea()

                if vm.isLoading {
                    loadingView
                } else if let error = vm.loadError {
                    errorView(message: error)
                } else if vm.pages.isEmpty {
                    emptyView
                } else {
                    readerContent
                        .ignoresSafeArea()
                }

                if showMenu && ProcessInfo.processInfo.environment["LEAFLOW_UI_DIAGNOSTICS"] != "1" {
                    menuOverlay(geometry: geometry)
                }
            }
            .accessibilityIdentifier("localPDF.reader.root")
        }
        .overlay {
            if ProcessInfo.processInfo.environment["LEAFLOW_UI_DIAGNOSTICS"] == "1" {
                GeometryReader { geometry in
                    ZStack(alignment: .topTrailing) {
                        if showMenu {
                            ReaderMenuOverlay(showMenu: $showMenu, onDismissRequest: resetMenuOverlayTransientState) {
                                topBar(safeAreaTop: geometry.safeAreaInsets.top)
                            } bottomBar: {
                                bottomBar(safeAreaBottom: geometry.safeAreaInsets.bottom)
                            }
                            ReaderUITestMenuTrigger(
                                isPresented: $showMenu,
                                identifier: "reader.pdf.test.showMenu",
                                actions: uiTestMenuActions
                            )
                            .padding(.top, geometry.safeAreaInsets.top + 8)
                            .padding(.trailing, 8)
                        } else {
                            ReaderUITestMenuTrigger(
                                isPresented: $showMenu,
                                identifier: "reader.pdf.test.showMenu",
                                actions: uiTestMenuActions
                            )
                                .padding(.top, 8)
                                .padding(.trailing, 8)
                        }
                    }
                }
                .ignoresSafeArea()
            }
        }
        .navigationBarHidden(true)
        .preferredColorScheme(.dark)
        .appThemeColorScheme(.dark)
        .statusBar(hidden: chromeState.statusBarHidden)
        .task { await vm.loadBook() }
        .onAppear {
            ReadingDurationTracker.shared.startSession(
                bookFingerprint: vm.book.fileName,
                bookName: vm.book.title
            )
        }
        .lfOnChange(of: vm.currentPageIndex) { _, newIndex in
            sliderValue = Double(newIndex)
            vm.preloadPages(around: newIndex)
        }
        .lfOnChange(of: showMenu) { _, isOpen in
            if !isOpen {
                resetMenuOverlayTransientState()
            }
        }
        .sheet(isPresented: $showChapterList) {
            ReaderChapterListView(
                chapters: vm.directoryChapters,
                currentIndex: vm.currentDirectoryIndex,
                bookName: vm.book.title
            ) { id in
                vm.jumpToDirectoryItem(id)
            }
            .appAppearanceColorScheme()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            vm.saveProgress()
            ReadingDurationTracker.shared.pauseSession()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
            ReadingDurationTracker.shared.resumeSession()
        }
        .onDisappear {
            vm.saveProgress()
            ReadingDurationTracker.shared.endSession()
        }
    }

    @ViewBuilder
    private var readerContent: some View {
        switch vm.readingMode {
        case .paged:
            MangaPagedView(
                pages: vm.pages,
                currentPageIndex: $vm.currentPageIndex,
                onCenterTap: { withAnimation(.easeInOut(duration: 0.25)) { showMenu.toggle() } },
                onPageChange: { newIndex in
                    vm.currentPageIndex = newIndex
                    vm.saveProgress()
                }
            )
        case .webtoon:
            LocalPDFWebtoonView(
                pages: vm.pages,
                currentPageIndex: $vm.currentPageIndex,
                onCenterTap: { withAnimation(.easeInOut(duration: 0.25)) { showMenu.toggle() } },
                onPageChange: { newIndex in
                    vm.currentPageIndex = newIndex
                    vm.saveProgress()
                }
            )
        }
    }

    private var loadingView: some View {
        VStack(spacing: 14) {
            ProgressView()
                .controlSize(.large)
                .tint(.white)
            Text("正在加载 PDF…")
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.75))
        }
    }

    private var emptyView: some View {
        Text("PDF 没有可显示的页面")
            .font(.subheadline)
            .foregroundStyle(.white.opacity(0.75))
    }

    private func errorView(message: String) -> some View {
        VStack(spacing: 14) {
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.8))
            Button("重试") {
                Task { await vm.loadBook() }
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(24)
    }

    private func menuOverlay(geometry: GeometryProxy) -> some View {
        ReaderMenuOverlay(showMenu: $showMenu, onDismissRequest: resetMenuOverlayTransientState) {
            topBar(safeAreaTop: geometry.safeAreaInsets.top)
        } bottomBar: {
            bottomBar(safeAreaBottom: geometry.safeAreaInsets.bottom)
        }
        .id(menuOverlayResetID)
        .environment(\.colorScheme, .dark)
        .appThemeColorScheme(.dark)
    }

    private func resetMenuOverlayTransientState() {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            showTopMoreActions = false
            menuOverlayResetID += 1
        }
    }

    private func topBar(safeAreaTop: CGFloat) -> some View {
        VStack(spacing: 12) {
            ZStack {
                VStack(spacing: 2) {
                    Text(vm.book.title)
                        .font(.system(size: 16, weight: .semibold))
                        .appThemeText(.primary)
                        .lineLimit(1)
                    Text(vm.pageProgressText)
                        .font(.system(size: 12))
                        .appThemeText(.secondary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 22)
                .frame(height: 40)
                .readerToolbarCard(cornerRadius: 20)
                .padding(.horizontal, 110)

                HStack(spacing: 8) {
                    Button { handleDismiss() } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 18, weight: .semibold))
                            .appThemeText(.primary)
                            .padding(.horizontal, 16)
                            .frame(height: 40)
                    }
                    .readerToolbarCard(cornerRadius: 24)
                    .accessibilityLabel("返回书架")
                    .accessibilityIdentifier("reader.localPDF.dismiss")

                    Button { showChapterList = true } label: {
                        Image(systemName: "list.bullet")
                            .font(.system(size: 16))
                            .appThemeText(.primary)
                            .frame(width: 40, height: 40)
                    }
                    .readerToolbarCard(cornerRadius: 20)

                    Spacer()

                    Button {
                        withAnimation(.readerTopMorePanel) {
                            showTopMoreActions.toggle()
                        }
                    } label: {
                        LocalBookCoverMenuLabel(bookId: vm.book.id)
                    }
                    .buttonStyle(.plain)
                    .appThemeTint(.primary)
                    .accessibilityLabel("更多")
                    .accessibilityIdentifier("reader.localPDF.more")
                }
            }
            .padding(.horizontal, 20)

            if showTopMoreActions {
                ReaderTopMoreActionsPanel(
                    title: vm.book.title,
                    subtitle: vm.book.author,
                    details: topMoreDetails,
                    actions: topMoreActions,
                    onDismiss: { showTopMoreActions = false }
                ) {
                    LocalBookCoverImage(
                        bookId: vm.book.id,
                        title: vm.book.title,
                        author: vm.book.author,
                        fileType: vm.book.fileType
                    )
                }
                .transition(.readerTopMorePanel)
            }
        }
        .padding(.top, safeAreaTop + 4)
    }

    private var topMoreDetails: [ReaderMoreInfoItem] {
        [
            ReaderMoreInfoItem(
                id: "format",
                title: "格式",
                value: vm.book.displayFormat,
                systemImage: "doc"
            ),
            ReaderMoreInfoItem(
                id: "page",
                title: "页码",
                value: vm.pageProgressText,
                systemImage: "book.pages"
            ),
            ReaderMoreInfoItem(
                id: "mode",
                title: "模式",
                value: vm.readingMode == .paged ? "翻页" : "连续滚动",
                systemImage: "rectangle.stack"
            )
        ]
    }

    private var topMoreActions: [ReaderMoreActionItem] {
        [
            ReaderMoreActionItem(
                id: "paged",
                title: "翻页",
                systemImage: "rectangle.portrait",
                isSelected: vm.readingMode == .paged
            ) {
                vm.readingMode = .paged
            },
            ReaderMoreActionItem(
                id: "webtoon",
                title: "连续滚动",
                systemImage: "rectangle.stack",
                isSelected: vm.readingMode == .webtoon
            ) {
                vm.readingMode = .webtoon
            }
        ]
    }

    private func bottomBar(safeAreaBottom: CGFloat) -> some View {
        let pageCount = vm.pages.count
        let displayPage = isSliderChanging ? Int(sliderDraftValue ?? sliderValue) : vm.currentPageIndex

        let card = VStack(spacing: 8) {
            HStack {
                Text(vm.book.title)
                    .font(.footnote.weight(.medium))
                    .lineLimit(1)
                Spacer()
                Text("\(displayPage + 1) / \(pageCount)")
                    .font(.footnote)
                    .appThemeText(.secondary)
            }

            if pageCount > 1 {
                HStack(spacing: 8) {
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        vm.jumpToPage(vm.currentPageIndex - 1)
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 14, weight: .semibold))
                            .appThemeText(.secondary)
                            .frame(width: 28, height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(vm.currentPageIndex <= 0)

                    Slider(
                        value: Binding(
                            get: { sliderDraftValue ?? sliderValue },
                            set: { newValue in
                                let oldPage = Int(sliderDraftValue ?? sliderValue)
                                sliderDraftValue = newValue
                                let newPage = Int(newValue)
                                if isSliderChanging && newPage != oldPage {
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                }
                            }
                        ),
                        in: 0...Double(max(1, pageCount - 1)),
                        onEditingChanged: { editing in
                            isSliderChanging = editing
                            if editing {
                                sliderDraftValue = sliderValue
                            } else {
                                let committed = Int(sliderDraftValue ?? sliderValue)
                                sliderDraftValue = nil
                                vm.jumpToPage(min(committed, pageCount - 1))
                            }
                        }
                    )
                    .tint(.primary)

                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        vm.jumpToPage(vm.currentPageIndex + 1)
                    } label: {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 14, weight: .semibold))
                            .appThemeText(.secondary)
                            .frame(width: 28, height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(vm.currentPageIndex >= pageCount - 1)
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 16)
        .padding(.bottom, 12)

        return card
            .readerToolbarCard()
            .frame(maxWidth: 500)
            .padding(.horizontal, 12)
            .padding(.bottom, safeAreaBottom > 0 ? safeAreaBottom - 4 : 8)
    }

    private func handleDismiss() {
        vm.saveProgress()
        dismissReaderPresentation(dismiss, coverDismiss: readerCoverDismiss)
    }
}


@MainActor
final class LocalPDFReaderViewModel: ObservableObject {
    private var childObservations: Set<AnyCancellable> = []

    @Published var book: LocalBook
    @Published var pages: [MangaPage] = []
    @Published var directoryChapters: [LocalChapter] = []
    @Published var currentPageIndex: Int = 0
    @Published var isLoading = true
    @Published var loadError: String?
    @Published var readingMode: MangaReadingMode {
        didSet { ReadingSettings.shared.mangaReadingMode = readingMode }
    }

    private let localBookService: LocalBookService
    private let imageCache: MangaImageCacheService

    var pageProgressText: String {
        guard !pages.isEmpty else { return "0 / 0" }
        return "\(currentPageIndex + 1) / \(pages.count)"
    }

    var currentDirectoryIndex: Int {
        guard !directoryChapters.isEmpty else { return 0 }
        return directoryChapters.last(where: { $0.startPosition <= currentPageIndex })?.id ?? directoryChapters[0].id
    }

    init(
        book: LocalBook,
        localBookService: LocalBookService = .shared,
        imageCache: MangaImageCacheService = .shared
    ) {
        self.book = book
        self.localBookService = localBookService
        self.imageCache = imageCache
        self.readingMode = ReadingSettings.shared.mangaReadingMode

        childObservations = forwardObservableChanges(
            from: [localBookService.objectWillChange, ReadingSettings.shared.objectWillChange],
            to: objectWillChange
        )
    }

    func loadBook() async {
        isLoading = true
        loadError = nil

        if let fresh = localBookService.localBooks.first(where: { $0.id == book.id }) {
            book = fresh
        }

        let parsed = await localBookService.ensureChaptersParsed(book)
        book = parsed

        guard book.fileType == .pdf else {
            loadError = "文件类型不支持"
            isLoading = false
            return
        }

        let pageCount = book.chapterCount ?? localBookService.loadChapters(for: book.id)?.count ?? 0
        guard pageCount > 0 else {
            loadError = "无法解析 PDF 页面"
            isLoading = false
            return
        }

        pages = (0..<pageCount).map { index in
            MangaPage(
                chapterIndex: 0,
                pageIndex: index,
                imageURL: PDFPageImageSource.makeURL(bookId: book.id, fileName: book.fileName, pageIndex: index),
                chapterTitle: "第\(index + 1)页"
            )
        }
        let fileURL = book.filePath
        directoryChapters = await BlockingIOExecutor.run {
            PDFPageImageSource.directoryChapters(at: fileURL, pageCount: pageCount)
        }

        let savedPage = book.lastReadChapter ?? Int(book.lastReadPosition ?? 0)
        currentPageIndex = min(max(savedPage, 0), pageCount - 1)
        preloadPages(around: currentPageIndex)
        isLoading = false
    }

    @Published private var preloadTask: Task<Void, Never>?

    func jumpToPage(_ index: Int) {
        guard !pages.isEmpty else { return }
        currentPageIndex = min(max(index, 0), pages.count - 1)
        saveProgress()
        preloadPages(around: currentPageIndex)
    }

    func jumpToDirectoryItem(_ id: Int) {
        guard let item = directoryChapters.first(where: { $0.id == id }) else {
            jumpToPage(id)
            return
        }
        jumpToPage(item.startPosition)
    }

    func preloadPages(around pageIndex: Int) {
        guard !pages.isEmpty else { return }
        let start = max(0, pageIndex - 1)
        let end = min(pages.count - 1, pageIndex + 3)
        guard start <= end else { return }
        let urls = (start...end).map { pages[$0].imageURL }
        preloadTask?.cancel()
        preloadTask = Task { [imageCache] in
            guard !Task.isCancelled else { return }
            await imageCache.preloadImages(urls: urls)
        }
    }

    func saveProgress() {
        guard !pages.isEmpty else { return }
        localBookService.saveReadingProgress(
            book: book,
            chapterIndex: min(max(currentPageIndex, 0), pages.count - 1),
            position: 0
        )
    }
}

private struct LocalPDFWebtoonView: UIViewControllerRepresentable {
    let pages: [MangaPage]
    @Binding var currentPageIndex: Int
    let onCenterTap: () -> Void
    let onPageChange: (Int) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(currentPageIndex: $currentPageIndex, onPageChange: onPageChange)
    }

    func makeUIViewController(context: Context) -> MangaWebtoonViewController {
        let vc = MangaWebtoonViewController()
        vc.pages = pages
        vc.initialPageIndex = currentPageIndex
        vc.onCenterTap = onCenterTap
        vc.onPageChange = { [weak coordinator = context.coordinator] index in coordinator?.setPage(index) }
        context.coordinator.lastPageIndex = currentPageIndex
        return vc
    }

    func updateUIViewController(_ vc: MangaWebtoonViewController, context: Context) {
        let currentIDs = vc.pages.map(\.id)
        let newIDs = pages.map(\.id)
        if currentIDs != newIDs {
            vc.reloadData(pages: pages)
        }
        vc.onCenterTap = onCenterTap
        context.coordinator.onPageChange = onPageChange
        vc.onPageChange = { [weak coordinator = context.coordinator] index in coordinator?.setPage(index) }
        if currentPageIndex != context.coordinator.lastPageIndex, !vc.isUserScrolling {
            context.coordinator.lastPageIndex = currentPageIndex
            vc.scrollToPage(currentPageIndex, animated: false)
        }
    }

    final class Coordinator {
        var currentPageIndex: Binding<Int>
        var onPageChange: (Int) -> Void
        var lastPageIndex = 0

        init(currentPageIndex: Binding<Int>, onPageChange: @escaping (Int) -> Void) {
            self.currentPageIndex = currentPageIndex
            self.onPageChange = onPageChange
        }

        func setPage(_ index: Int) {
            lastPageIndex = index
            currentPageIndex.wrappedValue = index
            onPageChange(index)
        }
    }
}
