import Foundation
import WebKit
#if canImport(UIKit)
import UIKit
#endif

nonisolated struct WebViewLoadResult: Sendable, Equatable {
    let body: String
    let finalURL: String
    let cookieHeader: String
    let didRedirect: Bool
    let statusCode: Int
    let responseHeaders: [String: String]
    init(
        body: String,
        finalURL: String,
        cookieHeader: String = "",
        didRedirect: Bool = false,
        statusCode: Int = 200,
        responseHeaders: [String: String] = [:]
    ) {
        self.body = body
        self.finalURL = finalURL
        self.cookieHeader = cookieHeader
        self.didRedirect = didRedirect
        self.statusCode = statusCode
        self.responseHeaders = responseHeaders
    }
}

// MARK: - Headless WKWebView Pool & Concurrency Gate (Absorbed from PlatformWebViewBridge.swift)

@MainActor
final class WebViewGate {
    static let shared = WebViewGate()
    private init() {}
    private let interactiveGate = AsyncPermitGate(maxConcurrent: 3)
    private let batchGate = AsyncPermitGate(maxConcurrent: 1)
    private let reentrantGate = AsyncPermitGate(maxConcurrent: 2)
    private var depthByTaskId: [String: Int] = [:]
    private static let maxReentrantDepth = 2

    func withPermit<T>(taskId: String? = nil, isBatch: Bool = false, _ operation: () async throws -> T) async throws -> T {
        let key = (taskId?.isEmpty == false) ? taskId : nil
        let currentDepth = key.flatMap { depthByTaskId[$0] } ?? 0
        if currentDepth >= Self.maxReentrantDepth {
            throw URLError(.cancelled)
        }
        let isReentrant = currentDepth > 0
        let chosenGate: AsyncPermitGate
        if isReentrant {
            chosenGate = reentrantGate
        } else if isBatch {
            chosenGate = batchGate
        } else {
            let limit = min(max(ReadingSettings.shared.threadCount, 1), 3)
            await interactiveGate.updateMaxConcurrent(limit)
            chosenGate = interactiveGate
        }
        try await chosenGate.acquire()
        if let key {
            depthByTaskId[key] = currentDepth + 1
        }
        defer {
            if let key {
                let next = (depthByTaskId[key] ?? 1) - 1
                if next <= 0 {
                    depthByTaskId.removeValue(forKey: key)
                } else {
                    depthByTaskId[key] = next
                }
            }
        }
        do {
            let r = try await operation()
            await chosenGate.release()
            return r
        } catch {
            await chosenGate.release()
            throw error
        }
    }
}

@MainActor
final class WebViewPool {
    static let shared = WebViewPool()
    private var availableByKey: [String: [WKWebView]] = [:]
    private var keyById: [ObjectIdentifier: String] = [:]
    private var hostWindow: UIWindow?
    private var blockImagesRuleList: WKContentRuleList?
    private lazy var hostContainer: UIView = {
        let v = UIView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        v.isUserInteractionEnabled = false; v.alpha = 0.001; v.clipsToBounds = true
        return v
    }()

    private init() {
        NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.drain() }
        }
    }

    func compiledImageBlocker() async -> WKContentRuleList? {
        if let existing = blockImagesRuleList { return existing }
        let rules = """
        [{"trigger":{"url-filter":".*","resource-type":["image"]},"action":{"type":"block"}}]
        """
        let list = try? await WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: "legado_block_network_images",
            encodedContentRuleList: rules
        )
        blockImagesRuleList = list
        return list
    }

    private func attach(_ wv: WKWebView) {
        if hostWindow == nil,
           let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first(where: { $0.activationState == .foregroundActive || $0.activationState == .foregroundInactive })
            ?? UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            let win = UIWindow(windowScene: scene)
            win.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
            win.windowLevel = UIWindow.Level(rawValue: -1000)
            win.isUserInteractionEnabled = false; win.alpha = 0.001
            let vc = UIViewController(); vc.view = hostContainer; win.rootViewController = vc; win.isHidden = false
            hostWindow = win
        }
        wv.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        if wv.superview !== hostContainer { wv.removeFromSuperview(); hostContainer.addSubview(wv) }
    }

    func acquireIsolated(sourceUrl: String? = nil) async -> WKWebView {
        let key = WebViewDataStoreRegistry.normalizedKey(for: sourceUrl) ?? "__default__"
        if var bucket = availableByKey[key], let reused = bucket.popLast() {
            availableByKey[key] = bucket.isEmpty ? nil : bucket
            attach(reused)
            return reused
        }
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = WebViewDataStoreRegistry.dataStore(forSourceUrl: sourceUrl)
        let wv = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: cfg)
        attach(wv)
        wv.loadHTMLString("<html><body></body></html>", baseURL: nil)
        keyById[ObjectIdentifier(wv)] = key
        return wv
    }

    /// Creates an ephemeral non-persistent WKWebView for batch search/check tasks.
    /// Never registers in `WebViewDataStoreRegistry` and is destroyed immediately on release.
    func createEphemeralBatchWebView() -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .nonPersistent()
        let wv = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: cfg)
        attach(wv)
        return wv
    }

    func destroyEphemeral(_ wv: WKWebView) {
        wv.stopLoading(); wv.navigationDelegate = nil; wv.uiDelegate = nil; wv.customUserAgent = nil
        wv.configuration.userContentController.removeScriptMessageHandler(forName: BackstageWebView.interceptorHandlerName)
        wv.configuration.userContentController.removeAllUserScripts()
        wv.configuration.userContentController.removeAllContentRuleLists()
        wv.removeFromSuperview()
    }

    func release(_ wv: WKWebView) {
        wv.stopLoading(); wv.navigationDelegate = nil; wv.uiDelegate = nil; wv.customUserAgent = nil
        wv.configuration.userContentController.removeScriptMessageHandler(forName: BackstageWebView.interceptorHandlerName)
        wv.configuration.userContentController.removeAllUserScripts()
        wv.configuration.userContentController.removeAllContentRuleLists()
        wv.loadHTMLString("<html><body></body></html>", baseURL: nil)
        let id = ObjectIdentifier(wv)
        let key = keyById[id] ?? "__default__"
        let limit = min(max(ReadingSettings.shared.threadCount, 1), 3)
        if availableByKey.values.reduce(0, { $0 + $1.count }) < limit {
            availableByKey[key, default: []].append(wv)
        } else {
            keyById.removeValue(forKey: id); wv.removeFromSuperview()
        }
    }

    func drain() {
        for list in availableByKey.values {
            for wv in list {
                wv.stopLoading(); wv.navigationDelegate = nil; wv.uiDelegate = nil
                wv.configuration.userContentController.removeScriptMessageHandler(forName: BackstageWebView.interceptorHandlerName)
                wv.configuration.userContentController.removeAllUserScripts()
                wv.configuration.userContentController.removeAllContentRuleLists()
                wv.removeFromSuperview()
                // Only remove destroyed idle instances from `keyById`; NEVER wipe checked-out
                // in-flight WebViews or their isolated `WKWebsiteDataStore` will leak into `__default__`.
                keyById.removeValue(forKey: ObjectIdentifier(wv))
            }
        }
        availableByKey.removeAll()
    }
}

nonisolated enum SyncWebViewBridge {
    static func executeWebView(
        url: String,
        html: String?,
        encode: String? = nil,
        headers: [String: String]?,
        webJs: String?,
        sourceRegex: String?,
        overrideUrlRegex: String?,
        logPrefix: String,
        timeout: TimeInterval = NetworkConstants.resourceTimeout,
        delayTime: Int = 0,
        cacheFirst: Bool = false,
        sourceUrl: String? = nil,
        isRule: Bool = false,
        isBatch: Bool = false,
        ruleResultJson: String? = nil,
        webJsBridgeConfig: BackstageWebView.WebJsBridgeConfig? = nil,
        webJsBridgeEvaluator: (@Sendable (String) -> String)? = nil
    ) -> WebViewLoadResult? {
        guard !Thread.isMainThread else { return nil }
        let effectiveTimeout = isBatch ? min(timeout, 12.0) : timeout
        let box = LockedState<WebViewLoadResult?>(nil)
        let taskState = LockedState<(task: Task<Void, Never>?, cancelled: Bool)>((nil, false))
        let callerTaskId = LegadoIOCancellation.currentTaskId
        let waitResult = LegadoIO.wait(timeout: effectiveTimeout, onCancel: {
            taskState.withValue { s in s.cancelled = true; return s.task }?.cancel()
        }) { signal in
            let task = Task { @MainActor in
                defer { signal() }
                do {
                    try Task.checkCancellation()
                    box.value = try await WebViewGate.shared.withPermit(taskId: callerTaskId, isBatch: isBatch) {
                        try Task.checkCancellation()
                        return try await BackstageWebView(timeout: effectiveTimeout).loadResponse(
                            url: url, html: html, encode: encode, headers: headers, webJs: webJs,
                            sourceRegex: sourceRegex, overrideUrlRegex: overrideUrlRegex,
                            delayTime: delayTime, cacheFirst: cacheFirst, sourceUrl: sourceUrl,
                            isRule: isRule, isBatch: isBatch, ruleResultJson: ruleResultJson,
                            webJsBridgeConfig: webJsBridgeConfig, webJsBridgeEvaluator: webJsBridgeEvaluator,
                            callerTaskId: callerTaskId
                        )
                    }
                } catch is CancellationError {}
                catch { Logger.warning("[\(logPrefix)] \(error)") }
            }
            if taskState.withValue({ s in s.task = task; return s.cancelled }) || LegadoIOCancellation.isCurrentThreadCancelled { task.cancel() }
        }
        if waitResult == .timedOut || LegadoIOCancellation.isCurrentThreadCancelled {
            taskState.withValue { s in s.cancelled = true; return s.task }?.cancel()
        }
        return box.value
    }
}

// MARK: - Pure iOS Headless WKWebView Platform Primitive

final class BackstageWebView: NSObject {
    nonisolated struct WebJsBridgeConfig: Sendable {
        let upstreamInjection: String
        let nameJava: String
        let nameSource: String
        let nameCache: String
        let resultFn: String
    }

    static let interceptorHandlerName = "interceptor"
    private static let promptPrefix = "__leaflowWebJsBridgeEval:"
    private static let consolePrefix = "__leaflowWebJsConsole:"
    private static let pollIntervalsMs: [UInt64] = [200, 400, 600, 800, 1000]
    private static let maxEvalRetries = 30

    private var webView: WKWebView?
    private var activeNavigation: WKNavigation?
    private var continuation: CheckedContinuation<WebViewLoadResult, Error>?
    private var timeoutTask: Task<Void, Never>?
    private var postFinishTask: Task<Void, Never>?
    private var finishTask: Task<Void, Never>?
    private var promptTasks: [UUID: Task<Void, Never>] = [:]
    private var regexTasks: [UUID: Task<Void, Never>] = [:]
    private var webJs: String?
    private var sourceRegexPattern: String?
    private var overrideUrlRegexPattern: String?
    private var sourceRegexCompiled: NSRegularExpression?
    private var overrideUrlRegexCompiled: NSRegularExpression?
    private var webJsBridgeEvaluator: (@Sendable (String) -> String)?
    private var delayTimeMillis = 0
    private var requestUrlString = ""
    private var activeSourceUrl: String?
    private var baseURL: URL?
    private var didObserveServerRedirect = false
    private var observedStatusCode = 200
    private var observedResponseHeaders: [String: String] = [:]
    private var isFinishing = false
    private var hasResumed = false
    private var isEphemeralBatch = false
    private let timeout: TimeInterval
    private var callerTaskId: String?

    init(timeout: TimeInterval = NetworkConstants.resourceTimeout) {
        self.timeout = timeout
        super.init()
    }

    @MainActor
    func loadResponse(
        url: String,
        html: String? = nil,
        encode: String? = nil,
        headers: [String: String]? = nil,
        webJs: String? = nil,
        sourceRegex: String? = nil,
        overrideUrlRegex: String? = nil,
        delayTime: Int = 0,
        cacheFirst: Bool = false,
        sourceUrl: String? = nil,
        isRule: Bool = false,
        isBatch: Bool = false,
        ruleResultJson: String? = nil,
        webJsBridgeConfig: WebJsBridgeConfig? = nil,
        webJsBridgeEvaluator: (@Sendable (String) -> String)? = nil,
        callerTaskId: String? = nil
    ) async throws -> WebViewLoadResult {
        try Task.checkCancellation()
        self.callerTaskId = callerTaskId
        self.isEphemeralBatch = isBatch
        self.webJs = webJs
        self.webJsBridgeEvaluator = webJsBridgeEvaluator
        let hasInlineHTML = (html?.isEmpty == false)
        self.overrideUrlRegexPattern = overrideUrlRegex?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        self.sourceRegexPattern = sourceRegex?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        // Anchor with `\A(?:...)\z` so `firstMatch` implements exact full-string matching even for alternations like `a|ab` or `.*\.mp3|.*\.mp3\?.*`
        self.overrideUrlRegexCompiled = self.overrideUrlRegexPattern.flatMap { try? NSRegularExpression(pattern: "\\A(?:\($0))\\z") }
        self.sourceRegexCompiled = self.sourceRegexPattern.flatMap { try? NSRegularExpression(pattern: "\\A(?:\($0))\\z") }
        // Match upstream BackstageWebView.kt:90-92 default 900ms delay when javaScript == null && delayTime == 0
        self.delayTimeMillis = (webJs == nil && delayTime == 0) ? 900 : max(0, delayTime)
        self.requestUrlString = url
        self.activeSourceUrl = sourceUrl
        self.didObserveServerRedirect = false
        self.observedStatusCode = 200
        self.observedResponseHeaders = [:]
        self.isFinishing = false
        self.hasResumed = false

        let targetURL: URL? = hasInlineHTML
            ? (URL.smart(from: url) ?? URL(string: "about:blank"))
            : URL.smart(from: url)
        guard hasInlineHTML || targetURL != nil else { throw WebViewError.invalidUrl }
        self.baseURL = targetURL

        let wv: WKWebView
        if isBatch {
            wv = WebViewPool.shared.createEphemeralBatchWebView()
            if Task.isCancelled { WebViewPool.shared.destroyEphemeral(wv); throw CancellationError() }
        } else {
            wv = await WebViewPool.shared.acquireIsolated(sourceUrl: (sourceUrl?.isEmpty == false) ? sourceUrl : url)
            if Task.isCancelled { WebViewPool.shared.release(wv); throw CancellationError() }
        }

        wv.stopLoading(); wv.navigationDelegate = self; wv.uiDelegate = self
        self.webView = wv; self.activeNavigation = nil
        let explicitUA = headers?.first(where: { $0.key.caseInsensitiveCompare("User-Agent") == .orderedSame })?.value
        wv.customUserAgent = (explicitUA?.isEmpty == false) ? explicitUA! : NetworkConstants.fullUserAgent

        // Block network images (matches upstream settings.blockNetworkImage = true) unless sniffing image resources
        if sourceRegexPattern == nil, let blocker = await WebViewPool.shared.compiledImageBlocker() {
            wv.configuration.userContentController.add(blocker)
        }
        if sourceRegexPattern != nil {
            wv.configuration.userContentController.addUserScript(WKUserScript(source: Self.resourceSnifferJS, injectionTime: .atDocumentStart, forMainFrameOnly: false))
            wv.configuration.userContentController.add(WeakScriptMessageHandler(delegate: self), name: Self.interceptorHandlerName)
        }
        // Match upstream BackstageWebView.kt:114: inject WebJsExtensions shim only when isRule
        if isRule {
            wv.configuration.userContentController.addUserScript(WKUserScript(source: Self.makeUpstreamWebJsHostShim(ruleResultJson: ruleResultJson, config: webJsBridgeConfig), injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
        await CookiePersistenceService.shared.awaitPendingCookieSyncs()
        if let u = targetURL, let ck = headers?.first(where: { $0.key.caseInsensitiveCompare("Cookie") == .orderedSame })?.value, !ck.isEmpty {
            for c in CookiePersistenceService.makeHTTPCookies(from: ck, for: u) {
                await wv.configuration.websiteDataStore.httpCookieStore.setCookie(c)
            }
        }
        if Task.isCancelled { cleanup(); throw CancellationError() }

        var preparedRequest: URLRequest?
        if !hasInlineHTML, let u = targetURL {
            var req = URLRequest(url: u, cachePolicy: cacheFirst ? .returnCacheDataElseLoad : .useProtocolCachePolicy, timeoutInterval: timeout)
            req.setValue(NetworkConstants.fullUserAgent, forHTTPHeaderField: "User-Agent")
            headers?.forEach { req.setValue($0.value, forHTTPHeaderField: $0.key) }
            preparedRequest = req
        }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                self.continuation = cont
                if Task.isCancelled { self.resumeOnce(throwing: CancellationError()); return }
                let nanos = UInt64(max(0.05, self.timeout) * 1_000_000_000)
                self.timeoutTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: nanos)
                    guard let self, !Task.isCancelled, !self.hasResumed else { return }
                    self.resumeOnce(throwing: WebViewError.timeout)
                }
                if let html, !html.isEmpty {
                    let cleanEncode = encode?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
                    if let enc = cleanEncode {
                        let (htmlData, actualEnc) = Self.encodeHTMLData(html, encodingName: enc)
                        self.activeNavigation = wv.load(htmlData, mimeType: "text/html", characterEncodingName: actualEnc, baseURL: targetURL ?? URL(string: "about:blank")!)
                    } else {
                        self.activeNavigation = wv.loadHTMLString(html, baseURL: targetURL)
                    }
                } else if let req = preparedRequest {
                    self.activeNavigation = wv.load(req)
                } else {
                    self.resumeOnce(throwing: WebViewError.invalidUrl)
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.resumeOnce(throwing: CancellationError()) }
        }
    }

    private static func encodeHTMLData(_ html: String, encodingName: String) -> (Data, String) {
        let cfEnc = CFStringConvertIANACharSetNameToEncoding(encodingName as CFString)
        if cfEnc != kCFStringEncodingInvalidId {
            let nsEnc = CFStringConvertEncodingToNSStringEncoding(cfEnc)
            if let data = html.data(using: String.Encoding(rawValue: nsEnc)) {
                return (data, encodingName)
            }
        }
        return (Data(html.utf8), "utf-8")
    }

    /// Generates the WebJsExtensions host shim decoding typed `{ok, type, value}` envelopes and preserving `window.java`.
    static func makeUpstreamWebJsHostShim(ruleResultJson: String?, config: WebJsBridgeConfig?) -> String {
        let safeResult: String = {
            guard let raw = ruleResultJson, !raw.isEmpty else { return "''" }
            if let d = raw.data(using: .utf8), (try? JSONSerialization.jsonObject(with: d, options: .fragmentsAllowed)) != nil { return raw }
            return (try? JSONEncoder().encode(raw)).flatMap { String(data: $0, encoding: .utf8) } ?? "''"
        }()
        let nJ = config?.nameJava ?? "java", nS = config?.nameSource ?? "source", nC = config?.nameCache ?? "cache", rFn = config?.resultFn ?? "__legadoBridgeResult"
        return """
        (function(){
          try{window.result=\(safeResult);}catch(e){window.result='';}
          var __m=Object.create(null);
          function __raw(p){try{return window.prompt('\(promptPrefix)'+String(p),'')||'';}catch(e){return '';}}
          function __decode(r){
            if(!r)return '';
            try{
              var o=JSON.parse(r);
              if(o&&typeof o==='object'&&'type' in o){
                if(o.type==='null')return null;
                if(o.type==='boolean')return !!o.value;
                if(o.type==='number')return Number(o.value);
                if(o.type==='json'){try{return JSON.parse(String(o.value));}catch(e){return o.value;}}
                return o.value!=null?String(o.value):'';
              }
            }catch(e){}
            return r;
          }
          function __p(t){return new Proxy({},{get:function(_,k){
            if(k==='then'||k==='catch'||k==='finally'||k==='toJSON'||k==='$$typeof'||typeof k==='symbol'){return undefined;}
            if(k==='toString'||k==='valueOf'){return function(){return '[Legado '+t+']';};}
            var p=String(k);
            if(t==='java'&&p==='request'){return function(fn,args,id){
              var r=__raw(JSON.stringify({funName:String(fn),args:Array.isArray(args)?args:[]})),ok=false,v='';
              try{var o=JSON.parse(r);ok=!!o.ok;v=o.value!=null?String(o.value):'';}catch(e){v=r;}
              __m[id]=v;if(typeof window['\(rFn)']==='function')window['\(rFn)'](id,ok);};}
            if(t==='cache'&&p==='getFromMemory'){return function(id){if(Object.prototype.hasOwnProperty.call(__m,id)){var v=__m[id];delete __m[id];return v;}return __decode(__raw('cache.getFromMemory('+JSON.stringify(String(id))+')'));};}
            return function(){var a=Array.prototype.slice.call(arguments);return __decode(__raw('var __a='+JSON.stringify(a)+';'+t+'['+JSON.stringify(p)+'].apply('+t+',__a);'));};
          }});}
          var __javaP=__p('java'),__srcP=__p('source'),__cacheP=__p('cache');
          window['\(nJ)']=__javaP;window['\(nS)']=__srcP;window['\(nC)']=__cacheP;
          if(typeof window.java==='undefined')window.java=__javaP;
          if(typeof window.source==='undefined')window.source=__srcP;
          if(typeof window.cache==='undefined')window.cache=__cacheP;
          if(typeof window.cookie==='undefined')window.cookie=__p('cookie');
          try{var ol=console.log;console.log=function(){try{window.prompt('\(consolePrefix)'+Array.prototype.slice.call(arguments).join(' '),'');}catch(e){}if(ol)ol.apply(console,arguments);};}catch(e){}
        })();
        \(config?.upstreamInjection ?? "")
        """
    }

    private static let resourceSnifferJS = """
    (function(){
      function post(u){try{if(u)window.webkit.messageHandlers.\(interceptorHandlerName).postMessage({url:String(u),base:String(location.href||'')});}catch(e){}}
      try{var oo=XMLHttpRequest.prototype.open,os=XMLHttpRequest.prototype.send;
        XMLHttpRequest.prototype.open=function(m,u){this.__lu=u;return oo.apply(this,arguments);};
        XMLHttpRequest.prototype.send=function(){if(this.__lu)post(this.__lu);var x=this;this.addEventListener('load',function(){post(x.responseURL||x.__lu);});return os.apply(this,arguments);};}catch(e){}
      try{var of=window.fetch;if(typeof of==='function')window.fetch=function(i){var u=typeof i==='string'?i:(i&&i.url||'');post(u);return of.apply(this,arguments).then(function(r){post(r&&r.url||u);return r;});};}catch(e){}
      try{if(typeof PerformanceObserver==='function'){new PerformanceObserver(function(l){l.getEntries().forEach(function(e){if(e&&e.name)post(e.name);});}).observe({entryTypes:['resource']});}}catch(e){}
      // Hook .src property setters on Image / Media / Script / Iframe so `new Image().src = ...` and `new Audio(url)` are captured
      try{[HTMLImageElement,HTMLMediaElement,HTMLScriptElement,HTMLSourceElement,HTMLIFrameElement].forEach(function(C){
        var d=C&&C.prototype&&Object.getOwnPropertyDescriptor(C.prototype,'src');
        if(d&&d.set&&d.configurable){Object.defineProperty(C.prototype,'src',{get:d.get,set:function(v){post(v);return d.set.call(this,v);},configurable:true,enumerable:true});}
      });}catch(e){}
      var __mediaTags={AUDIO:1,VIDEO:1,SOURCE:1,IFRAME:1,SCRIPT:1,IMG:1};
      function chk(el){try{if(!el||!el.tagName)return;var t=el.tagName.toUpperCase();if(__mediaTags[t]){var u=el.currentSrc||el.src||(el.getAttribute&&(el.getAttribute('src')||el.getAttribute('data-src')));if(u)post(u);}}catch(e){}}
      try{var sa=Element.prototype.setAttribute;Element.prototype.setAttribute=function(n,v){if(n&&(String(n).toLowerCase()==='src'||String(n).toLowerCase()==='data-src'))post(v);return sa.apply(this,arguments);};
        if(typeof MutationObserver==='function'){new MutationObserver(function(ms){ms.forEach(function(m){if(m.type==='attributes')chk(m.target);else if(m.addedNodes)m.addedNodes.forEach(function(n){chk(n);if(n&&n.querySelectorAll)n.querySelectorAll('audio,video,source,iframe,script,img').forEach(chk);});});}).observe(document.documentElement||document,{childList:true,subtree:true,attributes:true,attributeFilter:['src','data-src']});}}catch(e){}
    })();
    """

    @MainActor
    private func cleanup() {
        timeoutTask?.cancel(); timeoutTask = nil
        postFinishTask?.cancel(); postFinishTask = nil
        finishTask?.cancel(); finishTask = nil
        promptTasks.values.forEach { $0.cancel() }; promptTasks.removeAll()
        regexTasks.values.forEach { $0.cancel() }; regexTasks.removeAll()
        if let wv = webView {
            if isEphemeralBatch {
                WebViewPool.shared.destroyEphemeral(wv)
            } else {
                WebViewPool.shared.release(wv)
            }
        }
        webView = nil; activeNavigation = nil
    }

    @MainActor
    private func resumeOnce(returning result: WebViewLoadResult) {
        guard !hasResumed else { return }
        hasResumed = true; continuation?.resume(returning: result); continuation = nil; cleanup()
    }

    @MainActor
    private func resumeOnce(throwing error: Error) {
        guard !hasResumed else { return }
        hasResumed = true; continuation?.resume(throwing: error); continuation = nil; cleanup()
    }

    @MainActor
    private func finishWithContent(_ content: String, preserveOriginalURL: Bool = false) {
        guard !hasResumed, !isFinishing else { return }
        isFinishing = true; timeoutTask?.cancel(); postFinishTask?.cancel()
        let fallbackUrl = requestUrlString
        let status = observedStatusCode
        let respHeaders = observedResponseHeaders
        guard let wv = webView else {
            resumeOnce(returning: WebViewLoadResult(body: content, finalURL: fallbackUrl, didRedirect: false, statusCode: status, responseHeaders: respHeaders))
            return
        }
        let finalUrl: String = preserveOriginalURL
            ? fallbackUrl
            : (wv.url?.absoluteString.nilIfEmpty.flatMap { $0 == "about:blank" ? nil : $0 } ?? fallbackUrl)
        let redirected = !preserveOriginalURL && didObserveServerRedirect && finalUrl != fallbackUrl
        let extraKeys: [String?] = [activeSourceUrl]
        finishTask = Task { @MainActor [weak self] in
            let ckHeader = await CookiePersistenceService.shared.extractCookieHeader(
                from: wv,
                pageURL: URL(string: finalUrl) ?? self?.baseURL,
                extraMatchKeys: extraKeys
            )
            guard !Task.isCancelled else { return }
            self?.resumeOnce(returning: WebViewLoadResult(body: content, finalURL: finalUrl, cookieHeader: ckHeader, didRedirect: redirected, statusCode: status, responseHeaders: respHeaders))
        }
    }

    private static func stringifyJS(_ result: Any?) -> String? {
        guard let result, !(result is NSNull) else { return nil }
        if let s = result as? String { return s }
        if let n = result as? NSNumber { return CFGetTypeID(n) == CFBooleanGetTypeID() ? (n.boolValue ? "true" : "false") : n.stringValue }
        if JSONSerialization.isValidJSONObject(result), let d = try? JSONSerialization.data(withJSONObject: result), let j = String(data: d, encoding: .utf8) { return j }
        return String(describing: result)
    }

    @MainActor
    private func handlePageFinished() {
        guard !hasResumed, !isFinishing, let wv = webView else { return }
        if sourceRegexPattern != nil || overrideUrlRegexPattern != nil {
            if let js = webJs, !js.isEmpty { wv.evaluateJavaScript(js) { _, _ in } }
            if sourceRegexPattern != nil {
                wv.evaluateJavaScript("(function(){document.querySelectorAll('audio,video,source,iframe,script,img,link').forEach(function(e){var u=e.currentSrc||e.src||e.href||(e.getAttribute&&(e.getAttribute('src')||e.getAttribute('data-src')||e.getAttribute('href')));if(u)try{window.webkit.messageHandlers.\(Self.interceptorHandlerName).postMessage({url:String(u),base:String(location.href||'')});}catch(x){}});})();") { _, _ in }
            }
            return
        }
        let rawScript = (webJs?.isEmpty == false) ? webJs! : "document.documentElement.outerHTML"
        let wrappedScript = Self.wrapScriptForSafePolling(rawScript)
        evalWithPolling(wrappedScript, retry: 0, lastError: nil)
    }

    private static let promiseDoneSentinel = "__LEAFFLOW_PROMISE_DONE__:"

    /// Wraps `webJs` ONCE upfront so Promises execute strictly once (even when resolving to empty/null/undefined),
    /// while non-Promise DOM polling scripts still re-check when returning empty/null/undefined.
    private static func wrapScriptForSafePolling(_ script: String) -> String {
        guard let d = try? JSONSerialization.data(withJSONObject: [script]),
              let arr = String(data: d, encoding: .utf8) else {
            return script
        }
        return """
        (function(){
          if(window.__leaflow_p_done){var r=window.__leaflow_p_val;window.__leaflow_p_done=false;window.__leaflow_p_val=null;return '\(promiseDoneSentinel)'+(r==null?'':String(r));}
          if(window.__leaflow_p_pending){return null;}
          var __leaflow_coerce__=(0,eval)((\(arr))[0]);
          if(__leaflow_coerce__==null)return null;
          if(typeof __leaflow_coerce__.then==='function'){
            window.__leaflow_p_pending=true;
            __leaflow_coerce__.then(function(v){
              window.__leaflow_p_pending=false;window.__leaflow_p_done=true;
              window.__leaflow_p_val=(v==null?'':(typeof v==='string'?v:(v.outerHTML?String(v.outerHTML):JSON.stringify(v))));
            },function(e){
              window.__leaflow_p_pending=false;window.__leaflow_p_done=true;
              window.__leaflow_p_val=String(e||'');
            });
            return null;
          }
          if(typeof __leaflow_coerce__==='string')return __leaflow_coerce__;
          if(__leaflow_coerce__.outerHTML)return String(__leaflow_coerce__.outerHTML);
          try{return JSON.stringify(__leaflow_coerce__);}catch(e){return String(__leaflow_coerce__);}
        })()
        """
    }

    @MainActor
    private func evalWithPolling(_ script: String, retry: Int, lastError: Error?) {
        guard !hasResumed, !isFinishing, let wv = webView else { return }
        wv.evaluateJavaScript(script) { [weak self] result, error in
            guard let self, !self.hasResumed, !self.isFinishing else { return }
            if let v = Self.stringifyJS(result) {
                if v.hasPrefix(Self.promiseDoneSentinel) {
                    self.finishWithContent(String(v.dropFirst(Self.promiseDoneSentinel.count)))
                    return
                }
                let trimmed = v.trimmingCharacters(in: .whitespacesAndNewlines)
                // Match upstream BackstageWebView.kt polling semantics: retry on empty / "null" / "undefined"
                let isEmptyPlaceholder = trimmed.isEmpty || trimmed == "null" || trimmed == "undefined"
                if !isEmptyPlaceholder || retry >= Self.maxEvalRetries {
                    self.finishWithContent(v)
                    return
                }
            }
            let err = error ?? lastError
            if retry >= Self.maxEvalRetries {
                self.resumeOnce(throwing: WebViewError.jsExecutionFailed(err?.localizedDescription ?? "js执行超时"))
                return
            }
            let ms = retry < Self.pollIntervalsMs.count ? Self.pollIntervalsMs[retry] : 1000
            self.postFinishTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: ms * 1_000_000)
                guard let self, !Task.isCancelled, !self.hasResumed, !self.isFinishing else { return }
                self.evalWithPolling(script, retry: retry + 1, lastError: err)
            }
        }
    }

    @MainActor
    private func resolveResourceUrl(_ s: String, frameBase: String?) -> String {
        if let u = URL(string: s), u.scheme != nil { return s }
        let base = frameBase.flatMap { URL(string: $0) } ?? webView?.url ?? baseURL
        return URL(string: s, relativeTo: base)?.absoluteURL.absoluteString ?? s
    }

    nonisolated private static func matchesFullPatternAsync(
        _ pattern: String,
        compiled: NSRegularExpression?,
        in text: String
    ) async -> Bool {
        guard !pattern.isEmpty, !text.isEmpty else { return false }
        if let regex = compiled {
            let ns = text as NSString
            let fullRange = NSRange(location: 0, length: ns.length)
            if let match = regex.firstMatch(in: text, options: [], range: fullRange) {
                return match.range.location == 0 && match.range.length == ns.length
            }
            return false
        }
        if #available(iOS 16.0, *) {
            guard let regex = try? Regex(pattern) else { return false }
            return (try? regex.wholeMatch(in: text)) != nil
        }
        // The normal path already uses an anchored Foundation regex. Keep that same
        // full-string behavior on iOS 15 when no precompiled expression was supplied.
        guard let regex = try? NSRegularExpression(pattern: "\\A(?:\(pattern))\\z") else { return false }
        let fullRange = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.firstMatch(in: text, range: fullRange)?.range == fullRange
    }
}

extension BackstageWebView: WKScriptMessageHandler {
    @MainActor func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard !hasResumed, !isFinishing, let pat = sourceRegexPattern,
              let body = message.body as? [String: Any], let raw = body["url"] as? String, !raw.isEmpty else { return }
        let compiled = sourceRegexCompiled
        let frameBase = body["base"] as? String
        let abs = resolveResourceUrl(raw, frameBase: frameBase)
        let id = UUID()
        regexTasks[id] = Task { @MainActor [weak self] in
            defer { self?.regexTasks.removeValue(forKey: id) }
            let rawMatched = await Self.matchesFullPatternAsync(pat, compiled: compiled, in: raw)
            var matched = rawMatched
            if !matched && abs != raw {
                matched = await Self.matchesFullPatternAsync(pat, compiled: compiled, in: abs)
            }
            guard !Task.isCancelled, let self, !self.hasResumed, !self.isFinishing else { return }
            if matched {
                self.finishWithContent(abs)
            }
        }
    }
}

extension BackstageWebView: WKNavigationDelegate {
    @MainActor func webView(_ webView: WKWebView, didReceiveServerRedirectForProvisionalNavigation navigation: WKNavigation!) {
        didObserveServerRedirect = true
    }
    @MainActor func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationResponse: WKNavigationResponse,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationResponsePolicy) -> Void
    ) {
        if navigationResponse.isForMainFrame, let http = navigationResponse.response as? HTTPURLResponse {
            observedStatusCode = http.statusCode
            var hdrs: [String: String] = [:]
            for (k, v) in http.allHeaderFields {
                hdrs[String(describing: k)] = String(describing: v)
            }
            observedResponseHeaders = hdrs
        }
        decisionHandler(.allow)
    }
    @MainActor func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        guard !hasResumed, !isFinishing, activeNavigation != nil, let nav = navigation else { return }
        activeNavigation = nav; postFinishTask?.cancel()
    }
    @MainActor func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        guard !hasResumed, !isFinishing, activeNavigation != nil, let nav = navigation else { return }
        activeNavigation = nav
    }
    @MainActor func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard !hasResumed, !isFinishing, let active = activeNavigation, navigation == nil || navigation === active else { return }
        postFinishTask?.cancel()
        let nanos = UInt64(max(0, delayTimeMillis)) * 1_000_000 + 100_000_000
        postFinishTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: nanos)
            guard let self, !Task.isCancelled else { return }
            self.handlePageFinished()
        }
    }
    @MainActor func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        let ns = error as NSError
        if (ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled) || (activeNavigation != nil && navigation != nil && navigation !== activeNavigation) { return }
        resumeOnce(throwing: error)
    }
    @MainActor func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        self.webView(webView, didFail: navigation, withError: error)
    }
    nonisolated func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        let state = await MainActor.run {
            (self.hasResumed, self.isFinishing, self.overrideUrlRegexPattern, self.overrideUrlRegexCompiled, self.sourceRegexPattern, self.sourceRegexCompiled, action.request.url?.absoluteString ?? "")
        }
        guard !state.0, !state.1, !state.6.isEmpty else { return .allow }
        if let p = state.2, await Self.matchesFullPatternAsync(p, compiled: state.3, in: state.6) {
            await MainActor.run { self.finishWithContent(state.6, preserveOriginalURL: true) }
            return .cancel
        }
        if let p = state.4, await Self.matchesFullPatternAsync(p, compiled: state.5, in: state.6) {
            await MainActor.run { self.finishWithContent(state.6) }
            return .cancel
        }
        return .allow
    }
    nonisolated func webView(_ webView: WKWebView, respondTo challenge: URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        handleTrustAllServerTrustChallenge(challenge)
    }
}

extension BackstageWebView: WKUIDelegate {
    @MainActor func webView(_ w: WKWebView, runJavaScriptAlertPanelWithMessage m: String, initiatedByFrame f: WKFrameInfo, completionHandler: @escaping @MainActor @Sendable () -> Void) { completionHandler() }
    @MainActor func webView(_ w: WKWebView, runJavaScriptConfirmPanelWithMessage m: String, initiatedByFrame f: WKFrameInfo, completionHandler: @escaping @MainActor @Sendable (Bool) -> Void) { completionHandler(false) }
    @MainActor func webView(_ w: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?, initiatedByFrame f: WKFrameInfo, completionHandler: @escaping @MainActor @Sendable (String?) -> Void) {
        if prompt.hasPrefix(Self.consolePrefix) {
            DebugCapture.shared.appendJsLog("[WebView] \(prompt.dropFirst(Self.consolePrefix.count))")
            completionHandler(""); return
        }
        if prompt.hasPrefix(Self.promptPrefix), let eval = webJsBridgeEvaluator {
            let payload = String(prompt.dropFirst(Self.promptPrefix.count))
            let parentTaskId = callerTaskId
            let id = UUID()
            promptTasks[id] = Task { @MainActor [weak self] in
                defer { self?.promptTasks.removeValue(forKey: id) }
                // Propagate `parentTaskId` into reentrant lane so nested WebViews activate
                // `WebViewGate.reentrantGate` & depth limits and inherit outer task cancellation.
                let out = (try? await LegadoIO.runReentrant(parentTaskId: parentTaskId) { eval(payload) }) ?? ""
                completionHandler(Task.isCancelled ? nil : out)
            }
            return
        }
        completionHandler(nil)
    }
    @MainActor func webView(_ w: WKWebView, createWebViewWith cfg: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if action.targetFrame == nil { w.load(action.request) }; return nil
    }
}

enum WebViewError: Error, LocalizedError {
    case invalidUrl, timeout, webViewNotFound, jsExecutionFailed(String)
    var errorDescription: String? {
        switch self {
        case .invalidUrl: "无效的URL"
        case .timeout: "WebView加载超时"
        case .webViewNotFound: "WebView不存在"
        case .jsExecutionFailed(let m): "JS执行失败: \(m)"
        }
    }
}

final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var delegate: WKScriptMessageHandler?
    init(delegate: WKScriptMessageHandler) { self.delegate = delegate }
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) { delegate?.userContentController(c, didReceive: m) }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
