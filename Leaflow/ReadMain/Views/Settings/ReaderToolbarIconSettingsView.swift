import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

struct ReaderToolbarIconSettingsView: View {
    @ObservedObject var themeManager = AppThemeManager.shared
    @State private var editingTheme: AppTheme?
    @State private var hasChanges = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    
    // PhotosPicker 状态
    @State private var pickerButton: ReaderToolbarButton?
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
            .navigationTitle("阅读工具栏图标")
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
                guard let button = pickerButton, pickerItem != nil else { return }
                loadIcon(for: button, isDark: pickerIsDark)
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
            Group {
                iconSizeSection
                
                ForEach(ReaderToolbarButton.allCases, id: \.self) { button in
                    buttonSection(button)
                }
            }
            .glassListMultiRowSection()
        }
        .glassSettingsListStyle()
    }
    
    // MARK: - 图标大小
    
    private var iconSizeSection: some View {
        Section {
            if var theme = editingTheme {
                let size = Binding<CGFloat>(
                    get: { theme.readerToolbarIconSize ?? 17 },
                    set: {
                        theme.readerToolbarIconSize = ($0 == 17) ? nil : $0
                        editingTheme = theme
                        hasChanges = true
                    }
                )
                HStack {
                    Text("图标大小")
                    Spacer()
                    Text("\(Int(size.wrappedValue)) pt")
                        .appThemeText(.secondary)
                }
                Slider(value: size, in: 10...80, step: 1)
            }
        } footer: {
            Text("调整阅读工具栏图标的显示大小，默认 17 pt")
        }
    }
    
    // MARK: - 每个按钮的图标设置
    
    private func buttonSection(_ button: ReaderToolbarButton) -> some View {
        Section {
            iconRow(button: button, isDark: false, label: "亮色")
            iconRow(button: button, isDark: true, label: "深色")
        } header: {
            Text(button.displayName)
        }
    }
    
    private func iconRow(button: ReaderToolbarButton, isDark: Bool, label: String) -> some View {
        HStack {
            // 图标预览
            iconPreview(button: button, isDark: isDark)
                .frame(width: 28, height: 28)
            
            Text(label)
                .foregroundStyle(isDark ? .secondary : .primary)
            
            Spacer()
            
            ImageImportSourceMenu(
                title: "选择图片",
                importFromPhotos: {
                    pickerButton = button
                    pickerIsDark = isDark
                    pickerItem = nil
                    showingIconPhotoPicker = true
                },
                importFromFiles: {
                    pickerButton = button
                    pickerIsDark = isDark
                    pickerItem = nil
                    showingIconFileImporter = true
                }
            )
            
            // 恢复默认
            if hasOwnCustomIcon(button: button, isDark: isDark) {
                Button {
                    resetIcon(button: button, isDark: isDark)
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
    private func iconPreview(button: ReaderToolbarButton, isDark: Bool) -> some View {
        let icon = currentIcon(button: button, isDark: isDark)
        if icon.type == .custom, let data = icon.imageData, let uiImage = UIImage(data: data) {
            Image(uiImage: uiImage)
                .resizable()
                .scaledToFit()
        } else {
            Image(systemName: icon.sfSymbolName ?? button.defaultSFSymbol)
                .resizable()
                .scaledToFit()
                .foregroundStyle(themeAccentColor)
        }
    }
    
    // MARK: - 辅助方法
    
    private func currentIcon(button: ReaderToolbarButton, isDark: Bool) -> TabIcon {
        guard let theme = editingTheme else {
            return .sfSymbol(button.defaultSFSymbol)
        }
        if isDark {
            return theme.darkReaderToolbarIcons?[button] ?? theme.readerToolbarIcons?[button] ?? .sfSymbol(button.defaultSFSymbol)
        }
        return theme.readerToolbarIcons?[button] ?? .sfSymbol(button.defaultSFSymbol)
    }
    
    private func hasOwnCustomIcon(button: ReaderToolbarButton, isDark: Bool) -> Bool {
        guard let theme = editingTheme else { return false }
        let icon: TabIcon?
        if isDark {
            icon = theme.darkReaderToolbarIcons?[button]
        } else {
            icon = theme.readerToolbarIcons?[button]
        }
        return icon?.type == .custom
    }
    
    private func resetIcon(button: ReaderToolbarButton, isDark: Bool) {
        guard var theme = editingTheme else { return }
        let defaultIcon = TabIcon.sfSymbol(button.defaultSFSymbol)
        
        if isDark {
            theme.darkReaderToolbarIcons?[button] = defaultIcon
            if theme.darkReaderToolbarIcons == .default { theme.darkReaderToolbarIcons = nil }
        } else {
            theme.readerToolbarIcons?[button] = defaultIcon
            if theme.readerToolbarIcons == .default { theme.readerToolbarIcons = nil }
        }
        editingTheme = theme
        hasChanges = true
    }
    
    private func loadIcon(for button: ReaderToolbarButton, isDark: Bool) {
        guard let item = pickerItem else { return }
        Task {
            if let data = try? await item.loadTransferable(type: Data.self),
               let image = UIImage(data: data),
               let iconData = AppThemeManager.processTabIcon(image) {
                setIconData(iconData, for: button, isDark: isDark)
            }
            pickerItem = nil
        }
    }

    private func handleIconFileImport(_ result: Result<URL, Error>) {
        guard let button = pickerButton else { return }

        do {
            let url = try result.get()
            guard let iconData = loadIconData(from: url) else {
                throw ReaderToolbarIconImportError.invalidImage
            }
            setIconData(iconData, for: button, isDark: pickerIsDark)
        } catch {
            importErrorMessage = error.localizedDescription
            showingImportError = true
        }
    }

    private func loadIconData(from url: URL) -> Data? {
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

    private func setIconData(_ iconData: Data, for button: ReaderToolbarButton, isDark: Bool) {
        guard var theme = editingTheme else { return }

        if isDark {
            if theme.darkReaderToolbarIcons == nil {
                theme.darkReaderToolbarIcons = theme.readerToolbarIcons ?? .default
            }
            theme.darkReaderToolbarIcons![button] = .custom(imageData: iconData)
        } else {
            if theme.readerToolbarIcons == nil {
                theme.readerToolbarIcons = .default
            }
            theme.readerToolbarIcons![button] = .custom(imageData: iconData)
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

private enum ReaderToolbarIconImportError: LocalizedError {
    case invalidImage

    var errorDescription: String? {
        "无法读取图片文件"
    }
}
