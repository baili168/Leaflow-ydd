import SwiftUI
import UIKit

struct ReaderSystemChromeState: Equatable {
    let statusBarHidden: Bool
    let immersiveOverlaysHidden: Bool

    static func reading(
        showStatusBar: Bool,
        showMenu: Bool,
        userInterfaceIdiom: UIUserInterfaceIdiom = UIDevice.current.userInterfaceIdiom
    ) -> ReaderSystemChromeState {
        if userInterfaceIdiom == .pad {
            return ReaderSystemChromeState(
                statusBarHidden: !showStatusBar,
                immersiveOverlaysHidden: true
            )
        }

        return ReaderSystemChromeState(
            statusBarHidden: showStatusBar ? false : !showMenu,
            immersiveOverlaysHidden: !showMenu
        )
    }
}

struct ReaderSystemChromeModifier: ViewModifier {
    @ObservedObject private var observedReadingSettings = ReadingSettings.shared

    @ObservedObject var vm: ReaderViewModel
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
            .task {
                await vm.runInitialLoadTask()
            }
    }
}

struct ReaderLifecycleModifier: ViewModifier {
    @ObservedObject var vm: ReaderViewModel
    let colorScheme: ColorScheme
    @Binding var showSettings: Bool
    @Binding var readerSettingsInitialTabOverride: Int?
    @Binding var pendingHighlightRulesLayoutRebuild: Bool
    @Binding var showMenu: Bool
    @Binding var isSliderChanging: Bool
    @Binding var chapterSliderDraftValue: Double?
    @Binding var lastAppliedColorScheme: ColorScheme?

    let logLifecycle: (String, String) -> Void
    let appStateLabel: () -> String
    let colorSchemeLabel: (ColorScheme?) -> String
    let bumpColorVersion: (String, Bool) -> Void
    let syncSliderValueIfNeeded: () -> Void
    @State private var backgroundHookId: UUID?

    func body(content: Content) -> some View {
        content
            .lfOnChange(of: showSettings) { _, isShowing in
                if !isShowing {
                    logLifecycle("showSettings.close", "needsReflow=\(vm.settings.needsRepagination ? 1 : 0)")
                    readerSettingsInitialTabOverride = nil
                    if vm.settings.needsRepagination || pendingHighlightRulesLayoutRebuild {
                        vm.settings.needsRepagination = false
                        pendingHighlightRulesLayoutRebuild = false
                        logLifecycle("showSettings.close.requestRebuild", "resyncSpeech=1")
                        vm.requestRebuild(resyncSpeech: true)
                    } else if vm.settings.pageMode == .verticalScroll {
                        bumpColorVersion("showSettings.close", false)
                    }
                }
            }
            .lfOnChange(of: vm.settings.needsRepagination) { _, needsRebuild in
                guard needsRebuild, !showSettings else { return }
                logLifecycle("settings.needsRepagination", "value=1 showSettings=0")
                vm.settings.needsRepagination = false
                logLifecycle("settings.needsRepagination.requestRebuild", "resyncSpeech=1")
                vm.requestRebuild(resyncSpeech: true)
            }
            .lfOnChange(of: vm.settings.pageMode) { oldMode, newMode in
                logLifecycle("settings.pageMode", "old=\(oldMode.rawValue) new=\(newMode.rawValue)")
                showMenu = false
                isSliderChanging = false
                chapterSliderDraftValue = nil

                if newMode == .verticalScroll {
                    vm.noteWebViewSettingsChanged()
                    return
                }
                guard oldMode == .verticalScroll else { return }
                Task {
                    await vm.rebuildPagedModeAtCurrentChapterStart()
                }
            }
            .lfOnChange(of: vm.settings.appearanceVersion) { _, _ in
                logLifecycle("settings.appearanceVersion", "")
                let highlightLayoutChanged = vm.settings.consumeContentCustomizationAppearanceChangeIfNeeded()
                if highlightLayoutChanged && !vm.settings.needsRepagination {
                    guard !showSettings else {
                        pendingHighlightRulesLayoutRebuild = true
                        return
                    }
                    pendingHighlightRulesLayoutRebuild = false
                    logLifecycle("settings.appearanceVersion.highlightLayout.requestRebuild", "resyncSpeech=1")
                    vm.requestRebuild(resyncSpeech: true)
                } else if vm.settings.pageMode == .verticalScroll {
                    guard !vm.settings.needsRepagination, !vm.isRenderRebuildPending else {
                        logLifecycle("settings.appearanceVersion.deferVisualRefresh", "rebuildPending=1")
                        return
                    }
                    bumpColorVersion("settings.appearanceVersion", false)
                }
            }
            .lfOnChange(of: vm.settings.contentCustomizationVersion) { _, _ in
                logLifecycle("settings.contentCustomizationVersion", "")
                // 滚动模式通过 webViewSettingsSignature 重新下发设置并刷新章节。
                if vm.settings.pageMode == .verticalScroll {
                    bumpColorVersion("settings.contentCustomizationVersion", false)
                    return
                }
                // 规则 CSS/JS 可能改变排版，翻页模式必须重新分页。
                guard !showSettings else {
                    pendingHighlightRulesLayoutRebuild = true
                    return
                }
                pendingHighlightRulesLayoutRebuild = false
                logLifecycle("settings.contentCustomizationVersion.requestRebuild", "resyncSpeech=1")
                vm.requestRebuild(resyncSpeech: true)
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
                logLifecycle("app.willResignActive", "")
                showMenu = false
                isSliderChanging = false
                chapterSliderDraftValue = nil
                vm.saveProgress()
                ReadingDurationTracker.shared.pauseSession()
                Task { await vm.bookService.flushPendingWrites() }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
                logLifecycle("app.didEnterBackground", "")
                showMenu = false
                isSliderChanging = false
                chapterSliderDraftValue = nil
                vm.saveProgress()
                Task { await vm.bookService.flushPendingWrites() }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
                logLifecycle("app.willEnterForeground", "")
                ReaderLayoutCalculator.invalidateCache()
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    syncSliderValueIfNeeded()
                }
                if ListeningDurationTracker.shared.isActivelyTracking {
                    ReadingDurationTracker.shared.pauseSession()
                } else {
                    ReadingDurationTracker.shared.resumeSession()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                logLifecycle("app.didBecomeActive", "")
                if lastAppliedColorScheme != colorScheme {
                    logLifecycle(
                        "app.didBecomeActive.syncColorScheme",
                        "old=\(colorSchemeLabel(lastAppliedColorScheme)) new=\(colorSchemeLabel(colorScheme))"
                    )
                    lastAppliedColorScheme = colorScheme
                }
                if vm.settings.needsRepagination || vm.paginationNeedsForegroundRetry {
                    vm.paginationNeedsForegroundRetry = false
                    vm.settings.needsRepagination = false
                    logLifecycle("app.didBecomeActive.requestRebuild", "")
                    vm.requestRebuild()
                }
                Task {
                    await vm.syncVisiblePlaceholderIfNeeded(reason: "app.didBecomeActive")
                }
                logLifecycle("app.didBecomeActive.done", "")
            }
            .lfOnChange(of: colorScheme) { _, newScheme in
                let newSchemeLabel = colorSchemeLabel(newScheme)
                let oldSchemeLabel = colorSchemeLabel(lastAppliedColorScheme)
                guard lastAppliedColorScheme != newScheme else {
                    logLifecycle("colorScheme.skip", "new=\(newSchemeLabel)")
                    return
                }
                logLifecycle(
                    "colorScheme.change",
                    "old=\(oldSchemeLabel) new=\(newSchemeLabel)"
                )
                lastAppliedColorScheme = newScheme
                guard !vm.settings.needsRepagination, !vm.isRenderRebuildPending else {
                    logLifecycle("colorScheme.deferVisualRefresh", "rebuildPending=1")
                    return
                }
                bumpColorVersion("colorScheme.change", false)
            }
            .onDisappear {
                logLifecycle("view.onDisappear", "")
                if let hookId = backgroundHookId {
                    AppLifecycleCoordinator.shared.unregisterBeforeBackgroundHook(hookId)
                    backgroundHookId = nil
                }
                Logger.warning(
                    SourceParserMemoryDebug.compose(
                        component: "ReaderView",
                        event: "onDisappear",
                        extraParts: [
                            "book=\(vm.book.bookname)",
                            "triggersParserCleanup=0"
                        ]
                    ),
                    module: .general
                )
                vm.cancelAllTasks()
                vm.stopSpeech()
                ReadingDurationTracker.shared.endSession()
                vm.saveProgress()
                if let source = vm.currentBookSource, source.eventListener == true,
                   let js = source.ruleContent?.callBackJs, !js.isEmpty {
                    let bookSnap = vm.book
                    let chSnap = vm.chapters[safe: vm.currentChapterIndex]
                    LegadoIO.dispatch {
                        _ = LegadoWebBookClient.executeSourceCallback(source: source, event: "endRead", book: bookSnap, chapter: chSnap)
                    }
                }
            }
            .onAppear {
                logLifecycle("view.onAppear", "")
                if let oldId = backgroundHookId {
                    AppLifecycleCoordinator.shared.unregisterBeforeBackgroundHook(oldId)
                }
                backgroundHookId = AppLifecycleCoordinator.shared.registerBeforeBackgroundHook { [weak vm] in
                    vm?.saveProgress()
                }
                vm.onAppear()
                lastAppliedColorScheme = colorScheme
                ReadingDurationTracker.shared.startSession(
                    bookFingerprint: vm.book.contentFingerprint,
                    bookName: vm.book.bookname
                )
                if let source = vm.currentBookSource, source.eventListener == true,
                   let js = source.ruleContent?.callBackJs, !js.isEmpty {
                    let bookSnap = vm.book
                    let chSnap = vm.chapters[safe: vm.currentChapterIndex]
                    LegadoIO.dispatch {
                        _ = LegadoWebBookClient.executeSourceCallback(source: source, event: "startRead", book: bookSnap, chapter: chSnap)
                    }
                }
            }
    }
}

struct ReaderPrimarySheetsModifier: ViewModifier {
    @ObservedObject var vm: ReaderViewModel
    @Binding
    var showChapterList: Bool
    @Binding var showSettings: Bool
    @Binding var readerSettingsInitialTabOverride: Int?
    @Binding var showBrowserSettings: Bool
    @Binding var showHighlightSettings: Bool
    @Binding var showChapterTitleSettings: Bool
    @Binding var showTtsPlayer: Bool
    @Binding var showChangeSource: Bool
    @State private var delayedChapterJumpTask: Task<Void, Never>?


    func body(content: Content) -> some View {
        content
            .onDisappear {
                delayedChapterJumpTask?.cancel()
                delayedChapterJumpTask = nil
            }
            .sheet(isPresented: $showChapterList) {
                ReaderChapterListView(
                    chapters: vm.chapters,
                    currentIndex: vm.currentChapterIndex,
                    loadedIndices: vm.loadedChapterIndices,
                    bookName: vm.book.bookname,
                    onRefresh: {
                        Task { await vm.refreshChapterList() }
                    }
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
            .sheet(isPresented: $showSettings) {
                ReaderSettingsView(
                    initialTab: readerSettingsInitialTabOverride ?? (vm.isAnySpeaking ? 2 : 0),
                    currentSourceUrl: vm.currentBookSource?.bookSourceUrl
                )
                    .appAppearanceColorScheme()
            }
            .sheet(isPresented: $showBrowserSettings) {
                LFNavigationStack {
                    ParagraphCommentSettingsView(currentSourceUrl: vm.currentBookSource?.bookSourceUrl)
                        .toolbar {
                            ToolbarItem(placement: .navigationBarTrailing) {
                                Button("完成") {
                                    showBrowserSettings = false
                                }
                            }
                        }
                }
                .appAppearanceColorScheme()
            }
            .sheet(isPresented: $showHighlightSettings) {
                LFNavigationStack {
                    HighlightStudioView()
                        .toolbar {
                            ToolbarItem(placement: .navigationBarTrailing) {
                                Button("完成") {
                                    showHighlightSettings = false
                                }
                            }
                        }
                }
                .appAppearanceColorScheme()
            }
            .sheet(isPresented: $showChapterTitleSettings) {
                LFNavigationStack {
                    ChapterTitleStyleSettingsView(settings: .constant(ReadingSettings.shared))
                        .toolbar {
                            ToolbarItem(placement: .navigationBarTrailing) {
                                Button("完成") {
                                    showChapterTitleSettings = false
                                }
                            }
                        }
                }
                .appAppearanceColorScheme()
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
            .sheet(isPresented: $showChangeSource) {
                ChangeSourceView(
                    book: vm.book,
                    onSourceChanged: { newBook in
                        vm.handleSourceChanged(newBook: newBook)
                    },
                    cache: vm.changeSourceCache
                )
                .appAppearanceColorScheme()
            }
    }
}

struct ReaderAuxiliaryPresentationModifier: ViewModifier {
    @ObservedObject var vm: ReaderViewModel
    let openableUrl: String?
    let dismissReader: () -> Void
    let commentBrowserSheet: (JSBrowserRequest, BookSource) -> AnyView

    @Binding var showSettings: Bool
    @Binding var loginSource: BookSource?
    @Binding var currentBrowserRequest: JSBrowserRequest?
    @Binding var lastBrowserRequest: JSBrowserRequest?
    @Binding var showSearch: Bool
    @Binding var showReview: Bool
    @Binding var showBookDetail: Bool
    @Binding var showBookmarkList: Bool
    @Binding var showPayConfirm: Bool
    @Binding var payResultUrl: URL?
    @Binding var showPayWebView: Bool
    @Binding var showBrowserAlert: Bool
    @Binding var showAddToBookshelfAlert: Bool
    @Binding var replaceRuleDraft: ReaderReplaceRuleDraft?
    @Binding var colorVersion: Int
    @Binding var showMenu: Bool
    @Binding var widgetEditOriginalPageIndex: Int?
    @Binding var widgetEditMode: Bool
    @State private var widgetEditDelayTask: Task<Void, Never>?

    func body(content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: Notification.Name("JSBridge_refreshBookToc"))) { notification in
                guard let currentKey = vm.currentBookSource?.bookSourceUrl,
                      let key = notification.userInfo?["sourceKey"] as? String,
                      key == currentKey else { return }
                Task { await vm.refreshChapterList() }
            }
            .onReceive(NotificationCenter.default.publisher(for: Notification.Name("JSBridge_refreshContent"))) { notification in
                guard let currentKey = vm.currentBookSource?.bookSourceUrl,
                      let key = notification.userInfo?["sourceKey"] as? String,
                      key == currentKey else { return }
                Task { await vm.refreshCurrentChapter() }
            }
            .onReceive(NotificationCenter.default.publisher(for: Notification.Name("JSBridgeStartBrowser"))) { notification in
                guard let request = notification.userInfo?["request"] as? JSBrowserRequest else {
                    return
                }

                guard let source = vm.currentBookSource else {
                    Logger.debug(
                        "[PARA-CMT-BRIDGE] drop no-source ctx=\(request.presentationContext.rawValue) title=\(request.title) urlHead=\"\(Self.browserRequestLogSnippet(request.url, maxLength: 120))\" urlTail=\"\(Self.browserRequestLogSnippet(request.url, maxLength: 120, fromEnd: true))\"",
                        module: .reader
                    )
                    return
                }

                guard request.tryHandle(sourceKey: source.bookSourceUrl, presentationContext: .reader) else {
                    Logger.debug(
                        "[PARA-CMT-BRIDGE] ignore ctx=\(request.presentationContext.rawValue) title=\(request.title) requestKey=\(request.sourceKey ?? "nil") currentKey=\(source.bookSourceUrl) htmlLen=\(request.html?.count ?? 0) webJsLen=\(request.webJs?.count ?? 0) configLen=\(request.config?.count ?? 0) urlHead=\"\(Self.browserRequestLogSnippet(request.url, maxLength: 120))\" urlTail=\"\(Self.browserRequestLogSnippet(request.url, maxLength: 120, fromEnd: true))\"",
                        module: .reader
                    )
                    return
                }

                Logger.debug(
                    "[PARA-CMT-BRIDGE] accept title=\(request.title) htmlLen=\(request.html?.count ?? 0) webJsLen=\(request.webJs?.count ?? 0) configLen=\(request.config?.count ?? 0) urlHead=\"\(Self.browserRequestLogSnippet(request.url, maxLength: 120))\" urlTail=\"\(Self.browserRequestLogSnippet(request.url, maxLength: 120, fromEnd: true))\"",
                    module: .reader
                )
                lastBrowserRequest = request
                currentBrowserRequest = request
            }
            .sourceLogin(
                source: $loginSource,
                book: vm.book,
                chapter: vm.chapters[safe: vm.currentChapterIndex]
            )
            .sheet(item: $currentBrowserRequest, onDismiss: {
                if let request = lastBrowserRequest {
                    lastBrowserRequest = nil
                    Task { @MainActor in
                        await request.flushCookiesAndComplete()
                    }
                }
            }) { request in
                if let source = vm.currentBookSource {
                    commentBrowserSheet(request, source)
                } else {
                    EmptyView()
                }
            }
            .sheet(isPresented: $showSearch) {
                FullTextSearchView(
                    chapters: vm.chapters,
                    loadedChapterIndices: Array(vm.chapterContents.keys),
                    chapterContentProvider: { index in vm.chapterContents[index]?.loadedText },
                    onSelect: { chapterIndex, _ in
                        Task {
                            await vm.jumpToChapter(chapterIndex)
                        }
                    }
                )
                .appAppearanceColorScheme()
            }
            .sheet(isPresented: $showReview) {
                if let source = vm.currentBookSource {
                    LFNavigationStack {
                        BookReviewView(
                            source: source,
                            book: vm.book,
                            chapter: vm.chapters[safe: vm.currentChapterIndex]
                        )
                    }
                    .appAppearanceColorScheme()
                }
            }
            .sheet(isPresented: $showBookDetail) {
                BookDetailView(
                    book: vm.book,
                    onRead: { _ in showBookDetail = false },
                    initialChapters: vm.chapters
                )
                .appAppearanceColorScheme()
            }
            .sheet(isPresented: $showBookmarkList) {
                BookmarkListView(
                    bookKey: vm.book.contentFingerprint,
                    chapters: vm.chapters,
                    onSelect: { chapterIndex in
                        showBookmarkList = false
                        Task {
                            await vm.jumpToChapter(chapterIndex)
                        }
                    }
                )
                .appAppearanceColorScheme()
            }
            .alert("购买章节", isPresented: $showPayConfirm) {
                Button("购买") {
                    Task {
                        if let url = await vm.performPayAction(),
                           let payUrl = URL(string: url) ?? URL(string: url.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? url) {
                            payResultUrl = payUrl
                            showPayWebView = true
                        }
                    }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text(vm.chapters[safe: vm.currentChapterIndex]?.name ?? "")
            }
            .alert("在浏览器中打开", isPresented: $showBrowserAlert) {
                Button("打开") {
                    if let openableUrl {
                        BrowserHelper.open(openableUrl)
                    }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("将跳转到系统浏览器打开当前页面")
            }
            .sheet(isPresented: $showPayWebView) {
                if let url = payResultUrl {
                    LFNavigationStack {
                        PlatformWebView(url: url, source: vm.currentBookSource, resolveDynamicHeaders: true)
                            .navigationTitle("购买")
                            .navigationBarTitleDisplayMode(.inline)
                            .toolbar {
                                ToolbarItem(placement: .cancellationAction) {
                                    Button("完成") {
                                        showPayWebView = false
                                        payResultUrl = nil
                                        Task { await vm.refreshCurrentChapter() }
                                    }
                                }
                            }
                    }
                    .appAppearanceColorScheme()
                }
            }
            .alert("加入书架", isPresented: $showAddToBookshelfAlert) {
                Button("加入") {
                    vm.addBookToBookshelf()
                    dismissReader()
                }
                Button("不加入", role: .cancel) {
                    dismissReader()
                }
            } message: {
                Text("是否将《\(vm.book.bookname)》加入书架？")
            }
            .sheet(item: $replaceRuleDraft) { draft in
                ReplaceRuleCreationSheet(
                    sourceText: draft.sourceText,
                    onSave: { pattern, replacement in
                        let rule = ReaderReplaceRuleCreation.makeRule(pattern: pattern, replacement: replacement)
                        guard ReplaceRuleService.shared.addRule(rule) else { return }
                        if ReaderReplaceRuleCreation.enableReplaceRuleIfNeeded(&vm.book.useReplaceRule) {
                            vm.bookService.updateBook(vm.book)
                        }
                        vm.toggleReplaceRuleTask?.cancel()
                        vm.toggleReplaceRuleTask = Task {
                            await vm.reloadCurrentChapterContent()
                            colorVersion += 1
                        }
                    }
                )
                .lfPresentationDetents([.height(280)])
                .appAppearanceColorScheme()
            }
            .onReceive(NotificationCenter.default.publisher(for: .readerEnterWidgetEditMode)) { _ in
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
            .onDisappear {
                widgetEditDelayTask?.cancel()
                widgetEditDelayTask = nil
            }
    }

    private static func browserRequestLogSnippet(_ text: String, maxLength: Int = 100, fromEnd: Bool = false) -> String {
        guard text.count > maxLength else { return text }
        if fromEnd {
            return "..." + String(text.suffix(maxLength))
        }
        return String(text.prefix(maxLength)) + "..."
    }
}

extension View {
    func readerSystemChrome(
        vm: ReaderViewModel,
        readerColorScheme: ColorScheme,
        showMenu: Binding<Bool>
    ) -> some View {
        modifier(
            ReaderSystemChromeModifier(
                vm: vm,
                readerColorScheme: readerColorScheme,
                showMenu: showMenu
            )
        )
    }

    func readerLifecycle(
        vm: ReaderViewModel,
        colorScheme: ColorScheme,
        showSettings: Binding<Bool>,
        readerSettingsInitialTabOverride: Binding<Int?>,
        pendingHighlightRulesLayoutRebuild: Binding<Bool>,
        showMenu: Binding<Bool>,
        isSliderChanging: Binding<Bool>,
        chapterSliderDraftValue: Binding<Double?>,
        lastAppliedColorScheme: Binding<ColorScheme?>,
        logLifecycle: @escaping (String, String) -> Void,
        appStateLabel: @escaping () -> String,
        colorSchemeLabel: @escaping (ColorScheme?) -> String,
        bumpColorVersion: @escaping (String, Bool) -> Void,
        syncSliderValueIfNeeded: @escaping () -> Void
    ) -> some View {
        modifier(
            ReaderLifecycleModifier(
                vm: vm,
                colorScheme: colorScheme,
                showSettings: showSettings,
                readerSettingsInitialTabOverride: readerSettingsInitialTabOverride,
                pendingHighlightRulesLayoutRebuild: pendingHighlightRulesLayoutRebuild,
                showMenu: showMenu,
                isSliderChanging: isSliderChanging,
                chapterSliderDraftValue: chapterSliderDraftValue,
                lastAppliedColorScheme: lastAppliedColorScheme,
                logLifecycle: logLifecycle,
                appStateLabel: appStateLabel,
                colorSchemeLabel: colorSchemeLabel,
                bumpColorVersion: bumpColorVersion,
                syncSliderValueIfNeeded: syncSliderValueIfNeeded
            )
        )
    }

    func readerPrimarySheets(
        vm: ReaderViewModel,
        showChapterList: Binding<Bool>,
        showSettings: Binding<Bool>,
        readerSettingsInitialTabOverride: Binding<Int?>,
        showBrowserSettings: Binding<Bool>,
        showHighlightSettings: Binding<Bool>,
        showChapterTitleSettings: Binding<Bool>,
        showTtsPlayer: Binding<Bool>,
        showChangeSource: Binding<Bool>
    ) -> some View {
        modifier(
            ReaderPrimarySheetsModifier(
                vm: vm,
                showChapterList: showChapterList,
                showSettings: showSettings,
                readerSettingsInitialTabOverride: readerSettingsInitialTabOverride,
                showBrowserSettings: showBrowserSettings,
                showHighlightSettings: showHighlightSettings,
                showChapterTitleSettings: showChapterTitleSettings,
                showTtsPlayer: showTtsPlayer,
                showChangeSource: showChangeSource
            )
        )
    }

    func readerAuxiliaryPresentations(
        vm: ReaderViewModel,
        openableUrl: String?,
        dismissReader: @escaping () -> Void,
        commentBrowserSheet: @escaping (JSBrowserRequest, BookSource) -> AnyView,
        showSettings: Binding<Bool>,
        loginSource: Binding<BookSource?>,
        currentBrowserRequest: Binding<JSBrowserRequest?>,
        lastBrowserRequest: Binding<JSBrowserRequest?>,
        showSearch: Binding<Bool>,
        showReview: Binding<Bool>,
        showBookDetail: Binding<Bool>,
        showBookmarkList: Binding<Bool>,
        showPayConfirm: Binding<Bool>,
        payResultUrl: Binding<URL?>,
        showPayWebView: Binding<Bool>,
        showBrowserAlert: Binding<Bool>,
        showAddToBookshelfAlert: Binding<Bool>,
        replaceRuleDraft: Binding<ReaderReplaceRuleDraft?>,
        colorVersion: Binding<Int>,
        showMenu: Binding<Bool>,
        widgetEditOriginalPageIndex: Binding<Int?>,
        widgetEditMode: Binding<Bool>
    ) -> some View {
        modifier(
            ReaderAuxiliaryPresentationModifier(
                vm: vm,
                openableUrl: openableUrl,
                dismissReader: dismissReader,
                commentBrowserSheet: commentBrowserSheet,
                showSettings: showSettings,
                loginSource: loginSource,
                currentBrowserRequest: currentBrowserRequest,
                lastBrowserRequest: lastBrowserRequest,
                showSearch: showSearch,
                showReview: showReview,
                showBookDetail: showBookDetail,
                showBookmarkList: showBookmarkList,
                showPayConfirm: showPayConfirm,
                payResultUrl: payResultUrl,
                showPayWebView: showPayWebView,
                showBrowserAlert: showBrowserAlert,
                showAddToBookshelfAlert: showAddToBookshelfAlert,
                replaceRuleDraft: replaceRuleDraft,
                colorVersion: colorVersion,
                showMenu: showMenu,
                widgetEditOriginalPageIndex: widgetEditOriginalPageIndex,
                widgetEditMode: widgetEditMode
            )
        )
    }
}
