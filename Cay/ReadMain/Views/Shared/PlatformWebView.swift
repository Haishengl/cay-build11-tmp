import SwiftUI
import WebKit

/// Single unified interactive WKWebView platform primitive replacing duplicated LoginWebView & PayActionWebView.
/// Always uses per-source isolated `WebViewDataStoreRegistry`, domain-filtered cookie persistence,
/// `TrustAllCertsDelegate`, and `WKUIDelegate` (alert/confirm/prompt/window.open/window.close).
struct PlatformWebView: UIViewRepresentable {
    let url: URL
    let sourceUrl: String?
    let source: BookSource?
    let loginTarget: CayLoginTarget?
    let headerMap: [String: String]
    let resolveDynamicHeaders: Bool
    @Binding var shouldReload: Bool
    let onCookieObserved: ((String) -> Void)?
    let onConfirmReloadFinished: (() -> Void)?
    let onRequestClose: (() -> Void)?

    init(
        url: URL,
        source: BookSource? = nil,
        loginTarget: CayLoginTarget? = nil,
        headerMap: [String: String] = [:],
        resolveDynamicHeaders: Bool = false,
        shouldReload: Binding<Bool> = .constant(false),
        onCookieObserved: ((String) -> Void)? = nil,
        onConfirmReloadFinished: (() -> Void)? = nil,
        onRequestClose: (() -> Void)? = nil
    ) {
        self.url = url
        self.source = source ?? loginTarget?.bookSourceForPlatformHost
        self.sourceUrl = source?.id ?? loginTarget?.bookSourceForPlatformHost.id ?? url.absoluteString
        self.loginTarget = loginTarget
        self.headerMap = headerMap
        self.resolveDynamicHeaders = resolveDynamicHeaders
        self._shouldReload = shouldReload
        self.onCookieObserved = onCookieObserved
        self.onConfirmReloadFinished = onConfirmReloadFinished
        self.onRequestClose = onRequestClose
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = WebViewDataStoreRegistry.dataStore(forSourceUrl: sourceUrl)
        config.allowsInlineMediaPlayback = true
        let prefs = WKWebpagePreferences()
        prefs.allowsContentJavaScript = true
        config.defaultWebpagePreferences = prefs

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        context.coordinator.observedWebView = webView
        config.websiteDataStore.httpCookieStore.add(context.coordinator)

        let targetURL = url
        let currentSource = source
        let initialHeaders = headerMap
        let needResolve = resolveDynamicHeaders

        context.coordinator.loadTask = Task { @MainActor in
            var effectiveHeaders = initialHeaders
            if needResolve, let currentSource {
                for (k, v) in currentSource.headers ?? [:] where effectiveHeaders[k] == nil {
                    effectiveHeaders[k] = v
                }
            }
            guard !Task.isCancelled else { return }

            let ua = effectiveHeaders.first { $0.key.caseInsensitiveCompare("User-Agent") == .orderedSame }?.value
            webView.customUserAgent = (ua?.isEmpty == false) ? ua! : NetworkConstants.fullUserAgent

            var request = URLRequest(url: targetURL)
            for (k, v) in effectiveHeaders where k.caseInsensitiveCompare("Cookie") != .orderedSame {
                request.setValue(v, forHTTPHeaderField: k)
            }

            await CookiePersistenceService.shared.awaitPendingCookieSyncs()
            let cookies = CookiePersistenceService.shared.httpCookies(for: targetURL, source: currentSource)
            if !cookies.isEmpty {
                request.setValue(cookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; "), forHTTPHeaderField: "Cookie")
                for cookie in cookies {
                    await config.websiteDataStore.httpCookieStore.setCookie(cookie)
                }
            }
            guard !Task.isCancelled else { return }
            webView.load(request)
        }
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        if shouldReload {
            context.coordinator.isConfirming = true
            let reloadURL = webView.url ?? url
            var request = URLRequest(url: reloadURL)
            for (k, v) in headerMap where k.caseInsensitiveCompare("Cookie") != .orderedSame {
                request.setValue(v, forHTTPHeaderField: k)
            }
            webView.load(request)
            DispatchQueue.main.async { shouldReload = false }
        }
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        coordinator.loadTask?.cancel()
        coordinator.loadTask = nil
        coordinator.captureCookies(from: webView)
        webView.configuration.websiteDataStore.httpCookieStore.remove(coordinator)
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKHTTPCookieStoreObserver {
        let parent: PlatformWebView
        var isConfirming = false
        weak var observedWebView: WKWebView?
        var loadTask: Task<Void, Never>?

        init(parent: PlatformWebView) { self.parent = parent }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            observedWebView = webView
            captureCookies(from: webView)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            observedWebView = webView
            captureCookies(from: webView) { [weak self] in
                guard let self, self.isConfirming else { return }
                self.isConfirming = false
                self.parent.onConfirmReloadFinished?()
            }
        }

        func webView(_ webView: WKWebView, respondTo challenge: URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
            handleTrustAllServerTrustChallenge(challenge)
        }

        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if navigationAction.targetFrame == nil {
                webView.load(navigationAction.request)
            }
            return nil
        }

        func webViewDidClose(_ webView: WKWebView) {
            parent.onRequestClose?()
        }

        func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor @Sendable () -> Void) {
            JSToastBridge.post(message, isLong: false)
            completionHandler()
        }

        func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor @Sendable (Bool) -> Void) {
            completionHandler(true)
        }

        func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor @Sendable (String?) -> Void) {
            completionHandler(defaultText)
        }

        func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
            guard let webView = observedWebView else { return }
            captureCookies(from: webView)
        }

        func captureCookies(from webView: WKWebView, completion: (() -> Void)? = nil) {
            let pageURL = webView.url ?? parent.url
            let sourceKey = parent.sourceUrl
            let loginTarget = parent.loginTarget
            let onCookie = parent.onCookieObserved
            Task { @MainActor in
                // Domain-filtered extraction + document.cookie merge (eliminates cross-source cookie contamination!)
                let header = await CookiePersistenceService.shared.persistWebViewCookies(
                    webView: webView,
                    pageURL: pageURL,
                    sourceKey: sourceKey
                )
                if !header.isEmpty {
                    if let loginTarget {
                        let targetKey = loginTarget.bookSourceForPlatformHost.id
                        if !targetKey.isEmpty, targetKey != sourceKey {
                            CookiePersistenceService.shared.replaceCookies(for: targetKey, cookies: header)
                        }
                    }
                    onCookie?(header)
                }
                completion?()
            }
        }
    }
}
