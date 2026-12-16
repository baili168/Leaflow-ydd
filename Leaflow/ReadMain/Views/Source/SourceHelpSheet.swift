import SwiftUI
import WebKit

enum SourceHelpDocument: String, CaseIterable, Identifiable {
    case ruleHelp
    case xpathHelp
    case regexHelp
    case jsHelp

    var id: String { rawValue }

    var title: String {
        switch self {
        case .ruleHelp:
            return "规则帮助"
        case .xpathHelp:
            return "XPath 帮助"
        case .regexHelp:
            return "正则帮助"
        case .jsHelp:
            return "JS 帮助"
        }
    }

    var shortTitle: String {
        switch self {
        case .ruleHelp:
            return "规则"
        case .xpathHelp:
            return "XPath"
        case .regexHelp:
            return "正则"
        case .jsHelp:
            return "JS"
        }
    }

    var systemImage: String {
        switch self {
        case .ruleHelp:
            return "list.bullet.rectangle"
        case .xpathHelp:
            return "point.3.connected.trianglepath.dotted"
        case .regexHelp:
            return "character.cursor.ibeam"
        case .jsHelp:
            return "curlybraces.square"
        }
    }

    var htmlResourceName: String { rawValue }
}

private enum SourceHelpRepository {
    static func htmlURL(for document: SourceHelpDocument) -> URL? {
        Bundle.main.url(forResource: document.htmlResourceName, withExtension: "html")
    }

    static func hasHTML(for document: SourceHelpDocument) -> Bool {
        htmlURL(for: document) != nil
    }
}

struct SourceHelpSheet: View {
    @Environment(\.dismiss) private var dismiss

    @State private var selectedDocument: SourceHelpDocument
    @State private var searchText = ""
    @State private var matchCount = 0

    init(initialDocument: SourceHelpDocument) {
        _selectedDocument = State(initialValue: initialDocument)
    }

    private var searchKeyword: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var hasHTML: Bool {
        SourceHelpRepository.hasHTML(for: selectedDocument)
    }

    private var selectedHTMLURL: URL? {
        SourceHelpRepository.htmlURL(for: selectedDocument)
    }

    var body: some View {
        LFNavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                Picker("帮助文档", selection: $selectedDocument) {
                    ForEach(SourceHelpDocument.allCases) { document in
                        Text(document.shortTitle).tag(document)
                    }
                }
                .pickerStyle(.segmented)

                if !searchKeyword.isEmpty {
                    HStack {
                        Label(
                            matchCount > 0 ? "匹配 \(matchCount) 处" : "未找到匹配内容",
                            systemImage: matchCount > 0 ? "line.3.horizontal.decrease.circle" : "magnifyingglass"
                        )
                        Spacer()
                        Text("页内高亮")
                    }
                    .font(.caption)
                    .appThemeText(.secondary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(AppThemeSurface.subtleFill(), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }

                Group {
                    if hasHTML {
                        HTMLHelpWebView(
                            htmlURL: selectedHTMLURL,
                            searchText: searchKeyword,
                            logPrefix: "[SourceHelp]",
                            matchCount: $matchCount
                        )
                            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 18, style: .continuous)
                                    .stroke(Color.primary.opacity(0.08), lineWidth: 1)
                            }
                    } else {
                        LFContentUnavailableView {
                            Label("帮助文档不可用", systemImage: "doc.text.magnifyingglass")
                        } description: {
                            Text("未能读取内置帮助资源，请稍后重试。")
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .padding(16)
            .background {
                ColorMixedBackground().ignoresSafeArea()
            }
            .navigationTitle(selectedDocument.title)
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $searchText, prompt: "搜索当前帮助")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .lfOnChange(of: selectedDocument) { _, _ in
                matchCount = 0
            }
        }
        .lfPresentationDetents([.large])
    }
}

struct HTMLHelpWebView: UIViewRepresentable {
    let htmlURL: URL?
    let searchText: String
    let logPrefix: String
    @Binding var matchCount: Int

    func makeCoordinator() -> Coordinator {
        Coordinator(matchCount: $matchCount, logPrefix: logPrefix)
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        let contentController = WKUserContentController()
        contentController.add(WeakHelpScriptMessageHandler(target: context.coordinator), name: Coordinator.searchHandlerName)
        configuration.userContentController = contentController
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.scrollView.contentInsetAdjustmentBehavior = .never

        context.coordinator.webView = webView
        context.coordinator.update(htmlURL: htmlURL, searchText: searchText)
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        context.coordinator.update(htmlURL: htmlURL, searchText: searchText)
    }

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        coordinator.teardown()
    }

    private final class WeakHelpScriptMessageHandler: NSObject, WKScriptMessageHandler {
        private weak var target: (any WKScriptMessageHandler)?
        init(target: any WKScriptMessageHandler) { self.target = target }
        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            target?.userContentController(userContentController, didReceive: message)
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        static let searchHandlerName = "helpSearch"

        @Binding private var matchCount: Int
        private let logPrefix: String
        weak var webView: WKWebView?
        private var loadedURL: URL?
        private var pendingSearchText = ""

        init(matchCount: Binding<Int>, logPrefix: String) {
            _matchCount = matchCount
            self.logPrefix = logPrefix
        }

        func update(htmlURL: URL?, searchText: String) {
            pendingSearchText = searchText

            guard loadedURL == htmlURL else {
                if matchCount != 0 {
                    Task { @MainActor [weak self] in
                        self?.matchCount = 0
                    }
                }
                load(htmlURL: htmlURL)
                return
            }

            applySearchIfNeeded()
        }

        func teardown() {
            webView?.stopLoading()
            webView?.navigationDelegate = nil
            webView?.configuration.userContentController.removeScriptMessageHandler(forName: Self.searchHandlerName)
            webView = nil
        }

        func webView(_ webView: WKWebView, respondTo challenge: URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
            handleTrustAllServerTrustChallenge(challenge)
        }

        private func load(htmlURL: URL?) {
            guard let webView,
                  let htmlURL else {
                loadedURL = nil
                return
            }

            loadedURL = htmlURL
            webView.loadFileURL(htmlURL, allowingReadAccessTo: htmlURL.deletingLastPathComponent())
        }

        private func applySearchIfNeeded() {
            guard let webView else { return }
            let escaped = Self.escapeForJavaScriptLiteral(pendingSearchText)
            webView.evaluateJavaScript("window.qireaderHelpApplySearch('" + escaped + "');") { _, error in
                if let error {
                    Logger.warning("\(self.logPrefix) 执行搜索高亮失败: \(error.localizedDescription)")
                }
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            applySearchIfNeeded()
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.name == Self.searchHandlerName else { return }

            let resolvedCount: Int
            if let intValue = message.body as? Int {
                resolvedCount = intValue
            } else if let doubleValue = message.body as? Double {
                resolvedCount = Int(doubleValue)
            } else {
                resolvedCount = 0
            }

            DispatchQueue.main.async {
                self.matchCount = resolvedCount
            }
        }

        private static func escapeForJavaScriptLiteral(_ value: String) -> String {
            value
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "'", with: "\\'")
                .replacingOccurrences(of: "\n", with: "\\n")
                .replacingOccurrences(of: "\r", with: "\\r")
                .replacingOccurrences(of: "\u{2028}", with: "\\u2028")
                .replacingOccurrences(of: "\u{2029}", with: "\\u2029")
        }
    }
}
