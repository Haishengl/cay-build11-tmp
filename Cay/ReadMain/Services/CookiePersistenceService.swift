import Foundation
import WebKit

/// Pure Swift cookie persistence & WKWebsiteDataStore mirror backed directly by `CayStateStore.sqlite`.
/// ZERO main-thread JNI calls: uses local O(1) SQLite memory-mirror & local one-way RFC 6265 domain matching.
nonisolated final class CookiePersistenceService: Sendable {
    enum CayRequestKind { case analyzeUrl, explicitHeadersOnly }

    static let shared = CookiePersistenceService()
    private init() {}

    // MARK: - Direct CayStateStore Persistence (ZERO JNI)

    func exportPersistedCookiesData() -> Data? {
        let dict = CayStateStore.shared.allCookies()
        guard !dict.isEmpty, let data = try? JSONEncoder().encode(dict) else { return nil }
        return data
    }

    func restorePersistedCookiesData(_ data: Data) {
        guard let map = try? JSONDecoder().decode([String: String].self, from: data) else { return }
        clearAll()
        CayStateStore.shared.importAllCookies(map)
    }

    func getCookies(for domain: String) -> String {
        let key = Self.storageDomainKey(domain)
        guard !key.isEmpty else { return "" }
        return CayStateStore.shared.getCookie(domain: key) ?? ""
    }

    func setCookies(for domain: String, cookies: String) {
        let key = Self.storageDomainKey(domain)
        guard !key.isEmpty else { return }
        CayStateStore.shared.setCookie(domain: key, value: cookies)
    }

    func replaceCookies(for domain: String, cookies: String) {
        let key = Self.storageDomainKey(domain)
        guard !key.isEmpty else { return }
        CayStateStore.shared.mergeAndSetCookie(domain: key, incoming: cookies) { existing, incoming in
            Self.mergeTwoCookies(existing, with: incoming)
        }
    }

    func removeCookies(for domain: String) {
        let key = Self.storageDomainKey(domain)
        if !key.isEmpty {
            CayStateStore.shared.deleteCookie(domain: key)
        }
        clearPlatformCookieStores(for: domain)
    }

    func clearAll() {
        CayStateStore.shared.clearAllCookies()
        clearAllPlatformCookieStores()
    }

    /// Always includes stored cookies for both sourceUrl and requestUrl regardless of `enabledCookieJar`
    /// (matching upstream AnalyzeUrl semantics).
    func buildRequestCookieHeader(sourceUrl: String?, requestUrl: String?, explicitCookie: String?) -> String {
        let srcCk = sourceUrl.map { getCookies(for: $0) } ?? ""
        let reqCk = requestUrl.map { getCookies(for: $0) } ?? ""
        let stored = Self.mergeTwoCookies(srcCk, with: reqCk)
        return Self.mergeTwoCookies(stored, with: explicitCookie ?? "")
    }

    func applyCayRequestCookies(to request: inout URLRequest, source: BookSource?, kind: CayRequestKind) {
        let ck = buildRequestCookieHeader(
            sourceUrl: (kind == .analyzeUrl) ? source?.id : nil,
            requestUrl: request.url?.absoluteString,
            explicitCookie: request.value(forHTTPHeaderField: "Cookie")
        )
        request.setValue(ck.isEmpty ? nil : ck, forHTTPHeaderField: "Cookie")
    }

    // MARK: - Platform WKHTTPCookieStore Mirror

    func clearPlatformCookieStores(for domain: String) {
        clearWKCookies(forUrl: domain, sourceUrl: domain, includeWebsiteData: true)
    }

    /// FIFO `@MainActor` serial queue guaranteeing strict ordering of WKHTTPCookieStore
    /// `clearSession` -> `syncToWKCookieStore` -> `clearAll` operations with zero task leaks.
    private static let wkSyncQueue = AsyncSerialQueue()

    private static func enqueuePendingSync(_ operation: @escaping @MainActor () async -> Void) {
        wkSyncQueue.enqueueMainActor(operation)
    }

    func clearWKCookies(forUrl urlString: String, sourceUrl: String? = nil, includeWebsiteData: Bool = false) {
        let target = Self.normalizedDomain(urlString)
        guard !target.isEmpty else { return }
        HTTPCookieStorage.shared.cookies?
            .filter { Self.domainMatches(target, $0.domain) }
            .forEach { HTTPCookieStorage.shared.deleteCookie($0) }
        Self.enqueuePendingSync {
            let types = WKWebsiteDataStore.allWebsiteDataTypes()
            for ds in WebViewDataStoreRegistry.allKnownStores(including: sourceUrl ?? urlString) {
                for c in await ds.httpCookieStore.allCookies() where CookiePersistenceService.domainMatches(target, c.domain) {
                    await ds.httpCookieStore.deleteCookie(c)
                }
                if includeWebsiteData {
                    let matched = (await ds.dataRecords(ofTypes: types)).filter { CookiePersistenceService.domainMatches(target, $0.displayName) }
                    if !matched.isEmpty { await ds.removeData(ofTypes: types, for: matched) }
                }
            }
        }
    }

    func removeWKCookieKey(forUrl urlString: String, name: String, sourceUrl: String? = nil) {
        let target = Self.normalizedDomain(urlString)
        guard !target.isEmpty, !name.isEmpty else { return }
        HTTPCookieStorage.shared.cookies?
            .filter { $0.name == name && Self.domainMatches(target, $0.domain) }
            .forEach { HTTPCookieStorage.shared.deleteCookie($0) }
        Self.enqueuePendingSync {
            for ds in WebViewDataStoreRegistry.allKnownStores(including: sourceUrl ?? urlString) {
                for c in await ds.httpCookieStore.allCookies() where c.name == name && CookiePersistenceService.domainMatches(target, c.domain) {
                    await ds.httpCookieStore.deleteCookie(c)
                }
            }
        }
    }

    func clearAllPlatformCookieStores() {
        HTTPCookieStorage.shared.cookies?.forEach { HTTPCookieStorage.shared.deleteCookie($0) }
        Self.enqueuePendingSync {
            let types = WKWebsiteDataStore.allWebsiteDataTypes()
            let stores = await WebViewDataStoreRegistry.allPersistedAndKnownStores()
            for ds in stores {
                for c in await ds.httpCookieStore.allCookies() { await ds.httpCookieStore.deleteCookie(c) }
                await ds.removeData(ofTypes: types, modifiedSince: .distantPast)
            }
            WebViewDataStoreRegistry.clearKnownPersistedKeys()
        }
    }

    func clearSessionWKCookies(sourceUrl: String? = nil) {
        Self.enqueuePendingSync {
            for ds in WebViewDataStoreRegistry.allKnownStores(including: sourceUrl) {
                for c in await ds.httpCookieStore.allCookies() where c.isSessionOnly {
                    await ds.httpCookieStore.deleteCookie(c)
                }
            }
        }
    }

    @MainActor
    func awaitPendingCookieSyncs() async {
        await Self.wkSyncQueue.drain()
    }

    @MainActor
    func syncToWKCookieStoreAsync(url urlString: String, cookie cookieString: String, sourceUrl: String? = nil, isPersistent: Bool = true) async {
        let rawDomain = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        let explicitDomainScope: String? = rawDomain.hasPrefix(".") ? rawDomain : nil
        guard let targetURL = URL.smart(from: urlString) ?? URL(string: "https://\(Self.normalizedDomain(urlString))") else { return }
        let cookies = Self.makeHTTPCookies(from: cookieString, for: targetURL, explicitDomain: explicitDomainScope, isPersistent: isPersistent)
        guard !cookies.isEmpty else { return }
        var stores = [WebViewDataStoreRegistry.dataStore(forSourceUrl: sourceUrl ?? urlString)]
        if let sourceUrl, !sourceUrl.isEmpty {
            let pageStore = WebViewDataStoreRegistry.dataStore(forSourceUrl: urlString)
            if !stores.contains(where: { $0 === pageStore }) { stores.append(pageStore) }
        }
        for ds in stores {
            for c in cookies { await ds.httpCookieStore.setCookie(c) }
        }
    }

    func syncToWKCookieStore(url urlString: String, cookie cookieString: String, sourceUrl: String? = nil, isPersistent: Bool = true) {
        Self.enqueuePendingSync {
            await self.syncToWKCookieStoreAsync(url: urlString, cookie: cookieString, sourceUrl: sourceUrl, isPersistent: isPersistent)
        }
    }

    @MainActor
    func extractCookieHeader(from webView: WKWebView, pageURL: URL?, extraMatchKeys: [String?] = []) async -> String {
        let resolvedURL = webView.url ?? pageURL
        let jsDoc = (try? await webView.evaluateJavaScript("document.cookie")) as? String ?? ""
        let allCookies = await webView.configuration.websiteDataStore.httpCookieStore.allCookies()
        var matchKeys: [String?] = [resolvedURL?.absoluteString]
        matchKeys.append(contentsOf: extraMatchKeys)
        let scoped = Self.filterCookies(allCookies, matching: matchKeys)
        return Self.mergeCookieStrings([Self.cookieHeader(from: scoped), jsDoc])
    }

    @MainActor func persistWebViewCookies(from webView: WKWebView, fallbackURL: URL, source: BookSource?) async {
        _ = await persistWebViewCookies(webView: webView, pageURL: webView.url ?? fallbackURL, sourceKey: source?.id)
    }

    @MainActor @discardableResult
    func persistWebViewCookies(webView: WKWebView, pageURL: URL?, sourceKey: String?) async -> String {
        let resolvedURL = webView.url ?? pageURL
        let merged = await extractCookieHeader(from: webView, pageURL: resolvedURL, extraMatchKeys: [sourceKey])
        guard !merged.isEmpty else { return "" }
        let pageStr = resolvedURL?.absoluteString
        let srcKey = sourceKey
        await BlockingIOExecutor.run {
            if let pageStr, !pageStr.isEmpty {
                self.replaceCookies(for: pageStr, cookies: merged)
            }
            if let srcKey, !srcKey.isEmpty {
                self.replaceCookies(for: srcKey, cookies: merged)
            }
        }
        return merged
    }

    // MARK: - Official Mozilla Public Suffix List (bundled `public_suffix_list.dat`, ZERO JNI)

    /// Loads the full official Mozilla Public Suffix List (`public_suffix_list.dat`) bundled in app resources once.
    /// Implements the RFC 6265 / Mozilla PSL matching algorithm (exact rules, `*.wildcard`, and `!exception` rules)
    /// for 100% parity with JVM OkHttp `PublicSuffixDatabase`.
    private final class BundledPublicSuffixMatcher: @unchecked Sendable {
        static let shared = BundledPublicSuffixMatcher()

        private let exactRules: Set<String>
        private let wildcardRules: Set<String>   // stores suffix after "*."
        private let exceptionRules: Set<String>  // stores domain after "!"

        private init() {
            var exact = Set<String>()
            var wildcard = Set<String>()
            var exceptions = Set<String>()

            let candidateURLs: [URL] = [
                Bundle.main.url(forResource: "public_suffix_list", withExtension: "dat"),
                Bundle(for: CookiePersistenceService.self).url(forResource: "public_suffix_list", withExtension: "dat"),
            ].compactMap { $0 }

            if let url = candidateURLs.first,
               let text = try? String(contentsOf: url, encoding: .utf8) {
                text.enumerateLines { rawLine, _ in
                    let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !line.isEmpty, !line.hasPrefix("//") else { return }
                    let rule = line.split(whereSeparator: \.isWhitespace).first.map(String.init)?.lowercased() ?? ""
                    guard !rule.isEmpty else { return }
                    if rule.hasPrefix("!") {
                        exceptions.insert(String(rule.dropFirst()))
                    } else if rule.hasPrefix("*.") {
                        wildcard.insert(String(rule.dropFirst(2)))
                    } else {
                        exact.insert(rule)
                    }
                }
            }
            self.exactRules = exact
            self.wildcardRules = wildcard
            self.exceptionRules = exceptions
        }

        /// Returns the number of labels belonging to the public suffix of `host` (e.g. `1` for `example.com`,
        /// `2` for `sub.example.co.za`, `2` for `foo.ck` via `*.ck`, `1` for `www.ck` via `!www.ck`).
        func publicSuffixLabelCount(for host: String) -> Int {
            let labels = host.split(separator: ".").map(String.init)
            guard !labels.isEmpty else { return 0 }
            let n = labels.count
            for start in 0..<n {
                let candidate = labels[start..<n].joined(separator: ".")
                if exceptionRules.contains(candidate) {
                    // Exception rule "!a.b.c" means the public suffix is one label shorter ("b.c")
                    return max(1, (n - start) - 1)
                }
                if exactRules.contains(candidate) {
                    return n - start
                }
                if start + 1 < n {
                    let parent = labels[(start + 1)..<n].joined(separator: ".")
                    if wildcardRules.contains(parent) {
                        return n - start
                    }
                }
            }
            return 1 // Implicit "*" fallback rule per Mozilla PSL spec
        }

        func isPublicSuffix(_ domain: String) -> Bool {
            let labels = domain.split(separator: ".").map(String.init)
            guard labels.count > 1 else { return true }
            return publicSuffixLabelCount(for: domain) >= labels.count
        }

        func topPrivateDomain(for host: String) -> String {
            let labels = host.split(separator: ".").map(String.init)
            guard labels.count >= 2 else { return host }
            let suffixCount = publicSuffixLabelCount(for: host)
            if suffixCount >= labels.count { return host }
            return labels[(labels.count - suffixCount - 1)..<labels.count].joined(separator: ".")
        }
    }

    private static func isIpLiteral(_ host: String) -> Bool {
        if host.contains(":") { return true }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4 && parts.allSatisfy { p in
            !p.isEmpty && p.allSatisfy(\.isNumber) && (Int(p).map { (0...255).contains($0) } ?? false)
        }
    }

    private static func isPublicSuffix(_ domain: String) -> Bool {
        BundledPublicSuffixMatcher.shared.isPublicSuffix(domain)
    }

    static func storageDomainKey(_ urlOrDomain: String) -> String {
        let host = normalizedDomain(urlOrDomain)
        guard !host.isEmpty else { return "" }
        if isIpLiteral(host) || !host.contains(".") { return host }
        return BundledPublicSuffixMatcher.shared.topPrivateDomain(for: host)
    }

    /// Strict one-way RFC 6265 §5.1.3 domain match:
    /// cookie scoped to `domain` matches `host` iff `host == domain` or `host` is a subdomain of `domain`
    /// (never leaks upward from subdomain to parent, never matches IPs or bare TLDs/public suffixes).
    static func domainMatches(_ host: String, _ domain: String) -> Bool {
        let h = normalizedDomain(host)
        let d = normalizedDomain(domain)
        guard !h.isEmpty, !d.isEmpty else { return false }
        if h == d { return true }
        if isIpLiteral(h) || isIpLiteral(d) || isPublicSuffix(d) { return false }
        return h.hasSuffix(".\(d)")
    }

    static func filterCookies(_ cookies: [HTTPCookie], matching urlsOrDomains: [String?]) -> [HTTPCookie] {
        let targets = urlsOrDomains.compactMap { $0 }.compactMap { cookieHost(from: $0) }
        guard !targets.isEmpty else { return cookies }
        return cookies.filter { c in
            let cd = normalizedDomain(c.domain)
            guard !cd.isEmpty else { return false }
            return targets.contains { t in domainMatches(t, cd) }
        }
    }

    static func cookieHost(from urlOrDomain: String) -> String? {
        var s = urlOrDomain.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if s.count > 2, s.first?.isNumber == true, s[s.index(after: s.startIndex)] == "_" { s = String(s.dropFirst(2)) }
        if let optRange = s.range(of: #"\s*,\s*\{"#, options: .regularExpression) {
            s = String(s[..<optRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let hash = s.firstIndex(of: "#") { s = String(s[..<hash]).trimmingCharacters(in: .whitespacesAndNewlines) }
        s = s.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard !s.isEmpty else { return nil }
        if let h = URL.smart(from: s)?.host, !h.isEmpty { return h.lowercased() }
        if let h = URL.smart(from: "https://\(s)")?.host, !h.isEmpty { return h.lowercased() }
        return s.lowercased()
    }

    static func normalizedDomain(_ domain: String) -> String {
        cookieHost(from: domain) ?? domain.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static let rfc6265AttributeNames: Set<String> = [
        "path", "domain", "expires", "max-age", "samesite",
        "secure", "httponly", "priority", "partitioned"
    ]

    private static func splitCookieHeaderSegments(_ header: String) -> [String] {
        var result: [String] = []
        var current = ""
        var inQuotes = false
        for ch in header {
            if ch == "\"" {
                inQuotes.toggle()
                current.append(ch)
            } else if ch == ";" && !inQuotes {
                result.append(current)
                current = ""
            } else {
                current.append(ch)
            }
        }
        if !current.isEmpty { result.append(current) }
        return result
    }

    static func makeHTTPCookies(
        from cookieHeader: String,
        for url: URL,
        explicitDomain: String? = nil,
        isPersistent: Bool = true
    ) -> [HTTPCookie] {
        guard let host = url.host, !host.isEmpty else { return [] }
        let trimmed = cookieHeader.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let isSecure = url.scheme?.lowercased() == "https"
        var orderedNames: [String] = []
        var valueByName: [String: String] = [:]
        var headerDomainAttr: String?

        for (idx, seg) in splitCookieHeaderSegments(trimmed).enumerated() {
            let tok = seg.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let eq = tok.firstIndex(of: "=") else { continue }
            let name = String(tok[..<eq]).trimmingCharacters(in: .whitespacesAndNewlines)
            let val = String(tok[tok.index(after: eq)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { continue }
            let lower = name.lowercased()
            if idx >= 1 && lower == "domain" && !val.isEmpty {
                headerDomainAttr = val
                continue
            }
            if idx >= 1 && rfc6265AttributeNames.contains(lower) { continue }
            if valueByName[name] == nil { orderedNames.append(name) }
            valueByName[name] = val
        }

        // Preserve explicit domain scope (e.g. `.example.com`) when validated against host; otherwise host-only.
        let effectiveDomain: String = {
            if let candidate = explicitDomain ?? headerDomainAttr,
               domainMatches(host, candidate) {
                return candidate.hasPrefix(".") ? candidate.lowercased() : ".\(normalizedDomain(candidate))"
            }
            return host
        }()

        var out: [HTTPCookie] = []
        out.reserveCapacity(orderedNames.count)
        for name in orderedNames {
            guard let val = valueByName[name] else { continue }
            var props: [HTTPCookiePropertyKey: Any] = [
                .name: name, .value: val, .domain: effectiveDomain, .path: "/", .originURL: url
            ]
            if isPersistent {
                props[.expires] = Date().addingTimeInterval(365 * 24 * 3600)
            }
            if isSecure || name.hasPrefix("__Secure-") || name.hasPrefix("__Host-") { props[.secure] = "TRUE" }
            if let ck = HTTPCookie(properties: props) { out.append(ck) }
        }
        return out
    }

    func httpCookies(for url: URL, source: BookSource? = nil) -> [HTTPCookie] {
        guard url.host != nil else { return [] }
        let raw = buildRequestCookieHeader(
            sourceUrl: source?.id,
            requestUrl: url.absoluteString,
            explicitCookie: nil
        )
        return Self.makeHTTPCookies(from: raw, for: url)
    }

    static func cookieHeader(from cookies: [HTTPCookie]) -> String {
        cookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
    }

    static func mergeTwoCookies(_ first: String, with second: String) -> String {
        var order: [String] = []
        var map: [String: String] = [:]
        for header in [first, second] {
            for seg in splitCookieHeaderSegments(header) {
                let tok = seg.trimmingCharacters(in: .whitespacesAndNewlines)
                guard let eq = tok.firstIndex(of: "=") else { continue }
                let name = String(tok[..<eq]).trimmingCharacters(in: .whitespacesAndNewlines)
                let val = String(tok[tok.index(after: eq)...]).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { continue }
                if map[name] == nil { order.append(name) }
                map[name] = val
            }
        }
        return order.compactMap { k in map[k].map { "\(k)=\($0)" } }.joined(separator: "; ")
    }

    static func mergeCookieStrings(_ cookies: [String]) -> String {
        cookies.reduce("") { acc, item in
            item.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? acc : mergeTwoCookies(acc, with: item)
        }
    }
}
