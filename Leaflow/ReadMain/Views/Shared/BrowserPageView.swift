import SwiftUI
import UIKit
import WebKit

struct BrowserPageView: View {
    @ObservedObject private var observedAppThemeManager = AppThemeManager.shared

    @Environment(\.dismiss) private var dismiss

    let site: BrowserSite
    let onBookmark: (String, String) -> Void
    let onClose: (() -> Void)?

    @State private var currentURLString: String
    @State private var pageTitle = ""
    @State private var canGoBack = false
    @State private var canGoForward = false
    @State private var isLoading = false
    @State private var didBookmark = false
    @State private var backCommand = 0
    @State private var forwardCommand = 0
    @State private var reloadCommand = 0
    @State private var stopCommand = 0
    @State private var readingModeCommand = 0
    @State private var isPreparingReadingMode = false
    @State private var readingModeBook: LocalBook?
    @State private var temporaryReadingModeBook: LocalBook?
    @State private var readingModeErrorMessage: String?
    @State private var showsReadingModeError = false
    @State private var isKeyboardPresented = false
    @State private var isWebInputFocused = false

    init(
        site: BrowserSite,
        onBookmark: @escaping (String, String) -> Void = { _, _ in },
        onClose: (() -> Void)? = nil
    ) {
        self.site = site
        self.onBookmark = onBookmark
        self.onClose = onClose
        _currentURLString = State(initialValue: site.normalizedURL?.absoluteString ?? site.rawURL)
    }

    private var currentPageURL: URL? {
        URL(string: currentURLString) ?? BrowserSite.normalizedURL(from: currentURLString) ?? site.normalizedURL
    }

    private var displayTitle: String {
        let trimmedTitle = pageTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmedTitle.isEmpty ? site.name : trimmedTitle
    }

    private var displayHost: String {
        let host = currentPageURL?.host?.replacingOccurrences(of: "www.", with: "")
        let trimmedHost = host?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmedHost.isEmpty ? displayTitle : trimmedHost
    }

    private var browserColorScheme: ColorScheme {
        AppThemeManager.shared.isSystemDarkMode ? .dark : .light
    }

    private var browserBackgroundColor: UIColor {
        let style: UIUserInterfaceStyle = browserColorScheme == .dark ? .dark : .light
        return UIColor.systemBackground.resolvedColor(with: UITraitCollection(userInterfaceStyle: style))
    }

    var body: some View {
        Group {
            if let url = site.normalizedURL {
                BrowserWebView(
                    url: url,
                    siteSessionHost: site.normalizedURL?.host,
                    backgroundColor: browserBackgroundColor,
                    currentURLString: $currentURLString,
                    pageTitle: $pageTitle,
                    canGoBack: $canGoBack,
                    canGoForward: $canGoForward,
                    isLoading: $isLoading,
                    backCommand: $backCommand,
                    forwardCommand: $forwardCommand,
                    reloadCommand: $reloadCommand,
                    stopCommand: $stopCommand,
                    readingModeCommand: $readingModeCommand,
                    onKeyboardPresentationChange: handleKeyboardPresentationChange,
                    onWebInputFocusChange: handleWebInputFocusChange,
                    onReadingModeExtraction: handleReadingModeExtraction
                )
                .safeAreaInset(edge: .top, spacing: 0) {
                    topChrome
                        .padding(.horizontal, 8)
                        .padding(.top, 4)
                        .padding(.bottom, isLoading ? 6 : 8)
                }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    bottomChrome
                        .padding(.horizontal, 10)
                        .padding(.top, 8)
                        .padding(.bottom, 2)
                }
            } else {
                LFContentUnavailableView("无法打开站点", systemImage: "exclamationmark.triangle")
            }
        }
        .background(Color(uiColor: browserBackgroundColor).ignoresSafeArea())
        .preferredColorScheme(browserColorScheme)
        .toolbar(.hidden, for: .tabBar)
        .toolbar(.hidden, for: .navigationBar)
        .fullScreenCover(item: $readingModeBook, onDismiss: cleanupTemporaryReadingModeBook) { book in
            LocalReaderView(book: book)
                .id(book.id)
        }
        .alert("无法进入阅读模式", isPresented: $showsReadingModeError) {
            Button("确定", role: .cancel) {}
        } message: {
            Text(readingModeErrorMessage ?? "请稍后重试")
        }
    }

    private var topChrome: some View {
        VStack(spacing: 8) {
            BrowserPageTopBar(
                displayTitle: displayTitle,
                displayHost: displayHost,
                isLoading: isLoading,
                close: closeBrowser,
                reloadOrStop: triggerReloadOrStop,
                bookmark: bookmarkCurrentPage,
                openExternally: openCurrentPageExternally
            )

            if isLoading {
                ProgressView()
                    .progressViewStyle(.linear)
                    .tint(.accentColor)
                    .padding(.horizontal, 68)
            }
        }
    }

    private var bottomChrome: some View {
        BrowserPageBottomToolbar(
            canGoBack: canGoBack,
            canGoForward: canGoForward,
            canEnterReadingMode: currentPageURL != nil && !isPreparingReadingMode,
            didBookmark: didBookmark,
            isPreparingReadingMode: isPreparingReadingMode,
            goBack: { backCommand += 1 },
            goForward: { forwardCommand += 1 },
            enterReadingMode: triggerReadingMode,
            bookmark: bookmarkCurrentPage,
            openExternally: openCurrentPageExternally
        )
    }

    private func triggerReloadOrStop() {
        if isLoading {
            stopCommand += 1
        } else {
            reloadCommand += 1
        }
    }

    private func triggerReadingMode() {
        guard currentPageURL != nil, !isPreparingReadingMode else { return }
        isPreparingReadingMode = true
        readingModeCommand += 1
    }

    private func closeBrowser() {
        onClose?()
        dismiss()
    }

    private func openCurrentPageExternally() {
        guard let url = currentPageURL else { return }
        BrowserHelper.open(url.absoluteString)
    }

    private func bookmarkCurrentPage() {
        guard let url = currentPageURL else { return }
        onBookmark(displayTitle, url.absoluteString)
        withAnimation(.spring(response: 0.22, dampingFraction: 0.9)) {
            didBookmark = true
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            withAnimation(.spring(response: 0.22, dampingFraction: 0.9)) {
                didBookmark = false
            }
        }
    }

    private func handleReadingModeExtraction(_ result: Result<BrowserReadingModePayload, BrowserReadingModeExtractionError>) {
        switch result {
        case .success(let payload):
            Task { @MainActor in
                await presentReadingMode(from: payload)
            }
        case .failure(let error):
            isPreparingReadingMode = false
            readingModeErrorMessage = error.errorDescription ?? "正文提取失败"
            showsReadingModeError = true
        }
    }

    private func handleKeyboardPresentationChange(_ isPresented: Bool) {
        guard isKeyboardPresented != isPresented else { return }
        if isPresented {
            isKeyboardPresented = true
        } else {
            withAnimation(.easeOut(duration: 0.16)) {
                isKeyboardPresented = false
            }
        }
    }

    private func handleWebInputFocusChange(_ isFocused: Bool) {
        guard isWebInputFocused != isFocused else { return }
        if isFocused {
            isWebInputFocused = true
        } else if isKeyboardPresented {
            isWebInputFocused = false
        } else {
            withAnimation(.easeOut(duration: 0.12)) {
                isWebInputFocused = false
            }
        }
    }

    @MainActor
    private func presentReadingMode(from payload: BrowserReadingModePayload) async {
        let resolvedTitle = payload.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? displayTitle
            : payload.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedChapters = normalizeReadingModeChapters(from: payload)
        let normalizedContent = normalizeReadingModeContent(payload.content, title: resolvedTitle)
        let shouldOpenLastChapter = payload.openLastChapter == true && !normalizedChapters.isEmpty

        guard !normalizedChapters.isEmpty || normalizedContent.count >= 80 else {
            isPreparingReadingMode = false
            readingModeErrorMessage = "当前页面正文太少，暂时无法进入阅读模式"
            showsReadingModeError = true
            return
        }

        cleanupTemporaryReadingModeBook()

        let author = displayHost == resolvedTitle ? nil : displayHost
        let book: LocalBook?
        if normalizedChapters.isEmpty {
            book = await LocalBookService.shared.createTemporaryBrowserReaderBook(
                title: resolvedTitle,
                author: author,
                content: normalizedContent
            )
        } else {
            book = await LocalBookService.shared.createTemporaryBrowserReaderBook(
                title: resolvedTitle,
                author: author,
                chapters: normalizedChapters.map {
                    TemporaryBrowserReaderChapter(title: $0.title, content: $0.content)
                }
            )
        }

        guard var book else {
            isPreparingReadingMode = false
            readingModeErrorMessage = "创建临时阅读内容失败"
            showsReadingModeError = true
            return
        }

        if shouldOpenLastChapter {
            let lastChapterIndex = normalizedChapters.count - 1
            LocalBookService.shared.saveReadingProgress(book: book, chapterIndex: lastChapterIndex, position: 0)
            book.lastReadChapter = lastChapterIndex
            book.lastReadPosition = 0
        }

        temporaryReadingModeBook = book
        readingModeBook = book
        isPreparingReadingMode = false
    }

    private func normalizeReadingModeContent(_ content: String, title: String) -> String {
        var lines = content
            .replacingOccurrences(of: "\u{00A0}", with: " ")
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: .newlines)
            .map {
                $0.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            .filter { !$0.isEmpty }

        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if let first = lines.first, !trimmedTitle.isEmpty,
           first == trimmedTitle || first.replacingOccurrences(of: " ", with: "") == trimmedTitle.replacingOccurrences(of: " ", with: "") {
            lines.removeFirst()
        }

        return lines.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func normalizeReadingModeChapters(from payload: BrowserReadingModePayload) -> [BrowserReadingModeChapter] {
        guard let chapters = payload.chapters else { return [] }

        return chapters.enumerated().compactMap { index, chapter in
            let rawTitle = chapter.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let title = rawTitle.isEmpty ? "第\(index + 1)章" : rawTitle
            let content = normalizeReadingModeContent(chapter.content, title: title)
            guard !content.isEmpty else { return nil }
            return BrowserReadingModeChapter(title: title, content: content)
        }
    }

    private func cleanupTemporaryReadingModeBook() {
        if let book = temporaryReadingModeBook {
            LocalBookService.shared.cleanupTemporaryBrowserReaderBook(book)
            temporaryReadingModeBook = nil
        }
    }
}

struct BrowserReadingModePayload: Decodable {
    let title: String
    let url: String?
    let content: String
    let chapters: [BrowserReadingModeChapter]?
    let openLastChapter: Bool?
}

struct BrowserReadingModeChapter: Decodable, Sendable {
    let title: String
    let content: String
}

enum BrowserReadingModeExtractionError: LocalizedError {
    case javascript(String)
    case invalidPayload
    case emptyContent

    var errorDescription: String? {
        switch self {
        case .javascript(let message):
            return "网页正文提取失败：\(message)"
        case .invalidPayload:
            return "网页正文解析失败"
        case .emptyContent:
            return "当前页面没有可提取的正文"
        }
    }
}

private struct BrowserPageTopBar: View {
    let displayTitle: String
    let displayHost: String
    let isLoading: Bool
    let close: () -> Void
    let reloadOrStop: () -> Void
    let bookmark: () -> Void
    let openExternally: () -> Void

    private var showsHost: Bool {
        !displayHost.isEmpty && displayHost != displayTitle
    }

    var body: some View {
        HStack(spacing: 12) {
            BrowserTopCircleButton(
                systemName: "xmark",
                accessibilityLabel: "关闭",
                action: close
            )

            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: showsHost ? 2 : 0) {
                    Text(displayTitle)
                        .font(.system(size: 16, weight: .semibold))
                        .appThemeText(.primary)
                        .lineLimit(1)

                    if showsHost {
                        Text(displayHost)
                            .font(.system(size: 12, weight: .medium))
                            .appThemeText(.secondary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 12)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 50)
            .padding(.horizontal, 18)
            .browserGlassCapsuleStyle()
            .shadow(color: .black.opacity(0.12), radius: 18, x: 0, y: 8)

            BrowserTopCircleButton(
                systemName: isLoading ? "xmark" : "arrow.clockwise",
                accessibilityLabel: isLoading ? "停止加载" : "重新加载",
                action: reloadOrStop
            )

            Menu {
                Button(action: bookmark) {
                    Label("添加书签", systemImage: "bookmark")
                }

                Button(action: openExternally) {
                    Label("在浏览器中打开", systemImage: "safari")
                }
            } label: {
                BrowserTopCircleButtonIcon(systemName: "ellipsis")
            }
            .accessibilityLabel("更多")
            .buttonStyle(.plain)
        }
        .shadow(color: .black.opacity(0.08), radius: 16, x: 0, y: 8)
    }
}

private struct BrowserTopCircleButton: View {
    let systemName: String
    let accessibilityLabel: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            BrowserTopCircleButtonIcon(systemName: systemName)
        }
        .accessibilityLabel(accessibilityLabel)
        .contentShape(Circle())
        .buttonStyle(.plain)
    }
}

private struct BrowserTopCircleButtonIcon: View {
    let systemName: String

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: 20, weight: .medium))
            .appThemeText(.secondary)
            .frame(width: 50, height: 50)
            .browserGlassCircleStyle()
            .shadow(color: .black.opacity(0.12), radius: 14, x: 0, y: 6)
    }
}

private struct BrowserPageBottomToolbar: View {
    let canGoBack: Bool
    let canGoForward: Bool
    let canEnterReadingMode: Bool
    let didBookmark: Bool
    let isPreparingReadingMode: Bool
    let goBack: () -> Void
    let goForward: () -> Void
    let enterReadingMode: () -> Void
    let bookmark: () -> Void
    let openExternally: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            BrowserToolbarButton(accessibilityLabel: "后退", isEnabled: canGoBack, action: goBack) {
                BrowserToolbarIcon(systemName: "chevron.backward", isEnabled: canGoBack)
            }

            BrowserToolbarButton(accessibilityLabel: "前进", isEnabled: canGoForward, action: goForward) {
                BrowserToolbarIcon(systemName: "chevron.forward", isEnabled: canGoForward)
            }

            BrowserToolbarButton(accessibilityLabel: "阅读模式", isEnabled: canEnterReadingMode, action: enterReadingMode) {
                if isPreparingReadingMode {
                    ProgressView()
                        .controlSize(.small)
                        .frame(maxWidth: .infinity)
                        .frame(height: 46)
                } else {
                    BrowserToolbarIcon(systemName: "text.book.closed", isEnabled: canEnterReadingMode)
                }
            }

            BrowserToolbarButton(accessibilityLabel: "添加书签", isEnabled: true, action: bookmark) {
                BrowserToolbarIcon(systemName: didBookmark ? "bookmark.fill" : "bookmark", isEnabled: true)
            }

            BrowserToolbarButton(accessibilityLabel: "在浏览器中打开", isEnabled: true, action: openExternally) {
                BrowserToolbarIcon(systemName: "safari", isEnabled: true)
            }
        }
        .frame(height: 54)
        .padding(.horizontal, 12)
        .browserGlassCapsuleStyle()
        .shadow(color: .black.opacity(0.16), radius: 22, x: 0, y: 10)
    }
}

private struct BrowserToolbarButton<Content: View>: View {
    let accessibilityLabel: String
    let isEnabled: Bool
    let action: () -> Void
    let content: () -> Content

    init(
        accessibilityLabel: String,
        isEnabled: Bool,
        action: @escaping () -> Void,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.accessibilityLabel = accessibilityLabel
        self.isEnabled = isEnabled
        self.action = action
        self.content = content
    }

    var body: some View {
        Button(action: action) {
            content()
                .frame(maxWidth: .infinity)
                .frame(height: 46)
                .contentShape(Rectangle())
        }
        .disabled(!isEnabled)
        .accessibilityLabel(accessibilityLabel)
        .buttonStyle(.plain)
    }
}

private struct BrowserToolbarIcon: View {
    let systemName: String
    let isEnabled: Bool

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: 19, weight: .semibold))
            .foregroundStyle(isEnabled ? Color.primary : Color.secondary.opacity(0.35))
    }
}

private extension View {
    @ViewBuilder
    func browserGlassCapsuleStyle() -> some View {
        if AppThemeManager.shared.disableGlassEffect {
            self
                .background(Color(.systemBackground).opacity(AppThemeManager.shared.transparentModeOpacity), in: Capsule())
                .overlay {
                    Capsule()
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                }
        } else if AppThemeManager.shared.enableFrostedGlass {
            self
                .background(Capsule().fill(.ultraThinMaterial).opacity(AppThemeManager.shared.frostedGlassOpacity))
                .overlay {
                    Capsule()
                        .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.5)
                }
        } else {
            self
                .lfGlassEffect(in: .capsule)
        }
    }

    @ViewBuilder
    func browserGlassCircleStyle() -> some View {
        if AppThemeManager.shared.disableGlassEffect {
            self
                .background(Color(.systemBackground).opacity(AppThemeManager.shared.transparentModeOpacity), in: Circle())
                .overlay {
                    Circle()
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                }
        } else if AppThemeManager.shared.enableFrostedGlass {
            self
                .background(Circle().fill(.ultraThinMaterial).opacity(AppThemeManager.shared.frostedGlassOpacity))
                .overlay {
                    Circle()
                        .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.5)
                }
        } else {
            self
                .lfGlassEffect(in: .rect(cornerRadius: 25))
        }
    }
}

struct BrowserWebView: UIViewControllerRepresentable {
    static let webInputFocusMessageName = "browserInputFocus"

    let url: URL
    let siteSessionHost: String?
    let backgroundColor: UIColor
    @Binding var currentURLString: String
    @Binding var pageTitle: String
    @Binding var canGoBack: Bool
    @Binding var canGoForward: Bool
    @Binding var isLoading: Bool
    @Binding var backCommand: Int
    @Binding var forwardCommand: Int
    @Binding var reloadCommand: Int
    @Binding var stopCommand: Int
    @Binding var readingModeCommand: Int
    let onKeyboardPresentationChange: (Bool) -> Void
    let onWebInputFocusChange: (Bool) -> Void
    let onReadingModeExtraction: (Result<BrowserReadingModePayload, BrowserReadingModeExtractionError>) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIViewController(context: Context) -> BrowserWebViewController {
        let controller = BrowserWebViewController(configuration: makeConfiguration(using: context.coordinator))
        applyBackground(to: controller)
        controller.onKeyboardPresentationChange = context.coordinator.handleKeyboardPresentationChange
        controller.webView.navigationDelegate = context.coordinator
        controller.webView.allowsBackForwardNavigationGestures = true
        controller.webView.scrollView.keyboardDismissMode = .interactive
        context.coordinator.load(url, in: controller.webView)
        return controller
    }

    func updateUIViewController(_ controller: BrowserWebViewController, context: Context) {
        context.coordinator.parent = self
        applyBackground(to: controller)
        controller.onKeyboardPresentationChange = context.coordinator.handleKeyboardPresentationChange
        if context.coordinator.loadedURL != url {
            context.coordinator.load(url, in: controller.webView)
        }
        context.coordinator.handleCommands(in: controller.webView)
    }

    private func makeConfiguration(using coordinator: Coordinator) -> WKWebViewConfiguration {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = WebViewDataStoreRegistry.dataStore(forSourceUrl: url.absoluteString)
        let preferences = WKWebpagePreferences()
        preferences.allowsContentJavaScript = true
        configuration.defaultWebpagePreferences = preferences
        let userContentController = WKUserContentController()
        userContentController.add(WeakScriptMessageHandler(delegate: coordinator), name: Self.webInputFocusMessageName)
        userContentController.addUserScript(WKUserScript(source: Self.webInputFocusScript, injectionTime: .atDocumentEnd, forMainFrameOnly: false))
        configuration.userContentController = userContentController
        return configuration
    }

    private func applyBackground(to controller: BrowserWebViewController) {
        controller.view.backgroundColor = backgroundColor
        controller.webView.backgroundColor = backgroundColor
        controller.webView.scrollView.backgroundColor = backgroundColor
        controller.webView.underPageBackgroundColor = backgroundColor
    }

    static func dismantleUIViewController(_ controller: BrowserWebViewController, coordinator: Coordinator) {
        coordinator.persistSiteCookies(from: controller.webView)
        controller.onKeyboardPresentationChange = nil
        controller.webView.navigationDelegate = nil
        controller.webView.configuration.userContentController.removeScriptMessageHandler(forName: Self.webInputFocusMessageName)
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var parent: BrowserWebView
        var loadedURL: URL?
        private var lastBackCommand = 0
        private var lastForwardCommand = 0
        private var lastReloadCommand = 0
        private var lastStopCommand = 0
        private var lastReadingModeCommand = 0
        private var isExtractingReadingMode = false

        init(_ parent: BrowserWebView) {
            self.parent = parent
        }

        func load(_ url: URL, in webView: WKWebView) {
            loadedURL = url
            let targetHost = parent.siteSessionHost
            Task { @MainActor [weak self, weak webView] in
                guard let self, let webView else { return }
                await CookiePersistenceService.shared.awaitPendingCookieSyncs()
                var request = URLRequest(url: url)
                if let host = targetHost, let siteURL = URL(string: "https://\(host)") {
                    let cookies = CookiePersistenceService.shared.httpCookies(for: siteURL, source: nil)
                    if !cookies.isEmpty {
                        request.setValue(cookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; "), forHTTPHeaderField: "Cookie")
                        let cookieStore = webView.configuration.websiteDataStore.httpCookieStore
                        for cookie in cookies { await cookieStore.setCookie(cookie) }
                    }
                }
                webView.load(request)
                self.updateState(from: webView)
            }
        }

        func handleCommands(in webView: WKWebView) {
            if parent.backCommand != lastBackCommand {
                lastBackCommand = parent.backCommand
                if webView.canGoBack {
                    webView.goBack()
                }
            }
            if parent.forwardCommand != lastForwardCommand {
                lastForwardCommand = parent.forwardCommand
                if webView.canGoForward {
                    webView.goForward()
                }
            }
            if parent.reloadCommand != lastReloadCommand {
                lastReloadCommand = parent.reloadCommand
                webView.reload()
            }
            if parent.stopCommand != lastStopCommand {
                lastStopCommand = parent.stopCommand
                webView.stopLoading()
                updateState(from: webView)
            }
            if parent.readingModeCommand != lastReadingModeCommand {
                lastReadingModeCommand = parent.readingModeCommand
                extractReadingModeContent(in: webView)
            }
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            updateState(from: webView)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            persistSiteCookies(from: webView)
            updateState(from: webView)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            updateState(from: webView)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            updateState(from: webView)
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let url = navigationAction.request.url else { return .allow }

            if SourceBrowserURLRouting.shouldOpenInHostApp(url) {
                await MainActor.run {
                    UIApplication.shared.open(url)
                }
                return .cancel
            }
            return .allow
        }

        func webView(_ webView: WKWebView, respondTo challenge: URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
            handleTrustAllServerTrustChallenge(challenge)
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.name == BrowserWebView.webInputFocusMessageName else { return }

            let isFocused: Bool
            if let focused = message.body as? Bool {
                isFocused = focused
            } else if let payload = message.body as? [String: Any], let focused = payload["focused"] as? Bool {
                isFocused = focused
            } else {
                return
            }

            DispatchQueue.main.async {
                self.parent.onWebInputFocusChange(isFocused)
            }
        }

        func handleKeyboardPresentationChange(_ isPresented: Bool) {
            DispatchQueue.main.async {
                self.parent.onKeyboardPresentationChange(isPresented)
            }
        }

        func persistSiteCookies(from webView: WKWebView) {
            guard let siteSessionHost = parent.siteSessionHost else { return }
            let fallbackURL = URL(string: "https://\(siteSessionHost)")
            Task { @MainActor in
                _ = await CookiePersistenceService.shared.persistWebViewCookies(
                    webView: webView,
                    pageURL: webView.url ?? fallbackURL,
                    sourceKey: fallbackURL?.absoluteString
                )
            }
        }

        private func updateState(from webView: WKWebView) {
            DispatchQueue.main.async {
                self.parent.currentURLString = webView.url?.absoluteString ?? self.parent.url.absoluteString
                self.parent.pageTitle = webView.title ?? ""
                self.parent.canGoBack = webView.canGoBack
                self.parent.canGoForward = webView.canGoForward
                self.parent.isLoading = webView.isLoading
            }
        }

        private func extractReadingModeContent(in webView: WKWebView) {
            guard !isExtractingReadingMode else { return }
            isExtractingReadingMode = true

            webView.evaluateJavaScript(Self.readingModeExtractionScript) { [weak self] result, error in
                guard let self else { return }
                defer { self.isExtractingReadingMode = false }

                if let error {
                    self.emitReadingModeExtraction(.failure(.javascript(error.localizedDescription)))
                    return
                }

                guard let jsonString = result as? String,
                      let data = jsonString.data(using: .utf8),
                      let payload = try? JSONDecoder().decode(BrowserReadingModePayload.self, from: data) else {
                    self.emitReadingModeExtraction(.failure(.invalidPayload))
                    return
                }

                if payload.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    self.emitReadingModeExtraction(.failure(.emptyContent))
                    return
                }

                self.emitReadingModeExtraction(.success(payload))
            }
        }

        private func emitReadingModeExtraction(_ result: Result<BrowserReadingModePayload, BrowserReadingModeExtractionError>) {
            Task { @MainActor in
                parent.onReadingModeExtraction(result)
            }
        }

        private static let readingModeExtractionScript = #"""
(function () {
    const selectors = [
        'article',
        'main',
        '[role="main"]',
        '#content',
        '#chaptercontent',
        '#article',
        '.article',
        '.article-content',
        '.entry-content',
        '.post-content',
        '.chapter',
        '.chapter-content',
        '.content',
        '.main-content',
        '.page-content',
        '.read-content',
        '.reader-content'
    ];

    const ignoredSelector = 'nav, header, footer, aside, form, dialog, [aria-hidden="true"]';

    const normalizeText = (text) => String(text || '')
        .replace(/\u00a0/g, ' ')
        .replace(/\r/g, '\n')
        .split('\n')
        .map((line) => line.replace(/[ \t]+/g, ' ').trim())
        .filter(Boolean)
        .join('\n\n')
        .trim();

    const buildSillyTavernPayload = () => {
        const messageNodes = Array.from(document.querySelectorAll('.mes'));
        const chapters = messageNodes.map((element, index) => {
            const contentNode = element.querySelector('.mes_text, .mes_text_inline');
            const content = normalizeText(contentNode ? (contentNode.innerText || contentNode.textContent || '') : '');
            if (!content) {
                return null;
            }

            const name = String(
                element.querySelector('.mes_block .name_text')?.textContent
                || element.getAttribute('ch_name')
                || ''
            ).trim();
            const timestamp = String(
                element.querySelector('.mes_block .timestamp')?.textContent
                || element.getAttribute('timestamp')
                || ''
            ).trim();
            const floorMatch = String(element.querySelector('.mesIDDisplay')?.textContent || '').match(/#(\d+)/);
            const floorNumber = floorMatch ? Number(floorMatch[1]) + 1 : index + 1;
            const title = name ? `第${floorNumber}楼 · ${name}` : `第${floorNumber}楼`;
            const chapterContent = timestamp ? `${timestamp}\n\n${content}` : content;
            return { title, content: chapterContent };
        }).filter(Boolean);

        if (!chapters.length) {
            return null;
        }

        const chatTitle = String(
            document.querySelector('.mes[is_user="false"] .name_text')?.textContent
            || document.querySelector('.mes .name_text')?.textContent
            || document.title
            || 'SillyTavern 聊天'
        ).trim();

        return JSON.stringify({
            title: chatTitle,
            url: location.href,
            content: chapters.map((chapter) => `${chapter.title}\n\n${chapter.content}`).join('\n\n\n'),
            chapters,
            openLastChapter: true
        });
    };

    const isSillyTavernLikeSite = (() => {
        const messageNodes = Array.from(document.querySelectorAll('.mes'));
        if (messageNodes.length === 0) {
            return false;
        }

        const contentCount = messageNodes.filter((element) => element.querySelector('.mes_text, .mes_text_inline')).length;
        const floorCount = messageNodes.filter((element) => element.querySelector('.mesIDDisplay')).length;
        const speakerCount = messageNodes.filter((element) => {
            const speaker = String(
                element.querySelector('.mes_block .name_text')?.textContent
                || element.getAttribute('ch_name')
                || ''
            ).trim();
            return speaker.length > 0;
        }).length;

        return contentCount > 0 && (floorCount > 0 || speakerCount > 0);
    })();

    if (isSillyTavernLikeSite) {
        const payload = buildSillyTavernPayload();
        if (payload) {
            return payload;
        }
    }

    const isIgnored = (element) => {
        if (!element) return true;
        if (element.matches('script, style, noscript, iframe, svg')) return true;
        return Boolean(element.closest(ignoredSelector));
    };

    const scoreElement = (element) => {
        if (!element || isIgnored(element)) return 0;
        const text = normalizeText(element.innerText || element.textContent || '');
        if (text.length < 80) return 0;
        const paragraphs = element.querySelectorAll('p, br').length;
        const headings = element.querySelectorAll('h1, h2, h3').length;
        return text.length + paragraphs * 120 + headings * 40;
    };

    let bestElement = null;
    let bestScore = 0;

    selectors.forEach((selector) => {
        document.querySelectorAll(selector).forEach((element) => {
            const currentScore = scoreElement(element);
            if (currentScore > bestScore) {
                bestScore = currentScore;
                bestElement = element;
            }
        });
    });

    if (!bestElement) {
        document.querySelectorAll('div, section').forEach((element) => {
            const currentScore = scoreElement(element);
            if (currentScore > bestScore) {
                bestScore = currentScore;
                bestElement = element;
            }
        });
    }

    const source = bestElement || document.body;
    const titleNode = source.querySelector('h1, h2') || document.querySelector('h1, h2');
    const title = (titleNode && titleNode.innerText ? titleNode.innerText : document.title || '').trim();
    const content = normalizeText(source.innerText || document.body.innerText || document.body.textContent || '');

    return JSON.stringify({
        title,
        url: location.href,
        content
    });
})();
"""#
    }

    private static let webInputFocusScript = #"""
(function () {
    if (window.__qireaderInputFocusBridgeInstalled) {
        return;
    }
    window.__qireaderInputFocusBridgeInstalled = true;

    const postFocused = (focused) => {
        try {
            window.webkit.messageHandlers.browserInputFocus.postMessage({ focused: Boolean(focused) });
        } catch (_) {}
    };

    const isEditableElement = (element) => {
        if (!element || !(element instanceof Element)) {
            return false;
        }
        if (element.closest('[contenteditable="true"]')) {
            return true;
        }
        return element.matches('input, textarea, select, [contenteditable="true"]');
    };

    let blurTimer = null;

    document.addEventListener('focusin', function (event) {
        if (!isEditableElement(event.target)) {
            return;
        }
        if (blurTimer !== null) {
            clearTimeout(blurTimer);
            blurTimer = null;
        }
        postFocused(true);
    }, true);

    document.addEventListener('focusout', function (event) {
        if (!isEditableElement(event.target)) {
            return;
        }
        if (blurTimer !== null) {
            clearTimeout(blurTimer);
        }
        blurTimer = setTimeout(function () {
            blurTimer = null;
            postFocused(isEditableElement(document.activeElement));
        }, 0);
    }, true);
})();
"""#
}

final class BrowserWebViewController: UIViewController {
    let webView: WKWebView
    var onKeyboardPresentationChange: ((Bool) -> Void)?

    private var isKeyboardPresented = false

    init(configuration: WKWebViewConfiguration) {
        self.webView = WKWebView(frame: .zero, configuration: configuration)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        observeKeyboard()
        view.addSubview(webView)
        webView.translatesAutoresizingMaskIntoConstraints = false

        NSLayoutConstraint.activate([
            webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            webView.topAnchor.constraint(equalTo: view.topAnchor),
            webView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    private func observeKeyboard() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleKeyboardWillChangeFrame(_:)),
            name: UIResponder.keyboardWillChangeFrameNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleKeyboardWillHide(_:)),
            name: UIResponder.keyboardWillHideNotification,
            object: nil
        )
    }

    @objc
    private func handleKeyboardWillChangeFrame(_ notification: Notification) {
        updateKeyboardPresentation(using: notification, forceHidden: false)
    }

    @objc
    private func handleKeyboardWillHide(_ notification: Notification) {
        updateKeyboardPresentation(using: notification, forceHidden: true)
    }

    private func updateKeyboardPresentation(using notification: Notification, forceHidden: Bool) {
        guard isViewLoaded, view.window != nil else { return }

        let endFrameInScreen = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect ?? .zero
        let endFrameInView = view.convert(endFrameInScreen, from: nil)
        let overlap = view.bounds.intersection(endFrameInView).height
        let isPresented = !forceHidden && overlap > 0

        guard isKeyboardPresented != isPresented else { return }
        isKeyboardPresented = isPresented
        onKeyboardPresentationChange?(isPresented)
    }
}
