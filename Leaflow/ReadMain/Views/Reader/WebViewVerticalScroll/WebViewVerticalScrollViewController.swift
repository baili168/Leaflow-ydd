import SwiftUI
import UIKit
import WebKit

@MainActor
protocol WebViewVerticalScrollViewModel: AnyObject {
    var settings: ReadingSettings { get }
    var currentChapterIndex: Int { get }
    var webViewScrollProgress: WebViewScrollProgress? { get }
    var webViewNavigationVersion: Int { get }
    var webViewRequestedChapterIndex: Int? { get set }
    var webViewInitialChapterIndex: Int { get }
    var webViewInitialScrollProgress: WebViewScrollProgress? { get }
    var webViewChapterCount: Int { get }
    var webViewBookDisplayName: String { get }

    func webViewSettingsPayload() -> WebViewVerticalScrollSettingsPayload
    func webViewChapterTitle(at chapterIndex: Int) -> String
    func webViewHasCachedChapter(_ chapterIndex: Int) -> Bool
    func webViewShouldShowBoundaryLoadingIndicator(for chapterIndex: Int) -> Bool
    func webViewChapterPayload(
        for chapterIndex: Int,
        forceRefresh: Bool
    ) async -> WebViewVerticalScrollChapterPayload
    func webViewPreloadAdjacentChapters(around chapterIndex: Int)
    func handleWebViewVisibleChapter(_ chapterIndex: Int)
    func handleWebViewScrollProgress(_ progress: WebViewScrollProgress)
    func showChapterLoadingIndicator(for chapterIndex: Int, message: String)
    func clearChapterLoadingIndicator(for chapterIndex: Int?)
    func webViewParagraphComment(chapterIndex: Int, commentIndex: Int) -> ParagraphComment?
    func handleWebViewParagraphCommentTap(_ comment: ParagraphComment, chapterIndex: Int)
}

extension WebViewVerticalScrollViewModel {
    func webViewChapterPayload(for chapterIndex: Int) async -> WebViewVerticalScrollChapterPayload {
        await webViewChapterPayload(for: chapterIndex, forceRefresh: false)
    }
}

struct WebViewVerticalScrollReader: UIViewControllerRepresentable {
    let vm: any WebViewVerticalScrollViewModel
    let colorVersion: Int
    let settingsVersion: Int
    let navigationVersion: Int
    let menuVisible: Bool
    let onTap: () -> Void

    func makeUIViewController(context: Context) -> WebViewVerticalScrollViewController {
        let controller = WebViewVerticalScrollViewController()
        controller.configure(viewModel: vm, onTap: onTap)
        return controller
    }

    func updateUIViewController(_ controller: WebViewVerticalScrollViewController, context: Context) {
        controller.configure(viewModel: vm, onTap: onTap)
        controller.updateFromSwiftUI(
            colorVersion: colorVersion,
            settingsVersion: settingsVersion,
            navigationVersion: navigationVersion,
            menuVisible: menuVisible
        )
    }
}

final class WebViewVerticalScrollViewController: UIViewController, WKNavigationDelegate, WKScriptMessageHandler {
    private enum RequestMode: String {
        case append
        case prepend
    }

    private struct ChapterRequest: Hashable {
        let index: Int
        let mode: RequestMode
    }

    private struct InitialEnvelope: Encodable {
        let chapters: [WebViewVerticalScrollChapterPayload]
        let currentIndex: Int
        let progress: WebViewScrollProgress?
    }

    private struct UpsertEnvelope: Encodable {
        let payload: WebViewVerticalScrollChapterPayload
        let mode: String
    }

    private struct RefreshEnvelope: Encodable {
        let chapters: [WebViewVerticalScrollChapterPayload]
    }

    private struct RequestFinishedEnvelope: Encodable {
        let index: Int
        let mode: String
    }

    private weak var viewModel: (any WebViewVerticalScrollViewModel)?
    private var onTap: (() -> Void)?
    private var webView: WKWebView?
    private var isReady = false
    private var lastAppliedColorVersion = Int.min
    private var lastAppliedSettingsVersion = Int.min
    private var lastNavigationVersion = Int.min
    private var knownChapterIndices = Set<Int>()
    private var activeChapterRequests: [ChapterRequest: Bool] = [:]
    private var refreshChaptersTask: Task<Void, Never>?
    private var backgroundImageView: UIImageView?
    private var widgetLabels: [UUID: UILabel] = [:]
    private var widgetImageViews: [UUID: UIImageView] = [:]
    private var lastWidgetIds: Set<UUID>?
    private var dynamicRefreshTimer: Timer?
    private let encoder = JSONEncoder()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        installWebView()
        updateBackgroundAppearance()
        setupFloatingWidgets()
        startDynamicRefreshTimer()
        loadReaderShell()
        NotificationCenter.default.addObserver(
            self, selector: #selector(sceneDidActivate(_:)), name: UIScene.didActivateNotification, object: nil
        )
    }

    isolated deinit {
        dynamicRefreshTimer?.invalidate()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        viewModel?.settings.updateWidgetLayoutMetrics(from: view)
        backgroundImageView?.frame = view.bounds
        updateScrollAreaFrame()
        updateFloatingWidgetContent()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        recoverWebContentIfNeeded()
        if viewModel?.settings.updateWidgetLayoutMetrics(from: view) == true {
            updateFloatingWidgetContent()
        }
    }

    func configure(viewModel: any WebViewVerticalScrollViewModel, onTap: @escaping () -> Void) {
        self.viewModel = viewModel
        self.onTap = onTap
    }

    func updateFromSwiftUI(
        colorVersion: Int,
        settingsVersion: Int,
        navigationVersion: Int,
        menuVisible: Bool
    ) {
        setupFloatingWidgets()
        updateBackgroundAppearance()
        updateScrollAreaFrame()
        updateFloatingWidgetContent()

        let appearanceChanged = colorVersion != lastAppliedColorVersion || settingsVersion != lastAppliedSettingsVersion
        lastAppliedColorVersion = colorVersion
        lastAppliedSettingsVersion = settingsVersion
        guard isReady else { return }

        if appearanceChanged {
            applySettings()
            refreshKnownChapters()
        }

        if navigationVersion != lastNavigationVersion {
            installInitialWindow()
        }
    }

    private func installWebView() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        configuration.setURLSchemeHandler(
            ChapterTitleAssetURLSchemeHandler(),
            forURLScheme: ChapterTitleAssetManager.assetScheme
        )
        configuration.setURLSchemeHandler(
            LegadoInlineImageURLSchemeHandler(),
            forURLScheme: LegadoInlineImageURLSchemeHandler.scheme
        )
        configuration.userContentController.add(ReaderWebViewMessageHandler(target: self), name: "qiReader")

        let preferences = WKWebpagePreferences()
        preferences.allowsContentJavaScript = true
        configuration.defaultWebpagePreferences = preferences

        let webView = WKWebView(frame: view.bounds, configuration: configuration)
        self.webView = webView
        webView.navigationDelegate = self
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.scrollView.showsHorizontalScrollIndicator = false
        webView.scrollView.showsVerticalScrollIndicator = true
        webView.allowsBackForwardNavigationGestures = false
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        if let backgroundImageView {
            view.insertSubview(webView, aboveSubview: backgroundImageView)
        } else {
            view.insertSubview(webView, at: 0)
        }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard self.webView === webView else { return }
        Logger.warning("[WebViewVertical] WebKit content process terminated", module: .reader)
        isReady = false
        self.webView = nil
        webView.removeFromSuperview()
        knownChapterIndices.removeAll()
        for (request, showsIndicator) in activeChapterRequests where showsIndicator {
            viewModel?.clearChapterLoadingIndicator(for: request.index)
        }
        activeChapterRequests.removeAll()
        recoverWebContentIfNeeded()
    }

    @objc private func sceneDidActivate(_ notification: Notification) {
        guard let scene = notification.object as? UIWindowScene, scene === viewIfLoaded?.window?.windowScene else { return }
        recoverWebContentIfNeeded()
    }

    private func recoverWebContentIfNeeded() {
        guard webView == nil, viewIfLoaded?.window?.windowScene?.activationState == .foregroundActive else { return }
        installWebView()
        updateScrollAreaFrame()
        loadReaderShell()
    }

    private func updateBackgroundAppearance() {
        guard let settings = viewModel?.settings else {
            view.backgroundColor = .clear
            backgroundImageView?.isHidden = true
            return
        }

        view.backgroundColor = UIColor(settings.backgroundColor)
        guard let image = settings.backgroundUIImage else {
            backgroundImageView?.isHidden = true
            return
        }

        let imageView: UIImageView
        if let existing = backgroundImageView {
            imageView = existing
            imageView.image = image
        } else {
            imageView = UIImageView(image: image)
            imageView.contentMode = .scaleAspectFill
            imageView.clipsToBounds = true
            imageView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            view.insertSubview(imageView, at: 0)
            backgroundImageView = imageView
        }
        imageView.frame = view.bounds
        imageView.isHidden = false
    }

    private func loadReaderShell() {
        guard let webView else { return }
        if let shellURL = writeReaderShellToDocuments(),
           let documentsURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first {
            webView.loadFileURL(shellURL, allowingReadAccessTo: documentsURL)
            return
        }

        if let htmlURL = readerResourceURL(name: "reader", extension: "html") {
            webView.loadFileURL(htmlURL, allowingReadAccessTo: htmlURL.deletingLastPathComponent())
            return
        }

        let fallback = """
        <!doctype html><html><head><meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover"></head><body style="margin:0;background:transparent"><main id="reader-root"></main><script>window.webkit.messageHandlers.qiReader.postMessage({type:'ready'});</script></body></html>
        """
        webView.loadHTMLString(fallback, baseURL: nil)
        Logger.warning("[WebViewVertical] reader.html missing, loaded fallback shell", module: .reader)
    }

    private func writeReaderShellToDocuments() -> URL? {
        do {
            return try ReaderWebShell.write(.scroll)
        } catch {
            Logger.warning("[WebViewVertical] write reader shell failed: \(error)", module: .reader)
            return nil
        }
    }

    private func readerResourceURL(name: String, extension ext: String) -> URL? {
        let subdirectory = "ReadMain/Views/Reader/WebViewVerticalScroll/ReaderWebViewResources"
        return Bundle.main.url(forResource: name, withExtension: ext, subdirectory: subdirectory)
            ?? Bundle.main.url(forResource: name, withExtension: ext)
    }

    private func applySettings() {
        guard let viewModel else { return }
        let payload = viewModel.webViewSettingsPayload()
        // 用户钩子必须先于设置与章节渲染注入；evaluateJavaScript 按调用顺序执行。
        webView?.evaluateJavaScript(payload.scriptBundle.injectionSource) { _, error in
            if let error {
                Logger.warning("[WebViewVertical] inject content scripts failed: \(error)", module: .reader)
            }
        }
        evaluate(function: "applySettings", value: payload)
    }

    private func installInitialWindow() {
        guard isReady, let webView, let viewModel else { return }
        let targetNavigationVersion = viewModel.webViewNavigationVersion
        lastNavigationVersion = targetNavigationVersion
        Task { @MainActor [weak self, weak webView] in
            guard let self, let webView, self.webView === webView, let viewModel = self.viewModel else { return }
            let center = viewModel.webViewRequestedChapterIndex ?? viewModel.webViewInitialChapterIndex
            let indices = self.initialWindowIndices(center: center, viewModel: viewModel)
            var payloads: [WebViewVerticalScrollChapterPayload] = []
            payloads.reserveCapacity(indices.count)
            for index in indices {
                guard self.webView === webView, viewModel.webViewNavigationVersion == targetNavigationVersion else { return }
                payloads.append(await viewModel.webViewChapterPayload(for: index))
            }
            guard !Task.isCancelled,
                  self.webView === webView,
                  viewModel.webViewNavigationVersion == targetNavigationVersion else {
                return
            }
            self.knownChapterIndices = Set(payloads.map(\.chapterIndex))
            let centerContentHash = payloads.first(where: { $0.chapterIndex == center })?.contentHash ?? ""
            let progress = self.initialProgress(center: center, contentHash: centerContentHash, viewModel: viewModel)
            self.evaluate(
                function: "setInitial",
                value: InitialEnvelope(chapters: payloads, currentIndex: center, progress: progress)
            )
            viewModel.webViewRequestedChapterIndex = nil
        }
    }

    private func initialProgress(
        center: Int,
        contentHash: String,
        viewModel: any WebViewVerticalScrollViewModel
    ) -> WebViewScrollProgress {
        if let progress = viewModel.webViewScrollProgress, progress.chapterIndex == center {
            return progress
        }
        if let progress = viewModel.webViewInitialScrollProgress, progress.chapterIndex == center {
            return progress
        }
        return WebViewScrollProgress(
            chapterIndex: center,
            paragraphIndex: 0,
            utf16Offset: 0,
            textProgress: 0,
            scrollRatio: 0,
            contentHash: contentHash
        )
    }

    private func initialWindowIndices(center: Int, viewModel: any WebViewVerticalScrollViewModel) -> [Int] {
        guard viewModel.webViewChapterCount > 0 else { return [] }
        var indices = Set<Int>()
        for offset in -1...1 {
            let index = center + offset
            if index >= 0, index < viewModel.webViewChapterCount {
                indices.insert(index)
            }
        }
        for offset in [-2, 2] {
            let index = center + offset
            if index >= 0,
               index < viewModel.webViewChapterCount,
               viewModel.webViewHasCachedChapter(index) {
                indices.insert(index)
            }
        }
        return indices.sorted()
    }

    private func requestChapter(index: Int, mode: RequestMode) {
        guard let webView, let viewModel, index >= 0, index < viewModel.webViewChapterCount else { return }
        let request = ChapterRequest(index: index, mode: mode)
        guard activeChapterRequests[request] == nil else { return }
        activeChapterRequests[request] = false

        let startNavVersion = viewModel.webViewNavigationVersion
        Task { @MainActor [weak self, weak webView] in
            guard let self, let webView, self.webView === webView, let viewModel = self.viewModel else { return }
            let shouldShowIndicator = viewModel.webViewShouldShowBoundaryLoadingIndicator(for: index)
            self.activeChapterRequests[request] = shouldShowIndicator
            if shouldShowIndicator {
                let title = viewModel.webViewChapterTitle(at: index)
                viewModel.showChapterLoadingIndicator(for: index, message: "正在加载 『\(title)』…")
            } else {
                viewModel.clearChapterLoadingIndicator(for: index)
            }
            defer {
                if self.webView === webView {
                    self.activeChapterRequests.removeValue(forKey: request)
                    if shouldShowIndicator {
                        viewModel.clearChapterLoadingIndicator(for: index)
                    }
                    if viewModel.webViewNavigationVersion == startNavVersion {
                        self.evaluate(
                            function: "markChapterRequestFinished",
                            value: RequestFinishedEnvelope(index: index, mode: mode.rawValue)
                        )
                    }
                }
            }

            let payload = await viewModel.webViewChapterPayload(for: index)
            guard !Task.isCancelled,
                  self.webView === webView,
                  viewModel.webViewNavigationVersion == startNavVersion else { return }
            self.knownChapterIndices.insert(index)
            self.evaluate(function: "upsertChapter", value: UpsertEnvelope(payload: payload, mode: mode.rawValue))
        }
    }

    private func refreshKnownChapters() {
        guard let webView, let viewModel, !knownChapterIndices.isEmpty else { return }
        let chapterCount = viewModel.webViewChapterCount
        let indices = knownChapterIndices.sorted().filter { $0 >= 0 && $0 < chapterCount }
        let startNavVersion = viewModel.webViewNavigationVersion
        refreshChaptersTask?.cancel()
        refreshChaptersTask = Task { @MainActor [weak self, weak webView] in
            guard let self, let webView, self.webView === webView, let viewModel = self.viewModel else { return }
            var payloads: [WebViewVerticalScrollChapterPayload] = []
            payloads.reserveCapacity(indices.count)
            for index in indices {
                guard !Task.isCancelled,
                      self.webView === webView,
                      viewModel.webViewNavigationVersion == startNavVersion else { return }
                payloads.append(await viewModel.webViewChapterPayload(for: index))
            }
            guard !Task.isCancelled,
                  self.webView === webView,
                  viewModel.webViewNavigationVersion == startNavVersion else { return }
            self.evaluate(function: "refreshChapters", value: RefreshEnvelope(chapters: payloads))
        }
    }

    private func evaluate<T: Encodable>(function: String, value: T) {
        guard let webView, let json = jsonString(value) else { return }
        webView.evaluateJavaScript("window.QiReader && window.QiReader.\(function)(\(json));") { _, error in
            if let error {
                Logger.warning("[WebViewVertical] JS \(function) failed: \(error)", module: .reader)
            }
        }
    }

    private func jsonString<T: Encodable>(_ value: T) -> String? {
        do {
            let data = try encoder.encode(value)
            return String(data: data, encoding: .utf8)
        } catch {
            Logger.warning("[WebViewVertical] encode failed: \(error)", module: .reader)
            return nil
        }
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let webView, message.webView === webView, message.frameInfo.isMainFrame,
              message.name == "qiReader",
              let body = message.body as? [String: Any],
              let type = body["type"] as? String, isReady || type == "ready" else {
            return
        }

        switch type {
        case "ready":
            guard !isReady else { return }
            isReady = true
            applySettings()
            setupFloatingWidgets()
            updateScrollAreaFrame()
            updateFloatingWidgetContent()
            installInitialWindow()

        case "requestChapter":
            guard let index = body["chapterIndex"] as? Int,
                  let modeRaw = body["mode"] as? String,
                  let mode = RequestMode(rawValue: modeRaw) else { return }
            requestChapter(index: index, mode: mode)

        case "visibleChapter":
            guard let index = body["chapterIndex"] as? Int else { return }
            logVisibleChapterMessage(index)
            viewModel?.handleWebViewVisibleChapter(index)
            updateFloatingWidgetContent()

        case "progress":
            handleProgressMessage(body)
            updateFloatingWidgetContent()

        case "debugLog":
            handleDebugLog(body)

        case "extError":
            Logger.warning("[ReaderExt] \(body["kind"] ?? "")/\(body["id"] ?? ""): \(body["message"] ?? "")", module: .reader)

        case "commentTap":
            handleCommentTap(body)


        case "tap":
            onTap?()

        default:
            break
        }
    }

    private func handleProgressMessage(_ body: [String: Any]) {
        guard let chapterIndex = body["chapterIndex"] as? Int else { return }
        let progress = WebViewScrollProgress(
            chapterIndex: chapterIndex,
            paragraphIndex: body["paragraphIndex"] as? Int ?? 0,
            utf16Offset: body["utf16Offset"] as? Int ?? 0,
            textProgress: body["textProgress"] as? Double ?? 0,
            scrollRatio: body["scrollRatio"] as? Double ?? 0,
            contentHash: body["contentHash"] as? String ?? ""
        )
        logProgressMessage(progress)
        viewModel?.handleWebViewScrollProgress(progress)
    }

    private func logVisibleChapterMessage(_ chapterIndex: Int) {
        guard let viewModel else { return }
        let saved = viewModel.webViewScrollProgress
        Logger.warning(
            "[WebViewVerticalTrace] native.visible received=\(chapterIndex) vmCurrent=\(viewModel.currentChapterIndex) savedProgress=\(formatProgress(saved))",
            module: .reader
        )
    }

    private func logProgressMessage(_ progress: WebViewScrollProgress) {
        let saved = viewModel?.webViewScrollProgress
        Logger.warning(
            "[WebViewVerticalTrace] native.progress received=\(formatProgress(progress)) previousSaved=\(formatProgress(saved))",
            module: .reader
        )
    }

    private func handleDebugLog(_ body: [String: Any]) {
        let event = body["event"] as? String ?? "unknown"
        let details = body
            .filter { key, _ in key != "type" && key != "event" }
            .sorted { $0.key < $1.key }
            .map { key, value in "\(key)=\(formatDebugValue(value))" }
            .joined(separator: " ")
        Logger.warning("[WebViewVerticalTrace] js.\(event) \(details)", module: .reader)
    }

    private func formatProgress(_ progress: WebViewScrollProgress?) -> String {
        guard let progress else { return "nil" }
        return "ch\(progress.chapterIndex) para\(progress.paragraphIndex) text=\(formatDouble(progress.textProgress)) scroll=\(formatDouble(progress.scrollRatio)) hash=\(progress.contentHash)"
    }

    private func formatDouble(_ value: Double) -> String {
        String(format: "%.4f", value)
    }

    private func formatDebugValue(_ value: Any) -> String {
        if let value = value as? Double {
            return formatDouble(value)
        }
        if let value = value as? NSNumber {
            return value.stringValue
        }
        if value is NSNull {
            return "nil"
        }
        return String(describing: value)
    }

    private func handleCommentTap(_ body: [String: Any]) {
        guard let viewModel,
              let chapterIndex = body["chapterIndex"] as? Int,
              let commentIndex = body["commentIndex"] as? Int,
              let comment = viewModel.webViewParagraphComment(
                chapterIndex: chapterIndex,
                commentIndex: commentIndex
              ) else {
            return
        }
        viewModel.handleWebViewParagraphCommentTap(comment, chapterIndex: chapterIndex)
    }


    // MARK: - Floating Widgets

    private func setupFloatingWidgets() {
        guard let settings = viewModel?.settings else {
            setFloatingWidgetsHidden(true)
            return
        }

        let widgets = settings.layoutWidgets
        let targetIds = Set(widgets.map(\.id))
        if lastWidgetIds == targetIds { return }
        lastWidgetIds = targetIds

        let currentIds = Set(widgetLabels.keys)
        for id in currentIds.subtracting(targetIds) {
            widgetLabels[id]?.removeFromSuperview()
            widgetLabels.removeValue(forKey: id)
            widgetImageViews[id]?.removeFromSuperview()
            widgetImageViews.removeValue(forKey: id)
        }

        for widget in widgets where widgetLabels[widget.id] == nil {
            let label = UILabel()
            label.numberOfLines = 1
            label.lineBreakMode = .byTruncatingTail
            view.addSubview(label)
            widgetLabels[widget.id] = label

            let imageView = UIImageView()
            imageView.contentMode = .scaleAspectFit
            imageView.isHidden = true
            view.addSubview(imageView)
            widgetImageViews[widget.id] = imageView
        }
    }

    private func startDynamicRefreshTimer() {
        dynamicRefreshTimer?.invalidate()
        dynamicRefreshTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.updateFloatingWidgetContent()
            }
        }
    }

    private func buildDisplayContext() -> ReaderDisplayContext? {
        guard let viewModel else { return nil }
        let chapterIndex = min(max(0, viewModel.currentChapterIndex), max(viewModel.webViewChapterCount - 1, 0))
        let title = viewModel.webViewChapterTitle(at: chapterIndex)
        let progress = viewModel.webViewScrollProgress?.textProgress
            ?? 0
        let clampedProgress = min(max(progress, 0), 1)
        let pseudoPage = Int((clampedProgress * 99).rounded())

        var context = ReaderDisplayContext(
            bookName: viewModel.webViewBookDisplayName,
            chapterTitle: title,
            currentChapterIndex: chapterIndex,
            totalChapters: viewModel.webViewChapterCount,
            currentPageInChapter: pseudoPage,
            totalPagesInChapter: 100,
            isFirstPageOfChapter: clampedProgress <= 0.01
        )
        context.readingDurationMinutes = ReadingDurationTracker.shared.currentSessionMinutes
        context.estimatedRemainingMinutes = nil
        context.chapterTitleShortMaxLength = 10
        return context
    }

    private func updateFloatingWidgetContent() {
        guard let settings = viewModel?.settings else {
            setFloatingWidgetsHidden(true)
            return
        }

        let shouldHide = settings.verticalScrollFullScreen || ReaderWidgetEditMode.isActive
        guard !shouldHide, let context = buildDisplayContext() else {
            setFloatingWidgetsHidden(true)
            return
        }

        setupFloatingWidgets()
        setFloatingWidgetsHidden(false)

        let pageWidth = view.bounds.width
        let pageHeight = view.bounds.height
        guard pageWidth > 0, pageHeight > 0 else { return }

        let textColor = settings.textUIColor
        let visibleWidgets = settings.layoutWidgets.filter {
            $0.pageScope.shouldShow(isFirstPage: context.isFirstPageOfChapter)
        }

        for widget in settings.layoutWidgets {
            guard let label = widgetLabels[widget.id],
                  let imageView = widgetImageViews[widget.id] else {
                continue
            }

            guard widget.pageScope.shouldShow(isFirstPage: context.isFirstPageOfChapter) else {
                label.isHidden = true
                imageView.isHidden = true
                continue
            }

            var widgetContext = context
            if widget.item == .customText {
                widgetContext.customDisplayText = widget.customText ?? ""
            }
            if widget.item == .customDateFormat {
                widgetContext.customDateFormatString = widget.customDateFormat ?? "yyyy/MM/dd HH:mm"
            }

            let color = widget.customColorHex.map {
                UIColor(Color(hex: $0)).withAlphaComponent(widget.opacity)
            } ?? textColor.withAlphaComponent(widget.opacity)

            label.font = settings.widgetFont(size: widget.fontSize)
            label.textColor = color

            configureWidgetView(
                label: label,
                imageView: imageView,
                widget: widget,
                context: widgetContext,
                content: widget.item.getContent(context: widgetContext),
                tintColor: color
            )
        }

        for widget in visibleWidgets {
            guard let label = widgetLabels[widget.id],
                  let imageView = widgetImageViews[widget.id] else {
                continue
            }
            applyWidgetLayout(
                label: label,
                imageView: imageView,
                widget: widget,
                pageWidth: pageWidth,
                pageHeight: pageHeight
            )
        }
    }

    private func setFloatingWidgetsHidden(_ hidden: Bool) {
        widgetLabels.values.forEach { $0.isHidden = hidden }
        widgetImageViews.values.forEach { $0.isHidden = hidden }
    }

    @discardableResult
    private func updateScrollAreaFrame() -> Bool {
        guard let webView, let settings = viewModel?.settings else { return false }

        let targetFrame: CGRect
        if settings.verticalScrollFullScreen {
            targetFrame = view.bounds
        } else {
            let gapBase = max(settings.leftPageMargin, settings.rightPageMargin)
            let safeTop = view.safeAreaInsets.top
            let safeBottom = view.safeAreaInsets.bottom
            let widgetHeight: CGFloat = 20
            let gap = max(gapBase * 0.3, 4)
            let topBase = max(safeTop, view.bounds.height * 0.1)
            let bottomBase = max(safeBottom, view.bounds.height * 0.1)
            let topAdjustment = settings.topInsetExtra / 100.0 * topBase
            let bottomAdjustment = settings.bottomInsetExtra / 100.0 * bottomBase
            let topOffset = safeTop + gap + widgetHeight + 4 + topAdjustment
            let bottomOffset = safeBottom + gap + widgetHeight + 4 + bottomAdjustment
            targetFrame = CGRect(
                x: 0,
                y: topOffset,
                width: view.bounds.width,
                height: max(view.bounds.height - topOffset - bottomOffset, 0)
            )
        }

        guard webView.frame != targetFrame else { return false }
        webView.frame = targetFrame
        return true
    }

    private func applyWidgetLayout(
        label: UILabel,
        imageView: UIImageView,
        widget: LayoutWidget,
        pageWidth: CGFloat,
        pageHeight: CGFloat
    ) {
        let x = widget.xPercent * pageWidth
        let y = widget.yPercent * pageHeight
        let displayView: UIView = imageView.isHidden ? label : imageView
        let preferredSize = preferredWidgetSize(label: label, imageView: imageView, widget: widget)
        let preferredWidth = min(preferredSize.width, pageWidth)
        let preferredHeight = preferredSize.height
        let originX: CGFloat

        switch widget.textAlignment {
        case .left:
            label.textAlignment = .left
            originX = min(max(0, x), max(0, pageWidth - preferredWidth))
        case .right:
            label.textAlignment = .right
            originX = max(0, min(x - preferredWidth, pageWidth - preferredWidth))
        case .center:
            label.textAlignment = .center
            originX = min(max(0, x - preferredWidth / 2), max(0, pageWidth - preferredWidth))
        }

        displayView.frame = CGRect(
            x: originX,
            y: y - preferredHeight / 2,
            width: preferredWidth,
            height: preferredHeight
        )
    }

    private func preferredWidgetSize(
        label: UILabel,
        imageView: UIImageView,
        widget: LayoutWidget
    ) -> CGSize {
        if !imageView.isHidden, let image = imageView.image { return image.size }
        if widget.item == .batteryIcon || widget.item == .batteryIconWithNumber {
            return CGSize(width: ceil(widget.fontSize * 1.55 + 6), height: ceil(widget.fontSize + 3))
        }
        let size = label.sizeThatFits(
            CGSize(width: .greatestFiniteMagnitude, height: ceil(label.font.lineHeight))
        )
        return CGSize(
            width: ceil(max(size.width, label.intrinsicContentSize.width)),
            height: ceil(label.font.lineHeight)
        )
    }

    private func configureWidgetView(
        label: UILabel,
        imageView: UIImageView,
        widget: LayoutWidget,
        context: ReaderDisplayContext,
        content: String,
        tintColor: UIColor
    ) {
        if let symbolName = widget.item.symbolName(context: context),
           let image = makeWidgetSymbolImage(
            symbolName: symbolName,
            variableValue: widget.item.symbolVariableValue(context: context),
            widget: widget,
            tintColor: tintColor
           ) {
            imageView.image = image
            imageView.isHidden = false
            label.attributedText = nil
            label.text = nil
            label.isHidden = true
            return
        }

        imageView.image = nil
        imageView.isHidden = true
        label.attributedText = nil
        label.text = content
        label.isHidden = false
    }

    private func makeWidgetSymbolImage(
        symbolName: String,
        variableValue: Double?,
        widget: LayoutWidget,
        tintColor: UIColor
    ) -> UIImage? {
        let config = UIImage.SymbolConfiguration(pointSize: widget.fontSize + 3, weight: .medium)

        if symbolName.hasPrefix("custom.battery.number.") {
            let parts = symbolName.split(separator: ".")
            let text = parts.count > 3 ? String(parts[3]) : "--"
            guard let baseImage = UIImage(systemName: "battery.0", withConfiguration: config)?
                .withTintColor(tintColor, renderingMode: .alwaysOriginal) else {
                return nil
            }

            let format = UIGraphicsImageRendererFormat()
            format.scale = baseImage.scale
            let renderer = UIGraphicsImageRenderer(size: baseImage.size, format: format)
            let resultImage = renderer.image { _ in
                baseImage.draw(at: .zero)
                let font = UIFont.systemFont(ofSize: widget.fontSize * 0.65, weight: .bold)
                let paragraphStyle = NSMutableParagraphStyle()
                paragraphStyle.alignment = .center
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: font,
                    .foregroundColor: tintColor,
                    .paragraphStyle: paragraphStyle
                ]
                let textSize = text.size(withAttributes: attrs)
                let rect = CGRect(
                    x: (baseImage.size.width - textSize.width) / 2.0 - (baseImage.size.width * 0.05),
                    y: (baseImage.size.height - textSize.height) / 2.0,
                    width: textSize.width,
                    height: textSize.height
                )
                text.draw(in: rect, withAttributes: attrs)
            }
            return resultImage.withAlignmentRectInsets(baseImage.alignmentRectInsets)
                .withBaselineOffset(fromBottom: baseImage.baselineOffsetFromBottom ?? 0)
                .withRenderingMode(.alwaysOriginal)
        }

        let image: UIImage?
        if #available(iOS 16.0, *), let variableValue {
            image = UIImage(systemName: symbolName, variableValue: variableValue, configuration: config)
        } else {
            image = UIImage(systemName: symbolName, withConfiguration: config)
        }
        return image?.withTintColor(tintColor, renderingMode: .alwaysOriginal)
    }
}

final class ReaderWebViewMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: (any WKScriptMessageHandler)?

    init(target: any WKScriptMessageHandler) {
        self.target = target
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(userContentController, didReceive: message)
    }
}
