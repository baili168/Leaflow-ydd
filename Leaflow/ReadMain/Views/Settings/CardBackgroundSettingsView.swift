import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

struct CardBackgroundSettingsView: View {
    @ObservedObject var themeManager = AppThemeManager.shared
    @Binding var editingTheme: AppTheme?

    @State private var selectedTarget: CardBackgroundImageTarget = .light
    @State private var imageImportTarget: CardBackgroundImageTarget?
    @State private var hasDeferredChanges = false
    @State private var showingPhotoPicker = false
    @State private var showingFileImporter = false
    @State private var photoItem: LFPhotosPickerItem?
    @State private var importErrorMessage: String?
    @State private var showingImportError = false

    var body: some View {
        content
            .copiedFileImporter(
                isPresented: $showingFileImporter,
                allowedContentTypes: [.image]
            ) { result in
                handleImageFileImport(result)
            }
            .lfPhotosPicker(
                isPresented: $showingPhotoPicker,
                selection: $photoItem,
                matching: .images
            )
            .lfOnChange(of: photoItem) {
                loadPhoto()
            }
            .alert("导入失败", isPresented: $showingImportError) {
                Button("确定", role: .cancel) { }
            } message: {
                Text(importErrorMessage ?? "无法读取图片文件")
            }
    }

    @ViewBuilder
    private var content: some View {
        if let theme = editingTheme {
            List {
                settingsCardRow(topGap: SettingsCardMetrics.groupTopGap) {
                    Toggle("启用卡片背景", isOn: Binding<Bool>(
                        get: { editingTheme?.cardBackground.isEnabled ?? false },
                        set: { isEnabled in
                            updateCardBackground { cardBackground in
                                cardBackground.isEnabled = isEnabled
                            }
                        }
                    ))
                }

                settingsCardRow {
                    Picker("编辑模式", selection: $selectedTarget) {
                        ForEach(CardBackgroundImageTarget.allCases) { target in
                            Text(target.title).tag(target)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                settingsCardRow {
                    ColorPicker(
                        "背景颜色",
                        selection: backgroundColorBinding(for: selectedTarget),
                        supportsOpacity: false
                    )
                }

                settingsCardRow {
                    backgroundTransparencyEditor
                }

                settingsCardRow {
                    ColorPicker(
                        "边框颜色",
                        selection: borderColorBinding(for: selectedTarget),
                        supportsOpacity: false
                    )
                }

                settingsCardRow {
                    borderTransparencyEditor
                }

                settingsCardRow {
                    borderWidthEditor
                }

                settingsCardRow {
                    cornerRadiusEditor
                }

                settingsCardRow {
                    livePreview(theme.cardBackground, target: selectedTarget)
                }

                imageSettingsSection(theme)
            }
            .settingsCardListStyle()
            .navigationTitle("卡片背景")
            .navigationBarTitleDisplayMode(.inline)
            .onDisappear {
                commitDeferredChanges()
            }
        } else {
            Text("暂无可编辑主题")
                .appThemeText(.secondary)
                .navigationTitle("卡片背景")
                .navigationBarTitleDisplayMode(.inline)
        }
    }

    @ViewBuilder
    private func imageSettingsSection(_ theme: AppTheme) -> some View {
        settingsCardRow(topGap: SettingsCardMetrics.groupTopGap) {
            assetEditor(theme.cardBackground, target: selectedTarget)
        }

        if let image = currentImage(theme.cardBackground, target: selectedTarget) {
            settingsCardRow {
                Picker("显示方式", selection: imageModeBinding(for: selectedTarget)) {
                    ForEach(AppThemeCardBackgroundImageMode.allCases) { mode in
                        Text(mode.settingsTitle).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
            }

            if imageMode(for: selectedTarget) == .nineSlice {
                settingsCardRow {
                    HighlightBackgroundImageVisualEditor(
                        image: image,
                        layout: layoutBinding(for: selectedTarget, commit: false),
                        text: "卡片背景预览",
                        font: UIFont.systemFont(ofSize: 16, weight: .semibold),
                        foregroundColor: UIColor.label,
                        onCommit: { hasDeferredChanges = true }
                    )
                }
            }

            settingsCardRow {
                VStack(alignment: .leading, spacing: 8) {
                    let opacity = layout(for: selectedTarget).clampedOpacity
                    HStack {
                        Text("不透明度")
                        Spacer()
                        Text("\(Int(opacity * 100))%")
                            .appThemeText(.secondary)
                    }
                    Slider(
                        value: Binding<Double>(
                            get: { Double(layout(for: selectedTarget).clampedOpacity) },
                            set: { setOpacity(CGFloat($0), for: selectedTarget, commit: false) }
                        ),
                        in: 0.05...1.0,
                        step: 0.05
                    ) { editing in
                        if !editing { hasDeferredChanges = true }
                    }
                }
            }
        } else {
            settingsCardRow {
                Label("先导入图片后可以设置显示方式", systemImage: "photo")
                    .font(.caption)
                    .appThemeText(.secondary)
            }
        }

    }

    private func livePreview(_ cardBackground: AppThemeCardBackground, target: CardBackgroundImageTarget) -> some View {
        let preview = resolvedPreview(cardBackground, target: target)
        let colorScheme: ColorScheme = target == .dark ? .dark : .light
        let cornerRadius = cardBackground.clampedCornerRadius
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return VStack(alignment: .leading, spacing: 8) {
            Text("卡片预览")
                .font(.caption)
                .appThemeText(.secondary)

            ZStack {
                shape.fill(
                    cardBackground.backgroundColor(for: colorScheme)
                        .opacity(cardBackground.clampedBackgroundOpacity)
                )
                if let preview {
                    AppThemeCardBackgroundImageView(
                        image: preview.image,
                        layout: preview.layout,
                        imageMode: preview.imageMode,
                        cacheIdentifier: nil
                    )
                    .clipShape(shape)
                }
                if cardBackground.clampedBorderWidth > 0 {
                    shape.strokeBorder(
                        cardBackground.borderColor(for: colorScheme)
                            .opacity(cardBackground.clampedBorderOpacity),
                        lineWidth: cardBackground.clampedBorderWidth
                    )
                }

                HStack(spacing: 12) {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(Color.accentColor.opacity(0.18))
                        .overlay {
                            Image(systemName: "book.closed.fill")
                                .font(.system(size: 26, weight: .semibold))
                                .foregroundStyle(Color.accentColor)
                        }
                        .frame(width: 58, height: 82)

                    VStack(alignment: .leading, spacing: 8) {
                        Text("书架列表卡片")
                            .font(.themed(size: 15, weight: .bold))
                            .appThemeText(.primary)
                        Text("最近阅读 · 第十二章 夜雨")
                            .font(.themed(size: 12))
                            .appThemeText(.secondary)
                        HStack(spacing: 6) {
                            BookTagBadge(text: "置顶")
                            BookTagBadge(text: "在线")
                        }
                    }

                    Spacer(minLength: 0)
                }
                .padding(12)
            }
            .frame(height: 112)
            .clipShape(shape)
            .appThemeColorScheme(colorScheme)
        }
        .padding(.vertical, 4)
    }

    private var backgroundTransparencyEditor: some View {
        let transparency = 1 - (editingTheme?.cardBackground.clampedBackgroundOpacity ?? AppThemeCardBackground.defaultBackgroundOpacity)
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("背景透明度")
                Spacer()
                Text("\(Int(transparency * 100))%")
                    .appThemeText(.secondary)
                    .monospacedDigit()
            }

            Slider(
                value: Binding<Double>(
                    get: {
                        1 - (editingTheme?.cardBackground.clampedBackgroundOpacity ?? AppThemeCardBackground.defaultBackgroundOpacity)
                    },
                    set: { setBackgroundOpacity(1 - $0, commit: false) }
                ),
                in: AppThemeCardBackground.backgroundOpacityRange,
                step: 0.05
            ) { editing in
                if !editing { hasDeferredChanges = true }
            }
        }
    }

    private var borderWidthEditor: some View {
        let borderWidth = editingTheme?.cardBackground.clampedBorderWidth ?? AppThemeCardBackground.defaultBorderWidth
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("边框大小")
                Spacer()
                Text(String(format: "%.1f pt", borderWidth))
                    .appThemeText(.secondary)
                    .monospacedDigit()
            }

            Slider(
                value: Binding<Double>(
                    get: { Double(editingTheme?.cardBackground.clampedBorderWidth ?? AppThemeCardBackground.defaultBorderWidth) },
                    set: { setBorderWidth(CGFloat($0), commit: false) }
                ),
                in: Double(AppThemeCardBackground.borderWidthRange.lowerBound)...Double(AppThemeCardBackground.borderWidthRange.upperBound),
                step: 0.1
            ) { editing in
                if !editing { hasDeferredChanges = true }
            }
        }
    }

    private var borderTransparencyEditor: some View {
        let transparency = 1 - (editingTheme?.cardBackground.clampedBorderOpacity ?? AppThemeCardBackground.defaultBorderOpacity)
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("边框透明度")
                Spacer()
                Text("\(Int(transparency * 100))%")
                    .appThemeText(.secondary)
                    .monospacedDigit()
            }

            Slider(
                value: Binding<Double>(
                    get: {
                        1 - (editingTheme?.cardBackground.clampedBorderOpacity ?? AppThemeCardBackground.defaultBorderOpacity)
                    },
                    set: { setBorderOpacity(1 - $0, commit: false) }
                ),
                in: AppThemeCardBackground.borderOpacityRange,
                step: 0.05
            ) { editing in
                if !editing { hasDeferredChanges = true }
            }
        }
    }

    private var cornerRadiusEditor: some View {
        let cornerRadius = editingTheme?.cardBackground.clampedCornerRadius ?? AppThemeCardBackground.defaultCornerRadius
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("卡片圆角")
                Spacer()
                Text("\(Int(cornerRadius)) pt")
                    .appThemeText(.secondary)
                    .monospacedDigit()
            }

            Slider(
                value: Binding<Double>(
                    get: { Double(editingTheme?.cardBackground.clampedCornerRadius ?? AppThemeCardBackground.defaultCornerRadius) },
                    set: { setCornerRadius(CGFloat($0), commit: false) }
                ),
                in: Double(AppThemeCardBackground.cornerRadiusRange.lowerBound)...Double(AppThemeCardBackground.cornerRadiusRange.upperBound),
                step: 1
            ) { editing in
                if !editing { hasDeferredChanges = true }
            }
        }
    }

    @ViewBuilder
    private func assetEditor(_ cardBackground: AppThemeCardBackground, target: CardBackgroundImageTarget) -> some View {
        if let image = currentImage(cardBackground, target: target) {
            HStack(spacing: 12) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 88, height: 56)
                    .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                    .clipShape(RoundedRectangle(cornerRadius: 8))

                VStack(alignment: .leading, spacing: 4) {
                    Text(target.title)
                    Text("\(Int(image.size.width)) x \(Int(image.size.height)) pt")
                        .font(.caption)
                        .appThemeText(.secondary)
                }
            }
        } else {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(target.title)
                    Text(target == .dark ? "未设置，深色模式会回退浅色图片" : "未设置")
                        .font(.caption)
                        .appThemeText(.secondary)
                }
            } icon: {
                Image(systemName: "photo")
                    .foregroundColor(.accentColor)
            }
        }

        HStack {
            ImageImportSourceMenu(
                title: currentImage(cardBackground, target: target) == nil ? "导入图片" : "更换图片",
                importFromPhotos: {
                    imageImportTarget = target
                    showingPhotoPicker = true
                },
                importFromFiles: {
                    imageImportTarget = target
                    showingFileImporter = true
                }
            )

            Spacer()

            if currentImage(cardBackground, target: target) != nil {
                Button(role: .destructive) {
                    removeImage(for: target)
                } label: {
                    Label("移除", systemImage: "trash")
                }
                .buttonStyle(.plain)
            }
        }

        if currentImage(cardBackground, target: target) != nil,
           imageMode(for: target) == .nineSlice {
            HStack {
                Button {
                    resetLayout(for: target)
                } label: {
                    Label("重置中心十字", systemImage: "scope")
                }
                Spacer()
            }
            .font(.caption)
        }
    }

    private func updateCardBackground(
        commit: Bool = true,
        mutate: (inout AppThemeCardBackground) -> Void
    ) {
        guard var theme = editingTheme else { return }
        mutate(&theme.cardBackground)
        editingTheme = theme
        if commit { applyEdit() }
    }

    private func currentImage(_ cardBackground: AppThemeCardBackground, target: CardBackgroundImageTarget) -> UIImage? {
        switch target {
        case .light:
            guard let data = cardBackground.backgroundImageData else { return nil }
            return UIImage(data: data)
        case .dark:
            guard let data = cardBackground.darkBackgroundImageData else { return nil }
            return UIImage(data: data)
        }
    }

    private func resolvedPreview(
        _ cardBackground: AppThemeCardBackground,
        target: CardBackgroundImageTarget
    ) -> (
        image: UIImage,
        layout: HighlightBackgroundImageLayout,
        imageMode: AppThemeCardBackgroundImageMode
    )? {
        switch target {
        case .light:
            guard let data = cardBackground.backgroundImageData,
                  let image = UIImage(data: data) else {
                return nil
            }
            return (image, cardBackground.lightLayout, cardBackground.lightImageMode)
        case .dark:
            if let data = cardBackground.darkBackgroundImageData,
               let image = UIImage(data: data) {
                return (image, cardBackground.darkLayout, cardBackground.darkImageMode)
            }
            guard let data = cardBackground.backgroundImageData,
                  let image = UIImage(data: data) else {
                return nil
            }
            return (image, cardBackground.lightLayout, cardBackground.lightImageMode)
        }
    }

    private func imageMode(for target: CardBackgroundImageTarget) -> AppThemeCardBackgroundImageMode {
        guard let cardBackground = editingTheme?.cardBackground else { return .nineSlice }
        switch target {
        case .light:
            return cardBackground.lightImageMode
        case .dark:
            return cardBackground.darkImageMode
        }
    }

    private func setImageMode(
        _ imageMode: AppThemeCardBackgroundImageMode,
        for target: CardBackgroundImageTarget
    ) {
        updateCardBackground { cardBackground in
            switch target {
            case .light:
                cardBackground.lightImageMode = imageMode
            case .dark:
                cardBackground.darkImageMode = imageMode
            }
        }
    }

    private func imageModeBinding(
        for target: CardBackgroundImageTarget
    ) -> Binding<AppThemeCardBackgroundImageMode> {
        Binding(
            get: { imageMode(for: target) },
            set: { setImageMode($0, for: target) }
        )
    }

    private func layout(for target: CardBackgroundImageTarget) -> HighlightBackgroundImageLayout {
        guard let cardBackground = editingTheme?.cardBackground else { return .default }
        switch target {
        case .light:
            return cardBackground.lightLayout
        case .dark:
            return cardBackground.darkLayout
        }
    }

    private func setLayout(
        _ layout: HighlightBackgroundImageLayout,
        for target: CardBackgroundImageTarget,
        commit: Bool = true
    ) {
        updateCardBackground(commit: commit) { cardBackground in
            switch target {
            case .light:
                cardBackground.lightLayout = layout
            case .dark:
                cardBackground.darkLayout = layout
            }
        }
        if !commit {
            hasDeferredChanges = true
        }
    }

    private func layoutBinding(
        for target: CardBackgroundImageTarget,
        commit: Bool = true
    ) -> Binding<HighlightBackgroundImageLayout> {
        Binding(
            get: { layout(for: target) },
            set: { setLayout($0, for: target, commit: commit) }
        )
    }

    private func setOpacity(_ opacity: CGFloat, for target: CardBackgroundImageTarget, commit: Bool) {
        var layout = layout(for: target)
        layout.opacity = min(max(opacity, 0.05), 1)
        setLayout(layout, for: target, commit: commit)
    }

    private func backgroundColorBinding(for target: CardBackgroundImageTarget) -> Binding<Color> {
        Binding(
            get: {
                guard let cardBackground = editingTheme?.cardBackground else { return .clear }
                return target == .dark
                    ? Color(hex: cardBackground.darkBackgroundColorHex)
                    : Color(hex: cardBackground.lightBackgroundColorHex)
            },
            set: { color in
                updateCardBackground { cardBackground in
                    if target == .dark {
                        cardBackground.darkBackgroundColorHex = color.toHex()
                    } else {
                        cardBackground.lightBackgroundColorHex = color.toHex()
                    }
                }
            }
        )
    }

    private func borderColorBinding(for target: CardBackgroundImageTarget) -> Binding<Color> {
        Binding(
            get: {
                guard let cardBackground = editingTheme?.cardBackground else { return .clear }
                return target == .dark
                    ? Color(hex: cardBackground.darkBorderColorHex)
                    : Color(hex: cardBackground.lightBorderColorHex)
            },
            set: { color in
                updateCardBackground { cardBackground in
                    if target == .dark {
                        cardBackground.darkBorderColorHex = color.toHex()
                    } else {
                        cardBackground.lightBorderColorHex = color.toHex()
                    }
                }
            }
        )
    }

    private func setBackgroundOpacity(_ opacity: Double, commit: Bool) {
        updateCardBackground(commit: commit) { cardBackground in
            cardBackground.backgroundOpacity = opacity
        }
        if !commit {
            hasDeferredChanges = true
        }
    }

    private func setBorderWidth(_ width: CGFloat, commit: Bool) {
        updateCardBackground(commit: commit) { cardBackground in
            cardBackground.borderWidth = width
        }
        if !commit {
            hasDeferredChanges = true
        }
    }

    private func setBorderOpacity(_ opacity: Double, commit: Bool) {
        updateCardBackground(commit: commit) { cardBackground in
            cardBackground.borderOpacity = opacity
        }
        if !commit {
            hasDeferredChanges = true
        }
    }

    private func setCornerRadius(_ radius: CGFloat, commit: Bool) {
        updateCardBackground(commit: commit) { cardBackground in
            cardBackground.cornerRadius = radius
        }
        if !commit {
            hasDeferredChanges = true
        }
    }

    private func commitDeferredChanges() {
        guard hasDeferredChanges else { return }
        hasDeferredChanges = false
        applyEdit()
    }

    private func resetLayout(for target: CardBackgroundImageTarget) {
        let image: UIImage? = {
            guard let cardBackground = editingTheme?.cardBackground else { return nil }
            return currentImage(cardBackground, target: target)
        }()
        setLayout(
            HighlightBackgroundImageLayout.centeredStretchRegion(for: image),
            for: target
        )
    }

    private func removeImage(for target: CardBackgroundImageTarget) {
        updateCardBackground { cardBackground in
            switch target {
            case .light:
                cardBackground.backgroundImageData = nil
                cardBackground.backgroundImageFile = nil
                cardBackground.lightLayout = .default
                cardBackground.lightImageMode = .nineSlice
            case .dark:
                cardBackground.darkBackgroundImageData = nil
                cardBackground.darkBackgroundImageFile = nil
                cardBackground.darkLayout = .default
                cardBackground.darkImageMode = .nineSlice
            }
        }
    }

    private func handleImageFileImport(_ result: Result<URL, Error>) {
        guard let target = imageImportTarget else { return }
        defer { imageImportTarget = nil }

        do {
            let url = try result.get()
            guard let imageData = loadRawImageData(from: url) else {
                throw CardBackgroundImageImportError.invalidImage
            }
            setImageData(imageData, for: target)
        } catch {
            importErrorMessage = error.localizedDescription
            showingImportError = true
        }
    }

    private func loadPhoto() {
        guard let item = photoItem, let target = imageImportTarget else { return }
        Task {
            if let data = try? await item.loadTransferable(type: Data.self),
               UIImage(data: data) != nil {
                setImageData(data, for: target)
            } else {
                importErrorMessage = CardBackgroundImageImportError.invalidImage.localizedDescription
                showingImportError = true
            }
            photoItem = nil
            imageImportTarget = nil
        }
    }

    private func loadRawImageData(from url: URL) -> Data? {
        let needsScopedAccess = url.startAccessingSecurityScopedResource()
        defer {
            if needsScopedAccess {
                url.stopAccessingSecurityScopedResource()
            }
        }

        guard let data = try? Data(contentsOf: url),
              UIImage(data: data) != nil else {
            return nil
        }
        return data
    }

    private func setImageData(_ imageData: Data, for target: CardBackgroundImageTarget) {
        guard UIImage(data: imageData) != nil else {
            importErrorMessage = CardBackgroundImageImportError.invalidImage.localizedDescription
            showingImportError = true
            return
        }

        updateCardBackground { cardBackground in
            cardBackground.isEnabled = true
            switch target {
            case .light:
                cardBackground.backgroundImageData = imageData
                cardBackground.backgroundImageFile = nil
                cardBackground.lightLayout = HighlightBackgroundImageLayout.centeredStretchRegion(
                    for: UIImage(data: imageData)
                )
            case .dark:
                cardBackground.darkBackgroundImageData = imageData
                cardBackground.darkBackgroundImageFile = nil
                cardBackground.darkLayout = HighlightBackgroundImageLayout.centeredStretchRegion(
                    for: UIImage(data: imageData)
                )
            }
        }
    }

    private func applyEdit() {
        guard let theme = editingTheme else { return }
        themeManager.updateTheme(theme)
    }

}

private extension AppThemeCardBackgroundImageMode {
    var settingsTitle: String {
        switch self {
        case .nineSlice:
            return "9-Slice"
        case .stretch:
            return "拉伸填充"
        case .cover:
            return "居中裁切"
        }
    }
}

extension AppThemeCardBackground {
    var settingsSummary: String {
        let radius = "\(Int(clampedCornerRadius))pt"
        guard isEnabled else { return "关 · \(radius)" }

        let imageSummary: String
        switch (hasBackgroundImage, hasDarkBackgroundImage) {
        case (true, true):
            imageSummary = "亮/暗"
        case (true, false):
            imageSummary = "亮"
        case (false, true):
            imageSummary = "暗"
        case (false, false):
            imageSummary = "无图"
        }

        let transparency = Int((1 - clampedBackgroundOpacity) * 100)
        return "开 · \(transparency)%透明 · \(String(format: "%.1f", clampedBorderWidth))pt边框 · \(imageSummary)"
    }
}

private enum CardBackgroundImageTarget: String, CaseIterable, Identifiable {
    case light
    case dark

    var id: String { rawValue }

    var title: String {
        switch self {
        case .light:
            return "浅色模式"
        case .dark:
            return "深色模式"
        }
    }
}

private enum CardBackgroundImageImportError: LocalizedError {
    case invalidImage

    var errorDescription: String? {
        "无法读取图片文件"
    }
}
