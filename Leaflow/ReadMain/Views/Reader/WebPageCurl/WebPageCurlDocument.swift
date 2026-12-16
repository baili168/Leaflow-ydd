import UIKit
import WebKit

private extension WKWebView {
    // The WebKit completion and the caller both run on the main actor.
    @MainActor func runPageScript(_ source: String, arguments: [String: Any]) async throws -> Any? {
        let result = UncheckedLockedState<Any?>(nil)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            LFCallPageScript(self, source, arguments) { value, error in
                if let error { continuation.resume(throwing: error) }
                else {
                    result.value = value
                    continuation.resume()
                }
            }
        }
        return result.value
    }
}

nonisolated struct WebPageCurlGlassSlot: Equatable, Sendable {
    let commentIndex: Int
    let rect: CGRect
}

nonisolated struct WebPageCurlDocument: Encodable, Equatable, Sendable {
    let id = UUID()
    let payload: WebViewVerticalScrollChapterPayload
    let frame: CGRect
    var comments: [ParagraphComment] = []
    var paragraphRanges: [NSRange] = []
    var width: CGFloat { frame.width }
    var height: CGFloat { frame.height }

    enum CodingKeys: String, CodingKey {
        case payload, width, height
    }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }

    func firstParagraphEnding(after offset: Int) -> Int {
        var lower = 0
        var upper = paragraphRanges.count
        while lower < upper {
            let middle = (lower + upper) / 2
            if NSMaxRange(paragraphRanges[middle]) <= offset {
                lower = middle + 1
            } else {
                upper = middle
            }
        }
        return lower
    }

    func paragraph(containing offset: Int) -> NSRange? {
        let index = firstParagraphEnding(after: offset)
        guard paragraphRanges.indices.contains(index) else { return nil }
        let range = paragraphRanges[index]
        return NSLocationInRange(offset, range) ? range : nil
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(payload, forKey: .payload)
        try container.encode(width, forKey: .width)
        try container.encode(height, forKey: .height)
    }
}

enum WebPageCurlError: LocalizedError {
    case missingResource(String)
    case invalidLayout

    var errorDescription: String? {
        switch self {
        case .missingResource(let name): "阅读资源缺失（\(name)）"
        case .invalidLayout: "WebView 分页结果无效"
        }
    }
}

@MainActor
final class WebPageCurlWebView: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
    struct PagePresentation {
        let index: Int
        let highlight: NSRange?
        let highlightColor: String
        let highlightsTitle: Bool

        fileprivate var arguments: [String: Any] {
            ["page": index, "start": highlight?.location ?? 0, "length": highlight?.length ?? 0,
             "color": highlightColor, "title": highlightsTitle]
        }
    }

    let view: WKWebView
    var onMessage: (([String: Any]) -> Void)?
    var onContentProcessTerminated: (() -> Void)?
    private var navigation: WKNavigation?
    private var pendingNavigation: CheckedContinuation<Void, any Error>?
    private var shellLoaded = false
    private var documentID: UUID?
    private var installedSettings: WebViewVerticalScrollSettingsPayload?
    private var needsScriptReset = false
    private var contentProcessGeneration = 0

    var hasInstalledDocument: Bool { documentID != nil }

    func hasInstalled(_ document: WebPageCurlDocument, settings: WebViewVerticalScrollSettingsPayload) -> Bool {
        documentID == document.id && installedSettings == settings
    }

    init(interactive: Bool = false) {
        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(
            ChapterTitleAssetURLSchemeHandler(),
            forURLScheme: ChapterTitleAssetManager.assetScheme
        )
        configuration.setURLSchemeHandler(
            LegadoInlineImageURLSchemeHandler(),
            forURLScheme: LegadoInlineImageURLSchemeHandler.scheme
        )
        view = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        if interactive {
            configuration.userContentController.add(ReaderWebViewMessageHandler(target: self), name: "qiReaderPage")
        }
        view.navigationDelegate = self
        view.isOpaque = false
        view.backgroundColor = .clear
        view.scrollView.isOpaque = false
        view.scrollView.backgroundColor = .clear
        view.scrollView.isScrollEnabled = false
        view.scrollView.contentInsetAdjustmentBehavior = .never
        view.isUserInteractionEnabled = interactive
        view.accessibilityElementsHidden = !interactive
        view.underPageBackgroundColor = .clear
    }

    private static let shell: Result<URL, any Error> = Result { try ReaderWebShell.write(.paged) }
    private static var cachedDocumentInputs: [(id: UUID, json: [String: Any])] = []
    private static let maxCachedDocumentInputs = 4
    private static var cachedSettingsInput: (settings: WebViewVerticalScrollSettingsPayload, json: Any)?

    private static func serializedInput(
        for document: WebPageCurlDocument,
        settings: WebViewVerticalScrollSettingsPayload
    ) throws -> [String: Any] {
        let encoder = JSONEncoder()
        var input: [String: Any]
        if let index = cachedDocumentInputs.firstIndex(where: { $0.id == document.id }) {
            let hit = cachedDocumentInputs.remove(at: index)
            cachedDocumentInputs.append(hit)
            input = hit.json
        } else {
            guard let json = try JSONSerialization.jsonObject(with: encoder.encode(document)) as? [String: Any] else {
                throw WebPageCurlError.invalidLayout
            }
            cachedDocumentInputs.append((document.id, json))
            if cachedDocumentInputs.count > maxCachedDocumentInputs {
                cachedDocumentInputs.removeFirst()
            }
            input = json
        }
        if let cached = cachedSettingsInput, cached.settings == settings {
            input["settings"] = cached.json
        } else {
            let json = try JSONSerialization.jsonObject(with: encoder.encode(settings))
            cachedSettingsInput = (settings, json)
            input["settings"] = json
        }
        return input
    }

    fileprivate func invalidateShell() {
        shellLoaded = false
        documentID = nil
        installedSettings = nil
        needsScriptReset = false
    }

    isolated deinit {
        finishNavigation(CancellationError())
    }

    private var navigationGeneration: UInt64 = 0

    private func loadShell() async throws {
        guard !shellLoaded else { return }
        try Task.checkCancellation()
        let url = try Self.shell.get()
        // Cancel any superseded navigation continuation before installing a new one so continuations never leak.
        if pendingNavigation != nil {
            finishNavigation(CancellationError())
        }
        navigationGeneration &+= 1
        let generation = navigationGeneration
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                pendingNavigation = continuation
                navigation = view.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self, self.navigationGeneration == generation else { return }
                self.view.stopLoading()
                self.finishNavigation(CancellationError())
            }
        }
    }

    func install(
        _ document: WebPageCurlDocument,
        settings: WebViewVerticalScrollSettingsPayload,
        measure: Bool
    ) async throws -> Any? {
        try Task.checkCancellation()
        if !measure, hasInstalled(document, settings: settings) { return nil }
        return try await install(document, settings: settings, measure: measure, presentation: nil)
    }

    @discardableResult
    func preparePage(
        _ presentation: PagePresentation,
        in document: WebPageCurlDocument,
        settings: WebViewVerticalScrollSettingsPayload
    ) async throws -> [WebPageCurlGlassSlot] {
        try Task.checkCancellation()
        if hasInstalled(document, settings: settings) {
            return try await show(presentation, clearsSelection: true)
        } else {
            let value = try await install(document, settings: settings, measure: false, presentation: presentation)
            return Self.decodeGlassSlots(from: value)
        }
    }

    private func install(
        _ document: WebPageCurlDocument,
        settings: WebViewVerticalScrollSettingsPayload,
        measure: Bool,
        presentation: PagePresentation?
    ) async throws -> Any? {
        let generation = contentProcessGeneration
        try await loadShell()
        try checkContentProcess(generation)
        try Task.checkCancellation()

        let input = try Self.serializedInput(for: document, settings: settings)
        documentID = nil
        // The reader shell starts without hooks. Reset only after a custom bundle was applied to this shell.
        let scripts = settings.scriptBundle
        if !scripts.isEmpty || needsScriptReset {
            do {
                needsScriptReset = true
                _ = try await view.evaluateJavaScript(scripts.injectionSource)
                try checkContentProcess(generation)
                needsScriptReset = !scripts.isEmpty
            } catch {
                try checkContentProcess(generation)
                Logger.warning("[ReaderExt] \(error.localizedDescription)", module: .reader)
            }
        }
        let value = try await view.runPageScript(
            """
            const result = await QiReaderPaged.install(input, measure);
            if (presentation) {
                const { page, start, length, color, title } = presentation;
                return await QiReaderPaged.show(page, start, length, color, title);
            }
            return result;
            """,
            arguments: ["input": input, "measure": measure, "presentation": presentation?.arguments as Any? ?? NSNull()]
        )
        try checkContentProcess(generation)
        documentID = document.id
        installedSettings = settings
        try Task.checkCancellation()
        return value
    }

    @discardableResult
    func show(_ presentation: PagePresentation, clearsSelection: Bool = false) async throws -> [WebPageCurlGlassSlot] {
        let generation = contentProcessGeneration
        var arguments = presentation.arguments
        arguments["clearsSelection"] = clearsSelection
        let value = try await view.runPageScript(
            """
            if (clearsSelection) getSelection().removeAllRanges();
            return QiReaderPaged.show(page, start, length, color, title);
            """,
            arguments: arguments
        )
        try checkContentProcess(generation)
        return Self.decodeGlassSlots(from: value)
    }

    func queryVisibleGlassSlots() async throws -> [WebPageCurlGlassSlot] {
        let generation = contentProcessGeneration
        let value = try await view.runPageScript(
            "return QiReaderPaged.visibleGlassSlots();",
            arguments: [:]
        )
        try checkContentProcess(generation)
        return Self.decodeGlassSlots(from: value)
    }

    private static func decodeGlassSlots(from value: Any?) -> [WebPageCurlGlassSlot] {
        guard let list = value as? [[String: Any]] else { return [] }
        return list.compactMap { item in
            guard let index = (item["commentIndex"] as? NSNumber)?.intValue,
                  let x = (item["x"] as? NSNumber)?.doubleValue,
                  let y = (item["y"] as? NSNumber)?.doubleValue,
                  let width = (item["width"] as? NSNumber)?.doubleValue,
                  let height = (item["height"] as? NSNumber)?.doubleValue,
                  width > 0, height > 0 else {
                return nil
            }
            return WebPageCurlGlassSlot(
                commentIndex: index,
                rect: CGRect(x: x, y: y, width: width, height: height)
            )
        }
    }

    func snapshot(targetScale: CGFloat) async throws -> UIImage {
        let generation = contentProcessGeneration
        let config = WKSnapshotConfiguration()
        config.rect = view.bounds
        config.afterScreenUpdates = true
        if targetScale > 0, view.bounds.width > 0 {
            let screenScale = max(1, view.window?.screen.scale ?? view.traitCollection.displayScale)
            if targetScale < screenScale {
                config.snapshotWidth = NSNumber(value: Double(view.bounds.width * (targetScale / screenScale)))
            }
        }
        let image = try await view.takeSnapshot(configuration: config)
        try checkContentProcess(generation)
        return image
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard self.navigation === navigation else { return }
        shellLoaded = true
        finishNavigation()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        guard self.navigation === navigation else { return }
        finishNavigation(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        self.webView(webView, didFail: navigation, withError: error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        contentProcessGeneration &+= 1
        invalidateShell()
        finishNavigation(WKError(.webContentProcessTerminated))
        onContentProcessTerminated?()
    }

    private func checkContentProcess(_ generation: Int) throws {
        guard generation == contentProcessGeneration else { throw WKError(.webContentProcessTerminated) }
    }

    private func finishNavigation(_ error: (any Error)? = nil) {
        let continuation = pendingNavigation
        pendingNavigation = nil
        navigation = nil
        if let error { continuation?.resume(throwing: error) }
        else { continuation?.resume() }
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, let body = message.body as? [String: Any] else { return }
        onMessage?(body)
    }
}

@MainActor
final class WebPageCurlPaginator {
    static let shared = WebPageCurlPaginator()

    private struct Layout: Decodable {
        let text: String
        let starts: [Int]
        let paragraphLengths: [Int]
    }

    private let renderer = WebPageCurlWebView()
    private var queue: Task<Void, Never>?

    func paginate(
        content: String,
        chapterIndex: Int,
        chapterTitle: String,
        settings: ReadingSettings,
        screenBounds: CGRect?,
        imageContext: ReaderInlineImageContext?,
        comments: [ParagraphComment],
        isVolume: Bool = false
    ) async throws -> [PageData] {
        let title = ReaderPaginator.displayText(chapterTitle, prefersSimplifiedChinese: settings.isSimplifiedChinese)
        let text = ReaderPaginator.displayText(content, prefersSimplifiedChinese: settings.isSimplifiedChinese)
        let body = text.isEmpty
            ? (isVolume ? (settings.activeChapterTitleConfig.isEnabled ? "" : title) : "暂无内容")
            : text
        let hasImageDecode: Bool = {
            guard let sourceUrl = imageContext?.sourceUrl,
                  let source = SourceService.shared.getSource(byUrl: sourceUrl),
                  let script = source.ruleContent?.imageDecode?.trimmingCharacters(in: .whitespacesAndNewlines) else {
                return false
            }
            return !script.isEmpty
        }()
        let payload = WebViewVerticalScrollPayloadFactory.chapterPayload(
            chapterIndex: chapterIndex,
            title: title,
            state: .loaded(text: body, comments: comments),
            settings: settings,
            imageBaseURL: imageContext?.baseUrl,
            imageStyle: imageContext?.defaultStyle,
            sourceUrl: imageContext?.sourceUrl,
            isVolume: isVolume,
            book: imageContext?.book,
            chapter: imageContext?.chapter,
            hasImageDecode: hasImageDecode
        )
        let frame = try settings.getLayout(isFirstPage: false, screenBounds: screenBounds).contentFrame
        guard frame.width >= 1, frame.height >= 1 else { throw WebPageCurlError.invalidLayout }
        let document = WebPageCurlDocument(
            payload: payload, frame: frame, comments: comments
        )
        let style = WebViewVerticalScrollPayloadFactory.settingsPayload(
            from: settings,
            allowsNativeGlassCards: true
        )
        let preceding = queue
        let task = Task { @MainActor in
            await preceding?.value
            try Task.checkCancellation()
            renderer.view.frame = CGRect(origin: .zero, size: frame.size)
            let layout = try await measureLayout(document, settings: style)
            var measuredDocument = document
            var paragraphOffset = 0
            measuredDocument.paragraphRanges = layout.paragraphLengths.map { length in
                defer { paragraphOffset += length + 1 }
                return NSRange(location: paragraphOffset, length: length)
            }
            return try Self.pages(layout, document: measuredDocument, imageContext: imageContext, comments: comments)
        }
        queue = Task { _ = await task.result }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private func measureLayout(
        _ document: WebPageCurlDocument,
        settings: WebViewVerticalScrollSettingsPayload
    ) async throws -> Layout {
        var attempt = 1
        while true {
            do {
                let result = try await renderer.install(document, settings: settings, measure: true)
                guard let json = result as? String else { throw WebPageCurlError.invalidLayout }
                return try JSONDecoder().decode(Layout.self, from: Data(json.utf8))
            } catch let error as WKError where error.code == .javaScriptExceptionOccurred {
                // The next measurement must start in a fresh JavaScript context.
                renderer.invalidateShell()
                try Task.checkCancellation()
                let message = (error as NSError).userInfo["WKJavaScriptExceptionMessage"] as? String
                Logger.warning(
                    "[ReaderPagination] WebKit chapter=\(document.payload.chapterIndex) attempt=\(attempt): \(message ?? error.localizedDescription)",
                    module: .reader
                )
                guard attempt == 1 else { throw error }
                attempt += 1
            }
        }
    }

    private static func pages(
        _ layout: Layout,
        document: WebPageCurlDocument,
        imageContext: ReaderInlineImageContext?,
        comments: [ParagraphComment]
    ) throws -> [PageData] {
        let text = layout.text as NSString
        let ends = Array(layout.starts.dropFirst()) + [text.length]
        guard layout.starts.first == 0 else { throw WebPageCurlError.invalidLayout }
        var stableStart = 0
        let pages = try zip(layout.starts, ends).enumerated().map { index, bounds -> PageData in
            let (start, end) = bounds
            // The first column can contain the CSS title while every body character lands in later columns.
            let titlePage = index == 0 && end == 0 && document.payload.chapterTitle?.html != nil
            guard start >= 0, start <= end, end <= text.length,
                  start < end || titlePage || text.length == 0 else { throw WebPageCurlError.invalidLayout }
            let content = text.substring(with: NSRange(location: start, length: end - start))
            let stableLength = ReaderStableTextCoordinate.length(of: content)
            let continues = document.paragraph(containing: end).map { $0.location < end } == true
            defer { stableStart += stableLength }
            return PageData(
                chapterIndex: document.payload.chapterIndex,
                pageIndex: index,
                content: content,
                contentRangeInChapter: NSRange(location: stableStart, length: stableLength),
                imageSourceUrl: imageContext?.sourceUrl,
                imageBaseUrl: imageContext?.baseUrl,
                imageStyle: imageContext?.defaultStyle,
                chapterTitle: document.payload.title,
                isFirstPageOfChapter: index == 0,
                continuesParagraphOnNextPage: continues,
                chapterTotalPages: layout.starts.count,
                charCount: ReaderInlineImageSupport.plainVisibleText(from: content)
                    .filter { !$0.isWhitespace && $0 != "\u{200B}" }.count,
                webDocument: document,
                webRawStart: start
            )
        }
        return ReaderPaginator.mapCommentsToPages(pages, comments: comments, chapterIndex: document.payload.chapterIndex)
    }
}
