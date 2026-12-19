import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

extension UTType {
    static let qitheme = UTType(exportedAs: "com.qireader.qitheme", conformingTo: .archive)
    /// Red App 的 .red 外观主题文件
    static var redTheme: UTType { UTType(tag: "red", tagClass: .filenameExtension, conformingTo: .data)! }
}

struct AppThemeSettingsView: View {
    @ObservedObject private var observedCustomFontService = CustomFontService.shared

    @ObservedObject var themeManager = AppThemeManager.shared
    @ObservedObject private var readerThemeManager = ThemeManager.shared
    @ObservedObject private var readingSettings = ReadingSettings.shared
    @Environment(\.colorScheme) private var colorScheme
    @State private var editingTheme: AppTheme?
    @State private var showingSaveDialog = false
    @State private var newThemeName = ""
    @State private var searchText = ""

    @State private var selectedTabForBg: TabPage?
    @State private var showingDeleteConfirm = false
    @State private var themeToDelete: AppTheme?
    @State private var showingRenameDialog = false
    @State private var themeToRename: AppTheme?
    @State private var renameText = ""
    @State private var showingThemeActions = false
    @State private var longPressedTheme: AppTheme?
    @State private var showingThemeFileImporter = false
    @State private var showingBackgroundImageFileImporter = false
    @State private var showingBackgroundImagePhotoPicker = false
    @State private var backgroundImageImportTarget: BackgroundImageImportTarget?
    @State private var importErrorMessage: String?
    @State private var showingImportError = false

    /// 当前正在编辑的模式：false = 亮色，true = 深色
    @State private var editingDarkMode = false

    @State private var bgPhotoItem: LFPhotosPickerItem?

    /// 外观主题页的二级页面（自绘行整卡可点，所以不用 NavigationLink）
    private enum AppearanceRoute: Hashable {
        case themeSwitch
        case readerInterface
        case tabIcon
        case bookshelf
        case defaultCover
        case splash
        case basicAppearance
        case pageBackground
        case effects
        case cardBackground
    }

    @State private var pushedAppearanceRoute: AppearanceRoute?

    private var themeColorScheme: ColorScheme {
        themeManager.effectiveColorScheme(for: colorScheme)
    }

    private var themeAccentColor: Color {
        themeManager.accentColor(for: themeColorScheme)
    }

    var body: some View {
        settingsList
            .navigationTitle("外观主题")
            .navigationBarTitleDisplayMode(.inline)
            .appThemeSettingsLifecycle(
                themeManager: themeManager,
                editingDarkMode: editingDarkMode,
                syncEditingModeWithActiveTheme: syncEditingModeWithActiveTheme,
                syncEditingTheme: syncEditingTheme
            )
            .appThemeSettingsPresentations(
                showingSaveDialog: $showingSaveDialog,
                newThemeName: $newThemeName,
                showingDeleteConfirm: $showingDeleteConfirm,
                themeToDelete: $themeToDelete,
                showingRenameDialog: $showingRenameDialog,
                themeToRename: $themeToRename,
                renameText: $renameText,
                importErrorMessage: $importErrorMessage,
                showingImportError: $showingImportError,
                saveNewTheme: saveNewTheme,
                confirmDeleteTheme: confirmDeleteTheme,
                renameTheme: renameTheme
            )
            .copiedFileImporter(
                isPresented: $showingThemeFileImporter,
                allowedContentTypes: [.qitheme, .redTheme]
            ) { result in
                handleThemeFileImport(result)
            }
    }

    private var filteredThemes: [AppTheme] {
        guard !searchText.isEmpty else { return themeManager.themes }
        return themeManager.themes.filter {
            $0.name.localizedCaseInsensitiveContains(searchText)
        }
    }

    private var settingsList: some View {
        List {
            themeSwitchEntrySection
            interfaceNavigationSection

            if editingTheme != nil {
                appearanceNavigationSection
                actionSection
            }
        }
        .animation(.none, value: searchText)
        .settingsCardListStyle()
        .lfNavigationDestination(item: $pushedAppearanceRoute) { route in
            switch route {
            case .themeSwitch:
                themeSwitchSettingsContent
            case .readerInterface:
                ReaderInterfaceAppearanceSettingsView(onBottomToolbarStyleChanged: syncEditingTheme)
            case .tabIcon:
                TabIconSettingsView()
            case .bookshelf:
                BookshelfAppearanceSettingsView(editingTheme: $editingTheme)
            case .defaultCover:
                DefaultCoverSettingsView()
            case .splash:
                SplashSettingsView()
            case .basicAppearance:
                basicAppearanceSettingsDestination
            case .pageBackground:
                pageBackgroundSettingsDestination
            case .effects:
                effectsSettingsDestination
            case .cardBackground:
                CardBackgroundSettingsView(editingTheme: $editingTheme)
            }
        }
    }

    // MARK: - 主题切换（主页入口 + 二级页）

    /// 主页入口：主题选择与切换行为都收进二级页
    @ViewBuilder
    private var themeSwitchEntrySection: some View {
        settingsCardRow(topGap: SettingsCardMetrics.groupTopGap, action: { pushedAppearanceRoute = .themeSwitch }) {
            settingsNavigationLabel(
                "主题切换",
                systemImage: "moon.circle",
                summary: themeManager.separateDarkTheme ? (editingDarkMode ? "深色主题" : "亮色主题") : nil
            )
        }
        .accessibilityIdentifier("appTheme.open.themeSwitch")
    }

    /// 二级页：主题选择网格 + 切换行为
    private var themeSwitchSettingsContent: some View {
        List {
            if themeManager.separateDarkTheme {
                settingsCardRow(topGap: SettingsCardMetrics.groupTopGap) {
                    Picker("编辑模式", selection: Binding<Bool>(
                        get: { editingDarkMode },
                        set: { newValue in
                            editingDarkMode = newValue
                            themeManager.activateThemeMode(newValue)
                            syncEditingTheme()
                        }
                    )) {
                        Text("亮色主题").tag(false)
                        Text("深色主题").tag(true)
                    }
                    .pickerStyle(.segmented)
                }
            }

            settingsCardRow(
                topGap: themeManager.separateDarkTheme
                    ? SettingsCardMetrics.rowGap / 2
                    : SettingsCardMetrics.groupTopGap
            ) {
                LazyVGrid(columns: themeGridColumns, spacing: 14) {
                    ForEach(filteredThemes) { theme in
                        themeCard(theme)
                    }
                    if searchText.isEmpty {
                        addThemeCard
                    }
                }
                .animation(.none, value: searchText)
            }

            settingsCardRow(topGap: SettingsCardMetrics.groupTopGap) {
                Toggle("单独设置深色主题", isOn: Binding<Bool>(
                    get: { themeManager.separateDarkTheme },
                    set: { themeManager.separateDarkTheme = $0
                        if $0 {
                            syncEditingModeWithActiveTheme()
                        } else {
                            editingDarkMode = false
                        }
                    }
                ))
            }

            if themeManager.separateDarkTheme {
                settingsCardRow {
                    Toggle("跟随系统", isOn: Binding<Bool>(
                        get: { themeManager.followSystemTheme },
                        set: {
                            themeManager.setFollowSystemTheme($0)
                            syncEditingModeWithActiveTheme()
                            syncEditingTheme()
                        }
                    ))
                }
            }

            if let theme = editingTheme {
                let isEnabled = themeManager.isReaderThemeBindingEnabled(for: theme.id)
                settingsCardRow {
                    Toggle("绑定阅读主题", isOn: Binding<Bool>(
                        get: { themeManager.isReaderThemeBindingEnabled(for: theme.id) },
                        set: { themeManager.setReaderThemeBindingEnabled(for: theme.id, $0) }
                    ))
                }

                if isEnabled {
                    settingsCardRow {
                        Picker("浅色阅读主题", selection: Binding<String?>(
                            get: { themeManager.boundReaderThemeId(for: theme.id, slot: .light) },
                            set: { themeManager.setBoundReaderTheme($0, for: .light, appThemeId: theme.id) }
                        )) {
                            Text("未选中").tag(String?.none)
                            ForEach(readerThemeManager.lightThemes) { readerTheme in
                                Text(readerTheme.name).tag(readerTheme.id as String?)
                            }
                        }
                    }

                    settingsCardRow {
                        Picker("深色阅读主题", selection: Binding<String?>(
                            get: { themeManager.boundReaderThemeId(for: theme.id, slot: .dark) },
                            set: { themeManager.setBoundReaderTheme($0, for: .dark, appThemeId: theme.id) }
                        )) {
                            Text("未选中").tag(String?.none)
                            ForEach(readerThemeManager.darkThemes) { readerTheme in
                                Text(readerTheme.name).tag(readerTheme.id as String?)
                            }
                        }
                    }
                }
            }

            if let theme = editingTheme, themeManager.isReaderThemeBindingEnabled(for: theme.id) {
            }
        }
        .settingsCardListStyle()
        .searchable(text: $searchText, prompt: "搜索主题")
        .navigationTitle("主题切换")
        .navigationBarTitleDisplayMode(.inline)
    }

    // MARK: - 主题选择

    private let themeGridColumns = Array(repeating: GridItem(.flexible(), spacing: 12), count: 4)

    private var addThemeCard: some View {
        Button {
            newThemeName = ""
            showingSaveDialog = true
        } label: {
            VStack(spacing: 6) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10)
                        .fill(.quaternary)
                        .frame(height: 44)
                    Image(systemName: "plus")
                        .font(.title3)
                        .appThemeAccent()
                }
                Text("新建")
                    .font(.caption2)
                    .appThemeText(.secondary)
                    .lineLimit(1)
            }
        }
        .buttonStyle(.plain)
    }

    private func themeCard(_ theme: AppTheme) -> some View {
        let isSelected: Bool = {
            if themeManager.separateDarkTheme && editingDarkMode {
                return themeManager.darkThemeId == theme.id
            }
            return themeManager.currentThemeId == theme.id
        }()
        let bg = theme.defaultBackground
        let previewDark = themeManager.separateDarkTheme ? editingDarkMode : colorScheme == .dark
        let previewScheme: ColorScheme = previewDark ? .dark : .light

        return VStack(spacing: 6) {
            ZStack {
                RoundedRectangle(cornerRadius: 10)
                    .fill(
                        LinearGradient(
                            colors: previewDark
                                ? [bg.darkPrimaryColor, bg.darkSecondaryColor]
                                : [bg.lightPrimaryColor, bg.lightSecondaryColor],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(height: 44)

                HStack(spacing: 6) {
                    Circle()
                        .fill(Color(hex: previewDark ? (theme.darkAccentColorHex ?? theme.accentColorHex) : theme.accentColorHex))
                        .frame(width: 12, height: 12)

                    VStack(alignment: .leading, spacing: 4) {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(theme.textColor(.primary, colorScheme: previewScheme))
                            .frame(width: 32, height: 3)
                        RoundedRectangle(cornerRadius: 2)
                            .fill(theme.textColor(.secondary, colorScheme: previewScheme))
                            .frame(width: 26, height: 3)
                        RoundedRectangle(cornerRadius: 2)
                            .fill(theme.textColor(.tertiary, colorScheme: previewScheme))
                            .frame(width: 18, height: 3)
                    }
                }
                .padding(.horizontal, 8)
                .frame(maxWidth: .infinity, alignment: .leading)

                if isSelected {
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(themeAccentColor, lineWidth: 2.5)
                        .frame(height: 44)
                }

                if themeManager.isReaderThemeBindingEnabled(for: theme.id) {
                    Image(systemName: "link")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 16, height: 16)
                        .background(Circle().fill(themeAccentColor))
                        .padding(4)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                }
            }

            Text(theme.name)
                .font(.caption2)
                .appThemeText(.primary)
                .lineLimit(1)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(theme.name)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("appTheme.theme.\(theme.id)")
        .accessibilityValue(isSelected ? "selected" : "not selected")
        .onTapGesture {
            withAnimation(.easeInOut(duration: 0.3)) {
                themeManager.selectTheme(theme, editingDarkMode: editingDarkMode)
                editingTheme = theme
            }
        }
        .onLongPressGesture {
            guard !theme.isBuiltIn else { return }
            longPressedTheme = theme
            showingThemeActions = true
        }
        .confirmationDialog(
            theme.name,
            isPresented: Binding(
                get: { showingThemeActions && longPressedTheme?.id == theme.id },
                set: { if !$0 { showingThemeActions = false; longPressedTheme = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("重命名") {
                themeToRename = theme
                renameText = theme.name
                showingRenameDialog = true
            }
            Button("删除", role: .destructive) {
                themeToDelete = theme
                showingDeleteConfirm = true
            }
            Button("取消", role: .cancel) { }
        }
    }

    // MARK: - 强调色

    @ViewBuilder
    private var accentColorSection: some View {
        if var theme = editingTheme {
            let accentBinding = Binding<Color>(
                get: { Color(hex: theme.accentColorHex) },
                set: { theme.accentColorHex = $0.toHex(); editingTheme = theme; applyEdit() }
            )

            settingsCardRow(topGap: SettingsCardMetrics.groupTopGap) {
                ColorPicker("亮色模式", selection: accentBinding, supportsOpacity: false)
            }

            let hasDarkAccent = theme.darkAccentColorHex != nil

            settingsCardRow {
                Toggle("单独设置深色强调色", isOn: Binding<Bool>(
                    get: { hasDarkAccent },
                    set: {
                        if $0 {
                            theme.darkAccentColorHex = theme.accentColorHex
                        } else {
                            theme.darkAccentColorHex = nil
                        }
                        editingTheme = theme
                        applyEdit()
                    }
                ))
            }

            if hasDarkAccent {
                let darkAccentBinding = Binding<Color>(
                    get: { Color(hex: theme.darkAccentColorHex ?? theme.accentColorHex) },
                    set: { theme.darkAccentColorHex = $0.toHex(); editingTheme = theme; applyEdit() }
                )

                settingsCardRow {
                    ColorPicker("深色模式", selection: darkAccentBinding, supportsOpacity: false)
                }
            }
        }

    }

    // MARK: - 文字颜色

    @ViewBuilder
    private var textColorSection: some View {
        if var theme = editingTheme {
            settingsCardRow(topGap: SettingsCardMetrics.groupTopGap) {
                ColorPicker(
                    "亮色主文字",
                    selection: Binding<Color>(
                        get: { Color(hex: theme.primaryTextColorHex) },
                        set: { theme.primaryTextColorHex = $0.toHex(); editingTheme = theme; applyEdit() }
                    ),
                    supportsOpacity: false
                )
            }

            settingsCardRow {
                ColorPicker(
                    "亮色次级文字",
                    selection: Binding<Color>(
                        get: { Color(hex: theme.secondaryTextColorHex) },
                        set: { theme.secondaryTextColorHex = $0.toHex(); editingTheme = theme; applyEdit() }
                    ),
                    supportsOpacity: false
                )
            }

            settingsCardRow {
                ColorPicker(
                    "亮色弱文字",
                    selection: Binding<Color>(
                        get: { Color(hex: theme.tertiaryTextColorHex) },
                        set: { theme.tertiaryTextColorHex = $0.toHex(); editingTheme = theme; applyEdit() }
                    ),
                    supportsOpacity: false
                )
            }

            settingsCardRow {
                ColorPicker(
                    "深色主文字",
                    selection: Binding<Color>(
                        get: { Color(hex: theme.darkPrimaryTextColorHex) },
                        set: { theme.darkPrimaryTextColorHex = $0.toHex(); editingTheme = theme; applyEdit() }
                    ),
                    supportsOpacity: false
                )
            }

            settingsCardRow {
                ColorPicker(
                    "深色次级文字",
                    selection: Binding<Color>(
                        get: { Color(hex: theme.darkSecondaryTextColorHex) },
                        set: { theme.darkSecondaryTextColorHex = $0.toHex(); editingTheme = theme; applyEdit() }
                    ),
                    supportsOpacity: false
                )
            }

            settingsCardRow {
                ColorPicker(
                    "深色弱文字",
                    selection: Binding<Color>(
                        get: { Color(hex: theme.darkTertiaryTextColorHex) },
                        set: { theme.darkTertiaryTextColorHex = $0.toHex(); editingTheme = theme; applyEdit() }
                    ),
                    supportsOpacity: false
                )
            }
        }

    }

    // MARK: - 字体

    @ViewBuilder
    private var fontSection: some View {
        if var theme = editingTheme {
            let fonts = CustomFontService.shared.importedFonts

            settingsCardRow(topGap: SettingsCardMetrics.groupTopGap) {
                Picker("字体", selection: Binding<String>(
                    get: { theme.fontFamily ?? "System" },
                    set: { theme.fontFamily = $0 == "System" ? nil : $0; editingTheme = theme; applyEdit() }
                )) {
                    Text("系统默认").tag("System")
                    ForEach(fonts) { font in
                        Text(font.managementDisplayName).tag(font.postScriptName)
                    }
                }
            }
        }

    }

    // MARK: - 分类入口

    @ViewBuilder
    private var interfaceNavigationSection: some View {
        settingsCardRow(topGap: SettingsCardMetrics.groupTopGap, action: { pushedAppearanceRoute = .readerInterface }) {
            settingsNavigationLabel(
                "阅读界面",
                systemImage: "book.pages",
                summary: editingTheme?.readerBottomToolbarStyle?.title
                    ?? readingSettings.readerBottomToolbarStyle.title
            )
        }

        if let theme = editingTheme {
            settingsCardRow(action: { pushedAppearanceRoute = .tabIcon }) {
                settingsNavigationLabel(
                    "Tab 栏",
                    systemImage: "rectangle.bottomthird.inset.filled",
                    summary: theme.hideTabText == true ? "仅图标" : "图标与文字"
                )
            }

            settingsCardRow(action: { pushedAppearanceRoute = .bookshelf }) {
                settingsNavigationLabel(
                    "书架",
                    systemImage: "books.vertical",
                    summary: "\(BookshelfGridColumnSetting.sanitize(theme.bookshelfGridColumnCount)) 列 · \(Int(BookshelfListCardSizing.clampedHeight(theme.bookshelfListCardHeight).rounded())) pt"
                )
            }

            settingsCardRow(action: { pushedAppearanceRoute = .defaultCover }) {
                let coverCount = theme.coverImageDatas.count + theme.darkCoverImageDatas.count
                settingsNavigationLabel(
                    "默认封面",
                    systemImage: "book.closed",
                    summary: coverCount > 0 ? "\(coverCount) 张" : "系统默认"
                )
            }

            settingsCardRow(action: { pushedAppearanceRoute = .splash }) {
                settingsNavigationLabel(
                    "启动图",
                    systemImage: "rectangle.portrait.on.rectangle.portrait",
                    summary: splashSummary(for: theme)
                )
            }
        }
    }

    @ViewBuilder
    private var appearanceNavigationSection: some View {
        settingsCardRow(topGap: SettingsCardMetrics.groupTopGap, action: { pushedAppearanceRoute = .basicAppearance }) {
            settingsNavigationLabel(
                "颜色与字体",
                systemImage: "paintpalette",
                summary: fontSummary
            )
        }

        settingsCardRow(action: { pushedAppearanceRoute = .pageBackground }) {
            settingsNavigationLabel(
                "页面背景",
                systemImage: "photo.on.rectangle.angled",
                summary: pageBackgroundSummary
            )
        }

        settingsCardRow(action: { pushedAppearanceRoute = .effects }) {
            settingsNavigationLabel(
                "界面效果",
                systemImage: "circle.lefthalf.filled",
                summary: effectsSummary
            )
        }

        if let theme = editingTheme {
            settingsCardRow(action: { pushedAppearanceRoute = .cardBackground }) {
                settingsNavigationLabel(
                    "卡片背景",
                    systemImage: "rectangle.stack",
                    summary: theme.cardBackground.isEnabled ? "已开启" : "关闭"
                )
            }
        }
    }

    private var basicAppearanceSettingsDestination: some View {
        List {
            accentColorSection
            textColorSection
            fontSection
        }
        .settingsCardListStyle()
        .navigationTitle("颜色与字体")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var pageBackgroundSettingsDestination: some View {
        List {
            backgroundSection
            previewSection
        }
        .settingsCardListStyle()
        .navigationTitle("页面背景")
        .navigationBarTitleDisplayMode(.inline)
        .copiedFileImporter(
            isPresented: $showingBackgroundImageFileImporter,
            allowedContentTypes: [.image]
        ) { result in
            handleBackgroundImageFileImport(result)
        }
        .lfPhotosPicker(
            isPresented: $showingBackgroundImagePhotoPicker,
            selection: $bgPhotoItem,
            matching: .images
        )
        .lfOnChange(of: bgPhotoItem) {
            loadBgPhoto()
        }
    }

    private var effectsSettingsDestination: some View {
        List {
            glassEffectSection
        }
        .settingsCardListStyle()
        .navigationTitle("界面效果")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func settingsNavigationLabel(
        _ title: String,
        systemImage: String,
        summary: String? = nil
    ) -> some View {
        HStack(spacing: 12) {
            AppThemeSettingsLabel(title, systemImage: systemImage)
                .layoutPriority(1)
            Spacer(minLength: 8)
            if let summary {
                Text(summary)
                    .font(.subheadline)
                    .lineLimit(1)
                    .appThemeText(.secondary)
            }
            // 卡片是自绘的，系统 chevron 会落在卡片外面，所以自己画
            Image(systemName: "chevron.right")
                .font(.system(size: 13, weight: .semibold))
                .appThemeText(.tertiary)
        }
    }

    private var fontSummary: String {
        guard let fontFamily = editingTheme?.fontFamily else { return "系统默认" }
        return CustomFontService.shared.importedFonts.first(where: { $0.postScriptName == fontFamily })?.managementDisplayName
            ?? fontFamily
    }

    private var pageBackgroundSummary: String {
        guard let theme = editingTheme else { return "全局默认" }
        let customCount = theme.tabBackgrounds.count
        return customCount > 0 ? "\(customCount) 个独立页面" : "全局默认"
    }

    private var effectsSummary: String {
        guard let theme = editingTheme else { return "系统" }
        if theme.disableGlassEffect { return "透明" }
        if theme.enableFrostedGlass { return "毛玻璃" }
        return "系统"
    }

    private func splashSummary(for theme: AppTheme) -> String {
        let lightCount = theme.splashImageDatas.count
        let darkCount = theme.darkSplashImageDatas.count
        guard theme.splashEnabled, lightCount > 0 || darkCount > 0 else { return "关" }
        return String(format: "亮%d / 暗%d · %.1fs", lightCount, darkCount, theme.splashDuration)
    }

    // MARK: - 液态玻璃

    @ViewBuilder
    private var glassEffectSection: some View {
        if var theme = editingTheme {
            settingsCardRow(topGap: SettingsCardMetrics.groupTopGap) {
                Toggle("透明模式", isOn: Binding<Bool>(
                    get: { theme.disableGlassEffect },
                    set: {
                        theme.disableGlassEffect = $0
                        if $0 { theme.enableFrostedGlass = false }
                        editingTheme = theme; applyEdit()
                    }
                ))
            }

            if theme.disableGlassEffect {
                settingsCardRow {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("不透明度")
                            Spacer()
                            Text("\(Int(theme.transparentModeOpacity * 100))%")
                                .appThemeText(.secondary)
                        }
                        Slider(value: Binding<Double>(
                            get: { theme.transparentModeOpacity },
                            set: { theme.transparentModeOpacity = $0; editingTheme = theme }
                        ), in: 0...1.0, step: 0.05) { editing in
                            if !editing { applyEdit() }
                        }
                    }
                }
            }

            settingsCardRow {
                Toggle("毛玻璃", isOn: Binding<Bool>(
                    get: { theme.enableFrostedGlass },
                    set: {
                        theme.enableFrostedGlass = $0
                        if $0 { theme.disableGlassEffect = false }
                        editingTheme = theme; applyEdit()
                    }
                ))
            }

            if theme.enableFrostedGlass {
                settingsCardRow {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("不透明度")
                            Spacer()
                            Text("\(Int(theme.frostedGlassOpacity * 100))%")
                                .appThemeText(.secondary)
                        }
                        Slider(value: Binding<Double>(
                            get: { theme.frostedGlassOpacity },
                            set: { theme.frostedGlassOpacity = $0; editingTheme = theme }
                        ), in: 0.1...1.0, step: 0.05) { editing in
                            if !editing { applyEdit() }
                        }
                    }
                }
            }

            settingsCardRow {
                Toggle("阅读半屏卡片跟随外观", isOn: Binding<Bool>(
                    get: { theme.readerToolbarCardsFollowAppearance },
                    set: {
                        theme.readerToolbarCardsFollowAppearance = $0
                        editingTheme = theme; applyEdit()
                    }
                ))
            }

            settingsCardRow {
                Toggle("进度条跟随外观", isOn: Binding<Bool>(
                    get: { theme.progressBarsFollowAppearance },
                    set: {
                        theme.progressBarsFollowAppearance = $0
                        editingTheme = theme; applyEdit()
                    }
                ))
            }

            settingsCardRow(topGap: SettingsCardMetrics.groupTopGap) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("光晕强度")
                        Spacer()
                        Text("\(Int(theme.glowIntensity * 100))%")
                            .appThemeText(.secondary)
                    }
                    Slider(value: Binding<Double>(
                        get: { theme.glowIntensity },
                        set: { theme.glowIntensity = $0; editingTheme = theme }
                    ), in: 0...1, step: 0.05) { editing in
                        if !editing { applyEdit() }
                    }
                }
            }

        }
    }

    // MARK: - 每 Tab 页背景

    @ViewBuilder
    private var backgroundSection: some View {
        settingsCardRow(topGap: SettingsCardMetrics.groupTopGap) {
            Picker("编辑范围", selection: $selectedTabForBg) {
                Text("全局默认").tag(nil as TabPage?)
                ForEach(TabPage.allCases, id: \.self) { tab in
                    Text(tab.displayName).tag(tab as TabPage?)
                }
            }
        }

        if let theme = editingTheme {
            if let tab = selectedTabForBg {
                // 编辑单个 Tab
                let hasCustom = theme.hasCustomBackground(for: tab)

                settingsCardRow {
                    Toggle("使用独立背景", isOn: Binding<Bool>(
                        get: { hasCustom },
                        set: { enabled in
                            var t = theme
                            if enabled {
                                t.setBackground(t.defaultBackground, for: tab)
                            } else {
                                t.setBackground(nil, for: tab)
                            }
                            editingTheme = t
                            applyEdit()
                        }
                    ))
                }

                if hasCustom {
                    backgroundEditor(
                        theme.background(for: tab),
                        for: tab,
                        firstTopGap: SettingsCardMetrics.rowGap / 2
                    )
                } else {
                    settingsCardRow {
                        Text("当前使用全局默认背景")
                            .font(.caption)
                            .appThemeText(.secondary)
                    }
                }
            } else {
                // 编辑全局默认
                backgroundEditor(theme.defaultBackground, for: nil)
            }
        }
    }

    @ViewBuilder
    private func backgroundEditor(
        _ bg: TabBackground,
        for tab: TabPage?,
        firstTopGap: CGFloat = SettingsCardMetrics.groupTopGap
    ) -> some View {
        let lightPrimaryBinding = Binding<Color>(
            get: { bg.lightPrimaryColor },
            set: { updateBackground(tab: tab) { $0.lightPrimaryColorHex = $1.toHex() }($0) }
        )
        let lightSecondaryBinding = Binding<Color>(
            get: { bg.lightSecondaryColor },
            set: { updateBackground(tab: tab) { $0.lightSecondaryColorHex = $1.toHex() }($0) }
        )
        let darkPrimaryBinding = Binding<Color>(
            get: { bg.darkPrimaryColor },
            set: { updateBackground(tab: tab) { $0.darkPrimaryColorHex = $1.toHex() }($0) }
        )
        let darkSecondaryBinding = Binding<Color>(
            get: { bg.darkSecondaryColor },
            set: { updateBackground(tab: tab) { $0.darkSecondaryColorHex = $1.toHex() }($0) }
        )

        settingsCardRow(topGap: firstTopGap) {
            ColorPicker("亮色主色调", selection: lightPrimaryBinding, supportsOpacity: false)
        }

        settingsCardRow {
            ColorPicker("亮色辅色调", selection: lightSecondaryBinding, supportsOpacity: false)
        }

        settingsCardRow {
            ColorPicker("深色主色调", selection: darkPrimaryBinding, supportsOpacity: false)
        }

        settingsCardRow {
            ColorPicker("深色辅色调", selection: darkSecondaryBinding, supportsOpacity: false)
        }

        // 亮色背景图
        settingsCardRow {
            HStack {
                Text("亮色背景图")
                Spacer()
                ImageImportSourceMenu(
                    title: bg.hasBackgroundImage ? "更换" : "选择",
                    importFromPhotos: {
                        backgroundImageImportTarget = BackgroundImageImportTarget(tab: tab, isDark: false)
                        showingBackgroundImagePhotoPicker = true
                    },
                    importFromFiles: {
                        backgroundImageImportTarget = BackgroundImageImportTarget(tab: tab, isDark: false)
                        showingBackgroundImageFileImporter = true
                    }
                )
                if bg.hasBackgroundImage {
                    Button(role: .destructive) {
                        removeBgImage(for: tab, isDark: false)
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                    .buttonStyle(.plain)
                }
            }
        }

        if bg.hasBackgroundImage {
            settingsCardRow {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("不透明度")
                        Spacer()
                        Text("\(Int(bg.backgroundImageOpacity * 100))%")
                            .appThemeText(.secondary)
                    }
                    Slider(value: Binding<Double>(
                        get: { bg.backgroundImageOpacity },
                        set: { val in updateBackgroundLocal(tab: tab) { bg, _ in bg.backgroundImageOpacity = val }(Color.clear) }
                    ), in: 0.1...1.0, step: 0.05) { editing in
                        if !editing { applyEdit() }
                    }
                }
            }
        }

        // 深色背景图
        settingsCardRow {
            HStack {
                Text("深色背景图")
                Spacer()
                ImageImportSourceMenu(
                    title: bg.hasDarkBackgroundImage ? "更换" : "选择",
                    importFromPhotos: {
                        backgroundImageImportTarget = BackgroundImageImportTarget(tab: tab, isDark: true)
                        showingBackgroundImagePhotoPicker = true
                    },
                    importFromFiles: {
                        backgroundImageImportTarget = BackgroundImageImportTarget(tab: tab, isDark: true)
                        showingBackgroundImageFileImporter = true
                    }
                )
                if bg.hasDarkBackgroundImage {
                    Button(role: .destructive) {
                        removeBgImage(for: tab, isDark: true)
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                    .buttonStyle(.plain)
                }
            }
        }

        if bg.hasDarkBackgroundImage {
            settingsCardRow {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("不透明度")
                        Spacer()
                        Text("\(Int(bg.darkBackgroundImageOpacity * 100))%")
                            .appThemeText(.secondary)
                    }
                    Slider(value: Binding<Double>(
                        get: { bg.darkBackgroundImageOpacity },
                        set: { val in updateBackgroundLocal(tab: tab) { bg, _ in bg.darkBackgroundImageOpacity = val }(Color.clear) }
                    ), in: 0.1...1.0, step: 0.05) { editing in
                        if !editing { applyEdit() }
                    }
                }
            }
        }
    }

    // MARK: - 预览

    @ViewBuilder
    private var previewSection: some View {
        ZStack {
            ColorMixedBackground(tabPage: selectedTabForBg)

            if let theme = editingTheme {
                let previewScheme = themeManager.effectiveColorScheme(for: colorScheme)
                VStack(spacing: 10) {
                    Text("背景预览")
                        .font(.headline)
                        .foregroundStyle(theme.textColor(.primary, colorScheme: previewScheme))
                    Text("\(selectedTabForBg?.displayName ?? "全局默认") · \(previewScheme == .dark ? "暗色" : "亮色")模式")
                        .font(.caption)
                        .foregroundStyle(theme.textColor(.secondary, colorScheme: previewScheme))
                    Text("弱文字样例")
                        .font(.caption2)
                        .foregroundStyle(theme.textColor(.tertiary, colorScheme: previewScheme))
                }
                .padding(.vertical, 40)
            }
        }
        .frame(height: 200)
        .clipShape(RoundedRectangle(cornerRadius: SettingsCardMetrics.cardCornerRadius, style: .continuous))
        .listRowInsets(
            EdgeInsets(
                top: SettingsCardMetrics.groupTopGap,
                leading: SettingsCardMetrics.cardSideMargin,
                bottom: SettingsCardMetrics.rowGap / 2,
                trailing: SettingsCardMetrics.cardSideMargin
            )
        )
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
    }

    // MARK: - 操作按钮

    @ViewBuilder
    private var actionSection: some View {
        settingsCardRow(
            topGap: SettingsCardMetrics.groupTopGap,
            action: {
                guard let theme = editingTheme else { return }
                do {
                    let url = try themeManager.exportTheme(theme)
                    presentShareSheet(url: url)
                } catch {
                    importErrorMessage = error.localizedDescription
                    showingImportError = true
                }
            }
        ) {
            AppThemeSettingsLabel("导出主题", systemImage: "square.and.arrow.up")
        }

        settingsCardRow(
            action: {
                showingThemeFileImporter = true
            }
        ) {
            AppThemeSettingsLabel("导入主题", systemImage: "square.and.arrow.down")
        }

        if let theme = editingTheme, !theme.isBuiltIn {
            settingsCardRow(
                action: {
                    themeToDelete = theme
                    showingDeleteConfirm = true
                }
            ) {
                Label("删除主题", systemImage: "trash")
            }
        }

        if let theme = editingTheme, theme.isBuiltIn {
            settingsCardRow(
                action: {
                    if let builtIn = AppTheme.builtInThemes.first(where: { $0.id == theme.id }) {
                        editingTheme = builtIn
                        themeManager.resetBuiltInThemeToDefault(id: builtIn.id)
                    }
                }
            ) {
                AppThemeSettingsLabel("重置为默认", systemImage: "arrow.counterclockwise")
            }
        }
    }

    // MARK: - 辅助方法

    /// 根据当前实际生效槽位同步编辑模式
    private func syncEditingModeWithActiveTheme() {
        guard themeManager.separateDarkTheme else {
            editingDarkMode = false
            return
        }
        editingDarkMode = themeManager.activeThemeModeIsDark
    }

    /// 根据当前编辑模式同步 editingTheme
    private func syncEditingTheme() {
        if themeManager.separateDarkTheme && editingDarkMode {
            if let darkId = themeManager.darkThemeId,
               let theme = themeManager.themes.first(where: { $0.id == darkId }) {
                editingTheme = theme
            } else {
                editingTheme = themeManager.currentTheme
            }
        } else {
            let id = themeManager.currentThemeId
            editingTheme = themeManager.themes.first(where: { $0.id == id }) ?? themeManager.currentTheme
        }
    }

    private func applyEdit() {
        guard let theme = editingTheme else { return }
        themeManager.updateTheme(theme)
    }

    private func updateBackground(tab: TabPage?, mutate: @escaping (inout TabBackground, Color) -> Void) -> (Color) -> Void {
        return { color in
            guard var theme = editingTheme else { return }
            if let tab {
                var bg = theme.background(for: tab)
                mutate(&bg, color)
                theme.setBackground(bg, for: tab)
            } else {
                mutate(&theme.defaultBackground, color)
            }
            editingTheme = theme
            applyEdit()
        }
    }

    /// 仅更新本地 editingTheme 不提交（用于 Slider 拖动中）
    private func updateBackgroundLocal(tab: TabPage?, mutate: @escaping (inout TabBackground, Color) -> Void) -> (Color) -> Void {
        return { color in
            guard var theme = editingTheme else { return }
            if let tab {
                var bg = theme.background(for: tab)
                mutate(&bg, color)
                theme.setBackground(bg, for: tab)
            } else {
                mutate(&theme.defaultBackground, color)
            }
            editingTheme = theme
        }
    }

    private func saveNewTheme() {
        guard !newThemeName.isEmpty, let theme = editingTheme else { return }
        let newTheme = themeManager.saveAsNewTheme(name: newThemeName, basedOn: theme, editingDarkMode: editingDarkMode)
        editingTheme = newTheme
    }

    private func confirmDeleteTheme() {
        if let theme = themeToDelete {
            themeManager.deleteTheme(id: theme.id)
            if editingTheme?.id == theme.id {
                editingTheme = themeManager.currentTheme
            }
            themeToDelete = nil
        }
    }

    private func renameTheme() {
        guard var theme = themeToRename, !renameText.isEmpty else {
            themeToRename = nil
            return
        }
        theme.name = renameText
        themeManager.updateTheme(theme)
        if editingTheme?.id == theme.id {
            editingTheme = theme
        }
        themeToRename = nil
    }

    private func handleThemeFileImport(_ result: Result<URL, Error>) {
        do {
            let url = try result.get()
            let imported = try themeManager.importTheme(from: url)
            themeManager.selectTheme(imported, editingDarkMode: editingDarkMode)
            editingTheme = imported
        } catch {
            importErrorMessage = error.localizedDescription
            showingImportError = true
        }
    }

    private func handleBackgroundImageFileImport(_ result: Result<URL, Error>) {
        guard let target = backgroundImageImportTarget else { return }
        defer { backgroundImageImportTarget = nil }

        do {
            let url = try result.get()
            guard let imageData = loadBackgroundImageData(from: url) else {
                throw ThemeImageImportError.invalidImage
            }
            setBackgroundImageData(imageData, for: target.tab, isDark: target.isDark)
        } catch {
            importErrorMessage = error.localizedDescription
            showingImportError = true
        }
    }

    private func loadBgPhoto() {
        guard let item = bgPhotoItem else { return }
        Task {
            if let data = try? await item.loadTransferable(type: Data.self),
               let target = backgroundImageImportTarget,
               let image = UIImage(data: data),
               let imageData = AppThemeManager.processBackgroundImage(image) {
                setBackgroundImageData(imageData, for: target.tab, isDark: target.isDark)
            }
            bgPhotoItem = nil
            backgroundImageImportTarget = nil
        }
    }

    private func loadBackgroundImageData(from url: URL) -> Data? {
        let needsScopedAccess = url.startAccessingSecurityScopedResource()
        defer {
            if needsScopedAccess {
                url.stopAccessingSecurityScopedResource()
            }
        }

        guard let data = try? Data(contentsOf: url),
              let image = UIImage(data: data) else {
            return nil
        }
        return AppThemeManager.processBackgroundImage(image)
    }

    private func setBackgroundImageData(_ imageData: Data, for tab: TabPage?, isDark: Bool) {
        guard var theme = editingTheme else { return }
        if let tab {
            var bg = theme.background(for: tab)
            if isDark { bg.darkBackgroundImageData = imageData }
            else { bg.backgroundImageData = imageData }
            theme.setBackground(bg, for: tab)
        } else {
            if isDark { theme.defaultBackground.darkBackgroundImageData = imageData }
            else { theme.defaultBackground.backgroundImageData = imageData }
        }
        editingTheme = theme
        applyEdit()
    }

    private func removeBgImage(for tab: TabPage?, isDark: Bool) {
        guard var theme = editingTheme else { return }
        if let tab {
            var bg = theme.background(for: tab)
            if isDark { bg.darkBackgroundImageData = nil; bg.darkBackgroundImageFile = nil }
            else { bg.backgroundImageData = nil; bg.backgroundImageFile = nil }
            theme.setBackground(bg, for: tab)
        } else {
            if isDark { theme.defaultBackground.darkBackgroundImageData = nil; theme.defaultBackground.darkBackgroundImageFile = nil }
            else { theme.defaultBackground.backgroundImageData = nil; theme.defaultBackground.backgroundImageFile = nil }
        }
        editingTheme = theme
        applyEdit()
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

private struct ReaderInterfaceAppearanceSettingsView: View {
    @ObservedObject private var settings = ReadingSettings.shared
    @ObservedObject private var themeManager = AppThemeManager.shared
    @Environment(\.colorScheme) private var colorScheme
    @State private var showingToolbarIconSettings = false

    let onBottomToolbarStyleChanged: () -> Void

    private var themeColorScheme: ColorScheme {
        themeManager.effectiveColorScheme(for: colorScheme)
    }

    var body: some View {
        List {
            bottomToolbarSection
            toolbarIconSection
        }
        .settingsCardListStyle()
        .navigationTitle("阅读界面")
        .navigationBarTitleDisplayMode(.inline)
        .lfNavigationDestination(isPresented: $showingToolbarIconSettings) {
            ReaderToolbarIconSettingsView()
        }
    }

    @ViewBuilder
    private var bottomToolbarSection: some View {
        settingsCardRow(topGap: SettingsCardMetrics.groupTopGap) {
            Picker("底栏样式", selection: bottomToolbarStyleBinding) {
                ForEach(ReaderBottomToolbarStyle.allCases) { style in
                    Text(style.title).tag(style)
                }
            }
            .pickerStyle(.menu)
        }

    }

    private var bottomToolbarStyleBinding: Binding<ReaderBottomToolbarStyle> {
        Binding(
            get: { themeManager.currentTheme.readerBottomToolbarStyle ?? settings.readerBottomToolbarStyle },
            set: { style in
                settings.readerBottomToolbarStyle = style
                var theme = themeManager.currentTheme
                theme.readerBottomToolbarStyle = style
                themeManager.updateTheme(theme)
                onBottomToolbarStyleChanged()
            }
        )
    }

    @ViewBuilder
    private var toolbarIconSection: some View {
        settingsCardRow(topGap: SettingsCardMetrics.groupTopGap, action: { showingToolbarIconSettings = true }) {
            HStack(spacing: 12) {
                Text("阅读工具栏图标")
                Spacer(minLength: 8)
                toolbarIconPreview
                // 卡片是自绘的，系统 chevron 会落在卡片外面，所以自己画
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .appThemeText(.tertiary)
            }
        }

    }

    private var toolbarIconPreview: some View {
        HStack(spacing: 6) {
            ForEach(ReaderToolbarButton.allCases, id: \.self) { button in
                let icon = currentToolbarIcon(for: button)
                if icon.type == .custom, let data = icon.imageData, let uiImage = UIImage(data: data) {
                    Image(uiImage: uiImage)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 18, height: 18)
                } else {
                    Image(systemName: icon.sfSymbolName ?? button.defaultSFSymbol)
                        .font(.system(size: 12))
                        .appThemeAccent()
                }
            }
        }
    }

    private func currentToolbarIcon(for button: ReaderToolbarButton) -> TabIcon {
        if themeColorScheme == .dark, let darkIcon = themeManager.currentTheme.darkReaderToolbarIcons?[button] {
            return darkIcon
        }
        return themeManager.currentTheme.readerToolbarIcons?[button] ?? .sfSymbol(button.defaultSFSymbol)
    }
}

private struct BackgroundImageImportTarget {
    let tab: TabPage?
    let isDark: Bool
}

private enum ThemeImageImportError: LocalizedError {
    case invalidImage

    var errorDescription: String? {
        "无法读取图片文件"
    }
}
