import SwiftUI

// MARK: - URL导入视图
struct URLImportView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var sourceService: SourceService
    
    let onSuccess: () -> Void
    
    @State private var urlText = ""
    @State private var isImporting = false
    @State private var resultMessage: String?
    @State private var isSuccess = false
    @State private var importTask: Task<Void, Never>?
    
    var body: some View {
        LFNavigationStack {
            VStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("配置文件 URL")
                        .font(.themed(.subheadline))
                        .appThemeText(.secondary)
                    TextField("输入配置文件链接地址", text: $urlText)
                        .accessibilityIdentifier("import.url.field")
                        .textFieldStyle(.roundedBorder)
                        .autocapitalization(.none)
                        .keyboardType(.URL)
                        .submitLabel(.go)
                        .onSubmit { if !urlText.isEmpty { performImport() } }
                }
                
                if let msg = resultMessage {
                    HStack {
                        Image(systemName: isSuccess ? "checkmark.circle.fill" : "xmark.circle.fill")
                        Text(msg)
                    }
                    .font(.themed(.subheadline))
                    .foregroundColor(isSuccess ? .green : .red)
                }
                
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
                .disabled(urlText.isEmpty || isImporting)
                .accessibilityIdentifier("import.url.submit")
                
                Spacer()
            }
            .padding()
            .navigationTitle("URL导入")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        if let text = UIPasteboard.general.string {
                            urlText = text
                        }
                    } label: {
                        Label("粘贴", systemImage: "doc.on.clipboard")
                    }
                }
            }
        }
        .onAppear {
            if ProcessInfo.processInfo.environment["LEAFLOW_UI_DIAGNOSTICS"] == "1" {
                NSLog("LeaflowUIFlow URLImport sheet-visible")
            }
        }
        .onDisappear { importTask?.cancel() }
    }
    
    private func performImport() {
        guard let url = URL(string: urlText) else {
            resultMessage = "无效的URL"
            isSuccess = false
            return
        }
        
        isImporting = true
        importTask?.cancel()
        importTask = Task {
            do {
                if ProcessInfo.processInfo.environment["LEAFLOW_UI_DIAGNOSTICS"] == "1" {
                    NSLog("LeaflowUIFlow URLImport fetch-start")
                }
                let data = try await SmartImportService.fetchImportData(from: url)
                if ProcessInfo.processInfo.environment["LEAFLOW_UI_DIAGNOSTICS"] == "1" {
                    NSLog("LeaflowUIFlow URLImport fetch-finished bytes=%ld", data.count)
                }
                if let json = String(data: data, encoding: .utf8) {
                    if ProcessInfo.processInfo.environment["LEAFLOW_UI_DIAGNOSTICS"] == "1" {
                        NSLog("LeaflowUIFlow URLImport utf8-bytes=%ld", json.utf8.count)
                    }
                    if ProcessInfo.processInfo.environment["LEAFLOW_UI_DIAGNOSTICS"] == "1" {
                        NSLog("LeaflowUIFlow URLImport smart-import-start")
                    }
                    if let result = await SmartImportService.smartImport(from: json) {
                        if ProcessInfo.processInfo.environment["LEAFLOW_UI_DIAGNOSTICS"] == "1" {
                            NSLog("LeaflowUIFlow URLImport smart-import-finished type=%@ count=%ld success=%d",
                                  result.type.rawValue, result.count, result.isSuccess ? 1 : 0)
                        }
                        resultMessage = result.message
                        isSuccess = result.isSuccess
                        if result.isSuccess {
                            onSuccess()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                                if ProcessInfo.processInfo.environment["LEAFLOW_UI_DIAGNOSTICS"] == "1" {
                                    NSLog("LeaflowUIFlow URLImport dismiss-sheet")
                                }
                                dismiss()
                            }
                        }
                    } else {
                        resultMessage = "无法识别的数据格式（支持配置文件/朗读源/替换规则）"
                        isSuccess = false
                    }
                }
            } catch {
                resultMessage = "网络请求失败"
                isSuccess = false
            }
            isImporting = false
        }
    }
}
