import SwiftUI
import AVFoundation
import PhotosUI
import UniformTypeIdentifiers
import UIKit

extension UTType {
    static let qipreset = UTType(exportedAs: "com.qireader.qipreset", conformingTo: .data)
}

private enum ReaderSettingsRoute: Hashable {
    case fontPicker
    case chapterTitleStyle
    case paragraphComment
    case highlightStudio
    case ttsSourceManage
}

/// 复合面板（多滑杆、主题网格、背景预览）使用略收紧的圆角，避免大卡片 29pt 圆角显得臃肿；
/// 单行设置卡片直接沿用 `SettingsCardMetrics` 默认值，与设置 Tab 页高度/圆角完全一致。
private enum ReaderSettingsPanelMetrics {
    static let cornerRadius: CGFloat = 22
    static let padding = EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16)
}

@MainActor
struct ReaderSettingsView: View {
    enum PresentationMode: Equatable {
        case sheet
        case pushed
    }

    private let presentationMode: PresentationMode
    private let currentSourceUrl: String?
    @State private var selectedTab: Int
    @ObservedObject private var appThemeManager = AppThemeManager.shared

    init(
        initialTab: Int = 0,
        presentationMode: PresentationMode = .sheet,
        currentSourceUrl: String? = nil
    ) {
        _selectedTab = State(initialValue: initialTab)
        self.presentationMode = presentationMode
        self.currentSourceUrl = currentSourceUrl
    }

    var body: some View {
        Group {
            if presentationMode == .sheet {
                LFNavigationStack {
                    ReaderSettingsContentView(
                        selectedTab: $selectedTab,
                        currentSourceUrl: currentSourceUrl
                    )
                }
            } else {
                ReaderSettingsContentView(
                    selectedTab: $selectedTab,
                    currentSourceUrl: currentSourceUrl
                )
            }
        }
        .environment(\.colorScheme, appThemeManager.appAppearanceColorScheme)
        .appThemeColorScheme(appThemeManager.appAppearanceColorScheme)
        .preferredColorScheme(appThemeManager.appAppearanceColorScheme)
        .tint(appThemeManager.accentColor(for: appThemeManager.appAppearanceColorScheme))
    }
}

// MARK: - 主容器

@MainActor
private struct ReaderSettingsContentView: View {
    @Binding var selectedTab: Int
    let currentSourceUrl: String?

    @Environment(\.dismiss) private var dismiss
    @StateObject private var settings = ReadingSettings.shared
    @ObservedObject private var themeManager = ThemeManager.shared
    @ObservedObject private var appThemeManager = AppThemeManager.shared
    @State private var pushedRoute: ReaderSettingsRoute?

    var body: some View {
        TabView(selection: $selectedTab) {
            ReaderThemeSettingsTab(pushedRoute: $pushedRoute)
                .tag(0)

            ReaderDisplaySettingsTab(pushedRoute: $pushedRoute)
                .tag(1)

            ReaderSpeechSettingsTab(pushedRoute: $pushedRoute)
                .tag(2)
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
        .background { ColorMixedBackground().ignoresSafeArea() }
        .navigationTitle("阅读设置")
        .navigationBarTitleDisplayMode(.inline)
        .lfToolbarColorScheme(appThemeManager.appAppearanceColorScheme, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button("完成") {
                    themeManager.updateCurrentThemeIfNeeded()
                    dismiss()
                }
            }

            ToolbarItem(placement: .principal) {
                Picker("设置类型", selection: $selectedTab) {
                    Text("主题").tag(0)
                    Text("显示").tag(1)
                    Text("朗读").tag(2)
                }
                .pickerStyle(.segmented)
                .frame(width: 200)
                .accessibilityIdentifier("reader.settings.categories")
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if ProcessInfo.processInfo.environment["LEAFLOW_UI_DIAGNOSTICS"] == "1" {
                HStack(spacing: 4) {
                    Button("显示") { selectedTab = 1 }
                        .accessibilityIdentifier("reader.settings.displayTab")
                        .accessibilityValue(selectedTab == 1 ? "selected" : "unselected")
                        .buttonStyle(.borderedProminent)
                    Button("朗读") { selectedTab = 2 }
                        .accessibilityIdentifier("reader.settings.speechTab")
                        .accessibilityValue(selectedTab == 2 ? "selected" : "unselected")
                        .buttonStyle(.borderedProminent)
                }
                .font(.caption2)
                .padding(4)
                .padding(.bottom, 60)
                .padding(.trailing, 8)
                .background(Color(uiColor: .secondarySystemBackground).opacity(0.95), in: Capsule())
            }
        }
        .lfNavigationDestination(item: $pushedRoute) { route in
            switch route {
            case .fontPicker:
                FontPickerView(selectedFont: $settings.fontFamily)
            case .chapterTitleStyle:
                ChapterTitleStyleSettingsView(settings: settings)
            case .paragraphComment:
                ParagraphCommentSettingsView(currentSourceUrl: currentSourceUrl)
            case .highlightStudio:
                HighlightStudioView()
            case .ttsSourceManage:
                TtsSourceManageView()
            }
        }
    }
}

// MARK: - 卡片与行通用辅助

private extension View {
    @MainActor
    func readerSettingsPanelCard<Label: View>(
        topGap: CGFloat = SettingsCardMetrics.rowGap / 2,
        padding: EdgeInsets = ReaderSettingsPanelMetrics.padding,
        @ViewBuilder label: () -> Label
    ) -> some View {
        settingsCardRow(
            topGap: topGap,
            padding: padding,
            cornerRadius: ReaderSettingsPanelMetrics.cornerRadius,
            label: label
        )
    }
}

@MainActor
private func readerSettingsSectionHeader(
    _ title: String,
    topGap: CGFloat = SettingsCardMetrics.sectionGap
) -> some View {
    Text(title)
        .font(.themed(.footnote).weight(.medium))
        .appThemeText(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, SettingsCardMetrics.cardSideMargin + 4)
        .padding(.top, topGap)
        .padding(.bottom, 4)
        .environment(\.defaultMinListRowHeight, 0)
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
        .listRowInsets(EdgeInsets())
}

@MainActor
private func readerSettingsSectionFooter(_ text: String) -> some View {
    Text(text)
        .font(.readerUI(.caption))
        .appThemeText(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, SettingsCardMetrics.cardSideMargin + 4)
        .padding(.top, 5)
        .padding(.bottom, 2)
        .environment(\.defaultMinListRowHeight, 0)
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
        .listRowInsets(EdgeInsets())
}

@MainActor
private func readerSettingsNavigationRowLabel<Trailing: View>(
    _ title: String,
    systemImage: String,
    @ViewBuilder trailing: () -> Trailing
) -> some View {
    HStack(spacing: 12) {
        AppThemeSettingsLabel(title, systemImage: systemImage)

        Spacer(minLength: 8)

        trailing()

        Image(systemName: "chevron.right")
            .font(.system(size: 13, weight: .semibold))
            .appThemeText(.tertiary)
    }
}

@MainActor
private func readerSettingsNavigationRowLabel(
    _ title: String,
    systemImage: String
) -> some View {
    readerSettingsNavigationRowLabel(title, systemImage: systemImage) { EmptyView() }
}

@MainActor
private func readerSettingsMenuPickerRow<SelectionValue: Hashable, Content: View>(
    _ title: String,
    systemImage: String? = nil,
    selection: Binding<SelectionValue>,
    @ViewBuilder content: () -> Content
) -> some View {
    HStack(spacing: 12) {
        if let systemImage {
            AppThemeSettingsLabel(title, systemImage: systemImage)
        } else {
            Text(title)
        }
        Spacer(minLength: 8)
        Picker(title, selection: selection, content: content)
            .labelsHidden()
            .pickerStyle(.menu)
    }
}

@MainActor
private func readerSettingsDestructiveRowLabel(_ title: String, systemImage: String) -> some View {
    Label {
        Text(title)
            .foregroundStyle(.red)
    } icon: {
        Image(systemName: systemImage)
            .foregroundStyle(.red)
    }
}

private func readerAdjustmentPercent(
    _ value: CGFloat,
    range: ClosedRange<CGFloat>,
    defaultValue: CGFloat
) -> CGFloat {
    let clampedValue = min(max(value, range.lowerBound), range.upperBound)
    if clampedValue >= defaultValue {
        let span = range.upperBound - defaultValue
        guard span > 0 else { return 0 }
        return (clampedValue - defaultValue) / span * 100
    }
    let span = defaultValue - range.lowerBound
    guard span > 0 else { return 0 }
    return (clampedValue - defaultValue) / span * 100
}

private func readerValueFromAdjustment(
    _ adjustment: CGFloat,
    range: ClosedRange<CGFloat>,
    defaultValue: CGFloat
) -> CGFloat {
    let clampedAdjustment = min(max(adjustment, -100), 100)
    if clampedAdjustment >= 0 {
        return defaultValue + (clampedAdjustment / 100) * (range.upperBound - defaultValue)
    }
    return defaultValue + (clampedAdjustment / 100) * (defaultValue - range.lowerBound)
}

private func readerSignedPercent(_ value: Int) -> String {
    value > 0 ? "+\(value)" : "\(value)"
}

// MARK: - 主题页

@MainActor
private struct ReaderThemeSettingsTab: View {
    @Binding var pushedRoute: ReaderSettingsRoute?

    @ObservedObject private var settings = ReadingSettings.shared
    @ObservedObject private var themeManager = ThemeManager.shared

    @State private var showSaveThemeAlert = false
    @State private var showDeleteThemeAlert = false
    @State private var showPresetImporter = false
    @State private var presetImportErrorMessage: String?
    @State private var showPresetImportError = false
    @State private var showLayoutResetAlert = false
    @State private var newThemeName = ""
    @State private var newThemeIsDark = false
    @State private var themeToDelete: ReaderTheme? = nil

    var body: some View {
        List {
            ReaderThemePresetsSections(
                onRequestDeleteTheme: { theme in
                    themeToDelete = theme
                    showDeleteThemeAlert = true
                }
            )

            ReaderThemeNavigationSections()

            ReaderThemeBackgroundSections()

            ReaderThemeFontAndSpacingSections(pushedRoute: $pushedRoute)

            ReaderThemePageElementsAndActionsSections(
                pushedRoute: $pushedRoute,
                onRequestLayoutReset: { showLayoutResetAlert = true },
                onRequestSaveTheme: { showSaveThemeAlert = true },
                onRequestExportTheme: exportCurrentTheme,
                onRequestImportPreset: { showPresetImporter = true }
            )
        }
        .listStyle(.plain)
        .lfScrollContentBackground(.hidden)
        .appThemeText(.primary)
        .sheet(isPresented: $showSaveThemeAlert) {
            SaveThemeSheet(
                themeName: $newThemeName,
                isDark: $newThemeIsDark
            ) {
                guard !newThemeName.trimmingCharacters(in: .whitespaces).isEmpty else { return }
                themeManager.saveCurrentAsTheme(name: newThemeName, isDark: newThemeIsDark)
                newThemeName = ""
                newThemeIsDark = false
                showSaveThemeAlert = false
            } onCancel: {
                newThemeName = ""
                newThemeIsDark = false
                showSaveThemeAlert = false
            }
            .lfPresentationDetents([.height(250)])
        }
        .alert("删除主题", isPresented: $showDeleteThemeAlert) {
            Button("删除", role: .destructive) {
                if let theme = themeToDelete {
                    themeManager.deleteTheme(theme)
                    themeToDelete = nil
                }
            }
            Button("取消", role: .cancel) {
                themeToDelete = nil
            }
        } message: {
            Text("确定要删除主题「\(themeToDelete?.name ?? "")」吗？")
        }
        .copiedFileImporter(
            isPresented: $showPresetImporter,
            allowedContentTypes: [.qipreset]
        ) { result in
            handlePresetImport(result)
        }
        .alert("导入失败", isPresented: $showPresetImportError) {
            Button("确定", role: .cancel) {}
        } message: {
            Text(presetImportErrorMessage ?? "未知错误")
        }
        .alert("恢复默认设置", isPresented: $showLayoutResetAlert) {
            Button("仅恢复页眉页脚", role: .destructive) {
                restoreDefaultLayoutWidgets(settings)
                settings.layoutTemplate = .classic
            }
            Button("恢复全部", role: .destructive) {
                restoreDefaultLayoutSettings(settings)
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("仅恢复页眉页脚会重置页面组件；恢复全部还将重置章节标题和排版设置。")
        }
    }

    private func exportCurrentTheme() {
        themeManager.updateCurrentThemeIfNeeded()

        guard let theme = themeManager.currentTheme else {
            presetImportErrorMessage = "当前没有可导出的主题"
            showPresetImportError = true
            return
        }

        do {
            let url = try ReaderPresetFileManager.shared.exportPresetAsZip(theme)
            presentShareSheet(url: url)
        } catch {
            presetImportErrorMessage = error.localizedDescription
            showPresetImportError = true
        }
    }

    private func handlePresetImport(_ result: Result<URL, Error>) {
        do {
            let url = try result.get()
            let imported = try themeManager.importPreset(from: url)
            themeManager.applyUserSelectedTheme(imported)
        } catch {
            presetImportErrorMessage = error.localizedDescription
            showPresetImportError = true
        }
    }

    private func presentShareSheet(url: URL) {
        let activityVC = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        guard let windowScene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
              let rootVC = windowScene.windows.first?.rootViewController else { return }

        var topVC = rootVC
        while let presented = topVC.presentedViewController {
            topVC = presented
        }

        activityVC.popoverPresentationController?.sourceView = topVC.view
        topVC.present(activityVC, animated: true)
    }
}

// MARK: - 主题页分组 1：浅色/深色主题与自动切换

@MainActor
private struct ReaderThemePresetsSections: View {
    let onRequestDeleteTheme: (ReaderTheme) -> Void

    @ObservedObject private var themeManager = ThemeManager.shared

    var body: some View {
        readerSettingsSectionHeader("浅色主题", topGap: 14)

        readerSettingsPanelCard(topGap: 2) {
            themeGrid(themes: themeManager.lightThemes)
        }

        readerSettingsSectionHeader("深色主题")

        readerSettingsPanelCard(topGap: 2) {
            themeGrid(themes: themeManager.darkThemes)
        }

        settingsCardRow(topGap: SettingsCardMetrics.groupTopGap) {
            Toggle("跟随系统深色模式", isOn: $themeManager.autoDarkMode)
                .lfOnChange(of: themeManager.autoDarkMode) { _, newValue in
                    if newValue {
                        themeManager.checkAndSwitchAppearance()
                    }
                    UserDefaults.standard.set(newValue, forKey: "readerAutoDarkMode")
                }
        }

        if themeManager.autoDarkMode {
            settingsCardRow {
                HStack {
                    Text("浅色配对")
                    Spacer()
                    Text(themeManager.themes.first { $0.id == themeManager.lightModeThemeId }?.name ?? "默认")
                        .appThemeText(.secondary)
                }
            }

            settingsCardRow {
                HStack {
                    Text("深色配对")
                    Spacer()
                    Text(themeManager.themes.first { $0.id == themeManager.darkModePairId }?.name ?? "夜间")
                        .appThemeText(.secondary)
                }
            }

            readerSettingsSectionFooter("系统切换深浅色时自动切换配对主题，点击上方主题即可更改配对。")
        }
    }

    private func themeGrid(themes: [ReaderTheme]) -> some View {
        LazyVGrid(columns: [
            GridItem(.flexible()),
            GridItem(.flexible()),
            GridItem(.flexible()),
            GridItem(.flexible()),
            GridItem(.flexible())
        ], spacing: 12) {
            ForEach(Array(themes.enumerated()), id: \.element.id) { _, theme in
                let isSelected = themeManager.currentThemeId == theme.id
                ThemeButton(
                    name: theme.name,
                    textColor: theme.textColor,
                    bgColor: theme.backgroundColor,
                    isSelected: isSelected,
                    canDelete: !theme.isBuiltIn
                ) {
                    themeManager.applyUserSelectedTheme(theme)
                } onDelete: {
                    onRequestDeleteTheme(theme)
                }
            }
        }
    }
}

// MARK: - 主题页分组 2：翻页模式与手势

@MainActor
private struct ReaderThemeNavigationSections: View {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @ObservedObject private var settings = ReadingSettings.shared

    var body: some View {
        readerSettingsSectionHeader("翻页模式")

        readerSettingsPanelCard(topGap: 2) {
            VStack(alignment: .leading, spacing: 8) {
                Picker("翻页方式", selection: $settings.pageMode) {
                    ForEach(ReadingSettings.PageMode.allCases, id: \.self) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)

                Text(pageModeDescription)
                    .font(.readerUI(.caption))
                    .appThemeText(.secondary)
            }
        }

        if settings.pageMode == .verticalScroll {
            settingsCardRow {
                Toggle("全屏显示", isOn: $settings.verticalScrollFullScreen)
            }
            readerSettingsSectionFooter(
                settings.verticalScrollFullScreen ? "内容延伸至页眉页脚区域" : "内容限制在页眉页脚之间，不遮挡"
            )
        } else {
            if shouldShowDoublePageSetting {
                settingsCardRow {
                    Toggle("iPad 双页", isOn: Binding(
                        get: { settings.doublePageMode == .automatic },
                        set: { settings.doublePageMode = $0 ? .automatic : .off }
                    ))
                }
            }

            settingsCardRow {
                Toggle("全屏翻页", isOn: $settings.fullScreenTap)
            }
        }

        settingsCardRow(topGap: SettingsCardMetrics.groupTopGap) {
            Toggle("上滑退出阅读", isOn: $settings.swipeUpToDismissEnabled)
                .accessibilityIdentifier("reader.settings.dismissSwipe")
        }

        settingsCardRow {
            Toggle("音量键翻页", isOn: $settings.volumeButtonPageTurnEnabled)
        }
    }

    private var shouldShowDoublePageSetting: Bool {
        ReaderDoublePagePolicy.isSupportedDevice(
            userInterfaceIdiom: UIDevice.current.userInterfaceIdiom,
            horizontalSizeClass: uiHorizontalSizeClass
        )
    }

    private var uiHorizontalSizeClass: UIUserInterfaceSizeClass? {
        switch horizontalSizeClass {
        case .compact:
            return .compact
        case .regular:
            return .regular
        case nil:
            return nil
        @unknown default:
            return nil
        }
    }

    private var pageModeDescription: String {
        switch settings.pageMode {
        case .pageCurl:
            return "模拟真实翻书效果，页面卷曲翻转"
        case .slide:
            return "页面随手势滑动，前后页有叠层效果"
        case .verticalSlide:
            return "上滑下一页、下拉上一页，前后页有叠层效果"
        case .horizontalScroll:
            return "相邻页面并排左右平移"
        case .none:
            return "手势完成后立即切换页面"
        case .verticalScroll:
            return "上下滚动浏览，连续阅读体验"
        }
    }
}

// MARK: - 主题页分组 3：背景与纸张背面

@MainActor
private struct ReaderThemeBackgroundSections: View {
    @ObservedObject private var settings = ReadingSettings.shared
    @ObservedObject private var themeManager = ThemeManager.shared
    @State private var selectedPhotoItem: LFPhotosPickerItem? = nil

    var body: some View {
        readerSettingsSectionHeader("背景")

        readerSettingsPanelCard(topGap: 2, padding: EdgeInsets(top: 12, leading: 12, bottom: 12, trailing: 12)) {
            readerBackgroundPreview
        }

        settingsCardRow {
            ColorPicker("文字颜色", selection: $settings.textColor, supportsOpacity: false)
                .lfOnChange(of: settings.textColor) { _, _ in
                    guard !themeManager.isApplyingTheme else { return }
                    themeManager.updateCurrentThemeIfNeeded()
                }
        }

        settingsCardRow {
            ColorPicker("背景颜色", selection: $settings.backgroundColor, supportsOpacity: false)
                .lfOnChange(of: settings.backgroundColor) { _, _ in
                    guard !themeManager.isApplyingTheme else { return }
                    Task { @MainActor in
                        themeManager.updateCurrentThemeIfNeeded()
                    }
                }
        }

        settingsCardRow {
            Toggle("使用背景图", isOn: readerBackgroundImageToggleBinding)
        }

        if settings.readerBackgroundImageEnabled {
            settingsCardRow {
                backgroundPhotoPickerRow(hasBackgroundImage: settings.backgroundImage?.isEmpty == false)
            }

            if settings.backgroundImage?.isEmpty == false {
                settingsCardRow(action: {
                    Task { @MainActor in
                        settings.clearBackgroundImageReference()
                        themeManager.updateCurrentThemeIfNeeded()
                    }
                }) {
                    readerSettingsDestructiveRowLabel("移除背景图", systemImage: "trash")
                }
            }
        }

        readerSettingsSectionHeader("纸张背面")

        settingsCardRow(topGap: 2) {
            Toggle("单面模式", isOn: $settings.pageCurlSingleSided)
                .lfOnChange(of: settings.pageCurlSingleSided) { _, _ in
                    guard !themeManager.isApplyingTheme else { return }
                    themeManager.updateCurrentThemeIfNeeded()
                }
        }

        if !settings.pageCurlSingleSided {
            settingsCardRow {
                Toggle("显示背面文字", isOn: $settings.pageCurlBackTextEnabled)
                    .lfOnChange(of: settings.pageCurlBackTextEnabled) { _, _ in
                        guard !themeManager.isApplyingTheme else { return }
                        themeManager.updateCurrentThemeIfNeeded()
                    }
            }

            if settings.pageCurlBackTextEnabled {
                settingsCardRow {
                    menuPickerRow("背面采样", selection: $settings.pageCurlBackSampling)
                }
            }
        }

        readerSettingsSectionFooter(pageBackDescription)
    }

    private func menuPickerRow(_ title: String, selection: Binding<ReadingSettings.PageCurlBackSampling>) -> some View {
        readerSettingsMenuPickerRow(title, selection: selection) {
            ForEach(ReadingSettings.PageCurlBackSampling.allCases, id: \.self) { option in
                Text(option.displayName).tag(option)
            }
        }
        .lfOnChange(of: settings.pageCurlBackSampling) { _, _ in
            guard !themeManager.isApplyingTheme else { return }
            themeManager.updateCurrentThemeIfNeeded()
        }
    }

    private var pageBackDescription: String {
        if settings.pageCurlSingleSided {
            return "仿真翻页使用系统原生单面卷页；深色主题下背面可能偏白。"
        }
        if !settings.pageCurlBackTextEnabled {
            return "仿真翻页背面仅显示主题纸底，零截屏开销，深色模式不发白。"
        }
        return "仿真翻页背面按「\(settings.pageCurlBackSampling.displayName)」采样绘制镜像文字，倍率越低越流畅，越高越清晰。"
    }

    private func backgroundPhotoPickerRow(hasBackgroundImage: Bool) -> some View {
        LFPhotosPicker(selection: $selectedPhotoItem, matching: .images) {
            HStack(spacing: 12) {
                Label(hasBackgroundImage ? "更换背景图" : "选择背景图", systemImage: "photo.badge.plus")
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .lfOnChange(of: selectedPhotoItem) { _, newItem in
            loadSelectedBackgroundPhoto(newItem)
        }
    }

    private var readerBackgroundPreview: some View {
        ZStack(alignment: .topTrailing) {
            VStack(alignment: .leading, spacing: 6) {
                Text(backgroundPreviewSubtitle)
                    .font(.caption)
                    .foregroundStyle(settings.textColor.opacity(0.8))

                Spacer(minLength: 4)

                Text("春风又绿江南岸，明月何时照我还。")
                    .font(settings.textFont)
                    .lineLimit(1)
            }
            .foregroundStyle(settings.textColor)
            .padding(14)

            if settings.backgroundImage != nil {
                Image(systemName: "photo")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .glassEffectCapsuleBackground()
                    .padding(10)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 102)
        .background {
            Group {
                if let bgImage = settings.backgroundUIImage {
                    Image(uiImage: bgImage)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                } else {
                    settings.backgroundColor
                }
            }
            .overlay {
                LinearGradient(
                    colors: [
                        Color.black.opacity(0.05),
                        Color.black.opacity(0.24)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var backgroundPreviewSubtitle: String {
        if settings.isReaderBackgroundImageEffectivelyEnabled {
            return "图片背景"
        }
        if settings.readerBackgroundImageEnabled {
            return "已启用背景图，选择图片后生效"
        }
        if settings.backgroundImage != nil {
            return "纯色背景（已保存背景图）"
        }
        return "纯色背景"
    }

    private var readerBackgroundImageToggleBinding: Binding<Bool> {
        Binding(
            get: { settings.readerBackgroundImageEnabled },
            set: { settings.readerBackgroundImageEnabled = $0 }
        )
    }

    private func loadSelectedBackgroundPhoto(_ newItem: LFPhotosPickerItem?) {
        guard let newItem else { return }
        Task {
            if let data = try? await newItem.loadTransferable(type: Data.self),
               let image = UIImage(data: data) {
                await MainActor.run {
                    settings.setBackgroundImage(image)
                    themeManager.updateCurrentThemeIfNeeded()
                }
            }
            await MainActor.run {
                selectedPhotoItem = nil
            }
        }
    }
}

// MARK: - 主题页分组 4：字体 / 底线 / 间距 / 排版（相邻滑杆合并面板）

@MainActor
private struct ReaderThemeFontAndSpacingSections: View {
    @ObservedObject private var observedCustomFontService = CustomFontService.shared

    @Binding var pushedRoute: ReaderSettingsRoute?
    @ObservedObject private var settings = ReadingSettings.shared

    var body: some View {
        readerSettingsSectionHeader("字体")

        settingsCardRow(topGap: 2, action: { pushedRoute = .fontPicker }) {
            readerSettingsNavigationRowLabel("字体", systemImage: "textformat") {
                Text(CustomFontService.shared.displayName(forFontFamily: settings.fontFamily))
                    .appThemeText(.secondary)
            }
        }

        // 字号 + 字重合并面板
        readerSettingsPanelCard {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("字号")
                            .font(.readerUI(.subheadline).weight(.medium))
                        Spacer()
                        Text("\(Int(settings.fontSize)) pt")
                            .font(.readerUI(.caption).weight(.medium))
                            .appThemeText(.secondary)
                            .monospacedDigit()
                    }
                    Slider(value: $settings.fontSize, in: 10...40, step: 1)
                    Text("春风又绿江南岸，明月何时照我还。")
                        .font(settings.textFont)
                        .foregroundColor(settings.textColor)
                        .lineLimit(1)
                }

                VStack(alignment: .leading, spacing: 6) {
                    let displayValue = Int(readerAdjustmentPercent(settings.fontWeight, range: -0.8...0.62, defaultValue: 0).rounded())
                    HStack {
                        Text("字重")
                            .font(.readerUI(.subheadline).weight(.medium))
                        Spacer()
                        Text("\(readerSignedPercent(displayValue))%")
                            .font(.readerUI(.caption).weight(.medium))
                            .appThemeText(.secondary)
                            .monospacedDigit()
                    }
                    Slider(value: fontWeightAdjustmentBinding, in: -100...100, step: 1)
                }
            }
        }

        // 底线设置：开关与各项独立成行，相邻两个滑杆合并为一个面板
        settingsCardRow(topGap: SettingsCardMetrics.groupTopGap) {
            Toggle("文字底线", isOn: $settings.textUnderlineEnabled)
        }

        if settings.textUnderlineEnabled {
            readerSettingsPanelCard {
                VStack(spacing: 14) {
                    CompactSlider(label: "底线粗细", value: $settings.textUnderlineThicknessPt, range: 0.5...6, step: 0.5, unit: "pt")
                    CompactSlider(label: "距正文", value: $settings.textUnderlineOffsetPt, range: 0...24, step: 0.5, unit: "pt")
                }
            }

            settingsCardRow {
                VStack(alignment: .leading, spacing: 8) {
                    Text("底线模式")
                    Picker("底线模式", selection: $settings.textUnderlineMode) {
                        ForEach(ReadingSettings.TextUnderlineMode.allCases, id: \.self) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                }
            }

            settingsCardRow {
                readerSettingsMenuPickerRow("底线样式", selection: $settings.textUnderlinePattern) {
                    ForEach(ReadingSettings.TextUnderlinePattern.allCases, id: \.self) { pattern in
                        Text(pattern.rawValue).tag(pattern)
                    }
                }
            }

            settingsCardRow {
                Toggle(
                    "独立底线颜色",
                    isOn: Binding(
                        get: { settings.textUnderlineColorHex != nil },
                        set: { enabled in
                            settings.textUnderlineColorHex = enabled ? settings.textColor.toHex() : nil
                        }
                    )
                )
            }

            if let underlineColorHex = settings.textUnderlineColorHex {
                settingsCardRow {
                    ColorPicker(
                        "底线颜色",
                        selection: Binding(
                            get: { Color(hex: underlineColorHex) },
                            set: { settings.textUnderlineColorHex = $0.toHex() }
                        ),
                        supportsOpacity: false
                    )
                }
            }

            readerSettingsSectionFooter("整行：每行拉满；按文字：无文字区域不画线，自动避开图片。")
        }

        readerSettingsSectionHeader("间距与边距")

        // 相邻字/行/段间距滑杆合并为面板 1
        readerSettingsPanelCard(topGap: 2) {
            VStack(spacing: 14) {
                adjustmentSlider("行间距", value: settings.lineSpacing, range: 0...100, defaultValue: 8, binding: lineSpacingAdjustmentBinding)
                adjustmentSlider("段间距", value: settings.paragraphSpacing, range: 0...150, defaultValue: 8, binding: paragraphSpacingAdjustmentBinding)
                adjustmentSlider("字间距", value: settings.letterSpacing, range: -5...30, defaultValue: 0, binding: letterSpacingAdjustmentBinding)
            }
        }

        // 相邻四周边距滑杆合并为面板 2
        readerSettingsPanelCard {
            VStack(spacing: 14) {
                adjustmentSlider("左边距", value: settings.leftPageMargin, range: 0...120, defaultValue: 16, binding: leftPageMarginAdjustmentBinding)
                adjustmentSlider("右边距", value: settings.rightPageMargin, range: 0...120, defaultValue: 16, binding: rightPageMarginAdjustmentBinding)
                adjustmentSlider("上边距", value: settings.topInsetExtra, range: -100...400, defaultValue: 0, binding: topInsetAdjustmentBinding)
                adjustmentSlider("下边距", value: settings.bottomInsetExtra, range: -100...400, defaultValue: 0, binding: bottomInsetAdjustmentBinding)
            }
        }

        readerSettingsSectionHeader("排版")

        settingsCardRow(topGap: 2) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("首行缩进")
                    Spacer()
                    Text("\(settings.textIndent) 字符")
                        .appThemeText(.secondary)
                }
                Picker("首行缩进", selection: $settings.textIndent) {
                    Text("无").tag(0)
                    Text("1字").tag(1)
                    Text("2字").tag(2)
                    Text("3字").tag(3)
                    Text("4字").tag(4)
                }
                .pickerStyle(.segmented)
            }
        }

        settingsCardRow {
            VStack(alignment: .leading, spacing: 8) {
                Text("文字对齐")
                Picker("文字对齐", selection: $settings.textAlignment) {
                    ForEach(ReadingSettings.TextAlignmentMode.allCases, id: \.self) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
            }
        }

        settingsCardRow {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("段落间空行")
                    Spacer()
                    Text("\(settings.paragraphSeparatorLines) 行")
                        .appThemeText(.secondary)
                }
                Picker("段落间空行", selection: $settings.paragraphSeparatorLines) {
                    Text("无").tag(0)
                    Text("1行").tag(1)
                    Text("2行").tag(2)
                    Text("3行").tag(3)
                }
                .pickerStyle(.segmented)
            }
        }
    }

    private func adjustmentSlider(
        _ title: String,
        value: CGFloat,
        range: ClosedRange<CGFloat>,
        defaultValue: CGFloat,
        binding: Binding<CGFloat>
    ) -> some View {
        ReaderDeferredAdjustmentSlider(
            title: title,
            adjustment: readerAdjustmentPercent(value, range: range, defaultValue: defaultValue),
            style: .settingsRow,
            onCommit: { binding.wrappedValue = $0 }
        )
    }

    private var fontWeightAdjustmentBinding: Binding<CGFloat> {
        Binding(
            get: { readerAdjustmentPercent(settings.fontWeight, range: -0.8...0.62, defaultValue: 0) },
            set: { settings.fontWeight = readerValueFromAdjustment($0, range: -0.8...0.62, defaultValue: 0) }
        )
    }

    private var lineSpacingAdjustmentBinding: Binding<CGFloat> {
        Binding(
            get: { readerAdjustmentPercent(settings.lineSpacing, range: 0...100, defaultValue: 8) },
            set: { settings.lineSpacing = readerValueFromAdjustment($0, range: 0...100, defaultValue: 8) }
        )
    }

    private var paragraphSpacingAdjustmentBinding: Binding<CGFloat> {
        Binding(
            get: { readerAdjustmentPercent(settings.paragraphSpacing, range: 0...150, defaultValue: 8) },
            set: { settings.paragraphSpacing = readerValueFromAdjustment($0, range: 0...150, defaultValue: 8) }
        )
    }

    private var letterSpacingAdjustmentBinding: Binding<CGFloat> {
        Binding(
            get: { readerAdjustmentPercent(settings.letterSpacing, range: -5...30, defaultValue: 0) },
            set: { settings.letterSpacing = readerValueFromAdjustment($0, range: -5...30, defaultValue: 0) }
        )
    }

    private var leftPageMarginAdjustmentBinding: Binding<CGFloat> {
        Binding(
            get: { readerAdjustmentPercent(settings.leftPageMargin, range: 0...120, defaultValue: 16) },
            set: { settings.leftPageMargin = readerValueFromAdjustment($0, range: 0...120, defaultValue: 16) }
        )
    }

    private var rightPageMarginAdjustmentBinding: Binding<CGFloat> {
        Binding(
            get: { readerAdjustmentPercent(settings.rightPageMargin, range: 0...120, defaultValue: 16) },
            set: { settings.rightPageMargin = readerValueFromAdjustment($0, range: 0...120, defaultValue: 16) }
        )
    }

    private var topInsetAdjustmentBinding: Binding<CGFloat> {
        Binding(
            get: { readerAdjustmentPercent(settings.topInsetExtra, range: -100...400, defaultValue: 0) },
            set: { settings.topInsetExtra = readerValueFromAdjustment($0, range: -100...400, defaultValue: 0) }
        )
    }

    private var bottomInsetAdjustmentBinding: Binding<CGFloat> {
        Binding(
            get: { readerAdjustmentPercent(settings.bottomInsetExtra, range: -100...400, defaultValue: 0) },
            set: { settings.bottomInsetExtra = readerValueFromAdjustment($0, range: -100...400, defaultValue: 0) }
        )
    }
}

// MARK: - 主题页分组 5：页面元素与主题管理

@MainActor
private struct ReaderThemePageElementsAndActionsSections: View {
    @ObservedObject private var observedCustomFontService = CustomFontService.shared

    @Binding var pushedRoute: ReaderSettingsRoute?
    let onRequestLayoutReset: () -> Void
    let onRequestSaveTheme: () -> Void
    let onRequestExportTheme: () -> Void
    let onRequestImportPreset: () -> Void

    @ObservedObject private var settings = ReadingSettings.shared
    @ObservedObject private var themeManager = ThemeManager.shared

    var body: some View {
        readerSettingsSectionHeader("页面元素")

        settingsCardRow(topGap: 2, action: { pushedRoute = .chapterTitleStyle }) {
            readerSettingsNavigationRowLabel("章节标题样式", systemImage: "textformat.size") {
                Text(settings.activeChapterTitleConfig.isEnabled ? "已启用" : "已关闭")
                    .appThemeText(.secondary)
            }
        }

        settingsCardRow(action: { pushedRoute = .paragraphComment }) {
            readerSettingsNavigationRowLabel("段评与气泡", systemImage: "text.bubble")
        }

        settingsCardRow(action: {
            NotificationCenter.default.post(name: .readerEnterWidgetEditMode, object: nil)
        }) {
            readerSettingsNavigationRowLabel("编辑页眉页脚位置", systemImage: "hand.draw")
        }

        settingsCardRow {
            Toggle(isOn: $settings.widgetUseCustomFont) {
                VStack(alignment: .leading, spacing: 2) {
                    AppThemeSettingsLabel("页眉页脚使用自定义字体", systemImage: "textformat")
                    if settings.widgetUseCustomFont && settings.fontFamily != "System" {
                        Text("当前：\(CustomFontService.shared.displayName(forFontFamily: settings.fontFamily))")
                            .font(.readerUI(.caption))
                            .appThemeText(.secondary)
                    }
                }
            }
        }

        settingsCardRow(action: onRequestLayoutReset) {
            readerSettingsDestructiveRowLabel("恢复页眉页脚默认", systemImage: "arrow.counterclockwise")
        }

        readerSettingsSectionHeader("主题管理")

        settingsCardRow(topGap: 2, action: onRequestSaveTheme) {
            readerSettingsNavigationRowLabel("保存为自定义主题", systemImage: "plus.square.on.square")
        }

        settingsCardRow(action: onRequestExportTheme) {
            readerSettingsNavigationRowLabel("导出当前主题", systemImage: "square.and.arrow.up")
        }

        settingsCardRow(action: onRequestImportPreset) {
            readerSettingsNavigationRowLabel("导入主题包", systemImage: "square.and.arrow.down")
        }

        settingsCardRow(action: {
            themeManager.applyUserSelectedTheme(ReaderTheme.builtInLight[0])
        }) {
            readerSettingsDestructiveRowLabel("恢复默认设置", systemImage: "arrow.counterclockwise")
        }

        readerSettingsSectionFooter("保存、导出时都会将当前所有设置（颜色、字体、间距、布局等）打包为完整主题配置。")
    }
}

// MARK: - 显示设置页（完全对齐设置 Tab 分组卡片风格）

@MainActor
private struct ReaderDisplaySettingsTab: View {
    @Binding var pushedRoute: ReaderSettingsRoute?
    @ObservedObject private var settings = ReadingSettings.shared

    var body: some View {
        List {
            // MARK: 组 1 · 屏幕
            settingsCardRow(topGap: SettingsCardMetrics.groupTopGap) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        AppThemeSettingsLabel("亮度", systemImage: "sun.max")
                        Spacer()
                        Text("\(Int((settings.brightness * 100).rounded()))%")
                            .appThemeText(.secondary)
                            .monospacedDigit()
                    }
                    Slider(value: $settings.brightness, in: 0...1)
                }
            }

            settingsCardRow {
                readerSettingsMenuPickerRow("屏幕常亮", systemImage: "lock.display", selection: $settings.screenAwakeOption) {
                    ForEach(ReadingSettings.ScreenAwakeOption.allCases) { option in
                        Text(option.title).tag(option)
                    }
                }
            }

            settingsCardRow {
                Toggle(isOn: $settings.showStatusBar) {
                    AppThemeSettingsLabel("显示系统状态栏", systemImage: "iphone")
                }
            }

            // MARK: 组 2 · 文字与界面
            settingsCardRow(topGap: SettingsCardMetrics.groupTopGap) {
                Toggle(isOn: $settings.isSimplifiedChinese) {
                    AppThemeSettingsLabel("简体中文", systemImage: "character.book.closed")
                }
            }

            settingsCardRow {
                Toggle(isOn: $settings.readerUIFollowAppFont) {
                    AppThemeSettingsLabel("界面跟随外观主题字体", systemImage: "textformat")
                }
            }

            readerSettingsSectionFooter("界面字体开关会影响目录、设置、搜索和菜单栏。")

            // MARK: 组 3 · 高亮
            settingsCardRow(topGap: SettingsCardMetrics.groupTopGap, action: { pushedRoute = .highlightStudio }) {
                readerSettingsNavigationRowLabel("高亮样式", systemImage: "highlighter") {
                    if settings.highlightLibrary.enabled {
                        Text("\(settings.activeHighlights.styles.count) 个生效")
                            .appThemeText(.secondary)
                    } else {
                        Text("已关闭")
                            .appThemeText(.secondary)
                    }
                }
            }
        }
        .listStyle(.plain)
        .lfScrollContentBackground(.hidden)
        .appThemeText(.primary)
    }
}

// MARK: - 朗读设置页（完全对齐设置 Tab 分组卡片风格）

@MainActor
private struct ReaderSpeechSettingsTab: View {
    @Binding var pushedRoute: ReaderSettingsRoute?

    @ObservedObject private var settings = ReadingSettings.shared
    @StateObject private var readAloudPreferences = ReadAloudPreferences.shared
    @StateObject private var readAloudCoordinator = ReadAloudCoordinator.shared
    @StateObject private var httpTtsSources = HttpTtsSourceRepository.shared

    @AppStorage("ttsPlayerMode") private var ttsPlayerMode = "inline"
    @AppStorage("ttsMixWithOthers") private var ttsMixWithOthers = false

    var body: some View {
        let isHttpMode = readAloudPreferences.selectedHTTPSourceID != nil

        List {
            // MARK: 组 1 · 引擎与播放
            settingsCardRow(topGap: SettingsCardMetrics.groupTopGap, action: { pushedRoute = .ttsSourceManage }) {
                readerSettingsNavigationRowLabel("朗读管理", systemImage: "waveform.circle") {
                    Text("\(httpTtsSources.sources.count) 个")
                        .appThemeText(.secondary)
                }
            }

            settingsCardRow {
                readerSettingsMenuPickerRow("朗读引擎", systemImage: "cpu", selection: Binding(
                    get: { readAloudPreferences.selectedHTTPSourceID.map(String.init) ?? "" },
                    set: { sourceID in
                        if sourceID.isEmpty {
                            readAloudCoordinator.selectEngine(
                                .system(voiceIdentifier: readAloudPreferences.systemVoiceIdentifier)
                            )
                        } else if let id = Int64(sourceID), httpTtsSources.source(id: id) != nil {
                            readAloudCoordinator.selectEngine(.http(sourceID: id))
                        }
                    }
                )) {
                    Text("系统 TTS").tag("")
                    ForEach(httpTtsSources.sources) { source in
                        Text(source.name).tag(String(source.numericId))
                    }
                }
            }

            settingsCardRow {
                readerSettingsMenuPickerRow("朗读时界面", systemImage: "rectangle.inset.filled", selection: $ttsPlayerMode) {
                    Text("文本模式").tag("inline")
                    Text("播放器模式").tag("player")
                }
            }

            settingsCardRow {
                Toggle(isOn: $ttsMixWithOthers) {
                    AppThemeSettingsLabel("与其他应用同时播放", systemImage: "speaker.wave.2")
                }
                .lfOnChange(of: ttsMixWithOthers) { _, _ in
                    Task {
                        do {
                            try await AppAudioPlaybackCoordinator.shared.reconfigureMixing()
                        } catch {
                            DefaultReadAloudErrorPresenter().show(message: error.localizedDescription)
                        }
                    }
                }
            }

            readerSettingsSectionFooter("开启后与其他应用同时播放，关闭后独占音频输出。")

            // MARK: 组 2 · 朗读状态
            settingsCardRow(topGap: SettingsCardMetrics.groupTopGap) {
                HStack(spacing: 12) {
                    AppThemeSettingsLabel("当前状态", systemImage: "dot.radiowaves.left.and.right")
                    Spacer()
                    HStack(spacing: 4) {
                        if readAloudCoordinator.state.isPlaying {
                            Image(systemName: "waveform")
                                .lfVariableColorSymbolEffect()
                                .foregroundColor(.accentColor)
                        }
                        Text(readAloudStateLabel)
                            .appThemeText(.secondary)
                    }
                }
            }

            if readAloudCoordinator.isSpeaking {
                settingsCardRow(action: {
                    readAloudCoordinator.isPaused
                        ? readAloudCoordinator.resume()
                        : readAloudCoordinator.pause()
                }) {
                    AppThemeSettingsLabel(
                        readAloudCoordinator.isPaused ? "继续" : "暂停",
                        systemImage: readAloudCoordinator.isPaused ? "play.fill" : "pause.fill"
                    )
                }
                .lfSensoryFeedback(.impact(flexibility: .soft), trigger: readAloudCoordinator.isPaused)

                settingsCardRow(action: { readAloudCoordinator.stop() }) {
                    readerSettingsDestructiveRowLabel("停止朗读", systemImage: "stop.fill")
                }
            }

            // MARK: 组 3 · 语音与参数
            if isHttpMode {
                ReaderHttpTtsPanel()
            } else {
                ReaderSystemTtsSections()
            }

            // MARK: 组 4 · 朗读高亮
            settingsCardRow(topGap: SettingsCardMetrics.groupTopGap) {
                ColorPicker(selection: $settings.ttsHighlightColorLight, supportsOpacity: false) {
                    AppThemeSettingsLabel("浅色模式高亮色", systemImage: "sun.max")
                }
            }

            settingsCardRow {
                ColorPicker(selection: $settings.ttsHighlightColorDark, supportsOpacity: false) {
                    AppThemeSettingsLabel("深色模式高亮色", systemImage: "moon")
                }
            }

            // MARK: 组 5 · 重置
            settingsCardRow(topGap: SettingsCardMetrics.groupTopGap, action: resetSpeechSettings) {
                readerSettingsDestructiveRowLabel("恢复默认设置", systemImage: "arrow.counterclockwise")
            }
        }
        .listStyle(.plain)
        .lfScrollContentBackground(.hidden)
        .appThemeText(.primary)
    }

    private var readAloudStateLabel: String {
        switch readAloudCoordinator.state {
        case .idle: "未开始"
        case .preparing: "准备中"
        case .playing: "朗读中"
        case .paused: "朗读中(已暂停)"
        case .failed: "朗读失败"
        }
    }

    private func resetSpeechSettings() {
        if readAloudPreferences.selectedHTTPSourceID != nil {
            readAloudPreferences.setHTTPRate(1)
            readAloudPreferences.setHTTPDownloadAhead(5)
            readAloudPreferences.setHTTPTailTrim(milliseconds: 0)
        } else {
            readAloudPreferences.setSystemRate(0.5)
            readAloudPreferences.setSystemPitch(1)
            readAloudPreferences.setSystemQueueAhead(5)
        }
        readAloudCoordinator.settingsDidChange()
    }
}

// MARK: - 在线 TTS 合并参数面板

@MainActor
private struct ReaderHttpTtsPanel: View {
    @StateObject private var readAloudPreferences = ReadAloudPreferences.shared
    @StateObject private var readAloudCoordinator = ReadAloudCoordinator.shared
    @State private var httpRateInputText: String = ""
    @State private var httpAheadInputText: String = ""

    var body: some View {
        readerSettingsPanelCard(topGap: SettingsCardMetrics.groupTopGap) {
            VStack(alignment: .leading, spacing: 14) {
                // 语速
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("朗读速度")
                            .font(.readerUI(.subheadline).weight(.medium))
                        Spacer()
                        TextField("1.0", text: $httpRateInputText)
                            .keyboardType(.decimalPad)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 56)
                            .multilineTextAlignment(.center)
                            .onAppear {
                                httpRateInputText = String(format: "%.1f", readAloudPreferences.httpRate)
                            }
                            .lfOnChange(of: readAloudPreferences.httpRate) { _, newRate in
                                httpRateInputText = String(format: "%.1f", newRate)
                            }
                            .onSubmit { applyHttpRateInput() }
                    }

                    HStack(spacing: 8) {
                        Button(action: { adjustHttpRate(by: -0.1) }) {
                            Image(systemName: "minus.circle.fill")
                                .font(.title3)
                                .foregroundColor(.accentColor)
                        }
                        .buttonStyle(.plain)

                        Slider(
                            value: Binding(
                                get: { Double(readAloudPreferences.httpRate) },
                                set: { updateHTTPRate(Float($0)) }
                            ),
                            in: 0.1...3.0,
                            step: 0.1
                        )

                        Button(action: { adjustHttpRate(by: 0.1) }) {
                            Image(systemName: "plus.circle.fill")
                                .font(.title3)
                                .foregroundColor(.accentColor)
                        }
                        .buttonStyle(.plain)
                    }

                    Text("范围 0.1 - 3.0（作为 speakSpeed 传给 TTS 接口）")
                        .font(.readerUI(.caption))
                        .appThemeText(.secondary)
                }

                // 预加载
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("预加载段落")
                            .font(.readerUI(.subheadline).weight(.medium))
                        Spacer()
                        HStack(spacing: 4) {
                            TextField("5", text: $httpAheadInputText)
                                .keyboardType(.numberPad)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 48)
                                .multilineTextAlignment(.center)
                                .onAppear {
                                    httpAheadInputText = "\(readAloudPreferences.httpDownloadAhead)"
                                }
                                .lfOnChange(of: readAloudPreferences.httpDownloadAhead) { _, n in
                                    httpAheadInputText = "\(n)"
                                }
                                .onSubmit { applyHttpAheadInput() }

                            Text("段")
                                .font(.readerUI(.caption))
                                .appThemeText(.secondary)
                        }
                    }

                    HStack(spacing: 8) {
                        Button(action: {
                            updateHTTPDownloadAhead(readAloudPreferences.httpDownloadAhead - 1)
                        }) {
                            Image(systemName: "minus.circle.fill")
                                .font(.title3)
                                .foregroundColor(.accentColor)
                        }
                        .buttonStyle(.plain)
                        .disabled(readAloudPreferences.httpDownloadAhead <= 1)

                        Slider(
                            value: Binding(
                                get: { Double(readAloudPreferences.httpDownloadAhead) },
                                set: { updateHTTPDownloadAhead(Int($0)) }
                            ),
                            in: 1...20,
                            step: 1
                        )

                        Button(action: {
                            updateHTTPDownloadAhead(readAloudPreferences.httpDownloadAhead + 1)
                        }) {
                            Image(systemName: "plus.circle.fill")
                                .font(.title3)
                                .foregroundColor(.accentColor)
                        }
                        .buttonStyle(.plain)
                        .disabled(readAloudPreferences.httpDownloadAhead >= 20)
                    }

                    Text("范围 1 - 20，预加载更多段落可减少卡顿")
                        .font(.readerUI(.caption))
                        .appThemeText(.secondary)
                }

                // 尾部裁剪
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("裁剪尾部")
                            .font(.readerUI(.subheadline).weight(.medium))
                        Spacer()
                        Text("\(readAloudPreferences.httpTailTrimMilliseconds) ms")
                            .font(.readerUI(.caption).weight(.medium))
                            .appThemeText(.secondary)
                            .monospacedDigit()
                    }

                    HStack(spacing: 8) {
                        Button(action: { updateHTTPTailTrim(readAloudPreferences.httpTailTrimMilliseconds - 50) }) {
                            Image(systemName: "minus.circle.fill")
                                .font(.title3)
                                .foregroundColor(.accentColor)
                        }
                        .buttonStyle(.plain)
                        .disabled(readAloudPreferences.httpTailTrimMilliseconds <= 0)

                        Slider(
                            value: Binding(
                                get: { Double(readAloudPreferences.httpTailTrimMilliseconds) },
                                set: { updateHTTPTailTrim(Int($0)) }
                            ),
                            in: 0...500,
                            step: 50
                        )

                        Button(action: { updateHTTPTailTrim(readAloudPreferences.httpTailTrimMilliseconds + 50) }) {
                            Image(systemName: "plus.circle.fill")
                                .font(.title3)
                                .foregroundColor(.accentColor)
                        }
                        .buttonStyle(.plain)
                        .disabled(readAloudPreferences.httpTailTrimMilliseconds >= 500)
                    }

                    Text("裁剪每段音频尾部静音，减少段落间停顿（0 = 关闭）")
                        .font(.readerUI(.caption))
                        .appThemeText(.secondary)
                }
            }
        }
    }

    private func applyHttpRateInput() {
        if let value = Float(httpRateInputText) {
            updateHTTPRate(value)
        }
        httpRateInputText = String(format: "%.1f", readAloudPreferences.httpRate)
    }

    private func adjustHttpRate(by delta: Float) {
        updateHTTPRate(readAloudPreferences.httpRate + delta)
    }

    private func applyHttpAheadInput() {
        if let value = Int(httpAheadInputText) {
            updateHTTPDownloadAhead(value)
        }
        httpAheadInputText = "\(readAloudPreferences.httpDownloadAhead)"
    }

    private func updateHTTPRate(_ value: Float) {
        readAloudPreferences.setHTTPRate(value)
        readAloudCoordinator.settingsDidChange()
    }

    private func updateHTTPDownloadAhead(_ value: Int) {
        readAloudPreferences.setHTTPDownloadAhead(value)
        readAloudCoordinator.settingsDidChange()
    }

    private func updateHTTPTailTrim(_ value: Int) {
        readAloudPreferences.setHTTPTailTrim(milliseconds: value)
        readAloudCoordinator.settingsDidChange()
    }
}

// MARK: - 系统 TTS：语音行 + 合并参数面板

@MainActor
private struct ReaderSystemTtsSections: View {
    @StateObject private var readAloudPreferences = ReadAloudPreferences.shared
    @StateObject private var readAloudCoordinator = ReadAloudCoordinator.shared
    @State private var rateInputText: String = ""
    @State private var pitchInputText: String = ""
    @State private var queueAheadInputText: String = ""

    var body: some View {
        settingsCardRow(topGap: SettingsCardMetrics.groupTopGap) {
            readerSettingsMenuPickerRow("朗读语音", systemImage: "person.wave.2", selection: Binding(
                get: { readAloudPreferences.systemVoiceIdentifier },
                set: { readAloudCoordinator.selectEngine(.system(voiceIdentifier: $0)) }
            )) {
                ForEach(readAloudPreferences.availableSystemVoices) { voice in
                    Text(readAloudPreferences.voiceDisplayName(voice))
                        .tag(voice.id)
                }
            }
        }

        readerSettingsPanelCard {
            VStack(alignment: .leading, spacing: 14) {
                // 朗读速度
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("朗读速度")
                            .font(.readerUI(.subheadline).weight(.medium))
                        Spacer()
                        HStack(spacing: 4) {
                            TextField("1.0", text: $rateInputText)
                                .keyboardType(.decimalPad)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 56)
                                .multilineTextAlignment(.center)
                                .onAppear {
                                    rateInputText = String(format: "%.1f", rateToMultiplier(readAloudPreferences.systemRate))
                                }
                                .lfOnChange(of: readAloudPreferences.systemRate) { _, newRate in
                                    rateInputText = String(format: "%.1f", rateToMultiplier(newRate))
                                }
                                .onSubmit { applyRateInput() }

                            Text("x")
                                .font(.readerUI(.caption))
                                .appThemeText(.secondary)
                        }
                    }

                    HStack(spacing: 8) {
                        Button(action: { adjustRate(by: -0.1) }) {
                            Image(systemName: "minus.circle.fill")
                                .font(.title3)
                                .foregroundColor(.accentColor)
                        }
                        .buttonStyle(.plain)

                        Slider(
                            value: Binding(
                                get: { Double(rateToMultiplier(readAloudPreferences.systemRate)) },
                                set: { updateSystemRate(multiplierToRate(Float($0))) }
                            ),
                            in: 0.5...5.0,
                            step: 0.1
                        )

                        Button(action: { adjustRate(by: 0.1) }) {
                            Image(systemName: "plus.circle.fill")
                                .font(.title3)
                                .foregroundColor(.accentColor)
                        }
                        .buttonStyle(.plain)
                    }

                    Text("范围 0.5x - 5.0x")
                        .font(.readerUI(.caption))
                        .appThemeText(.secondary)
                }

                // 音调
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("音调")
                            .font(.readerUI(.subheadline).weight(.medium))
                        Spacer()
                        TextField("1.0", text: $pitchInputText)
                            .keyboardType(.decimalPad)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 56)
                            .multilineTextAlignment(.center)
                            .onAppear {
                                pitchInputText = String(format: "%.1f", readAloudPreferences.systemPitch)
                            }
                            .lfOnChange(of: readAloudPreferences.systemPitch) { _, newPitch in
                                pitchInputText = String(format: "%.1f", newPitch)
                            }
                            .onSubmit { applyPitchInput() }
                    }

                    HStack(spacing: 8) {
                        Button(action: { adjustPitch(by: -0.1) }) {
                            Image(systemName: "minus.circle.fill")
                                .font(.title3)
                                .foregroundColor(.accentColor)
                        }
                        .buttonStyle(.plain)

                        Slider(
                            value: Binding(
                                get: { Double(readAloudPreferences.systemPitch) },
                                set: { updateSystemPitch(Float($0)) }
                            ),
                            in: 0.5...2.0,
                            step: 0.1
                        )

                        Button(action: { adjustPitch(by: 0.1) }) {
                            Image(systemName: "plus.circle.fill")
                                .font(.title3)
                                .foregroundColor(.accentColor)
                        }
                        .buttonStyle(.plain)
                    }

                    Text("范围 0.5 - 2.0（0.5 = 低沉，1.0 = 正常，2.0 = 高亮）")
                        .font(.readerUI(.caption))
                        .appThemeText(.secondary)
                }

                // 预加载段落
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("预加载段落")
                            .font(.readerUI(.subheadline).weight(.medium))
                        Spacer()
                        HStack(spacing: 4) {
                            TextField("5", text: $queueAheadInputText)
                                .keyboardType(.numberPad)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 48)
                                .multilineTextAlignment(.center)
                                .onAppear {
                                    queueAheadInputText = "\(readAloudPreferences.systemQueueAhead)"
                                }
                                .lfOnChange(of: readAloudPreferences.systemQueueAhead) { _, newCount in
                                    queueAheadInputText = "\(newCount)"
                                }
                                .onSubmit { applyQueueAheadInput() }

                            Text("段")
                                .font(.readerUI(.caption))
                                .appThemeText(.secondary)
                        }
                    }

                    HStack(spacing: 8) {
                        Button(action: {
                            updateSystemQueueAhead(readAloudPreferences.systemQueueAhead - 1)
                        }) {
                            Image(systemName: "minus.circle.fill")
                                .font(.title3)
                                .foregroundColor(.accentColor)
                        }
                        .buttonStyle(.plain)
                        .disabled(readAloudPreferences.systemQueueAhead <= 1)

                        Slider(
                            value: Binding(
                                get: { Double(readAloudPreferences.systemQueueAhead) },
                                set: { updateSystemQueueAhead(Int($0)) }
                            ),
                            in: 1...10,
                            step: 1
                        )

                        Button(action: {
                            updateSystemQueueAhead(readAloudPreferences.systemQueueAhead + 1)
                        }) {
                            Image(systemName: "plus.circle.fill")
                                .font(.title3)
                                .foregroundColor(.accentColor)
                        }
                        .buttonStyle(.plain)
                        .disabled(readAloudPreferences.systemQueueAhead >= 10)
                    }

                    Text("范围 1 - 10，预加载更多段落可减少卡顿")
                        .font(.readerUI(.caption))
                        .appThemeText(.secondary)
                }
            }
        }
    }

    private func rateToMultiplier(_ rate: Float) -> Float {
        systemTtsRateToMultiplier(rate)
    }

    private func multiplierToRate(_ multiplier: Float) -> Float {
        systemTtsMultiplierToRate(multiplier)
    }

    private func applyRateInput() {
        if let value = Float(rateInputText) {
            let clamped = max(0.5, min(5.0, value))
            updateSystemRate(multiplierToRate(clamped))
            rateInputText = String(format: "%.1f", clamped)
        } else {
            rateInputText = String(format: "%.1f", rateToMultiplier(readAloudPreferences.systemRate))
        }
    }

    private func adjustRate(by delta: Float) {
        let currentMultiplier = rateToMultiplier(readAloudPreferences.systemRate)
        let newMultiplier = max(0.5, min(5.0, currentMultiplier + delta))
        updateSystemRate(multiplierToRate(newMultiplier))
    }

    private func applyPitchInput() {
        if let value = Float(pitchInputText) {
            let clamped = max(0.5, min(2.0, value))
            updateSystemPitch(clamped)
            pitchInputText = String(format: "%.1f", clamped)
        } else {
            pitchInputText = String(format: "%.1f", readAloudPreferences.systemPitch)
        }
    }

    private func adjustPitch(by delta: Float) {
        let newPitch = max(0.5, min(2.0, readAloudPreferences.systemPitch + delta))
        updateSystemPitch(newPitch)
    }

    private func applyQueueAheadInput() {
        if let value = Int(queueAheadInputText) {
            let clamped = max(1, min(10, value))
            updateSystemQueueAhead(clamped)
            queueAheadInputText = "\(clamped)"
        } else {
            queueAheadInputText = "\(readAloudPreferences.systemQueueAhead)"
        }
    }

    private func updateSystemRate(_ value: Float) {
        readAloudPreferences.setSystemRate(value)
        readAloudCoordinator.settingsDidChange()
    }

    private func updateSystemPitch(_ value: Float) {
        readAloudPreferences.setSystemPitch(value)
        readAloudCoordinator.settingsDidChange()
    }

    private func updateSystemQueueAhead(_ value: Int) {
        readAloudPreferences.setSystemQueueAhead(value)
        readAloudCoordinator.settingsDidChange()
    }
}

struct ReaderDeferredAdjustmentSlider: View {
    enum Style {
        case plain
        case settingsRow
    }

    let title: String
    let adjustment: CGFloat
    let style: Style
    let onCommit: (CGFloat) -> Void

    @State private var draftAdjustment: CGFloat?

    private var displayAdjustment: CGFloat {
        draftAdjustment ?? adjustment
    }

    var body: some View {
        VStack(alignment: .leading, spacing: style == .plain ? nil : 2) {
            switch style {
            case .plain:
                Text("\(title): \(signedPercent(Int(displayAdjustment.rounded())))%")

            case .settingsRow:
                HStack {
                    Text(title)
                        .font(.readerUI(.subheadline).weight(.medium))
                        .appThemeText(.primary)
                    Spacer()
                    Text("\(signedPercent(Int(displayAdjustment.rounded())))%")
                        .font(.readerUI(.caption).weight(.medium))
                        .appThemeText(.secondary)
                        .monospacedDigit()
                }
            }

            Slider(
                value: Binding(
                    get: { displayAdjustment },
                    set: { draftAdjustment = min(max($0, -100), 100) }
                ),
                in: -100...100,
                step: 1,
                onEditingChanged: handleEditingChanged
            )
            .tint(style == .plain ? nil : .accentColor)
        }
    }

    private func handleEditingChanged(_ editing: Bool) {
        if editing {
            draftAdjustment = displayAdjustment
            return
        }

        let committedAdjustment = displayAdjustment
        draftAdjustment = nil
        onCommit(committedAdjustment)
    }

    private func signedPercent(_ value: Int) -> String {
        value > 0 ? "+\(value)" : "\(value)"
    }
}
