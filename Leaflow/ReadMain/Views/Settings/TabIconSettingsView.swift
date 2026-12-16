import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

struct TabIconSettingsView: View {
    @ObservedObject var themeManager = AppThemeManager.shared
    @State private var editingTheme: AppTheme?
    @State private var hasChanges = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    
    // PhotosPicker 状态
    @State private var pickerTab: TabPage?
    @State private var pickerIsSelected: Bool = false
    @State private var pickerIsDark: Bool = false
    @State private var pickerItem: LFPhotosPickerItem?
    @State private var showingIconPhotoPicker = false
    @State private var showingIconFileImporter = false
    @State private var importErrorMessage: String?
    @State private var showingImportError = false

    private var themeColorScheme: ColorScheme {
        themeManager.effectiveColorScheme(for: colorScheme)
    }

    private var themeAccentColor: Color {
        themeManager.accentColor(for: themeColorScheme)
    }
    
    var body: some View {
        content
            .navigationTitle("Tab 栏")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    if hasChanges {
                        Button("保存") {
                            applyEdit()
                        }
                        .font(.body.weight(.semibold))
                    }
                }
            }
            .onAppear { editingTheme = themeManager.currentTheme }
            .lfOnChange(of: themeManager.currentThemeId) {
                editingTheme = themeManager.currentTheme
                hasChanges = false
            }
            .copiedFileImporter(isPresented: $showingIconFileImporter, allowedContentTypes: [.image]) { result in
                handleIconFileImport(result)
            }
            .lfPhotosPicker(isPresented: $showingIconPhotoPicker, selection: $pickerItem, matching: .images)
            .lfOnChange(of: pickerItem) {
                guard let tab = pickerTab, pickerItem != nil else { return }
                loadIcon(for: tab, isSelected: pickerIsSelected, isDark: pickerIsDark)
            }
            .alert("导入失败", isPresented: $showingImportError) {
                Button("确定", role: .cancel) { }
            } message: {
                Text(importErrorMessage ?? "无法读取图片文件")
            }
    }

    @ViewBuilder
    private var content: some View {
        editorList
    }

    private var editorList: some View {
        List {
            tabBarDisplaySection
            iconSizeSection

            ForEach(TabPage.allCases, id: \.self) { tab in
                tabSection(tab)
            }
        }
        .settingsCardListStyle()
    }

    @ViewBuilder
    private var tabBarDisplaySection: some View {
        if var theme = editingTheme {
            settingsCardRow(topGap: SettingsCardMetrics.groupTopGap) {
                Toggle("显示标签文字", isOn: Binding<Bool>(
                    get: { theme.hideTabText != true },
                    set: {
                        theme.hideTabText = !$0
                        editingTheme = theme
                        hasChanges = true
                    }
                ))
            }

            settingsCardRow {
                Toggle("经典底栏", isOn: Binding(
                    get: { theme.useClassicTabBar },
                    set: {
                        theme.useClassicTabBar = $0
                        editingTheme = theme
                        hasChanges = true
                    }
                ))
            }
        }
    }

    // MARK: - 图标大小

    @ViewBuilder
    private var iconSizeSection: some View {
        if var theme = editingTheme {
            let size = Binding<CGFloat>(
                get: { theme.tabIconSize ?? 28 },
                set: {
                    theme.tabIconSize = ($0 == 28) ? nil : $0
                    editingTheme = theme
                    hasChanges = true
                }
            )

            settingsCardRow(topGap: SettingsCardMetrics.groupTopGap) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("图标大小")
                        Spacer()
                        Text("\(Int(size.wrappedValue)) pt")
                            .appThemeText(.secondary)
                    }
                    Slider(value: size, in: 16...80, step: 1)
                }
            }
        }

    }

    // MARK: - 每个 Tab 的图标设置

    @ViewBuilder
    private func tabSection(_ tab: TabPage) -> some View {
        settingsGroupHeader(tab.displayName)

        settingsCardRow {
            // 亮色 - 未选中图标
            iconRow(tab: tab, isSelected: false, isDark: false, label: "未选中")
        }

        settingsCardRow {
            // 亮色 - 选中图标
            iconRow(tab: tab, isSelected: true, isDark: false, label: "选中")
        }

        settingsCardRow {
            // 深色 - 未选中图标
            iconRow(tab: tab, isSelected: false, isDark: true, label: "深色未选中")
        }

        settingsCardRow {
            // 深色 - 选中图标
            iconRow(tab: tab, isSelected: true, isDark: true, label: "深色选中")
        }
    }
    
    private func iconRow(tab: TabPage, isSelected: Bool, isDark: Bool, label: String) -> some View {
        HStack {
            // 图标预览
            iconPreview(tab: tab, isSelected: isSelected, isDark: isDark)
                .frame(width: 28, height: 28)
            
            Text(label)
                .foregroundStyle(isSelected ? .primary : .secondary)
            
            Spacer()
            
            ImageImportSourceMenu(
                title: "选择图片",
                importFromPhotos: {
                    pickerTab = tab
                    pickerIsSelected = isSelected
                    pickerIsDark = isDark
                    pickerItem = nil
                    showingIconPhotoPicker = true
                },
                importFromFiles: {
                    pickerTab = tab
                    pickerIsSelected = isSelected
                    pickerIsDark = isDark
                    pickerItem = nil
                    showingIconFileImporter = true
                }
            )
            
            // 恢复默认
            if hasOwnCustomIcon(tab: tab, isSelected: isSelected, isDark: isDark) {
                Button {
                    resetIcon(tab: tab, isSelected: isSelected, isDark: isDark)
                } label: {
                    Text("恢复")
                        .font(.themed(.caption))
                        .foregroundStyle(.red)
                }
                .buttonStyle(.plain)
            }
        }
    }
    
    // MARK: - 图标预览
    
    @ViewBuilder
    private func iconPreview(tab: TabPage, isSelected: Bool, isDark: Bool) -> some View {
        let icon = currentIcon(tab: tab, isSelected: isSelected, isDark: isDark)
        if icon.type == .custom, let data = icon.imageData, let uiImage = UIImage(data: data) {
            Image(uiImage: uiImage)
                .resizable()
                .scaledToFit()
        } else {
            Image(systemName: icon.sfSymbolName ?? tab.defaultSFSymbol)
                .resizable()
                .scaledToFit()
                .foregroundStyle(isSelected ? themeAccentColor : themeManager.primaryTextColor(for: themeColorScheme))
        }
    }
    
    // MARK: - 辅助方法
    
    private func currentIcon(tab: TabPage, isSelected: Bool, isDark: Bool) -> TabIcon {
        guard let theme = editingTheme else {
            return .sfSymbol(tab.defaultSFSymbol)
        }
        if isDark {
            if isSelected {
                return theme.darkSelectedTabIcons?[tab] ?? theme.darkTabIcons?[tab] ?? theme.selectedTabIcons?[tab] ?? theme.tabIcons[tab]
            }
            return theme.darkTabIcons?[tab] ?? theme.tabIcons[tab]
        }
        if isSelected {
            return theme.selectedTabIcons?[tab] ?? theme.tabIcons[tab]
        }
        return theme.tabIcons[tab]
    }
    
    /// 检查指定位置是否有自己的自定义图标（非继承）
    private func hasOwnCustomIcon(tab: TabPage, isSelected: Bool, isDark: Bool) -> Bool {
        guard let theme = editingTheme else { return false }
        let icon: TabIcon?
        if isDark {
            icon = isSelected ? theme.darkSelectedTabIcons?[tab] : theme.darkTabIcons?[tab]
        } else {
            icon = isSelected ? theme.selectedTabIcons?[tab] : theme.tabIcons[tab]
        }
        return icon?.type == .custom
    }
    
    private func resetIcon(tab: TabPage, isSelected: Bool, isDark: Bool) {
        guard var theme = editingTheme else { return }
        let defaultIcon = TabIcon.sfSymbol(tab.defaultSFSymbol)
        
        if isDark {
            if isSelected {
                theme.darkSelectedTabIcons?[tab] = defaultIcon
                if theme.darkSelectedTabIcons == .default { theme.darkSelectedTabIcons = nil }
            } else {
                theme.darkTabIcons?[tab] = defaultIcon
                if theme.darkTabIcons == .default { theme.darkTabIcons = nil }
            }
        } else {
            if isSelected {
                if theme.selectedTabIcons != nil {
                    theme.selectedTabIcons![tab] = defaultIcon
                    if theme.selectedTabIcons == .default { theme.selectedTabIcons = nil }
                }
            } else {
                theme.tabIcons[tab] = defaultIcon
            }
        }
        editingTheme = theme
        hasChanges = true
    }
    
    private func loadIcon(for tab: TabPage, isSelected: Bool, isDark: Bool) {
        guard let item = pickerItem else { return }
        Task {
            if let data = try? await item.loadTransferable(type: Data.self),
               let image = UIImage(data: data),
               let iconData = AppThemeManager.processTabIcon(image) {
                setIconData(iconData, for: tab, isSelected: isSelected, isDark: isDark)
            }
            pickerItem = nil
        }
    }

    private func handleIconFileImport(_ result: Result<URL, Error>) {
        guard let tab = pickerTab else { return }

        do {
            let url = try result.get()
            guard let iconData = loadTabIconData(from: url) else {
                throw TabIconImportError.invalidImage
            }
            setIconData(iconData, for: tab, isSelected: pickerIsSelected, isDark: pickerIsDark)
        } catch {
            importErrorMessage = error.localizedDescription
            showingImportError = true
        }
    }

    private func loadTabIconData(from url: URL) -> Data? {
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
        return AppThemeManager.processTabIcon(image)
    }

    private func setIconData(_ iconData: Data, for tab: TabPage, isSelected: Bool, isDark: Bool) {
        guard var theme = editingTheme else { return }

        if isDark {
            if isSelected {
                if theme.darkSelectedTabIcons == nil {
                    theme.darkSelectedTabIcons = theme.darkTabIcons ?? theme.selectedTabIcons ?? theme.tabIcons
                }
                theme.darkSelectedTabIcons![tab] = .custom(imageData: iconData)
            } else {
                if theme.darkTabIcons == nil {
                    theme.darkTabIcons = theme.tabIcons
                }
                theme.darkTabIcons![tab] = .custom(imageData: iconData)
            }
        } else {
            if isSelected {
                if theme.selectedTabIcons == nil {
                    theme.selectedTabIcons = theme.tabIcons
                }
                theme.selectedTabIcons![tab] = .custom(imageData: iconData)
            } else {
                theme.tabIcons[tab] = .custom(imageData: iconData)
            }
        }
        editingTheme = theme
        hasChanges = true
    }
    
    private func applyEdit() {
        guard let theme = editingTheme else { return }
        themeManager.updateTheme(theme)
        hasChanges = false
    }

}

private enum TabIconImportError: LocalizedError {
    case invalidImage

    var errorDescription: String? {
        "无法读取图片文件"
    }
}
