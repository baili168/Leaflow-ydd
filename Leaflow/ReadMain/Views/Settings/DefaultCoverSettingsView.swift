import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

struct DefaultCoverSettingsView: View {
    @ObservedObject private var observedReadingSettings = ReadingSettings.shared

    @ObservedObject var themeManager = AppThemeManager.shared
    @State private var editingTheme: AppTheme?
    @State private var pickerItems: [LFPhotosPickerItem] = []
    @State private var darkPickerItems: [LFPhotosPickerItem] = []
    @State private var showingCoverPhotoPicker = false
    @State private var showingCoverFileImporter = false
    @State private var coverFileImportIsDark = false
    @State private var importErrorMessage: String?
    @State private var showingImportError = false
    
    private let columns = [
        GridItem(.adaptive(minimum: 80, maximum: 100), spacing: 12)
    ]
    
    var body: some View {
        content
            .navigationTitle("默认封面")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear { editingTheme = themeManager.currentTheme }
            .lfOnChange(of: themeManager.currentThemeId) {
                editingTheme = themeManager.currentTheme
            }
            .copiedFileImporter(
                isPresented: $showingCoverFileImporter,
                allowedContentTypes: [.image],
                allowsMultipleSelection: true
            ) { result in
                handleCoverFileImport(result, isDark: coverFileImportIsDark)
            }
            .lfPhotosPicker(
                isPresented: $showingCoverPhotoPicker,
                selection: coverPhotoPickerBinding,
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
            forceDefaultCoverSection
            coverCornerRadiusSection
            tabPageDefaultCoverSection
            coverGridSection
            addSection
            darkCoverGridSection
            darkAddSection
        }
        .settingsCardListStyle()
    }

    private var coverPhotoPickerBinding: Binding<[LFPhotosPickerItem]> {
        Binding(
            get: { coverFileImportIsDark ? darkPickerItems : pickerItems },
            set: { items in
                if coverFileImportIsDark {
                    darkPickerItems = items
                } else {
                    pickerItems = items
                }
                if !items.isEmpty {
                    loadPhotos(isDark: coverFileImportIsDark)
                }
            }
        )
    }
    
    // MARK: - 强制默认封面
    
    @ViewBuilder
    private var forceDefaultCoverSection: some View {
        settingsCardRow(topGap: SettingsCardMetrics.groupTopGap) {
            Toggle("强制使用默认封面", isOn: Binding(
                get: { editingTheme?.forceDefaultCover ?? false },
                set: {
                    editingTheme?.forceDefaultCover = $0
                    applyEdit()
                }
            ))
        }

    }

    // MARK: - 封面圆角

    @ViewBuilder
    private var coverCornerRadiusSection: some View {
        let cornerRadius = editingTheme?.clampedCoverCornerRadius ?? AppTheme.defaultCoverCornerRadius

        settingsCardRow(topGap: SettingsCardMetrics.groupTopGap) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("封面圆角")
                    Spacer()
                    Text("\(Int(cornerRadius)) pt")
                        .appThemeText(.secondary)
                        .monospacedDigit()
                }

                Slider(
                    value: Binding<Double>(
                        get: { Double(editingTheme?.clampedCoverCornerRadius ?? AppTheme.defaultCoverCornerRadius) },
                        set: { setCoverCornerRadius(CGFloat($0), commit: false) }
                    ),
                    in: Double(AppTheme.coverCornerRadiusRange.lowerBound)...Double(AppTheme.coverCornerRadiusRange.upperBound),
                    step: 1
                ) { editing in
                    if !editing { applyEdit() }
                }
            }
        }

    }

    // MARK: - 标签页默认封面

    @ViewBuilder
    private var tabPageDefaultCoverSection: some View {
        settingsCardRow(topGap: SettingsCardMetrics.groupTopGap) {
            Toggle("标签页启用默认封面", isOn: Binding(
                get: { ReadingSettings.shared.exploreHomeUsesDefaultCover },
                set: { ReadingSettings.shared.exploreHomeUsesDefaultCover = $0 }
            ))
        }

    }

    // MARK: - 亮色封面网格

    @ViewBuilder
    private var coverGridSection: some View {
        settingsCardRow(topGap: SettingsCardMetrics.groupTopGap) {
            if let theme = editingTheme, !theme.coverImageDatas.isEmpty {
                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(Array(theme.coverImageDatas.enumerated()), id: \.offset) { index, data in
                        coverItem(data: data, index: index, isDark: false)
                    }
                }
            } else {
                Text("暂无封面，点击下方按钮添加")
                    .appThemeText(.secondary)
            }
        }

    }

    // MARK: - 深色封面网格

    @ViewBuilder
    private var darkCoverGridSection: some View {
        settingsCardRow(topGap: SettingsCardMetrics.groupTopGap) {
            if let theme = editingTheme, !theme.darkCoverImageDatas.isEmpty {
                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(Array(theme.darkCoverImageDatas.enumerated()), id: \.offset) { index, data in
                        coverItem(data: data, index: index, isDark: true)
                    }
                }
            } else {
                Text("暂无深色封面，未设置时使用亮色封面")
                    .appThemeText(.secondary)
            }
        }

    }
    
    private func coverItem(data: Data, index: Int, isDark: Bool) -> some View {
        let cornerRadius = editingTheme?.clampedCoverCornerRadius ?? AppTheme.defaultCoverCornerRadius
        return ZStack(alignment: .topTrailing) {
            if let uiImage = UIImage(data: data) {
                Image(uiImage: uiImage)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 80, height: 107) // 3:4
                    .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                    .shadow(color: .black.opacity(0.1), radius: 3, x: 0, y: 1)
            }
            
            Button {
                removeCover(at: index, isDark: isDark)
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 18))
                    .foregroundStyle(.white, .red)
                    .shadow(radius: 2)
            }
            .offset(x: 6, y: -6)
        }
    }
    
    // MARK: - 亮色添加按钮
    
    @ViewBuilder
    private var addSection: some View {
        settingsCardRow(topGap: SettingsCardMetrics.groupTopGap) {
            ImageImportSourceMenu(
                title: "添加封面图",
                importFromPhotos: {
                    coverFileImportIsDark = false
                    showingCoverPhotoPicker = true
                },
                importFromFiles: {
                    coverFileImportIsDark = false
                    showingCoverFileImporter = true
                }
            )
        }

        if let theme = editingTheme, !theme.coverImageDatas.isEmpty {
            settingsCardRow {
                Button("移除全部", role: .destructive) {
                    editingTheme?.coverImageDatas.removeAll()
                    applyEdit()
                }
            }
        }
    }

    // MARK: - 深色添加按钮

    @ViewBuilder
    private var darkAddSection: some View {
        settingsCardRow(topGap: SettingsCardMetrics.groupTopGap) {
            ImageImportSourceMenu(
                title: "添加深色封面图",
                importFromPhotos: {
                    coverFileImportIsDark = true
                    showingCoverPhotoPicker = true
                },
                importFromFiles: {
                    coverFileImportIsDark = true
                    showingCoverFileImporter = true
                }
            )
        }

        if let theme = editingTheme, !theme.darkCoverImageDatas.isEmpty {
            settingsCardRow {
                Button("移除全部深色封面", role: .destructive) {
                    editingTheme?.darkCoverImageDatas.removeAll()
                    applyEdit()
                }
            }
        }
    }
    
    // MARK: - 操作

    private func setCoverCornerRadius(_ radius: CGFloat, commit: Bool) {
        guard var theme = editingTheme else { return }
        theme.coverCornerRadius = AppTheme.clampedCoverCornerRadius(radius)
        editingTheme = theme
        if commit { applyEdit() }
    }
    
    private func removeCover(at index: Int, isDark: Bool) {
        guard var theme = editingTheme else { return }
        if isDark {
            guard index < theme.darkCoverImageDatas.count else { return }
            theme.darkCoverImageDatas.remove(at: index)
        } else {
            guard index < theme.coverImageDatas.count else { return }
            theme.coverImageDatas.remove(at: index)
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
                   let imageData = AppThemeManager.processCoverImage(image) {
                    if isDark {
                        editingTheme?.darkCoverImageDatas.append(imageData)
                    } else {
                        editingTheme?.coverImageDatas.append(imageData)
                    }
                }
            }
            applyEdit()
        }
    }

    private func handleCoverFileImport(_ result: Result<[URL], Error>, isDark: Bool) {
        do {
            let urls = try result.get()
            let importedCount = importCoverFiles(urls, isDark: isDark)
            if importedCount == 0 {
                throw CoverImageImportError.invalidImage
            }
        } catch {
            importErrorMessage = error.localizedDescription
            showingImportError = true
        }
    }

    @discardableResult
    private func importCoverFiles(_ urls: [URL], isDark: Bool) -> Int {
        guard var theme = editingTheme else { return 0 }
        var importedCount = 0

        for url in urls {
            guard let imageData = loadCoverImageData(from: url) else { continue }
            if isDark {
                theme.darkCoverImageDatas.append(imageData)
            } else {
                theme.coverImageDatas.append(imageData)
            }
            importedCount += 1
        }

        guard importedCount > 0 else { return 0 }
        editingTheme = theme
        applyEdit()
        return importedCount
    }

    private func loadCoverImageData(from url: URL) -> Data? {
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
        return AppThemeManager.processCoverImage(image)
    }
    
    private func applyEdit() {
        guard let theme = editingTheme else { return }
        themeManager.updateTheme(theme)
    }

}

private enum CoverImageImportError: LocalizedError {
    case invalidImage

    var errorDescription: String? {
        "无法读取图片文件"
    }
}
