import SwiftUI
import WebKit

/// 规则编辑器的实时预览：使用与阅读页相同的外壳和 `reader-ext.js`，所见即所得。
struct ReaderContentPreviewView: View {
    let sampleText: String
    let contentOverride: ReaderContentOverride
    /// 高度随内容自适应，超过上限时在预览内滚动
    var maxHeight: CGFloat = 420
    /// 内容很短时也保持的最小高度
    var minHeight: CGFloat = 60
    /// 预览渲染后各规则的命中次数（规则 id → 次数）
    var onResult: (([String: Int]) -> Void)?
    /// 运行时错误（正则编译、钩子异常、完整性回退等）
    var onErrors: (([ReaderContentPreviewError]) -> Void)?

    @State private var height: CGFloat = 120

    var body: some View {
        ReaderContentPreviewWebView(
            sampleText: sampleText,
            contentOverride: contentOverride,
            onHeight: { height = min(max($0, minHeight), maxHeight) },
            onResult: onResult,
            onErrors: onErrors
        )
        .frame(height: min(max(height, minHeight), maxHeight))
        .animation(.easeOut(duration: 0.2), value: height)
    }
}

struct ReaderContentPreviewError: Identifiable, Equatable {
    let kind: String
    let ruleID: String
    let message: String

    var id: String { "\(kind):\(ruleID):\(message)" }

    var title: String {
        switch kind {
        case "rule": "规则"
        case "global": "正文脚本"
        case "integrity": "正文完整性"
        default: kind
        }
    }
}

private struct ReaderContentPreviewWebView: UIViewRepresentable {
    let sampleText: String
    let contentOverride: ReaderContentOverride
    let onHeight: (CGFloat) -> Void
    let onResult: (([String: Int]) -> Void)?
    let onErrors: (([ReaderContentPreviewError]) -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(
            ChapterTitleAssetURLSchemeHandler(),
            forURLScheme: ChapterTitleAssetManager.assetScheme
        )
        configuration.userContentController.add(ReaderWebViewMessageHandler(target: context.coordinator), name: "qiReader")
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        context.coordinator.webView = webView
        if let url = try? ReaderWebShell.write(.scroll) {
            webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        }
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        let coordinator = context.coordinator
        coordinator.onHeight = onHeight
        coordinator.onResult = onResult
        coordinator.onErrors = onErrors
        coordinator.schedule(sampleText: sampleText, contentOverride: contentOverride)
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        coordinator.debounce?.cancel()
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "qiReader")
    }

    @MainActor
    final class Coordinator: NSObject, WKScriptMessageHandler {
        weak var webView: WKWebView?
        var onHeight: ((CGFloat) -> Void)?
        var onResult: (([String: Int]) -> Void)?
        var onErrors: (([ReaderContentPreviewError]) -> Void)?
        var debounce: Task<Void, Never>?
        private var isReady = false
        private var pending: (String, ReaderContentOverride)?
        private var errors: [ReaderContentPreviewError] = []

        func schedule(sampleText: String, contentOverride: ReaderContentOverride) {
            pending = (sampleText, contentOverride)
            debounce?.cancel()
            debounce = Task { @MainActor [weak self] in
                try? await RuntimeSleep.sleep(for: .milliseconds(300))
                guard !Task.isCancelled else { return }
                self?.renderIfReady()
            }
        }

        private func renderIfReady() {
            guard isReady, let webView, let (sampleText, contentOverride) = pending else { return }
            let settings = ReadingSettings.shared
            let settingsPayload = WebViewVerticalScrollPayloadFactory.settingsPayload(
                from: settings,
                contentOverride: contentOverride
            )
            let text = ReaderPaginator.displayText(sampleText, prefersSimplifiedChinese: settings.isSimplifiedChinese)
            let chapter = WebViewVerticalScrollChapterPayload(
                chapterIndex: 0,
                title: "",
                chapterTitle: WebViewChapterTitlePayload(
                    isEnabled: false, isHTMLMode: false, html: nil, topSpacing: 0, bottomSpacing: 0
                ),
                state: .loaded,
                text: text,
                comments: [],
                contentHash: WebViewVerticalScrollPayloadFactory.stableContentHash(text),
                imageBaseURL: nil,
                imageStyle: nil
            )
            struct Input: Encodable {
                let payload: WebViewVerticalScrollChapterPayload
                let settings: WebViewVerticalScrollSettingsPayload
            }
            guard let data = try? JSONEncoder().encode(Input(payload: chapter, settings: settingsPayload)),
                  let json = String(data: data, encoding: .utf8) else { return }
            errors.removeAll()
            // 预览每次都重新定义钩子，让定义期错误也能再次上报。
            webView.evaluateJavaScript("globalThis.QiReaderExt && globalThis.QiReaderExt.reset('');", completionHandler: nil)
            webView.evaluateJavaScript(settingsPayload.scriptBundle.injectionSource, completionHandler: nil)
            webView.evaluateJavaScript("window.QiReader && window.QiReader.renderPreview(\(json)); null;") { [weak self] _, error in
                guard let self else { return }
                if let error {
                    self.errors.append(ReaderContentPreviewError(kind: "preview", ruleID: "", message: error.localizedDescription))
                }
                self.onErrors?(self.errors)
            }
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.webView === webView, let body = message.body as? [String: Any],
                  let type = body["type"] as? String else { return }
            switch type {
            case "ready":
                isReady = true
                renderIfReady()
            case "previewResult":
                if let height = body["height"] as? Double { onHeight?(CGFloat(height)) }
                let counts = (body["matchCounts"] as? [String: Any] ?? [:]).compactMapValues { ($0 as? NSNumber)?.intValue }
                onResult?(counts)
            case "extError":
                let error = ReaderContentPreviewError(
                    kind: body["kind"] as? String ?? "",
                    ruleID: body["id"] as? String ?? "",
                    message: body["message"] as? String ?? ""
                )
                if !errors.contains(error) { errors.append(error) }
                onErrors?(errors)
            default:
                break
            }
        }
    }
}
