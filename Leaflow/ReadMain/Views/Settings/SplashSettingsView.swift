import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

struct SplashSettingsView: View {
    @ObservedObject var themeManager = AppThemeManager.shared
    @State private var editingTheme: AppTheme?
    @State private var pickerItems: [LFPhotosPickerItem] = []
    @State private var darkPickerItems: [LFPhotosPickerItem] = []
    @State private var showingPhotoPicker = false
    @State private var showingFileImporter = false
    @State private var fileImportIsDark = false
    @State private var importErrorMessage: String?
    @State private var showingImportError = false
    /// 拖动停留时长滑块时的临时值，松手才落盘，避免拖动中反复 save 触发闪烁
    @State private var draggingDuration: Double?

    private let columns = [
        GridItem(.adaptive(minimum: 90, maximum: 120), spacing: 12)
    ]

    var body: some View {
        content
            .navigationTitle("启动图")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear { editingTheme = themeManager.currentTheme }
            .lfOnChange(of: themeManager.currentThemeId) {
                editingTheme = themeManager.currentTheme
            }
            .copiedFileImporter(
                isPresented: $showingFileImporter,
                allowedContentTypes: [.image],
                allowsMultipleSelection: true
            ) { result in
                handleFileImport(result, isDark: fileImportIsDark)
            }
            .lfPhotosPicker(
                isPresented: $showingPhotoPicker,
                selection: photoPickerBinding,
                matching: .images
            )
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
            enabledSection

            if editingTheme?.splashEnabled == true {
                durationSection
                rotationSection
            }

            splashGridSection(isDark: false)
            addSection(isDark: false)
            splashGridSection(isDark: true)
            addSection(isDark: true)
        }
        .settingsCardListStyle()
    }

    private var photoPickerBinding: Binding<[LFPhotosPickerItem]> {
        Binding(
            get: { fileImportIsDark ? darkPickerItems : pickerItems },
            set: { items in
                if fileImportIsDark {
                    darkPickerItems = items
                } else {
                    pickerItems = items
                }
                if !items.isEmpty {
                    loadPhotos(isDark: fileImportIsDark)
                }
            }
        )
    }

    // MARK: - 总开关

    @ViewBuilder
    private var enabledSection: some View {
        settingsCardRow(topGap: SettingsCardMetrics.groupTopGap) {
            Toggle("启用启动图", isOn: Binding(
                get: { editingTheme?.splashEnabled ?? false },
                set: {
                    editingTheme?.splashEnabled = $0
                    applyEdit()
                }
            ))
        }

    }

    // MARK: - 停留时长

    /// 拖动中显示临时值，否则显示已落盘的主题值
    private var displayedDuration: Double {
        draggingDuration ?? editingTheme?.splashDuration ?? 2.0
    }

    @ViewBuilder
    private var durationSection: some View {
        settingsCardRow(topGap: SettingsCardMetrics.groupTopGap) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("停留时长")
                    Spacer()
                    Text(String(format: "%.2f 秒", displayedDuration))
                        .appThemeText(.secondary)
                }
                Slider(
                    value: Binding(
                        get: { displayedDuration },
                        set: { draggingDuration = ($0 * 4).rounded() / 4 } // 0.25 步进，仅更新临时值
                    ),
                    in: 0.25...6.0,
                    step: 0.25,
                    onEditingChanged: { editing in
                        // 松手时落盘
                        if !editing, let value = draggingDuration {
                            draggingDuration = nil
                            editingTheme?.splashDuration = value
                            applyEdit()
                        }
                    }
                )
            }
        }

    }

    // MARK: - 轮换方式

    @ViewBuilder
    private var rotationSection: some View {
        settingsCardRow(topGap: SettingsCardMetrics.groupTopGap) {
            Picker("轮换方式", selection: Binding(
                get: { editingTheme?.splashRotation ?? .random },
                set: {
                    editingTheme?.splashRotation = $0
                    applyEdit()
                }
            )) {
                ForEach(SplashRotation.allCases, id: \.self) { rotation in
                    Text(rotation.displayName).tag(rotation)
                }
            }
            .pickerStyle(.segmented)
        }

    }

    // MARK: - 启动图网格

    @ViewBuilder
    private func splashGridSection(isDark: Bool) -> some View {
        let images = splashImages(isDark: isDark)

        settingsCardRow(topGap: SettingsCardMetrics.groupTopGap) {
            if !images.isEmpty {
                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(Array(images.enumerated()), id: \.offset) { index, data in
                        splashItem(data: data, index: index, isDark: isDark)
                    }
                }
            } else {
                Text(isDark ? "暂无深色启动图，未设置时使用浅色启动图" : "暂无启动图，点击下方按钮添加")
                    .appThemeText(.secondary)
            }
        }
    }

    private func splashImages(isDark: Bool) -> [Data] {
        guard let theme = editingTheme else { return [] }
        return isDark ? theme.darkSplashImageDatas : theme.splashImageDatas
    }

    private func splashItem(data: Data, index: Int, isDark: Bool) -> some View {
        ZStack(alignment: .topTrailing) {
            if let uiImage = UIImage(data: data) {
                Image(uiImage: uiImage)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 90, height: 160) // 9:16
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .shadow(color: .black.opacity(0.1), radius: 3, x: 0, y: 1)
            }

            Button {
                removeSplash(at: index, isDark: isDark)
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 18))
                    .foregroundStyle(.white, .red)
                    .shadow(radius: 2)
            }
            .offset(x: 6, y: -6)
        }
    }

    // MARK: - 添加按钮

    @ViewBuilder
    private func addSection(isDark: Bool) -> some View {
        let hasImages = !splashImages(isDark: isDark).isEmpty
        let title = isDark ? "添加深色启动图" : "添加启动图"

        settingsCardRow(topGap: SettingsCardMetrics.groupTopGap) {
            ImageImportSourceMenu(
                title: title,
                importFromPhotos: {
                    fileImportIsDark = isDark
                    showingPhotoPicker = true
                },
                importFromFiles: {
                    fileImportIsDark = isDark
                    showingFileImporter = true
                }
            )
        }

        if hasImages {
            settingsCardRow {
                Button(isDark ? "移除全部深色启动图" : "移除全部", role: .destructive) {
                    if isDark {
                        editingTheme?.darkSplashImageDatas.removeAll()
                    } else {
                        editingTheme?.splashImageDatas.removeAll()
                    }
                    applyEdit()
                }
            }
        }
    }

    // MARK: - 操作

    private func removeSplash(at index: Int, isDark: Bool) {
        guard var theme = editingTheme else { return }
        if isDark {
            guard index < theme.darkSplashImageDatas.count else { return }
            theme.darkSplashImageDatas.remove(at: index)
        } else {
            guard index < theme.splashImageDatas.count else { return }
            theme.splashImageDatas.remove(at: index)
        }
        editingTheme = theme
        applyEdit()
    }

    private func loadPhotos(isDark: Bool) {
        let items = isDark ? darkPickerItems : pickerItems
        if isDark { darkPickerItems = [] } else { pickerItems = [] }
        Task {
            for item in items {
                if let data = try? await item.loadTransferable(type: Data.self),
                   let image = UIImage(data: data),
                   let imageData = AppThemeManager.processBackgroundImage(image) {
                    if isDark {
                        editingTheme?.darkSplashImageDatas.append(imageData)
                    } else {
                        editingTheme?.splashImageDatas.append(imageData)
                    }
                }
            }
            applyEdit()
        }
    }

    private func handleFileImport(_ result: Result<[URL], Error>, isDark: Bool) {
        do {
            let urls = try result.get()
            let importedCount = importFiles(urls, isDark: isDark)
            if importedCount == 0 {
                throw SplashImageImportError.invalidImage
            }
        } catch {
            importErrorMessage = error.localizedDescription
            showingImportError = true
        }
    }

    @discardableResult
    private func importFiles(_ urls: [URL], isDark: Bool) -> Int {
        guard var theme = editingTheme else { return 0 }
        var importedCount = 0

        for url in urls {
            guard let imageData = loadSplashImageData(from: url) else { continue }
            if isDark {
                theme.darkSplashImageDatas.append(imageData)
            } else {
                theme.splashImageDatas.append(imageData)
            }
            importedCount += 1
        }

        guard importedCount > 0 else { return 0 }
        editingTheme = theme
        applyEdit()
        return importedCount
    }

    private func loadSplashImageData(from url: URL) -> Data? {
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

    private func applyEdit() {
        guard let theme = editingTheme else { return }
        themeManager.updateTheme(theme)
    }

}

private enum SplashImageImportError: LocalizedError {
    case invalidImage

    var errorDescription: String? {
        "无法读取图片文件"
    }
}
