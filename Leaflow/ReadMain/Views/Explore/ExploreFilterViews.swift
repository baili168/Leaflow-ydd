import SwiftUI

// MARK: - 发现页共享筛选器 UI
//
// 紧凑筛选栏（内容区顶部）与全屏分类筛选弹窗，由 ExploreFilterEngine 驱动，
// 详情页与杂志 feed 共用。分类分组（categoryGroups）由各 host 传入，
// 选中分类回调（onSelectCategory）由 host 决定语义（详情=单选加载，feed=进入查看全部）。

/// 紧凑筛选栏：select 筛选器 + 动作控件，横向滚动
struct ExploreFilterBar: View {
    @ObservedObject var engine: ExploreFilterEngine

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(engine.selectFilters) { filter in
                    let displayValue = filter.normalizedSelectValue(currentValue: engine.filterSelections[filter.title])
                    Menu {
                        if let chars = filter.chars {
                            ForEach(chars, id: \.self) { option in
                                Button {
                                    engine.onFilterSelected(filter: filter, value: option)
                                } label: {
                                    HStack {
                                        Text(option)
                                        if displayValue == option {
                                            Image(systemName: "checkmark")
                                        }
                                    }
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(filter.title)
                                .font(.themed(.caption).bold())
                            Text(displayValue)
                                .font(.themed(.caption))
                            Image(systemName: "chevron.down")
                                .font(.system(size: 8, weight: .bold))
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .appThemeText(.primary)
                        .glassFilterStyle()
                    }
                }

                ForEach(engine.actionControls) { control in
                    ExploreActionControlButton(engine: engine, control: control, compact: true, lightweight: false)
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 6)
        }
    }
}

/// 动作控件按钮（button/toggle/text），紧凑与展开两种形态
struct ExploreActionControlButton: View {
    @ObservedObject var engine: ExploreFilterEngine
    let control: ExploreCategory
    let compact: Bool
    let lightweight: Bool

    var body: some View {
        let isActive = engine.actionControlIsActive(control)

        Button {
            engine.handleActionControlTap(control)
        } label: {
            VStack(spacing: compact ? 2 : 4) {
                Text(control.title)
                    .font(.themed(.caption).weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)

                if let value = engine.actionControlDisplayValue(control) {
                    Text(value)
                        .font(.themed(.caption2))
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                        .appThemeTextOrWhite(.secondary, inverted: !compact && isActive, whiteOpacity: 0.9)
                }
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: compact ? nil : .infinity, minHeight: compact ? 18 : 20)
            .padding(.horizontal, compact ? 10 : 8)
            .padding(.vertical, compact ? 6 : 8)
            .appThemeTextOrWhite(.primary, inverted: !compact && isActive)
            .modifier(ActionControlChipModifier(isCompact: compact, isActive: isActive, lightweight: lightweight))
        }
        .buttonStyle(.plain)
    }
}

/// 全屏分类筛选弹窗
struct ExploreCategoryFilterSheet: View {
    @ObservedObject var engine: ExploreFilterEngine
    let categoryGroups: [ExploreCategoryGroup]
    let selectedCategory: ExploreCategory?
    let onSelectCategory: (ExploreCategory) -> Void
    let onClose: () -> Void

    @State private var searchText = ""
    @State private var displayedGroups: [ExploreCategoryGroup] = []
    @State private var displayedActionControls: [ExploreCategory] = []
    @FocusState private var isSearchFocused: Bool

    /// 分类标签总数超过此阈值时使用轻量样式（跳过 glassEffect / material）
    private var useLightweightChips: Bool {
        categoryGroups.reduce(0) { $0 + $1.categories.count } + engine.actionControls.count > 40
    }

    private var gridColumns: [GridItem] {
        Array(repeating: GridItem(.flexible(minimum: 0, maximum: .infinity), spacing: 8, alignment: .top), count: 4)
    }

    var body: some View {
        ZStack {
            ColorMixedBackground(tabPage: .explore)
                .ignoresSafeArea()

            VStack(spacing: 0) {
                header
                searchBar
                scrollContent
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }

    private var header: some View {
        ZStack {
            VStack(spacing: 4) {
                Text("分类筛选")
                    .font(.themed(.title3).weight(.semibold))
                    .appThemeText(.primary)

                Text(selectedCategory?.title.isEmpty == false ? "当前 · \(selectedCategory?.title ?? "")" : "选择想看的分类")
                    .font(.themed(.caption))
                    .appThemeText(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .multilineTextAlignment(.center)

            HStack {
                actionButton(title: "关闭", systemImage: "xmark") { onClose() }
                Spacer()
                Color.clear.frame(width: 92, height: 40)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity)
    }

    private var searchBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14, weight: .semibold))
                .appThemeText(.secondary)

            TextField("搜索这个页面的分类标签", text: $searchText)
                .textInputAutocapitalization(.never)
                .disableAutocorrection(true)
                .focused($isSearchFocused)

            if !searchText.isEmpty {
                Button {
                    searchText = ""
                    isSearchFocused = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .appThemeText(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .font(.themed(.subheadline))
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity)
        .filterSheetPanelStyle()
        .padding(.horizontal, 20)
        .padding(.bottom, 8)
    }

    @ViewBuilder
    private var scrollContent: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                if displayedGroups.isEmpty && displayedActionControls.isEmpty {
                    emptyState
                } else {
                    if !displayedActionControls.isEmpty {
                        actionSection(title: "快捷操作", controls: displayedActionControls)
                    }
                    ForEach(displayedGroups) { group in
                        groupSection(group)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, 32)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .lfScrollIndicators(.hidden)
        .lfOnChange(of: searchText) { _, _ in updateDisplayedGroups() }
        .lfOnChange(of: categoryGroups) { _, _ in updateDisplayedGroups() }
        .onAppear { updateDisplayedGroups() }
    }

    private func updateDisplayedGroups() {
        let keyword = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else {
            displayedActionControls = engine.actionControls
            displayedGroups = categoryGroups
            return
        }
        displayedActionControls = engine.actionControls.filter {
            $0.title.localizedCaseInsensitiveContains(keyword)
        }
        displayedGroups = categoryGroups.compactMap { group in
            let groupTitleMatches = group.title.localizedCaseInsensitiveContains(keyword)
            let matchedCategories = group.categories.filter {
                $0.title.localizedCaseInsensitiveContains(keyword)
            }
            if groupTitleMatches { return group }
            guard !matchedCategories.isEmpty else { return nil }
            return ExploreCategoryGroup(title: group.title, categories: matchedCategories)
        }
    }

    @ViewBuilder
    private func actionSection(title: String, controls: [ExploreCategory]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.themed(.subheadline).weight(.medium))
                .appThemeText(.secondary)

            LazyVGrid(columns: gridColumns, alignment: .leading, spacing: 8) {
                ForEach(controls) { control in
                    ExploreActionControlButton(engine: engine, control: control, compact: false, lightweight: useLightweightChips)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .filterSheetPanelStyle()
    }

    @ViewBuilder
    private func groupSection(_ group: ExploreCategoryGroup) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if categoryGroups.count > 1 || !group.title.isEmpty {
                Text(group.title.isEmpty ? "分类" : group.title)
                    .font(.themed(.subheadline).weight(.medium))
                    .appThemeText(.secondary)
            }

            LazyVGrid(columns: gridColumns, alignment: .leading, spacing: 8) {
                ForEach(group.categories) { category in
                    categoryButton(category)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .filterSheetPanelStyle()
    }

    @ViewBuilder
    private func categoryButton(_ category: ExploreCategory) -> some View {
        let isSelected = selectedCategory == category
        Button {
            onSelectCategory(category)
        } label: {
            Text(category.title)
                .font(.themed(.caption).weight(isSelected ? .semibold : .medium))
                .multilineTextAlignment(.center)
                .lineLimit(1)
                .minimumScaleFactor(0.82)
                .frame(maxWidth: .infinity, minHeight: 18)
                .padding(.horizontal, 8)
                .padding(.vertical, 8)
                .appThemeTextOrWhite(.primary, inverted: isSelected)
                .filterSheetChipStyle(isSelected: isSelected, lightweight: useLightweightChips)
        }
        .buttonStyle(.plain)
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 22, weight: .semibold))
                .appThemeText(.secondary)

            Text("没有找到匹配的分类")
                .font(.themed(.subheadline).weight(.semibold))

            Text("试试别的关键词")
                .font(.themed(.caption))
                .appThemeText(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
        .filterSheetPanelStyle()
    }

    @ViewBuilder
    private func actionButton(
        title: String,
        systemImage: String,
        isPrimary: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.themed(.subheadline).weight(.semibold))
                .lineLimit(1)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .frame(minWidth: 92)
                .appThemeTextOrWhite(.primary, inverted: isPrimary)
                .filterSheetChipStyle(isSelected: isPrimary)
        }
        .buttonStyle(.plain)
    }
}
