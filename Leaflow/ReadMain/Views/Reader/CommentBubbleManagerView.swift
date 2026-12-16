import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - 气泡预览组件（纯 SVG / 图片）

struct CommentBubblePreviewView: View {
    let style: CommentBubbleStyle
    var sampleCount: String = "12"
    var previewHeight: CGFloat = 28
    var isSelected: Bool = false

    @State private var renderedImage: UIImage?
    @ObservedObject private var settings = ReadingSettings.shared

    private var previewSize: CGSize {
        let ratio = CommentBubbleAssetFactory.aspectRatio(fromSVG: style.svgData) ?? (4.0 / 3.0)
        let clampedRatio = min(max(ratio, 0.5), 3.0)
        return CGSize(width: max(previewHeight * 0.7, (previewHeight * clampedRatio).rounded()), height: previewHeight)
    }

    private var resolvedColorHex: String {
        style.resolvedTextColorHex(fallback: settings.textColor.toHex())
    }

    private var renderTaskKey: String {
        "\(style.id)|\(style.svgData.hashValue)|\(resolvedColorHex)|\(Int(previewSize.width))x\(Int(previewSize.height))"
    }

    var body: some View {
        ZStack {
            if let renderedImage {
                Image(uiImage: renderedImage)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: previewSize.width, height: previewSize.height)
            } else {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(Color.secondary.opacity(0.35), lineWidth: 1)
                    .frame(width: previewSize.width, height: previewSize.height)
            }

            let countText = style.formatCount(sampleCount)
            if !countText.isEmpty {
                let fontSize = max(7, previewSize.height * CGFloat(style.fontScale))
                Text(countText)
                    .font(.system(size: fontSize, weight: .semibold))
                    .foregroundStyle(Color(hex: resolvedColorHex))
                    .offset(
                        x: previewSize.width * CGFloat(style.textOffsetXRatio),
                        y: previewSize.height * CGFloat(style.textOffsetYRatio)
                    )
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(isSelected ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.05))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(isSelected ? Color.accentColor : Color.primary.opacity(0.08), lineWidth: isSelected ? 1.5 : 0.5)
        )
        .task(id: renderTaskKey) {
            await loadPreviewImage()
        }
    }

    private func loadPreviewImage() async {
        if let pngData = CommentBubbleAssetFactory.embeddedPNGData(from: style.svgData),
           let image = UIImage(data: pngData) {
            renderedImage = image
            return
        }
        let svg = style.renderedSVG(textColorHex: resolvedColorHex)
        let dataURL = "data:image/svg+xml;base64," + Data(svg.utf8).base64EncodedString()
        guard let descriptor = ImageRequestDescriptor(urlString: dataURL) else {
            renderedImage = nil
            return
        }
        renderedImage = await ImageCacheService.shared.downloadAndCache(
            for: descriptor,
            preferredSize: previewSize
        )
    }
}

// MARK: - 段评与气泡设置页（对齐设置 Tab 卡片风格，合并原浏览器设置）

struct ParagraphCommentSettingsView: View {
    var currentSourceUrl: String? = nil

    @ObservedObject private var settings = ReadingSettings.shared
    @State private var editorItem: BubbleEditorItem?

    private struct BubbleEditorItem: Identifiable {
        let id = UUID()
        let style: CommentBubbleStyle?
    }

    private var selectedCustomStyle: CommentBubbleStyle? {
        settings.customBubbleStyles.first { $0.id == settings.commentBubbleStyle.id }
    }

    private var isCurrentSourceExcluded: Binding<Bool> {
        Binding(
            get: {
                guard let url = currentSourceUrl, !url.isEmpty else { return false }
                return settings.commentReplacementExcludedSourceUrls.contains(url)
            },
            set: { excluded in
                guard let url = currentSourceUrl, !url.isEmpty else { return }
                settings.setCommentReplacementExcluded(excluded, forSourceUrl: url)
            }
        )
    }

    var body: some View {
        List {
            // MARK: 组 1 · 自定义气泡管理（置顶）
            sectionHeaderRow("自定义气泡", topGap: 14)

            settingsCardRow(topGap: 2) {
                VStack(alignment: .leading, spacing: 12) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 10) {
                            ForEach(CommentBubbleStyle.presets) { preset in
                                bubbleOptionButton(style: preset, isCustom: false)
                            }
                            ForEach(settings.customBubbleStyles) { custom in
                                bubbleOptionButton(style: custom, isCustom: true)
                            }
                            addBubbleTileButton
                        }
                        .padding(.vertical, 2)
                    }

                    Text("支持矢量 SVG 与图片，长按自定义气泡可编辑或删除。")
                        .font(.caption)
                        .appThemeText(.secondary)
                }
            }

            if let custom = selectedCustomStyle {
                settingsCardRow(action: { editorItem = BubbleEditorItem(style: custom) }) {
                    actionRowLabel("编辑「\(custom.name)」", systemImage: "pencil")
                }

                settingsCardRow(action: { deleteCustomStyle(custom) }) {
                    HStack(spacing: 12) {
                        Image(systemName: "trash")
                            .foregroundStyle(.red)
                        Text("删除「\(custom.name)」")
                            .foregroundStyle(.red)
                        Spacer()
                    }
                }
            }

            if settings.replaceParagraphCommentBubble {
                settingsCardRow {
                    VStack(alignment: .leading, spacing: 14) {
                        bubbleSliderRow(
                            title: "气泡大小",
                            valueText: String(format: "%.2f×", settings.commentBubbleStyle.sizeMultiplier),
                            value: bubbleBinding(\.sizeMultiplier),
                            range: CommentBubbleStyle.minSizeMultiplier...CommentBubbleStyle.maxSizeMultiplier,
                            step: 0.05
                        )

                        bubbleSliderRow(
                            title: "数字字号",
                            valueText: String(format: "%.0f%%", settings.commentBubbleStyle.fontScale * 100),
                            value: bubbleBinding(\.fontScale),
                            range: CommentBubbleStyle.minFontScale...CommentBubbleStyle.maxFontScale,
                            step: 0.02
                        )

                        bubbleSliderRow(
                            title: "横向偏移",
                            valueText: String(format: "%+.0f%%", settings.commentBubbleStyle.textOffsetXRatio * 100),
                            value: bubbleBinding(\.textOffsetXRatio),
                            range: CommentBubbleStyle.minTextOffsetRatio...CommentBubbleStyle.maxTextOffsetRatio,
                            step: 0.01
                        )

                        bubbleSliderRow(
                            title: "纵向偏移",
                            valueText: String(format: "%+.0f%%", settings.commentBubbleStyle.textOffsetYRatio * 100),
                            value: bubbleBinding(\.textOffsetYRatio),
                            range: CommentBubbleStyle.minTextOffsetRatio...CommentBubbleStyle.maxTextOffsetRatio,
                            step: 0.01
                        )
                    }
                }
            }

            // MARK: 组 2 · 替换范围与样式
            sectionHeaderRow("替换与显示", topGap: SettingsCardMetrics.groupTopGap)

            settingsCardRow(topGap: 2) {
                Toggle(isOn: $settings.replaceParagraphCommentBubble) {
                    AppThemeSettingsLabel("替换段评气泡", systemImage: "bubble.left")
                }
            }

            settingsCardRow {
                Toggle(isOn: $settings.replaceHotReviewCard) {
                    AppThemeSettingsLabel("替换行内热评", systemImage: "flame")
                }
            }

            settingsCardRow {
                Toggle(isOn: $settings.replaceChapterEndCard) {
                    AppThemeSettingsLabel("替换本章说与作家说", systemImage: "text.bubble")
                }
            }

            if settings.replaceHotReviewCard || settings.replaceChapterEndCard {
                settingsCardRow {
                    VStack(alignment: .leading, spacing: 6) {
                        Toggle(isOn: $settings.useLiquidGlassCommentCards) {
                            AppThemeSettingsLabel("翻页模式原生液态玻璃", systemImage: "sparkles")
                        }
                        Text("仅翻页模式生效，上下滚动模式不使用液态玻璃；未匹配的书源 SVG 与插图保持原样。")
                            .font(.caption)
                            .appThemeText(.secondary)
                    }
                }
            }

            if let sourceUrl = currentSourceUrl, !sourceUrl.isEmpty {
                settingsCardRow {
                    VStack(alignment: .leading, spacing: 6) {
                        Toggle(isOn: isCurrentSourceExcluded) {
                            AppThemeSettingsLabel("当前书源保留原始 SVG", systemImage: "shield")
                        }
                        Text("开启后，此书源所有段评气泡与卡片均不替换。")
                            .font(.caption)
                            .appThemeText(.secondary)
                    }
                }
            }

            // MARK: 组 3 · 评论浏览器（原浏览器设置）
            sectionHeaderRow("评论浏览器", topGap: SettingsCardMetrics.groupTopGap)

            settingsCardRow(topGap: 2) {
                VStack(alignment: .leading, spacing: 10) {
                    AppThemeSettingsLabel("默认显示", systemImage: "rectangle.bottomhalf.inset.filled")
                    Picker("默认显示", selection: $settings.paragraphCommentBrowserDefaultPresentation) {
                        ForEach(ReadingSettings.ParagraphCommentBrowserPresentation.allCases) { presentation in
                            Text(presentation.title).tag(presentation)
                        }
                    }
                    .pickerStyle(.segmented)
                }
            }

            settingsCardRow {
                Toggle(isOn: $settings.paragraphCommentBrowserEdgeSwipeDismissEnabled) {
                    AppThemeSettingsLabel("边缘返回", systemImage: "hand.draw")
                }
            }

            settingsCardRow {
                Toggle(isOn: $settings.commentHapticEnabled) {
                    AppThemeSettingsLabel("触感反馈", systemImage: "iphone.radiowaves.left.and.right")
                }
            }
        }
        .listStyle(.plain)
        .lfScrollContentBackground(.hidden)
        .background { ColorMixedBackground().ignoresSafeArea() }
        .appThemeText(.primary)
        .navigationTitle("段评与气泡")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $editorItem) { item in
            CommentBubbleEditorSheet(initialStyle: item.style) { savedStyle in
                saveCustomStyle(savedStyle)
            }
            .appAppearanceColorScheme()
        }
    }

    private func sectionHeaderRow(_ title: String, topGap: CGFloat) -> some View {
        Text(title)
            .font(.subheadline.weight(.medium))
            .appThemeText(.secondary)
            .padding(.horizontal, SettingsCardMetrics.cardSideMargin + 6)
            .padding(.top, topGap)
            .padding(.bottom, 4)
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
    }

    private func actionRowLabel(_ title: String, systemImage: String) -> some View {
        HStack(spacing: 12) {
            AppThemeSettingsLabel(title, systemImage: systemImage)
            Spacer(minLength: 8)
            Image(systemName: "chevron.right")
                .font(.system(size: 13, weight: .semibold))
                .appThemeText(.tertiary)
        }
    }

    private func bubbleSliderRow(
        title: String,
        valueText: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                    .font(.subheadline)
                Spacer()
                Text(valueText)
                    .font(.subheadline.monospacedDigit())
                    .appThemeText(.secondary)
            }
            Slider(value: value, in: range, step: step)
        }
    }

    private var addBubbleTileButton: some View {
        Button {
            editorItem = BubbleEditorItem(style: nil)
        } label: {
            VStack(spacing: 6) {
                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color.primary.opacity(0.05))
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                        .foregroundStyle(Color.secondary.opacity(0.45))
                    Image(systemName: "plus")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                }
                .frame(width: 62, height: 48)

                Text("新建")
                    .font(.caption)
                    .foregroundStyle(Color.accentColor)
            }
        }
        .buttonStyle(.plain)
    }

    private func bubbleOptionButton(style: CommentBubbleStyle, isCustom: Bool) -> some View {
        let selected = settings.commentBubbleStyle.id == style.id
        return Button {
            settings.commentBubbleStyle = style
        } label: {
            VStack(spacing: 6) {
                CommentBubblePreviewView(style: style, isSelected: selected)
                Text(style.name)
                    .font(.caption)
                    .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                    .lineLimit(1)
            }
        }
        .buttonStyle(.plain)
        .contextMenu {
            if isCustom {
                Button {
                    editorItem = BubbleEditorItem(style: style)
                } label: {
                    Label("编辑", systemImage: "pencil")
                }
                Button(role: .destructive) {
                    deleteCustomStyle(style)
                } label: {
                    Label("删除", systemImage: "trash")
                }
            }
        }
    }

    private func bubbleBinding<Value>(_ keyPath: WritableKeyPath<CommentBubbleStyle, Value>) -> Binding<Value> {
        Binding(
            get: { settings.commentBubbleStyle[keyPath: keyPath] },
            set: { newValue in
                var updated = settings.commentBubbleStyle
                updated[keyPath: keyPath] = newValue
                settings.commentBubbleStyle = updated
                if let index = settings.customBubbleStyles.firstIndex(where: { $0.id == updated.id }) {
                    settings.customBubbleStyles[index] = updated
                }
            }
        )
    }

    private func saveCustomStyle(_ style: CommentBubbleStyle) {
        if let index = settings.customBubbleStyles.firstIndex(where: { $0.id == style.id }) {
            settings.customBubbleStyles[index] = style
        } else {
            settings.customBubbleStyles.append(style)
        }
        settings.commentBubbleStyle = style
    }

    private func deleteCustomStyle(_ style: CommentBubbleStyle) {
        settings.customBubbleStyles.removeAll { $0.id == style.id }
        if settings.commentBubbleStyle.id == style.id {
            settings.commentBubbleStyle = .default
        }
    }
}

// MARK: - 自定义气泡编辑器（仅 SVG 与图片，对齐设置 Tab 卡片风格）

struct CommentBubbleEditorSheet: View {
    enum AssetKind: String, CaseIterable, Identifiable {
        case svg = "SVG"
        case image = "图片"
        var id: String { rawValue }
    }

    let initialStyle: CommentBubbleStyle?
    let onSave: (CommentBubbleStyle) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var assetKind: AssetKind
    @State private var svgCode: String
    @State private var embeddedImageSVG: String
    @State private var followTextColor: Bool
    @State private var customTextColor: Color
    @State private var sizeMultiplier: Double
    @State private var fontScale: Double
    @State private var textOffsetXRatio: Double
    @State private var textOffsetYRatio: Double
    @State private var numberFormatPattern: String
    @State private var selectedPhotoItem: LFPhotosPickerItem?
    @State private var showingSVGFileImporter = false
    @State private var showingImageFileImporter = false
    @State private var errorMessage: String?

    init(initialStyle: CommentBubbleStyle?, onSave: @escaping (CommentBubbleStyle) -> Void) {
        self.initialStyle = initialStyle
        self.onSave = onSave

        let base = initialStyle ?? CommentBubbleStyle(
            id: "custom_\(UUID().uuidString)",
            name: "自定义气泡",
            svgData: CommentBubbleStyle.builtinSpeechBadgeSVG,
            textColorHex: "AUTO",
            sizeMultiplier: CommentBubbleStyle.defaultSizeMultiplier,
            fontScale: CommentBubbleStyle.defaultFontScale,
            textOffsetXRatio: 0,
            textOffsetYRatio: 0,
            numberFormatPattern: nil
        )
        let isImg = base.isEmbeddedImage
        _name = State(initialValue: base.name)
        _assetKind = State(initialValue: isImg ? .image : .svg)
        _svgCode = State(initialValue: isImg ? CommentBubbleStyle.builtinSpeechBadgeSVG : base.svgData)
        _embeddedImageSVG = State(initialValue: isImg ? base.svgData : "")
        let isAuto = base.textColorHex.uppercased() == "AUTO"
        _followTextColor = State(initialValue: isAuto)
        _customTextColor = State(initialValue: isAuto ? .primary : Color(hex: base.textColorHex))
        _sizeMultiplier = State(initialValue: base.sizeMultiplier)
        _fontScale = State(initialValue: base.fontScale)
        _textOffsetXRatio = State(initialValue: base.textOffsetXRatio)
        _textOffsetYRatio = State(initialValue: base.textOffsetYRatio)
        _numberFormatPattern = State(initialValue: base.numberFormatPattern ?? "")
    }

    private var activeSVGData: String {
        assetKind == .image ? embeddedImageSVG : svgCode.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var draftStyle: CommentBubbleStyle {
        CommentBubbleStyle(
            id: initialStyle?.id ?? "custom_\(UUID().uuidString)",
            name: name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "自定义气泡" : name.trimmingCharacters(in: .whitespacesAndNewlines),
            svgData: activeSVGData,
            textColorHex: followTextColor ? "AUTO" : customTextColor.toHex(),
            sizeMultiplier: sizeMultiplier,
            fontScale: fontScale,
            textOffsetXRatio: textOffsetXRatio,
            textOffsetYRatio: textOffsetYRatio,
            numberFormatPattern: numberFormatPattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : numberFormatPattern
        )
    }

    private var canSave: Bool {
        if assetKind == .image {
            return !embeddedImageSVG.isEmpty
        }
        return CommentBubbleAssetFactory.isValidSVG(svgCode)
    }

    var body: some View {
        LFNavigationStack {
            List {
                settingsCardRow(topGap: 14) {
                    HStack {
                        Spacer()
                        HStack(spacing: 6) {
                            Text("示例正文段落末尾")
                                .font(.system(size: 18))
                            if canSave {
                                CommentBubblePreviewView(style: draftStyle, sampleCount: "28", previewHeight: 24)
                            } else {
                                Text("请选择图片或输入有效 SVG")
                                    .font(.caption)
                                    .appThemeText(.secondary)
                            }
                        }
                        Spacer()
                    }
                    .padding(.vertical, 6)
                }

                settingsCardRow(topGap: SettingsCardMetrics.groupTopGap) {
                    VStack(alignment: .leading, spacing: 12) {
                        TextField("气泡名称", text: $name)
                        Picker("素材类型", selection: $assetKind) {
                            ForEach(AssetKind.allCases) { kind in
                                Text(kind.rawValue).tag(kind)
                            }
                        }
                        .pickerStyle(.segmented)
                    }
                }

                if assetKind == .svg {
                    settingsCardRow(action: { showingSVGFileImporter = true }) {
                        HStack(spacing: 12) {
                            AppThemeSettingsLabel("导入 SVG 文件", systemImage: "doc.badge.plus")
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.system(size: 13, weight: .semibold))
                                .appThemeText(.tertiary)
                        }
                    }

                    settingsCardRow {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("SVG 源码")
                                .font(.subheadline)
                                .appThemeText(.secondary)
                            TextEditor(text: $svgCode)
                                .font(.system(.caption, design: .monospaced))
                                .lfScrollContentBackground(.hidden)
                                .frame(minHeight: 130)
                            Text("在 stroke 或 fill 中使用 __TEXT__ 可自动跟随深浅色正文颜色。")
                                .font(.caption)
                                .appThemeText(.secondary)
                        }
                    }
                } else {
                    settingsCardRow {
                        LFPhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                            HStack(spacing: 12) {
                                Label("从相册选择图片", systemImage: "photo.on.rectangle")
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    }

                    settingsCardRow(action: { showingImageFileImporter = true }) {
                        HStack(spacing: 12) {
                            AppThemeSettingsLabel("从文件导入图片", systemImage: "folder")
                            Spacer()
                            if !embeddedImageSVG.isEmpty {
                                Text("已载入")
                                    .font(.caption)
                                    .appThemeText(.secondary)
                            }
                            Image(systemName: "chevron.right")
                                .font(.system(size: 13, weight: .semibold))
                                .appThemeText(.tertiary)
                        }
                    }
                }

                settingsCardRow(topGap: SettingsCardMetrics.groupTopGap) {
                    Toggle("数字跟随正文颜色", isOn: $followTextColor)
                }

                if !followTextColor {
                    settingsCardRow {
                        ColorPicker("数字颜色", selection: $customTextColor, supportsOpacity: false)
                    }
                }

                settingsCardRow {
                    TextField("数字模板（可选，例如 [{n}]）", text: $numberFormatPattern)
                }

                settingsCardRow {
                    VStack(alignment: .leading, spacing: 14) {
                        editorSliderRow("气泡大小", String(format: "%.2f×", sizeMultiplier), $sizeMultiplier, CommentBubbleStyle.minSizeMultiplier...CommentBubbleStyle.maxSizeMultiplier, 0.05)
                        editorSliderRow("数字字号", String(format: "%.0f%%", fontScale * 100), $fontScale, CommentBubbleStyle.minFontScale...CommentBubbleStyle.maxFontScale, 0.02)
                        editorSliderRow("横向偏移", String(format: "%+.0f%%", textOffsetXRatio * 100), $textOffsetXRatio, CommentBubbleStyle.minTextOffsetRatio...CommentBubbleStyle.maxTextOffsetRatio, 0.01)
                        editorSliderRow("纵向偏移", String(format: "%+.0f%%", textOffsetYRatio * 100), $textOffsetYRatio, CommentBubbleStyle.minTextOffsetRatio...CommentBubbleStyle.maxTextOffsetRatio, 0.01)
                    }
                }
            }
            .listStyle(.plain)
            .lfScrollContentBackground(.hidden)
            .background { ColorMixedBackground().ignoresSafeArea() }
            .appThemeText(.primary)
            .navigationTitle(initialStyle == nil ? "新建气泡" : "编辑气泡")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        onSave(draftStyle)
                        dismiss()
                    }
                    .disabled(!canSave)
                }
            }
            .lfOnChange(of: selectedPhotoItem) { _, item in
                guard let item else { return }
                Task {
                    defer { selectedPhotoItem = nil }
                    do {
                        guard let data = try await item.loadTransferable(type: Data.self),
                              let svg = CommentBubbleAssetFactory.makeEmbeddedPNGSVG(data: data) else {
                            errorMessage = "无法解析所选图片"
                            return
                        }
                        embeddedImageSVG = svg
                    } catch {
                        errorMessage = "读取图片失败：\(error.localizedDescription)"
                    }
                }
            }
            .copiedFileImporter(
                isPresented: $showingSVGFileImporter,
                allowedContentTypes: [.svg],
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    guard let url = urls.first else { return }
                    do {
                        let raw = try String(contentsOf: url, encoding: .utf8)
                        guard CommentBubbleAssetFactory.isValidSVG(raw) else {
                            errorMessage = "文件不是有效的 SVG"
                            return
                        }
                        svgCode = raw
                        if name == "自定义气泡" {
                            name = url.deletingPathExtension().lastPathComponent
                        }
                    } catch {
                        errorMessage = "读取 SVG 文件失败：\(error.localizedDescription)"
                    }
                case .failure(let error):
                    errorMessage = error.localizedDescription
                }
            }
            .copiedFileImporter(
                isPresented: $showingImageFileImporter,
                allowedContentTypes: [.image],
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    guard let url = urls.first else { return }
                    do {
                        let data = try Data(contentsOf: url)
                        guard let svg = CommentBubbleAssetFactory.makeEmbeddedPNGSVG(data: data) else {
                            errorMessage = "无法解析图片文件"
                            return
                        }
                        embeddedImageSVG = svg
                        if name == "自定义气泡" {
                            name = url.deletingPathExtension().lastPathComponent
                        }
                    } catch {
                        errorMessage = "读取图片文件失败：\(error.localizedDescription)"
                    }
                case .failure(let error):
                    errorMessage = error.localizedDescription
                }
            }
            .alert(
                "导入失败",
                isPresented: Binding(
                    get: { errorMessage != nil },
                    set: { if !$0 { errorMessage = nil } }
                )
            ) {
                Button("好") { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "")
            }
        }
    }

    private func editorSliderRow(
        _ title: String,
        _ valueText: String,
        _ value: Binding<Double>,
        _ range: ClosedRange<Double>,
        _ step: Double
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                    .font(.subheadline)
                Spacer()
                Text(valueText)
                    .font(.subheadline.monospacedDigit())
                    .appThemeText(.secondary)
            }
            Slider(value: value, in: range, step: step)
        }
    }
}
