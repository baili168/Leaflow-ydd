import SwiftUI
import UniformTypeIdentifiers

// MARK: - 配置管理视图
struct SourceManageView: View {
    @EnvironmentObject private var sourceService: SourceService
    
    @State private var searchText = ""
    @State private var selectedSources: Set<String> = []
    @State private var isSelecting = false
    
    @State private var sortOption: SourceSortOption = .name
    @State private var filterOption: SourceFilterOption = .all
    @State private var sortAscending = true
    @State private var showGrouped = true
    
    @State private var collapsedGroups: Set<String> = []
    
    // 缓存的配置列表（避免计算属性反复计算）
    @State private var cachedSources: [BookSource] = []
    @State private var cachedGroups: [SourceGroup] = []
    
    // 缓存统计信息（避免每次 body 求值都遍历 601 个配置）
    @State private var totalSourceCount = 0
    @State private var enabledSourceCount = 0
    
    // 首次加载状态
    @State private var isInitialLoading = true
    
    // Sheet（统一管理，避免多 sheet 冲突）
    @State private var activeSheet: SourceManageSheet?
    @State private var showFileImporter = false
    
    // 全局提示
    @EnvironmentObject private var presenter: AppErrorPresenter

    // 配置导入状态（用于避免重复导入并展示过程提示）
    @State private var isImportingSources = false
    
    // 用于触发刷新的版本号
    @State private var dataVersion = 0
    
    // 防抖定时器（避免同一帧多次 rebuildCache）
    @State private var rebuildDebounceTask: Task<Void, Never>?
    @State private var contextMenuActionTask: Task<Void, Never>?
    
    // 单个/指定配置导出（非空时优先使用）
    @State private var sourcesToExport: [BookSource]? = nil
    
    // 分组重命名状态
    @State private var showRenameAlert = false
    @State private var renameGroupOldName = ""
    @State private var renameGroupNewName = ""
    
    /// 延迟执行上下文菜单动作（可取消，避免视图销毁后触发迟到弹窗）
    private func scheduleContextMenuAction(
        delayNanoseconds: UInt64 = 550_000_000,
        _ action: @escaping @MainActor () -> Void
    ) {
        contextMenuActionTask?.cancel()
        contextMenuActionTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: delayNanoseconds)
            guard !Task.isCancelled else { return }
            action()
        }
    }

    /// 延迟重建缓存（防抖），避免 context menu dismiss 动画期间更新视图导致
    /// UIContextMenuInteraction updateVisibleMenuWithBlock 警告
    private func scheduleRebuildCache(delay: UInt64 = 100_000_000) {
        rebuildDebounceTask?.cancel()
        rebuildDebounceTask = Task {
            try? await Task.sleep(nanoseconds: delay) // 默认 0.1 秒
            guard !Task.isCancelled else { return }
            await rebuildCacheAsync()
        }
    }
    
    /// 异步重建缓存（过滤和排序在后台线程执行，不阻塞 UI）
    private func rebuildCacheAsync() async {
        let allSources = sourceService.bookSources
        let search = searchText
        let filter = filterOption
        let sort = sortOption
        let ascending = sortAscending
        
        // 将排序、过滤和统计全部移到原生 `@concurrent` 后台执行
        let result = await Self.computeFilteredSourcesConcurrent(
            allSources: allSources,
            search: search,
            filter: filter,
            sort: sort,
            ascending: ascending
        )

        cachedSources = result.sources
        cachedGroups = result.groups
        totalSourceCount = result.total
        enabledSourceCount = result.enabled
        isInitialLoading = false
    }

    @concurrent
    private nonisolated static func computeFilteredSourcesConcurrent(
        allSources: [BookSource],
        search: String,
        filter: SourceFilterOption,
        sort: SourceSortOption,
        ascending: Bool
    ) async -> (sources: [BookSource], groups: [SourceGroup], total: Int, enabled: Int) {
        let total = allSources.count
        let enabled = allSources.reduce(0) { $0 + ($1.enabled == true ? 1 : 0) }
        var sources = allSources

        if !search.isEmpty {
            let searchLower = search.lowercased()
            sources = sources.filter {
                $0.bookSourceName.lowercased().contains(searchLower) ||
                ($0.bookSourceGroup?.lowercased().contains(searchLower) ?? false)
            }
        }

        switch filter {
        case .all: break
        case .enabled: sources = sources.filter { $0.enabled == true }
        case .disabled: sources = sources.filter { $0.enabled != true }
        case .invalid:
            sources = sources.filter { src in
                guard let group = src.bookSourceGroup, !group.isEmpty else { return false }
                return group.contains("失效")
                    || group.contains("校验超时")
                    || group.contains("搜索链接规则为空")
                    || group.contains("发现规则为空")
            }
        }

        sources.sort { s1, s2 in
            let result: Bool
            switch sort {
            case .name:
                result = s1.bookSourceName.localizedCompare(s2.bookSourceName) == .orderedAscending
            case .group:
                let g1 = s1.bookSourceGroup ?? "未分组"
                let g2 = s2.bookSourceGroup ?? "未分组"
                result = g1.localizedCompare(g2) == .orderedAscending
            case .enabled:
                result = (s1.enabled == true) && (s2.enabled != true)
            case .respondTime:
                let t1 = (s1.respondTime ?? 0) > 0 ? s1.respondTime! : Int64.max
                let t2 = (s2.respondTime ?? 0) > 0 ? s2.respondTime! : Int64.max
                if t1 != t2 {
                    result = t1 < t2
                } else {
                    result = s1.bookSourceName.localizedCompare(s2.bookSourceName) == .orderedAscending
                }
            }
            return ascending ? result : !result
        }

        let grouped = Dictionary(grouping: sources) { $0.bookSourceGroup ?? "未分组" }
        let sortedGroups = grouped.keys.sorted().map {
            SourceGroup(id: $0, name: $0, sources: grouped[$0] ?? [])
        }
        return (sources, sortedGroups, total, enabled)
    }
    
    var body: some View {
        sourceManageContent
            .sourceManageChrome(
                searchText: $searchText,
                isSelecting: isSelecting,
                refresh: {
                    refreshSources()
                },
                toolbarContent: { toolbarContent },
                selectionToolbar: { selectionToolbar }
            )
            .sourceManagePresentations(
                activeSheet: $activeSheet,
                showFileImporter: $showFileImporter,
                showRenameAlert: $showRenameAlert,
                renameGroupNewName: $renameGroupNewName,
                renameGroupOldName: renameGroupOldName,
                handleFileImport: handleFileImport,
                confirmRenameGroup: confirmRenameGroup,
                sheetContent: sourceManageSheetContent
            )
            .sourceManageLifecycle(
                searchText: searchText,
                filterOption: filterOption,
                sortOption: sortOption,
                sortAscending: sortAscending,
                dataVersion: $dataVersion,
                scheduleRebuildCache: { scheduleRebuildCache() }
            )
            .task {
                await loadSourcesForCurrentMode()
            }
            .onDisappear {
                rebuildDebounceTask?.cancel()
                rebuildDebounceTask = nil
                contextMenuActionTask?.cancel()
                contextMenuActionTask = nil
            }
    }

    @ViewBuilder
    private var sourceManageContent: some View {
        Group {
            List {
                Group {
                    // 快捷操作栏
                    quickActionBar
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets())

                    // 配置列表
                    sourceListContent
                }
                .glassListMultiRowSection()
            }
        }
    }

    @ViewBuilder
    private func sourceManageSheetContent(_ sheet: SourceManageSheet) -> some View {
        switch sheet {
        case .importSource:
            ImportSourceView { dataVersion += 1 }
        case .exportSource:
            ExportSourceView(sources: sourcesToExport ?? getSourcesForExport())
        case .urlImport:
            URLImportView { dataVersion += 1 }
                .lfPresentationDetents([.medium])
        case .batchTest:
            SourceCheckView(sources: getSourcesForBatchTest())
        case .viewDetail(let source):
            let latest = sourceService.getSource(byId: source.id) ?? source
            SourceDetailView(source: latest, onSourceUpdated: {
                dataVersion += 1
                Task { await rebuildCacheAsync() }
            })
        case .login(let source):
            let latest = sourceService.getSource(byId: source.id) ?? source
            SourceLoginView(source: latest)
        case .sourceTest(let source):
            let latest = sourceService.getSource(byId: source.id) ?? source
            SourceDebugView(source: latest)
        case .editSource(let source):
            let latest = sourceService.getSource(byId: source.id) ?? source
            EditableSourceView(source: latest, onSaved: {
                dataVersion += 1
                Task { await rebuildCacheAsync() }
            })
        case .createSource:
            SourceEditView(mode: .create, onSaved: {
                dataVersion += 1
                Task { await rebuildCacheAsync() }
            })
        case .groupPicker(let urls, let currentGroup):
            SourceGroupPickerSheet(
                existingGroups: sourceService.getAllGroupNames(),
                onSelect: { group in
                    let count = sourceService.batchUpdateSourceGroup(urls: urls, group: group)
                    guard count > 0 else { return }
                    dataVersion += 1
                    if let g = group {
                        presenter.success("已将 \(count) 个配置移动到「\(g)」")
                    } else {
                        presenter.success("已将 \(count) 个配置移除分组")
                    }
                },
                currentGroup: currentGroup
            )
        case .groupMerge(let groupName):
            SourceGroupMergeSheet(
                currentGroup: groupName,
                allGroups: sourceService.getAllGroupNames() + ["未分组"],
                onMerge: { target in
                    let count = sourceService.mergeGroups(sourceGroups: [groupName], into: target)
                    guard count > 0 else { return }
                    dataVersion += 1
                    presenter.success("已将 \(count) 个配置合并到「\(target)」")
                }
            )
        }
    }

    private func loadSourcesForCurrentMode() async {
        await sourceService.fetchBookSources()
        await rebuildCacheAsync()
    }
    
    /// 下拉刷新配置列表
    private func refreshSources() {
        isInitialLoading = true
        Task {
            await sourceService.fetchBookSources(forceRefresh: true)
            await rebuildCacheAsync()
        }
    }
    
    // MARK: - 快捷操作栏
    
    private var quickActionBar: some View {
        HStack(spacing: 12) {
            // 统计信息（使用缓存值，不再每次 body 求值都遍历全量数据）
            HStack(spacing: 4) {
                Image(systemName: "book.closed.fill")
                    .foregroundColor(.blue)
                Text("\(totalSourceCount)")
                    .lfFontWeight(.medium)
            }
            .font(.themed(.caption))
            
            HStack(spacing: 4) {
                Circle()
                    .fill(Color.green)
                    .frame(width: 6, height: 6)
                Text("\(enabledSourceCount)")
            }
            .font(.themed(.caption))
            .appThemeText(.secondary)
            
            Divider()
                .frame(height: 16)
            
            // 筛选
            Menu {
                ForEach(SourceFilterOption.allCases, id: \.self) { option in
                    Button {
                        filterOption = option
                    } label: {
                        if filterOption == option {
                            Label(option.rawValue, systemImage: "checkmark")
                        } else {
                            Text(option.rawValue)
                        }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(filterOption.rawValue)
                    Image(systemName: "chevron.down")
                        .font(.caption2)
                }
                .font(.themed(.caption))
                .foregroundColor(filterOption != .all ? .accentColor : .secondary)
            }
            
            // 排序
            Menu {
                ForEach(SourceSortOption.allCases, id: \.self) { option in
                    Button {
                        if sortOption == option {
                            sortAscending.toggle()
                        } else {
                            sortOption = option
                            sortAscending = true
                        }
                    } label: {
                        HStack {
                            Text(option.rawValue)
                            if sortOption == option {
                                Image(systemName: sortAscending ? "chevron.up" : "chevron.down")
                            }
                        }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(sortOption.rawValue)
                    Image(systemName: sortAscending ? "chevron.up" : "chevron.down")
                        .font(.caption2)
                }
                .font(.themed(.caption))
                .appThemeText(.secondary)
            }
            
            Spacer()
            
            // 分组/列表切换
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    showGrouped.toggle()
                }
            } label: {
                Image(systemName: showGrouped ? "folder.fill" : "list.bullet")
                    .font(.caption)
                    .appThemeText(.secondary)
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
    }
    
    // MARK: - 配置列表内容（List 行）
    @ViewBuilder
    private var sourceListContent: some View {
        if isInitialLoading {
            VStack {
                Spacer()
                ProgressView("加载配置...")
                Spacer()
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 80)
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
        } else if cachedSources.isEmpty {
            LFContentUnavailableView {
                Label("没有配置", systemImage: "book.closed")
            } description: {
                Text(searchText.isEmpty ? "点击右上角 + 导入配置文件" : "没有找到匹配的配置")
            }
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
        } else {
            if showGrouped {
                ForEach(cachedGroups) { group in
                    listGroupSection(group)
                }
            } else {
                ForEach(cachedSources) { source in
                    sourceRow(source)
                }
            }
        }
    }
    
    // MARK: - 配置行（用于 List）
    @ViewBuilder
    private func sourceRow(_ source: BookSource) -> some View {
        LazySourceRow(
            source: source,
            isSelecting: isSelecting,
            isSelected: selectedSources.contains(source.id),
            onToggle: { toggleSourceEnabled(source, enable: $0) },
            onSelect: { toggleSelection(source.id) },
            onEnterSelectMode: { enterSelectMode(source.id) },
            onViewDetail: {
                scheduleContextMenuAction {
                    let latest = sourceService.getSource(byId: source.id) ?? source
                    activeSheet = .viewDetail(latest)
                }
            },
            onTest: {
                scheduleContextMenuAction {
                    let latest = sourceService.getSource(byId: source.id) ?? source
                    activeSheet = .sourceTest(latest)
                }
            },
            onEdit: {
                scheduleContextMenuAction {
                    let latest = sourceService.getSource(byId: source.id) ?? source
                    activeSheet = .editSource(latest)
                }
            },
            onCopy: { copySource(source) },
            onDelete: { deleteSource(source) },
            onLogin: source.loginUrl != nil && !(source.loginUrl?.isEmpty ?? true) ? {
                scheduleContextMenuAction {
                    let latest = sourceService.getSource(byId: source.id) ?? source
                    activeSheet = .login(latest)
                }
            } : nil,
            onMoveToGroup: {
                scheduleContextMenuAction {
                    activeSheet = .groupPicker(
                        sourceUrls: [source.id],
                        currentGroup: source.bookSourceGroup
                    )
                }
            },
            onExport: {
                scheduleContextMenuAction {
                    let latest = sourceService.getSource(byId: source.id) ?? source
                    ExportSourceView.shareSourcesDirectly([latest])
                }
            }
        )
        .listRowInsets(EdgeInsets())
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
    }
    
    // MARK: - 分组区块（用于 List Section）
    @ViewBuilder
    private func listGroupSection(_ group: SourceGroup) -> some View {
        Section {
            if !collapsedGroups.contains(group.name) {
                ForEach(group.sources) { source in
                    sourceRow(source)
                }
            }
        } header: {
            groupHeader(group)
        }
    }
    
    // MARK: - 分组头
    private func groupHeader(_ group: SourceGroup) -> some View {
        HStack(spacing: 8) {
            // 左侧可点击区域（折叠/展开），与右侧 Menu 分离避免手势冲突
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    toggleGroup(group.name)
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: collapsedGroups.contains(group.name) ? "chevron.right" : "chevron.down")
                        .font(.caption.weight(.semibold))
                        .appThemeText(.secondary)
                        .frame(width: 16)
                    
                    Text(group.name)
                        .font(.themed(.subheadline).weight(.medium))
                        .appThemeText(.primary)
                    
                    Text("\(group.sources.count)")
                        .font(.themed(.caption))
                        .appThemeText(.secondary)
                    
                    Spacer()
                    
                    // 启用/禁用数量
                    HStack(spacing: 8) {
                        if group.enabledCount > 0 {
                            HStack(spacing: 2) {
                                Circle().fill(Color.green).frame(width: 6, height: 6)
                                Text("\(group.enabledCount)")
                            }
                            .font(.themed(.caption))
                            .foregroundColor(.green)
                        }
                        if group.disabledCount > 0 {
                            HStack(spacing: 2) {
                                Circle().fill(Color.gray).frame(width: 6, height: 6)
                                Text("\(group.disabledCount)")
                            }
                            .font(.themed(.caption))
                            .foregroundColor(.gray)
                        }
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            
            // 分组操作菜单
            Menu {
                Button {
                    renameGroupOldName = group.name
                    renameGroupNewName = group.name == "未分组" ? "" : group.name
                    showRenameAlert = true
                } label: {
                    Label("重命名分组", systemImage: "pencil")
                }
                
                Button {
                    scheduleContextMenuAction(delayNanoseconds: 100_000_000) {
                        activeSheet = .groupMerge(groupName: group.name)
                    }
                } label: {
                    Label("合并到其他分组", systemImage: "arrow.triangle.merge")
                }
                
                Divider()
                
                Button {
                    enableGroupSources(group)
                } label: {
                    Label("启用全部", systemImage: "play.circle")
                }
                
                Button {
                    disableGroupSources(group)
                } label: {
                    Label("禁用全部", systemImage: "pause.circle")
                }
                
                Divider()
                
                Button {
                    selectGroupSources(group)
                } label: {
                    Label("选择该分组", systemImage: "checkmark.circle")
                }
                
                Button {
                    sourcesToExport = group.sources
                    activeSheet = .exportSource
                } label: {
                    Label("导出该分组", systemImage: "square.and.arrow.up")
                }
                
                Divider()
                
                Button(role: .destructive) {
                    deleteGroupSources(group)
                } label: {
                    Label("删除该分组", systemImage: "trash")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.caption)
                    .appThemeText(.secondary)
                    .padding(.leading, 8)
            }
        }
        .padding(.vertical, 4)
    }
    
    // MARK: - 工具栏
    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .navigationBarLeading) {
            if isSelecting {
                Button("取消") {
                    withAnimation {
                        isSelecting = false
                        selectedSources.removeAll()
                    }
                }
            } else {
                Button {
                    withAnimation {
                        isSelecting = true
                    }
                } label: {
                    Image(systemName: "checkmark.circle")
                }
            }
        }
        
        ToolbarItemGroup(placement: .navigationBarTrailing) {
            if isSelecting {
                // 选择模式：显示选中数量
                Text("\(selectedSources.count)项")
                    .font(.themed(.subheadline))
                    .appThemeText(.secondary)
            } else {
                // 正常模式
                Menu {
                    Section("新建配置") {
                        Button {
                            scheduleContextMenuAction(delayNanoseconds: 350_000_000) {
                                activeSheet = .createSource
                            }
                        } label: {
                            Label("新建配置", systemImage: "plus")
                        }
                    }
                    
                    Section("导入配置文件") {
                        Button {
                            scheduleContextMenuAction(delayNanoseconds: 350_000_000) {
                                activeSheet = .importSource
                            }
                        } label: {
                            Label("文本导入", systemImage: "doc.text")
                        }
                        .accessibilityIdentifier("sources.import.text")

                        Button {
                            scheduleContextMenuAction(delayNanoseconds: 350_000_000) {
                                showFileImporter = true
                            }
                        } label: {
                            Label("本地文件导入", systemImage: "folder")
                        }
                        
                        Button {
                            scheduleContextMenuAction(delayNanoseconds: 350_000_000) {
                                activeSheet = .urlImport
                            }
                        } label: {
                            Label("URL 导入", systemImage: "link")
                        }
                        .accessibilityIdentifier("sources.import.url")
                        
                        Button {
                            importFromClipboard()
                        } label: {
                            Label("剪贴板导入", systemImage: "doc.on.clipboard")
                        }
                    }
                    
                    Section("导出") {
                        Button {
                            scheduleContextMenuAction(delayNanoseconds: 350_000_000) {
                                sourcesToExport = Array(sourceService.bookSources)
                                activeSheet = .exportSource
                            }
                        } label: {
                            Label("导出配置文件", systemImage: "square.and.arrow.up")
                        }
                    }
                    
                    Section("更多") {
                        Button {
                            scheduleContextMenuAction(delayNanoseconds: 350_000_000) {
                                activeSheet = .batchTest
                            }
                        } label: {
                            Label("批量测试", systemImage: "testtube.2")
                        }
                    }
                    
                    Section("批量操作") {
                        Button {
                            enableAllSources()
                        } label: {
                            Label("启用全部", systemImage: "play.circle")
                        }
                        
                        Button {
                            disableAllSources()
                        } label: {
                            Label("禁用全部", systemImage: "pause.circle")
                        }
                        
                        Divider()
                        
                        Button(role: .destructive) {
                            deleteDisabledSources()
                        } label: {
                            Label("删除已禁用", systemImage: "trash")
                        }
                    }
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityIdentifier("sources.addMenu")
            }
        }
    }
    
    // MARK: - 选择模式工具栏
    private var selectionToolbar: some View {
        HStack(spacing: 0) {
            SelectionToolbarButton(
                icon: "checkmark.circle",
                title: selectedSources.count == cachedSources.count ? "取消全选" : "全选",
                color: .accentColor
            ) {
                selectAll()
            }
            
            SelectionToolbarButton(icon: "play.circle.fill", title: "启用", color: .green) {
                enableSelected()
            }
            .disabled(selectedSources.isEmpty)
            
            SelectionToolbarButton(icon: "pause.circle.fill", title: "禁用", color: .orange) {
                disableSelected()
            }
            .disabled(selectedSources.isEmpty)
            
            SelectionToolbarButton(icon: "folder.badge.gearshape", title: "分组", color: .blue) {
                moveSelectedToGroup()
            }
            .disabled(selectedSources.isEmpty)
            
            SelectionToolbarButton(icon: "testtube.2", title: "测试", color: .purple) {
                activeSheet = .batchTest
            }
            .disabled(selectedSources.isEmpty)
            
            SelectionToolbarButton(icon: "square.and.arrow.up", title: "导出", color: .teal) {
                sourcesToExport = getSourcesForExport()
                activeSheet = .exportSource
            }
            .disabled(selectedSources.isEmpty)
            
            SelectionToolbarButton(icon: "trash.fill", title: "删除", color: .red) {
                deleteSelected()
            }
            .disabled(selectedSources.isEmpty)
        }
        .padding(.vertical, 8)
        .background(AppThemeSurface.fill())
    }
    
    // MARK: - 数据处理
    // MARK: - 操作方法
    private func toggleSelection(_ id: String) {
        if selectedSources.contains(id) {
            selectedSources.remove(id)
        } else {
            selectedSources.insert(id)
        }
    }
    
    private func enterSelectMode(_ id: String) {
        if !isSelecting {
            withAnimation {
                isSelecting = true
                selectedSources.insert(id)
            }
            let generator = UIImpactFeedbackGenerator(style: .medium)
            generator.impactOccurred()
        }
    }
    
    private func selectAll() {
        let allIds = Set(cachedSources.map { $0.id })
        if selectedSources == allIds {
            selectedSources.removeAll()
        } else {
            selectedSources = allIds
        }
    }
    
    private func toggleGroup(_ name: String) {
        if collapsedGroups.contains(name) {
            collapsedGroups.remove(name)
        } else {
            collapsedGroups.insert(name)
        }
    }
    
    private func selectGroupSources(_ group: SourceGroup) {
        isSelecting = true
        group.sources.forEach { selectedSources.insert($0.id) }
    }
    
    private func enableGroupSources(_ group: SourceGroup) {
        let urls = Set(group.sources.map { $0.id })
        let count = sourceService.batchToggleSources(urls: urls, enable: true)
        guard count > 0 else { return }
        dataVersion += 1
        presenter.success("已启用 \(count) 个配置")
    }
    
    private func disableGroupSources(_ group: SourceGroup) {
        let urls = Set(group.sources.map { $0.id })
        let count = sourceService.batchToggleSources(urls: urls, enable: false)
        guard count > 0 else { return }
        dataVersion += 1
        presenter.success("已禁用 \(count) 个配置")
    }
    
    private func deleteGroupSources(_ group: SourceGroup) {
        let urls = Set(group.sources.map { $0.id })
        Task {
            let count = await sourceService.batchDeleteSources(urls: urls)
            guard count > 0 else { return }
            dataVersion += 1
            presenter.success("已删除 \(count) 个配置")
        }
    }
    
    private func toggleSourceEnabled(_ source: BookSource) {
        let newState = source.enabled != true
        if sourceService.toggleBookSource(url: source.id, enable: newState) {
            // 延迟更新，等待 context menu dismiss 动画完成
            Task {
                try? await Task.sleep(nanoseconds: 300_000_000)
                await MainActor.run {
                    updateCachedSource(id: source.id, enabled: newState)
                }
            }
        }
    }
    
    private func toggleSourceEnabled(_ source: BookSource, enable: Bool) {
        if sourceService.toggleBookSource(url: source.id, enable: enable) {
            updateCachedSource(id: source.id, enabled: enable)
        }
    }
    
    // 只更新缓存中的单个配置状态（高效）
    private func updateCachedSource(id: String, enabled: Bool) {
        // 更新 cachedSources
        if let index = cachedSources.firstIndex(where: { $0.id == id }) {
            var updated = cachedSources[index]
            updated.enabled = enabled
            cachedSources[index] = updated
        }
        // 更新 cachedGroups
        for groupIndex in cachedGroups.indices {
            if let sourceIndex = cachedGroups[groupIndex].sources.firstIndex(where: { $0.id == id }) {
                var updated = cachedGroups[groupIndex].sources[sourceIndex]
                updated.enabled = enabled
                cachedGroups[groupIndex].sources[sourceIndex] = updated
                break
            }
        }
    }
    
    private func deleteSource(_ source: BookSource) {
        Task {
            let didDelete = await sourceService.deleteBookSource(url: source.id)
            guard didDelete else { return }
            // 延迟刷新，等待 context menu dismiss 动画完成
            try? await Task.sleep(nanoseconds: 300_000_000)
            await MainActor.run {
                dataVersion += 1
                presenter.success("已删除配置")
            }
        }
    }
    
    private func copySource(_ source: BookSource) {
        if let data = try? JSONEncoder().encode(source),
           let json = String(data: data, encoding: .utf8) {
            UIPasteboard.general.string = json
            presenter.success("已复制到剪贴板")
        }
    }
    
    private func enableSelected() {
        let count = sourceService.batchToggleSources(urls: selectedSources, enable: true)
        guard count > 0 else { return }
        dataVersion += 1
        presenter.success("已启用 \(count) 个配置")
    }
    
    private func disableSelected() {
        let count = sourceService.batchToggleSources(urls: selectedSources, enable: false)
        guard count > 0 else { return }
        dataVersion += 1
        presenter.success("已禁用 \(count) 个配置")
    }
    
    private func deleteSelected() {
        let urls = selectedSources
        Task {
            let count = await sourceService.batchDeleteSources(urls: urls)
            guard count > 0 else { return }
            selectedSources.removeAll()
            isSelecting = false
            dataVersion += 1
            presenter.success("已删除 \(count) 个配置")
        }
    }
    
    private func enableAllSources() {
        let count = sourceService.batchToggleAllSources(enable: true)
        guard count > 0 else { return }
        dataVersion += 1
        presenter.success("已启用 \(count) 个配置")
    }
    
    private func disableAllSources() {
        let count = sourceService.batchToggleAllSources(enable: false)
        guard count > 0 else { return }
        dataVersion += 1
        presenter.success("已禁用 \(count) 个配置")
    }
    
    private func deleteDisabledSources() {
        Task {
            let count = await sourceService.deleteDisabledSources()
            guard count > 0 else { return }
            dataVersion += 1
            presenter.success("已删除 \(count) 个禁用配置")
        }
    }
    
    private func importFromClipboard() {
        guard !isImportingSources else {
            presenter.show("正在导入，请稍候")
            return
        }

        if let text = UIPasteboard.general.string, !text.isEmpty {
            importSourceText(text, unrecognizedMessage: "剪贴板中没有可识别的数据（支持配置文件/朗读源/替换规则）")
        } else {
            presenter.warning("剪贴板为空")
        }
    }

    private func handleFileImport(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            importFromFile(url)
        case .failure(let error):
            Logger.warning("[配置导入] 文件选择失败: \(error)")
            presenter.error("文件导入失败：\(error.localizedDescription)")
        }
    }

    private func importFromFile(_ url: URL) {
        guard !isImportingSources else {
            presenter.show("正在导入，请稍候")
            return
        }

        do {
            let data = try Data(contentsOf: url)
            guard let content = String(data: data, encoding: .utf8) else {
                presenter.error("文件内容不是有效的 UTF-8 文本")
                return
            }
            importSourceText(content, unrecognizedMessage: "文件中没有可识别的数据（支持配置文件/朗读源/替换规则）")
        } catch {
            Logger.warning("[配置导入] 读取文件失败: \(error)")
            presenter.error("读取文件失败：\(error.localizedDescription)")
        }
    }

    private func importSourceText(_ text: String, unrecognizedMessage: String) {
        Task {
            isImportingSources = true
            presenter.show("正在识别并导入...")
            if let result = await SmartImportService.smartImport(from: text) {
                if result.isSuccess {
                    dataVersion += 1
                    presenter.success(result.message)
                } else {
                    presenter.warning(result.message)
                }
            } else {
                presenter.error(unrecognizedMessage)
            }
            isImportingSources = false
        }
    }
    
    private func getSourcesForExport() -> [BookSource] {
        if isSelecting && !selectedSources.isEmpty {
            return sourceService.bookSources.filter { selectedSources.contains($0.id) }
        }
        return cachedSources
    }
    
    private func getSourcesForBatchTest() -> [BookSource] {
        if isSelecting && !selectedSources.isEmpty {
            return sourceService.bookSources.filter { selectedSources.contains($0.id) }
        }
        return cachedSources
    }
    
    // MARK: - 分组管理操作
    
    /// 批量移动选中配置到分组
    private func moveSelectedToGroup() {
        guard !selectedSources.isEmpty else { return }
        // 如果只选了一个，传 currentGroup 用于高亮
        let currentGroup: String?
        if selectedSources.count == 1, let url = selectedSources.first,
           let source = sourceService.getSource(byId: url) {
            currentGroup = source.bookSourceGroup
        } else {
            currentGroup = nil
        }
        activeSheet = .groupPicker(sourceUrls: selectedSources, currentGroup: currentGroup)
    }
    
    /// 确认重命名分组
    private func confirmRenameGroup() {
        let newName = renameGroupNewName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !newName.isEmpty, newName != renameGroupOldName else { return }
        let count = sourceService.renameGroup(from: renameGroupOldName, to: newName)
        guard count > 0 else { return }
        dataVersion += 1
        presenter.success("已将 \(count) 个配置的分组改为「\(newName)」")
    }
    
}

#Preview {
    SourceManageView()
        .environmentObject(SourceService.shared)
        .environmentObject(AppErrorPresenter.shared)
}
