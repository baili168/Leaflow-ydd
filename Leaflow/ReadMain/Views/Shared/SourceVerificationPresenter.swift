import SwiftUI
import UIKit
import WebKit
import LegadoCoreEngine

/// 全局书源验证弹窗宿主（对齐 Legado `WebViewActivity` + `VerificationCodeDialog`）
///
/// 通过查找当前活跃 `UIWindowScene` 的最顶层 `UIViewController` 进行原生模态呈现，
/// 避免 SwiftUI 根视图 `.sheet` 被已弹出的 `BookDetailView` / `SourceFullTestView` 等页面静默吞掉。
@MainActor
final class GlobalSourceVerificationPresenter: NSObject, SourceVerificationUIPresenter, UIAdaptivePresentationControllerDelegate {
    static let shared = GlobalSourceVerificationPresenter()

    var isEnabled = false
    private weak var activeHostedController: UIViewController?
    private var activeRequestId: UUID?
    private var activeDismissHandler: (() -> Void)?

    private override init() {
        super.init()
    }

    var isAvailable: Bool {
        isEnabled && Self.topmostPresentingViewController() != nil
    }

    /// 获取当前最顶层可承载模态弹窗的 `UIViewController`
    static func topmostPresentingViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
        let activeScene = scenes.first(where: { $0.activationState == .foregroundActive })
            ?? scenes.first(where: { $0.activationState == .foregroundInactive })
            ?? scenes.first
        guard let window = activeScene?.windows.first(where: { $0.isKeyWindow && $0.windowLevel >= .normal })
            ?? activeScene?.windows.first(where: { !$0.isHidden && $0.windowLevel >= .normal && $0.alpha > 0.05 }) else {
            return nil
        }
        var current = window.rootViewController
        while let presented = current?.presentedViewController, !presented.isBeingDismissed {
            current = presented
        }
        return current
    }

    func presentBrowser(_ request: JSBrowserRequest) -> Bool {
        guard isEnabled,
              let presenter = Self.topmostPresentingViewController(),
              request.tryClaimGlobally() else {
            return false
        }

        let dismissAction: () -> Void = { [weak self] in
            self?.dismissActiveController()
        }
        let fallbackComplete: () -> Void = {
            Task { @MainActor in
                await request.flushCookiesAndComplete()
            }
        }

        let rootView = GlobalVerificationBrowserSheet(
            request: request,
            onDismiss: dismissAction
        )
        let hostingController = UIHostingController(rootView: rootView)
        hostingController.modalPresentationStyle = .pageSheet
        hostingController.presentationController?.delegate = self

        activeHostedController = hostingController
        activeRequestId = request.id
        activeDismissHandler = fallbackComplete
        presenter.present(hostingController, animated: true)
        return true
    }

    func presentVerificationCode(_ request: SourceVerificationCodeRequest) -> Bool {
        guard isEnabled,
              let presenter = Self.topmostPresentingViewController() else {
            return false
        }

        let dismissAction: () -> Void = { [weak self] in
            self?.dismissActiveController()
        }
        let fallbackComplete: () -> Void = {
            request.complete(code: "")
        }

        let rootView = VerificationCodeDialogView(
            request: request,
            onDismiss: dismissAction
        )
        let hostingController = UIHostingController(rootView: rootView)
        hostingController.modalPresentationStyle = .pageSheet
        if let sheet = hostingController.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
        }
        hostingController.presentationController?.delegate = self

        activeHostedController = hostingController
        activeRequestId = request.id
        activeDismissHandler = fallbackComplete
        presenter.present(hostingController, animated: true)
        return true
    }

    func dismissRequest(id: UUID) {
        guard activeRequestId == id else { return }
        dismissActiveController()
    }

    private func dismissActiveController() {
        let controller = activeHostedController
        activeHostedController = nil
        activeRequestId = nil
        activeDismissHandler = nil
        if let controller, controller.presentingViewController != nil, !controller.isBeingDismissed {
            controller.dismiss(animated: true)
        }
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        let fallback = activeDismissHandler
        activeHostedController = nil
        activeRequestId = nil
        activeDismissHandler = nil
        fallback?()
    }
}

// MARK: - 全局验证浏览器弹窗（对齐 Legado WebViewActivity + WebViewModel）

private struct GlobalVerificationBrowserSheet: View {
    let request: JSBrowserRequest
    let onDismiss: () -> Void

    @State private var webViewRef: WKWebView?
    @State private var pageTitle: String = ""
    @State private var isCloudflareChallenge = false
    @State private var sawCloudflareChallenge = false
    @State private var isFinishing = false
    @State private var didComplete = false
    @State private var preloadedPostHTML: String?
    @State private var isPreparingPostRequest: Bool

    init(request: JSBrowserRequest, onDismiss: @escaping () -> Void) {
        self.request = request
        self.onDismiss = onDismiss
        let isPost = request.html == nil && Self.resolveNavigationRequest(for: request).method.uppercased() == "POST"
        _isPreparingPostRequest = State(initialValue: isPost)
    }

    private static func resolveNavigationRequest(for request: JSBrowserRequest) -> JSBrowserNavigationRequest {
        if let nav = request.navigationRequest {
            return nav
        }
        if let resolved = SourceBrowserRequestResolver.resolve(
            ruleURL: request.url,
            source: request.source,
            runtimeContext: request.runtimeContext,
            presentationContext: request.presentationContext
        ) {
            return resolved
        }
        if let parsed = URL.smart(from: request.url),
           let nav = JSBrowserNavigationRequest(request: URLRequest(url: parsed)) {
            return nav
        }
        return .localDocument()
    }

    private var effectiveSource: BookSource {
        if let source = request.source {
            return source
        }
        let fallbackUrl = request.navigationRequest?.url.absoluteString ?? request.url
        return BookSource(
            bookSourceUrl: fallbackUrl.isEmpty ? "about:blank" : fallbackUrl,
            bookSourceName: request.title.isEmpty ? "验证浏览器" : request.title
        )
    }

    private var effectiveNavigationRequest: JSBrowserNavigationRequest {
        Self.resolveNavigationRequest(for: request)
    }

    private var displayTitle: String {
        if !pageTitle.isEmpty {
            return pageTitle
        }
        if !request.title.isEmpty {
            return request.title
        }
        return effectiveSource.bookSourceName.isEmpty ? "浏览器验证" : effectiveSource.bookSourceName
    }

    private var needsPostPreFetch: Bool {
        request.html == nil && effectiveNavigationRequest.method.uppercased() == "POST"
    }

    var body: some View {
        LFNavigationStack {
            VStack(spacing: 0) {
                if isCloudflareChallenge {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text("检测到人机验证，验证通过后将自动继续...")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(Color(.secondarySystemBackground))
                }

                if isPreparingPostRequest {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("正在加载验证页面...")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    InteractiveBrowserWebView(
                        source: effectiveSource,
                        navigationRequest: effectiveNavigationRequest,
                        request: request,
                        runtimeContext: request.runtimeContext,
                        presentationContext: request.presentationContext,
                        html: request.html ?? preloadedPostHTML,
                        webJs: request.webJs,
                        onHTMLCaptured: { html in
                            request.result = html
                        },
                        onHostAppNavigation: { deepLink in
                            UIApplication.shared.open(deepLink)
                        },
                        onCloudflareStateChanged: { checking in
                            handleCloudflareStateChange(checking)
                        },
                        onPageTitleChanged: { title in
                            pageTitle = title
                        },
                        onWebViewReady: { webView in
                            webViewRef = webView
                            request.attachWebView(webView)
                        },
                        onRequestClose: {
                            finishVerification()
                        }
                    )
                    .ignoresSafeArea(edges: .bottom)
                }
            }
            .navigationTitle(displayTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        cancelVerification()
                    }
                    .disabled(isFinishing)
                }

                ToolbarItemGroup(placement: .primaryAction) {
                    Button {
                        webViewRef?.reload()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(isFinishing || webViewRef == nil)

                    Menu {
                        if let currentURL = webViewRef?.url ?? URL(string: request.url),
                           let scheme = currentURL.scheme?.lowercased(),
                           scheme == "http" || scheme == "https" {
                            Button {
                                UIApplication.shared.open(currentURL)
                            } label: {
                                Label("在系统浏览器打开", systemImage: "safari")
                            }
                            Button {
                                UIPasteboard.general.string = currentURL.absoluteString
                            } label: {
                                Label("复制链接", systemImage: "doc.on.doc")
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .disabled(isFinishing)

                    Button {
                        finishVerification()
                    } label: {
                        if isFinishing {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: "checkmark.circle.fill")
                        }
                    }
                    .disabled(isFinishing)
                    .accessibilityLabel("完成验证")
                }
            }
        }
        .task {
            if needsPostPreFetch && preloadedPostHTML == nil {
                isPreparingPostRequest = true
                let effectiveBase = request.runtimeContext?.baseURL ?? request.source?.bookSourceUrl ?? ""
                let effectiveSource = request.source ?? BookSource(bookSourceUrl: effectiveBase, bookSourceName: "")
                let runtimeContext = request.runtimeContext
                let url = request.url
                if let executed = try? await LegadoIO.runReentrant({
                    try LegadoWebBookClient.executeUrl(
                        source: effectiveSource,
                        book: runtimeContext?.book,
                        chapter: runtimeContext?.chapter,
                        ruleUrl: url,
                        baseUrl: effectiveBase,
                        infoValues: runtimeContext?.variableMap,
                        runLoginCheck: false
                    )
                }) {
                    preloadedPostHTML = executed.body ?? ""
                } else {
                    preloadedPostHTML = ""
                }
                isPreparingPostRequest = false
            }
        }
        .onDisappear {
            if !didComplete {
                didComplete = true
                request.complete()
            }
        }
    }

    private func handleCloudflareStateChange(_ checking: Bool) {
        isCloudflareChallenge = checking
        if checking {
            sawCloudflareChallenge = true
        } else if sawCloudflareChallenge && !isFinishing && !didComplete {
            // 对齐 Legado WebViewActivity.kt:471-474：Cloudflare 验证完成后自动保存结果并关闭弹窗
            finishVerification()
        }
    }

    private func cancelVerification() {
        guard !didComplete else {
            onDismiss()
            return
        }
        didComplete = true
        Task { @MainActor in
            await syncWebViewCookies()
            request.complete()
            onDismiss()
        }
    }

    /// 平台 UI 仅负责同步 WebView Cookie 到 Java `LegadoCookieStore` 并返回当前页面 HTML/URL；
    /// `refetchAfterSuccess` 统一由 Java `WebBookHostContext.startBrowserAwait` 执行。
    private func finishVerification() {
        guard !isFinishing, !didComplete else { return }
        isFinishing = true

        Task { @MainActor in
            let capturedCookies = await syncWebViewCookies()

            let currentURL = webViewRef?.url?.absoluteString ?? request.finalURL
            let capturedHTML: String
            if let webView = webViewRef,
               let html = try? await webView.evaluateJavaScript("document.documentElement.outerHTML") as? String,
               !html.isEmpty {
                capturedHTML = html
            } else {
                capturedHTML = request.result
            }

            didComplete = true
            request.complete(result: capturedHTML, finalURL: currentURL, cookieHeader: capturedCookies)
            onDismiss()
        }
    }

    @discardableResult
    private func syncWebViewCookies() async -> String {
        guard let webView = webViewRef else { return "" }
        return await CookiePersistenceService.shared.persistWebViewCookies(
            webView: webView,
            pageURL: webView.url ?? effectiveNavigationRequest.url,
            sourceKey: request.source?.bookSourceUrl
        )
    }
}

// MARK: - 图形验证码弹窗（对齐 Legado VerificationCodeDialog.kt）

private struct VerificationCodeDialogView: View {
    let request: SourceVerificationCodeRequest
    let onDismiss: () -> Void

    @State private var code: String = ""
    @State private var imageData: Data?
    @State private var isReloadingImage = false
    @State private var didComplete = false
    @FocusState private var isInputFocused: Bool

    var body: some View {
        LFNavigationStack {
            VStack(spacing: 18) {
                Text(request.sourceName.isEmpty ? "请输入图形验证码" : "\(request.sourceName) · 验证码")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                ZStack {
                    RoundedRectangle(cornerRadius: 12)
                        .fill(Color(.secondarySystemBackground))
                        .frame(height: 120)

                    if isReloadingImage {
                        ProgressView("正在刷新验证码...")
                    } else if let imageData, let uiImage = UIImage(data: imageData) {
                        Image(uiImage: uiImage)
                            .resizable()
                            .scaledToFit()
                            .frame(maxHeight: 108)
                            .padding(6)
                    } else {
                        VStack(spacing: 6) {
                            Image(systemName: "photo.badge.exclamationmark")
                                .font(.title2)
                                .foregroundStyle(.secondary)
                            Text("验证码图片加载失败，点击重试")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    reloadImage()
                }

                HStack {
                    TextField("请输入验证码", text: $code)
                        .textFieldStyle(.roundedBorder)
                        .textInputAutocapitalization(.never)
                        .disableAutocorrection(true)
                        .submitLabel(.done)
                        .focused($isInputFocused)
                        .onSubmit {
                            submit()
                        }

                    Button {
                        reloadImage()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .frame(width: 34, height: 34)
                    }
                    .buttonStyle(.bordered)
                    .disabled(isReloadingImage)
                    .accessibilityLabel("刷新验证码")
                }

                Spacer()
            }
            .padding(20)
            .navigationTitle("图形验证码")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        cancel()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("确定") {
                        submit()
                    }
                }
            }
        }
        .onAppear {
            imageData = request.imageData
            isInputFocused = true
        }
        .onDisappear {
            if !didComplete {
                didComplete = true
                request.complete(code: "")
            }
        }
    }

    private func reloadImage() {
        guard !isReloadingImage else { return }
        isReloadingImage = true
        let imageUrl = request.imageUrl
        let source = request.source
        let baseUrl = request.baseUrl
        Task {
            let refreshed = try? await LegadoIO.runReentrant {
                SourceVerificationCoordinator.fetchVerificationImageData(
                    rawUrl: imageUrl,
                    resolvedUrl: imageUrl,
                    source: source,
                    baseUrl: baseUrl
                )
            }
            if let refreshed {
                imageData = refreshed
            }
            isReloadingImage = false
        }
    }

    private func submit() {
        guard !didComplete else {
            onDismiss()
            return
        }
        didComplete = true
        request.complete(code: code.trimmingCharacters(in: .whitespacesAndNewlines))
        onDismiss()
    }

    private func cancel() {
        guard !didComplete else {
            onDismiss()
            return
        }
        didComplete = true
        request.complete(code: "")
        onDismiss()
    }
}
