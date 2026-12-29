import SwiftUI
import UIKit

private struct CommentBrowserSheetPresentationModifier: ViewModifier {
    let halfSheetFraction: CGFloat
    @State private var selectedDetent: LFPresentationDetent

    init(
        halfSheetFraction: CGFloat,
        defaultPresentation: ReadingSettings.ParagraphCommentBrowserPresentation
    ) {
        self.halfSheetFraction = halfSheetFraction
        _selectedDetent = State(initialValue: defaultPresentation == .fullScreen
            ? .large
            : .fraction(halfSheetFraction))
    }

    func body(content: Content) -> some View {
        content
            .lfPresentationDetents([.fraction(halfSheetFraction), .large], selection: $selectedDetent)
            .lfPresentationDragIndicator(.visible)
            .lfPresentationContentInteraction(.scrolls)
            .lfPresentationCornerRadius(20)
    }
}

struct ReaderView: View {
    @ObservedObject private var observedAppThemeManager = AppThemeManager.shared

    private enum CommentBrowserLayout {
        static let minimumHeightFraction: CGFloat = 0.45
        static let defaultHeightFraction: CGFloat = 0.65
        static let maximumHeightFraction: CGFloat = 0.92
    }

    @StateObject private var vm: ReaderViewModel
    
    // MARK: - UI-only State (Sheet visibility, slider, animations)
    
    @State private var chapterSliderValue: Double = 0
    @State private var chapterSliderDraftValue: Double? = nil
    @State private var showMenu = false
    @State private var showChapterList = false
    @State private var showSettings = false
    @State private var readerSettingsInitialTabOverride: Int?
    @State private var showChapterTitleSettings = false
    @State private var showBrowserSettings = false
    @State private var showHighlightSettings = false
    @State private var showChangeSource = false
    @State private var showSearch = false
    @State private var showReview = false
    @State private var isSliderChanging = false
    @State private var colorVersion: Int = 0
    /// 去抖 colorScheme，避免系统短暂切换导致不必要的页面重建
    @State private var lastAppliedColorScheme: ColorScheme?
    @State private var showAddToBookshelfAlert = false
    @State private var showBrowserAlert = false
    @State private var loginSource: BookSource?
    @State private var currentBrowserRequest: JSBrowserRequest?
    @State private var lastBrowserRequest: JSBrowserRequest?
    @State private var showBookDetail = false
    @State private var showBookmarkList = false
    @State private var showTtsPlayer = false
    @StateObject private var ttsSleepTimer = TtsSleepTimer.shared
    @State private var showPayConfirm = false
    @State private var payResultUrl: URL?
    @State private var showPayWebView = false
    @State private var activeQuickSettingsPanel: ReaderQuickSettingsPanelKind?
    @State private var showTopMoreActions = false
    @State private var menuOverlayResetID = 0
    @AppStorage("ttsPlayerMode") private var ttsPlayerMode = "inline"
    @AppStorage("hasShownSpeechToolbarHintAlert") private var hasShownSpeechToolbarHintAlert = false
    @State private var showSpeechToolbarHintAlert = false
    @State private var pendingShowTtsPlayerAfterSpeechHint = false
    @State private var widgetEditMode = false
    @State private var widgetEditOriginalPageIndex: Int?
    @State private var isCompletingGestureDismiss = false
    @State private var gestureDismissController = ReaderPresentationDismissController()
    @State private var pendingHighlightRulesLayoutRebuild = false
    @State private var volumeButtonPageTurnMonitor = VolumeButtonPageTurnMonitor()
    @State private var volumePageTurnCommand: ReaderPageTurnCommand?
    @State private var volumePageTurnCommandIssuer = ReaderPageTurnCommandIssuer()
    
    // 长按选择 → 替换规则
    @State private var replaceRuleDraft: ReaderReplaceRuleDraft?
    
    @Environment(\.dismiss) private var dismiss
    @Environment(\.readerCoverDismiss) private var readerCoverDismiss
    @Environment(\.colorScheme) private var colorScheme

    private var readerColorScheme: ColorScheme {
        vm.settings.isDarkMode ? .dark : .light
    }
    
    init(book: Book, preparedViewModel: ReaderViewModel? = nil) {
        _vm = StateObject(wrappedValue: preparedViewModel ?? ReaderViewModel(book: book))
    }

    private static func browserRequestLogSnippet(_ text: String, maxLength: Int = 100, fromEnd: Bool = false) -> String {
        guard text.count > maxLength else { return text }
        if fromEnd {
            return "..." + String(text.suffix(maxLength))
        }
        return String(text.prefix(maxLength)) + "..."
    }
    
    var body: some View {
        ReaderContentSurface(
            vm: vm,
            colorVersion: colorVersion,
            readerColorScheme: readerColorScheme,
            gestureDismissController: gestureDismissController,
            isWidgetEditMode: widgetEditMode,
            chapterSliderValue: $chapterSliderValue,
            chapterSliderDraftValue: $chapterSliderDraftValue,
            showMenu: $showMenu,
            showChapterList: $showChapterList,
            showChangeSource: $showChangeSource,
            isSliderChanging: $isSliderChanging,
            pageTurnCommand: volumePageTurnCommand,
            onDismiss: { handleDismiss() },
            onGestureDismiss: { handleDismiss(triggeredByGesture: true) },
            onSwipeUpProgress: updateGestureDismissProgress,
            onSwipeUpCancel: { resetGestureDismiss() },
            onMenuDismiss: resetMenuOverlayTransientState
        ) {
            widgetEditOverlayIfNeeded
        } menuOverlay: { geometry in
            menuOverlay(geometry: geometry)
        }
        .readerSystemChrome(
            vm: vm,
            readerColorScheme: readerColorScheme,
            showMenu: $showMenu
        )
        .readerPrimarySheets(
            vm: vm,
            showChapterList: $showChapterList,
            showSettings: $showSettings,
            readerSettingsInitialTabOverride: $readerSettingsInitialTabOverride,
            showBrowserSettings: $showBrowserSettings,
            showHighlightSettings: $showHighlightSettings,
            showChapterTitleSettings: $showChapterTitleSettings,
            showTtsPlayer: $showTtsPlayer,
            showChangeSource: $showChangeSource
        )
        .readerAuxiliaryPresentations(
            vm: vm,
            openableUrl: openableUrl,
            dismissReader: { closeReaderPresentation() },
            commentBrowserSheet: { request, source in
                readerCommentBrowserSheet(request: request, source: source)
            },
            showSettings: $showSettings,
            loginSource: $loginSource,
            currentBrowserRequest: $currentBrowserRequest,
            lastBrowserRequest: $lastBrowserRequest,
            showSearch: $showSearch,
            showReview: $showReview,
            showBookDetail: $showBookDetail,
            showBookmarkList: $showBookmarkList,
            showPayConfirm: $showPayConfirm,
            payResultUrl: $payResultUrl,
            showPayWebView: $showPayWebView,
            showBrowserAlert: $showBrowserAlert,
            showAddToBookshelfAlert: $showAddToBookshelfAlert,
            replaceRuleDraft: $replaceRuleDraft,
            colorVersion: $colorVersion,
            showMenu: $showMenu,
            widgetEditOriginalPageIndex: $widgetEditOriginalPageIndex,
            widgetEditMode: $widgetEditMode
        )
        .readerLifecycle(
            vm: vm,
            colorScheme: colorScheme,
            showSettings: $showSettings,
            readerSettingsInitialTabOverride: $readerSettingsInitialTabOverride,
            pendingHighlightRulesLayoutRebuild: $pendingHighlightRulesLayoutRebuild,
            showMenu: $showMenu,
            isSliderChanging: $isSliderChanging,
            chapterSliderDraftValue: $chapterSliderDraftValue,
            lastAppliedColorScheme: $lastAppliedColorScheme,
            logLifecycle: { event, extra in logLifecycle(event, extra: extra) },
            appStateLabel: appStateLabel,
            colorSchemeLabel: colorSchemeLabel,
            bumpColorVersion: { reason, allowWhenRepaginationPending in
                bumpColorVersion(
                    reason: reason,
                    allowWhenRepaginationPending: allowWhenRepaginationPending
                )
            },
            syncSliderValueIfNeeded: syncSliderValueIfNeeded
        )
        .modifier(GlobalJSToastModifier())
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
                                identifier: "reader.test.showMenu",
                                actions: readerUITestActions
                            )
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                        } else {
                            ReaderUITestMenuTrigger(
                                isPresented: $showMenu,
                                identifier: "reader.test.showMenu",
                                actions: readerUITestActions
                            )
                                .padding(.top, 8)
                                .padding(.trailing, 8)
                        }
                        // XCTest cannot reliably inspect page-curl's hidden/preloaded
                        // WKWebViews on legacy simulators. Keep a test-only sentinel in
                        // the root overlay with the actual loaded chapter text.
                        if let loadedText = vm.chapterContents[vm.currentChapterIndex]?.loadedText {
                            Color.clear
                                .frame(width: 1, height: 1)
                                .accessibilityElement()
                                .accessibilityIdentifier("reader.test.chapterMarker")
                                .accessibilityValue(String(loadedText.prefix(4096)))
                        }
                    }
                }
                // Keep the diagnostic overlay in the same safe-area coordinate
                // space as ReaderContentSurface's production menu overlay. If
                // this GeometryReader ignores the safe area, its top inset is
                // zero and the real Back control is placed underneath the
                // status bar on iOS 15.
            }
        }
        .lfOnChange(of: showMenu) { _, isShowing in
            if ProcessInfo.processInfo.environment["LEAFLOW_UI_DIAGNOSTICS"] == "1" {
                NSLog("LeaflowUIFlow ReaderView test/real menu state=%d", isShowing ? 1 : 0)
            }
        }
    }

    private var volumeButtonPageTurnEligibilityState: VolumeButtonPageTurnEligibilityState {
        VolumeButtonPageTurnEligibilityState(
            isEnabled: vm.settings.volumeButtonPageTurnEnabled,
            pageCount: vm.pages.count,
            isInteractionBlocked: showMenu || isAnyReaderPresentationVisible || widgetEditMode,
            isSpeaking: vm.isAnySpeaking,
            isPaused: vm.isAnyPaused
        )
    }

    private var readerUITestActions: [ReaderUITestAction] {
        guard ProcessInfo.processInfo.environment["LEAFLOW_UI_DIAGNOSTICS"] == "1" else { return [] }
        return [
            ReaderUITestAction(id: "reader.test.addBookmark", title: "测试添加书签") {
                NSLog("LeaflowUIFlow test bookmark network action dispatched")
                addCurrentBookmark()
            },
            ReaderUITestAction(id: "reader.test.bookmarkList", title: "测试打开书签") {
                NSLog("LeaflowUIFlow test bookmark list network key=%@ count=%d", vm.book.contentFingerprint, BookmarkService.shared.getBookmarks(bookKey: vm.book.contentFingerprint).count)
                showBookmarkList = true
            }
        ]
    }

    private func addCurrentBookmark() {
        let chapterName = vm.chapters[safe: vm.currentChapterIndex]?.displayTitle ?? "第\(vm.currentChapterIndex + 1)章"
        let created = BookmarkService.shared.addBookmark(
            bookKey: vm.book.contentFingerprint,
            bookUrl: vm.book.bookUrl,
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

    private var isAnyReaderPresentationVisible: Bool {
        showChapterList
            || showSettings
            || showBrowserSettings
            || showHighlightSettings
            || showChapterTitleSettings
            || showChangeSource
            || showSearch
            || showReview
            || showBookDetail
            || showBookmarkList
            || showTtsPlayer
            || showPayConfirm
            || showPayWebView
            || showBrowserAlert
            || showAddToBookshelfAlert
            || showSpeechToolbarHintAlert
            || currentBrowserRequest != nil
            || replaceRuleDraft != nil
    }

    private var isVolumeButtonPageTurnEligible: Bool {
        volumeButtonPageTurnEligibilityState.allowsMonitoringInReader
            && VolumeButtonPageTurnRuntimeState.allowsMonitoring
    }

    private func handleVolumeButtonPageTurn(_ direction: ReaderPageTurnDirection) {
        guard isVolumeButtonPageTurnEligible else {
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
    
    // MARK: - 退出处理
    
    private func handleDismiss(triggeredByGesture: Bool = false) {
        vm.cancelAllTasks()
        
        if vm.shouldPromptAddToBookshelf() {
            if triggeredByGesture {
                resetGestureDismiss()
            }
            showAddToBookshelfAlert = true
        } else if triggeredByGesture {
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

    private func appStateLabel() -> String {
        switch UIApplication.shared.applicationState {
        case .active:
            return "active"
        case .inactive:
            return "inactive"
        case .background:
            return "background"
        @unknown default:
            return "unknown"
        }
    }

    private func logLifecycle(_ event: String, extra: String = "") {
        let suffix = extra.isEmpty ? "" : " \(extra)"
        let schemeLabel = colorSchemeLabel(colorScheme)
        Logger.debug(
            "[ReaderLifecycle] \(event) app=\(appStateLabel()) colorVersion=\(colorVersion) showMenu=\(showMenu ? 1 : 0) sliderChanging=\(isSliderChanging ? 1 : 0) colorScheme=\(schemeLabel) snapshot=\(vm.debugRenderSnapshot())\(suffix)",
            module: .reader
        )
    }

    private func colorSchemeLabel(_ scheme: ColorScheme?) -> String {
        switch scheme {
        case .dark:
            return "dark"
        case .light:
            return "light"
        case nil:
            return "nil"
        @unknown default:
            return "unknown"
        }
    }

    private func bumpColorVersion(reason: String, allowWhenRepaginationPending: Bool = false) {
        let rebuildPending = vm.settings.needsRepagination
            || vm.isRenderRebuildPending
            || vm.pendingFullRebuildRequested
            || vm.pendingRebuildTask != nil
            || vm.isBuildingPages
        if rebuildPending && !allowWhenRepaginationPending {
            Logger.debug(
                "[ReaderLifecycle] colorVersion skip reason=\(reason) pendingReflow=1 snapshot=\(vm.debugRenderSnapshot())",
                module: .reader
            )
            return
        }
        let oldValue = colorVersion
        colorVersion += 1
        Logger.debug(
            "[ReaderLifecycle] colorVersion \(oldValue)->\(colorVersion) reason=\(reason) snapshot=\(vm.debugRenderSnapshot())",
            module: .reader
        )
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

    private var loadingView: some View {
        VStack(spacing: 16) {
            ProgressView()
                .controlSize(.large)
                .tint(vm.settings.textColor.opacity(0.5))
            Text("加载中...")
                .font(.headline)
                .foregroundColor(vm.settings.textColor.opacity(0.6))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onTapGesture {
            withAnimation(.easeInOut(duration: 0.25)) {
                showMenu.toggle()
            }
        }
    }
    
    private func errorView(message: String) -> some View {
        ReaderErrorView(
            textColor: vm.settings.textColor,
            message: message,
            onDismiss: { handleDismiss() }
        ) {
            VStack(spacing: 12) {
                ReaderRetryButton { Task { await vm.retryLoading() } }
                
                // 换源按钮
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
                    .background(vm.settings.textColor.opacity(0.1))
                    .foregroundColor(vm.settings.textColor)
                    .cornerRadius(12)
                }
            }
        }
    }
    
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
    
    // MARK: - 顶部菜单栏
    
    private func topMenuBar(safeAreaTop: CGFloat) -> some View {
        VStack(spacing: 12) {
            ZStack {
                // 中间：书名 + 配置名浮动胶囊（绝对居中，对齐灵动岛）
                VStack(spacing: 2) {
                    Text(vm.book.bookname)
                        .font(.readerUI(size: 16, weight: .semibold))
                        .appThemeText(.primary)
                        .lineLimit(1)
                    if let sourceName = vm.currentBookSource?.bookSourceName, !sourceName.isEmpty {
                        Text(sourceName)
                            .font(.readerUI(size: 12))
                            .appThemeText(.secondary)
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, 22)
                .frame(height: 40)
                .readerToolbarCard(cornerRadius: 20)
                .padding(.horizontal, 66)
                .onTapGesture {
                    showBrowserAlert = true
                }
                .onLongPressGesture {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    Task { await vm.refreshCurrentChapter() }
                }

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
                    .accessibilityIdentifier("reader.dismiss")

                    Spacer()

                    // 右侧：购买按钮（VIP 未购买 + 配置有 payAction 时显示）
                    if vm.currentChapterNeedsPay {
                        Button {
                            showPayConfirm = true
                        } label: {
                            Image(systemName: "cart")
                                .font(.system(size: 16, weight: .semibold))
                                .appThemeText(.primary)
                                .padding(.horizontal, 12)
                                .frame(height: 40)
                        }
                        .readerToolbarCard(cornerRadius: 24)
                    }

                    Button {
                        withAnimation(.readerTopMorePanel) {
                            activeQuickSettingsPanel = nil
                            showTopMoreActions.toggle()
                        }
                    } label: {
                        topMoreMenuLabel
                    }
                    .buttonStyle(.plain)
                    .appThemeTint(.primary)
                    .accessibilityLabel("更多")
                    .accessibilityIdentifier("reader.more")
                }
            }
            .padding(.horizontal, 20)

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
            }
        }
        .padding(.top, safeAreaTop + 4)
    }

    private var topMoreMenuLabel: some View {
        Group {
            if showsTopMenuCover {
                CachedAsyncImage(url: vm.book.effectiveCoverUrl, book: vm.book)
                    .scaledToFill()
                    .frame(width: 40, height: 40)
                    .clipShape(Circle())
                    .overlay(
                        Circle()
                            .stroke(.white.opacity(0.7), lineWidth: 0.5)
                    )
                    .padding(3)
                    .readerToolbarCircleBackground()
            } else {
                Image(systemName: showTopMoreActions ? "xmark" : "ellipsis")
                    .font(.system(size: 17))
                    .appThemeText(.primary)
                    .frame(width: 44, height: 44)
                    .readerToolbarCircleBackground()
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
                isEnabled: !vm.isBlockingOperationInProgress
            ) {
                Task { await vm.refreshCurrentChapter() }
            },
            ReaderMoreActionItem(
                id: "refresh-toc",
                title: "刷新目录",
                systemImage: "arrow.triangle.2.circlepath.doc.on.clipboard",
                isEnabled: !vm.isBlockingOperationInProgress
            ) {
                Task { await vm.refreshChapterList() }
            },
            ReaderMoreActionItem(
                id: "refresh-all",
                title: "清缓存并刷新",
                systemImage: "arrow.clockwise.circle",
                isEnabled: !vm.isBlockingOperationInProgress
            ) {
                Task { await vm.refreshAllChapters() }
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

        items.append(
            ReaderMoreActionItem(
                id: "change-source",
                title: "换源",
                systemImage: "arrow.triangle.2.circlepath"
            ) {
                showChangeSource = true
            }
        )

        if let source = vm.currentBookSource,
           let reviewUrl = source.ruleReview?.reviewUrl,
           !reviewUrl.isEmpty {
            items.append(
                ReaderMoreActionItem(
                    id: "review",
                    title: "段评",
                    systemImage: "bubble.left.and.bubble.right"
                ) {
                    showReview = true
                }
            )
        }

        let replaceRuleEnabled = (vm.book.useReplaceRule ?? 0) != 0
        items.append(contentsOf: [
            ReaderMoreActionItem(
                id: "add-bookmark",
                title: "添加书签",
                systemImage: "bookmark.badge.plus"
            ) {
                addCurrentBookmark()
            },
            ReaderMoreActionItem(
                id: "replace-rule",
                title: "替换净化",
                systemImage: replaceRuleEnabled ? "checkmark.circle.fill" : "circle",
                isSelected: replaceRuleEnabled
            ) {
                vm.book.useReplaceRule = replaceRuleEnabled ? 0 : 1
                vm.bookService.updateBook(vm.book)
                vm.toggleReplaceRuleTask?.cancel()
                vm.toggleReplaceRuleTask = Task {
                    await vm.reloadCurrentChapterContent()
                    colorVersion += 1
                }
            },
            ReaderMoreActionItem(
                id: "bookmarks",
                title: "书签列表",
                systemImage: "bookmark"
            ) {
                showBookmarkList = true
            }
        ])

        if let openableUrl {
            items.append(
                ReaderMoreActionItem(
                    id: "browser",
                    title: "浏览器打开",
                    systemImage: "safari"
                ) {
                    BrowserHelper.open(openableUrl)
                }
            )
        }

        return items
    }

    private var showsTopMenuCover: Bool {
        if let coverUrl = vm.book.effectiveCoverUrl, !coverUrl.isEmpty {
            return true
        }
        return AppThemeManager.shared.defaultCoverImageCount(colorScheme: colorScheme) > 0
    }
    
    // MARK: - 底部菜单栏
    
    // 当前章节的页面范围
    private var currentChapterPageRange: (start: Int, end: Int, count: Int) {
        vm.chapterPageMeta[vm.currentChapterIndex] ?? (0, 0, 1)
    }
    
    // 当前页在章节内的索引
    private var currentPageInChapter: Int {
        let range = currentChapterPageRange
        return max(0, vm.currentPageIndex - range.start)
    }

    private var openableUrl: String? {
        let resolvedReaderUrl = vm.chapterReaderAccessURLs[vm.currentChapterIndex] ?? ""
        return BrowserHelper.canOpen(resolvedReaderUrl) ? resolvedReaderUrl : nil
    }

    private func readerCommentBrowserSheet(request: JSBrowserRequest, source: BookSource) -> AnyView {
        guard let navigationRequest = request.resolvedNavigationRequest(fallbackSource: source) else {
            return AnyView(
                LFContentUnavailableView(
                    "无法打开段评",
                    systemImage: "exclamationmark.triangle",
                    description: Text("书源请求解析失败")
                )
            )
        }
        let browserBackgroundColor = UIColor.systemBackground
        Logger.debug(
            "[ReaderCommentBrowser] present source=\(source.bookSourceName) title=\(request.title) resolvedURL=\(navigationRequest.url.absoluteString) requestURL=\(request.url) htmlChars=\(request.html?.count ?? 0) webJsChars=\(request.webJs?.count ?? 0) headerKeys=\(navigationRequest.headers.keys.sorted().joined(separator: ","))",
            module: .reader
        )
        if let html = request.html, !html.isEmpty {
            Logger.warning(
                "[ReaderCommentBrowser] inline html mode active baseURL=\(navigationRequest.url.absoluteString) initial request headers will be bypassed by loadHTMLString",
                module: .reader
            )
        }
        let edgeSwipeDismissAction: (() -> Void)? = vm.settings.paragraphCommentBrowserEdgeSwipeDismissEnabled ? {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                currentBrowserRequest = nil
            }
        } : nil
        let browser = AnyView(
            InteractiveBrowserWebView(
                source: source,
                navigationRequest: navigationRequest,
                request: request,
                runtimeContext: request.runtimeContext,
                presentationContext: .reader,
                html: request.html,
                backgroundColor: browserBackgroundColor,
                onHostAppNavigation: { deepLink in
                    UIApplication.shared.open(deepLink)
                },
                onEdgeSwipeDismiss: edgeSwipeDismissAction,
                onWebViewReady: { webView in
                    request.attachWebView(webView)
                }
            )
            .ignoresSafeArea(edges: .bottom)
            .background(Color(uiColor: browserBackgroundColor).ignoresSafeArea())
            .modifier(GlobalJSToastModifier())
        )

        let halfSheetFraction = commentBrowserHeightFraction(from: request.config)

        return AnyView(
            browser
                .modifier(CommentBrowserSheetPresentationModifier(
                    halfSheetFraction: halfSheetFraction,
                    defaultPresentation: vm.settings.paragraphCommentBrowserDefaultPresentation
                ))
                .lfPresentationBackground(Color(uiColor: browserBackgroundColor))
        )
    }

    private func browserHeightFraction(from config: String?) -> CGFloat? {
        guard let config,
              let match = config.range(of: #"heightPercentage\s*[:=]\s*[0-9.]+"#, options: .regularExpression) else {
            return nil
        }
        let rawValue = String(config[match]).replacingOccurrences(of: "[^0-9.]", with: "", options: .regularExpression)
        guard let value = Double(rawValue), value >= 0.25, value <= 1 else {
            return nil
        }
        return CGFloat(value)
    }

    private func commentBrowserHeightFraction(from config: String?) -> CGFloat {
        let requestedFraction = browserHeightFraction(from: config) ?? CommentBrowserLayout.defaultHeightFraction
        return min(
            max(requestedFraction, CommentBrowserLayout.minimumHeightFraction),
            CommentBrowserLayout.maximumHeightFraction
        )
    }

    /// 滑块拖动时显示预览页码，避免页码显示滞后
    private var displayedPageInChapter: Int {
        if isSliderChanging {
            let range = currentChapterPageRange
            let preview = chapterSliderDraftValue ?? chapterSliderValue
            return max(0, min(range.count - 1, Int(preview)))
        }
        return currentPageInChapter
    }

    private func syncSliderValueIfNeeded() {
        guard !isSliderChanging, chapterSliderDraftValue == nil else { return }
        let slider = Double(currentPageInChapter)
        if chapterSliderValue != slider {
            chapterSliderValue = slider
        }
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
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
            action()
        }
    }

    private func bottomMenuBar(safeAreaBottom: CGFloat) -> some View {
        let range = currentChapterPageRange
        
        return ReaderBottomToolbar(
            chapterTitle: vm.chapters[safe: vm.currentChapterIndex]?.name ?? "",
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
                        // 已在朗读或已暂停 → 打开播放器
                        showTtsPlayer = true
                    } else {
                        // 开始朗读并显示播放器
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

extension View {
    @ViewBuilder
    func ifAvailableRegularGlassCapsule(interactive: Bool) -> some View {
        if AppThemeManager.shared.progressBarsFollowAppearance,
           AppThemeManager.shared.disableGlassEffect {
            self.background(
                Capsule()
                    .fill(Color(.systemBackground))
                    .opacity(AppThemeManager.shared.transparentModeOpacity)
            )
        } else if AppThemeManager.shared.progressBarsFollowAppearance,
                  AppThemeManager.shared.enableFrostedGlass {
            self.background(
                Capsule()
                    .fill(.ultraThinMaterial)
                    .opacity(AppThemeManager.shared.frostedGlassOpacity)
            )
        } else {
            if interactive {
                self.lfGlassEffect(in: .capsule)
            } else {
                self.lfGlassEffect(interactive: false, in: .capsule)
            }
        }
    }
}

// MARK: - 数组安全访问扩展

extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}

#Preview {
    ReaderView(book: Book(
        bookUrl: "test",
        bookname: "测试书籍",
        author: "测试作者",
        coverUrl: nil,
        intro: nil,
        kind: nil,
        lastChapter: nil,
        bookSourceUrl: nil
    ))
}
