import SwiftUI

/// 书签页发现设置面板（左上齿轮入口）：
/// 切换列表/杂志布局、选择榜单呈现样式排列方式、自定义关键词、缓存有效期。
struct ExploreSettingsSheet: View {
    /// 可作为首屏配置的候选（发现页可用的配置），由调用方传入
    var launchSourceCandidates: [LaunchSourceCandidate] = []

    @EnvironmentObject private var settings: ReadingSettings
    @Environment(\.dismiss) private var dismiss

    @State private var newKeyword = ""
    @State private var showLaunchSourcePicker = false

    struct LaunchSourceCandidate: Identifiable, Hashable {
        let url: String
        let name: String
        var id: String { url }
    }

    /// 从配置列表构建首屏配置候选（启用且开启发现）
    static func launchCandidates(from sources: [BookSource]) -> [LaunchSourceCandidate] {
        sources
            .filter { $0.enabled == true && $0.enabledExplore != false }
            .map { LaunchSourceCandidate(url: $0.bookSourceUrl, name: $0.bookSourceName) }
    }

    /// 列表/杂志布局枚举化，统一用 menu 选择器（与其余项一致）
    private enum LayoutOption: Hashable {
        case list, feed
        var label: String { self == .feed ? "杂志" : "列表" }
        var icon: String { self == .feed ? "square.grid.2x2" : "list.bullet" }
    }

    var body: some View {
        @ObservedObject var settings = settings
        let layoutBinding = Binding<LayoutOption>(
            get: { settings.exploreUsesFeedLayout ? .feed : .list },
            set: { settings.exploreUsesFeedLayout = ($0 == .feed) }
        )

        settingsNavigation(settings: settings, layoutBinding: layoutBinding)
    }

    private func settingsNavigation(
        settings: ReadingSettings,
        layoutBinding: Binding<LayoutOption>
    ) -> some View {
        LFNavigationStack {
            settingsList(settings: settings, layoutBinding: layoutBinding)
            .navigationTitle("书签设置")
            .navigationBarTitleDisplayMode(.inline)
            .onDisappear {
                // 关闭设置面板时立即落盘，避免防抖写入因随后退出 App 而丢失
                settings.flushPendingSave()
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .sheet(isPresented: $showLaunchSourcePicker) {
                ExploreLaunchSourcePicker(
                    candidates: launchSourceCandidates,
                    selectedUrl: settings.exploreLaunchSourceUrl
                ) { url in
                    settings.exploreLaunchSourceUrl = url
                }
            }
        }
    }

    private func settingsList(
        settings: ReadingSettings,
        layoutBinding: Binding<LayoutOption>
    ) -> some View {
        List {
            homeSection(settings: settings)
            layoutSection(settings: settings, layoutBinding: layoutBinding)
            launchSourceSection
            feedSettingsSections(settings: settings)
            cacheSection(settings: settings)
        }
        .glassSettingsListStyle()
    }

    private func homeSection(settings: ReadingSettings) -> some View {
        @ObservedObject var settings = settings
        return Section {
            Toggle(isOn: $settings.exploreHomeUsesGrid) {
                AppThemeSettingsLabel("书签页网格布局", systemImage: "square.grid.2x2")
            }
            if settings.exploreHomeUsesGrid {
                numberPickerRow(
                    "网格列数",
                    systemImage: "rectangle.split.3x1",
                    selection: $settings.exploreHomeGridColumns,
                    range: 2...5
                )
            }
        } header: {
            Text("书签页")
        } footer: {
            Text("书签页站点和配置的展示方式。")
        }
        .glassListMultiRowSection()
    }

    private func layoutSection(
        settings: ReadingSettings,
        layoutBinding: Binding<LayoutOption>
    ) -> some View {
        Section {
            Picker(selection: layoutBinding) {
                Label("列表", systemImage: "list.bullet").tag(LayoutOption.list)
                Label("杂志", systemImage: "square.grid.2x2").tag(LayoutOption.feed)
            } label: {
                AppThemeSettingsLabel("书签布局", systemImage: "rectangle.3.group")
            }
            .pickerStyle(.menu)
        } header: {
            Text("布局")
        } footer: {
            Text(settings.exploreUsesFeedLayout
                 ? "杂志布局把配置的所有榜单平铺成一屏。"
                 : "列表布局是分类筛选 + 书卡片列表。")
        }
        .glassListMultiRowSection()
    }

    private var launchSourceSection: some View {
        Section {
            Button {
                showLaunchSourcePicker = true
            } label: {
                HStack {
                    AppThemeSettingsLabel("首屏配置", systemImage: "arrow.right.circle")
                    Spacer(minLength: 8)
                    Text(launchSourceDisplayName)
                        .appThemeText(.secondary)
                        .lineLimit(1)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .appThemeText(.tertiary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        } header: {
            Text("首屏配置")
        } footer: {
            Text("设置后，打开书签时会直接进入该配置。")
        }
        .glassListMultiRowSection()
    }

    @ViewBuilder
    private func feedSettingsSections(settings: ReadingSettings) -> some View {
        @ObservedObject var settings = settings
        if settings.exploreUsesFeedLayout {
            rankingModeSection(settings: settings)

            if settings.exploreSectionRankingMode == .keyword {
                keywordSection(settings: settings)
            }

            if settings.exploreSectionRankingMode == .alternate {
                alternateSection(settings: settings)
            }

            feedCountSection(settings: settings)
            feedPrefetchSection(settings: settings)
            coverConcurrencySection(settings: settings)
        }
    }

    private func rankingModeSection(settings: ReadingSettings) -> some View {
        @ObservedObject var settings = settings
        return Section {
            Picker(selection: $settings.exploreSectionRankingMode) {
                ForEach(ExploreSectionRankingMode.allCases, id: \.self) { mode in
                    Text(mode.label).tag(mode)
                }
            } label: {
                AppThemeSettingsLabel("排列方式", systemImage: "arrow.up.arrow.down")
            }
            .pickerStyle(.menu)
        } header: {
            Text("榜单排列方式")
        } footer: {
            Text(settings.exploreSectionRankingMode.description)
        }
        .glassListMultiRowSection()
    }

    private func feedCountSection(settings: ReadingSettings) -> some View {
        @ObservedObject var settings = settings
        return Section {
            numberPickerRow(
                "竖排展示数",
                systemImage: "list.number",
                selection: $settings.exploreFeedRankCount,
                range: 2...10
            )
            numberPickerRow(
                "横滑展示数",
                systemImage: "rectangle.split.3x1",
                selection: $settings.exploreFeedTrackCount,
                range: 4...20
            )
        } header: {
            Text("榜单展示数量")
        } footer: {
            Text("每个榜单展示的书籍数量。竖排序号榜单与横滑封面榜单可分别设置。")
        }
        .glassListMultiRowSection()
    }

    private func feedPrefetchSection(settings: ReadingSettings) -> some View {
        @ObservedObject var settings = settings
        return Section {
            numberPickerRow(
                "预加载数量",
                systemImage: "arrow.down.circle",
                selection: $settings.exploreFeedPrefetchCount,
                range: 2...10
            )
        } header: {
            Text("预加载")
        } footer: {
            Text("滚动到某个榜单时，向后多加载几个榜单。数值越大滑动越不易看到加载占位，但同时发起的网络请求也越多。")
        }
        .glassListMultiRowSection()
    }

    private func cacheSection(settings: ReadingSettings) -> some View {
        @ObservedObject var settings = settings
        return Section {
            Picker(selection: $settings.exploreCacheTTLOption) {
                ForEach(ExploreCacheTTLOption.allCases, id: \.self) { option in
                    Text(option.label).tag(option)
                }
            } label: {
                AppThemeSettingsLabel("缓存有效期", systemImage: "clock.arrow.circlepath")
            }
            .pickerStyle(.menu)
        } header: {
            Text("书签缓存")
        } footer: {
            Text("缓存期内进出书签直接用本地数据，不重新加载；下拉刷新始终拉取最新。")
        }
        .glassListMultiRowSection()
    }

    private func coverConcurrencySection(settings: ReadingSettings) -> some View {
        @ObservedObject var settings = settings
        return Section {
            numberPickerRow(
                "封面并发数",
                systemImage: "arrow.triangle.2.circlepath",
                selection: $settings.exploreCoverMaxConcurrent,
                range: 2...12
            )
        } header: {
            Text("封面并发")
        } footer: {
            Text("同时下载的封面图片数量上限。数值越低滚动时越不易发热，但封面加载稍慢；分类多的配置建议调低。")
        }
        .glassListMultiRowSection()
    }

    @ViewBuilder
    private func keywordSection(settings: ReadingSettings) -> some View {
        @ObservedObject var settings = settings
        Section {
            ForEach(settings.exploreRankKeywords, id: \.self) { keyword in
                AppThemeSettingsLabel(keyword, systemImage: "number")
            }
            .onDelete { offsets in
                settings.exploreRankKeywords.remove(atOffsets: offsets)
            }

            HStack(spacing: 10) {
                Image(systemName: "plus.circle")
                    .appThemeText(.secondary)
                TextField("添加关键词", text: $newKeyword)
                    .textInputAutocapitalization(.never)
                    .disableAutocorrection(true)
                    .onSubmit { addKeyword(settings: settings) }
                if !trimmedNewKeyword.isEmpty {
                    Button("添加") { addKeyword(settings: settings) }
                        .buttonStyle(.borderless)
                }
            }
        } header: {
            Text("竖排榜单关键词")
        } footer: {
            Text("标题包含任一关键词的榜单用竖排序号样式，其余用横滑封面。左滑可删除。")
        }
        .glassListMultiRowSection()

        Section {
            Button {
                settings.exploreRankKeywords = ReadingSettings.defaultExploreRankKeywords
            } label: {
                AppThemeSettingsLabel("恢复默认关键词", systemImage: "arrow.counterclockwise")
            }
        }
        .glassListMultiRowSection()
    }

    @ViewBuilder
    private func alternateSection(settings: ReadingSettings) -> some View {
        @ObservedObject var settings = settings
        Section {
            numberPickerRow("竖排数量", systemImage: "list.number",
                            selection: $settings.exploreAlternateRankedCount, range: 1...10)
            numberPickerRow("横滑数量", systemImage: "rectangle.split.3x1",
                            selection: $settings.exploreAlternateCoverCount, range: 1...10)
        } header: {
            Text("循环数量")
        } footer: {
            Text("每个周期先 \(settings.exploreAlternateRankedCount) 个竖排榜单、再 \(settings.exploreAlternateCoverCount) 个横滑榜单，如此循环。")
        }
        .glassListMultiRowSection()
    }

    private var trimmedNewKeyword: String {
        newKeyword.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func addKeyword(settings: ReadingSettings) {
        let keyword = trimmedNewKeyword
        guard !keyword.isEmpty, !settings.exploreRankKeywords.contains(keyword) else {
            newKeyword = ""
            return
        }
        settings.exploreRankKeywords.append(keyword)
        newKeyword = ""
    }

    /// 当前首屏配置显示名（未设置或失效时显示「不启用」）
    private var launchSourceDisplayName: String {
        let url = settings.exploreLaunchSourceUrl
        guard !url.isEmpty else { return "不启用" }
        return launchSourceCandidates.first { $0.url == url }?.name ?? "不启用"
    }

    /// 数字选择行：用 menu Picker 替代 Stepper，贴合 iOS 26 液态玻璃风格
    private func numberPickerRow(_ title: String, systemImage: String, selection: Binding<Int>, range: ClosedRange<Int>) -> some View {
        Picker(selection: selection) {
            ForEach(Array(range), id: \.self) { value in
                Text("\(value)").tag(value)
            }
        } label: {
            AppThemeSettingsLabel(title, systemImage: systemImage)
        }
        .pickerStyle(.menu)
    }
}

// MARK: - 首屏配置选择器（半屏，带搜索）

private struct ExploreLaunchSourcePicker: View {
    let candidates: [ExploreSettingsSheet.LaunchSourceCandidate]
    let selectedUrl: String
    let onSelect: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var searchText = ""

    private var filtered: [ExploreSettingsSheet.LaunchSourceCandidate] {
        let keyword = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !keyword.isEmpty else { return candidates }
        return candidates.filter { $0.name.lowercased().contains(keyword) || $0.url.lowercased().contains(keyword) }
    }

    var body: some View {
        LFNavigationStack {
            List {
                Section {
                    row(name: "不启用", url: "", isSelected: selectedUrl.isEmpty)
                }
                .glassListMultiRowSection()

                Section {
                    ForEach(filtered) { candidate in
                        row(name: candidate.name, url: candidate.url, isSelected: candidate.url == selectedUrl)
                    }
                } header: {
                    Text("配置（\(candidates.count)）")
                }
                .glassListMultiRowSection()
            }
            .glassSettingsListStyle()
            .searchable(text: $searchText, prompt: "搜索配置")
            .navigationTitle("首屏配置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
        .lfPresentationDetents([.medium, .large])
    }

    private func row(name: String, url: String, isSelected: Bool) -> some View {
        Button {
            onSelect(url)
            dismiss()
        } label: {
            HStack {
                Text(name)
                    .appThemeText(.primary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                if isSelected {
                    Image(systemName: "checkmark")
                        .foregroundStyle(.tint)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
