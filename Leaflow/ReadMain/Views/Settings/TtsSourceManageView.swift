import SwiftUI
import UniformTypeIdentifiers

// MARK: - TTS LoginUi Row Model

private struct TtsRowUi: Identifiable {
    let id = UUID()
    let name: String       // key name for login info
    let type: String       // "select", "toggle", "text", "button"
    let viewName: String?  // display label (may be JS expression like "'发言人：'")
    let chars: [String]    // options for select/toggle
    let action: String?    // JS action
    var defaultValue: String?

    var displayName: String {
        // Strip surrounding quotes from viewName (e.g. "'发言人：'" -> "发言人：")
        if let vn = viewName {
            let trimmed = vn.trimmingCharacters(in: .whitespaces)
            if (trimmed.hasPrefix("'") && trimmed.hasSuffix("'")) ||
               (trimmed.hasPrefix("\"") && trimmed.hasSuffix("\"")) {
                return String(trimmed.dropFirst().dropLast())
            }
            return trimmed
        }
        return name
    }
}

// MARK: - TTS 源管理视图

struct TtsSourceManageView: View {
    @StateObject private var sources = HttpTtsSourceRepository.shared
    @StateObject private var preferences = ReadAloudPreferences.shared
    @StateObject private var coordinator = ReadAloudCoordinator.shared
    @StateObject private var previewPlayer = HttpTtsPreviewPlayer.shared
    @State private var cacheRevision = 0
    @State private var searchText = ""
    @State private var showImportSheet = false
    @State private var importUrlText = ""
    @State private var isImporting = false
    @State private var importResult: String?
    @State private var showDeleteAllAlert = false
    @State private var showingFileImporter = false
    @State private var configSource: HttpTts?
    @State private var editSource: HttpTts?
    @State private var showCreateSheet = false
    
    private var filteredSources: [HttpTts] {
        if searchText.isEmpty {
            return sources.sources
        }
        return sources.sources.filter {
            $0.name.localizedCaseInsensitiveContains(searchText) ||
            $0.url.localizedCaseInsensitiveContains(searchText)
        }
    }
    
    var body: some View {
        List {
            Group {
            if sources.sources.isEmpty {
                Section {
                    VStack(spacing: 12) {
                        Image(systemName: "waveform.circle")
                            .font(.system(size: 48))
                            .appThemeAccent()
                        Text("暂无朗读源")
                            .font(.headline)
                            .appThemeText(.secondary)
                        Text("点击右上角 + 从剪贴板或网络导入 TTS 源 JSON")
                            .font(.caption)
                            .appThemeText(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity, minHeight: 200)
                }
            } else {
                // 当前选择
                Section("当前朗读源") {
                    Picker("选择", selection: Binding(
                        get: { preferences.selectedHTTPSourceID.map(String.init) ?? "" },
                        set: { value in
                            if value.isEmpty {
                                selectSystemTTS()
                            } else if let id = Int64(value), let source = sources.source(id: id) {
                                select(source)
                            }
                        }
                    )) {
                        Text("系统 TTS").tag("")
                        ForEach(filteredSources) { source in
                            Text(source.name).tag(String(source.numericId))
                        }
                    }
                    .pickerStyle(.menu)
                    .accessibilityIdentifier("tts.source.selection")
                }
                
                // 源列表
                Section("朗读源列表 (\(sources.sources.count))") {
                    ForEach(filteredSources) { source in
                        TtsSourceRow(
                            source: source,
                            isSelected: preferences.selectedHTTPSourceID == source.numericId,
                            onSelect: {
                                select(source)
                            },
                            onTest: {
                                testSource(source)
                            },
                            onConfig: {
                                configSource = source
                            },
                            onEdit: {
                                editSource = source
                            }
                        )
                    }
                    .onDelete(perform: deleteSources)
                }
            }
            
            // 缓存管理
            Section("缓存") {
                HStack {
                    Text("TTS 缓存")
                    Spacer()
                    Text(HttpTtsAudioCache.shared.formattedSize)
                        .id(cacheRevision)
                        .appThemeText(.secondary)
                }
                
                Button(role: .destructive) {
                    HttpTtsAudioCache.shared.clear()
                    cacheRevision &+= 1
                } label: {
                    Label("清除 TTS 缓存", systemImage: "trash")
                }
            }
            
            // 说明
            Section {
                Text("在线 TTS 通过网络合成语音，需要网络连接。朗读源为 JSON 格式，支持从剪贴板、URL 或文件导入。选择朗读源后，在阅读页点击朗读即使用在线 TTS。")
                    .font(.footnote)
                    .appThemeText(.secondary)
            }
            }
            .glassListMultiRowSection()
        }
        .searchable(text: $searchText, prompt: "搜索朗读源")
        .glassSettingsListStyle()
        .navigationTitle("朗读管理")
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    Button {
                        showCreateSheet = true
                    } label: {
                        Label("新建朗读源", systemImage: "square.and.pencil")
                    }
                    
                    Divider()
                    
                    Button {
                        importFromClipboard()
                    } label: {
                        Label("从剪贴板导入", systemImage: "doc.on.clipboard")
                    }
                    
                    Button {
                        showImportSheet = true
                    } label: {
                        Label("从网络导入", systemImage: "globe")
                    }
                    .accessibilityIdentifier("tts.sources.import.url")
                    
                    Button {
                        showingFileImporter = true
                    } label: {
                        Label("从文件导入", systemImage: "doc.badge.plus")
                    }
                    
                    Divider()
                    
                    if !sources.sources.isEmpty {
                        Button {
                            exportSources()
                        } label: {
                            Label("导出到剪贴板", systemImage: "square.and.arrow.up")
                        }
                        
                        Button(role: .destructive) {
                            showDeleteAllAlert = true
                        } label: {
                            Label("删除全部", systemImage: "trash")
                        }
                    }
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityIdentifier("tts.sources.addMenu")
            }
        }
        .alert("确认删除全部", isPresented: $showDeleteAllAlert) {
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) {
                previewPlayer.stop()
                selectSystemTTS()
                sources.deleteAll()
            }
        } message: {
            Text("将删除所有朗读源，此操作不可撤销")
        }
        .sheet(isPresented: $showImportSheet) {
            TtsImportSheet(
                urlText: $importUrlText,
                isImporting: $isImporting,
                onImport: importFromUrl
            )
        }
        .copiedFileImporter(
            isPresented: $showingFileImporter,
            allowedContentTypes: [.json, .plainText],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first {
                    importFromFile(url)
                }
            case .failure(let error):
                Logger.warning("[TTS] 文件选择失败: \(error)")
            }
        }
        .sheet(item: $configSource) { source in
            SourceLoginView(httpTts: source)
        }
        .sheet(item: $editSource) { source in
            TtsEditView(mode: .edit(source), onSaved: nil)
        }
        .sheet(isPresented: $showCreateSheet) {
            TtsEditView(mode: .create, onSaved: nil)
        }
        .overlay {
            if let result = importResult {
                VStack {
                    Spacer()
                    Text(result)
                        .font(.subheadline)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(AppThemeSurface.fill(), in: RoundedRectangle(cornerRadius: 10))
                        .padding(.bottom, 40)
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .onAppear {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                        withAnimation { importResult = nil }
                    }
                }
            }
        }
    }

    
    // MARK: - Actions
    
    private func importFromClipboard() {
        guard let text = UIPasteboard.general.string, !text.isEmpty else {
            withAnimation { importResult = "剪贴板为空" }
            return
        }
        Task {
            if let result = await SmartImportService.smartImport(from: text) {
                withAnimation { importResult = result.message }
            } else {
                withAnimation { importResult = "无法识别的数据格式（支持配置文件/朗读源/替换规则）" }
            }
        }
    }
    
    private func importFromUrl() {
        guard let url = URL(string: importUrlText.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme != nil else {
            withAnimation { importResult = "无效的 URL" }
            return
        }
        isImporting = true
        Task {
            do {
                let (data, _) = try await PlatformHTTP.sharedSession.data(from: url)
                if let jsonString = String(data: data, encoding: .utf8) {
                    if let result = await SmartImportService.smartImport(from: jsonString) {
                        withAnimation { importResult = result.message }
                    } else {
                        withAnimation { importResult = "无法识别的数据格式" }
                    }
                }
            } catch {
                withAnimation { importResult = "网络请求失败: \(error.localizedDescription)" }
            }
            isImporting = false
            showImportSheet = false
        }
    }
    
    private func importFromFile(_ url: URL) {
        do {
            let data = try Data(contentsOf: url)
            if let jsonString = String(data: data, encoding: .utf8) {
                Task {
                    if let result = await SmartImportService.smartImport(from: jsonString) {
                        withAnimation { importResult = result.message }
                    } else {
                        withAnimation { importResult = "无法识别的数据格式" }
                    }
                }
            }
        } catch {
            withAnimation { importResult = "文件读取失败: \(error.localizedDescription)" }
        }
    }
    
    private func exportSources() {
        do {
            let data = try JSONEncoder().encode(sources.sources)
            if let jsonString = String(data: data, encoding: .utf8) {
                UIPasteboard.general.string = jsonString
                withAnimation { importResult = "已导出 \(sources.sources.count) 个朗读源到剪贴板" }
            }
        } catch {
            withAnimation { importResult = "导出失败" }
        }
    }
    
    private func deleteSources(at offsets: IndexSet) {
        previewPlayer.stop()
        let sourcesToDelete = offsets.map { filteredSources[$0] }
        for source in sourcesToDelete {
            if preferences.selectedHTTPSourceID == source.numericId {
                selectSystemTTS()
            }
            sources.delete(id: source.numericId)
        }
    }
    
    private func testSource(_ source: HttpTts) {
        previewPlayer.play(source: source)
    }

    private func select(_ source: HttpTts) {
        coordinator.selectEngine(.http(sourceID: source.numericId))
    }

    private func selectSystemTTS() {
        coordinator.selectEngine(.system(voiceIdentifier: preferences.systemVoiceIdentifier))
    }
}

// MARK: - TTS Source Row

private struct TtsSourceRow: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var themeManager = AppThemeManager.shared

    let source: HttpTts
    let isSelected: Bool
    let onSelect: () -> Void
    let onTest: () -> Void
    let onConfig: () -> Void
    let onEdit: () -> Void

    private var themeAccentColor: Color {
        themeManager.accentColor(for: themeManager.effectiveColorScheme(for: colorScheme))
    }
    
    var body: some View {
        Button(action: onSelect) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(source.name)
                            .font(.body)
                            .appThemeText(.primary)
                        
                        if source.hasJsScript {
                            Text("JS")
                                .font(.caption2)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .background(Color.orange.opacity(0.2))
                                .foregroundColor(.orange)
                                .clipShape(RoundedRectangle(cornerRadius: 3))
                        }
                    }
                    
                    Text(source.url.prefix(60) + (source.url.count > 60 ? "..." : ""))
                        .font(.caption)
                        .appThemeText(.secondary)
                        .lineLimit(1)
                }
                
                Spacer()

                if source.loginUi != nil && !(source.loginUi?.isEmpty ?? true) {
                    Button {
                        onConfig()
                    } label: {
                        Image(systemName: "gearshape")
                            .font(.subheadline)
                            .appThemeAccent()
                    }
                    .buttonStyle(.plain)
                }

                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(themeAccentColor)
                }
            }
        }
        .contextMenu {
            Button {
                onEdit()
            } label: {
                Label("编辑", systemImage: "pencil")
            }
            
            Button {
                onSelect()
            } label: {
                Label("设为当前源", systemImage: "checkmark.circle")
            }

            if source.loginUi != nil && !(source.loginUi?.isEmpty ?? true) {
                Button {
                    onConfig()
                } label: {
                    Label("配置", systemImage: "gearshape")
                }
            }

            Button {
                onTest()
            } label: {
                Label("试听", systemImage: "play.circle")
            }
            
            Button {
                // 复制源 JSON 到剪贴板
                if let data = try? JSONEncoder().encode(source),
                   let json = String(data: data, encoding: .utf8) {
                    UIPasteboard.general.string = json
                }
            } label: {
                Label("复制源 JSON", systemImage: "doc.on.doc")
            }
        }
        .accessibilityIdentifier("tts.source.\(source.name)")
        .accessibilityValue(isSelected ? "selected" : "not-selected")
    }
}

// MARK: - Import Sheet

private struct TtsImportSheet: View {
    @Binding var urlText: String
    @Binding var isImporting: Bool
    let onImport: () -> Void
    @Environment(\.dismiss) private var dismiss
    
    var body: some View {
        LFNavigationStack {
            VStack(spacing: 20) {
                Text("输入朗读源 JSON 的网络地址")
                    .font(.subheadline)
                    .appThemeText(.secondary)
                
                TextField("https://example.com/tts.json", text: $urlText)
                    .textFieldStyle(.roundedBorder)
                    .disableAutocorrection(true)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                    .accessibilityIdentifier("tts.import.url")
                
                Button(action: onImport) {
                    if isImporting {
                        ProgressView()
                    } else {
                        Text("导入")
                    }
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("tts.import.submit")
                .disabled(urlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isImporting)
                
                Spacer()
            }
            .padding()
            .navigationTitle("网络导入")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") { dismiss() }
                }
            }
        }
        .lfPresentationDetents([.medium])
    }
}
