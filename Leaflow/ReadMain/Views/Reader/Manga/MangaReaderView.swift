import SwiftUI

/// 漫画阅读器主界面
struct MangaReaderView: View {
    @ObservedObject private var observedAppThemeManager = AppThemeManager.shared

    @StateObject private var vm: MangaReaderViewModel

    @State private var showMenu = false
    @State private var showChapterList = false
    @State private var showChangeSource = false
    @State private var showAddToBookshelfAlert = false
    @State private var showBookDetail = false
    @State private var loginSource: BookSource?
    @State private var sliderValue: Double = 0
    @State private var sliderDraftValue: Double?
    @State private var isSliderChanging = false
    @State private var showTopMoreActions = false
    @State private var menuOverlayResetID = 0

    @Environment(\.dismiss) private var dismiss
    @Environment(\.readerCoverDismiss) private var readerCoverDismiss
    @Environment(\.colorScheme) private var colorScheme

    init(book: Book) {
        _vm = StateObject(wrappedValue: MangaReaderViewModel(book: book))
    }

    var body: some View {
        mangaRoot
    }

    private var mangaRoot: some View {
        GeometryReader { geometry in
            mangaScene(geometry: geometry)
        }
        .modifier(MangaReaderSystemChromeModifier(showMenu: $showMenu))
        .modifier(MangaReaderLoadLifecycleModifier(
            vm: vm,
            showMenu: $showMenu,
            sliderValue: $sliderValue,
            resetMenuOverlayTransientState: resetMenuOverlayTransientState
        ))
        .modifier(MangaReaderPresentationsModifier(
            vm: vm,
            showChapterList: $showChapterList,
            showChangeSource: $showChangeSource,
            showBookDetail: $showBookDetail,
            showAddToBookshelfAlert: $showAddToBookshelfAlert,
            loginSource: $loginSource,
            dismiss: dismiss.callAsFunction
        ))
        .modifier(MangaReaderAppLifecycleModifier(vm: vm))
        .modifier(GlobalJSToastModifier())
    }

    private func mangaScene(geometry: GeometryProxy) -> some View {
        ZStack {
            Color(.systemBackground).ignoresSafeArea()
            mangaPrimaryContent
            loadingStatusOverlay(safeAreaTop: geometry.safeAreaInsets.top)
            mangaMenuOverlayIfNeeded(geometry: geometry)
        }
    }

    @ViewBuilder
    private var mangaPrimaryContent: some View {
        if let error = vm.loadError {
            errorView(message: error)
        } else if vm.currentChapterPageList.isEmpty {
            loadingView
        } else {
            readerContent
                .ignoresSafeArea()
                .background(Color.black.ignoresSafeArea())
        }
    }

    @ViewBuilder
    private func loadingStatusOverlay(safeAreaTop: CGFloat) -> some View {
        if let message = vm.loadingMessage, !vm.currentChapterPageList.isEmpty {
            VStack {
                Spacer().frame(height: safeAreaTop + 12)
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                        .tint(.white)
                    Text(message)
                        .font(.caption)
                        .foregroundColor(.white.opacity(0.7))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color.white.opacity(0.15))
                .clipShape(Capsule())
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private func mangaMenuOverlayIfNeeded(geometry: GeometryProxy) -> some View {
        if showMenu {
            menuOverlay(geometry: geometry)
        }
    }

    // MARK: - 阅读内容

    @ViewBuilder
    private var readerContent: some View {
        switch vm.readingMode {
        case .paged:
            MangaPagedView(
                pages: vm.currentChapterPageList,
                currentPageIndex: $vm.currentPageIndex,
                onCenterTap: {
                    withAnimation(.easeInOut(duration: 0.25)) { showMenu.toggle() }
                },
                onPageChange: { newIndex in
                    vm.currentPageIndex = newIndex
                    // 自动加载下一章
                    if newIndex >= vm.totalPagesInChapter - 1 {
                        Task { await vm.goNextChapter() }
                    }
                }
            )
        case .webtoon:
            MangaWebtoonView(
                vm: vm,
                onCenterTap: {
                    withAnimation(.easeInOut(duration: 0.25)) { showMenu.toggle() }
                }
            )
        }
    }

    // MARK: - 加载/错误

    private var loadingView: some View {
        VStack(spacing: 16) {
            ProgressView()
                .controlSize(.large)
            if let msg = vm.loadingMessage {
                Text(msg)
                    .appThemeText(.secondary)
            }
        }
    }

    private func errorView(message: String) -> some View {
        ReaderErrorView(
            textColor: .primary,
            message: message,
            onDismiss: { closeReaderPresentation() }
        ) {
            VStack(spacing: 12) {
                ReaderRetryButton { Task { await vm.loadBook() } }

                Button {
                    showChangeSource = true
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "arrow.triangle.2.circlepath")
                        Text("换源")
                    }
                    .font(.body.weight(.medium))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(Color.primary.opacity(0.1))
                    .appThemeText(.primary)
                    .cornerRadius(12)
                }
            }
        }
    }

    // MARK: - 菜单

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
                // 中间：书名 + 章节名浮动胶囊
                VStack(spacing: 2) {
                    Text(vm.book.bookname)
                        .font(.system(size: 16, weight: .semibold))
                        .appThemeText(.primary)
                        .lineLimit(1)
                    if let chapterName = vm.chapters[safe: vm.currentChapterIndex]?.name, !chapterName.isEmpty {
                        Text(chapterName)
                            .font(.system(size: 12))
                            .appThemeText(.secondary)
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, 22)
                .frame(height: 40)
                .readerToolbarCard(cornerRadius: 20)
                .padding(.horizontal, 110)

                // 左右两侧
                HStack(spacing: 8) {
                    // 左侧：返回按钮
                    Button { handleDismiss() } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 18, weight: .semibold))
                            .appThemeText(.primary)
                            .padding(.horizontal, 16)
                            .frame(height: 40)
                    }
                    .readerToolbarCard(cornerRadius: 24)

                    // 目录按钮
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
                        topMoreMenuLabel
                            .frame(width: 44, height: 40)
                            .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .appThemeTint(.primary)
                    .background {
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .fill(Color.white.opacity(0.001))
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .zIndex(3)
                    .accessibilityLabel("更多")
                }
            }
            .padding(.horizontal, 20)
            .zIndex(2)

            if showTopMoreActions {
                ReaderTopMoreActionsPanel(
                    title: vm.book.bookname,
                    subtitle: vm.book.author,
                    details: topMoreDetails,
                    actions: topMoreActions,
                    onHeaderTap: { showBookDetail = true },
                    onDismiss: { showTopMoreActions = false }
                ) {
                    CachedAsyncImage(url: vm.book.effectiveCoverUrl, book: vm.book)
                }
                .transition(.readerTopMorePanel)
                .zIndex(3)
            }
        }
        .padding(.top, safeAreaTop + 4)
        .zIndex(10)
    }

    private var topMoreMenuLabel: some View {
        Group {
            if showsTopMenuCover {
                CachedAsyncImage(url: vm.book.effectiveCoverUrl, book: vm.book)
                    .scaledToFill()
                    .frame(width: 40, height: 36)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(.white.opacity(0.7), lineWidth: 0.5)
                    )
                    .frame(width: 44, height: 40)
                    .readerToolbarCard(cornerRadius: 24)
            } else {
                Image(systemName: showTopMoreActions ? "xmark" : "ellipsis")
                    .font(.system(size: 17))
                    .appThemeText(.primary)
                    .frame(width: 44, height: 40)
                    .readerToolbarCard(cornerRadius: 24)
            }
        }
    }

    private var topMoreDetails: [ReaderMoreInfoItem] {
        var items: [ReaderMoreInfoItem] = []

        if let sourceName = vm.currentBookSource?.bookSourceName, !sourceName.isEmpty {
            items.append(
                ReaderMoreInfoItem(
                    id: "source",
                    title: "配置",
                    value: sourceName,
                    systemImage: "books.vertical"
                )
            )
        }

        items.append(
            ReaderMoreInfoItem(
                id: "mode",
                title: "模式",
                value: vm.readingMode.rawValue,
                systemImage: "rectangle.split.1x2"
            )
        )

        if !vm.chapters.isEmpty {
            items.append(
                ReaderMoreInfoItem(
                    id: "progress",
                    title: "进度",
                    value: "\(vm.currentChapterIndex + 1) / \(vm.chapters.count)",
                    systemImage: "chart.bar"
                )
            )
        }

        return items
    }

    private var topMoreActions: [ReaderMoreActionItem] {
        var items: [ReaderMoreActionItem] = [
            ReaderMoreActionItem(
                id: "refresh",
                title: "刷新",
                systemImage: "arrow.clockwise",
                isEnabled: vm.loadingMessage == nil
            ) {
                Task { await vm.refreshCurrentChapter() }
            },
            ReaderMoreActionItem(
                id: "refresh-toc",
                title: "刷新目录",
                systemImage: "arrow.triangle.2.circlepath.doc.on.clipboard",
                isEnabled: vm.loadingMessage == nil
            ) {
                Task { await vm.refreshChapterList() }
            }
        ]

        if let source = vm.currentBookSource,
           let loginUrl = source.loginUrl, !loginUrl.isEmpty {
            let isLoggedIn = LegadoStateStore.shared.hasLoginAuth(sourceKey: source.bookSourceUrl)
            items.append(
                ReaderMoreActionItem(
                    id: "login",
                    title: isLoggedIn ? "已登录" : "登录",
                    systemImage: isLoggedIn ? "person.crop.circle.badge.checkmark" : "person.crop.circle",
                    isSelected: isLoggedIn
                ) {
                    loginSource = source
                }
            )
        }

        items.append(contentsOf: [
            ReaderMoreActionItem(
                id: "change-source",
                title: "换源",
                systemImage: "arrow.triangle.2.circlepath"
            ) {
                showChangeSource = true
            },
            ReaderMoreActionItem(
                id: "reading-mode",
                title: vm.readingMode == .paged ? "条漫模式" : "翻页模式",
                systemImage: vm.readingMode == .paged ? "rectangle.split.1x2" : "rectangle"
            ) {
                vm.readingMode = vm.readingMode == .paged ? .webtoon : .paged
                vm.currentPageIndex = 0
                if vm.readingMode == .webtoon {
                    vm.buildWebtoonPages(from: vm.currentChapterIndex, initialPageIndex: 0)
                }
            }
        ])

        return items
    }

    private var showsTopMenuCover: Bool {
        if let coverUrl = vm.book.effectiveCoverUrl, !coverUrl.isEmpty {
            return true
        }
        return AppThemeManager.shared.defaultCoverImageCount(colorScheme: colorScheme) > 0
    }

    private func bottomBar(safeAreaBottom: CGFloat) -> some View {
        let pageCount = vm.totalPagesInChapter
        let displayPage = isSliderChanging ? Int(sliderDraftValue ?? sliderValue) : vm.currentPageIndex

        let card = VStack(spacing: 8) {
            HStack {
                Text(vm.chapters[safe: vm.currentChapterIndex]?.name ?? "")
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
                        Task { await vm.goPreviousChapter() }
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 14, weight: .semibold))
                            .appThemeText(.secondary)
                            .frame(width: 28, height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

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
                                vm.currentPageIndex = min(committed, pageCount - 1)
                            }
                        }
                    )
                    .tint(.primary)

                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        Task { await vm.goNextChapter() }
                    } label: {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 14, weight: .semibold))
                            .appThemeText(.secondary)
                            .frame(width: 28, height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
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

    // MARK: - 退出

    private func handleDismiss() {
        vm.cancelAllTasks()
        if vm.shouldPromptAddToBookshelf() {
            showAddToBookshelfAlert = true
        } else {
            closeReaderPresentation()
        }
    }

    private func closeReaderPresentation() {
        dismissReaderPresentation(dismiss, coverDismiss: readerCoverDismiss)
    }
}

@MainActor
private struct MangaReaderSystemChromeModifier: ViewModifier {
    @ObservedObject private var observedReadingSettings = ReadingSettings.shared

    @Binding var showMenu: Bool

    func body(content: Content) -> some View {
        let chromeState = ReaderSystemChromeState.reading(
            showStatusBar: ReadingSettings.shared.showStatusBar,
            showMenu: showMenu
        )

        content
            .navigationBarHidden(true)
            .preferredColorScheme(.dark)
            .appThemeColorScheme(.dark)
            .statusBar(hidden: chromeState.statusBarHidden)
    }
}

@MainActor
private struct MangaReaderLoadLifecycleModifier: ViewModifier {
    @ObservedObject var vm: MangaReaderViewModel
    @Binding
    var showMenu: Bool
    @Binding var sliderValue: Double
    let resetMenuOverlayTransientState: () -> Void

    func body(content: Content) -> some View {
        content
            .task { await vm.initialLoad() }
            .onAppear(perform: beginReadingSession)
            .lfOnChange(of: vm.currentPageIndex) { oldIndex, newIndex in
                updatePageIndex(oldIndex, newIndex)
            }
            .lfOnChange(of: showMenu) { wasOpen, isOpen in
                handleMenuChange(wasOpen, isOpen)
            }
    }

    private func beginReadingSession() {
        vm.onAppear()
        ReadingDurationTracker.shared.startSession(
            bookFingerprint: vm.book.contentFingerprint,
            bookName: vm.book.bookname
        )
    }

    private func updatePageIndex(_ oldIndex: Int, _ newIndex: Int) {
        sliderValue = Double(newIndex)
        vm.preloadCurrentChapterImages(around: newIndex)
    }

    private func handleMenuChange(_ wasOpen: Bool, _ isOpen: Bool) {
        if !isOpen {
            resetMenuOverlayTransientState()
        }
    }
}

@MainActor
private struct MangaReaderPresentationsModifier: ViewModifier {
    @ObservedObject var vm: MangaReaderViewModel
    @Binding
    var showChapterList: Bool
    @Binding var showChangeSource: Bool
    @Binding var showBookDetail: Bool
    @Binding var showAddToBookshelfAlert: Bool
    @Binding var loginSource: BookSource?
    let dismiss: () -> Void

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $showChapterList) {
                MangaChapterListSheet(vm: vm)
            }
            .sheet(isPresented: $showChangeSource) {
                MangaChangeSourceSheet(vm: vm)
            }
            .sourceLogin(
                source: $loginSource,
                book: vm.book,
                chapter: vm.chapters[safe: vm.currentChapterIndex]
            )
            .sheet(isPresented: $showBookDetail) {
                MangaBookDetailSheet(vm: vm, showBookDetail: $showBookDetail)
            }
            .alert("加入书架", isPresented: $showAddToBookshelfAlert) {
                Button("加入", action: addBookAndDismiss)
                Button("不加入", role: .cancel, action: dismiss)
            } message: {
                Text("是否将《\(vm.book.bookname)》加入书架？")
            }
    }

    private func addBookAndDismiss() {
        vm.addBookToBookshelf()
            closeReaderPresentation()
        }
    }

    private func closeReaderPresentation() {
        dismissReaderPresentation(dismiss, coverDismiss: readerCoverDismiss)
    }

@MainActor
private struct MangaReaderAppLifecycleModifier: ViewModifier {
    @ObservedObject var vm: MangaReaderViewModel
    func body(content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
                vm.saveProgress()
                ReadingDurationTracker.shared.pauseSession()
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
                ReadingDurationTracker.shared.resumeSession()
            }
            .onDisappear {
                vm.cancelAllTasks()
                vm.saveProgress()
                ReadingDurationTracker.shared.endSession()
            }
    }
}

@MainActor
private struct MangaChapterListSheet: View {
    @ObservedObject var vm: MangaReaderViewModel
    var body: some View {
        ReaderChapterListView(
            chapters: vm.chapters,
            currentIndex: vm.currentChapterIndex,
            loadedIndices: [],
            bookName: vm.book.bookname,
            onRefresh: refreshChapterList
        ) { index in
            vm.requestJumpToChapter(index)
        }
        .appAppearanceColorScheme()
    }

    private func refreshChapterList() {
        Task { await vm.refreshChapterList() }
    }
}

@MainActor
private struct MangaChangeSourceSheet: View {
    @ObservedObject var vm: MangaReaderViewModel
    var body: some View {
        ChangeSourceView(book: vm.book, onSourceChanged: applySourceChange, cache: vm.changeSourceCache)
            .appAppearanceColorScheme()
    }

    private func applySourceChange(_ newBook: Book) {
        vm.switchSource(to: newBook)
    }
}

@MainActor
private struct MangaBookDetailSheet: View {
    @ObservedObject var vm: MangaReaderViewModel
    @Binding
    var showBookDetail: Bool

    var body: some View {
        BookDetailView(
            book: vm.book,
            onRead: close,
            initialChapters: vm.chapters
        )
        .appAppearanceColorScheme()
    }

    private func close(_ book: Book) {
        showBookDetail = false
    }
}
