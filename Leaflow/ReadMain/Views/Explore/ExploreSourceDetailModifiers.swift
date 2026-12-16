import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

enum ExploreJavaOpenAction {
    case ignore
    case login
    case openExplore(ExploreOpenRoute)
    case openSearch(ExploreSearchRoute)
    case toast(String)
    case unsupported(name: String, url: String?)
}

func _exploreJavaOpenAction(
    from notification: Notification,
    source: BookSource
) -> ExploreJavaOpenAction {
    guard let userInfo = notification.userInfo else { return .ignore }
    if let sourceKey = userInfo[JSOpenBridge.sourceKeyKey] as? String,
       sourceKey != source.bookSourceUrl {
        return .ignore
    }

    guard let rawName = userInfo[JSOpenBridge.nameKey] as? String else { return .ignore }
    let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let url = userInfo[JSOpenBridge.urlKey] as? String
    let title = userInfo[JSOpenBridge.titleKey] as? String
    let origin = userInfo[JSOpenBridge.originKey] as? String
    let contextValue = userInfo[JSOpenBridge.presentationContextKey] as? String
    let presentationContext = contextValue.flatMap(JSBrowserPresentationContext.init(rawValue:)) ?? .automatic

    switch name {
    case "login":
        return .login
    case "explore":
        guard let url, !url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .toast("发现入口缺少链接")
        }
        return .openExplore(ExploreOpenRoute(name: name, url: url, title: title, origin: origin, presentationContext: presentationContext))
    case "search":
        let keyword = (title ?? url ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { return .toast("请输入搜索关键词") }
        return .openSearch(ExploreSearchRoute(keyword: keyword, scope: origin))
    case "rss", "sort":
        return .toast("当前版本暂未实现 \(rawName) 入口")
    default:
        return .unsupported(name: rawName, url: url)
    }
}

struct ExploreBrowserSheetContent: View {
    let source: BookSource
    let request: JSBrowserRequest
    let onClose: () -> Void

    var body: some View {
        if let navigationRequest = request.resolvedNavigationRequest(fallbackSource: source) {
            LFNavigationStack {
                InteractiveBrowserWebView(
                    source: source,
                    navigationRequest: navigationRequest,
                    request: request,
                    runtimeContext: request.runtimeContext,
                    presentationContext: request.presentationContext,
                    html: request.html,
                    webJs: request.webJs,
                    onHTMLCaptured: { request.result = $0 },
                    onHostAppNavigation: { deepLink in
#if canImport(UIKit)
                        UIApplication.shared.open(deepLink)
#endif
                    },
                    onWebViewReady: { request.attachWebView($0) }
                )
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle(request.title.isEmpty ? "浏览器" : request.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("完成", action: onClose)
                    }
                }
            }
            .modifier(GlobalJSToastModifier())
        } else {
            LFContentUnavailableView("无法打开浏览器", systemImage: "exclamationmark.triangle", description: Text("书源请求解析失败"))
        }
    }
}

/// 发现页公共外壳（导航栏 + 通知监听 + 书籍详情/阅读器/筛选/浏览器/登录/设置弹窗）
/// 由 ExploreSourceDetailView 与 ExploreSourceFeedView 共用。
private struct ExplorePageShellModifier: ViewModifier {
    @ObservedObject var engine: ExploreFilterEngine
    let categoryGroups: [ExploreCategoryGroup]
    let selectedCategory: ExploreCategory?
    let selectedCategoryTitle: String
    let onAppear: () -> Void
    let onDisappear: () -> Void
    let onRefresh: () -> Void
    let onSelectCategory: (ExploreCategory) -> Void

    @EnvironmentObject private var sourceService: SourceService
    @EnvironmentObject private var settings: ReadingSettings

    private var canShowFilters: Bool {
        !categoryGroups.isEmpty || !engine.actionControls.isEmpty
    }

    private var pendingTextPresented: Binding<Bool> {
        Binding(
            get: { engine.pendingTextAction != nil },
            set: { if !$0 { engine.pendingTextAction = nil } }
        )
    }

    func body(content: Content) -> some View {
        content
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button { engine.showExploreSettings = true } label: {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel("书签设置")
                }
                ToolbarItem(placement: .principal) {
                    Text(engine.source.bookSourceName)
                        .font(.themed(.subheadline).weight(.semibold))
                        .appThemeText(.primary)
                        .lineLimit(1)
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    HStack(spacing: 12) {
                        if let loginUrl = engine.source.loginUrl, !loginUrl.isEmpty {
                            Button { engine.loginSource = engine.source } label: {
                                Image(systemName: "person.crop.circle").appThemeText(.secondary)
                            }
                            .appThemeTint(.secondary)
                        }
                        if canShowFilters {
                            Button { engine.showFilterSheet = true } label: {
                                HStack(spacing: 4) {
                                    Text(selectedCategoryTitle).font(.themed(.subheadline))
                                    Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
                                }
                                .appThemeText(.primary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                            }
                            .buttonStyle(.plain)
                            .appThemeTint(.primary)
                        }
                    }
                }
            }
            .onAppear(perform: onAppear)
            .onDisappear(perform: onDisappear)
            .onReceive(NotificationCenter.default.publisher(for: Notification.Name("JSBridgeRefreshExplore"))) { notification in
                if let incomingKey = notification.userInfo?["sourceKey"] as? String,
                   !incomingKey.isEmpty,
                   incomingKey != engine.source.bookSourceUrl {
                    return
                }
                onRefresh()
            }
            .onReceive(NotificationCenter.default.publisher(for: Notification.Name("JSBridgeStartBrowser"))) {
                engine.handleStartBrowserNotification($0)
            }
            .onReceive(NotificationCenter.default.publisher(for: JSOpenBridge.notificationName)) {
                engine.handleJavaOpen($0)
            }
            .fullScreenCover(item: $engine.readingBook) { book in
                ReaderRouter(book: book).id(book.id)
            }
            .sheet(item: $engine.selectedBook) { selection in
                BookDetailView(book: selection.book) { engine.handleReadBookFromDetail($0) }
                    .id(selection.id)
            }
            .lfOnChange(of: engine.selectedBook) { _, newValue in
                engine.handleSelectedBookChange(newValue)
            }
            .fullScreenCover(isPresented: $engine.showFilterSheet) {
                ExploreCategoryFilterSheet(
                    engine: engine,
                    categoryGroups: categoryGroups,
                    selectedCategory: selectedCategory,
                    onSelectCategory: { category in
                        engine.showFilterSheet = false
                        onSelectCategory(category)
                    },
                    onClose: { engine.showFilterSheet = false }
                )
                .modifier(GlobalJSToastModifier())
            }
            .lfOnChange(of: engine.showFilterSheet) { _, isPresented in
                if !isPresented { engine.presentPendingBrowserRequestAfterFilterDismiss() }
            }
            .settingsTextInputAlert(engine.pendingTextAction?.title ?? "输入内容", isPresented: pendingTextPresented,
                                    text: $engine.pendingTextActionValue, placeholder: "输入内容", confirmTitle: "确定",
                                    message: engine.pendingTextActionMessage,
                                    onConfirm: { engine.commitPendingTextAction() }, onCancel: { engine.pendingTextAction = nil })
            .sheet(item: $engine.currentBrowserRequest, onDismiss: { engine.finishExploreBrowserRequestIfNeeded() }) { request in
                ExploreBrowserSheetContent(source: engine.source, request: request) {
                    engine.currentBrowserRequest = nil
                }
            }
            .sheet(item: $engine.openedExploreRoute) { route in
                LFNavigationStack {
                    ExploreOpenedBookListView(source: engine.source, title: route.displayTitle, exploreUrl: route.url, keyword: nil)
                }
                .modifier(GlobalJSToastModifier())
            }
            .sheet(item: $engine.openedSearchRoute) { route in
                LFNavigationStack {
                    ExploreOpenedBookListView(source: engine.source, title: route.displayTitle, exploreUrl: "", keyword: route.keyword)
                }
                .modifier(GlobalJSToastModifier())
            }
            .sourceLogin(source: $engine.loginSource, onDismiss: onRefresh)
            .sheet(isPresented: $engine.showExploreSettings) {
                ExploreSettingsSheet(
                    launchSourceCandidates: ExploreSettingsSheet.launchCandidates(from: sourceService.bookSources)
                )
                .environmentObject(settings)
            }
    }
}

extension View {
    func explorePageShell(
        engine: ExploreFilterEngine,
        categoryGroups: [ExploreCategoryGroup],
        selectedCategory: ExploreCategory?,
        selectedCategoryTitle: String,
        onAppear: @escaping () -> Void,
        onDisappear: @escaping () -> Void,
        onRefresh: @escaping () -> Void,
        onSelectCategory: @escaping (ExploreCategory) -> Void
    ) -> some View {
        modifier(
            ExplorePageShellModifier(
                engine: engine,
                categoryGroups: categoryGroups,
                selectedCategory: selectedCategory,
                selectedCategoryTitle: selectedCategoryTitle,
                onAppear: onAppear,
                onDisappear: onDisappear,
                onRefresh: onRefresh,
                onSelectCategory: onSelectCategory
            )
        )
    }
}
