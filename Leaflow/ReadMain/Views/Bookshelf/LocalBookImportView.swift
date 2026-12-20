import SwiftUI
import PhotosUI

// MARK: - 双模式：导入 / 编辑

enum LocalBookEditMode {
    /// 导入新文件
    case importFile(CopiedImportFile)
    /// 编辑已有书籍
    case edit(LocalBook)
}

/// 本地 TXT 导入 & 编辑界面（书名、作者、封面、目录规则）
struct LocalBookImportView: View {
    @ObservedObject private var observedAppThemeManager = AppThemeManager.shared

    let mode: LocalBookEditMode
    let onDone: () -> Void

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var localBookService: LocalBookService
    @Environment(\.colorScheme) private var colorScheme

    // 书籍信息
    @State private var title: String = ""
    @State private var author: String = ""

    // 封面
    @State private var selectedPhoto: LFPhotosPickerItem?
    @State private var coverImage: UIImage?
    @State private var coverChanged = false
    @State private var showBingSearch = false

    // 目录规则
    @StateObject private var ruleManager = ChapterRuleManager.shared
    @State private var selectedPattern: String? // nil = 按固定长度分章
    @State private var chapterTitles: [String] = []
    @State private var isDetecting = true
    @State private var fileContent: String?
    @State private var previewTask: Task<Void, Never>?
    @State private var previewGeneration: UInt64 = 0

    // 操作状态
    @State private var isSaving = false
    @State private var errorMessage: String?

    private var isImportMode: Bool {
        if case .importFile = mode { return true }
        return false
    }

    private var localBookType: LocalBookType {
        switch mode {
        case .importFile(let file):
            switch file.url.pathExtension.lowercased() {
            case "epub": return .epub
            case "pdf": return .pdf
            default: return .txt
            }
        case .edit(let book):
            return book.fileType
        }
    }

    private var supportsChapterRules: Bool {
        localBookType == .txt
    }

    private var fileURL: URL {
        switch mode {
        case .importFile(let file): return file.url
        case .edit(let book): return book.filePath
        }
    }

    private var displayFileName: String {
        fileURL.lastPathComponent
    }

    var body: some View {
        LFNavigationStack {
            Form {
                coverSection
                coverEditSection
                bookInfoSection
                if supportsChapterRules {
                    chapterRuleSection
                    chapterPreviewSection
                }
            }
            .navigationTitle(isImportMode ? "导入书籍" : "编辑书籍")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isImportMode ? "导入" : "保存") {
                        performSave()
                    }
                    .lfFontWeight(.semibold)
                    .accessibilityIdentifier(isImportMode ? "localBook.import.submit" : "localBook.edit.save")
                    .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty || (supportsChapterRules && isDetecting) || isSaving)
                }
            }
            .lfOnChange(of: selectedPhoto) { _, newItem in
                guard let newItem else { return }
                Task {
                    if let data = try? await newItem.loadTransferable(type: Data.self),
                       let image = UIImage(data: data) {
                        coverImage = image
                        coverChanged = true
                    }
                }
            }
            .lfOnChange(of: selectedPattern) { _, newPattern in
                updateChapterPreview(pattern: newPattern)
            }
            .task {
                await loadInitialData()
            }
            .overlay {
                if isSaving {
                    Color.black.opacity(0.15).ignoresSafeArea()
                    ProgressView(isImportMode ? "正在导入..." : "正在保存...")
                        .padding(20)
                        .background(AppThemeSurface.fill(), in: RoundedRectangle(cornerRadius: 12))
                }
            }
            .allowsHitTesting(!isSaving)
            .sheet(isPresented: $showBingSearch) {
                BingImageSearchView(query: title) { image in
                    coverImage = image
                    coverChanged = true
                }
            }
        }
    }

    // MARK: - Sections

    private var coverSection: some View {
        Section {
            HStack {
                Spacer()
                coverPreview
                Spacer()
            }
            .listRowBackground(Color.clear)
        }
    }

    private var coverEditSection: some View {
        Section("封面") {
            LFPhotosPicker(selection: $selectedPhoto, matching: .images) {
                Label("从相册选择", systemImage: "photo.on.rectangle")
            }

            Button {
                showBingSearch = true
            } label: {
                Label("在线搜索封面", systemImage: "magnifyingglass")
            }

            if coverImage != nil {
                Button("清除封面", role: .destructive) {
                    coverImage = nil
                    selectedPhoto = nil
                    coverChanged = true
                }
            }
        }
    }

    private var bookInfoSection: some View {
        Section("书籍信息") {
            if isImportMode {
                HStack(alignment: .top) {
                    Text("文件名")
                        .appThemeText(.secondary)
                        .frame(width: 50, alignment: .leading)
                    Text(displayFileName)
                        .multilineTextAlignment(.leading)
                        .textSelection(.enabled)
                }
            }

            HStack {
                Text("书名")
                    .appThemeText(.secondary)
                    .frame(width: 50, alignment: .leading)
                TextField("书名", text: $title)
                    .accessibilityIdentifier("localBook.import.title")
            }

            HStack {
                Text("作者")
                    .appThemeText(.secondary)
                    .frame(width: 50, alignment: .leading)
                TextField("作者", text: $author)
                    .accessibilityIdentifier("localBook.import.author")
            }
        }
    }

    private var chapterRuleSection: some View {
        Section {
            if isDetecting {
                HStack {
                    ProgressView()
                        .controlSize(.small)
                    Text("正在检测目录规则...")
                        .appThemeText(.secondary)
                }
            } else {
                Picker("目录规则", selection: $selectedPattern) {
                    Text("按固定长度分章").tag(nil as String?)
                    ForEach(ruleManager.allRules) { rule in
                        Text(rule.name).tag(rule.pattern as String?)
                    }
                }

                HStack {
                    Text("匹配章节数")
                        .appThemeText(.secondary)
                    Spacer()
                    Text("\(chapterTitles.count)")
                        .appThemeText(.primary)
                        .lfFontWeight(.medium)
                }
            }
        } header: {
            Text("目录规则")
        } footer: {
            Text("可在阅读界面中随时更换规则。")
        }
    }

    @ViewBuilder
    private var chapterPreviewSection: some View {
        if !isDetecting && !chapterTitles.isEmpty {
            Section("章节预览") {
                ForEach(Array(chapterTitles.prefix(20).enumerated()), id: \.offset) { index, chTitle in
                    HStack(spacing: 8) {
                        Text("\(index + 1)")
                            .font(.themed(.caption))
                            .appThemeText(.secondary)
                            .frame(width: 28, alignment: .trailing)
                        Text(chTitle)
                            .font(.themed(.subheadline))
                            .lineLimit(1)
                    }
                }
                if chapterTitles.count > 20 {
                    Text("... 共 \(chapterTitles.count) 章")
                        .font(.themed(.caption))
                        .appThemeText(.secondary)
                }
            }
        }
    }

    // MARK: - 封面预览

    @ViewBuilder
    private var coverPreview: some View {
        Group {
            if let image = coverImage {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(3/4, contentMode: .fill)
            } else if let themeImage = AppThemeManager.shared.defaultCoverImage(colorScheme: colorScheme) {
                Image(uiImage: themeImage)
                    .resizable()
                    .aspectRatio(3/4, contentMode: .fill)
            } else {
                LocalBookDefaultCover(
                    title: title.isEmpty ? "未命名" : title,
                    author: author.isEmpty ? nil : author,
                    fileType: localBookType
                )
            }
        }
        .frame(width: 100, height: 133)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .shadow(color: .black.opacity(0.15), radius: 4, x: 0, y: 2)
    }

    // MARK: - 加载初始数据

    private func loadInitialData() async {
        switch mode {
        case .importFile(let file):
            defer { withExtendedLifetime(file) {} }
            let url = file.url
            let suggestion = LocalBookFilenameMetadataParser.suggestion(for: url)
            title = suggestion.title
            author = suggestion.author
            guard supportsChapterRules else {
                isDetecting = false
                selectedPattern = nil
                chapterTitles = []
                return
            }
            guard let result = await localBookService.detectChapterPatternForImport(url: url) else {
                isDetecting = false
                return
            }
            fileContent = result.content
            selectedPattern = result.pattern
            chapterTitles = await Self.previewTitlesConcurrent(content: result.content, pattern: result.pattern)
            isDetecting = false

        case .edit(let book):
            title = book.title
            author = book.author ?? ""
            selectedPattern = book.chapterPattern
            if let img = await LocalBookCoverCache.shared.loadCover(for: book.id) {
                coverImage = img
            }
            guard supportsChapterRules else {
                isDetecting = false
                chapterTitles = []
                return
            }
            // 读取文件内容用于目录预览
            guard let result = await localBookService.detectChapterPatternForImport(url: book.filePath) else {
                isDetecting = false
                return
            }
            fileContent = result.content
            chapterTitles = await Self.previewTitlesConcurrent(content: result.content, pattern: book.chapterPattern)
            isDetecting = false
        }
    }

    // MARK: - 更新章节预览

    private func updateChapterPreview(pattern: String?) {
        guard let content = fileContent else { return }
        previewTask?.cancel()
        previewGeneration &+= 1
        let gen = previewGeneration
        previewTask = Task(priority: .userInitiated) {
            let titles = await Self.previewTitlesConcurrent(content: content, pattern: pattern)
            guard !Task.isCancelled, previewGeneration == gen else { return }
            chapterTitles = titles
        }
    }

    @concurrent
    private nonisolated static func previewTitlesConcurrent(content: String, pattern: String?) async -> [String] {
        LocalBookService.parseTxtChaptersNative(content: content, pattern: pattern, fallbackChunkLength: 30_000).map(\.title)
    }

    // MARK: - 保存

    private func performSave() {
        isSaving = true
        let trimmedTitle = title.trimmingCharacters(in: .whitespaces)
        let trimmedAuthor = author.trimmingCharacters(in: .whitespaces)
        let coverData = coverImage?.jpegData(compressionQuality: 0.8)

        Task {
            var success = false
            switch mode {
            case .importFile(let file):
                defer { withExtendedLifetime(file) {} }
                let book = await localBookService.importBook(
                    from: file.url,
                    title: trimmedTitle,
                    author: trimmedAuthor.isEmpty ? nil : trimmedAuthor,
                    coverData: coverData,
                    chapterPattern: selectedPattern
                )
                success = book != nil
                if ProcessInfo.processInfo.environment["LEAFLOW_UI_DIAGNOSTICS"] == "1" {
                    NSLog("LeaflowUIFlow local import completed type=%@ file=%@ success=%d title=%@",
                          file.url.pathExtension.lowercased(), file.url.lastPathComponent,
                          success ? 1 : 0, trimmedTitle)
                }

            case .edit(let book):
                let updated = await localBookService.updateLocalBook(
                    book,
                    title: trimmedTitle,
                    author: trimmedAuthor.isEmpty ? nil : trimmedAuthor,
                    coverData: coverData,
                    coverChanged: coverChanged,
                    chapterPattern: selectedPattern
                )
                success = updated != nil
            }

            isSaving = false
            if ProcessInfo.processInfo.environment["LEAFLOW_UI_DIAGNOSTICS"] == "1" {
                NSLog("LeaflowUIFlow local import sheet result success=%d", success ? 1 : 0)
            }
            if success {
                onDone()
                dismiss()
            } else {
                errorMessage = isImportMode ? "导入失败，请重试" : "保存失败，请重试"
            }
        }
    }
}

enum LocalBookFilenameMetadataParser {
    static func suggestion(for url: URL) -> (title: String, author: String) {
        let fallback = normalizedFileStem(for: url)
        let parsed = parse(from: fallback)
        return (
            title: parsed.title.isEmpty ? fallback : parsed.title,
            author: parsed.author.isEmpty ? fallback : parsed.author
        )
    }

    private static func normalizedFileStem(for url: URL) -> String {
        let stem = url.deletingPathExtension().lastPathComponent
        return clean(stem)
    }

    private static func parse(from rawFileStem: String) -> (title: String, author: String) {
        let normalized = clean(rawFileStem)
        guard !normalized.isEmpty else { return ("", "") }

        if let matched = parseQuotedTitle(normalized) {
            return matched
        }

        if let matched = parseExplicitAuthor(normalized) {
            return matched
        }

        if let matched = parseSeparated(normalized) {
            return matched
        }

        if let matched = parseSpaceSeparated(normalized) {
            return matched
        }

        return ("", "")
    }

    private static func parseQuotedTitle(_ value: String) -> (title: String, author: String)? {
        guard let left = value.firstIndex(of: "《"),
              let right = value[left...].firstIndex(of: "》") else {
            return nil
        }

        let titleStart = value.index(after: left)
        let title = clean(String(value[titleStart..<right]))
        let suffixStart = value.index(after: right)
        let suffix = clean(removeAuthorMarker(String(value[suffixStart...])))
        guard !title.isEmpty, !suffix.isEmpty else { return nil }
        return (title, suffix)
    }

    private static func parseExplicitAuthor(_ value: String) -> (title: String, author: String)? {
        let markers: [(String, String.CompareOptions)] = [
            ("作者：", []),
            ("作者:", []),
            (" by ", .caseInsensitive)
        ]

        for (marker, options) in markers {
            guard let range = value.range(of: marker, options: options) else { continue }
            let title = clean(String(value[..<range.lowerBound]))
            let author = clean(removeAuthorMarker(String(value[range.upperBound...])))
            guard !title.isEmpty, !author.isEmpty else { continue }
            return (title, author)
        }

        return nil
    }

    private static func parseSeparated(_ value: String) -> (title: String, author: String)? {
        let separators = [" - ", " — ", " – ", "|", "｜", "_", "-", "—", "–"]

        for separator in separators {
            let parts = value
                .components(separatedBy: separator)
                .map(clean)
                .filter { !$0.isEmpty }
            guard parts.count >= 2 else { continue }
            if let resolved = resolve(parts: parts) {
                return resolved
            }
        }

        return nil
    }

    private static func parseSpaceSeparated(_ value: String) -> (title: String, author: String)? {
        let parts = value
            .split(separator: " ")
            .map(String.init)
            .map(clean)
            .filter { !$0.isEmpty }
        guard parts.count >= 2 else { return nil }

        let first = parts[0]
        let last = parts[parts.count - 1]
        if isLikelyAuthor(first) && !isLikelyAuthor(last) {
            let title = clean(parts.dropFirst().joined(separator: " "))
            return title.isEmpty ? nil : (title, first)
        }
        if !isLikelyAuthor(first) && isLikelyAuthor(last) {
            let title = clean(parts.dropLast().joined(separator: " "))
            return title.isEmpty ? nil : (title, last)
        }

        return nil
    }

    private static func resolve(parts: [String]) -> (title: String, author: String)? {
        let first = parts[0]
        let last = parts[parts.count - 1]

        if parts.count == 2 {
            if isLikelyAuthor(first) && !isLikelyAuthor(last) {
                return (last, first)
            }
            return (first, last)
        }

        if isLikelyAuthor(first) && !isLikelyAuthor(last) {
            let title = clean(parts.dropFirst().joined(separator: " "))
            return title.isEmpty ? nil : (title, first)
        }

        if !isLikelyAuthor(first) && isLikelyAuthor(last) {
            let title = clean(parts.dropLast().joined(separator: " "))
            return title.isEmpty ? nil : (title, last)
        }

        return nil
    }

    private static func removeAuthorMarker(_ value: String) -> String {
        clean(
            value
                .replacingOccurrences(of: "作者：", with: "")
                .replacingOccurrences(of: "作者:", with: "")
                .replacingOccurrences(of: "作者", with: "")
        )
    }

    private static func isLikelyAuthor(_ value: String) -> Bool {
        let trimmed = clean(value)
        guard !trimmed.isEmpty else { return false }

        let blockedKeywords = ["全集", "完结", "精校", "校对", "番外", "正文", "全本", "第", "卷", "章"]
        if blockedKeywords.contains(where: { trimmed.contains($0) }) {
            return false
        }

        if trimmed.contains("《") || trimmed.contains("》") {
            return false
        }

        if trimmed.count <= 8 {
            return true
        }

        let words = trimmed.split(separator: " ")
        return words.count >= 2 && words.count <= 4 && words.allSatisfy { word in
            word.first?.isLetter == true
        }
    }

    private static func clean(_ value: String) -> String {
        value
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "　", with: " ")
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "-_—–|｜")))
    }
}

// MARK: - Bing 图片搜索视图

struct BingImageSearchView: View {
    let query: String
    let onSelect: (UIImage) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var searchText: String = ""
    @State private var imageResults: [BingImageResult] = []
    @State private var isSearching = false
    @State private var errorMessage: String?

    var body: some View {
        LFNavigationStack {
            VStack(spacing: 0) {
                // 搜索栏
                HStack {
                    TextField("搜索书籍封面", text: $searchText)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { performSearch() }
                    Button("搜索") { performSearch() }
                        .disabled(searchText.trimmingCharacters(in: .whitespaces).isEmpty || isSearching)
                }
                .padding()

                // 结果
                if isSearching {
                    Spacer()
                    ProgressView("正在搜索...")
                    Spacer()
                } else if imageResults.isEmpty {
                    Spacer()
                    Text("输入关键词搜索封面图片")
                        .appThemeText(.secondary)
                    Spacer()
                } else {
                    ScrollView {
                        LazyVGrid(columns: [
                            GridItem(.flexible(), spacing: 8),
                            GridItem(.flexible(), spacing: 8),
                            GridItem(.flexible(), spacing: 8)
                        ], spacing: 8) {
                            ForEach(imageResults) { result in
                                AsyncImage(url: URL(string: result.thumbnailUrl)) { phase in
                                    switch phase {
                                    case .success(let image):
                                        image
                                            .resizable()
                                            .aspectRatio(3/4, contentMode: .fill)
                                            .frame(minHeight: 140)
                                            .clipped()
                                    case .failure:
                                        placeholder
                                    case .empty:
                                        ProgressView()
                                            .frame(minHeight: 140)
                                    @unknown default:
                                        placeholder
                                    }
                                }
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                                .onTapGesture {
                                    downloadAndSelect(result)
                                }
                            }
                        }
                        .padding()
                    }
                }
            }
            .navigationTitle("搜索封面")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
            .onAppear {
                searchText = query + " 小说封面"
                performSearch()
            }
        }
        .lfPresentationDetents([.medium, .large])
        .lfPresentationDragIndicator(.visible)
    }

    private var placeholder: some View {
        Rectangle()
            .fill(Color(.systemGray5))
            .frame(minHeight: 140)
            .overlay {
                Image(systemName: "photo")
                    .appThemeText(.secondary)
            }
    }

    private func performSearch() {
        let q = searchText.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return }
        isSearching = true
        imageResults = []
        errorMessage = nil

        Task {
            do {
                imageResults = try await BingImageSearchService.search(query: q)
            } catch {
                errorMessage = error.localizedDescription
            }
            isSearching = false
        }
    }

    private func downloadAndSelect(_ result: BingImageResult) {
        // 优先下载原图，失败则用缩略图
        let url = URL(string: result.contentUrl) ?? URL(string: result.thumbnailUrl)
        guard let url else { return }

        Task {
            if let (data, _) = try? await PlatformHTTP.sharedSession.data(from: url),
               let image = UIImage(data: data) {
                onSelect(image)
                dismiss()
            } else if let thumbUrl = URL(string: result.thumbnailUrl),
                      let (data, _) = try? await PlatformHTTP.sharedSession.data(from: thumbUrl),
                      let image = UIImage(data: data) {
                onSelect(image)
                dismiss()
            }
        }
    }
}

// MARK: - Bing 图片搜索服务

struct BingImageResult: Identifiable {
    let id = UUID()
    let thumbnailUrl: String
    let contentUrl: String
}

enum BingImageSearchService {
    /// 通过 Bing 图片搜索 HTML 页面抓取缩略图
    static func search(query: String, count: Int = 30) async throws -> [BingImageResult] {
        guard let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://www.bing.com/images/search?q=\(encoded)&first=1&count=\(count)") else {
            return []
        }

        var request = URLRequest(url: url)
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1", forHTTPHeaderField: "User-Agent")
        request.setValue("text/html", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 15

        let (data, _) = try await PlatformHTTP.sharedSession.data(for: request)
        guard let html = String(data: data, encoding: .utf8) else { return [] }
        return parseImageResults(from: html)
    }

    /// 从 Bing 图片搜索 HTML 中提取图片 URL
    private static func parseImageResults(from html: String) -> [BingImageResult] {
        var results: [BingImageResult] = []

        // Bing 返回的 HTML 中引号为 &quot; 编码，先解码
        let decoded = html
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&amp;", with: "&")

        // Bing 图片搜索页面中 m 属性包含 JSON 数据: {"murl":"原图URL","turl":"缩略图URL",...}
        let mPattern = "\"murl\"\\s*:\\s*\"([^\"]+)\""
        let tPattern = "\"turl\"\\s*:\\s*\"([^\"]+)\""

        guard let mRegex = try? NSRegularExpression(pattern: mPattern),
              let tRegex = try? NSRegularExpression(pattern: tPattern) else { return [] }

        let nsHtml = decoded as NSString

        let mMatches = mRegex.matches(in: decoded, range: NSRange(location: 0, length: nsHtml.length))
        let tMatches = tRegex.matches(in: decoded, range: NSRange(location: 0, length: nsHtml.length))

        let murls = mMatches.compactMap { m -> String? in
            guard m.numberOfRanges >= 2 else { return nil }
            return nsHtml.substring(with: m.range(at: 1))
        }
        let turls = tMatches.compactMap { m -> String? in
            guard m.numberOfRanges >= 2 else { return nil }
            return nsHtml.substring(with: m.range(at: 1))
        }

        let count = min(murls.count, turls.count)
        for i in 0..<count {
            results.append(BingImageResult(
                thumbnailUrl: turls[i],
                contentUrl: murls[i]
            ))
        }

        return results
    }
}
