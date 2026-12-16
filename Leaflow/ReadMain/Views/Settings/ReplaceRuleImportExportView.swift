import SwiftUI
import UniformTypeIdentifiers

// MARK: - 替换规则导入/导出视图

struct ReplaceRuleImportExportView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var replaceService = ReplaceRuleService.shared
    
    @State private var selectedTab: ImportExportTab = .import_
    
    enum ImportExportTab: String, CaseIterable {
        case import_ = "导入"
        case export_ = "导出"
    }
    
    var body: some View {
        LFNavigationStack {
            VStack(spacing: 0) {
                Picker("操作", selection: $selectedTab) {
                    ForEach(ImportExportTab.allCases, id: \.self) { tab in
                        Text(tab.rawValue)
                    }
                }
                .pickerStyle(.segmented)
                .padding()
                
                if selectedTab == .import_ {
                    ReplaceRuleImportView(dismiss: dismiss)
                } else {
                    exportView
                }
            }
            .navigationTitle("导入/导出规则")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") { dismiss() }
                }
            }
        }
    }
    
    // MARK: - 导出视图
    
    @ViewBuilder
    private var exportView: some View {
        VStack(spacing: 16) {
            if replaceService.rules.isEmpty {
                Spacer()
                VStack(spacing: 12) {
                    Image(systemName: "tray")
                        .font(.system(size: 48))
                        .appThemeAccent()
                    Text("暂无可导出的规则")
                        .appThemeText(.secondary)
                }
                Spacer()
            } else {
                // 预览
                HStack {
                    Text("将导出 \(replaceService.rules.count) 条规则")
                        .font(.subheadline)
                        .appThemeText(.secondary)
                    Spacer()
                }
                .padding(.horizontal)
                .padding(.top)
                
                // JSON 预览
                ScrollView {
                    Text(replaceService.exportRules())
                        .font(.system(.caption, design: .monospaced))
                        .appThemeText(.secondary)
                        .textSelection(.enabled)
                        .padding()
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .background(Color(.systemGray6))
                .cornerRadius(8)
                .padding(.horizontal)
                
                // 导出按钮
                HStack(spacing: 12) {
                    Button {
                        UIPasteboard.general.string = replaceService.exportRules()
                    } label: {
                        Label("复制到剪贴板", systemImage: "doc.on.doc")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    
                    LFShareLink(
                        item: replaceService.exportRules(),
                        preview: LFSharePreview("替换净化规则", image: Image(systemName: "text.badge.checkmark"))
                    ) {
                        Label("分享", systemImage: "square.and.arrow.up")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                }
                .padding(.horizontal)
                .padding(.bottom)
            }
        }
    }
}

// MARK: - 导入视图（四种方式分开）

private struct ReplaceRuleImportView: View {
    let dismiss: DismissAction
    @StateObject private var replaceService = ReplaceRuleService.shared
    
    // 各方式独立状态
    @State private var urlText = ""
    @State private var jsonText = ""
    @State private var showFilePicker = false
    
    @State private var isProcessing = false
    @State private var toast: ImportToast?
    
    struct ImportToast: Equatable {
        let message: String
        let isSuccess: Bool
    }
    
    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                // 1. 剪贴板导入
                clipboardSection
                
                // 2. URL 导入
                urlSection
                
                // 3. 本地文件导入
                fileSection
                
                // 4. 文本导入
                textSection
            }
            .padding(.horizontal)
            .padding(.bottom, 20)
        }
        .overlay(alignment: .bottom) {
            if let toast {
                toastBanner(toast)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .padding(.bottom, 8)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: toast)
        .copiedFileImporter(
            isPresented: $showFilePicker,
            allowedContentTypes: [.json, .plainText],
            allowsMultipleSelection: false
        ) { result in
            handleFileImport(result)
        }
    }
    
    // MARK: - 剪贴板导入
    
    @ViewBuilder
    private var clipboardSection: some View {
        importCard(
            icon: "doc.on.clipboard",
            title: "从剪贴板导入",
            description: "读取剪贴板中的 JSON 规则并直接导入"
        ) {
            Button {
                importFromClipboard()
            } label: {
                Text("读取并导入")
                    .fontWeight(.medium)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.regular)
            .disabled(isProcessing)
        }
    }
    
    // MARK: - URL 导入
    
    @ViewBuilder
    private var urlSection: some View {
        importCard(
            icon: "link",
            title: "从 URL 导入",
            description: "从网络地址下载 JSON 规则文件"
        ) {
            HStack(spacing: 8) {
                TextField("https://example.com/rules.json", text: $urlText)
                    .textInputAutocapitalization(.never)
                    .disableAutocorrection(true)
                    .textContentType(.URL)
                    .font(.system(.body, design: .monospaced))
                
                Button {
                    importFromURL()
                } label: {
                    Text("获取")
                        .fontWeight(.medium)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
                .disabled(urlText.trimmingCharacters(in: .whitespaces).isEmpty || isProcessing)
            }
        }
    }
    
    // MARK: - 本地文件导入
    
    @ViewBuilder
    private var fileSection: some View {
        importCard(
            icon: "doc",
            title: "从本地文件导入",
            description: "选择设备上的 JSON 或文本文件"
        ) {
            Button {
                showFilePicker = true
            } label: {
                Label("选择文件", systemImage: "folder")
                    .font(.body.weight(.medium))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.regular)
            .disabled(isProcessing)
        }
    }
    
    // MARK: - 文本导入
    
    @ViewBuilder
    private var textSection: some View {
        importCard(
            icon: "text.alignleft",
            title: "从文本导入",
            description: "手动粘贴或输入 JSON 规则内容"
        ) {
            VStack(spacing: 8) {
                TextEditor(text: $jsonText)
                    .font(.system(.caption, design: .monospaced))
                    .frame(minHeight: 120, maxHeight: 200)
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(Color(.separator), lineWidth: 0.5)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                
                Button {
                    performTextImport()
                } label: {
                    Text("导入")
                        .fontWeight(.medium)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
                .disabled(jsonText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isProcessing)
            }
        }
    }
    
    // MARK: - 通用卡片布局
    
    @ViewBuilder
    private func importCard(
        icon: String,
        title: String,
        description: String,
        @ViewBuilder content: () -> some View
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .appThemeAccent()
                    .font(.body.weight(.semibold))
                Text(title)
                    .font(.subheadline.weight(.semibold))
            }
            
            Text(description)
                .font(.caption)
                .appThemeText(.secondary)
            
            content()
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppThemeSurface.subtleFill(), in: RoundedRectangle(cornerRadius: 12))
    }
    
    // MARK: - Toast Banner
    
    @ViewBuilder
    private func toastBanner(_ toast: ImportToast) -> some View {
        HStack(spacing: 6) {
            Image(systemName: toast.isSuccess ? "checkmark.circle.fill" : "xmark.circle.fill")
            Text(toast.message)
                .font(.subheadline.weight(.medium))
        }
        .foregroundStyle(toast.isSuccess ? .green : .red)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(AppThemeSurface.fill(), in: Capsule())
    }
    
    // MARK: - 导入逻辑
    
    private func importFromClipboard() {
        guard let text = UIPasteboard.general.string, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            showToast("剪贴板为空", success: false)
            return
        }
        doImport(from: text)
    }
    
    private func importFromURL() {
        let trimmed = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), url.scheme != nil else {
            showToast("URL 格式不正确", success: false)
            return
        }
        
        isProcessing = true
        Task {
            do {
                let (data, _) = try await PlatformHTTP.sharedSession.data(from: url)
                if let jsonString = String(data: data, encoding: .utf8) {
                    if let result = await SmartImportService.smartImport(from: jsonString) {
                        showToast(result.message, success: result.isSuccess)
                        if result.isSuccess {
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                                dismiss()
                            }
                        }
                    } else {
                        showToast("无法识别的数据格式", success: false)
                    }
                } else {
                    showToast("数据编码不支持", success: false)
                }
            } catch {
                showToast("网络请求失败: \(error.localizedDescription)", success: false)
            }
            isProcessing = false
        }
    }
    
    private func handleFileImport(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            do {
                let data = try Data(contentsOf: url)
                guard let text = String(data: data, encoding: .utf8) else {
                    showToast("文件编码不支持", success: false)
                    return
                }
                doImport(from: text)
            } catch {
                showToast("读取文件失败", success: false)
            }
            
        case .failure:
            showToast("选择文件失败", success: false)
        }
    }
    
    private func performTextImport() {
        let text = jsonText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        doImport(from: text)
    }
    
    /// 通用导入并处理结果（智能识别类型）
    private func doImport(from jsonString: String) {
        isProcessing = true
        Task {
            if let result = await SmartImportService.smartImport(from: jsonString) {
                showToast(result.message, success: result.isSuccess)
                if result.isSuccess {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                        dismiss()
                    }
                }
            } else {
                showToast("无法识别的数据格式（支持配置文件/朗读源/替换规则）", success: false)
            }
            isProcessing = false
        }
    }
    
    private func showToast(_ message: String, success: Bool) {
        toast = ImportToast(message: message, isSuccess: success)
        if !success {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                if toast?.message == message { toast = nil }
            }
        }
    }
}
