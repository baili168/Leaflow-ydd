import SwiftUI
import Combine

/// 发现分类模型
nonisolated struct ExploreCategory: Identifiable, Hashable, Sendable, Codable {
    let title: String
    let url: String
    nonisolated var id: String { title + "::" + url }
    
    // select 筛选器支持（Legado 发现页 type:"select"）
    var type: String?              // "select" 表示下拉筛选器
    var chars: [String]?           // 可选项列表
    var defaultValue: String?      // 默认选中值
    var action: String?            // 选中后执行的 JS 表达式
    var viewName: String?          // Legado ExploreKind.viewName
    var isActionUrl: Bool?         // JVM 判定的纯副作用 URL 动作（不再在 Swift 猜测 {{...}} 模板）
    var style: LegadoExploreKindStyleDTO?  // JVM 透传的 Legado ExploreKind.style 布局元信息
    
    nonisolated func hash(into hasher: inout Hasher) {
        hasher.combine(title)
        hasher.combine(url)
    }
    
    nonisolated static func == (lhs: ExploreCategory, rhs: ExploreCategory) -> Bool {
        lhs.title == rhs.title && lhs.url == rhs.url
    }

    private nonisolated var normalizedType: String {
        type?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
    }
    
    /// 是否为 select 筛选器
    nonisolated var isSelectFilter: Bool {
        normalizedType == "select"
    }

    nonisolated var isButtonAction: Bool {
        normalizedType == "button"
    }

    nonisolated var isToggleAction: Bool {
        normalizedType == "toggle"
    }

    nonisolated var isTextAction: Bool {
        normalizedType == "text"
    }

    nonisolated var isActionControl: Bool {
        isButtonAction || isToggleAction || isTextAction || isUrlActionEntry
    }

    nonisolated var isPlaceholderControl: Bool {
        url.isEmpty && title.trimmingCharacters(in: .whitespacesAndNewlines) == "※"
    }

    nonisolated var isUrlEntry: Bool {
        normalizedType.isEmpty || normalizedType == "url"
    }

    nonisolated var isUrlActionEntry: Bool {
        isUrlEntry && (isActionUrl == true)
    }

    nonisolated var isListEntry: Bool {
        isUrlEntry && !isUrlActionEntry && !url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    nonisolated var isGroupHeader: Bool {
        url.isEmpty && !isSelectFilter && !isActionControl
    }

    nonisolated func normalizedSelectValue(currentValue: String?) -> String {
        let trimmedCurrent = currentValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let trimmedChars = (chars ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        guard !trimmedChars.isEmpty else {
            if !trimmedCurrent.isEmpty { return trimmedCurrent }
            return defaultValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }

        if !trimmedCurrent.isEmpty, trimmedChars.contains(trimmedCurrent) {
            return trimmedCurrent
        }

        if !trimmedCurrent.isEmpty {
            return trimmedChars.first ?? trimmedCurrent
        }

        let trimmedDefault = defaultValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmedDefault.isEmpty, trimmedChars.contains(trimmedDefault) {
            return trimmedDefault
        }

        return trimmedChars.first ?? ""
    }
}

/// 发现分类分组（含标题 + 子分类）
nonisolated struct ExploreCategoryGroup: Identifiable, Equatable, Sendable, Codable {
    let title: String
    let categories: [ExploreCategory]
    nonisolated var id: String {
        if let first = categories.first, let last = categories.last {
            return title + "::" + first.id + "::" + last.id + "::\(categories.count)"
        }
        return title
    }
    
    nonisolated static func == (lhs: ExploreCategoryGroup, rhs: ExploreCategoryGroup) -> Bool {
        lhs.title == rhs.title && lhs.categories == rhs.categories
    }
}

struct BrowserSite: Identifiable, Codable, Hashable {
    var id: UUID
    var name: String
    var rawURL: String

    init(id: UUID = UUID(), name: String, rawURL: String) {
        self.id = id
        self.name = name
        self.rawURL = rawURL
    }

    var normalizedURL: URL? {
        Self.normalizedURL(from: rawURL)
    }

    var displayURL: String {
        guard var value = normalizedURL?.absoluteString else { return rawURL }
        if value.hasPrefix("https://") { value = String(value.dropFirst(8)) }
        else if value.hasPrefix("http://") { value = String(value.dropFirst(7)) }
        if value.hasSuffix("/") { value = String(value.dropLast()) }
        return value
    }

    static func normalizedURL(from rawValue: String) -> URL? {
        var value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        if !value.contains("://") {
            value = "https://" + value
        }
        guard let url = URL(string: value)
            ?? URL(string: value.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? value),
            let scheme = url.scheme?.lowercased(),
            (scheme == "http" || scheme == "https"),
            url.host?.isEmpty == false else {
            return nil
        }
        return url
    }

    static func fallbackName(for url: URL) -> String {
        let host = url.host?.replacingOccurrences(of: "www.", with: "")
        return host?.isEmpty == false ? host! : url.absoluteString
    }
}

@MainActor
final class BrowserSiteStore: ObservableObject {
    @Published var sites: [BrowserSite] = []

    private static let storageKey = "BrowserSites"
    private static let defaultBingSeededKey = "BrowserSites.defaultBingSeeded"
    private static let defaultBingSite = BrowserSite(name: "Bing 搜索", rawURL: "https://www.bing.com")
    private let userDefaults: UserDefaults

    init(userDefaults: UserDefaults = .standard) {
        self.userDefaults = userDefaults
        load()
    }

    func addSite(name: String, rawURL: String) {
        guard let url = BrowserSite.normalizedURL(from: rawURL) else { return }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = trimmedName.isEmpty ? BrowserSite.fallbackName(for: url) : trimmedName
        let finalURL = url.absoluteString

        if let existingIndex = sites.firstIndex(where: { $0.normalizedURL?.absoluteString == finalURL }) {
            sites[existingIndex].name = finalName
            sites[existingIndex].rawURL = finalURL
        } else {
            sites.append(BrowserSite(name: finalName, rawURL: finalURL))
        }
        save()
    }

    func deleteSite(_ site: BrowserSite) {
        sites.removeAll { $0.id == site.id }
        save()
    }

    private func load() {
        guard let data = userDefaults.data(forKey: Self.storageKey),
              let decoded = try? JSONDecoder().decode([BrowserSite].self, from: data) else {
            if userDefaults.bool(forKey: Self.defaultBingSeededKey) {
                sites = []
            } else {
                sites = [Self.defaultBingSite]
                userDefaults.set(true, forKey: Self.defaultBingSeededKey)
                save()
            }
            return
        }
        var loadedSites = decoded.filter { $0.normalizedURL != nil }
        if !userDefaults.bool(forKey: Self.defaultBingSeededKey) {
            let bingHost = Self.defaultBingSite.normalizedURL?.host
            if !loadedSites.contains(where: { $0.normalizedURL?.host == bingHost }) {
                loadedSites.insert(Self.defaultBingSite, at: 0)
            }
            userDefaults.set(true, forKey: Self.defaultBingSeededKey)
            sites = loadedSites
            save()
        } else {
            sites = loadedSites
        }
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(sites) else { return }
        userDefaults.set(data, forKey: Self.storageKey)
    }
}

private enum BrowserHomeItem: Identifiable {
    case site(BrowserSite)
    case source(BookSource)

    var id: String {
        switch self {
        case .site(let site):
            return "site_\(site.id.uuidString)"
        case .source(let source):
            return "source_\(source.id)"
        }
    }
}


// MARK: - 浏览器主视图（站点 + 配置发现）

struct ExploreView: View {
    @EnvironmentObject private var sourceService: SourceService
    @EnvironmentObject private var bookService: BookService
    @EnvironmentObject private var tabSelection: TabSelection
    @EnvironmentObject private var settings: ReadingSettings
    @StateObject private var siteStore = BrowserSiteStore()
    
    @State private var searchText = ""
    @State private var selectedGroup: String = "全部"
    @State private var exploreSources: [BookSource] = []
    @State private var refreshTask: Task<Void, Never>?
    @State private var navigationPath = LFNavigationPath()
    @State private var loginSource: BookSource?
    @State private var editSource: BookSource?
    @State private var showAddSiteSheet = false
    @State private var activeBrowserSite: BrowserSite?
    @State private var showExploreSettings = false
    /// 首屏配置自动进入只执行一次（避免每次切回 tab 都跳）
    @State private var didAutoEnterLaunchSource = false

    private var showsSourceDiscovery: Bool {
        !exploreSources.isEmpty
    }

    private var filteredSites: [BrowserSite] {
        let keyword = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !keyword.isEmpty else { return siteStore.sites }
        return siteStore.sites.filter { site in
            site.name.lowercased().contains(keyword) || site.displayURL.lowercased().contains(keyword)
        }
    }

    private var filteredHomeItems: [BrowserHomeItem] {
        var items: [BrowserHomeItem] = []
        items.append(contentsOf: filteredSites.map(BrowserHomeItem.site))
        if showsSourceDiscovery {
            items.append(contentsOf: filteredSources.map(BrowserHomeItem.source))
        }
        return items
    }
    
    private static func splitGroups(_ raw: String?) -> [String] {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return ["未分组"]
        }
        let parts = raw
            .components(separatedBy: CharacterSet(charactersIn: ",，;；"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return parts.isEmpty ? ["未分组"] : parts
    }

    /// 所有可用分组（按逗号/分号拆分多分组，与上游 Legado 一致）
    private var allGroups: [String] {
        var groups = Set<String>()
        for source in exploreSources {
            for g in Self.splitGroups(source.bookSourceGroup) {
                groups.insert(g)
            }
        }
        return ["全部"] + groups.sorted()
    }
    
    /// 经过搜索和分组筛选后的源
    private var filteredSources: [BookSource] {
        var sources = exploreSources
        
        // 分组筛选
        if selectedGroup != "全部" {
            sources = sources.filter { Self.splitGroups($0.bookSourceGroup).contains(selectedGroup) }
        }
        
        // 搜索筛选
        if !searchText.isEmpty {
            let keyword = searchText.lowercased()
            sources = sources.filter { s in
                s.bookSourceName.lowercased().contains(keyword) ||
                    (s.bookSourceGroup?.lowercased().contains(keyword) ?? false) ||
                    s.bookSourceUrl.lowercased().contains(keyword)
            }
        }
        
        // 置顶排序：置顶源优先，保持原始顺序
        return sources.sorted { a, b in
            let aPinned = bookService.isExplorePinned(a)
            let bPinned = bookService.isExplorePinned(b)
            if aPinned != bPinned { return aPinned }
            return false
        }
    }
    
    var body: some View {
        LFNavigationStack(path: $navigationPath) {
            Group {
                exploreList
                    .searchable(text: $searchText, prompt: "搜索站点或配置")
                    .navigationTitle("浏览器")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .navigationBarLeading) {
                            exploreSettingsButton
                        }
                        ToolbarItemGroup(placement: .navigationBarTrailing) {
                            systemToolbarContent
                        }
                    }
            }
            .background { ColorMixedBackground(tabPage: .explore).ignoresSafeArea() }
            .lfToolbarBackground(.visible, for: .tabBar)
            .sheet(isPresented: $showAddSiteSheet) {
                AddBrowserSiteSheet { name, url in
                    siteStore.addSite(name: name, rawURL: url)
                }
            }
            .sheet(isPresented: $showExploreSettings) {
                ExploreSettingsSheet(
                    launchSourceCandidates: exploreSources.map {
                        ExploreSettingsSheet.LaunchSourceCandidate(url: $0.bookSourceUrl, name: $0.bookSourceName)
                    }
                )
                .environmentObject(settings)
            }
            .onAppear {
                scheduleLoadSources()
                autoEnterLaunchSourceIfNeeded()
            }
            .onReceive(NotificationCenter.default.publisher(for: .sourcesDidChange)) { _ in
                scheduleLoadSources()
            }
            .lfOnChange(of: sourceService.bookSources.count) {
                scheduleLoadSources()
                autoEnterLaunchSourceIfNeeded()
            }
            .lfNavigationDestination(for: String.self) { sourceId in
                if let source = sourceService.getSource(byId: sourceId) ?? sourceService.getSource(byUrl: sourceId) {
                    if settings.exploreUsesFeedLayout {
                        ExploreSourceFeedView(source: source)
                    } else {
                        ExploreSourceDetailView(source: source)
                    }
                } else {
                    LFContentUnavailableView("配置不存在", systemImage: "exclamationmark.triangle")
                }
            }
            .sourceLogin(source: $loginSource)
            .sheet(item: $editSource) { source in
                EditableSourceView(source: source, dismissOnSave: false)
                    .environmentObject(sourceService)
            }
        }
        .fullScreenCover(item: $activeBrowserSite) { site in
            BrowserPageView(
                site: site,
                onBookmark: { name, url in
                    siteStore.addSite(name: name, rawURL: url)
                },
                onClose: {
                    activeBrowserSite = nil
                }
            )
            .id(site.id)
        }
    }

    @ViewBuilder
    private var exploreList: some View {
        if settings.exploreHomeUsesGrid {
            exploreGrid
        } else {
            List {
                browserHomeSection
            }
            .listStyle(.plain)
            .lfScrollContentBackground(.hidden)
        }
    }

    private var exploreGrid: some View {
        ScrollView {
            if filteredHomeItems.isEmpty {
                LFContentUnavailableView(
                    siteStore.sites.isEmpty ? "暂无站点" : "未找到匹配内容",
                    systemImage: siteStore.sites.isEmpty ? "safari" : "magnifyingglass"
                )
                .padding(.top, 60)
            } else {
                LazyVGrid(columns: gridColumns, spacing: 12) {
                    ForEach(filteredHomeItems) { item in
                        gridCell(for: item)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
            }
        }
        .lfScrollContentBackground(.hidden)
    }

    private var gridColumns: [GridItem] {
        let count = min(max(settings.exploreHomeGridColumns, 2), 5)
        return Array(repeating: GridItem(.flexible(), spacing: 12), count: count)
    }

    @ViewBuilder
    private func gridCell(for item: BrowserHomeItem) -> some View {
        switch item {
        case .site(let site):
            BrowserSiteGridCell(site: site)
                .contentShape(Rectangle())
                .onTapGesture { openBrowserSite(site) }
                .accessibilityAddTraits(.isButton)
                .contextMenu {
                    Button(role: .destructive) {
                        siteStore.deleteSite(site)
                    } label: {
                        Label("删除", systemImage: "trash")
                    }
                }

        case .source(let source):
            LFNavigationLink(value: source.id) {
                ExploreSourceGridCell(source: source)
            }
            .buttonStyle(.plain)
            .contextMenu {
                Button {
                    bookService.toggleExplorePinned(source)
                } label: {
                    Label(
                        bookService.isExplorePinned(source) ? "取消置顶" : "置顶",
                        systemImage: bookService.isExplorePinned(source) ? "pin.slash" : "pin"
                    )
                }
                if source.searchUrl != nil && !source.searchUrl!.isEmpty {
                    Button {
                        tabSelection.pendingSingleSource = source
                        tabSelection.selectedTab = .search
                    } label: {
                        Label("搜索此配置", systemImage: "magnifyingglass")
                    }
                }
                Button {
                    editSource = source
                } label: {
                    Label("编辑配置", systemImage: "pencil")
                }
                if let loginUrl = source.loginUrl, !loginUrl.isEmpty {
                    Button {
                        loginSource = source
                    } label: {
                        Label("登录", systemImage: "person.crop.circle")
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var systemToolbarContent: some View {
        if showsSourceDiscovery && !exploreSources.isEmpty {
            groupSelectorMenu
        }
        homeLayoutToggleButton
        Button {
            showAddSiteSheet = true
        } label: {
            Image(systemName: "plus")
        }
        .accessibilityLabel("添加站点")
        .accessibilityIdentifier("explore.addSite")
    }

    /// 一级页面布局切换：列表 ↔ 网格
    private var homeLayoutToggleButton: some View {
        Button {
            withAnimation(.lfSpring(duration: 0.3)) {
                settings.exploreHomeUsesGrid.toggle()
            }
            settings.flushPendingSave()  // 立即落盘，避免随后退出 App 丢失
        } label: {
            Image(systemName: settings.exploreHomeUsesGrid ? "square.grid.2x2" : "list.bullet")
        }
        .accessibilityLabel(settings.exploreHomeUsesGrid ? "网格布局" : "列表布局")
    }

    /// 发现设置入口（左上齿轮）：布局切换 + 榜单排列方式 + 关键词自定义
    private var exploreSettingsButton: some View {
        Button {
            showExploreSettings = true
        } label: {
            Image(systemName: "gearshape")
        }
        .accessibilityLabel("书签设置")
    }

    private func openBrowserSite(_ site: BrowserSite) {
        if activeBrowserSite?.id == site.id {
            activeBrowserSite = nil
            DispatchQueue.main.async {
                activeBrowserSite = site
            }
        } else {
            activeBrowserSite = site
        }
    }

    @ViewBuilder
    private var browserHomeSection: some View {
        if filteredHomeItems.isEmpty {
            Section {
                LFContentUnavailableView(
                    siteStore.sites.isEmpty ? "暂无站点" : "未找到匹配内容",
                    systemImage: siteStore.sites.isEmpty ? "safari" : "magnifyingglass"
                )
            }
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
        } else {
            Section {
                ForEach(filteredHomeItems) { item in
                    switch item {
                    case .site(let site):
                        BrowserSiteRow(site: site)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            openBrowserSite(site)
                        }
                        .accessibilityIdentifier("explore.site.\(site.name)")
                        .accessibilityAddTraits(.isButton)
                        .contextMenu {
                            Button(role: .destructive) {
                                siteStore.deleteSite(site)
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                        }
                        .listRowInsets(EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 16))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)

                    case .source(let source):
                        ZStack {
                            LFNavigationLink(value: source.id) {
                                EmptyView()
                            }
                            .opacity(0)

                            ExploreSourceRow(source: source)
                        }
                        .contextMenu {
                            Button {
                                bookService.toggleExplorePinned(source)
                            } label: {
                                Label(
                                    bookService.isExplorePinned(source) ? "取消置顶" : "置顶",
                                    systemImage: bookService.isExplorePinned(source) ? "pin.slash" : "pin"
                                )
                            }
                            if source.searchUrl != nil && !source.searchUrl!.isEmpty {
                                Button {
                                    tabSelection.pendingSingleSource = source
                                    tabSelection.selectedTab = .search
                                } label: {
                                    Label("搜索此配置", systemImage: "magnifyingglass")
                                }
                            }
                            Button {
                                editSource = source
                            } label: {
                                Label("编辑配置", systemImage: "pencil")
                            }
                            if let loginUrl = source.loginUrl, !loginUrl.isEmpty {
                                Button {
                                    loginSource = source
                                } label: {
                                    Label("登录", systemImage: "person.crop.circle")
                                }
                            }
                        }
                        .listRowInsets(EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 16))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                    }
                }
            }
        }
    }
    
    // MARK: - 分组选择器（导航栏右上角）
    
    private var groupSelectorMenu: some View {
        Menu {
            ForEach(allGroups, id: \.self) { group in
                Button {
                    withAnimation(.lfSpring(duration: 0.3)) {
                        selectedGroup = group
                    }
                } label: {
                    HStack {
                        Text(group)
                        if selectedGroup == group {
                            Image(systemName: "checkmark")
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(selectedGroup)
                    .font(.themed(.subheadline))
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .semibold))
            }
        }
    }
    
    // MARK: - 加载配置
    
    private func scheduleLoadSources() {
        refreshTask?.cancel()
        refreshTask = Task { @MainActor in
            await Task.yield()
            guard !Task.isCancelled else { return }
            loadExploreSources()
        }
    }

    /// 首屏配置：本次会话首次进入书签页时，若设置了首屏配置则自动进入其发现页
    private func autoEnterLaunchSourceIfNeeded() {
        guard !didAutoEnterLaunchSource else { return }
        let url = settings.exploreLaunchSourceUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty else { return }
        // 配置尚未加载完成时等下一次触发（onAppear / 源数量变化）再尝试
        guard let source = sourceService.getSource(byUrl: url) ?? sourceService.getSource(byId: url),
              source.enabled == true else {
            // 源已被删除/禁用：清掉无效设置，避免反复尝试
            if !sourceService.bookSources.isEmpty {
                didAutoEnterLaunchSource = true
            }
            return
        }
        didAutoEnterLaunchSource = true
        guard navigationPath.isEmpty else { return }
        navigationPath.append(source.id)
    }

    private func loadExploreSources() {
        let newSources = sourceService.bookSources.filter { source in
            guard source.enabledExplore == true else {
                return false
            }
            // 对齐原版 Legado：启用发现 + 非空 exploreUrl + 有效发现/搜索列表规则（不在 Swift 猜测 exploreUrl 语法）
            guard let exploreUrl = source.exploreUrl,
                  !exploreUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return false
            }
            let hasExploreRule = source.ruleExplore?.bookList.map({ !$0.isEmpty }) ?? false
            let hasSearchRule = source.ruleSearch?.bookList.map({ !$0.isEmpty }) ?? false
            return hasExploreRule || hasSearchRule
        }

        // 仅在数据实际变化时更新，避免同帧重复状态写入
        let oldIds = exploreSources.map(\.id)
        let newIds = newSources.map(\.id)
        if oldIds != newIds {
            exploreSources = newSources
        }
    }
}

struct BrowserSiteRow: View {
    let site: BrowserSite

    private var iconText: String {
        String(site.name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(1)).uppercased()
    }

    var body: some View {
        HStack(spacing: 14) {
            ExploreHomeIcon(
                title: site.name,
                coverKey: "site_\(site.id.uuidString)",
                gradientColors: [Color.blue, Color.cyan],
                size: 46
            )

            VStack(alignment: .leading, spacing: 4) {
                Text(site.name)
                    .font(.themed(.body).weight(.semibold))
                    .appThemeText(.primary)
                    .lineLimit(1)

                Text(site.displayURL)
                    .font(.themed(.caption))
                    .appThemeText(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            Image(systemName: "chevron.right")
                .font(.themed(.caption).weight(.semibold))
                .appThemeText(.secondary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .glassListCardStyle()
    }
}

struct AddBrowserSiteSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var url = ""
    let onAdd: (String, String) -> Void

    private var canSave: Bool {
        BrowserSite.normalizedURL(from: url) != nil
    }

    var body: some View {
        LFNavigationStack {
            Form {
                Section {
                    TextField("名称", text: $name)
                        .accessibilityIdentifier("explore.site.name")
                    TextField("网址", text: $url)
                        .textInputAutocapitalization(.never)
                        .disableAutocorrection(true)
                        .keyboardType(.URL)
                        .accessibilityIdentifier("explore.site.url")
                }
            }
            .navigationTitle("添加站点")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        onAdd(name, url)
                        dismiss()
                    }
                    .accessibilityIdentifier("explore.site.save")
                    .disabled(!canSave)
                }
            }
        }
    }
}

// MARK: - 配置卡片（液态玻璃胶囊）

struct ExploreSourceRow: View {
    let source: BookSource
    @EnvironmentObject private var bookService: BookService
    
    /// 根据配置名称生成稳定的色相
    private var iconHue: Double {
        let hash = abs(source.bookSourceName.hashValue)
        return Double(hash % 360) / 360.0
    }
    
    var body: some View {
        HStack(spacing: 14) {
            // 配置图标（默认封面或渐变首字母）
            ExploreHomeIcon(
                title: source.bookSourceName,
                coverKey: "source_\(source.bookSourceUrl)",
                gradientColors: [
                    Color(hue: iconHue, saturation: 0.6, brightness: 0.85),
                    Color(hue: iconHue + 0.08, saturation: 0.5, brightness: 0.95)
                ],
                size: 46
            )
            
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(source.bookSourceName)
                        .font(.themed(.body).weight(.semibold))
                        .appThemeText(.primary)
                        .lineLimit(1)
                    
                    if bookService.isExplorePinned(source) {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 10))
                            .foregroundColor(.orange)
                    }
                }
                
                HStack(spacing: 8) {
                    if let group = source.bookSourceGroup, !group.isEmpty {
                        Label(group, systemImage: "folder")
                            .font(.themed(.caption))
                            .appThemeText(.secondary)
                    }
                    
                    Text(simplifiedUrl(source.bookSourceUrl))
                        .font(.themed(.caption))
                        .appThemeText(.tertiary)
                        .lineLimit(1)
                }
            }
            
            Spacer()
            
            Image(systemName: "chevron.right")
                .font(.themed(.caption).weight(.semibold))
                .appThemeText(.secondary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .glassListCardStyle()
        .accessibilityIdentifier("explore.source.\(source.bookSourceName)")
    }
    
    private func simplifiedUrl(_ url: String) -> String {
        var s = url
        if s.hasPrefix("https://") { s = String(s.dropFirst(8)) }
        else if s.hasPrefix("http://") { s = String(s.dropFirst(7)) }
        if s.hasSuffix("/") { s = String(s.dropLast()) }
        return s
    }
}

// MARK: - 网格卡片

/// 书签页站点/配置图标：开启「标签页默认封面」且有默认封面时用随机默认封面图，否则用渐变首字母
struct ExploreHomeIcon: View {
    @ObservedObject private var observedReadingSettings = ReadingSettings.shared

    let title: String
    /// 稳定 key（用于挑选稳定的默认封面编号），如站点 id 或配置 url
    let coverKey: String
    /// 渐变色（站点用蓝青，配置用按名称生成的色相）
    let gradientColors: [Color]
    var size: CGFloat = 46
    /// 自适应：宽度填满容器并保持正方形（网格用，避免固定宽度在多列时撑破列宽导致重叠）。
    /// size 此时作为最大宽度上限。
    var adaptive: Bool = false

    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var themeManager = AppThemeManager.shared

    private var iconText: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "源" : String(trimmed.prefix(1)).uppercased()
    }

    private var defaultCover: UIImage? {
        guard ReadingSettings.shared.exploreHomeUsesDefaultCover else { return nil }
        let variant = themeManager.stableDefaultCoverVariant(for: coverKey, colorScheme: colorScheme)
        return themeManager.defaultCoverImage(colorScheme: colorScheme, variantIndex: variant)
    }

    var body: some View {
        Group {
            if let cover = defaultCover {
                Image(uiImage: cover)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .modifier(ExploreHomeIconSizing(size: size, adaptive: adaptive))
                    // 默认封面的圆角跟随「默认封面」设置
                    .clipShape(RoundedRectangle(cornerRadius: themeManager.coverCornerRadius(), style: .continuous))
            } else {
                Text(iconText)
                    .font(.system(size: size * 0.42, weight: .bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.4)
                    .foregroundStyle(.white)
                    .modifier(ExploreHomeIconSizing(size: size, adaptive: adaptive))
                    .background(
                        LinearGradient(colors: gradientColors, startPoint: .topLeading, endPoint: .bottomTrailing),
                        in: RoundedRectangle(cornerRadius: themeManager.coverCornerRadius(), style: .continuous)
                    )
            }
        }
    }
}

/// 图标尺寸：固定模式用 size×size；自适应模式填满容器宽度并保持正方形（上限 size）
private struct ExploreHomeIconSizing: ViewModifier {
    let size: CGFloat
    let adaptive: Bool

    func body(content: Content) -> some View {
        if adaptive {
            content
                .frame(maxWidth: size)
                .aspectRatio(1, contentMode: .fit)
        } else {
            content
                .frame(width: size, height: size)
        }
    }
}

struct BrowserSiteGridCell: View {
    let site: BrowserSite

    private var iconText: String {
        String(site.name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(1)).uppercased()
    }

    var body: some View {
        VStack(spacing: 8) {
            ExploreHomeIcon(
                title: site.name,
                coverKey: "site_\(site.id.uuidString)",
                gradientColors: [Color.blue, Color.cyan],
                size: 72,
                adaptive: true
            )

            Text(site.name)
                .font(.themed(.caption).weight(.medium))
                .appThemeText(.primary)
                .multilineTextAlignment(.center)
                .lineLimit(1)

            // 与配置卡的分组行对齐，保证混排等高
            Text(site.displayURL)
                .font(.themed(.caption2))
                .appThemeText(.tertiary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14)
        .padding(.horizontal, 6)
        .glassListCardStyle()
    }
}

struct ExploreSourceGridCell: View {
    let source: BookSource
    @EnvironmentObject private var bookService: BookService

    private var iconHue: Double {
        let hash = abs(source.bookSourceName.hashValue)
        return Double(hash % 360) / 360.0
    }

    var body: some View {
        VStack(spacing: 8) {
            ZStack(alignment: .topTrailing) {
                ExploreHomeIcon(
                    title: source.bookSourceName,
                    coverKey: "source_\(source.bookSourceUrl)",
                    gradientColors: [
                        Color(hue: iconHue, saturation: 0.6, brightness: 0.85),
                        Color(hue: iconHue + 0.08, saturation: 0.5, brightness: 0.95)
                    ],
                    size: 72,
                    adaptive: true
                )

                if bookService.isExplorePinned(source) {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 9))
                        .foregroundColor(.orange)
                        .padding(3)
                        .background(.background, in: Circle())
                        .offset(x: 5, y: -5)
                }
            }

            Text(source.bookSourceName)
                .font(.themed(.caption).weight(.medium))
                .appThemeText(.primary)
                .multilineTextAlignment(.center)
                .lineLimit(1)

            // 分组行始终占位，保证有无分组的卡片等高
            Text((source.bookSourceGroup?.isEmpty == false) ? source.bookSourceGroup! : " ")
                .font(.themed(.caption2))
                .appThemeText(.tertiary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14)
        .padding(.horizontal, 6)
        .glassListCardStyle()
    }
}

#Preview {
    ExploreView()
        .environmentObject(SourceService.shared)
    .environmentObject(BookService.shared)
    .environmentObject(TabSelection())
}

// MARK: - Liquid Glass 辅助修饰器

extension View {
    /// 分组面板液态玻璃背景
    @ViewBuilder
    func glassGroupBackground() -> some View {
        if AppThemeManager.shared.disableGlassEffect {
            self
        } else if AppThemeManager.shared.enableFrostedGlass {
            self
                .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(.ultraThinMaterial).opacity(AppThemeManager.shared.frostedGlassOpacity))
        } else {
            self.lfGlassEffect(in: .rect(cornerRadius: 16))
        }
    }
    
    /// 分组胶囊样式：iOS 26 所有胶囊都用 glassEffect
    @ViewBuilder
    func glassChipStyle(
        isSelected: Bool,
        usesAccentText: Bool = false,
        textColor: Color? = nil
    ) -> some View {
        if AppThemeManager.shared.disableGlassEffect {
            self
                .background(
                    isSelected ? Color.accentColor : Color(.tertiarySystemFill)
                )
                .glassChipTextStyle(
                    isSelected: isSelected,
                    usesAccentText: usesAccentText,
                    textColor: textColor
                )
                .clipShape(Capsule())
        } else {
            self
                .glassChipTextStyle(
                    isSelected: isSelected,
                    usesAccentText: usesAccentText,
                    textColor: textColor
                )
                .background {
                    if isSelected {
                        Capsule().fill(Color.accentColor)
                    }
                }
                .clipShape(Capsule())
                .lfGlassEffect(interactive: false, tint: isSelected ? Color.accentColor : nil, in: .capsule)
        }
    }

    @ViewBuilder
    private func glassChipTextStyle(
        isSelected: Bool,
        usesAccentText: Bool,
        textColor: Color?
    ) -> some View {
        if isSelected {
            appThemeTextOrWhite(.primary, inverted: true)
        } else if let textColor {
            foregroundStyle(textColor)
        } else if usesAccentText {
            appThemeAccent()
        } else {
            appThemeText(.primary)
        }
    }
    
    /// 分类胶囊样式（详情页分类选择器）
    @ViewBuilder
    func glassCategoryChipStyle(isSelected: Bool) -> some View {
        if AppThemeManager.shared.disableGlassEffect {
            self
                .background(
                    isSelected ? Color.accentColor : Color(.systemGray5)
                )
                .appThemeTextOrWhite(.primary, inverted: isSelected)
                .clipShape(Capsule())
        } else {
            self
                .appThemeTextOrWhite(.primary, inverted: isSelected)
                .background {
                    if isSelected {
                        Capsule().fill(Color.accentColor)
                    }
                }
                .clipShape(Capsule())
                .lfGlassEffect(interactive: false, tint: isSelected ? Color.accentColor : nil, in: .capsule)
        }
    }
    
    /// 书籍卡片液态玻璃背景
    @ViewBuilder
    func glassCardBackground() -> some View {
        if AppThemeManager.shared.disableGlassEffect {
            self
        } else if AppThemeManager.shared.enableFrostedGlass {
            self
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.ultraThinMaterial).opacity(AppThemeManager.shared.frostedGlassOpacity))
        } else {
            self.lfGlassEffect(interactive: false, in: .rect(cornerRadius: 12))
        }
    }
    
    /// 筛选器胶囊背景
    @ViewBuilder
    func glassFilterStyle() -> some View {
        if AppThemeManager.shared.disableGlassEffect {
            self
        } else if AppThemeManager.shared.enableFrostedGlass {
            self
                .background(Capsule().fill(.ultraThinMaterial).opacity(AppThemeManager.shared.frostedGlassOpacity))
        } else {
            self.lfGlassEffect(interactive: false, in: .capsule)
        }
    }
    
    /// 配置图标样式
    @ViewBuilder
    func glassSourceIconStyle() -> some View {
        if AppThemeManager.shared.disableGlassEffect {
            self
        } else if AppThemeManager.shared.enableFrostedGlass {
            self
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.ultraThinMaterial).opacity(AppThemeManager.shared.frostedGlassOpacity))
        } else {
            self.lfGlassEffect(interactive: false, in: .rect(cornerRadius: 10))
        }
    }
    
    /// 配置卡片胶囊样式（大胶囊，液态玻璃底材质）
    @ViewBuilder
    func glassSourceCardStyle() -> some View {
        if AppThemeManager.shared.disableGlassEffect {
            self
        } else if AppThemeManager.shared.enableFrostedGlass {
            self
                .background(Capsule().fill(.ultraThinMaterial).opacity(AppThemeManager.shared.frostedGlassOpacity))
        } else {
            self.lfGlassEffect(in: .capsule)
        }
    }
    
    /// 书籍卡片样式（圆角矩形，液态玻璃底材质）
    @ViewBuilder
    func glassBookCardStyle() -> some View {
        modifier(AppThemeContentCardStyleModifier(defaultCornerRadius: AppThemeCardBackground.defaultCornerRadius, fallbackStyle: .book))
    }
}
