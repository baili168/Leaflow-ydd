import SwiftUI

// MARK: - Pure UI DTOs Mirroring Upstream `RowUi`

struct LoginUiItem: Codable, Identifiable, Sendable {
    var id: String { name }
    let name: String
    let type: String?
    let displayName: String?
    let defaultValue: String?
    let chars: [String?]?
    let action: String?
    let style: LoginUiStyle?

    enum CodingKeys: String, CodingKey {
        case name, type, displayName, chars, action, style
        case defaultValue = "default"
    }

    nonisolated var normalizedType: String {
        type?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? "text"
    }

    nonisolated var isButton: Bool { normalizedType == "button" }
    nonisolated var isHidden: Bool { normalizedType == "hidden" }

    nonisolated var resolvedLabel: String {
        let label = (displayName ?? name).trimmingCharacters(in: .whitespacesAndNewlines)
        return label.isEmpty ? name : label
    }

    nonisolated var resolvedDefaultValue: String {
        defaultValue ?? selectableValues.first ?? ""
    }

    nonisolated var selectableValues: [String] {
        chars?.compactMap { $0 } ?? []
    }

    nonisolated var prefersTrailingToggleValue: Bool {
        style?.layoutJustifySelf?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "right"
    }
}

struct LoginUiStyle: Codable, Equatable, Sendable {
    let layoutFlexGrow: Double?
    let layoutFlexShrink: Double?
    let layoutFlexBasisPercent: Double?
    let layoutWrapBefore: Bool?
    let layoutJustifySelf: String?

    enum CodingKeys: String, CodingKey {
        case layoutFlexGrow = "layout_flexGrow"
        case layoutFlexShrink = "layout_flexShrink"
        case layoutFlexBasisPercent = "layout_flexBasisPercent"
        case layoutWrapBefore = "layout_wrapBefore"
        case layoutJustifySelf = "layout_justifySelf"
    }
}

// MARK: - Unified Pure-UI Source Login View (BookSource & HttpTts)

struct SourceLoginView: View {
    @ObservedObject private var observedAppThemeManager = AppThemeManager.shared

    private struct InlineToastItem: Equatable {
        let message: String
        let duration: TimeInterval
    }

    let target: LegadoWebBookClient.SourceLoginTarget

    init(source: BookSource, book: Book? = nil, chapter: Chapter? = nil) {
        self.target = .bookSource(source, book: book, chapter: chapter)
    }

    init(httpTts: HttpTts) {
        self.target = .httpTts(httpTts)
    }

    @Environment(\.dismiss) private var dismiss

    @State private var rows: [LoginUiItem] = []
    @State private var formValues: [String: String] = [:]
    @State private var hasEdits = false
    @State private var isLoading = false
    @State private var isResolving = true
    @State private var useWebViewLogin = false
    @State private var webViewURL: URL?
    @State private var webViewHeaders: [String: String] = [:]
    @State private var shouldReloadWebView = false
    @State private var latestObservedCookie = ""
    @State private var errorMessage: String?
    @State private var loginSuccess = false
    @State private var showLoginHeaderAlert = false
    @State private var loginHeaderText = ""
    @State private var toastQueue: [InlineToastItem] = []
    @State private var currentToast: InlineToastItem?
    @State private var currentBrowserRequest: JSBrowserRequest?
    @State private var lastBrowserRequest: JSBrowserRequest?
    @State private var activeTask: Task<Void, Never>?
    @State private var activeTaskToken = UUID()
    @State private var fieldDebounceTasks: [String: Task<Void, Never>] = [:]
    @State private var toastTask: Task<Void, Never>?
    @State private var suppressNextButtonTapFor: String?

    private var bookSourceOrFallback: BookSource { target.bookSourceForPlatformHost }

    var body: some View {
        LFNavigationStack {
            Group {
                if useWebViewLogin { webViewBody } else { formBody }
            }
            .navigationTitle("登录 - \(target.displayName)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbarContent }
        }
        .sourceLoginScreenStyle()
        .alert("登录头", isPresented: $showLoginHeaderAlert) {
            Button("复制") { UIPasteboard.general.string = loginHeaderText }
            Button("确定", role: .cancel) {}
        } message: {
            Text(loginHeaderText)
        }
        .overlay(alignment: .bottom) { toastOverlay }
        .animation(.easeInOut(duration: 0.25), value: currentToast)
        .onAppear { loadSession() }
        .onDisappear { handleDisappear() }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("JSBridgeToast"))) { note in
            if let msg = note.userInfo?["message"] as? String, !msg.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                enqueueToast(msg)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("JSBridgeStartBrowser"))) { note in
            guard let req = note.userInfo?["request"] as? JSBrowserRequest,
                  req.tryHandle(sourceKey: target.sourceKey, presentationContext: .login) else { return }
            lastBrowserRequest = req
            currentBrowserRequest = req
        }
        .sheet(item: $currentBrowserRequest, onDismiss: {
            if let req = lastBrowserRequest {
                lastBrowserRequest = nil
                Task { @MainActor in await req.flushCookiesAndComplete() }
            }
        }) { req in
            browserSheet(for: req)
        }
    }

    // MARK: - Toolbar & Bodies

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button("关闭") { dismiss() }
        }
        ToolbarItem(placement: .confirmationAction) {
            Button("确认") {
                if useWebViewLogin { shouldReloadWebView = true } else { submitForm() }
            }
            .disabled(isLoading)
        }
        ToolbarItem(placement: .primaryAction) {
            Menu {
                Button { showHeaderAlert() } label: { Label("查看登录头", systemImage: "key") }
                Button(role: .destructive) { clearAuthAndDismiss() } label: { Label("删除登录头", systemImage: "trash") }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
        }
    }

    private var webViewBody: some View {
        VStack(spacing: 0) {
            if isResolving {
                Spacer()
                ProgressView()
                Text("正在准备登录页面…").font(.themed(.footnote)).appThemeText(.secondary).padding(.top, 8)
                Spacer()
            } else if let url = webViewURL {
                PlatformWebView(
                    url: url,
                    loginTarget: target,
                    headerMap: webViewHeaders,
                    shouldReload: $shouldReloadWebView,
                    onCookieObserved: { latestObservedCookie = $0 },
                    onConfirmReloadFinished: { dismiss() },
                    onRequestClose: { dismiss() }
                )
                .ignoresSafeArea(edges: .bottom)
            } else {
                Spacer()
                Image(systemName: "exclamationmark.triangle").font(.largeTitle).appThemeText(.secondary)
                Text("无效的登录 URL").appThemeText(.secondary).padding(.top, 8)
                if let raw = target.loginUrl {
                    Text(raw).font(.themed(.caption)).appThemeText(.secondary)
                }
                Spacer()
            }
        }
    }

    private var formBody: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                let visibleRows = rows.filter { !$0.isHidden }
                if isResolving {
                    HStack { Spacer(); ProgressView(); Spacer() }.padding(.vertical, 32)
                } else if visibleRows.isEmpty {
                    Text("无可配置项")
                        .font(.themed(.subheadline))
                        .appThemeText(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(18)
                        .modifier(LoginGlassCardModifier(cornerRadius: 16, interactive: false))
                } else if #available(iOS 16.0, *) {
                    LoginFormFlexLayout(horizontalSpacing: 12, verticalSpacing: 12) {
                        ForEach(visibleRows) { item in
                            rowView(item)
                                .layoutValue(key: LoginFormFlexBasisKey.self, value: flexBasis(for: item))
                                .layoutValue(key: LoginFormFlexGrowKey.self, value: max(0, CGFloat(item.style?.layoutFlexGrow ?? 0)))
                                .layoutValue(key: LoginFormWrapBeforeKey.self, value: item.style?.layoutWrapBefore ?? false)
                        }
                    }
                } else {
                    VStack(spacing: 12) {
                        ForEach(visibleRows) { item in rowView(item) }
                    }
                }
                if let errorMessage {
                    Label(errorMessage, systemImage: "exclamationmark.triangle")
                        .foregroundColor(.red)
                        .font(.themed(.caption))
                        .padding(16)
                        .modifier(LoginGlassCardModifier(cornerRadius: 16, interactive: false))
                }
                if loginSuccess {
                    Label("登录成功", systemImage: "checkmark.circle.fill")
                        .foregroundColor(.green)
                        .padding(16)
                        .modifier(LoginGlassCardModifier(cornerRadius: 16, interactive: false))
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 18)
        }
    }

    @ViewBuilder
    private func rowView(_ item: LoginUiItem) -> some View {
        let label = item.resolvedLabel
        let align = contentAlignment(for: item)
        let textAlign = textAlignment(for: item)
        switch item.normalizedType {
        case "password":
            card(alignment: align) {
                SecureField(label, text: textBinding(for: item))
                    .font(.themed(.subheadline)).textFieldStyle(.plain)
                    .textInputAutocapitalization(.never).disableAutocorrection(true)
                    .multilineTextAlignment(textAlign).frame(minHeight: 20)
            }
        case "button":
            Button {
                if suppressNextButtonTapFor == item.name {
                    suppressNextButtonTapFor = nil
                    return
                }
                triggerRowAction(item, isLongClick: false, showErrors: true)
            } label: {
                Text(label)
                    .font(.themed(.subheadline).weight(.medium))
                    .foregroundStyle(Color.accentColor).lineLimit(1)
                    .frame(maxWidth: .infinity, minHeight: 20, alignment: align)
                    .padding(.horizontal, 14).padding(.vertical, 12)
            }
            .buttonStyle(.plain)
            .lfGlassEffect(in: .rect(cornerRadius: 16))
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .simultaneousGesture(LongPressGesture(minimumDuration: 0.5).onEnded { _ in
                suppressNextButtonTapFor = item.name
                triggerRowAction(item, isLongClick: true, showErrors: true)
            })
        case "select":
            card(alignment: align) {
                VStack(alignment: horizontalAlignment(for: item), spacing: 8) {
                    Text(label).font(.themed(.caption)).appThemeText(.secondary)
                    Menu {
                        ForEach(item.selectableValues, id: \.self) { option in
                            Button(option) {
                                formValues[item.name] = option
                                hasEdits = true
                                triggerRowAction(item, isLongClick: false, showErrors: false)
                            }
                        }
                    } label: {
                        HStack(spacing: 10) {
                            let val = formValues[item.name] ?? item.resolvedDefaultValue
                            Text(val.isEmpty ? "未选择" : val).font(.themed(.subheadline)).appThemeText(.primary)
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.up.chevron.down").font(.system(size: 12, weight: .semibold)).appThemeText(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                }
            }
        case "toggle":
            Button {
                let options = item.selectableValues
                if !options.isEmpty {
                    let current = formValues[item.name] ?? item.resolvedDefaultValue
                    let next = options.firstIndex(of: current).map { options[($0 + 1) % options.count] } ?? options[0]
                    formValues[item.name] = next
                }
                hasEdits = true
                triggerRowAction(item, isLongClick: false, showErrors: false)
            } label: {
                card(alignment: align) {
                    let val = formValues[item.name] ?? item.resolvedDefaultValue
                    HStack(spacing: 8) {
                        if !item.prefersTrailingToggleValue { toggleBadge(val) }
                        Text(label).font(.themed(.subheadline)).appThemeText(.primary).lineLimit(1)
                        if item.prefersTrailingToggleValue { toggleBadge(val) }
                    }
                    .frame(maxWidth: .infinity, minHeight: 20, alignment: align)
                }
            }
            .buttonStyle(.plain)
        case "hidden":
            EmptyView()
        default:
            card(alignment: align) {
                TextField(label, text: textBinding(for: item))
                    .font(.themed(.subheadline)).textFieldStyle(.plain)
                    .textInputAutocapitalization(.never).disableAutocorrection(true)
                    .multilineTextAlignment(textAlign).frame(minHeight: 20)
            }
        }
    }

    private func card<Content: View>(alignment: Alignment, @ViewBuilder content: () -> Content) -> some View {
        content()
            .padding(.horizontal, 14).padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: alignment)
            .modifier(LoginGlassCardModifier(cornerRadius: 16, interactive: true))
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func toggleBadge(_ value: String) -> some View {
        Text(value.isEmpty ? "-" : value).font(.themed(.caption2).weight(.medium)).foregroundStyle(Color.accentColor)
    }

    @ViewBuilder
    private var toastOverlay: some View {
        if let toast = currentToast {
            Text(toast.message)
                .font(.themed(.footnote)).foregroundColor(.white)
                .padding(.horizontal, 16).padding(.vertical, 10)
                .background(Color.black.opacity(0.78), in: RoundedRectangle(cornerRadius: 10))
                .multilineTextAlignment(.center).frame(maxWidth: 320).padding(.bottom, 60)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .onTapGesture { withAnimation { currentToast = nil } }
        }
    }

    @ViewBuilder
    private func browserSheet(for req: JSBrowserRequest) -> some View {
        if let nav = req.resolvedNavigationRequest(fallbackSource: bookSourceOrFallback) {
            LFNavigationStack {
                InteractiveBrowserWebView(
                    source: bookSourceOrFallback,
                    navigationRequest: nav,
                    request: req,
                    runtimeContext: req.runtimeContext,
                    presentationContext: req.presentationContext,
                    html: req.html,
                    webJs: req.webJs,
                    onCookiesCaptured: { latestObservedCookie = $0 },
                    onHTMLCaptured: { req.result = $0 },
                    onHostAppNavigation: { deepLink in
                        Task { @MainActor in
                            switch await SourceBrowserImportRouting.action(for: deepLink) {
                            case .openInHostApp(let url): await UIApplication.shared.open(url)
                            case .toast(let msg): JSToastBridge.post(msg, isLong: true)
                            }
                        }
                    },
                    onWebViewReady: { req.attachWebView($0) },
                    onRequestClose: { currentBrowserRequest = nil }
                )
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle(req.title.isEmpty ? "浏览器" : req.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("完成") { currentBrowserRequest = nil }
                    }
                }
            }
            .sourceLoginScreenStyle()
            .modifier(GlobalJSToastModifier())
        } else {
            LFContentUnavailableView("无法打开浏览器", systemImage: "exclamationmark.triangle", description: Text("书源请求解析失败"))
        }
    }

    // MARK: - Pure RPC Dispatch to JVM `webBook.login`

    private func loadSession() {
        activeTask?.cancel()
        isResolving = true
        let currentTarget = target
        let myToken = UUID()
        activeTaskToken = myToken
        activeTask = Task { @MainActor in
            defer {
                if activeTaskToken == myToken {
                    activeTask = nil
                }
            }
            let initRes = try? await LegadoIO.run {
                try LegadoWebBookClient.loginInit(target: currentTarget)
            }
            guard !Task.isCancelled, activeTaskToken == myToken else { return }
            isResolving = false
            guard let initRes else {
                useWebViewLogin = true
                return
            }
            rows = initRes.rows
            formValues = initRes.formValues ?? [:]
            useWebViewLogin = (initRes.mode == "webView")
            webViewURL = initRes.webViewUrl.flatMap { URL.smart(from: $0) }
            webViewHeaders = initRes.webViewHeaders ?? [:]
        }
    }

    private func textBinding(for item: LoginUiItem) -> Binding<String> {
        Binding(
            get: { formValues[item.name] ?? item.resolvedDefaultValue },
            set: { newValue in
                errorMessage = nil
                loginSuccess = false
                hasEdits = true
                formValues[item.name] = newValue
                fieldDebounceTasks[item.name]?.cancel()
                let snapshot = formValues
                fieldDebounceTasks[item.name] = Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 600_000_000)
                    guard !Task.isCancelled else { return }
                    let myToken = UUID()
                    activeTask?.cancel()
                    activeTaskToken = myToken
                    activeTask = Task { @MainActor in
                        defer {
                            if activeTaskToken == myToken {
                                activeTask = nil
                            }
                        }
                        await runAction(item: item, isLongClick: false, snapshot: snapshot, showErrors: false, token: myToken)
                    }
                }
            }
        )
    }

    private func cancelAllFieldDebounceTasks() {
        fieldDebounceTasks.values.forEach { $0.cancel() }
        fieldDebounceTasks.removeAll()
    }

    private func triggerRowAction(_ item: LoginUiItem, isLongClick: Bool, showErrors: Bool) {
        cancelAllFieldDebounceTasks()
        errorMessage = nil
        loginSuccess = false
        let snapshot = formValues
        activeTask?.cancel()
        let myToken = UUID()
        activeTaskToken = myToken
        activeTask = Task { @MainActor in
            defer {
                if activeTaskToken == myToken {
                    activeTask = nil
                }
            }
            await runAction(item: item, isLongClick: isLongClick, snapshot: snapshot, showErrors: showErrors, token: myToken)
        }
    }

    @MainActor
    private func runAction(item: LoginUiItem, isLongClick: Bool, snapshot: [String: String], showErrors: Bool, token: UUID? = nil) async {
        if showErrors { isLoading = true }
        let currentTarget = target
        let res = try? await LegadoIO.run {
            try LegadoWebBookClient.loginAction(
                target: currentTarget, rowName: item.name, action: item.action, isLongClick: isLongClick, formData: snapshot
            )
        }
        guard !Task.isCancelled, (token == nil || activeTaskToken == token) else { return }
        if showErrors { isLoading = false }
        guard let res else {
            if showErrors { errorMessage = "操作失败" }
            return
        }
        if let ext = res.openExternalUrl, let url = URL.smart(from: ext) {
            await UIApplication.shared.open(url)
            return
        }
        if let updatedRows = res.rows { rows = updatedRows }
        if let updatedValues = res.formValues { formValues = updatedValues }
        if res.ok == false, showErrors { errorMessage = res.exception ?? "操作失败" }
    }

    private func submitForm() {
        cancelAllFieldDebounceTasks()
        isLoading = true
        errorMessage = nil
        let snapshot = formValues
        let currentTarget = target
        activeTask?.cancel()
        let myToken = UUID()
        activeTaskToken = myToken
        activeTask = Task { @MainActor in
            defer {
                if activeTaskToken == myToken {
                    activeTask = nil
                }
            }
            let res = try? await LegadoIO.run {
                try LegadoWebBookClient.loginSubmit(target: currentTarget, formData: snapshot)
            }
            guard !Task.isCancelled, activeTaskToken == myToken else { return }
            isLoading = false
            if res?.ok == true {
                hasEdits = false
                await ImageCacheService.shared.clearFailureCache()
                if res?.shouldDismiss == true { dismiss() } else { loginSuccess = true }
            } else {
                errorMessage = res?.exception ?? "登录失败，请检查登录信息"
            }
        }
    }

    private func showHeaderAlert() {
        let currentTarget = target
        let headers = webViewHeaders
        let cookie = latestObservedCookie
        Task { @MainActor in
            let info = (try? await LegadoIO.run {
                LegadoWebBookClient.loginAuthInfo(target: currentTarget, extraHeaders: headers, observedCookie: cookie)
            }) ?? nil
            loginHeaderText = Self.formatAuthInfo(info)
            showLoginHeaderAlert = true
        }
    }

    private static func formatAuthInfo(_ info: LegadoWebBookClient.JvmLoginAuthInfoResult?) -> String {
        guard let info else { return "无登录头信息" }
        var sections: [String] = []
        let raw = info.rawLoginHeader?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !raw.isEmpty { sections.append("loginHeader:\n\(raw)") }
        if let headers = info.headers, !headers.isEmpty,
           let data = try? JSONSerialization.data(withJSONObject: headers, options: [.prettyPrinted, .sortedKeys]),
           let pretty = String(data: data, encoding: .utf8) {
            sections.append("Headers:\n\(pretty)")
        }
        return sections.isEmpty ? "无登录头信息" : sections.joined(separator: "\n\n")
    }

    private func clearAuthAndDismiss() {
        let currentTarget = target
        Task { @MainActor in
            _ = try? await LegadoIO.run {
                LegadoWebBookClient.loginClearAuth(target: currentTarget, clearLoginInfo: false)
            }
            dismiss()
        }
    }

    private func handleDisappear() {
        activeTask?.cancel()
        activeTask = nil
        fieldDebounceTasks.values.forEach { $0.cancel() }
        fieldDebounceTasks.removeAll()
        toastTask?.cancel()
        toastTask = nil
        if hasEdits && !useWebViewLogin {
            let currentTarget = target
            let snapshot = formValues
            LegadoIO.dispatch { LegadoWebBookClient.loginDismiss(target: currentTarget, formData: snapshot, hasChange: true) }
        }
    }

    // MARK: - Pure Layout / Toast Helpers

    private func enqueueToast(_ message: String, duration: TimeInterval = 2.5) {
        toastQueue.append(InlineToastItem(message: message, duration: duration))
        if currentToast == nil { showNextToast() }
    }

    private func showNextToast() {
        toastTask?.cancel()
        guard !toastQueue.isEmpty else {
            currentToast = nil
            toastTask = nil
            return
        }
        let toast = toastQueue.removeFirst()
        withAnimation { currentToast = toast }
        toastTask = Task { @MainActor in
            let durationNs = UInt64(max(0.1, toast.duration) * 1_000_000_000)
            try? await Task.sleep(nanoseconds: durationNs)
            guard !Task.isCancelled else { return }
            withAnimation { currentToast = nil }
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled else { return }
            showNextToast()
        }
    }

    private func flexBasis(for item: LoginUiItem) -> CGFloat {
        if let basis = item.style?.layoutFlexBasisPercent, basis > 0, basis <= 1 { return CGFloat(basis) }
        return ["text", "password", "select", "toggle"].contains(item.normalizedType) ? 1 : -1
    }

    private func contentAlignment(for item: LoginUiItem) -> Alignment {
        switch item.style?.layoutJustifySelf?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "flex_start", "left": return .leading
        case "flex_end", "right": return .trailing
        case "center": return .center
        default: return item.isButton ? .center : .leading
        }
    }

    private func horizontalAlignment(for item: LoginUiItem) -> HorizontalAlignment {
        switch item.style?.layoutJustifySelf?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "center": return .center
        case "flex_end", "right": return .trailing
        default: return .leading
        }
    }

    private func textAlignment(for item: LoginUiItem) -> TextAlignment {
        switch item.style?.layoutJustifySelf?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "center": return .center
        case "flex_end", "right": return .trailing
        default: return .leading
        }
    }

    private struct LoginGlassCardModifier: ViewModifier {
    @ObservedObject private var observedAppThemeManager = AppThemeManager.shared

        let cornerRadius: CGFloat
        let interactive: Bool
        @ViewBuilder
        func body(content: Content) -> some View {
            if AppThemeManager.shared.disableGlassEffect {
                content.background(RoundedRectangle(cornerRadius: cornerRadius).fill(Color(.systemBackground)).opacity(AppThemeManager.shared.transparentModeOpacity))
            } else if AppThemeManager.shared.enableFrostedGlass {
                content.background(RoundedRectangle(cornerRadius: cornerRadius).fill(.ultraThinMaterial).opacity(AppThemeManager.shared.frostedGlassOpacity))
            } else {
                content.lfGlassEffect(clear: !interactive, in: .rect(cornerRadius: cornerRadius))
            }
        }
    }
}

// MARK: - Pure SwiftUI Flex Layout

@available(iOS 16.0, *)
private nonisolated struct LoginFormFlexBasisKey: LayoutValueKey { static let defaultValue: CGFloat = -1 }
@available(iOS 16.0, *)
private nonisolated struct LoginFormFlexGrowKey: LayoutValueKey { static let defaultValue: CGFloat = 0 }
@available(iOS 16.0, *)
private nonisolated struct LoginFormWrapBeforeKey: LayoutValueKey { static let defaultValue = false }

@available(iOS 16.0, *)
private struct LoginFormFlexLayout: Layout {
    let horizontalSpacing: CGFloat
    let verticalSpacing: CGFloat

    private struct PlacedRow {
        let items: [(index: Int, width: CGFloat, height: CGFloat)]
        let height: CGFloat
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let containerWidth = proposal.width ?? UIScreen.main.bounds.width
        let rows = makeRows(for: subviews, containerWidth: containerWidth)
        let totalHeight = rows.reduce(CGFloat(0)) { $0 + $1.height } + CGFloat(max(rows.count - 1, 0)) * verticalSpacing
        return CGSize(width: containerWidth, height: totalHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rows = makeRows(for: subviews, containerWidth: bounds.width)
        var y = bounds.minY
        for row in rows {
            var x = bounds.minX
            for item in row.items {
                subviews[item.index].place(
                    at: CGPoint(x: x, y: y),
                    anchor: .topLeading,
                    proposal: ProposedViewSize(width: item.width, height: row.height)
                )
                x += item.width + horizontalSpacing
            }
            y += row.height + verticalSpacing
        }
    }

    private func makeRows(for subviews: Subviews, containerWidth: CGFloat) -> [PlacedRow] {
        guard !subviews.isEmpty, containerWidth > 0 else { return [] }
        struct Pending { let index: Int; let baseWidth: CGFloat; let grow: CGFloat }
        var rows: [PlacedRow] = []
        var current: [Pending] = []
        var currentWidth: CGFloat = 0

        func flush() {
            guard !current.isEmpty else { return }
            let spacing = CGFloat(max(current.count - 1, 0)) * horizontalSpacing
            let used = current.reduce(CGFloat(0)) { $0 + $1.baseWidth } + spacing
            let extra = max(0, containerWidth - used)
            let totalGrow = current.reduce(CGFloat(0)) { $0 + $1.grow }
            var placed: [(Int, CGFloat, CGFloat)] = []
            var maxH: CGFloat = 0
            for p in current {
                let w = min(containerWidth, p.baseWidth + (totalGrow > 0 ? extra * (p.grow / totalGrow) : 0))
                let h = subviews[p.index].sizeThatFits(ProposedViewSize(width: w, height: nil)).height
                placed.append((p.index, w, h))
                maxH = max(maxH, h)
            }
            rows.append(PlacedRow(items: placed, height: maxH))
            current.removeAll()
            currentWidth = 0
        }

        for i in subviews.indices {
            let sub = subviews[i]
            let basis = sub[LoginFormFlexBasisKey.self]
            let grow = sub[LoginFormFlexGrowKey.self]
            let wrapBefore = sub[LoginFormWrapBeforeKey.self]
            let baseW: CGFloat
            if basis > 0, basis <= 1 {
                baseW = max(44, containerWidth * basis - (basis < 1 ? horizontalSpacing * 0.5 : 0))
            } else {
                baseW = min(containerWidth, sub.sizeThatFits(.unspecified).width)
            }
            let added = (current.isEmpty ? 0 : horizontalSpacing) + baseW
            if !current.isEmpty && (wrapBefore || currentWidth + added > containerWidth + 0.5) {
                flush()
            }
            current.append(Pending(index: i, baseWidth: baseW, grow: grow))
            currentWidth += (current.count == 1 ? 0 : horizontalSpacing) + baseW
        }
        flush()
        return rows
    }
}

private struct SourceLoginScreenModifier: ViewModifier {
    @ObservedObject private var observedAppThemeManager = AppThemeManager.shared

    func body(content: Content) -> some View {
        if AppThemeManager.shared.disableGlassEffect {
            content
                .background { ColorMixedBackground().ignoresSafeArea() }
                .lfPresentationBackground { ColorMixedBackground().ignoresSafeArea() }
        } else if AppThemeManager.shared.enableFrostedGlass {
            content
                .background { ColorMixedBackground().ignoresSafeArea() }
                .lfPresentationBackground(.ultraThinMaterial)
        } else {
            content
                .background { ColorMixedBackground().ignoresSafeArea() }
                .lfPresentationBackground { Color.clear.lfGlassEffect(interactive: false, in: .rect(cornerRadius: 20)) }
        }
    }
}

private extension View {
    func sourceLoginScreenStyle() -> some View {
        modifier(SourceLoginScreenModifier())
    }
}
