import SwiftUI
import Combine

enum AppTab: String, CaseIterable, Hashable {
    case bookshelf
    case explore
    case statistics
    case settings
    case search
}

// 用于在子视图中切换 Tab
class TabSelection: ObservableObject {
    @Published var selectedTab: AppTab = .bookshelf
    /// 发现页长按配置 → 搜索页单源搜索的桥接
    @Published var pendingSingleSource: BookSource?
}

struct MainTabView: View {
    @StateObject private var tabSelection = TabSelection()
    @State private var settingsNavigationPath = LFNavigationPath()
    @EnvironmentObject private var settings: ReadingSettings
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale
    @ObservedObject private var themeManager = AppThemeManager.shared
    private var themeColorScheme: ColorScheme {
        themeManager.effectiveColorScheme(for: colorScheme)
    }
    private var tabAppearanceSignature: String {
        [
            themeManager.currentTheme.id,
            themeColorScheme == .dark ? "dark" : "light",
            themeManager.isTabTextHidden ? "textHidden" : "textVisible",
            "\(Int(themeManager.tabIconSize.rounded()))",
            themeManager.useClassicTabBar ? "classic" : "modern",
            settings.showStatisticsTab ? "statistics" : "noStatistics"
        ].joined(separator: ":")
    }

    var body: some View {
        selectedTabRoot
            .mainTabChrome(
                tabSelection: tabSelection,
                themeManager: themeManager,
                themeColorScheme: themeColorScheme,
                settings: settings,
                tabAppearanceSignature: tabAppearanceSignature
            )
    }

    @ViewBuilder
    private var selectedTabRoot: some View {
        Group {
            if #available(iOS 26.0, *), !themeManager.useClassicTabBar {
                nativeSearchTabView
                    .tabBarMinimizeBehavior(.onScrollDown)
            } else {
                nativeClassicTabView
            }
        }
    }
    
    // MARK: - Tab 标签生成
    
    @ViewBuilder
    private func tabLabel(_ tab: TabPage, name: String, appTab: AppTab) -> some View {
        let isSelected = tabSelection.selectedTab == appTab
        let icon = isSelected ? themeManager.selectedTabIcon(for: tab, colorScheme: themeColorScheme) : themeManager.tabIcon(for: tab, colorScheme: themeColorScheme)
        let size = themeManager.tabIconSize
        if themeManager.isTabTextHidden {
            Label {
                Text("")
            } icon: {
                icon.tabImage(size: size, displayScale: displayScale)
            }
            .labelStyle(.iconOnly)
            .accessibilityLabel(name)
            .accessibilityIdentifier("tab.\(appTab.rawValue)")
        } else {
            Label {
                Text(name)
            } icon: {
                icon.tabImage(size: size, displayScale: displayScale)
            }
            .accessibilityIdentifier("tab.\(appTab.rawValue)")
        }
    }

    // MARK: - iOS 26 原生搜索 Tab
    @available(iOS 26.0, *)
    private var nativeSearchTabView: some View {
        TabView(selection: $tabSelection.selectedTab) {
            Tab(value: .bookshelf) {
                BookshelfView()
            } label: {
                tabLabel(.bookshelf, name: "书架", appTab: .bookshelf)
            }
            
            Tab(value: .explore) {
                ExploreView()
            } label: {
                tabLabel(.explore, name: "书签", appTab: .explore)
            }
            
            if settings.showStatisticsTab {
                Tab(value: .statistics) {
                    ReadingStatsView()
                } label: {
                    tabLabel(.stats, name: "统计", appTab: .statistics)
                }
            }
            
            Tab(value: .settings) {
                SettingsView(navigationPath: $settingsNavigationPath)
            } label: {
                tabLabel(.settings, name: "设置", appTab: .settings)
            }
            
            Tab(value: .search, role: .search) {
                SearchView()
            } label: {
                tabLabel(.search, name: "搜索", appTab: .search)
            }
        }
        .tabViewStyle(.sidebarAdaptable)
    }
    
    // MARK: - iOS 26 原生经典 Tab
    private var nativeClassicTabView: some View {
        TabView(selection: $tabSelection.selectedTab) {
            BookshelfView()
                .tabItem {
                    tabLabel(.bookshelf, name: "书架", appTab: .bookshelf)
                }
                .tag(AppTab.bookshelf)
            
            ExploreView()
                .tabItem {
                    tabLabel(.explore, name: "书签", appTab: .explore)
                }
                .tag(AppTab.explore)
            
            if settings.showStatisticsTab {
                ReadingStatsView()
                    .tabItem {
                        tabLabel(.stats, name: "统计", appTab: .statistics)
                    }
                    .tag(AppTab.statistics)
            }
            
            SettingsView(navigationPath: $settingsNavigationPath)
                .tabItem {
                    tabLabel(.settings, name: "设置", appTab: .settings)
                }
                .tag(AppTab.settings)
            
            SearchView()
                .tabItem {
                    tabLabel(.search, name: "搜索", appTab: .search)
                }
                .tag(AppTab.search)
        }
    }
}

#Preview {
    MainTabView()
        .environmentObject(SourceService.shared)
        .environmentObject(BookService.shared)
        .environmentObject(LocalBookService.shared)
        .environmentObject(ReadingSettings.shared)
        .environmentObject(ChapterCacheService.shared)
        .environmentObject(AppErrorPresenter.shared)
        .environmentObject(ReadingStatisticsService.shared)
}
