import SwiftUI

@MainActor
private struct MainTabChromeModifier: ViewModifier {
    @ObservedObject var tabSelection: TabSelection
    @ObservedObject var themeManager: AppThemeManager
    let themeColorScheme: ColorScheme
    @ObservedObject var settings: ReadingSettings
    let tabAppearanceSignature: String

    @State private var globalLoginSource: BookSource?
    @State private var globalBookDetail: Book?
    @State private var globalReadingBook: Book?

    func body(content: Content) -> some View {
        content
            .environmentObject(tabSelection)
            .tint(themeManager.accentColor(for: themeColorScheme))
            .font(themeManager.defaultFont)
            .appThemeText(.primary)
            .preferredColorScheme(themeManager.preferredColorSchemeOverride)
            .globalToastOverlay()
            .modifier(MainTabMiniPlayerModifier())
            .modifier(MainTabThemeLifecycleModifier(
                themeManager: themeManager,
                tabAppearanceSignature: tabAppearanceSignature,
                syncUIKitAppearance: syncUIKitAppearance
            ))
            .lfOnChange(of: settings.showStatisticsTab) { _, showStatisticsTab in
                handleStatisticsVisibilityChange(showStatisticsTab)
            }
            .onReceive(NotificationCenter.default.publisher(for: JSOpenBridge.notificationName)) { notification in
                handleGlobalJSOpen(notification)
            }
            .sourceLogin(source: $globalLoginSource)
            .sheet(item: $globalBookDetail) { book in
                LFNavigationStack {
                    BookDetailView(book: book) { targetBook in
                        globalBookDetail = nil
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                            globalReadingBook = targetBook
                        }
                    }
                }
            }
            .fullScreenCover(item: $globalReadingBook) { book in
                ReaderRouter(book: book)
            }
    }

    private func handleGlobalJSOpen(_ notification: Notification) {
        guard let userInfo = notification.userInfo,
              let rawName = userInfo[JSOpenBridge.nameKey] as? String else { return }
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let rawUrl = (userInfo[JSOpenBridge.urlKey] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let origin = (userInfo[JSOpenBridge.originKey] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = (userInfo[JSOpenBridge.titleKey] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let context = userInfo[JSOpenBridge.presentationContextKey] as? String

        // Explore 页有自己的 sheet 处理器处理 login/explore/search，避免双弹
        let isExploreContext = (context == JSBrowserPresentationContext.explore.rawValue)

        switch name {
        case "url":
            guard let rawUrl,
                  let url = URL(string: rawUrl),
                  let scheme = url.scheme?.lowercased(),
                  scheme == "http" || scheme == "https" else { return }
            UIApplication.shared.open(url)

        case "login":
            guard !isExploreContext else { return }
            if let sourceUrl = origin ?? rawUrl,
               let source = SourceService.shared.getSource(byUrl: sourceUrl) {
                globalLoginSource = source
            }

        case "search":
            guard !isExploreContext else { return }
            tabSelection.selectedTab = .search

        case "explore":
            guard !isExploreContext else { return }
            tabSelection.selectedTab = .explore

        case "bookinfo":
            guard let bookUrl = rawUrl, !bookUrl.isEmpty else { return }
            let sourceUrl = (origin?.isEmpty == false) ? origin : nil
            let existing = BookService.shared.bookshelf.first(where: { $0.bookUrl == bookUrl })
            globalBookDetail = existing ?? Book(
                bookUrl: bookUrl,
                bookname: (title?.isEmpty == false ? title! : "书籍详情"),
                bookSourceUrl: sourceUrl
            )

        default:
            break
        }
    }

    private func syncUIKitAppearance() {
        themeManager.applyUIKitAppearance()
    }

    private func handleStatisticsVisibilityChange(_ showStatisticsTab: Bool) {
        if !showStatisticsTab && tabSelection.selectedTab == .statistics {
            tabSelection.selectedTab = .bookshelf
        }
    }
}

@MainActor
private struct MainTabMiniPlayerModifier: ViewModifier {
    func body(content: Content) -> some View {
        content.overlay {
            AudioMiniPlayerOverlay()
        }
    }
}

@MainActor
private struct MainTabThemeLifecycleModifier: ViewModifier {
    @ObservedObject var themeManager: AppThemeManager
    let tabAppearanceSignature: String
    let syncUIKitAppearance: () -> Void

    func body(content: Content) -> some View {
        content
            .onAppear(perform: syncUIKitAppearance)
            .lfOnChange(of: tabAppearanceSignature) {
                applyUIKitAppearance()
            }
            .lfOnChange(of: themeManager.preferredColorSchemeOverride) {
                refreshUIKitAppearanceIfNeeded()
            }
    }

    private func applyUIKitAppearance() {
        themeManager.applyUIKitAppearance()
    }

    private func refreshUIKitAppearanceIfNeeded() {
        guard themeManager.preferredColorSchemeOverride == nil else { return }
        Task { @MainActor in
            await Task.yield()
            syncUIKitAppearance()
        }
    }
}

extension View {
    @MainActor
    func mainTabChrome(
        tabSelection: TabSelection,
        themeManager: AppThemeManager,
        themeColorScheme: ColorScheme,
        settings: ReadingSettings,
        tabAppearanceSignature: String
    ) -> some View {
        modifier(
            MainTabChromeModifier(
                tabSelection: tabSelection,
                themeManager: themeManager,
                themeColorScheme: themeColorScheme,
                settings: settings,
                tabAppearanceSignature: tabAppearanceSignature
            )
        )
    }
}
