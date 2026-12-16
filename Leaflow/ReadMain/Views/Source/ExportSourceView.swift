import SwiftUI
import UniformTypeIdentifiers

private struct SourceFileShareButton: View {
    let fileURL: URL
    @State private var showing = false

    private var label: some View {
        Label("分享", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity)
    }

    var body: some View {
        if #available(iOS 16.0, *) {
            ShareLink(item: fileURL, preview: SharePreview(fileURL.lastPathComponent, image: Image(systemName: "doc.text"))) { label }
        } else {
            Button { showing = true } label: { label }
                .sheet(isPresented: $showing) { LFActivitySheet(items: [fileURL]) }
        }
    }
}

// MARK: - 导出视图
struct ExportSourceView: View {
    @Environment(\.dismiss) private var dismiss
    let sources: [BookSource]
    
    @State private var prettyPrint = true
    @State private var exportText = ""
    @State private var previewText = ""
    @State private var copied = false
    @State private var isGenerating = true
    @State private var jsonSize = ""
    @State private var exportFileURL: URL?
    
    var body: some View {
        LFNavigationStack {
            VStack(spacing: 0) {
                // 信息栏
                HStack {
                    Image(systemName: "info.circle")
                    Text("将导出 \(sources.count) 个配置")
                    if !jsonSize.isEmpty {
                        Text("(\(jsonSize))")
                    }
                }
                .font(.themed(.caption))
                .appThemeText(.secondary)
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(.systemGroupedBackground))
                
                // 选项
                Toggle("格式化输出", isOn: $prettyPrint)
                    .padding()
                    .lfOnChange(of: prettyPrint) { _, _ in
                        Task { await generateExport() }
                    }
                
                // 预览（仅显示截断内容）
                if isGenerating {
                    Spacer()
                    ProgressView("正在生成...")
                    Spacer()
                } else {
                    ScrollView {
                        Text(previewText)
                            .font(.system(.caption, design: .monospaced))
                            .padding()
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .background(Color(.systemGroupedBackground))
                }
                
                // 操作按钮
                HStack(spacing: 16) {
                    Button {
                        UIPasteboard.general.string = exportText
                        copied = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                            copied = false
                        }
                    } label: {
                        Label(copied ? "已复制" : "复制", systemImage: copied ? "checkmark" : "doc.on.doc")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(copied ? .green : .accentColor)
                    .disabled(isGenerating)
                    
                    if let fileURL = exportFileURL {
                        SourceFileShareButton(fileURL: fileURL).buttonStyle(.bordered)
                    } else {
                        Button {} label: {
                            Label("分享", systemImage: "square.and.arrow.up")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .disabled(true)
                    }
                }
                .controlSize(.large)
                .padding()
            }
            .navigationTitle("导出配置文件")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("关闭") { dismiss() }
                }
            }
            .task {
                await generateExport()
            }
            .onDisappear {
                cleanupTempFile()
            }
        }
    }
    
    private func generateExport() async {
        let (pretty, sourcesToEncode) = await MainActor.run { (prettyPrint, sources) }
        await MainActor.run { isGenerating = true }
        
        let (json, size, fileURL) = await BlockingIOExecutor.run {
            let encoder = JSONEncoder()
            if pretty {
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            }
            guard let data = try? encoder.encode(sourcesToEncode),
                  let str = String(data: data, encoding: .utf8) else {
                return ("[]", "0 B", nil as URL?)
            }
            let sizeStr = ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file)
            let url = Self.writeTempJSONFile(data: data, sources: sourcesToEncode)
            return (str, sizeStr, url)
        }

        await MainActor.run {
            exportText = json
            jsonSize = size
            exportFileURL = fileURL
            if json.count > 2000 {
                previewText = String(json.prefix(2000)) + "\n\n... (已截断，点击复制或分享获取完整内容)"
            } else {
                previewText = json
            }
            isGenerating = false
        }
    }
    
    private func cleanupTempFile() {
        if let url = exportFileURL {
            try? FileManager.default.removeItem(at: url)
        }
    }
    
    // MARK: - 工具方法
    
    /// 生成导出文件名
    nonisolated static func exportFileName(for sources: [BookSource]) -> String {
        if sources.count == 1, let name = sources.first?.bookSourceName {
            // 清理文件名中的非法字符
            let cleaned = name.replacingOccurrences(of: "[/\\\\:*?\"<>|]", with: "_", options: .regularExpression)
            return "\(cleaned).json"
        }
        return "配置文件_\(sources.count)个.json"
    }
    
    /// 将 JSON 数据写入临时 .json 文件
    nonisolated static func writeTempJSONFile(data: Data, sources: [BookSource]) -> URL? {
        let fileName = exportFileName(for: sources)
        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)
        // 清理同名旧文件
        try? FileManager.default.removeItem(at: tempURL)
        do {
            try data.write(to: tempURL)
            return tempURL
        } catch {
            return nil
        }
    }
    
    /// 直接弹出系统分享菜单（用于单个配置长按导出）
    @MainActor
    static func shareSourcesDirectly(_ sources: [BookSource]) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(sources),
              let tempURL = writeTempJSONFile(data: data, sources: sources) else {
            return
        }
        let activityVC = UIActivityViewController(activityItems: [tempURL], applicationActivities: nil)
        activityVC.completionWithItemsHandler = { _, _, _, _ in
            try? FileManager.default.removeItem(at: tempURL)
        }
        guard let windowScene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
              let rootVC = windowScene.windows.first?.rootViewController else {
            return
        }
        // 找到最上层的 presented VC
        var topVC = rootVC
        while let presented = topVC.presentedViewController {
            topVC = presented
        }
        if let popover = activityVC.popoverPresentationController {
            popover.sourceView = topVC.view
            popover.sourceRect = CGRect(x: topVC.view.bounds.midX, y: topVC.view.bounds.midY, width: 0, height: 0)
            popover.permittedArrowDirections = []
        }
        topVC.present(activityVC, animated: true)
    }
}
