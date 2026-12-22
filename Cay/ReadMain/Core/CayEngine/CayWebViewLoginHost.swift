import Foundation
import UIKit
import WebKit

/// `cay.webview.open` 的真实宿主：独立窗口承载 WKWebView 登录页，
/// 等待 untilCookie 条件后返回最终 URL、Cookie 与页面 DOM。
nonisolated final class CayWebViewLoginHost: NSObject, WebViewHost, @unchecked Sendable {
    static let shared = CayWebViewLoginHost()

    private let semaphore = DispatchSemaphore(value: 1)
    private var active: Session?

    func presentLogin(url: String, title: String?,
                      untilCookie: (url: String, names: [String])?) throws -> (url: String, cookies: String, html: String) {
        guard !Thread.isMainThread else {
            throw RuleError.evaluation("cay.webview.open 不能在主线程调用（会阻塞界面）")
        }
        semaphore.wait()
        defer { semaphore.signal() }

        let done = DispatchSemaphore(value: 0)
        let session = Session(url: url, title: title, untilCookie: untilCookie, done: done)
        active = session

        DispatchQueue.main.sync {
            session.start()
        }
        _ = done.wait(timeout: .now() + 180)
        let result = session.finish()
        DispatchQueue.main.sync { session.stop() }
        active = nil
        return result
    }

    private final class Session: NSObject, WKNavigationDelegate {
        let url: String
        let title: String?
        let untilCookie: (url: String, names: [String])?
        let done: DispatchSemaphore

        private var window: UIWindow?
        private var webView: WKWebView?
        private var cookieCheckTimer: Timer?
        private var timeoutTimer: Timer?
        private var finished = false
        private var resultURL: String
        private var resultCookies: String = ""
        private var resultHTML: String = ""
        private var lastCheckedCookies: Set<String> = []

        init(url: String, title: String?, untilCookie: (url: String, names: [String])?, done: DispatchSemaphore) {
            self.url = url
            self.title = title
            self.untilCookie = untilCookie
            self.done = done
            self.resultURL = url
        }

        func start() {
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first else {
                complete(url: url, cookies: "", html: "")
                return
            }
            let win = UIWindow(windowScene: scene)
            win.frame = scene.coordinateSpace.bounds
            win.windowLevel = UIWindow.Level(rawValue: UIWindow.Level.alert.rawValue + 1)
            win.backgroundColor = .systemBackground
            window = win

            let config = WKWebViewConfiguration()
            config.websiteDataStore = .default()
            let web = WKWebView(frame: .zero, configuration: config)
            web.navigationDelegate = self
            web.translatesAutoresizingMaskIntoConstraints = false
            webView = web

            let closeButton = UIButton(type: .system)
            closeButton.setTitle("完成", for: .normal)
            closeButton.titleLabel?.font = .systemFont(ofSize: 15, weight: .semibold)
            closeButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)

            let reloadButton = UIButton(type: .system)
            reloadButton.setImage(UIImage(systemName: "arrow.clockwise"), for: .normal)
            reloadButton.addTarget(self, action: #selector(reloadTapped), for: .touchUpInside)

            let header = UIView()
            header.backgroundColor = .secondarySystemBackground
            let label = UILabel()
            label.text = title ?? "网页登录"
            label.font = .systemFont(ofSize: 15, weight: .semibold)
            label.textAlignment = .center
            let barStack = UIStackView(arrangedSubviews: [closeButton, label, reloadButton])
            barStack.axis = .horizontal
            barStack.alignment = .center
            barStack.distribution = .equalSpacing
            barStack.translatesAutoresizingMaskIntoConstraints = false
            header.addSubview(barStack)
            NSLayoutConstraint.activate([
                barStack.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 16),
                barStack.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -16),
                barStack.topAnchor.constraint(equalTo: header.topAnchor, constant: 8),
                barStack.bottomAnchor.constraint(equalTo: header.bottomAnchor, constant: -8)
            ])

            let stack = UIStackView(arrangedSubviews: [header, web])
            stack.axis = .vertical
            stack.translatesAutoresizingMaskIntoConstraints = false
            let vc = UIViewController()
            vc.view.backgroundColor = .systemBackground
            vc.view.addSubview(stack)
            NSLayoutConstraint.activate([
                stack.topAnchor.constraint(equalTo: vc.view.safeAreaLayoutGuide.topAnchor),
                stack.leadingAnchor.constraint(equalTo: vc.view.leadingAnchor),
                stack.trailingAnchor.constraint(equalTo: vc.view.trailingAnchor),
                stack.bottomAnchor.constraint(equalTo: vc.view.bottomAnchor)
            ])
            win.rootViewController = vc
            win.isHidden = false

            if let target = URL(string: url) {
                web.load(URLRequest(url: target))
            } else {
                complete(url: url, cookies: "", html: "")
                return
            }

            timeoutTimer = Timer.scheduledTimer(withTimeInterval: 180, repeats: false) { [weak self] _ in
                self?.closeTapped()
            }
            #if DEBUG
            if let ms = Int(ProcessInfo.processInfo.environment["CAY_AUTOMATION_WEBVIEW_AUTO_CLOSE_MS"] ?? ""), ms > 0 {
                Timer.scheduledTimer(withTimeInterval: Double(ms) / 1000.0, repeats: false) { [weak self] _ in
                    self?.closeTapped()
                }
            }
            #endif
            if untilCookie != nil {
                #if DEBUG
                let cookieFirstDelay = Double(ProcessInfo.processInfo.environment["CAY_AUTOMATION_WEBVIEW_COOKIE_DELAY_MS"] ?? "") ?? 0
                #else
                let cookieFirstDelay: Double = 0
                #endif
                cookieCheckTimer = Timer.scheduledTimer(
                    withTimeInterval: cookieFirstDelay > 0 ? cookieFirstDelay / 1000.0 : 0.5,
                    repeats: true
                ) { [weak self] _ in
                    self?.checkCookies()
                }
            }
        }

        func finish() -> (url: String, cookies: String, html: String) {
            (resultURL, resultCookies, resultHTML)
        }

        func stop() {
            cookieCheckTimer?.invalidate()
            timeoutTimer?.invalidate()
            window?.isHidden = true
            window = nil
            webView = nil
        }

        @objc private func closeTapped() {
            collect { [weak self] in
                self?.complete(url: self?.webView?.url?.absoluteString ?? self?.url ?? "",
                               cookies: self?.resultCookies ?? "",
                               html: self?.resultHTML ?? "")
            }
        }

        @objc private func reloadTapped() {
            webView?.reload()
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            resultURL = webView.url?.absoluteString ?? url
            if untilCookie == nil {
                closeTapped()
            } else {
                #if DEBUG
                // 自动化取证时保留登录弹窗，由延迟轮询定时器触发关闭，便于截图
                let cookieFirstDelay = Double(ProcessInfo.processInfo.environment["CAY_AUTOMATION_WEBVIEW_COOKIE_DELAY_MS"] ?? "") ?? 0
                if cookieFirstDelay <= 0 { checkCookies() }
                #else
                checkCookies()
                #endif
            }
        }

        private func checkCookies() {
            guard let untilCookie, let webView else { return }
            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { [weak self] cookies in
                guard let self else { return }
                let host = URL(string: untilCookie.url)?.host ?? untilCookie.url
                let names = Set(cookies.filter { cookie in
                    host.contains(cookie.domain) || cookie.domain.contains(host)
                }.map { $0.name })
                guard names.isSuperset(of: Set(untilCookie.names)) else { return }
                if names != self.lastCheckedCookies {
                    self.lastCheckedCookies = names
                    self.closeTapped()
                }
            }
        }

        private func collect(_ completion: @escaping () -> Void) {
            guard let webView else { completion(); return }
            let group = DispatchGroup()
            var cookiesText = ""
            var htmlText = ""
            group.enter()
            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { cookies in
                cookiesText = cookies.map { "\($0.name)=\($0.value); " }.joined()
                group.leave()
            }
            group.enter()
            webView.evaluateJavaScript("document.documentElement.outerHTML") { value, _ in
                if let s = value as? String { htmlText = s }
                group.leave()
            }
            group.notify(queue: .main) { [weak self] in
                self?.resultCookies = cookiesText
                self?.resultHTML = htmlText
                completion()
            }
        }

        private func complete(url: String, cookies: String, html: String) {
            guard !finished else { return }
            finished = true
            resultURL = url
            resultCookies = cookies
            resultHTML = html
            cookieCheckTimer?.invalidate()
            timeoutTimer?.invalidate()
            done.signal()
        }
    }
}
