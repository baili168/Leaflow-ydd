import SwiftUI
import UIKit

struct LocalReaderView: View {
    @StateObject private var vm: LocalReaderViewModel
    
    // MARK: - UI-only State
    
    @State private var chapterSliderValue: Double = 0
    @State private var chapterSliderDraftValue: Double? = nil
    @State private var showMenu = false
    @State private var showChapterList = false
    @State private var showBookmarkList = false
    @State private var showSettings = false
    @State private var readerSettingsInitialTabOverride: Int?
    @State private var showChapterTitleSettings = false
    @State private var showBrowserSettings = false
    @State private var showHighlightSettings = false
    @State private var showSearch = false
    @State private var showChapterRules = false
    @State private var isSliderChanging = false
    @State private var colorVersion: Int = 0
    @State private var replaceRuleDraft: ReaderReplaceRuleDraft?
    @State private var isCompletingGestureDismiss = false
    @State private var gestureDismissController = ReaderPresentationDismissController()
    @State private var showTtsPlayer = false
    @StateObject private var ttsSleepTimer = TtsSleepTimer.shared
    @State private var activeQuickSettingsPanel: ReaderQuickSettingsPanelKind?
    @State private var showTopMoreActions = false
    @State private var menuOverlayResetID = 0
    @State private var widgetEditMode = false
    @State private var widgetEditOriginalPageIndex: Int?
    @State private var pendingHighlightRulesLayoutRebuild = false
    @AppStorage("ttsPlayerMode") private var ttsPlayerMode = "inline"
    @AppStorage("hasShownSpeechToolbarHintAlert") private var hasShownSpeechToolbarHintAlert = false
    @State private var showSpeechToolbarHintAlert = false
    @State private var pendingShowTtsPlayerAfterSpeechHint = false
    @State private var volumeButtonPageTurnMonitor = VolumeButtonPageTurnMonitor()
    @State private var volumePageTurnCommand: ReaderPageTurnCommand?
    @State private var volumePageTurnCommandIssuer = ReaderPageTurnCommandIssuer()
    @State private var delayedSearchJumpTask: Task<Void, Never>?
    @State private var quickSettingsActionTask: Task<Void, Never>?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.readerCoverDismiss) private var readerCoverDismiss

    private var readerColorScheme: ColorScheme {
        vm.settings.isDarkMode ? .dark : .light
    }

    private var localReaderUITestActions: [ReaderUITestAction] {
        guard ProcessInfo.processInfo.environment["LEAFLOW_UI_DIAGNOSTICS"] == "1" else { return [] }
        return [
            ReaderUITestAction(id: "reader.test.addBookmark", title: "测试添加书签") {
                NSLog("LeaflowUIFlow test bookmark local action dispatched")
                addCurrentBookmark()
            },
            ReaderUITestAction(id: "reader.test.bookmarkList", title: "测试打开书签") {
                NSLog("LeaflowUIFlow test bookmark list local key=%@ count=%d", vm.book.id, BookmarkService.shared.getBookmarks(bookKey: vm.book.id).count)
                showBookmarkList = true
            }
        ]
    }

    private func addCurrentBookmark() {
        let chapterName = vm.chapters[safe: vm.currentChapterIndex]?.displayTitle ?? "第\(vm.currentChapterIndex + 1)章"
        let created = BookmarkService.shared.addBookmark(
            bookKey: vm.book.id,
            bookUrl: vm.book.filePath.absoluteString,
            name: chapterName,
            chapterIndex: vm.currentChapterIndex,
            position: 0
        )
        if created {
            AppErrorPresenter.shared.success("已添加书签")
        } else {
            AppErrorPresenter.shared.error("添加书签失败")
        }
    }
    
    init(book: LocalBook) {
        _vm = StateObject(wrappedValue: LocalReaderViewModel(book: book))
    }
	    
    var body: some View {
        localReaderRoot
    }

    private var localReaderRoot: some View {
        GeometryReader { geometry in
            localReaderScene(geometry: geometry)
                .modifier(LocalReaderGeometryLifecycleModifier(
                    vm: vm,
                    geometrySize: geometry.size,
                    displayedPageInChapter: displayedPageInChapter,
                    showMenu: $showMenu,
                    chapterSliderValue: $chapterSliderValue,
                    chapterSliderDraftValue: $chapterSliderDraftValue,
                    isSliderChanging: $isSliderChanging,
                    gestureDismissController: gestureDismissController,
                    resetMenuOverlayTransientState: resetMenuOverlayTransientState
                ))
        }
        .modifier(LocalReaderSystemChromeModifier(
            readerColorScheme: readerColorScheme,
            showMenu: $showMenu
        ))
        .sheet(isPresented: $showBookmarkList) {
            BookmarkListView(
                bookKey: vm.book.id,
                chapters: vm.chapters,
                onSelect: { chapterIndex in
                    showBookmarkList = false
                    Task { await vm.jumpToChapter(chapterIndex) }
                }
            )
            .appAppearanceColorScheme()
        }
        .modifier(LocalReaderPrimarySheetsModifier(
            vm: vm,
            showChapterList: $showChapterList,
            showSettings: $showSettings,
            readerSettingsInitialTabOverride: $readerSettingsInitialTabOverride,
            showBrowserSettings: $showBrowserSettings,
            showHighlightSettings: $showHighlightSettings,
            showChapterTitleSettings: $showChapterTitleSettings,
            showTtsPlayer: $showTtsPlayer
        ))
        .modifier(LocalReaderAuxiliarySheetsModifier(
            showSearch: $showSearch,
            showChapterRules: $showChapterRules,
            replaceRuleDraft: $replaceRuleDraft,
            searchSheet: { searchSheet },
            chapterRulesSheet: { chapterRulesSheet },
            replaceRuleCreationSheet: replaceRuleCreationSheet
        ))
        .modifier(LocalReaderNotificationModifier(
            vm: vm,
            showMenu: $showMenu,
            showSettings: $showSettings,
            colorVersion: $colorVersion,
            widgetEditMode: $widgetEditMode,
            widgetEditOriginalPageIndex: $widgetEditOriginalPageIndex,
            replaceRuleDraft: $replaceRuleDraft,
            isSliderChanging: $isSliderChanging,
            chapterSliderDraftValue: $chapterSliderDraftValue
        ))
        .modifier(LocalReaderSettingsLifecycleModifier(
            vm: vm,
            showSettings: $showSettings,
            readerSettingsInitialTabOverride: $readerSettingsInitialTabOverride,
            pendingHighlightRulesLayoutRebuild: $pendingHighlightRulesLayoutRebuild,
            colorVersion: $colorVersion
        ))
        .modifier(LocalReaderAppLifecycleModifier(
            vm: vm,
            showMenu: $showMenu,
            isSliderChanging: $isSliderChanging,
            chapterSliderDraftValue: $chapterSliderDraftValue
        ))
        .onDisappear {
            delayedSearchJumpTask?.cancel()
            delayedSearchJumpTask = nil
            quickSettingsActionTask?.cancel()
            quickSettingsActionTask = nil
        }
        .alert("朗读提示", isPresented: $showSpeechToolbarHintAlert) {
            Button("确定") {
                confirmSpeechToolbarHintAlert()
            }
        } message: {
            Text("点击朗读按钮可暂停，长按朗读按钮可停止。")
        }
        .lfOnChange(of: ttsSleepTimer.shouldStop) { _, shouldStop in
            if shouldStop {
                ttsSleepTimer.shouldStop = false
                vm.stopSpeech()
            }
        }
        .volumeButtonPageTurnLifecycle(
            eligibilityState: volumeButtonPageTurnEligibilityState,
            monitor: volumeButtonPageTurnMonitor
        ) { direction in
            handleVolumeButtonPageTurn(direction)
        }
        .lfOnChange(of: vm.settings.pageMode) { oldMode, newMode in
            showMenu = false
            activeQuickSettingsPanel = nil
            isSliderChanging = false
            chapterSliderDraftValue = nil

            if newMode == .verticalScroll {
                vm.noteWebViewSettingsChanged()
                return
            }

            guard oldMode == .verticalScroll else { return }
            Task {
                await vm.rebuildPagedModeAtCurrentChapterStart()
                colorVersion += 1
            }
        }
        .overlay {
            if ProcessInfo.processInfo.environment["LEAFLOW_UI_DIAGNOSTICS"] == "1" {
                GeometryReader { geometry in
                    ZStack(alignment: .topTrailing) {
                        if showMenu {
                            ReaderMenuOverlay(showMenu: $showMenu, onDismissRequest: resetMenuOverlayTransientState) {
                                topMenuBar(safeAreaTop: geometry.safeAreaInsets.top)
                            } bottomBar: {
                                bottomMenuArea(safeAreaBottom: geometry.safeAreaInsets.bottom)
                            }
                            ReaderUITestMenuTrigger(
                                isPresented: $showMenu,
                                identifier: "reader.local.test.showMenu",
                                actions: localReaderUITestActions
                            )
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                        } else {
                            ReaderUITestMenuTrigger(isPresented: $showMenu, identifier: "reader.local.test.showMenu")
                                .padding(.top, 8)
                                .padding(.trailing, 8)
                        }
                        if ProcessInfo.processInfo.environment["LEAFLOW_UI_DIAGNOSTICS"] == "1",
                           let loadedText = vm.chapterContents[vm.currentChapterIndex] {
                            Color.clear
                                .frame(width: 1, height: 1)
                                .accessibilityElement()
                                .accessibilityIdentifier("reader.test.chapterMarker")
                                .accessibilityValue(String(loadedText.prefix(4096)))
                        }
                    }
                }
                .ignoresSafeArea()
            }
        }
    }

    private var volumeButtonPageTurnEligibilityState: VolumeButtonPageTurnEligibilityState {
        VolumeButtonPageTurnEligibilityState(
            isEnabled: vm.settings.volumeButtonPageTurnEnabled,
            pageCount: vm.settings.pageMode == .verticalScroll ? 0 : vm.pages.count,
            isInteractionBlocked: isVolumeButtonPageTurnInteractionBlocked,
            isSpeaking: vm.isAnySpeaking,
            isPaused: vm.isAnyPaused
        )
    }

    private var isVolumeButtonPageTurnInteractionBlocked: Bool {
        showMenu
            || widgetEditMode
            || activeQuickSettingsPanel != nil
            || showTopMoreActions
            || isAnyLocalReaderPresentationVisible
    }

    private var isAnyLocalReaderPresentationVisible: Bool {
        showChapterList
            || showSettings
            || showChapterTitleSettings
            || showBrowserSettings
            || showHighlightSettings
            || showSearch
            || showChapterRules
            || showTtsPlayer
            || showSpeechToolbarHintAlert
            || replaceRuleDraft != nil
    }

    private func handleVolumeButtonPageTurn(_ direction: ReaderPageTurnDirection) {
        guard volumeButtonPageTurnEligibilityState.allowsMonitoringInReader,
              VolumeButtonPageTurnRuntimeState.allowsMonitoring else {
            volumeButtonPageTurnMonitor.stop(restoreVolume: true)
            return
        }
        guard let command = volumePageTurnCommandIssuer.command(
            direction: direction,
            currentIndex: vm.currentPageIndex,
            pageCount: vm.pages.count
        ) else {
            return
        }

        volumePageTurnCommand = command
    }

    private var searchSheet: AnyView {
        AnyView(LocalFullTextSearchView(
            chapters: vm.chapters,
            loadedChapterIndices: Array(vm.chapterContents.keys),
            chapterContentProvider: { index in vm.chapterContents[index] },
            localBookService: vm.localBookService,
            book: vm.book
        ) { [weak vm] chapterIndex in
            delayedSearchJumpTask?.cancel()
            delayedSearchJumpTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 350_000_000)
                guard !Task.isCancelled, let vm else { return }
                await vm.jumpToChapter(chapterIndex)
            }
        }
        .appAppearanceColorScheme())
    }

    private var chapterRulesSheet: AnyView {
        AnyView(ChapterRulePickerView(book: Binding(
            get: { vm.book },
            set: { vm.book = $0 }
        )) { updatedBook in
            vm.handleChapterRuleChanged(updatedBook)
        }
        .appAppearanceColorScheme())
    }

    private func replaceRuleCreationSheet(_ draft: ReaderReplaceRuleDraft) -> AnyView {
        AnyView(ReplaceRuleCreationSheet(
            sourceText: draft.sourceText,
            onSave: { pattern, replacement in
                let rule = ReaderReplaceRuleCreation.makeRule(pattern: pattern, replacement: replacement)
                guard ReplaceRuleService.shared.addRule(rule) else { return }
                if ReaderReplaceRuleCreation.enableReplaceRuleIfNeeded(&vm.book.useReplaceRule) {
                    vm.localBookService.updateBook(vm.book)
                }
                Task {
                    await vm.reloadCurrentChapterContent()
                    colorVersion += 1
                }
            }
        )
        .lfPresentationDetents([.height(280)])
        .appAppearanceColorScheme())
    }

    private func localReaderScene(geometry: GeometryProxy) -> AnyView {
        let isDoublePageActive = ReaderDoublePagePolicy.isEffective(
            settings: vm.settings,
            containerSize: geometry.size
        )
        return AnyView(ZStack {
            readerBackground(size: geometry.size)
            readerPageStateContent(isDoublePageActive: isDoublePageActive)
            if let message = vm.loadingIndicatorMessage {
                ReaderLoadingIndicatorOverlay(
                    message: message,
                    safeAreaTop: geometry.safeAreaInsets.top,
                    isCancellable: false,
                    onCancel: {}
                )
            }
            widgetEditOverlayIfNeeded
            if ProcessInfo.processInfo.environment["LEAFLOW_UI_DIAGNOSTICS"] != "1" {
                readerMenuLayer(geometry: geometry)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("reader.surface"))
    }

    @ViewBuilder
    private func readerBackground(size: CGSize) -> some View {
        if let bgImage = vm.settings.backgroundUIImage {
            Image(uiImage: bgImage)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: size.width, height: size.height)
                .clipped()
                .ignoresSafeArea()
        } else {
            vm.settings.backgroundColor
                .ignoresSafeArea()
        }
    }

    private func readerPageStateContent(isDoublePageActive: Bool) -> AnyView {
        AnyView(Group {
            if vm.isLoading {
                loadingPage(message: "正在加载...")
            } else if let error = vm.loadError {
                errorView(message: error)
            } else if vm.settings.pageMode == .verticalScroll {
                webViewVerticalScrollContent
            } else if vm.pages.isEmpty {
                emptyView
            } else {
                pageControllerContent(isDoublePageActive: isDoublePageActive)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: vm.isLoading))
    }

    private var webViewVerticalScrollContent: AnyView {
        AnyView(WebViewVerticalScrollReader(
            vm: vm,
            colorVersion: colorVersion,
            settingsVersion: vm.webViewSettingsVersion
                &* 31 &+ vm.settings.appearanceVersion
                &* 31 &+ vm.webViewSettingsSignature,
            navigationVersion: vm.webViewNavigationVersion,
            menuVisible: showMenu || widgetEditMode,
            onTap: {
                withAnimation(.easeInOut(duration: 0.25)) {
                    showMenu.toggle()
                }
            }
        )
        .id("local-webview-vertical-scroll")
        .ignoresSafeArea())
    }

    private func pageControllerContent(isDoublePageActive: Bool) -> AnyView {
        AnyView(PageViewController(
            pages: vm.pages,
            currentPageIndex: vm.currentPageIndex,
            settings: vm.settings,
            bookName: vm.book.title,
            totalChapters: vm.chapters.count,
            speechHighlight: ReaderSpeechHighlight(anchor: vm.activeReadAloudAnchor, pages: vm.pages),
            colorVersion: (colorVersion &* 31 &+ vm.settings.appearanceVersion)
                &* 31 &+ vm.settings.contentCustomizationVersion,
            isRebuildPending: vm.isRenderRebuildPending || vm.paginationFailure != nil || vm.settings.needsRepagination,
            isDoublePageActive: isDoublePageActive,
            menuVisible: showMenu || widgetEditMode,
            pageTurnCommand: volumePageTurnCommand,
            onTap: {
                withAnimation(.easeInOut(duration: 0.25)) {
                    showMenu.toggle()
                }
            },
            onSwipeUp: { [self] in
                handleDismiss(triggeredByGesture: true)
            },
            onSwipeUpDown: {
                showChapterList = true
            },
            onSwipeUpProgress: { state in
                updateGestureDismissProgress(state)
            },
            onSwipeUpCancel: {
                resetGestureDismiss()
            },
            onPageCommitted: { commit in
                vm.commitPageTurn(commit)
            }
        )
        .id("\(vm.settings.pageMode.pagedSurfaceIdentity.rawValue)-\(isDoublePageActive ? "double" : "single")")
        .ignoresSafeArea()
        .lfOnChange(of: vm.currentPageIndex) { oldIndex, newIndex in
            guard oldIndex != newIndex else { return }
            vm.onPageIndexChanged(from: oldIndex, to: newIndex)
            let visibleIndices = isDoublePageActive
                ? ReaderDoublePagePolicy.visiblePageIndices(for: newIndex, pageCount: vm.pages.count)
                : [newIndex]
            vm.onVisiblePageIndicesChanged(visibleIndices)
            if showMenu {
                let slider = Double(vm.currentPageInChapter)
                if chapterSliderValue != slider {
                    chapterSliderValue = slider
                }
            }
        }
        )
    }

    @ViewBuilder
    private func readerMenuLayer(geometry: GeometryProxy) -> some View {
        if showMenu {
            menuOverlay(geometry: geometry)
        } else if vm.isLoading {
            VStack {
                topMenuBar(safeAreaTop: geometry.safeAreaInsets.top)
                Spacer()
                bottomMenuBar(safeAreaBottom: geometry.safeAreaInsets.bottom)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .ignoresSafeArea()
        }
    }
	    
    // MARK: - 视图组件（委托给共享组件）

    @ViewBuilder
    private var widgetEditOverlayIfNeeded: some View {
        if widgetEditMode {
            WidgetEditOverlay(
                settings: vm.settings,
                isFirstPage: vm.pages[safe: vm.currentPageIndex]?.isFirstPageOfChapter ?? false,
                onPreviewPageModeChange: { isFirstPage in
                    previewWidgetEditPage(isFirstPage: isFirstPage)
                },
                onDismiss: {
                    widgetEditMode = false
                    ReaderWidgetEditMode.isActive = false
                    restoreWidgetEditPreviewIfNeeded()
                    if vm.settings.pageMode == .verticalScroll { colorVersion += 1 }
                }
            )
            .ignoresSafeArea()
            .environment(\.colorScheme, vm.settings.isDarkMode ? .dark : .light)
            .appThemeColorScheme(readerColorScheme)
        }
    }

    private func previewWidgetEditPage(isFirstPage: Bool) {
        let range = vm.currentChapterPageRange
        guard range.count > 0 else { return }

        let targetIndex: Int
        if isFirstPage {
            targetIndex = range.start
        } else if range.count > 1 {
            targetIndex = min(range.start + 1, range.end)
        } else {
            targetIndex = range.start
        }

        guard targetIndex != vm.currentPageIndex else { return }
        vm.currentPageIndex = targetIndex
    }

    private func restoreWidgetEditPreviewIfNeeded() {
        guard let originalIndex = widgetEditOriginalPageIndex else { return }
        widgetEditOriginalPageIndex = nil
        guard originalIndex != vm.currentPageIndex else { return }
        vm.currentPageIndex = originalIndex
    }

    private func loadingPage(message: String) -> some View {
        ReaderLoadingPageView(textColor: vm.settings.textColor, message: message)
    }
    
    private var emptyView: some View {
        ReaderEmptyView(textColor: vm.settings.textColor, onDismiss: { closeReaderPresentation() })
    }
    
    private func errorView(message: String) -> some View {
        ReaderErrorView(
            textColor: vm.settings.textColor,
            message: message,
            onDismiss: { handleDismiss() }
        ) {
            ReaderRetryButton { Task { await vm.retryLoading() } }
        }
    }
    
    // MARK: - 菜单
    
    private func menuOverlay(geometry: GeometryProxy) -> some View {
        ReaderMenuOverlay(showMenu: $showMenu, onDismissRequest: resetMenuOverlayTransientState) {
            topMenuBar(safeAreaTop: geometry.safeAreaInsets.top)
        } bottomBar: {
            bottomMenuArea(safeAreaBottom: geometry.safeAreaInsets.bottom)
        }
        .id(menuOverlayResetID)
        .environment(\.colorScheme, vm.settings.isDarkMode ? .dark : .light)
        .appThemeColorScheme(readerColorScheme)
    }

    private func resetMenuOverlayTransientState() {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            activeQuickSettingsPanel = nil
            showTopMoreActions = false
            menuOverlayResetID += 1
        }
    }

    private func handleDismiss(triggeredByGesture: Bool = false) {
        vm.saveProgress()
        if triggeredByGesture {
            performGestureDismiss()
        } else {
            closeReaderPresentation()
        }
    }

    private func closeReaderPresentation() {
        dismissReaderPresentation(dismiss, coverDismiss: readerCoverDismiss)
    }

    private func updateGestureDismissProgress(_ state: ReaderGestureDismissState) {
        guard !isCompletingGestureDismiss else { return }
        gestureDismissController.update(state: state)
    }

    private func resetGestureDismiss(animated: Bool = true) {
        guard isCompletingGestureDismiss || animated else {
            gestureDismissController.reset(animated: false)
            return
        }
        isCompletingGestureDismiss = false
        gestureDismissController.reset(animated: animated)
    }

    private func performGestureDismiss() {
        guard !isCompletingGestureDismiss else { return }
        isCompletingGestureDismiss = true
        gestureDismissController.complete {
            closeReaderPresentation()
        }
    }
    
    private func topMenuBar(safeAreaTop: CGFloat) -> some View {
        VStack(spacing: 12) {
            ZStack {
                // 中间：书名浮动胶囊（绝对居中，对齐灵动岛）
                VStack(spacing: 2) {
                    Text(vm.book.title)
                        .font(.readerUI(size: 16, weight: .semibold))
                        .appThemeText(.primary)
                        .lineLimit(1)
                    Text(vm.book.author?.isEmpty == false ? vm.book.author! : "未知")
                        .font(.readerUI(size: 12))
                        .appThemeText(.secondary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 22)
                .frame(height: 40)
                .readerToolbarCard(cornerRadius: 20)
                .padding(.horizontal, 66)

                // 左右两侧
                HStack {
                    // 左侧：返回按钮
                    Button { handleDismiss() } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 18, weight: .semibold))
                            .appThemeText(.primary)
                            .padding(.horizontal, 16)
                            .frame(height: 40)
                    }
                    .readerToolbarCard(cornerRadius: 24)
                    .accessibilityLabel("返回书架")
                    .accessibilityIdentifier("reader.local.dismiss")

                    Spacer()

                    Button {
                        withAnimation(.readerTopMorePanel) {
                            activeQuickSettingsPanel = nil
                            showTopMoreActions.toggle()
                        }
                    } label: {
                        LocalBookCoverMenuLabel(bookId: vm.book.id)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("reader.local.more")
                    .appThemeTint(.primary)
                    .accessibilityLabel("更多")
                }
            }
            .padding(.horizontal, 20)

            if showTopMoreActions {
                ReaderTopMoreActionsPanel(
                    title: vm.book.title,
                    subtitle: topMoreSubtitle,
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

    private var topMoreSubtitle: String? {
        if let author = vm.book.author, !author.isEmpty {
            return author
        }
        return nil
    }

    private var topMoreDetails: [ReaderMoreInfoItem] {
        var items: [ReaderMoreInfoItem] = [
            ReaderMoreInfoItem(
                id: "format",
                title: "格式",
                value: vm.book.displayFormat,
                systemImage: "doc"
            )
        ]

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
                title: "刷新页面",
                systemImage: "arrow.clockwise"
            ) {
                Task {
                    vm.isLoadingChapter = true
                    await vm.refreshCurrentChapter()
                    vm.isLoadingChapter = false
                }
            },
            ReaderMoreActionItem(
                id: "add-bookmark",
                title: "添加书签",
                systemImage: "bookmark.badge.plus"
            ) {
                addCurrentBookmark()
            }
        ]

        if vm.book.fileType == .txt {
            items.append(
                ReaderMoreActionItem(
                    id: "chapter-rules",
                    title: "章节规则",
                    systemImage: "list.number"
                ) {
                    showChapterRules = true
                }
            )
        }

        let replaceRuleEnabled = (vm.book.useReplaceRule ?? 0) != 0
        items.append(
            ReaderMoreActionItem(
                id: "replace-rule",
                title: "替换净化",
                systemImage: replaceRuleEnabled ? "checkmark.circle.fill" : "circle",
                isSelected: replaceRuleEnabled
            ) {
                vm.book.useReplaceRule = replaceRuleEnabled ? 0 : 1
                vm.localBookService.updateBook(vm.book)
                Task {
                    await vm.reloadCurrentChapterContent()
                    colorVersion += 1
                }
            }
        )
        items.append(
            ReaderMoreActionItem(
                id: "bookmarks",
                title: "书签列表",
                systemImage: "bookmark"
            ) {
                showBookmarkList = true
            }
        )

        return items
    }
    
    // 当前章节的页面范围 (delegate to VM)
    private var currentChapterPageRange: (start: Int, end: Int, count: Int) {
        vm.currentChapterPageRange
    }

    /// 滑块拖动时显示预览页码，避免页码显示滞后
    private var displayedPageInChapter: Int {
        if isSliderChanging {
            let range = currentChapterPageRange
            let preview = chapterSliderDraftValue ?? chapterSliderValue
            return max(0, min(range.count - 1, Int(preview)))
        }
        return vm.currentPageInChapter
    }

    private func bottomMenuArea(safeAreaBottom: CGFloat) -> some View {
        VStack(spacing: 12) {
            if let currentQuickSettingsPanel = activeQuickSettingsPanel {
                Group {
                    switch currentQuickSettingsPanel {
                    case .quick:
                        ReaderQuickSettingsPanel(
                            onDisplay: {
                                performQuickSettingsPanelAction {
                                    readerSettingsInitialTabOverride = 1
                                    showSettings = true
                                }
                            },
                            onSpacing: {
                                withAnimation(.lfSmooth(duration: 0.22)) {
                                    activeQuickSettingsPanel = .spacing
                                }
                            },
                            onSpeech: {
                                performQuickSettingsPanelAction {
                                    readerSettingsInitialTabOverride = 2
                                    showSettings = true
                                }
                            },
                            onHighlight: {
                                performQuickSettingsPanelAction {
                                    showHighlightSettings = true
                                }
                            },
                            onBrowser: {
                                performQuickSettingsPanelAction {
                                    showBrowserSettings = true
                                }
                            },
                            onChapterTitle: {
                                performQuickSettingsPanelAction {
                                    showChapterTitleSettings = true
                                }
                            },
                            onMore: {
                                performQuickSettingsPanelAction {
                                    readerSettingsInitialTabOverride = nil
                                    showSettings = true
                                }
                            }
                        )

                    case .spacing:
                        ReaderSpacingSettingsPanel {
                            withAnimation(.lfSmooth(duration: 0.22)) {
                                activeQuickSettingsPanel = .quick
                            }
                        }

                    case .tts:
                        ReaderTtsQuickSettingsPanel(
                            vm: vm,
                            onOpenPlayer: {
                                performQuickSettingsPanelAction {
                                    showTtsPlayer = true
                                }
                            },
                            onSettings: {
                                performQuickSettingsPanelAction {
                                    readerSettingsInitialTabOverride = 2
                                    showSettings = true
                                }
                            },
                            onStop: {
                                vm.stopSpeech()
                                withAnimation(.lfSmooth(duration: 0.22)) {
                                    activeQuickSettingsPanel = nil
                                }
                            }
                        )
                    }
                }
                .padding(.bottom, safeAreaBottom > 0 ? safeAreaBottom - 4 : 8)
                // 压成单层参与过渡，避免逐帧重复合成 slider/按钮网格/材质卡片导致掉帧。
                // 注意：必须用 compositingGroup 而非 drawingGroup，后者会破坏 .ultraThinMaterial。
                .compositingGroup()
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .id("readerQuickSettingsPanel")
            } else {
                bottomMenuBar(safeAreaBottom: safeAreaBottom)
                    .compositingGroup()
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .id("readerBottomToolbar")
            }
        }
        .animation(.lfSmooth(duration: 0.22), value: activeQuickSettingsPanel)
    }

    private func performQuickSettingsPanelAction(_ action: @escaping () -> Void) {
        withAnimation(.readerQuickSettingsActionDismiss) {
            activeQuickSettingsPanel = nil
        }
        quickSettingsActionTask?.cancel()
        quickSettingsActionTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 180_000_000)
            guard !Task.isCancelled else { return }
            action()
        }
    }

    private func bottomMenuBar(safeAreaBottom: CGFloat) -> some View {
        let range = currentChapterPageRange

        return ReaderBottomToolbar(
            chapterTitle: vm.chapters[safe: vm.currentChapterIndex]?.title ?? "",
            displayedPageInChapter: displayedPageInChapter,
            chapterPageCount: vm.settings.pageMode == .verticalScroll ? 0 : range.count,
            safeAreaBottom: safeAreaBottom,
            isSpeaking: vm.isAnySpeaking || vm.isAnyPaused,
            isPreparing: vm.isSpeechPreparing,
            isPaused: vm.isAnyPaused,
            isSettingsActive: activeQuickSettingsPanel != nil,
            sliderValue: $chapterSliderValue,
            sliderDraftValue: $chapterSliderDraftValue,
            isSliderChanging: $isSliderChanging,
            onSliderCommit: { newPageInChapter in
                let newPageIndex = range.start + newPageInChapter
                if newPageIndex >= range.start && newPageIndex <= range.end {
                    vm.currentPageIndex = newPageIndex
                    chapterSliderValue = Double(newPageIndex - range.start)
                    // 无论页码是否变化，拖拽结束时都刷新 TTS（拖拽中已更新 pageIndex 但未刷新 TTS）
                    vm.handleSliderPageChange(newPageIndex)
                }
            },
            onSliderDragging: { newPageInChapter in
                let newPageIndex = range.start + newPageInChapter
                if newPageIndex >= range.start && newPageIndex <= range.end && newPageIndex != vm.currentPageIndex {
                    vm.currentPageIndex = newPageIndex
                }
            },
            onPrevChapter: {
                let prevIndex = vm.currentChapterIndex - 1
                guard prevIndex >= 0 else { return }
                Task { await vm.jumpToChapter(prevIndex) }
            },
            onNextChapter: {
                let nextIndex = vm.currentChapterIndex + 1
                guard nextIndex < vm.chapters.count else { return }
                Task { await vm.jumpToChapter(nextIndex) }
            },
            onChapterList: { showChapterList = true },
            onToggleSpeech: {
                guard !vm.isSpeechPreparing else { return }
                let isStartingSpeech = !vm.isAnySpeaking && !vm.isAnyPaused
                if isStartingSpeech, vm.settings.pageMode == .verticalScroll {
                    ReaderSpeechSupport.showVerticalScrollUnsupportedToast()
                    return
                }
                if ttsPlayerMode == "player" {
                    if vm.isAnySpeaking || vm.isAnyPaused {
                        showTtsPlayer = true
                    } else {
                        vm.toggleSpeech()
                        if presentSpeechToolbarHintIfNeeded(isStartingSpeech, showPlayerAfterConfirmation: true) {
                            return
                        }
                        showTtsPlayer = true
                    }
                } else {
                    vm.toggleSpeech()
                    _ = presentSpeechToolbarHintIfNeeded(isStartingSpeech)
                }
            },
            onStopSpeech: { vm.stopSpeech() },
            onSearch: { showSearch = true },
            onSettings: { toggleQuickSettingsPanel() }
        )
    }

    private func presentSpeechToolbarHintIfNeeded(_ shouldShow: Bool, showPlayerAfterConfirmation: Bool = false) -> Bool {
        guard shouldShow, !hasShownSpeechToolbarHintAlert else { return false }
        hasShownSpeechToolbarHintAlert = true
        pendingShowTtsPlayerAfterSpeechHint = showPlayerAfterConfirmation
        showSpeechToolbarHintAlert = true
        return true
    }

    private func confirmSpeechToolbarHintAlert() {
        if pendingShowTtsPlayerAfterSpeechHint {
            pendingShowTtsPlayerAfterSpeechHint = false
            showTtsPlayer = true
        }
    }

    private func toggleQuickSettingsPanel() {
        withAnimation(.lfSmooth(duration: 0.22)) {
            if activeQuickSettingsPanel == nil {
                activeQuickSettingsPanel = (vm.isAnySpeaking || vm.isAnyPaused) ? .tts : .quick
            } else {
                activeQuickSettingsPanel = nil
            }
        }
    }
}

@MainActor
private struct LocalReaderGeometryLifecycleModifier: ViewModifier {
    @ObservedObject var vm: LocalReaderViewModel
    let geometrySize: CGSize
    let displayedPageInChapter: Int
    @Binding var showMenu: Bool
    @Binding var chapterSliderValue: Double
    @Binding var chapterSliderDraftValue: Double?
    @Binding var isSliderChanging: Bool
    let gestureDismissController: ReaderPresentationDismissController
    let resetMenuOverlayTransientState: () -> Void

    func body(content: Content) -> some View {
        content
            .readerGestureDismissEffect(controller: gestureDismissController)
            .onAppear {
                updatePaginationBounds(size: geometrySize)
            }
            .lfOnChange(of: geometrySize) { _, newSize in
                updatePaginationBounds(size: newSize)
            }
            .lfOnChange(of: showMenu) { _, isOpen in
                handleMenuChange(isOpen: isOpen)
            }
    }

    private func updatePaginationBounds(size: CGSize) {
        if vm.updatePaginationBoundsIfNeeded(size: size) {
            ReaderLayoutCalculator.invalidateCache()
            Task { await vm.rebuildPages() }
        }
    }

    private func handleMenuChange(isOpen: Bool) {
        if isOpen {
            isSliderChanging = false
            chapterSliderDraftValue = nil
            chapterSliderValue = Double(displayedPageInChapter)
        } else {
            resetMenuOverlayTransientState()
        }
    }
}

@MainActor
private struct LocalReaderSystemChromeModifier: ViewModifier {
    @ObservedObject private var observedReadingSettings = ReadingSettings.shared

    let readerColorScheme: ColorScheme
    @Binding var showMenu: Bool

    func body(content: Content) -> some View {
        let chromeState = ReaderSystemChromeState.reading(
            showStatusBar: ReadingSettings.shared.showStatusBar,
            showMenu: showMenu
        )

        content
            .navigationBarHidden(true)
            .preferredColorScheme(readerColorScheme)
            .appThemeColorScheme(readerColorScheme)
            .statusBar(hidden: chromeState.statusBarHidden)
            .immersiveSystemOverlays(hidden: chromeState.immersiveOverlaysHidden)
            .onAppear {
                ReaderLayoutCalculator.invalidateCache()
            }
    }
}

@MainActor
private struct LocalReaderPrimarySheetsModifier: ViewModifier {
    @ObservedObject var vm: LocalReaderViewModel
    @Binding
    var showChapterList: Bool
    @Binding var showSettings: Bool
    @Binding var readerSettingsInitialTabOverride: Int?
    @Binding var showBrowserSettings: Bool
    @Binding var showHighlightSettings: Bool
    @Binding var showChapterTitleSettings: Bool
    @Binding var showTtsPlayer: Bool
    @State private var delayedChapterJumpTask: Task<Void, Never>?

    func body(content: Content) -> some View {
        content
            .onDisappear {
                delayedChapterJumpTask?.cancel()
                delayedChapterJumpTask = nil
            }
            .sheet(isPresented: $showChapterList) {
                chapterListSheet
            }
            .sheet(isPresented: $showSettings) {
                ReaderSettingsView(initialTab: readerSettingsInitialTabOverride ?? (vm.isAnySpeaking ? 2 : 0))
                    .appAppearanceColorScheme()
            }
            .sheet(isPresented: $showBrowserSettings) {
                LocalReaderSimpleSettingsSheet(isPresented: $showBrowserSettings) {
                    ParagraphCommentSettingsView()
                }
            }
            .sheet(isPresented: $showHighlightSettings) {
                LocalReaderSimpleSettingsSheet(isPresented: $showHighlightSettings) {
                    HighlightStudioView()
                }
            }
            .sheet(isPresented: $showChapterTitleSettings) {
                LocalReaderSimpleSettingsSheet(isPresented: $showChapterTitleSettings) {
                    ChapterTitleStyleSettingsView(settings: ReadingSettings.shared)
                }
            }
            .fullScreenCover(isPresented: $showTtsPlayer) {
                TtsPlayerView(
                    vm: vm,
                    isPresented: $showTtsPlayer,
                    showChapterList: $showChapterList,
                    showSettings: $showSettings
                )
                .appAppearanceColorScheme()
            }
            .lfOnChange(of: vm.isAnySpeaking) { _, isSpeaking in
                if !isSpeaking && showTtsPlayer {
                    showTtsPlayer = false
                }
            }
    }

    private var chapterListSheet: some View {
        ReaderChapterListView(
            chapters: vm.chapters,
            currentIndex: vm.currentChapterIndex,
            bookName: vm.book.title
        ) { index in
            delayedChapterJumpTask?.cancel()
            delayedChapterJumpTask = Task { @MainActor [weak vm] in
                try? await Task.sleep(nanoseconds: 350_000_000)
                guard !Task.isCancelled, let vm else { return }
                await vm.jumpToChapter(index)
            }
        }
        .appAppearanceColorScheme()
    }
}

@MainActor
private struct LocalReaderSimpleSettingsSheet<Content: View>: View {
    @Binding var isPresented: Bool
    @ViewBuilder let content: () -> Content

    var body: some View {
        LFNavigationStack {
            content()
                .toolbar {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button("完成") {
                            isPresented = false
                        }
                    }
                }
        }
        .appAppearanceColorScheme()
    }
}

@MainActor
private struct LocalReaderAuxiliarySheetsModifier: ViewModifier {
    @Binding var showSearch: Bool
    @Binding var showChapterRules: Bool
    @Binding var replaceRuleDraft: ReaderReplaceRuleDraft?
    let searchSheet: () -> AnyView
    let chapterRulesSheet: () -> AnyView
    let replaceRuleCreationSheet: (ReaderReplaceRuleDraft) -> AnyView

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $showSearch, content: searchSheet)
            .sheet(isPresented: $showChapterRules, content: chapterRulesSheet)
            .sheet(item: $replaceRuleDraft, content: replaceRuleCreationSheet)
    }
}

@MainActor
private struct LocalReaderNotificationModifier: ViewModifier {
    @ObservedObject var vm: LocalReaderViewModel
    @Binding
    var showMenu: Bool
    @Binding var showSettings: Bool
    @Binding var colorVersion: Int
    @Binding var widgetEditMode: Bool
    @Binding var widgetEditOriginalPageIndex: Int?
    @Binding var replaceRuleDraft: ReaderReplaceRuleDraft?
    @Binding var isSliderChanging: Bool
    @Binding var chapterSliderDraftValue: Double?
    @State private var widgetEditDelayTask: Task<Void, Never>?

    func body(content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: .readerEnterWidgetEditMode)) { _ in
                enterWidgetEditMode()
            }
            .onDisappear {
                widgetEditDelayTask?.cancel()
                widgetEditDelayTask = nil
            }
    }

    private func enterWidgetEditMode() {
        showMenu = false
        showSettings = false
        widgetEditDelayTask?.cancel()
        widgetEditDelayTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled else { return }
            widgetEditOriginalPageIndex = vm.currentPageIndex
            ReaderWidgetEditMode.isActive = true
            if vm.settings.pageMode == .verticalScroll { colorVersion += 1 }
            widgetEditMode = true
        }
    }
}

@MainActor
private struct LocalReaderSettingsLifecycleModifier: ViewModifier {
    @ObservedObject var vm: LocalReaderViewModel
    @Binding
    var showSettings: Bool
    @Binding var readerSettingsInitialTabOverride: Int?
    @Binding var pendingHighlightRulesLayoutRebuild: Bool
    @Binding var colorVersion: Int

    func body(content: Content) -> some View {
        content
            .lfOnChange(of: showSettings) { _, isShowing in
                if !isShowing {
                    handleSettingsDismissed()
                }
            }
            .lfOnChange(of: vm.settings.needsRepagination) { _, needsRebuild in
                rebuildIfNeeded(needsRebuild)
            }
            .lfOnChange(of: vm.settings.appearanceVersion) { _, _ in
                handleAppearanceChange()
            }
            .lfOnChange(of: vm.settings.contentCustomizationVersion) { _, _ in
                if vm.settings.pageMode == .verticalScroll {
                    colorVersion += 1
                } else {
                    handleHighlightLayoutChange()
                }
            }
    }

    private func handleSettingsDismissed() {
        readerSettingsInitialTabOverride = nil
        if vm.settings.needsRepagination || pendingHighlightRulesLayoutRebuild {
            vm.isRenderRebuildPending = true
            vm.settings.needsRepagination = false
            pendingHighlightRulesLayoutRebuild = false
            Task {
                await vm.rebuildPages(resyncSpeech: true)
            }
        } else if vm.settings.pageMode == .verticalScroll {
            colorVersion += 1
        }
    }

    private func rebuildIfNeeded(_ needsRebuild: Bool) {
        guard needsRebuild, !showSettings else { return }
        vm.isRenderRebuildPending = true
        vm.settings.needsRepagination = false
        Task {
            await vm.rebuildPages(resyncSpeech: true)
        }
    }

    private func handleAppearanceChange() {
        let highlightLayoutChanged = vm.settings.consumeContentCustomizationAppearanceChangeIfNeeded()
        if highlightLayoutChanged && !vm.settings.needsRepagination {
            handleHighlightLayoutChange()
        } else if vm.settings.needsRepagination || vm.isRenderRebuildPending {
            return
        } else if vm.settings.pageMode == .verticalScroll {
            colorVersion += 1
        }
    }

    private func handleHighlightLayoutChange() {
        guard !showSettings else {
            pendingHighlightRulesLayoutRebuild = true
            return
        }
        pendingHighlightRulesLayoutRebuild = false
        vm.isRenderRebuildPending = true
        Task {
            await vm.rebuildPages(resyncSpeech: true)
        }
    }
}

@MainActor
private struct LocalReaderAppLifecycleModifier: ViewModifier {
    @ObservedObject var vm: LocalReaderViewModel
    @Binding
    var showMenu: Bool
    @Binding var isSliderChanging: Bool
    @Binding var chapterSliderDraftValue: Double?
    @State private var backgroundHookId: UUID?

    func body(content: Content) -> some View {
        content
            .task {
                await vm.loadBook()
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
                prepareForBackground()
                vm.saveProgress()
                ReadingDurationTracker.shared.pauseSession()
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
                prepareForBackground()
                vm.saveProgress()
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
                handleForeground()
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                guard vm.paginationNeedsForegroundRetry else { return }
                vm.paginationNeedsForegroundRetry = false
                Task { await vm.rebuildPages() }
            }
            .onDisappear {
                if let hookId = backgroundHookId {
                    AppLifecycleCoordinator.shared.unregisterBeforeBackgroundHook(hookId)
                    backgroundHookId = nil
                }
                vm.cancelAllTasks()
                vm.stopSpeech()
                ReadingDurationTracker.shared.endSession()
                vm.saveProgress()
            }
            .onAppear {
                if let oldId = backgroundHookId {
                    AppLifecycleCoordinator.shared.unregisterBeforeBackgroundHook(oldId)
                }
                backgroundHookId = AppLifecycleCoordinator.shared.registerBeforeBackgroundHook { [weak vm] in
                    vm?.saveProgress()
                }
                ReadingDurationTracker.shared.startSession(
                    bookFingerprint: vm.book.fileName,
                    bookName: vm.book.title
                )
            }
    }

    private func prepareForBackground() {
        showMenu = false
        isSliderChanging = false
        chapterSliderDraftValue = nil
    }

    private func handleForeground() {
        if ListeningDurationTracker.shared.isActivelyTracking {
            ReadingDurationTracker.shared.pauseSession()
        } else {
            ReadingDurationTracker.shared.resumeSession()
        }
    }
}
