import SwiftUI
import UniformTypeIdentifiers
import WebKit

// MARK: - 章节标题样式设置（独立二级页面）

struct ChapterTitleStyleSettingsView: View {
    @ObservedObject private var observedCustomFontService = CustomFontService.shared

    @ObservedObject var settings: ReadingSettings
    @Environment(\.colorScheme) private var colorScheme
    @State private var showFileImporter = false
    @State private var showSavePresetAlert = false
    @State private var showRenamePresetAlert = false
    @State private var showDeletePresetAlert = false
    @State private var presetNameDraft = ""
    @State private var presetToRename: ReadingSettings.ChapterTitlePreset?
    @State private var presetToDelete: ReadingSettings.ChapterTitlePreset?
    @State private var editingAppearance: TitleAppearance = .light
    @State private var styleFileError: String?

    private enum TitleAppearance: String, CaseIterable, Identifiable {
        case light = "浅色"
        case dark = "深色"

        var id: String { rawValue }
        var isDark: Bool { self == .dark }
    }

    var body: some View {
        List {
            Section {
                Toggle("显示章节标题", isOn: $settings.chapterTitleConfig.isEnabled)
                    .font(.readerUI(.subheadline))
            }
            .glassListMultiRowSection()

            if settings.chapterTitleConfig.isEnabled {
                if !settings.isChapterTitleCSSEffectivelyEnabled {
                    nativeStyleSection
                }

                Section {
                    Toggle("高级 CSS 样式", isOn: Binding(
                        get: { settings.isChapterTitleCSSEffectivelyEnabled },
                        set: { newValue in
                            settings.chapterTitleConfig.useHTMLMode = newValue
                            if newValue {
                                ensureCurrentCSSConfigInitialized()
                            }
                            invalidateChapterTitleRender()
                        }
                    ))
                    .font(.readerUI(.subheadline))
                } footer: {
                    Text(chapterTitleCSSStatusText)
                }
                .glassListMultiRowSection()

                if shouldShowCSSConfiguration {
                    Section {
                        presetGrid
                    } header: {
                        Text("选择预设")
                    } footer: {
                        Text("自动适配浅色和深色。选好后可继续微调。")
                    }
                    .glassListMultiRowSection()

                    Section {
                        if settings.chapterTitleCustomPresets.isEmpty {
                            Text("调好后点「存为我的预设」保存")
                                .font(.readerUI(.caption))
                                .appThemeText(.secondary)
                                .padding(.vertical, 4)
                        } else {
                            ForEach(settings.chapterTitleCustomPresets) { preset in
                                customPresetRow(preset)
                            }
                        }
                    } header: {
                        Text("我的预设")
                    }
                    .glassListMultiRowSection()

                    Section {
                        Picker("", selection: $editingAppearance) {
                            Label("浅色", systemImage: "sun.max.fill").tag(TitleAppearance.light)
                            Label("深色", systemImage: "moon.fill").tag(TitleAppearance.dark)
                        }
                        .pickerStyle(.segmented)
                        .lfOnChange(of: editingAppearance) {
                            ensureCurrentCSSConfigInitialized()
                        }

                        ZStack {
                            RoundedRectangle(cornerRadius: 14)
                                .fill(previewBackgroundColor)

                            ChapterTitlePreviewView(
                                titleConfig: previewTitleConfig,
                                fontFamily: settings.fontFamily
                            )
                            .id("preview_\(editingAppearance.rawValue)")
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                        }
                        .overlay(
                            RoundedRectangle(cornerRadius: 14)
                                .stroke(Color.secondary.opacity(0.12), lineWidth: 1)
                        )
                        .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                    } header: {
                        Text("预览")
                    } footer: {
                        Text("切换浅色/深色查看和微调对应模板。")
                    }
                    .glassListMultiRowSection()

                    Section {
                        CompactSlider(label: "上方间距", value: cssConfigBinding(\.topSpacing), range: 0...160, step: 2, unit: "pt")

                        CompactSlider(label: "与正文间距", value: cssConfigBinding(\.bottomSpacing), range: 0...160, step: 2, unit: "pt")

                        Toggle(
                            "跟随阅读字体",
                            isOn: Binding(
                                get: { currentCSSConfig.useCustomFont },
                                set: { newValue in
                                    updateCurrentCSSConfig { $0.useCustomFont = newValue }
                                    invalidateChapterTitleRender()
                                }
                            )
                        )

                        if currentCSSConfig.useCustomFont {
                            Text("当前：\(CustomFontService.shared.displayName(forFontFamily: settings.fontFamily))")
                                .font(.readerUI(.caption))
                                .appThemeText(.secondary)
                        }

                        NavigationLink {
                            ChapterTitleFontPickerView(
                                selectedFont: Binding(
                                    get: { currentCSSConfig.chapterNumberFont },
                                    set: { newValue in
                                        updateCurrentCSSConfig { $0.chapterNumberFont = newValue }
                                        invalidateChapterTitleRender()
                                    }
                                ),
                                readingFont: settings.fontFamily
                            )
                        } label: {
                            HStack {
                                Text("章节数字体")
                                Spacer()
                                Text(chapterFontDisplayName(currentCSSConfig.chapterNumberFont))
                                    .appThemeText(.secondary)
                                    .font(.readerUI(.caption))
                            }
                        }

                        NavigationLink {
                            ChapterTitleFontPickerView(
                                selectedFont: Binding(
                                    get: { currentCSSConfig.chapterNameFont },
                                    set: { newValue in
                                        updateCurrentCSSConfig { $0.chapterNameFont = newValue }
                                        invalidateChapterTitleRender()
                                    }
                                ),
                                readingFont: settings.fontFamily
                            )
                        } label: {
                            HStack {
                                Text("章节名字体")
                                Spacer()
                                Text(chapterFontDisplayName(currentCSSConfig.chapterNameFont))
                                    .appThemeText(.secondary)
                                    .font(.readerUI(.caption))
                            }
                        }

                        NavigationLink {
                            ChapterNumberRegexEditorView(
                                regex: Binding(
                                    get: { currentCSSConfig.chapterNumberRegex },
                                    set: { newValue in
                                        updateCurrentCSSConfig { $0.chapterNumberRegex = newValue }
                                        invalidateChapterTitleRender()
                                    }
                                )
                            )
                        } label: {
                            HStack {
                                Text("章节数提取正则")
                                Spacer()
                                Text(Self.regexPreview(
                                    currentCSSConfig.chapterNumberRegex,
                                    sample: "第一章 江湖夜雨"
                                ))
                                .appThemeText(.secondary)
                                .font(.readerUI(.caption))
                                .lineLimit(1)
                            }
                        }
                    } header: {
                        Text("布局（\(editingAppearance.rawValue)）")
                    }
                    .glassListMultiRowSection()

                    Section {
                        NavigationLink {
                            ChapterTitleDesignerView(
                                initialConfig: currentCSSConfig,
                                appearanceName: editingAppearance.rawValue
                            ) { payload in
                                applyDesignerPayload(payload)
                            }
                        } label: {
                            HStack {
                                Label("打开可视化设计器", systemImage: "slider.horizontal.3")
                                    .font(.readerUI(.subheadline).weight(.medium))
                                Spacer()
                                Text("\(Int(currentCSSConfig.htmlHeight))pt")
                                    .font(.readerUI(.caption))
                                    .appThemeText(.secondary)
                            }
                        }

                        NavigationLink {
                            ChapterTitleHTMLEditorView(config: currentCSSConfigBinding) {
                                refreshCurrentConfigAssetIds()
                                invalidateChapterTitleRender()
                            }
                        } label: {
                            HStack {
                                Label("编辑 \(editingAppearance.rawValue) 模板", systemImage: "chevron.left.forwardslash.chevron.right")
                                    .font(.readerUI(.subheadline))
                                Spacer()
                                Text("\(currentCSSConfig.htmlTemplate.count) 字符")
                                    .font(.readerUI(.caption))
                                    .appThemeText(.secondary)
                            }
                        }

                        Button {
                            beginSaveCurrentPreset()
                        } label: {
                            Label("存为我的预设", systemImage: "square.and.arrow.down.on.square")
                                .font(.readerUI(.subheadline))
                        }

                        Button {
                            showFileImporter = true
                        } label: {
                            Label("从文件导入样式", systemImage: "square.and.arrow.down")
                                .font(.readerUI(.subheadline))
                        }

                        Button {
                            exportStyles()
                        } label: {
                            Label("导出样式文件", systemImage: "square.and.arrow.up")
                                .font(.readerUI(.subheadline))
                        }

                        Button {
                            let preset = ChapterTitleHTMLRenderer.presetTemplates[0]
                            applyBuiltInPreset(preset)
                        } label: {
                            Label("恢复官方默认", systemImage: "arrow.counterclockwise")
                                .font(.readerUI(.subheadline))
                        }
                    } header: {
                        Text("操作")
                    }
                    .glassListMultiRowSection()
                }
            }
        }
        .glassSettingsListStyle()
        .navigationTitle("章节标题样式")
        .navigationBarTitleDisplayMode(.inline)
        .settingsTextInputAlert(
            "存为我的预设", isPresented: $showSavePresetAlert,
            text: $presetNameDraft, placeholder: "预设名称", confirmTitle: "保存",
            message: "同时保存浅色和深色模板，后面可以一键套用。",
            onConfirm: saveCurrentPreset,
            onCancel: { presetNameDraft = "" }
        )
        .settingsTextInputAlert(
            "重命名预设", isPresented: $showRenamePresetAlert,
            text: $presetNameDraft, placeholder: "预设名称", confirmTitle: "保存",
            onConfirm: renamePreset,
            onCancel: {
                presetToRename = nil
                presetNameDraft = ""
            }
        )
        .alert("删除预设", isPresented: $showDeletePresetAlert, presenting: presetToDelete) { preset in
            Button("删除", role: .destructive) {
                settings.chapterTitleCustomPresets.removeAll { $0.id == preset.id }
                presetToDelete = nil
            }
            Button("取消", role: .cancel) { presetToDelete = nil }
        } message: { preset in
            Text("确定删除「\(preset.name)」吗？")
        }
        .alert("样式文件错误", isPresented: Binding(
            get: { styleFileError != nil },
            set: { if !$0 { styleFileError = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(styleFileError ?? "")
        }
        .copiedFileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: [.qiChapterTitleStyle, .plainText, .json, .data],
            allowsMultipleSelection: false
        ) { result in
            handleFileImport(result)
        }
        .onAppear {
            editingAppearance = settings.isDarkMode ? .dark : .light
            ensureCurrentCSSConfigInitialized()
        }
    }

    // MARK: - 原生标题样式

    private var nativeStyleSection: some View {
        Section {
            CompactSlider(label: "字号", value: $settings.chapterTitleConfig.fontSize, range: 14...40, step: 1, unit: "pt")

            Picker("字重", selection: $settings.chapterTitleConfig.fontWeight) {
                Text("常规").tag("regular")
                Text("中等").tag("medium")
                Text("半粗").tag("semibold")
                Text("粗体").tag("bold")
            }
            .font(.readerUI(.subheadline))

            Picker("对齐", selection: $settings.chapterTitleConfig.alignment) {
                Text("左对齐").tag("left")
                Text("居中").tag("center")
                Text("右对齐").tag("right")
            }
            .pickerStyle(.segmented)

            CompactSlider(label: "上方间距", value: $settings.chapterTitleConfig.topSpacing, range: 0...160, step: 2, unit: "pt")
            CompactSlider(label: "下方间距", value: $settings.chapterTitleConfig.bottomSpacing, range: 0...160, step: 2, unit: "pt")

            Toggle("显示完整标题", isOn: $settings.chapterTitleConfig.showFullTitle)
                .font(.readerUI(.subheadline))

            if !settings.chapterTitleConfig.showFullTitle {
                Stepper("最大行数: \(settings.chapterTitleConfig.maxLines)", value: $settings.chapterTitleConfig.maxLines, in: 1...5)
                    .font(.readerUI(.subheadline))
            }
        } header: {
            Text("标题样式")
        }
        .glassListMultiRowSection()
    }

    private var presetGrid: some View {
        VStack(spacing: 0) {
            ForEach(Array(ChapterTitleHTMLRenderer.presetTemplates.enumerated()), id: \.offset) { _, preset in
                builtInPresetRow(preset: preset)
            }
        }
    }

    private func builtInPresetRow(preset: (name: String, icon: String, template: String, darkTemplate: String)) -> some View {
        let match = presetMatchState(lightTemplate: preset.template, darkTemplate: preset.darkTemplate, useCustomFont: false)
        let isActive = match == .both
        return Button {
            applyBuiltInPreset(preset)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: preset.icon)
                    .font(.system(size: 16))
                    .foregroundColor(isActive ? .accentColor : .secondary)
                    .frame(width: 24)

                Text(preset.name)
                    .font(.readerUI(.subheadline).weight(.medium))
                    .appThemeText(.primary)
                    .lineLimit(1)

                Spacer()

                if isActive {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 16))
                        .foregroundColor(.accentColor)
                }
            }
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func customPresetRow(_ preset: ReadingSettings.ChapterTitlePreset) -> some View {
        let match = presetMatchState(lightTemplate: preset.template, darkTemplate: preset.darkTemplate, useCustomFont: preset.useCustomFont)
        let isActive = match == .both || (preset.darkTemplate == nil && match == .lightOnly)

        return HStack(spacing: 12) {
            Button {
                applyCustomPreset(preset)
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(preset.name)
                            .font(.readerUI(.subheadline).weight(.medium))
                            .appThemeText(.primary)
                            .lineLimit(1)
                        if isActive {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 12))
                                .foregroundColor(.accentColor)
                        }
                    }

                    Text((preset.darkTemplate != nil || preset.darkConfig != nil) ? "浅色+深色" : "仅浅色模板")
                        .font(.readerUI(.caption2))
                        .appThemeText(.secondary, opacity: 0.7)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Menu {
                Button("应用") {
                    applyCustomPreset(preset)
                }
                Button("用当前样式覆盖") {
                    overwriteCustomPreset(preset)
                }
                Divider()
                Button("复制一份") {
                    duplicatePreset(preset)
                }
                Button("重命名") {
                    presetToRename = preset
                    presetNameDraft = preset.name
                    showRenamePresetAlert = true
                }
                Button("删除", role: .destructive) {
                    presetToDelete = preset
                    showDeletePresetAlert = true
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 20))
                    .appThemeText(.secondary)
                    .frame(width: 28, height: 28)
            }
        }
        .padding(.vertical, 2)
        .padding(.horizontal, 10)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(cardBackgroundColor(tint: .accentColor, isActive: isActive))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(cardBorderColor(tint: .accentColor, isActive: isActive), lineWidth: isActive ? 2 : 1)
        )
    }

    private func cardBackgroundColor(tint: Color, isActive: Bool) -> Color {
        if isActive {
            return tint
        }
        return colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.04)
    }

    private func cardBorderColor(tint: Color, isActive: Bool) -> Color {
        if isActive {
            return tint
        }
        return colorScheme == .dark ? Color.white.opacity(0.10) : Color.black.opacity(0.06)
    }

    private enum PresetMatch {
        case none, lightOnly, darkOnly, both
    }

    private func presetMatchState(lightTemplate: String, darkTemplate: String?, useCustomFont: Bool? = nil) -> PresetMatch {
        let lt = normalizedTemplate(lightTemplate)
        let dt = normalizedTemplate(darkTemplate ?? lightTemplate)
        let lightConfig = settings.chapterTitleConfig
        let darkConfig = settings.darkChapterTitleConfig
        let lightMatch = normalizedTemplate(lightConfig.htmlTemplate) == lt
            && (useCustomFont == nil || lightConfig.useCustomFont == (useCustomFont ?? false))
        let darkMatch = normalizedTemplate(darkConfig.htmlTemplate) == dt
            && (useCustomFont == nil || darkConfig.useCustomFont == (useCustomFont ?? false))
        switch (lightMatch, darkMatch) {
        case (true, true): return .both
        case (true, false): return .lightOnly
        case (false, true): return .darkOnly
        case (false, false): return .none
        }
    }

    private var activeBuiltInPreset: (name: String, icon: String, template: String, darkTemplate: String)? {
        ChapterTitleHTMLRenderer.presetTemplates.first { preset in
            let template = editingAppearance.isDark ? preset.darkTemplate : preset.template
            return matchesCurrent(template: template, useCustomFont: false)
        }
    }

    private var activeCustomPreset: ReadingSettings.ChapterTitlePreset? {
        settings.chapterTitleCustomPresets.first { preset in
            let template = editingAppearance.isDark ? (preset.darkTemplate ?? preset.template) : preset.template
            return matchesCurrent(template: template, useCustomFont: preset.useCustomFont)
        }
    }

    private var currentExportStyleName: String {
        if let preset = activeCustomPreset {
            return preset.name
        }
        if let preset = activeBuiltInPreset {
            return preset.name
        }
        return "章节标题样式"
    }

    private var shouldShowCSSConfiguration: Bool {
        settings.chapterTitleConfig.useHTMLMode
    }

    private var chapterTitleCSSStatusText: String {
        return "开启后使用 HTML/CSS 模板渲染章节标题，支持自定义排版和样式。"
    }

    private var previewBackgroundColor: Color {
        editingAppearance.isDark ? Color(hex: "1C1C1E") : Color.white
    }

    private func beginSaveCurrentPreset() {
        if let preset = activeCustomPreset {
            presetNameDraft = preset.name
        } else if let preset = activeBuiltInPreset {
            presetNameDraft = makeUniquePresetName(from: "\(preset.name) 副本")
        } else {
            presetNameDraft = makeUniquePresetName(from: "我的标题样式")
        }
        showSavePresetAlert = true
    }

    private func saveCurrentPreset() {
        let name = normalizedName(presetNameDraft)
        guard !name.isEmpty else { return }

        let preset = ReadingSettings.ChapterTitlePreset(
            name: makeUniquePresetName(from: name),
            template: settings.chapterTitleConfig.htmlTemplate,
            darkTemplate: settings.darkChapterTitleConfig.htmlTemplate,
            useCustomFont: settings.chapterTitleConfig.useCustomFont,
            lightConfig: settings.chapterTitleConfig,
            darkConfig: normalizedDarkChapterTitleConfig()
        )
        settings.chapterTitleCustomPresets.insert(preset, at: 0)
        presetNameDraft = ""
    }

    private func renamePreset() {
        guard let preset = presetToRename,
              let index = settings.chapterTitleCustomPresets.firstIndex(where: { $0.id == preset.id }) else {
            presetToRename = nil
            return
        }

        let name = normalizedName(presetNameDraft)
        guard !name.isEmpty else { return }

        settings.chapterTitleCustomPresets[index].name = makeUniquePresetName(from: name, excluding: preset.id)
        presetToRename = nil
        presetNameDraft = ""
    }

    private func duplicatePreset(_ preset: ReadingSettings.ChapterTitlePreset) {
        let copy = ReadingSettings.ChapterTitlePreset(
            name: makeUniquePresetName(from: "\(preset.name) 副本"),
            template: preset.template,
            darkTemplate: preset.darkTemplate,
            height: preset.height,
            useCustomFont: preset.useCustomFont,
            lightConfig: preset.lightConfig,
            darkConfig: preset.darkConfig
        )
        settings.chapterTitleCustomPresets.insert(copy, at: 0)
    }

    private func overwriteCustomPreset(_ preset: ReadingSettings.ChapterTitlePreset) {
        guard let index = settings.chapterTitleCustomPresets.firstIndex(where: { $0.id == preset.id }) else { return }
        settings.chapterTitleCustomPresets[index].template = settings.chapterTitleConfig.htmlTemplate
        settings.chapterTitleCustomPresets[index].darkTemplate = settings.darkChapterTitleConfig.htmlTemplate
        settings.chapterTitleCustomPresets[index].useCustomFont = settings.chapterTitleConfig.useCustomFont
        settings.chapterTitleCustomPresets[index].lightConfig = settings.chapterTitleConfig
        settings.chapterTitleCustomPresets[index].darkConfig = normalizedDarkChapterTitleConfig()
    }

    private func applyBuiltInPreset(_ preset: (name: String, icon: String, template: String, darkTemplate: String)) {
        settings.chapterTitleConfig.htmlTemplate = preset.template
        settings.darkChapterTitleConfig.htmlTemplate = preset.darkTemplate
        settings.chapterTitleConfig.designerProjectJSON = ""
        settings.darkChapterTitleConfig.designerProjectJSON = ""
        settings.chapterTitleConfig.assetIds = []
        settings.darkChapterTitleConfig.assetIds = []
        invalidateChapterTitleRender()
    }

    private func exportStyles() {
        do {
            let tempURL = try ChapterTitleStyleFileService.exportFile(
                styleName: currentExportStyleName,
                light: settings.chapterTitleConfig,
                dark: normalizedDarkChapterTitleConfig()
            )
            let activityVC = UIActivityViewController(activityItems: [tempURL], applicationActivities: nil)
            guard let windowScene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
                  let rootVC = windowScene.windows.first?.rootViewController else { return }
            var topVC = rootVC
            while let presented = topVC.presentedViewController {
                topVC = presented
            }
            activityVC.popoverPresentationController?.sourceView = topVC.view
            topVC.present(activityVC, animated: true)
        } catch {
            styleFileError = error.localizedDescription
        }
    }

    private func applyCustomPreset(_ preset: ReadingSettings.ChapterTitlePreset) {
        if let config = preset.lightConfig {
            settings.chapterTitleConfig = refreshedPresetConfig(
                config,
                preservingUseHTMLMode: settings.chapterTitleConfig.useHTMLMode
            )
        } else {
            settings.chapterTitleConfig.htmlTemplate = preset.template
            settings.chapterTitleConfig.useCustomFont = preset.useCustomFont
            settings.chapterTitleConfig.designerProjectJSON = ""
            settings.chapterTitleConfig.assetIds = ChapterTitleAssetManager.extractAssetIDs(from: preset.template)
        }
        if let config = preset.darkConfig {
            settings.darkChapterTitleConfig = refreshedPresetConfig(
                config,
                preservingUseHTMLMode: settings.chapterTitleConfig.useHTMLMode
            )
        } else if let darkTemplate = preset.darkTemplate {
            settings.darkChapterTitleConfig.htmlTemplate = darkTemplate
            settings.darkChapterTitleConfig.useCustomFont = preset.useCustomFont
            settings.darkChapterTitleConfig.designerProjectJSON = ""
            settings.darkChapterTitleConfig.assetIds = ChapterTitleAssetManager.extractAssetIDs(from: darkTemplate)
        } else {
            settings.darkChapterTitleConfig = refreshedPresetConfig(
                settings.chapterTitleConfig,
                preservingUseHTMLMode: settings.chapterTitleConfig.useHTMLMode
            )
        }
        invalidateChapterTitleRender()
    }

    private func applyDesignerPayload(_ payload: ChapterTitleDesignerSavePayload) {
        var config = currentCSSConfig
        config.htmlTemplate = payload.htmlTemplate
        config.designerProjectJSON = payload.projectJSON
        config.htmlHeight = CGFloat(payload.canvasHeight)
        config.assetIds = payload.assetIds
        setCurrentCSSConfig(config)
        invalidateChapterTitleRender()
    }

    private func refreshCurrentConfigAssetIds() {
        updateCurrentCSSConfig { config in
            config.assetIds = ChapterTitleAssetManager.extractAssetIDs(from: [
                config.htmlTemplate,
                config.designerProjectJSON
            ])
        }
    }

    private func refreshedPresetConfig(_ config: ChapterTitleConfig, preservingUseHTMLMode useHTMLMode: Bool) -> ChapterTitleConfig {
        var refreshed = config
        refreshed.useHTMLMode = useHTMLMode
        refreshed.assetIds = ChapterTitleAssetManager.extractAssetIDs(from: [
            refreshed.htmlTemplate,
            refreshed.designerProjectJSON
        ])
        return refreshed
    }

    private func handleFileImport(_ result: Result<[URL], Error>) {
        if case .success(let urls) = result, let url = urls.first {
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            if url.pathExtension.lowercased() == "styles" {
                do {
                    let result = try ChapterTitleStyleFileService.importFile(from: url, into: settings)
                    AppErrorPresenter.shared.success(chapterTitleStyleImportMessage(result))
                } catch {
                    styleFileError = error.localizedDescription
                }
            } else if let data = try? Data(contentsOf: url),
                      let content = String(data: data, encoding: .utf8) {
                let parsed = normalizedTemplate(ChapterTitleHTMLRenderer.parseTemplate(from: content))
                let templateHTML = parsed.isEmpty ? ChapterTitleConfig.defaultHTMLTemplate : parsed
                let fileName = url.deletingPathExtension().lastPathComponent
                let presetName = makeUniquePresetName(from: fileName.isEmpty ? "导入模板" : fileName)
                let imported = ReadingSettings.ChapterTitlePreset(
                    name: presetName,
                    template: templateHTML,
                    useCustomFont: false
                )
                settings.chapterTitleCustomPresets.insert(imported, at: 0)
                applyCustomPreset(imported)
                invalidateChapterTitleRender()
            } else {
                styleFileError = "无法读取样式文件。"
            }
        }
    }

    private func chapterTitleStyleImportMessage(_ result: ChapterTitleStyleImportSummary) -> String {
        if result.importedCount == 1, let name = result.primaryName {
            return "章节标题样式「\(name)」已导入到我的预设"
        }
        return "已导入 \(result.importedCount) 个章节标题样式到我的预设"
    }

    private func chapterFontDisplayName(_ font: String) -> String {
        if font.isEmpty { return "跟随阅读字体" }
        if font == "System" { return "系统字体" }
        return CustomFontService.shared.displayName(forFontFamily: font)
    }

    static func regexPreview(_ pattern: String, sample: String) -> String {
        guard !pattern.isEmpty,
              let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: sample, range: NSRange(sample.startIndex..., in: sample)),
              let range = Range(match.range, in: sample) else {
            return "未匹配"
        }
        let num = String(sample[range])
        var remaining = sample
        remaining.removeSubrange(range)
        let name = remaining.trimmingCharacters(in: .whitespacesAndNewlines)
        return "「\(num)」\(name)"
    }

    private func invalidateChapterTitleRender() {
        ChapterTitleSnapshotService.shared.clearCache()
        ChapterTitleHeightCache.shared.clear()
        ReaderLayoutCalculator.invalidateLayoutCache()
        ReaderLayoutCalculator.invalidateCache()
        settings.needsRepagination = true
    }

    private func matchesCurrent(template: String, useCustomFont: Bool? = nil) -> Bool {
        normalizedTemplate(currentCSSConfig.htmlTemplate) == normalizedTemplate(template)
            && (useCustomFont == nil || currentCSSConfig.useCustomFont == useCustomFont)
    }

    private var currentCSSConfig: ChapterTitleConfig {
        editingAppearance.isDark ? settings.darkChapterTitleConfig : settings.chapterTitleConfig
    }

    private var currentCSSConfigBinding: Binding<ChapterTitleConfig> {
        Binding(
            get: { currentCSSConfig },
            set: { setCurrentCSSConfig($0) }
        )
    }

    private var previewTitleConfig: ChapterTitleConfig {
        editingAppearance.isDark
            ? ReadingSettings.mergingDarkChapterTitleConfig(
                light: settings.chapterTitleConfig,
                dark: settings.darkChapterTitleConfig
            )
            : settings.chapterTitleConfig
    }

    private func normalizedDarkChapterTitleConfig() -> ChapterTitleConfig {
        var config = settings.darkChapterTitleConfig
        config.useHTMLMode = settings.chapterTitleConfig.useHTMLMode
        config.isEnabled = settings.chapterTitleConfig.isEnabled
        return config
    }

    private func setCurrentCSSConfig(_ config: ChapterTitleConfig) {
        if editingAppearance.isDark {
            var darkConfig = config
            darkConfig.useHTMLMode = settings.chapterTitleConfig.useHTMLMode
            darkConfig.isEnabled = settings.chapterTitleConfig.isEnabled
            settings.darkChapterTitleConfig = darkConfig
        } else {
            settings.chapterTitleConfig = config
        }
    }

    private func updateCurrentCSSConfig(_ update: (inout ChapterTitleConfig) -> Void) {
        var config = currentCSSConfig
        update(&config)
        setCurrentCSSConfig(config)
    }

    private func cssConfigBinding<Value>(_ keyPath: WritableKeyPath<ChapterTitleConfig, Value>) -> Binding<Value> {
        Binding(
            get: { currentCSSConfig[keyPath: keyPath] },
            set: { newValue in
                var config = currentCSSConfig
                config[keyPath: keyPath] = newValue
                setCurrentCSSConfig(config)
            }
        )
    }

    private func ensureCurrentCSSConfigInitialized() {
        guard shouldShowCSSConfiguration else { return }

        if currentCSSConfig.htmlTemplate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            updateCurrentCSSConfig { $0.htmlTemplate = ChapterTitleConfig.defaultHTMLTemplate }
        }
    }

    private func normalizedTemplate(_ template: String) -> String {
        template.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func normalizedName(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func makeUniquePresetName(from base: String, excluding excludedID: UUID? = nil) -> String {
        let trimmed = normalizedName(base)
        guard !trimmed.isEmpty else { return "我的标题样式" }

        let existingNames = Set(
            settings.chapterTitleCustomPresets
                .filter { $0.id != excludedID }
                .map { $0.name }
        )
        guard existingNames.contains(trimmed) == false else {
            var index = 2
            while existingNames.contains("\(trimmed) \(index)") {
                index += 1
            }
            return "\(trimmed) \(index)"
        }
        return trimmed
    }
}
