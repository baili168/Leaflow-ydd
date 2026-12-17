import SwiftUI
import UniformTypeIdentifiers

// MARK: - 导入视图
struct ImportSourceView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var sourceService: SourceService
    
    let onSuccess: () -> Void
    
    @State private var sourceText = ""
    @State private var isImporting = false
    @State private var resultMessage: String?
    @State private var isSuccess = false
    @State private var showFileImporter = false
    
    var body: some View {
        LFNavigationStack {
            VStack(spacing: 0) {
                // 提示信息
                HStack {
                    Image(systemName: "info.circle")
                    Text("支持 JSON 格式的配置文件数据")
                    Spacer()
                    Button {
                        showFileImporter = true
                    } label: {
                        Label("从文件导入", systemImage: "folder")
                            .labelStyle(.titleAndIcon)
                    }
                    .buttonStyle(.borderless)
                }
                .font(.themed(.caption))
                .appThemeText(.secondary)
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(.systemGroupedBackground))
                
                // 输入框
                TextEditor(text: $sourceText)
                    .accessibilityIdentifier("import.text.editor")
                    .font(.system(.body, design: .monospaced))
                    .padding(8)
                
                // 结果提示
                if let msg = resultMessage {
                    HStack {
                        Image(systemName: isSuccess ? "checkmark.circle.fill" : "xmark.circle.fill")
                        Text(msg)
                    }
                    .foregroundColor(isSuccess ? .green : .red)
                    .padding()
                }
                
                // 导入按钮
                Button {
                    performImport()
                } label: {
                    if isImporting {
                        ProgressView()
                    } else {
                        Text("导入")
                            .lfFontWeight(.semibold)
                            .frame(maxWidth: .infinity)
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(sourceText.isEmpty || isImporting)
                .accessibilityIdentifier("import.text.submit")
                .padding()
            }
            .navigationTitle("导入配置文件")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    HStack(spacing: 12) {
                        Button {
                            showFileImporter = true
                        } label: {
                            Label("文件", systemImage: "folder")
                        }

                        Button {
                            if let text = UIPasteboard.general.string {
                                sourceText = text
                            }
                        } label: {
                            Label("粘贴", systemImage: "doc.on.clipboard")
                        }
                    }
                }
            }
            .copiedFileImporter(
                isPresented: $showFileImporter,
                allowedContentTypes: [.json, .plainText],
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    guard let url = urls.first else { return }
                    importFromFile(url)
                case .failure(let error):
                    Logger.warning("[配置导入] 文件选择失败: \(error)")
                    resultMessage = "文件导入失败：\(error.localizedDescription)"
                    isSuccess = false
                }
            }
        }
    }
    
    private func performImport() {
        isImporting = true
        Task {
            if let result = await SmartImportService.smartImport(from: sourceText) {
                resultMessage = result.message
                isSuccess = result.isSuccess
                if result.isSuccess {
                    onSuccess()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                        dismiss()
                    }
                }
            } else {
                resultMessage = "无法识别的数据格式（支持配置文件/朗读源/替换规则）"
                isSuccess = false
            }
            isImporting = false
        }
    }

    private func importFromFile(_ url: URL) {
        do {
            let data = try Data(contentsOf: url)
            guard let content = String(data: data, encoding: .utf8) else {
                resultMessage = "文件内容不是有效的 UTF-8 文本"
                isSuccess = false
                return
            }
            sourceText = content
            resultMessage = "已读取「\(url.lastPathComponent)」，点击“导入”完成"
            isSuccess = true
        } catch {
            Logger.warning("[配置导入] 读取文件失败: \(error)")
            resultMessage = "读取文件失败：\(error.localizedDescription)"
            isSuccess = false
        }
    }
}
