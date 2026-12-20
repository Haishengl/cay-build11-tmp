import SwiftUI
import WebKit

enum SourceBrowserURLRouting {
    static func shouldOpenInHostApp(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        switch scheme {
        case "cay", "yuedu":
            return true
        default:
            return false
        }
    }
}

enum BrowserHostNavigationAction {
    case openInHostApp(URL)
    case toast(String)
}

enum SourceBrowserImportRouting {
    static func importSourceURL(from url: URL) -> URL? {
        guard SourceBrowserURLRouting.shouldOpenInHostApp(url),
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let srcParam = components.queryItems?.first(where: { $0.name == "src" })?.value,
              let srcURL = URL(string: srcParam) else {
            return nil
        }
        return srcURL
    }

    @MainActor
    static func action(for url: URL) async -> BrowserHostNavigationAction {
        guard let srcURL = importSourceURL(from: url) else {
            return .openInHostApp(url)
        }

        guard let result = await SmartImportService.smartImportFromURL(srcURL) else {
            return .toast("无法识别的 JSON 格式")
        }
        return .toast(result.message)
    }
}

// MARK: - JS → UI 交互式浏览器请求
/// 与 Cay 浏览器语义一致：网络 URL 先经 `AnalyzeUrl` 解析请求，
/// 显式 HTML 与 `data:text/html` 作为本地文档直接交给 WebView。
nonisolated struct JSBrowserNavigationRequest: Sendable {
    let url: URL
    let method: String
    let headers: [String: String]
    let body: Data?

    private init(url: URL, method: String, headers: [String: String], body: Data?) {
        self.url = url
        self.method = method
        self.headers = headers
        self.body = body
    }

    init?(request: URLRequest) {
        guard let url = request.url else { return nil }
        self.url = url
        self.method = request.httpMethod ?? "GET"
        self.headers = request.allHTTPHeaderFields ?? [:]
        self.body = request.httpBody
    }

    func makeURLRequest() -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        return request
    }

    static func localDocument() -> JSBrowserNavigationRequest {
        JSBrowserNavigationRequest(
            url: URL(string: "about:blank")!,
            method: "GET",
            headers: [:],
            body: nil
        )
    }
}

nonisolated enum SourceBrowserRequestResolver {
    static func localHTML(fromDataURL ruleURL: String) -> String? {
        guard ruleURL.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("data:text/html"),
              let decoded = DataURLDecoder.decode(ruleURL) else { return nil }
        return String(data: decoded.data, encoding: .utf8)
    }

    static func canResolveBrowserURL(_ ruleURL: String) -> Bool {
        localHTML(fromDataURL: ruleURL) != nil || BrowserHelper.canOpen(ruleURL)
    }

    static func resolve(
        ruleURL: String,
        source: BookSource?,
        runtimeContext: JSBrowserRequest.RuntimeContext? = nil,
        presentationContext: JSBrowserPresentationContext = .automatic
    ) -> JSBrowserNavigationRequest? {
        // presentationContext 由调用方决定弹窗时机，Cay 引擎的 URL 解析不涉及弹窗。
        _ = presentationContext
        let trimmedURL = ruleURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if localHTML(fromDataURL: trimmedURL) != nil { return .localDocument() }
        guard !trimmedURL.isEmpty else { return nil }

        // 主线程不做同步网络操作；Cay 引擎的 URL 解析只做模板渲染，安全且不会阻塞。
        if let resolved = try? CayFetchService.resolveUrl(
            source: source,
            book: runtimeContext?.book,
            chapter: runtimeContext?.chapter,
            ruleUrl: trimmedURL,
            baseUrl: runtimeContext?.baseURL ?? source?.id,
            infoValues: runtimeContext?.variableMap
        ),
           let targetString = resolved.fullUrl ?? resolved.url,
           let targetURL = URL.smart(from: targetString) {
            var request = URLRequest(url: targetURL)
            request.httpMethod = (resolved.method ?? "GET").uppercased()
            for (k, v) in resolved.headers ?? [:] { request.setValue(v, forHTTPHeaderField: k) }
            if request.value(forHTTPHeaderField: "User-Agent") == nil {
                request.setValue(NetworkConstants.fullUserAgent, forHTTPHeaderField: "User-Agent")
            }
            CookiePersistenceService.shared.applyCayRequestCookies(to: &request, source: source, kind: .analyzeUrl)
            if request.httpMethod != "GET", request.httpMethod != "HEAD" {
                if let form = resolved.encodedForm, !form.isEmpty { request.httpBody = Data(form.utf8) }
                else if let body = resolved.body, !body.isEmpty { request.httpBody = Data(body.utf8) }
            }
            return JSBrowserNavigationRequest(request: request)
        }
        // Fallback to direct HTTP(S) URL if AnalyzeUrl threw or on MainThread
        guard let url = URL.smart(from: trimmedURL),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else { return nil }
        var request = URLRequest(url: url)
        request.setValue(NetworkConstants.fullUserAgent, forHTTPHeaderField: "User-Agent")
        CookiePersistenceService.shared.applyCayRequestCookies(to: &request, source: source, kind: .analyzeUrl)
        return JSBrowserNavigationRequest(request: request)
    }

    static func resolveAsync(
        ruleURL: String,
        source: BookSource?,
        runtimeContext: JSBrowserRequest.RuntimeContext? = nil,
        presentationContext: JSBrowserPresentationContext = .automatic
    ) async -> JSBrowserNavigationRequest? {
        let trimmedURL = ruleURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if localHTML(fromDataURL: trimmedURL) != nil { return .localDocument() }
        guard !trimmedURL.isEmpty else { return nil }
        return (try? await CayIO.runReentrant {
            Self.resolve(
                ruleURL: trimmedURL,
                source: source,
                runtimeContext: runtimeContext,
                presentationContext: presentationContext
            )
        }) ?? nil
    }
}

nonisolated enum JSBrowserPresentationContext: String, Sendable {
    case automatic
    case login
    case explore
    case reader
}

/// 当 JS 调用 cay.startBrowserAwait 时，通过通知或全局验证协调器传递此对象给 UI 层
/// UI 展示 WebView，用户交互完毕后恢复阻塞在同步 JS bridge 上的线程
nonisolated final class JSBrowserRequest: Sendable, Identifiable {
    private struct State {
        var result = ""
        var finalURL = ""
        var cookieHeader = ""
        var handled = false
        var completed = false
        var signal: (@Sendable () -> Void)?
        var runtimeContext: RuntimeContext?
    }

    struct RuntimeContext: Sendable {
        var book: Book?
        var chapter: Chapter?
        var variableMap: [String: String]
        let baseURL: String?
        let redirectURL: String?
    }

    let id = UUID()
    let url: String
    let title: String
    let html: String?
    let webJs: String?
    let jsInjection: String?
    let config: String?
    let refetchAfterSuccess: Bool
    let source: BookSource?
    let sourceKey: String?
    let presentationContext: JSBrowserPresentationContext
    let navigationRequest: JSBrowserNavigationRequest?
    private let state = LockedState(State())

    var result: String {
        get { state.withValue { $0.result } }
        set { state.withValue { $0.result = newValue } }
    }

    var finalURL: String {
        get { state.withValue { $0.finalURL } }
        set { state.withValue { $0.finalURL = newValue } }
    }

    var handled: Bool {
        get { state.withValue { $0.handled } }
        set { state.withValue { $0.handled = newValue } }
    }

    var runtimeContext: RuntimeContext? {
        get { state.withValue { $0.runtimeContext } }
        set { state.withValue { $0.runtimeContext = newValue } }
    }

    nonisolated init(
        url: String,
        title: String,
        html: String? = nil,
        webJs: String? = nil,
        jsInjection: String? = nil,
        config: String? = nil,
        refetchAfterSuccess: Bool = true,
        source: BookSource? = nil,
        sourceKey: String? = nil,
        presentationContext: JSBrowserPresentationContext = .automatic,
        runtimeContext: RuntimeContext? = nil,
        navigationRequest: JSBrowserNavigationRequest? = nil
    ) {
        let resolvedHTML = (html?.isEmpty == false ? html : nil)
            ?? SourceBrowserRequestResolver.localHTML(fromDataURL: url)
        self.url = url
        self.title = title
        self.html = resolvedHTML
        self.webJs = webJs
        self.jsInjection = jsInjection
        self.config = config
        self.refetchAfterSuccess = refetchAfterSuccess
        self.source = source
        self.sourceKey = sourceKey ?? source?.id
        self.presentationContext = presentationContext
        self.navigationRequest = navigationRequest ?? (resolvedHTML == nil ? nil : .localDocument())
        state.withValue { state in
            state.finalURL = url
            state.runtimeContext = runtimeContext
            if let resolvedHTML {
                state.result = resolvedHTML
            }
        }
    }

    func tryHandle(sourceKey expectedSourceKey: String, presentationContext expectedContext: JSBrowserPresentationContext) -> Bool {
        guard sourceKey == nil || sourceKey == expectedSourceKey else { return false }
        guard presentationContext == expectedContext else { return false }
        return state.withValue { state in
            guard !state.handled else { return false }
            state.handled = true
            return true
        }
    }

    /// 由全局验证弹窗抢占未认领的浏览器请求，保证同一请求不会被重复弹出
    func tryClaimGlobally() -> Bool {
        state.withValue { state in
            guard !state.handled else { return false }
            state.handled = true
            return true
        }
    }

    func waitForCompletion(timeout: TimeInterval) -> String {
        waitForBrowserResult(timeout: timeout).body
    }

    func waitForBrowserResult(timeout: TimeInterval) -> VerificationBrowserResult {
        _ = CayIO.wait(timeout: timeout) { signal in
            let shouldSignalImmediately = state.withValue { state in
                if state.completed { return true }
                state.signal = signal
                return false
            }
            if shouldSignalImmediately {
                signal()
            }
        }
        return state.withValue { state in
            state.signal = nil
            let resolvedURL = state.finalURL.isEmpty ? self.url : state.finalURL
            return VerificationBrowserResult(url: resolvedURL, body: state.result, cookieHeader: state.cookieHeader)
        }
    }

    func complete(result: String? = nil, finalURL: String? = nil, cookieHeader: String? = nil) {
        let signal = state.withValue { state -> (@Sendable () -> Void)? in
            if let result { state.result = result }
            if let finalURL, !finalURL.isEmpty { state.finalURL = finalURL }
            if let cookieHeader, !cookieHeader.isEmpty { state.cookieHeader = cookieHeader }
            state.completed = true
            let signal = state.signal
            state.signal = nil
            return signal
        }
        signal?()
    }

    @MainActor private weak var attachedWebView: WKWebView?

    @MainActor
    func attachWebView(_ webView: WKWebView) {
        self.attachedWebView = webView
    }

    /// Resolves `navigationRequest` uniformly for ALL presentation contexts (`.automatic`, `.login`, `.explore`, `.reader`).
    func resolvedNavigationRequest(fallbackSource: BookSource? = nil) -> JSBrowserNavigationRequest? {
        if let nav = navigationRequest { return nav }
        return SourceBrowserRequestResolver.resolve(
            ruleURL: url,
            source: source ?? fallbackSource,
            runtimeContext: runtimeContext,
            presentationContext: presentationContext
        )
    }

    /// Flushes `WKWebView` cookies + `document.cookie` into Cay `CayCookieStore` BEFORE
    /// resuming any waiting Java `startBrowserAwait` / `refetchAfterSuccess` thread.
    @MainActor
    func flushCookiesAndComplete(fallbackURL: URL? = nil, result: String? = nil, finalURL: String? = nil) async {
        if let webView = attachedWebView {
            let fallback = fallbackURL ?? navigationRequest?.url ?? URL.smart(from: url) ?? URL(string: "about:blank")!
            let mergedCookies = await CookiePersistenceService.shared.persistWebViewCookies(
                webView: webView,
                pageURL: webView.url ?? fallback,
                sourceKey: source?.id
            )
            complete(result: result, finalURL: finalURL ?? webView.url?.absoluteString, cookieHeader: mergedCookies)
        } else {
            complete(result: result, finalURL: finalURL)
        }
    }
}

// MARK: - 交互式浏览器 WebView（用于 cay.startBrowserAwait 打开的页面）
struct InteractiveBrowserWebView: UIViewRepresentable {
    let source: BookSource
    let navigationRequest: JSBrowserNavigationRequest
    var request: JSBrowserRequest? = nil
    var runtimeContext: JSBrowserRequest.RuntimeContext? = nil
    var presentationContext: JSBrowserPresentationContext = .automatic
    var html: String?
    var webJs: String?
    var backgroundColor: UIColor = .systemBackground
    var onCookiesCaptured: ((String) -> Void)?
    var onHTMLCaptured: ((String) -> Void)?
    var onHostAppNavigation: ((URL) -> Void)?
    var onEdgeSwipeDismiss: (() -> Void)?
    var onCloudflareStateChanged: ((Bool) -> Void)?
    var onPageTitleChanged: ((String) -> Void)?
    var onWebViewReady: ((WKWebView) -> Void)?
    var onRequestClose: (() -> Void)?

    func makeCoordinator() -> Coordinator {
        Coordinator(
            source: source,
            targetURL: navigationRequest.url,
            request: request,
            runtimeContext: runtimeContext,
            presentationContext: presentationContext,
            onCookiesCaptured: onCookiesCaptured,
            onHTMLCaptured: onHTMLCaptured,
            onHostAppNavigation: onHostAppNavigation,
            onEdgeSwipeDismiss: onEdgeSwipeDismiss,
            onCloudflareStateChanged: onCloudflareStateChanged,
            onPageTitleChanged: onPageTitleChanged,
            onRequestClose: onRequestClose
        )
    }
    
    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        // 同源共享持久化 WKWebsiteDataStore（保留 localStorage / IndexedDB / WAF 令牌），跨源完全隔离
        config.websiteDataStore = WebViewDataStoreRegistry.dataStore(forSourceUrl: source.id)
        let prefs = WKWebpagePreferences()
        prefs.allowsContentJavaScript = true
        config.defaultWebpagePreferences = prefs
        // Match upstream WebViewActivity.kt:114: open WebJsSession asynchronously off MainThread before loading
        let needsWebJsSession = (html?.isEmpty == false) || (request?.jsInjection?.isEmpty == false)
        if let webJs, !webJs.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            config.userContentController.addUserScript(WKUserScript(
                source: webJs,
                injectionTime: .atDocumentEnd,
                forMainFrameOnly: true
            ))
        }
        config.userContentController.add(WeakScriptMessageHandler(delegate: context.coordinator), name: InteractiveBrowserWebView.Coordinator.htmlCaptureHandlerName)
        config.userContentController.addUserScript(WKUserScript(
            source: Self.htmlCaptureScript,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true
        ))
        
        let cookies = CookiePersistenceService.shared.httpCookies(for: navigationRequest.url, source: source)
        let store = config.websiteDataStore.httpCookieStore
        
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = onEdgeSwipeDismiss == nil
        if onEdgeSwipeDismiss != nil {
            for edge: UIRectEdge in [.left, .right] {
                let gesture = UIScreenEdgePanGestureRecognizer(
                    target: context.coordinator,
                    action: #selector(Coordinator.handleEdgeSwipe(_:))
                )
                gesture.edges = edge
                gesture.delegate = context.coordinator
                gesture.cancelsTouchesInView = true
                webView.addGestureRecognizer(gesture)
            }
        }
        applyBackground(to: webView)
        
        let explicitUA = navigationRequest.headers.first {
            $0.key.caseInsensitiveCompare("User-Agent") == .orderedSame
        }?.value
        webView.customUserAgent = (explicitUA?.isEmpty == false) ? explicitUA! : NetworkConstants.fullUserAgent
        
        var request = navigationRequest.makeURLRequest()
        // 关键：直接在 URLRequest 上设置 Cookie 头，并在 cookieStore 写完后再开始 load
        if !cookies.isEmpty {
            let cookieStr = cookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
            let mergedCookie = CookiePersistenceService.mergeCookieStrings([
                request.value(forHTTPHeaderField: "Cookie") ?? "",
                cookieStr
            ])
            request.setValue(mergedCookie, forHTTPHeaderField: "Cookie")
            context.coordinator.collectedCookies = cookies
        }
        
        let finalRequest = request
        let htmlToLoad = html
        let navURL = navigationRequest.url
        let sourceSnapshot = source
        let bookSnapshot = runtimeContext?.book
        let chapterSnapshot = runtimeContext?.chapter
        let baseUrlSnapshot = runtimeContext?.baseURL ?? navigationRequest.url.absoluteString
        let explicitJsInjection = self.request?.jsInjection
        let coordinator = context.coordinator
        coordinator.setupTask = Task { @MainActor [weak coordinator, weak webView] in
            guard let coordinator, let webView, !Task.isCancelled else { return }
            if needsWebJsSession {
                let openCancelled = LockedState(false)
                let sessionInfo = await withTaskCancellationHandler {
                    await CayWebJsSession.open(
                        source: sourceSnapshot,
                        book: bookSnapshot,
                        chapter: chapterSnapshot,
                        baseUrl: baseUrlSnapshot,
                        content: htmlToLoad
                    )
                } onCancel: {
                    openCancelled.value = true
                }
                if Task.isCancelled {
                    CayWebJsSession.close(sessionId: sessionInfo.sessionId, syncBook: bookSnapshot)
                    return
                }
                coordinator.webJsSessionId = sessionInfo.sessionId
                let effectiveInjection = (explicitJsInjection?.isEmpty == false ? explicitJsInjection : nil)
                    ?? sessionInfo.jsInjection
                let bridgeCfg: BackstageWebView.WebJsBridgeConfig? = effectiveInjection.isEmpty
                    ? nil
                    : BackstageWebView.WebJsBridgeConfig(
                        upstreamInjection: effectiveInjection,
                        nameCay: sessionInfo.nameCay,
                        nameSource: sessionInfo.nameSource,
                        nameCache: sessionInfo.nameCache,
                        resultFn: sessionInfo.resultFn
                    )
                webView.configuration.userContentController.addUserScript(WKUserScript(
                    source: BackstageWebView.makeUpstreamWebJsHostShim(ruleResultJson: nil, config: bridgeCfg),
                    injectionTime: .atDocumentStart,
                    forMainFrameOnly: true
                ))
            }
            guard !Task.isCancelled else { return }
            await CookiePersistenceService.shared.awaitPendingCookieSyncs()
            guard !Task.isCancelled else { return }
            for cookie in cookies {
                await store.setCookie(cookie)
            }
            guard !Task.isCancelled else { return }
            if let htmlToLoad, !htmlToLoad.isEmpty {
                let scheme = navURL.scheme?.lowercased()
                let baseURL = scheme == "data" || scheme == "about" ? nil : navURL
                webView.loadHTMLString(htmlToLoad, baseURL: baseURL)
            } else {
                webView.load(finalRequest)
            }
        }
        onWebViewReady?(webView)
        return webView
    }

    private func applyBackground(to webView: WKWebView) {
        webView.isOpaque = false
        webView.backgroundColor = backgroundColor
        webView.scrollView.backgroundColor = backgroundColor
        webView.underPageBackgroundColor = backgroundColor
    }

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        coordinator.cancelPendingTasks()
        coordinator.saveCookies(from: uiView)
        uiView.stopLoading()
        uiView.navigationDelegate = nil
        uiView.uiDelegate = nil
        uiView.configuration.userContentController.removeScriptMessageHandler(forName: Coordinator.htmlCaptureHandlerName)
    }

    private static let htmlCaptureScript = """
    (function() {
        if (window.__cayHTMLCaptureInstalled) return;
        window.__cayHTMLCaptureInstalled = true;
        var pending = false;
        function captureSoon(delay) {
            if (pending) return;
            pending = true;
            setTimeout(function() {
                pending = false;
                try {
                    window.webkit.messageHandlers.cayHTMLCapture.postMessage(document.documentElement.outerHTML || '');
                } catch (e) {}
            }, delay || 0);
        }
        document.addEventListener('input', function() { captureSoon(50); }, true);
        document.addEventListener('change', function() { captureSoon(50); }, true);
        document.addEventListener('click', function() { captureSoon(120); }, true);
        if (window.MutationObserver && document.documentElement) {
            new MutationObserver(function() { captureSoon(500); }).observe(document.documentElement, {
                childList: true,
                subtree: true
            });
        }
        captureSoon(0);
    })();
    """

    /// 从 Cay `CayCookieStore` 单一真相源收集目标 URL 的 Cookie（零 `HTTPCookieStorage.shared` 兜底）
    private static func collectCookies(for url: URL, source: BookSource) -> [HTTPCookie] {
        CookiePersistenceService.shared.httpCookies(for: url, source: source)
    }
    
    func updateUIView(_ uiView: WKWebView, context: Context) {
        applyBackground(to: uiView)
    }
    
    class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler, WKUIDelegate, UIGestureRecognizerDelegate {
        static let htmlCaptureHandlerName = "cayHTMLCapture"
        var webJsSessionId: String?
        @MainActor var setupTask: Task<Void, Never>?
        @MainActor private var promptBridgeTasks: [UUID: (task: Task<Void, Never>, complete: @MainActor (String?) -> Void)] = [:]

        @MainActor
        func cancelPendingTasks() {
            setupTask?.cancel()
            setupTask = nil
            let pending = promptBridgeTasks
            promptBridgeTasks.removeAll()
            for (_, entry) in pending {
                entry.task.cancel()
                entry.complete("")
            }
        }

        deinit {
            if let sid = webJsSessionId {
                let bookToSync = initialRuntimeContext?.book
                CayWebJsSession.close(sessionId: sid, syncBook: bookToSync)
            }
        }

        let source: BookSource
        let targetURL: URL
        let request: JSBrowserRequest?
        let initialRuntimeContext: JSBrowserRequest.RuntimeContext?
        let presentationContext: JSBrowserPresentationContext
        var collectedCookies: [HTTPCookie] = []
        private var bridgeCallCount = 0
        var onCookiesCaptured: ((String) -> Void)?
        var onHTMLCaptured: ((String) -> Void)?
        var onHostAppNavigation: ((URL) -> Void)?
        var onEdgeSwipeDismiss: (() -> Void)?
        var onCloudflareStateChanged: ((Bool) -> Void)?
        var onPageTitleChanged: ((String) -> Void)?
        var onRequestClose: (() -> Void)?
        private weak var edgeSwipePresentationView: UIView?
        private var edgeSwipeInitialCenter = CGPoint.zero
        private var edgeSwipeAnimator: UIViewPropertyAnimator?
        
        init(
            source: BookSource,
            targetURL: URL,
            request: JSBrowserRequest?,
            runtimeContext: JSBrowserRequest.RuntimeContext?,
            presentationContext: JSBrowserPresentationContext,
            onCookiesCaptured: ((String) -> Void)?,
            onHTMLCaptured: ((String) -> Void)?,
            onHostAppNavigation: ((URL) -> Void)?,
            onEdgeSwipeDismiss: (() -> Void)? = nil,
            onCloudflareStateChanged: ((Bool) -> Void)? = nil,
            onPageTitleChanged: ((String) -> Void)? = nil,
            onRequestClose: (() -> Void)? = nil
        ) {
            self.source = source
            self.targetURL = targetURL
            self.request = request
            self.initialRuntimeContext = runtimeContext
            self.presentationContext = presentationContext
            self.onCookiesCaptured = onCookiesCaptured
            self.onHTMLCaptured = onHTMLCaptured
            self.onHostAppNavigation = onHostAppNavigation
            self.onEdgeSwipeDismiss = onEdgeSwipeDismiss
            self.onCloudflareStateChanged = onCloudflareStateChanged
            self.onPageTitleChanged = onPageTitleChanged
            self.onRequestClose = onRequestClose
        }

        private var currentRuntimeContext: JSBrowserRequest.RuntimeContext? {
            request?.runtimeContext ?? initialRuntimeContext
        }

        static func shouldDismissEdgeSwipe(
            edge: UIRectEdge,
            translationX: CGFloat,
            velocityX: CGFloat,
            viewWidth: CGFloat
        ) -> Bool {
            let requiredDistance = min(max(viewWidth * 0.18, 48), 96)
            let hasEnoughMotion = abs(translationX) >= requiredDistance || abs(velocityX) >= 500
            guard hasEnoughMotion else { return false }
            if edge == .left {
                return translationX > 0 && velocityX >= 0
            }
            if edge == .right {
                return translationX < 0 && velocityX <= 0
            }
            return false
        }

        static func edgeSwipeOffset(
            edge: UIRectEdge,
            translationX: CGFloat,
            viewWidth: CGFloat
        ) -> CGFloat {
            let width = max(viewWidth, 0)
            if edge == .left {
                return min(max(translationX, 0), width)
            }
            if edge == .right {
                return max(min(translationX, 0), -width)
            }
            return 0
        }

        static func edgeSwipeProgress(
            edge: UIRectEdge,
            translationX: CGFloat,
            viewWidth: CGFloat
        ) -> CGFloat {
            guard viewWidth > 0 else { return 0 }
            return abs(edgeSwipeOffset(
                edge: edge,
                translationX: translationX,
                viewWidth: viewWidth
            )) / viewWidth
        }

        @objc func handleEdgeSwipe(_ gesture: UIScreenEdgePanGestureRecognizer) {
            guard let sourceView = gesture.view else { return }
            let translationX = gesture.translation(in: sourceView).x
            let velocityX = gesture.velocity(in: sourceView).x

            switch gesture.state {
            case .began:
                guard edgeSwipeAnimator == nil,
                      let presentationView = Self.edgeSwipeContainer(startingAt: sourceView) else { return }
                beginEdgeSwipe(presentationView: presentationView, edge: gesture.edges)

            case .changed:
                guard let presentationView = edgeSwipePresentationView,
                      let animator = edgeSwipeAnimator else { return }
                animator.fractionComplete = Self.edgeSwipeProgress(
                    edge: gesture.edges,
                    translationX: translationX,
                    viewWidth: presentationView.bounds.width
                )

            case .ended:
                guard let presentationView = edgeSwipePresentationView else { return }
                let shouldDismiss = Self.shouldDismissEdgeSwipe(
                    edge: gesture.edges,
                    translationX: translationX,
                    velocityX: velocityX,
                    viewWidth: presentationView.bounds.width
                )
                finishEdgeSwipe(shouldDismiss: shouldDismiss)

            case .cancelled, .failed:
                finishEdgeSwipe(shouldDismiss: false)

            default:
                break
            }
        }

        static func edgeSwipeContainer(startingAt view: UIView) -> UIView? {
            guard let window = view.window,
                  let rootViewController = window.rootViewController else { return nil }

            var matchedView: UIView?
            var visited = Set<ObjectIdentifier>()

            func visit(_ viewController: UIViewController) {
                guard visited.insert(ObjectIdentifier(viewController)).inserted else { return }

                if let presentedView = viewController.presentationController?.presentedView,
                   presentedView.window === window,
                   view.isDescendant(of: presentedView) {
                    matchedView = presentedView
                }

                viewController.children.forEach(visit)
                if let presentedViewController = viewController.presentedViewController {
                    visit(presentedViewController)
                }
            }

            visit(rootViewController)
            return matchedView
        }

        private func beginEdgeSwipe(
            presentationView: UIView,
            edge: UIRectEdge
        ) {
            edgeSwipePresentationView = presentationView
            edgeSwipeInitialCenter = presentationView.center
            let direction: CGFloat = edge == .left ? 1 : -1
            let destination = direction * max(presentationView.bounds.width, 1)

            let animator = UIViewPropertyAnimator(duration: 0.35, curve: .linear) {
                presentationView.center = CGPoint(
                    x: self.edgeSwipeInitialCenter.x + destination,
                    y: self.edgeSwipeInitialCenter.y
                )
            }
            animator.scrubsLinearly = true
            edgeSwipeAnimator = animator
        }

        private func finishEdgeSwipe(shouldDismiss: Bool) {
            guard let presentationView = edgeSwipePresentationView,
                  let animator = edgeSwipeAnimator else { return }
            let initialCenter = edgeSwipeInitialCenter

            if animator.state == .inactive && !shouldDismiss {
                presentationView.center = initialCenter
                edgeSwipeAnimator = nil
                edgeSwipePresentationView = nil
                return
            }
            if animator.state == .inactive {
                animator.fractionComplete = 0.001
            }

            animator.addCompletion { [weak self, weak presentationView] position in
                guard let self else { return }
                let didDismiss = shouldDismiss && position == .end
                if !didDismiss {
                    presentationView?.center = initialCenter
                }
                self.edgeSwipeAnimator = nil
                self.edgeSwipePresentationView = nil
                if didDismiss {
                    self.onEdgeSwipeDismiss?()
                }
            }

            animator.isReversed = !shouldDismiss
            if shouldDismiss {
                animator.continueAnimation(
                    withTimingParameters: UICubicTimingParameters(animationCurve: .easeOut),
                    durationFactor: 0.35
                )
            } else {
                animator.continueAnimation(
                    withTimingParameters: UISpringTimingParameters(dampingRatio: 0.86),
                    durationFactor: 0.9
                )
            }
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let gesture = gestureRecognizer as? UIScreenEdgePanGestureRecognizer,
                  let view = gesture.view else {
                return true
            }
            guard edgeSwipeAnimator == nil else { return false }
            let velocity = gesture.velocity(in: view)
            guard abs(velocity.x) > abs(velocity.y) else { return false }
            if gesture.edges == .left { return velocity.x > 0 }
            if gesture.edges == .right { return velocity.x < 0 }
            return false
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            Logger.debug(
                "[InteractiveBrowser] didStart url=\(webView.url?.absoluteString ?? targetURL.absoluteString)",
                module: .sourceParser
            )
            saveCookies(from: webView)
        }

        func webView(_ webView: WKWebView, didReceiveServerRedirectForProvisionalNavigation navigation: WKNavigation!) {
            Logger.info(
                "[InteractiveBrowser] redirect current=\(webView.url?.absoluteString ?? "") target=\(targetURL.absoluteString)",
                module: .sourceParser
            )
        }
        
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            if let currentUrl = webView.url?.absoluteString,
               let scheme = webView.url?.scheme?.lowercased(),
               scheme == "http" || scheme == "https" {
                request?.finalURL = currentUrl
            }
            if let pageTitle = webView.title?.trimmingCharacters(in: .whitespacesAndNewlines),
               !pageTitle.isEmpty {
                onPageTitleChanged?(pageTitle)
            }
            saveCookies(from: webView)
            captureHTML(from: webView)
            checkCloudflareChallenge(in: webView)
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let url = navigationAction.request.url else { return .allow }
            let isMainFrame = navigationAction.targetFrame?.isMainFrame ?? false
            Logger.debug(
                "[InteractiveBrowser] navAction type=\(navigationAction.navigationType.rawValue) mainFrame=\(isMainFrame ? 1 : 0) method=\(navigationAction.request.httpMethod ?? "GET") url=\(url.absoluteString)",
                module: .sourceParser
            )
            if SourceBrowserURLRouting.shouldOpenInHostApp(url) {
                Logger.info(
                    "[InteractiveBrowser] handoff-to-host-app url=\(url.absoluteString)",
                    module: .sourceParser
                )
                await MainActor.run {
                    self.onHostAppNavigation?(url)
                }
                return .cancel
            }
            return .allow
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse) async -> WKNavigationResponsePolicy {
            if let http = navigationResponse.response as? HTTPURLResponse {
                if (200...399).contains(http.statusCode) {
                    Logger.debug(
                        "[InteractiveBrowser] navResponse status=\(http.statusCode) mainFrame=\(navigationResponse.isForMainFrame ? 1 : 0) mime=\(http.mimeType ?? "") url=\(http.url?.absoluteString ?? "")",
                        module: .sourceParser
                    )
                } else {
                    Logger.warning(
                        "[InteractiveBrowser] navResponse status=\(http.statusCode) mainFrame=\(navigationResponse.isForMainFrame ? 1 : 0) mime=\(http.mimeType ?? "") url=\(http.url?.absoluteString ?? "")",
                        module: .sourceParser
                    )
                }
            } else {
                Logger.debug(
                    "[InteractiveBrowser] navResponse nonHTTP url=\(navigationResponse.response.url?.absoluteString ?? "")",
                    module: .sourceParser
                )
            }
            return .allow
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            Logger.warning(
                "[InteractiveBrowser] didFail url=\(webView.url?.absoluteString ?? targetURL.absoluteString) error=\(error.localizedDescription)",
                module: .sourceParser
            )
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            Logger.warning(
                "[InteractiveBrowser] didFailProvisional url=\(webView.url?.absoluteString ?? targetURL.absoluteString) error=\(error.localizedDescription)",
                module: .sourceParser
            )
        }
        
        func webView(_ webView: WKWebView, respondTo challenge: URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
            handleTrustAllServerTrustChallenge(challenge)
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.name == Self.htmlCaptureHandlerName,
                  let html = message.body as? String else { return }
            Logger.debug(
                "[InteractiveBrowser] htmlCapture chars=\(html.count)",
                module: .sourceParser
            )
            onHTMLCaptured?(html)
        }

        @MainActor
        func webView(
            _ webView: WKWebView,
            runJavaScriptAlertPanelWithMessage message: String,
            initiatedByFrame frame: WKFrameInfo,
            completionHandler: @escaping @MainActor @Sendable () -> Void
        ) {
            let guardBox = WKAlertCompletionGuard { completionHandler() }
            guard let presenter = GlobalSourceVerificationPresenter.topmostPresentingViewController(),
                  presenter.presentedViewController == nil,
                  !presenter.isBeingDismissed else {
                guardBox.completeOnce()
                return
            }
            let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
            objc_setAssociatedObject(alert, &Self.alertGuardAssocKey, guardBox, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            alert.addAction(UIAlertAction(title: "确定", style: .default) { _ in
                guardBox.completeOnce()
            })
            presenter.present(alert, animated: true)
        }

        @MainActor
        func webView(
            _ webView: WKWebView,
            runJavaScriptConfirmPanelWithMessage message: String,
            initiatedByFrame frame: WKFrameInfo,
            completionHandler: @escaping @MainActor @Sendable (Bool) -> Void
        ) {
            let guardBox = WKConfirmCompletionGuard(defaultValue: false, completion: completionHandler)
            guard let presenter = GlobalSourceVerificationPresenter.topmostPresentingViewController(),
                  presenter.presentedViewController == nil,
                  !presenter.isBeingDismissed else {
                guardBox.completeOnce(false)
                return
            }
            let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
            objc_setAssociatedObject(alert, &Self.alertGuardAssocKey, guardBox, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            alert.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in
                guardBox.completeOnce(false)
            })
            alert.addAction(UIAlertAction(title: "确定", style: .default) { _ in
                guardBox.completeOnce(true)
            })
            presenter.present(alert, animated: true)
        }

        @MainActor
        func webView(
            _ webView: WKWebView,
            runJavaScriptTextInputPanelWithPrompt prompt: String,
            defaultText: String?,
            initiatedByFrame frame: WKFrameInfo,
            completionHandler: @escaping @MainActor @Sendable (String?) -> Void
        ) {
            let consolePrefix = CayStoragePaths.bridgeConsolePromptPrefix
            let bridgePrefix = CayStoragePaths.bridgeEvalPromptPrefix
            if prompt.hasPrefix(consolePrefix) {
                DebugCapture.shared.appendJsLog("[InteractiveWebView] \(prompt.dropFirst(consolePrefix.count))")
                completionHandler("")
                return
            }
            if prompt.hasPrefix(bridgePrefix) {
                let rawPayload = String(prompt.dropFirst(bridgePrefix.count))
                let sid = webJsSessionId
                let src = source
                let ctx = currentRuntimeContext
                let base = ctx?.baseURL ?? targetURL.absoluteString
                let callId = UUID()
                let completedOnce = LockedState(false)
                let safeComplete: @MainActor (String?) -> Void = { value in
                    if completedOnce.withValue({ done in guard !done else { return false }; done = true; return true }) {
                        completionHandler(value)
                    }
                }
                let task = Task { @MainActor [weak self] in
                    let out = await CayWebJsSession.invoke(
                        rawPayload: rawPayload, sessionId: sid,
                        source: src, book: ctx?.book, chapter: ctx?.chapter, baseUrl: base
                    )
                    self?.promptBridgeTasks.removeValue(forKey: callId)
                    safeComplete(out)
                }
                promptBridgeTasks[callId] = (task, safeComplete)
                return
            }
            let promptGuard = WKPromptCompletionGuard(defaultValue: nil, completion: completionHandler)
            guard let presenter = GlobalSourceVerificationPresenter.topmostPresentingViewController(),
                  presenter.presentedViewController == nil,
                  !presenter.isBeingDismissed else {
                promptGuard.completeOnce(nil)
                return
            }
            let alert = UIAlertController(title: nil, message: prompt, preferredStyle: .alert)
            objc_setAssociatedObject(alert, &Self.alertGuardAssocKey, promptGuard, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            alert.addTextField { textField in textField.text = defaultText }
            alert.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in promptGuard.completeOnce(nil) })
            alert.addAction(UIAlertAction(title: "确定", style: .default) { _ in promptGuard.completeOnce(alert.textFields?.first?.text) })
            presenter.present(alert, animated: true)
        }

        private nonisolated(unsafe) static var alertGuardAssocKey: UInt8 = 0

        @MainActor
        private final class WKAlertCompletionGuard {
            private var completion: (@MainActor @Sendable () -> Void)?
            init(_ completion: @escaping @MainActor @Sendable () -> Void) { self.completion = completion }
            func completeOnce() {
                let cb = completion
                completion = nil
                cb?()
            }
            isolated deinit { completeOnce() }
        }

        @MainActor
        private final class WKConfirmCompletionGuard {
            private let defaultValue: Bool
            private var completion: (@MainActor @Sendable (Bool) -> Void)?
            init(defaultValue: Bool, completion: @escaping @MainActor @Sendable (Bool) -> Void) {
                self.defaultValue = defaultValue
                self.completion = completion
            }
            func completeOnce(_ value: Bool) {
                let cb = completion
                completion = nil
                cb?(value)
            }
            isolated deinit { completeOnce(defaultValue) }
        }

        @MainActor
        private final class WKPromptCompletionGuard {
            private let defaultValue: String?
            private var completion: (@MainActor @Sendable (String?) -> Void)?
            init(defaultValue: String?, completion: @escaping @MainActor @Sendable (String?) -> Void) {
                self.defaultValue = defaultValue
                self.completion = completion
            }
            func completeOnce(_ value: String?) {
                let cb = completion
                completion = nil
                cb?(value)
            }
            isolated deinit { completeOnce(defaultValue) }
        }

        @MainActor
        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            if navigationAction.targetFrame == nil {
                webView.load(navigationAction.request)
            }
            return nil
        }

        @MainActor
        func webViewDidClose(_ webView: WKWebView) {
            onRequestClose?()
        }

        /// 检测 Cloudflare 人机验证页状态（对齐 Cay `WebViewActivity.kt:466-474`）
        private func checkCloudflareChallenge(in webView: WKWebView) {
            guard onCloudflareStateChanged != nil else { return }
            webView.evaluateJavaScript("!!window._cf_chl_opt") { [weak self] result, _ in
                let isChecking = (result as? Bool) ?? ((result as? NSNumber)?.boolValue ?? false)
                self?.onCloudflareStateChanged?(isChecking)
            }
        }

        private func captureHTML(from webView: WKWebView) {
            webView.evaluateJavaScript("document.documentElement.outerHTML") { [weak self] result, _ in
                if let html = result as? String {
                    self?.onHTMLCaptured?(html)
                }
            }
        }

        func saveCookies(from webView: WKWebView) {
            Task { @MainActor [weak self] in
                guard let self else { return }
                let pageURL = webView.url ?? self.targetURL
                let merged = await CookiePersistenceService.shared.persistWebViewCookies(
                    webView: webView,
                    pageURL: pageURL,
                    sourceKey: self.source.id
                )
                if !merged.isEmpty {
                    self.onCookiesCaptured?(merged)
                }
            }
        }
    }
}

