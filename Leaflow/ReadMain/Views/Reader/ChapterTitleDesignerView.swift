import Combine
import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import WebKit

struct ChapterTitleDesignerView: View {
    let initialConfig: ChapterTitleConfig
    let appearanceName: String
    let onApply: (ChapterTitleDesignerSavePayload) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @StateObject private var bridge = ChapterTitleDesignerBridge()
    @State private var showImageImporter = false
    @State private var showPhotoPicker = false
    @State private var photoPickerItem: LFPhotosPickerItem?
    @State private var errorMessage: String?
    @State private var isApplying = false

    var body: some View {
        ChapterTitleDesignerWebView(bridge: bridge)
            .ignoresSafeArea(edges: .bottom)
            .navigationTitle("\(appearanceName)设计器")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        bridge.cancelSession()
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isApplying ? "应用中" : "应用") {
                        isApplying = true
                        bridge.requestExportForApply()
                    }
                    .disabled(isApplying)
                }
            }
            .copiedFileImporter(
                isPresented: $showImageImporter,
                allowedContentTypes: [.image],
                allowsMultipleSelection: false
            ) { result in
                handleImageImport(result)
            }
            .lfPhotosPicker(isPresented: $showPhotoPicker, selection: $photoPickerItem, matching: .images)
            .alert("设计器错误", isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )) {
                Button("好", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
            .onAppear {
                bridge.configure(
                    initialConfig: initialConfig,
                    colorScheme: colorScheme,
                    onRequestImportImageFromPhotos: {
                        photoPickerItem = nil
                        showPhotoPicker = true
                    },
                    onRequestImportImageFromFiles: {
                        showImageImporter = true
                    },
                    onApply: { payload in
                        do {
                            let normalized = payload.normalized()
                            let missing = ChapterTitleAssetManager.shared.validateAssetReferences(normalized.assetIds)
                            guard missing.isEmpty else {
                                throw ChapterTitleAssetError.missingAsset(missing.joined(separator: ", "))
                            }
                            bridge.commitSession(usedAssetIds: Set(normalized.assetIds))
                            onApply(normalized)
                            dismiss()
                        } catch {
                            isApplying = false
                            errorMessage = error.localizedDescription
                        }
                    },
                    onError: { message in
                        isApplying = false
                        errorMessage = message
                    }
                )
            }
            .lfOnChange(of: colorScheme) {
                bridge.sendTheme(colorScheme)
            }
            .lfOnChange(of: photoPickerItem) { _, newItem in
                handlePhotoImport(newItem)
            }
    }

    private func handleImageImport(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            let accessed = url.startAccessingSecurityScopedResource()
            defer {
                if accessed {
                    url.stopAccessingSecurityScopedResource()
                }
            }
            do {
                let asset = try ChapterTitleAssetManager.shared.importImage(from: url)
                insertImportedAsset(asset)
            } catch {
                errorMessage = error.localizedDescription
            }
        case .failure(let error):
            errorMessage = error.localizedDescription
        }
    }

    private func handlePhotoImport(_ item: LFPhotosPickerItem?) {
        guard let item else { return }
        Task {
            defer { photoPickerItem = nil }
            do {
                guard let data = try await item.loadTransferable(type: Data.self) else {
                    throw ChapterTitleAssetError.invalidImage
                }
                let type = preferredPhotoContentType(for: item)
                let asset = try ChapterTitleAssetManager.shared.importImage(
                    data: data,
                    preferredFilename: preferredPhotoFilename(contentType: type),
                    contentTypeHint: type
                )
                insertImportedAsset(asset)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func insertImportedAsset(_ asset: ChapterTitleAsset) {
        bridge.registerSessionImport(asset.id)
        bridge.insertAsset(asset)
    }

    private func preferredPhotoContentType(for item: LFPhotosPickerItem) -> UTType? {
        item.supportedContentTypes.first(where: { $0.conforms(to: .image) })
    }

    private func preferredPhotoFilename(contentType: UTType?) -> String {
        let fileExtension = contentType?.preferredFilenameExtension ?? "png"
        return "photo.\(fileExtension)"
    }
}

struct ChapterTitleDesignerWebView: UIViewRepresentable {
    @ObservedObject var bridge: ChapterTitleDesignerBridge
    private final class WeakDesignerMessageHandler: NSObject, WKScriptMessageHandler {
        private weak var target: (any WKScriptMessageHandler)?
        init(target: any WKScriptMessageHandler) { self.target = target }
        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            target?.userContentController(userContentController, didReceive: message)
        }
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        let contentController = WKUserContentController()
        let weakProxy = WeakDesignerMessageHandler(target: bridge)
        for name in ChapterTitleDesignerBridge.MessageName.allCases {
            contentController.add(weakProxy, name: name.rawValue)
        }
        configuration.userContentController = contentController
        configuration.setURLSchemeHandler(
            ChapterTitleAssetURLSchemeHandler(),
            forURLScheme: ChapterTitleAssetManager.assetScheme
        )

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = bridge
        webView.uiDelegate = bridge
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        bridge.attach(webView)
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {}

    static func dismantleUIView(_ uiView: WKWebView, coordinator: ()) {
        for name in ChapterTitleDesignerBridge.MessageName.allCases {
            uiView.configuration.userContentController.removeScriptMessageHandler(forName: name.rawValue)
        }
    }
}

@MainActor
final class ChapterTitleDesignerBridge: NSObject, WKScriptMessageHandler, WKNavigationDelegate, WKUIDelegate, ObservableObject {
    enum MessageName: String, CaseIterable {
        case requestImportImageFromPhotos
        case requestImportImageFromFiles
        case projectChanged
        case exportProject
        case reportError
    }

    private weak var webView: WKWebView?
    @Published private var initialConfig = ChapterTitleConfig.default
    @Published private var pendingInit = false
    @Published private var hasLoaded = false
    @Published private var sessionImportedAssetIds = Set<String>()
    @Published private var lastDraftPayload: ChapterTitleDesignerSavePayload?
    @Published private var onRequestImportImageFromPhotos: (() -> Void)?
    @Published private var onRequestImportImageFromFiles: (() -> Void)?
    @Published private var onApply: ((ChapterTitleDesignerSavePayload) -> Void)?
    @Published private var onError: ((String) -> Void)?

    func configure(
        initialConfig: ChapterTitleConfig,
        colorScheme: ColorScheme,
        onRequestImportImageFromPhotos: @escaping () -> Void,
        onRequestImportImageFromFiles: @escaping () -> Void,
        onApply: @escaping (ChapterTitleDesignerSavePayload) -> Void,
        onError: @escaping (String) -> Void
    ) {
        self.initialConfig = initialConfig
        self.onRequestImportImageFromPhotos = onRequestImportImageFromPhotos
        self.onRequestImportImageFromFiles = onRequestImportImageFromFiles
        self.onApply = onApply
        self.onError = onError
        loadDesignerIfNeeded()
        sendTheme(colorScheme)
        if hasLoaded {
            sendInitialState()
        } else {
            pendingInit = true
        }
    }

    func attach(_ webView: WKWebView) {
        self.webView = webView
        loadDesignerIfNeeded()
    }

    func registerSessionImport(_ assetId: String) {
        sessionImportedAssetIds.insert(assetId)
    }

    func cancelSession() {
        ChapterTitleAssetManager.shared.removeAssets(ids: sessionImportedAssetIds)
        sessionImportedAssetIds.removeAll()
    }

    func commitSession(usedAssetIds: Set<String>) {
        let unused = sessionImportedAssetIds.subtracting(usedAssetIds)
        ChapterTitleAssetManager.shared.removeAssets(ids: unused)
        sessionImportedAssetIds.removeAll()
    }

    func insertAsset(_ asset: ChapterTitleAsset) {
        send(command: "insertAsset", payload: asset)
    }

    func sendTheme(_ colorScheme: ColorScheme) {
        send(command: "setTheme", payload: [
            "scheme": colorScheme == .dark ? "dark" : "light"
        ])
    }

    /// 把外部"阅读字体 / 章节数字体 / 章节名字体"的实际字体环境同步到设计器 WebView。
    /// 设计器的元素默认 font-family 写的是 "章节数字体" / "章节名字体" 这种占位字符串，
    /// 浏览器本身找不到这俩字体；这里通过注入 @font-face 把它们绑定到真实字体上。
    func sendFontEnvironment() {
        let css = buildFontEnvironmentCSS()
        send(command: "setFontEnvironment", payload: ["css": css])
    }

    private func buildFontEnvironmentCSS() -> String {
        let readingFont = ReadingSettings.shared.fontFamily
        let numFont = initialConfig.chapterNumberFont
        let nameFont = initialConfig.chapterNameFont
        // 空 = 跟随阅读字体
        let effectiveNum = numFont.isEmpty ? readingFont : numFont
        let effectiveName = nameFont.isEmpty ? readingFont : nameFont

        var parts: [String] = []
        parts.append(fontFaceRule(family: "章节数字体", source: effectiveNum))
        parts.append(fontFaceRule(family: "章节名字体", source: effectiveName))
        // type=text 默认 font-family: inherit，让画布根节点带上阅读字体
        parts.append(".qr-title-canvas, .qr-title-canvas .qr-design-element { font-family: \(familyChain(readingFont)); }")
        return parts.joined(separator: "\n")
    }

    /// 为占位 family 名生成一条 @font-face，让 `font-family: "章节数字体"` 这种写法生效。
    private func fontFaceRule(family: String, source: String) -> String {
        let placeholder = escapeCSS(family)
        // 系统字体
        if source.isEmpty || source == "System" {
            return "@font-face{font-family:'\(placeholder)';src:local('PingFang SC'),local('PingFang TC'),local('Helvetica Neue'),local('Helvetica');}"
        }
        // 用户导入字体 → base64 内联（设计器 WebView 没有 Documents 读取权限，用 data URL 最稳）
        if let info = CustomFontService.shared.importedFonts.first(where: { $0.postScriptName == source }) {
            let fontURL = CustomFontService.shared.fontsDirectory.appendingPathComponent(info.fileName)
            if let data = try? Data(contentsOf: fontURL) {
                let base64 = data.base64EncodedString()
                let ext = fontURL.pathExtension.lowercased()
                let (mime, format) = fontWebMetadata(forExtension: ext)
                let formatSuffix = format.map { " format('\($0)')" } ?? ""
                return "@font-face{font-family:'\(placeholder)';src:url(data:\(mime);base64,\(base64))\(formatSuffix),local('\(escapeCSS(source))'),local('PingFang SC'),local('Helvetica Neue');font-display:swap;}"
            }
        }
        // 兜底当作 iOS 可识别的字体名直接 local()
        return "@font-face{font-family:'\(placeholder)';src:local('\(escapeCSS(source))'),local('PingFang SC'),local('Helvetica Neue');}"
    }

    private func familyChain(_ family: String) -> String {
        let fallbacks = "-apple-system, BlinkMacSystemFont, 'PingFang SC', 'Helvetica Neue', sans-serif"
        if family.isEmpty || family == "System" { return fallbacks }
        return "'\(escapeCSS(family))', \(fallbacks)"
    }

    private func fontWebMetadata(forExtension fileExtension: String) -> (mimeType: String, formatName: String?) {
        switch fileExtension {
        case "ttf": return ("font/ttf", "truetype")
        case "otf": return ("font/otf", "opentype")
        case "woff": return ("font/woff", "woff")
        case "woff2": return ("font/woff2", "woff2")
        default: return ("application/octet-stream", nil)
        }
    }

    private func escapeCSS(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "'", with: "\\'")
    }

    func requestExportForApply() {
        evaluate("""
        (function(){
          if (window.qireaderTitleDesigner && typeof window.qireaderTitleDesigner.requestExport === 'function') {
            window.qireaderTitleDesigner.requestExport();
            return true;
          }
          if (typeof window.exportProject === 'function') {
            window.exportProject();
            return true;
          }
          return false;
        })();
        """) { [weak self] result, _ in
            guard let self else { return }
            if (result as? Bool) != true {
                self.onError?("设计器尚未提供导出接口。")
            }
        }
    }

    nonisolated func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        Task { @MainActor [weak self] in
            self?.handleMessage(name: message.name, body: message.body)
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        hasLoaded = true
        sendInitialState()
        pendingInit = false
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        onError?(error.localizedDescription)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        onError?(error.localizedDescription)
    }

    private func loadDesignerIfNeeded() {
        guard let webView, webView.url == nil else { return }
        guard let url = designerIndexURL() else {
            onError?("未找到 ChapterTitleDesigner/index.html。")
            return
        }
        webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
    }

    private func designerIndexURL() -> URL? {
        if let bundled = Bundle.main.url(
            forResource: "index",
            withExtension: "html",
            subdirectory: "ChapterTitleDesigner"
        ) {
            return bundled
        }
        if let bundled = Bundle.main.url(
            forResource: "index",
            withExtension: "html",
            subdirectory: "ReadMain/Resources/ChapterTitleDesigner"
        ) {
            return bundled
        }
        if let bundled = Bundle.main.url(forResource: "index", withExtension: "html") {
            return bundled
        }
        let sourceURL = URL(fileURLWithPath: #filePath)
        let repoCandidate = sourceURL
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Resources/ChapterTitleDesigner/index.html")
        if FileManager.default.fileExists(atPath: repoCandidate.path) {
            return repoCandidate
        }
        return nil
    }

    private func sendInitialState() {
        // 完全跟随外部设置：用户模板为空时回退到 renderer 共用的 defaultHTMLTemplate
        // （即"编辑模板"页面看到的同一个默认），不再有设计器专属的"加料"默认。
        let htmlTemplate = initialConfig.htmlTemplate.isEmpty
            ? ChapterTitleConfig.defaultHTMLTemplate
            : initialConfig.htmlTemplate
        let projectJSON = initialConfig.designerProjectJSON
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .isEmpty ? nil : initialConfig.designerProjectJSON

        let initPayload = DesignerInitPayload(
            projectJSON: projectJSON,
            htmlTemplate: htmlTemplate,
            canvasHeight: Double(initialConfig.htmlHeight),
            assetIds: initialConfig.assetIds,
            sample: DesignerSampleTitle(chapterNumber: "第一章", chapterName: "初入江湖", originalTitle: "第一章 初入江湖")
        )
        // 字体环境必须先于 initProject，因为初始化时就会渲染元素并应用 font-family
        sendFontEnvironment()
        send(command: "initProject", payload: initPayload)
        sendAssets(ids: initialConfig.assetIds)
    }

    private func sendAssets(ids: [String]) {
        send(command: "setAssets", payload: ChapterTitleAssetManager.shared.listAssets(ids: ids))
    }

    private func handleMessage(name: String, body: Any) {
        guard let messageName = MessageName(rawValue: name) else { return }
        switch messageName {
        case .requestImportImageFromPhotos:
            onRequestImportImageFromPhotos?()
        case .requestImportImageFromFiles:
            onRequestImportImageFromFiles?()
        case .projectChanged:
            lastDraftPayload = try? decodeSavePayload(from: body)
        case .exportProject:
            do {
                let payload = try decodeSavePayload(from: body)
                lastDraftPayload = payload
                onApply?(payload)
            } catch {
                onError?(error.localizedDescription)
            }
        case .reportError:
            onError?(stringValue(from: body) ?? "设计器发生未知错误。")
        }
    }

    private func decodeSavePayload(from body: Any) throws -> ChapterTitleDesignerSavePayload {
        if let payload = body as? [String: Any] {
            let data = try JSONSerialization.data(withJSONObject: payload)
            return try JSONDecoder().decode(ChapterTitleDesignerSavePayload.self, from: data)
        }
        if let json = body as? String, let data = json.data(using: .utf8) {
            return try JSONDecoder().decode(ChapterTitleDesignerSavePayload.self, from: data)
        }
        throw NSError(
            domain: "ChapterTitleDesigner",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: "设计器导出数据格式无效。"]
        )
    }

    private func stringValue(from body: Any) -> String? {
        if let value = body as? String { return value }
        if let dict = body as? [String: Any] {
            return (dict["message"] as? String) ?? (dict["error"] as? String)
        }
        return nil
    }

    private func send<T: Encodable>(command: String, payload: T) {
        guard let data = try? JSONEncoder().encode(DesignerCommand(command: command, payload: payload)),
              let json = String(data: data, encoding: .utf8) else {
            return
        }
        evaluate("""
        (function(message){
          if (window.qireaderTitleDesigner && typeof window.qireaderTitleDesigner.receive === 'function') {
            window.qireaderTitleDesigner.receive(message);
          } else if (typeof window.receiveQireaderTitleDesignerMessage === 'function') {
            window.receiveQireaderTitleDesignerMessage(message);
          } else {
            window.__qireaderPendingMessages = window.__qireaderPendingMessages || [];
            window.__qireaderPendingMessages.push(message);
          }
        })(\(json));
        """)
    }

    private func evaluate(_ script: String, completion: ((Any?, Error?) -> Void)? = nil) {
        webView?.evaluateJavaScript(script) { result, error in
            completion?(result, error)
        }
    }
}

private struct DesignerCommand<T: Encodable>: Encodable {
    let command: String
    let payload: T
}

private struct DesignerInitPayload: Encodable {
    let projectJSON: String?
    let htmlTemplate: String
    let canvasHeight: Double
    let assetIds: [String]
    let sample: DesignerSampleTitle
}

private struct DesignerSampleTitle: Encodable {
    let chapterNumber: String
    let chapterName: String
    let originalTitle: String
}
