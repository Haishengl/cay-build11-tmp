import CFNetwork
import Foundation
import UIKit

// MARK: - Stateless Host Entity Snapshot (Zero JNI Sync; Read Lazily via platformQuery("entity.get"))

nonisolated enum CayHostEntityStore {
    private struct Snapshot {
        var sourcesByUrl: [String: BookSource] = [:]
        var books: [Book] = []
        var booksByUrl: [String: [Book]] = [:]
        var httpTtsById: [Int64: HttpTts] = [:]
        var replaceRulesJson: String = "[]"
    }

    private static let state = LockedState(Snapshot())
    /// Bounded LRU cache for chapter lists exposed to JVM `appDb.bookChapterDao` (prevents unbounded growth).
    private static let chaptersByBookUrl = LRUCache<String, [Chapter]>(maxSize: 15)

    static func updateSources(_ sources: [BookSource]) {
        let map = Dictionary(sources.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        state.withValue { $0.sourcesByUrl = map }
    }

    /// Returns true iff every source in `sources` is currently mirrored in the entity store
    /// with matching identity and metadata, enabling zero-bloat lazy `sourceParts`/`sourceUrls` IPC.
    static func containsAllSources(_ sources: [BookSource]) -> Bool {
        guard !sources.isEmpty else { return false }
        return state.withValue { s in
            sources.allSatisfy { src in
                guard let stored = s.sourcesByUrl[src.id] else { return false }
                return stored.lastUpdateTime == src.lastUpdateTime
                    && stored.search?.request?.urlString == src.search?.request?.urlString
                    && stored.name == src.name
                    && stored.enabled == src.enabled
            }
        }
    }

    static func updateBooks(_ books: [Book]) {
        var grouped: [String: [Book]] = [:]
        grouped.reserveCapacity(books.count)
        for book in books where !book.bookUrl.isEmpty {
            grouped[book.bookUrl, default: []].append(book)
        }
        state.withValue {
            $0.books = books
            $0.booksByUrl = grouped
        }
    }

    static func updateChapters(bookUrl: String, chapters: [Chapter]) {
        guard !bookUrl.isEmpty else { return }
        chaptersByBookUrl.put(bookUrl, value: chapters)
    }

    static func clearChaptersCache() {
        chaptersByBookUrl.clear()
    }

    static func updateHttpTtsSources(_ sources: [HttpTts]) {
        let map = Dictionary(sources.map { ($0.numericId, $0) }, uniquingKeysWith: { first, _ in first })
        state.withValue { $0.httpTtsById = map }
    }

    static func updateReplaceRulesJson(_ json: String) {
        state.withValue { $0.replaceRulesJson = json }
    }

    static func queryJson(payloadJson: String?) -> String? {
        let req = CayPlatformRequestExecutor.parseDict(payloadJson)
        guard let kind = req["kind"] as? String else { return nil }
        switch kind {
        case "bookSource":
            guard let key = req["key"] as? String, !key.isEmpty,
                  let src = state.withValue({ $0.sourcesByUrl[key] }) else { return nil }
            return try? CayWebBookClient.encodeSourceJSON(src)
        case "bookSources":
            let list = state.withValue { Array($0.sourcesByUrl.values) }
            return try? CayWebBookClient.encodeJSON(list)
        case "book":
            guard let url = req["bookUrl"] as? String, !url.isEmpty else { return nil }
            let origin = (req["origin"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let book = state.withValue({ s -> Book? in
                guard let candidates = s.booksByUrl[url], !candidates.isEmpty else { return nil }
                if let origin, !origin.isEmpty,
                   let exact = candidates.first(where: { ($0.id ?? "") == origin }) {
                    return exact
                }
                return candidates.first
            }) else { return nil }
            return try? book.toCayWireJSON()
        case "bookByNameAuthor":
            let name = (req["name"] as? String) ?? ""
            let author = (req["author"] as? String) ?? ""
            guard let book = state.withValue({ $0.books.first { $0.bookname == name && ($0.author ?? "") == author } }) else { return nil }
            return try? book.toCayWireJSON()
        case "bookByOrigin":
            let name = (req["name"] as? String) ?? ""
            let origin = (req["origin"] as? String) ?? ""
            guard let book = state.withValue({ $0.books.first { $0.bookname == name && ($0.id ?? "") == origin } }) else { return nil }
            return try? book.toCayWireJSON()
        case "books":
            let list = state.withValue { $0.books }
            guard !list.isEmpty else { return "[]" }
            let encoded = list.compactMap { try? $0.toCayWireJSON() }
            return "[\(encoded.joined(separator: ","))]"
        case "chapter":
            guard let url = req["bookUrl"] as? String, !url.isEmpty,
                  let index = (req["index"] as? NSNumber)?.intValue,
                  let found = chaptersByBookUrl.get(url)?.first(where: { $0.index == index }) else { return nil }
            let tocUrl = state.withValue { $0.booksByUrl[url]?.first?.tocUrl }
            return try? CayWebBookClient.encodeJSON(found.toCayWire(bookUrl: url, fallbackBaseUrl: tocUrl))
        case "chapters":
            guard let url = req["bookUrl"] as? String, !url.isEmpty,
                  let list = chaptersByBookUrl.get(url) else { return nil }
            let tocUrl = state.withValue { $0.booksByUrl[url]?.first?.tocUrl }
            return try? CayWebBookClient.encodeJSON(list.map { $0.toCayWire(bookUrl: url, fallbackBaseUrl: tocUrl) })
        case "httpTts":
            guard let id = (req["id"] as? NSNumber)?.int64Value,
                  let tts = state.withValue({ $0.httpTtsById[id] }) else { return nil }
            return try? CayWebBookClient.encodeJSON(tts)
        case "httpTtsList":
            let list = state.withValue { Array($0.httpTtsById.values) }
            return try? CayWebBookClient.encodeJSON(list)
        case "replaceRules":
            return state.withValue { $0.replaceRulesJson }
        default:
            return nil
        }
    }
}

nonisolated enum CayExecutionPolicy: Sendable {
    case interactive
    case batch
}

// MARK: - Pure 5-Primitive Stateless iOS Platform Host (v3)

nonisolated enum CayPlatformRequestExecutor {
    static func webViewLoad(
        requestJson: String,
        sourceUrl: String? = nil,
        defaultIsBatch: Bool = false,
        webJsBridgeEvaluator: (@Sendable (String, String?, String?) -> String)? = nil
    ) throws -> CayPlatformResponse {
        if Thread.isMainThread {
            throw SourceParserError.parsingFailed("WebView request cannot block MainThread")
        }
        guard let data = requestJson.data(using: .utf8),
              let req = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SourceParserError.parsingFailed("Invalid WebView request JSON")
        }
        let start = Date()
        let url = (req["url"] as? String) ?? ""
        let html = req["html"] as? String
        let encode = req["encode"] as? String
        let headers = (req["headers"] as? [String: Any])?.reduce(into: [String: String]()) { acc, kv in
            acc[kv.key] = String(describing: kv.value)
        } ?? [:]
        let webJs = req["webJs"] as? String
        let sourceRegex = (req["sourceRegex"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let overrideUrlRegex = (req["overrideUrlRegex"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let delayMs = (req["delayMs"] as? NSNumber)?.int64Value ?? 0
        let timeoutMs = (req["timeoutMs"] as? NSNumber)?.int64Value ?? 60_000
        let cacheFirst = (req["cacheFirst"] as? Bool) ?? false
        let isRule = (req["isRule"] as? Bool) ?? false
        let isBatch = (req["isBatch"] as? Bool) ?? defaultIsBatch
        let sessionId = req["sessionId"] as? String
        let ruleResultJson = req["ruleResultJson"] as? String
        let effectiveSourceUrl = (req["sourceKey"] as? String) ?? sourceUrl

        let webJsConfig: BackstageWebView.WebJsBridgeConfig? = {
            guard isRule,
                  let cfg = req["webJsConfig"] as? [String: Any],
                  let upstreamInjection = cfg["upstreamInjection"] as? String else { return nil }
            return BackstageWebView.WebJsBridgeConfig(
                upstreamInjection: upstreamInjection,
                nameCay: (cfg["nameCay"] as? String) ?? "cay",
                nameSource: (cfg["nameSource"] as? String) ?? "source",
                nameCache: (cfg["nameCache"] as? String) ?? "cache",
                resultFn: (cfg["resultFn"] as? String) ?? CayStoragePaths.bridgeResultFunctionName
            )
        }()

        let decodedRuleContent: String? = ruleResultJson.flatMap { rawJson in
            guard let d = rawJson.data(using: .utf8),
                  let s = try? JSONDecoder().decode(String.self, from: d) else { return rawJson }
            return s
        }

        let effectiveTimeout: TimeInterval = {
            let base = timeoutMs > 0 ? TimeInterval(timeoutMs) / 1000.0 : NetworkConstants.resourceTimeout
            return isBatch ? min(base, 12.0) : base
        }()
        let evaluator: (@Sendable (String) -> String)?
        if let fn = webJsBridgeEvaluator {
            evaluator = { rawPayload in fn(rawPayload, sessionId, decodedRuleContent) }
        } else {
            evaluator = nil
        }

        guard let loaded = SyncWebViewBridge.executeWebView(
            url: url,
            html: html,
            encode: encode,
            headers: headers,
            webJs: webJs,
            sourceRegex: (sourceRegex?.isEmpty == false) ? sourceRegex : nil,
            overrideUrlRegex: (overrideUrlRegex?.isEmpty == false) ? overrideUrlRegex : nil,
            logPrefix: "[CayEngine][WebView]",
            timeout: effectiveTimeout,
            delayTime: Int(max(0, delayMs)),
            cacheFirst: cacheFirst,
            sourceUrl: effectiveSourceUrl,
            isRule: isRule,
            isBatch: isBatch,
            ruleResultJson: ruleResultJson,
            webJsBridgeConfig: webJsConfig,
            webJsBridgeEvaluator: evaluator
        ) else {
            throw SourceParserError.parsingFailed("WebView 执行超时或失败")
        }

        let finalUrl = loaded.finalURL.isEmpty ? url : loaded.finalURL
        let duration = Date().timeIntervalSince(start)
        let result: ParseStepResult = loaded.body.isEmpty ? .empty : .success(count: loaded.body.count)
        let status = loaded.statusCode > 0 ? loaded.statusCode : 200
        DebugCapture.shared.recordDiagnostic(ParseDiagnostic(step: .webViewRequest, rule: "[\(status)] \(finalUrl)", result: result, duration: duration))

        return CayPlatformResponse(
            url: finalUrl,
            body: loaded.body,
            bodyData: nil,
            statusCode: status,
            headers: loaded.responseHeaders,
            multiHeaders: nil,
            isRedirect: loaded.didRedirect,
            cookieHeader: loaded.cookieHeader.isEmpty ? nil : loaded.cookieHeader
        )
    }

    static func parseDict(_ json: String?) -> [String: Any] {
        guard let trimmed = json?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              let data = trimmed.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return [:]
        }
        return dict
    }

    static func parseHeaderMap(_ headerJson: String?) -> [String: String] {
        var out: [String: String] = [:]
        for (k, v) in parseDict(headerJson) { out[k] = String(describing: v) }
        return out
    }
}

nonisolated final class CayPlatformIOHost: NSObject, CayPlatformHost, @unchecked Sendable {
    private let source: BookSource
    private let presentationContext: JSBrowserPresentationContext
    private let executionPolicy: CayExecutionPolicy
    private let runtimeBook: Book?
    private let runtimeChapter: Chapter?
    private let runtimeBaseUrl: String
    private let runtimeRedirectUrl: String
    private let onEvent: (@Sendable (_ topic: String, _ payloadJson: String?) -> Void)?
    var httpTtsId: Int64?

    init(
        source: BookSource = BookSource(id: "", name: ""),
        book: Book? = nil,
        chapter: Chapter? = nil,
        baseUrl: String? = nil,
        redirectUrl: String? = nil,
        presentationContext: JSBrowserPresentationContext = .automatic,
        executionPolicy: CayExecutionPolicy = .interactive,
        forceRefresh _: Bool = false,
        onEvent: (@Sendable (_ topic: String, _ payloadJson: String?) -> Void)? = nil
    ) {
        self.source = source
        self.presentationContext = presentationContext
        self.executionPolicy = executionPolicy
        self.runtimeBook = book
        self.runtimeChapter = chapter
        let initialBase = (baseUrl?.isEmpty == false ? baseUrl : nil) ?? source.id
        self.runtimeBaseUrl = initialBase
        self.runtimeRedirectUrl = (redirectUrl?.isEmpty == false ? redirectUrl : nil) ?? initialBase
        self.onEvent = onEvent
        super.init()
    }

    // 1. Stateless headless WKWebView (JVM owns WebJsSession lifecycle; zero per-URL JNI regex)
    func webViewLoad(withRequestJson requestJson: String) throws -> CayPlatformResponse {
        let reqDict = CayPlatformRequestExecutor.parseDict(requestJson)
        let jvmTaskId = (reqDict[CayStoragePaths.requestTaskIdKey] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let capturedSource = source
        let capturedBook = runtimeBook
        let capturedChapter = runtimeChapter
        let capturedBase = runtimeBaseUrl
        let defaultIsBatch = (executionPolicy == .batch)
        return try CayIOCancellation.withTaskId(jvmTaskId) {
            try CayPlatformRequestExecutor.webViewLoad(
                requestJson: requestJson,
                sourceUrl: source.id,
                defaultIsBatch: defaultIsBatch
            ) { rawPayload, sessionId, decodedContent in
                CayWebJsSession.invokeSync(
                    rawPayload: rawPayload,
                    sessionId: sessionId,
                    content: decodedContent,
                    source: capturedSource,
                    book: capturedBook,
                    chapter: capturedChapter,
                    baseUrl: capturedBase
                )
            }
        }
    }

    // 2. Pure interactive UI prompts ("captcha", "browser", "toast", "openUrl", "copyText")
    func presentUiPrompt(withKind kind: String, metaJson: String?, binaryData: Data?) -> CayPlatformResponse? {
        let meta = CayPlatformRequestExecutor.parseDict(metaJson)
        let jvmTaskId = (meta[CayStoragePaths.requestTaskIdKey] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return CayIOCancellation.withTaskId(jvmTaskId) {
            presentUiPromptBound(kind: kind, meta: meta, metaJson: metaJson, binaryData: binaryData)
        }
    }

    private func presentUiPromptBound(
        kind: String,
        meta: [String: Any],
        metaJson: String?,
        binaryData: Data?
    ) -> CayPlatformResponse? {
        switch kind {
        case "captcha":
            if executionPolicy == .batch {
                return CayPlatformResponse(url: "", body: "", bodyData: nil, statusCode: 0, headers: [:], multiHeaders: nil, isRedirect: false, cookieHeader: nil)
            }
            guard !Thread.isMainThread else {
                return CayPlatformResponse(url: "", body: "", bodyData: nil, statusCode: 200, headers: [:], multiHeaders: nil, isRedirect: false, cookieHeader: nil)
            }
            let imageUrl = (meta["imageUrl"] as? String) ?? ""
            let code = SourceVerificationCoordinator.shared.requestVerificationCode(
                imageUrl: imageUrl,
                preloadedImageData: binaryData,
                source: source,
                baseUrl: runtimeBaseUrl
            )
            return CayPlatformResponse(url: imageUrl, body: code, bodyData: nil, statusCode: 200, headers: [:], multiHeaders: nil, isRedirect: false, cookieHeader: nil)

        case "browser":
            let url = (meta["url"] as? String) ?? ""
            let awaitResult = (meta["awaitResult"] as? Bool) ?? false
            if executionPolicy == .batch {
                guard awaitResult else { return nil }
                return CayPlatformResponse(url: url, body: "", bodyData: nil, statusCode: 0, headers: [:], multiHeaders: nil, isRedirect: false, cookieHeader: nil)
            }
            let title = (meta["title"] as? String) ?? ""
            let html = meta["html"] as? String
            let refetchAfterSuccess = (meta["refetchAfterSuccess"] as? Bool) ?? false
            let resolvedHeaders: [String: String]? = (meta["headers"] as? [String: Any])?.reduce(into: [String: String]()) { acc, kv in
                acc[kv.key] = String(describing: kv.value)
            }
            let resolvedMethod = (meta["method"] as? String)?.uppercased()
            let resolvedBody = (meta["body"] as? String)?.data(using: .utf8)
            let jsInjection = meta["jsInjection"] as? String
            let runtimeCtx = JSBrowserRequest.RuntimeContext(
                book: runtimeBook, chapter: runtimeChapter, variableMap: [:],
                baseURL: runtimeBaseUrl, redirectURL: runtimeRedirectUrl
            )
            // JVM SourceVerificationHelp pre-resolves AnalyzeUrl before crossing JNI — ZERO re-entrant resolveUrl!
            let navReq: JSBrowserNavigationRequest? = {
                if html?.isEmpty == false || SourceBrowserRequestResolver.localHTML(fromDataURL: url) != nil {
                    return .localDocument()
                }
                guard let targetURL = URL.smart(from: url),
                      let scheme = targetURL.scheme?.lowercased(),
                      scheme == "http" || scheme == "https" else {
                    return nil
                }
                var req = URLRequest(url: targetURL)
                req.httpMethod = resolvedMethod ?? "GET"
                req.httpBody = resolvedBody
                resolvedHeaders?.forEach { req.setValue($0.value, forHTTPHeaderField: $0.key) }
                if req.value(forHTTPHeaderField: "User-Agent") == nil {
                    req.setValue(NetworkConstants.fullUserAgent, forHTTPHeaderField: "User-Agent")
                }
                CookiePersistenceService.shared.applyCayRequestCookies(to: &req, source: source, kind: .analyzeUrl)
                return JSBrowserNavigationRequest(request: req)
            }()
            let request = JSBrowserRequest(
                url: url, title: title, html: html, jsInjection: jsInjection, refetchAfterSuccess: refetchAfterSuccess,
                source: source, sourceKey: source.id, presentationContext: presentationContext,
                runtimeContext: runtimeCtx, navigationRequest: navReq
            )
            if !awaitResult {
                SourceVerificationCoordinator.shared.presentBrowserSideEffect(request)
                return nil
            }
            guard !Thread.isMainThread else {
                return CayPlatformResponse(url: url, body: "", bodyData: nil, statusCode: 0, headers: [:], multiHeaders: nil, isRedirect: false, cookieHeader: nil)
            }
            if let result = SourceVerificationCoordinator.shared.presentBrowserAwait(request) {
                return CayPlatformResponse(
                    url: result.url.isEmpty ? url : result.url, body: result.body, bodyData: nil,
                    statusCode: 200, headers: [:], multiHeaders: nil, isRedirect: false,
                    cookieHeader: result.cookieHeader.isEmpty ? nil : result.cookieHeader
                )
            }
            return CayPlatformResponse(url: url, body: "", bodyData: nil, statusCode: 0, headers: [:], multiHeaders: nil, isRedirect: false, cookieHeader: nil)

        case "toast":
            if executionPolicy == .batch { return nil }
            let msg = (meta["message"] as? String) ?? (metaJson ?? "")
            let isLong = (meta["isLong"] as? Bool) ?? false
            JSToastBridge.post(msg, isLong: isLong)
            return nil

        case "openUrl":
            if executionPolicy == .batch { return nil }
            JSOpenBridge.post(
                name: (meta["name"] as? String) ?? "url",
                url: meta["url"] as? String,
                title: (meta["title"] as? String) ?? (meta["mimeType"] as? String),
                origin: meta["origin"] as? String,
                sourceKey: source.id,
                presentationContext: presentationContext
            )
            return nil

        case "copyText":
            let text = (meta["text"] as? String) ?? (metaJson ?? "")
            DispatchQueue.main.async { UIPasteboard.general.string = text }
            return nil

        default:
            return nil
        }
    }

    // 3. WebKit cookie mirror driven by JVM CookieStore
    func webCookies(withOp op: String, payloadJson: String?) -> String? {
        switch op {
        case "sync":
            let dict = CayPlatformRequestExecutor.parseDict(payloadJson)
            if let url = dict["url"] as? String, let cookie = dict["cookie"] as? String {
                let isPersistent = (dict["isPersistent"] as? Bool) ?? true
                CookiePersistenceService.shared.syncToWKCookieStore(url: url, cookie: cookie, sourceUrl: source.id, isPersistent: isPersistent)
            }
            return "ok"
        case "removeKey":
            let dict = CayPlatformRequestExecutor.parseDict(payloadJson)
            if let url = dict["url"] as? String, let name = dict["name"] as? String {
                CookiePersistenceService.shared.removeWKCookieKey(forUrl: url, name: name, sourceUrl: source.id)
            }
            return "ok"
        case "clear":
            if let url = payloadJson, !url.isEmpty {
                CookiePersistenceService.shared.clearWKCookies(forUrl: url, sourceUrl: source.id)
            }
            return "ok"
        case "clearAll":
            CookiePersistenceService.shared.clearAllPlatformCookieStores()
            return "ok"
        case "clearSession":
            CookiePersistenceService.shared.clearSessionWKCookies(sourceUrl: source.id)
            return "ok"
        default:
            return nil
        }
    }

    // 4. Platform store & OS queries ("store.op", "entity.get", "deviceInfo", "evalPac", "icloudRoot", "uiAppearance")
    func platformQuery(withOp op: String, payloadJson: String?) -> String? {
        switch op {
        case "store.op":
            return CayStateStore.shared.handleStoreOp(payloadJson: payloadJson)
        case "deviceInfo":
            return Self.buildDeviceInfoJson()
        case "evalPac":
            let map = CayPlatformRequestExecutor.parseHeaderMap(payloadJson)
            guard let script = map["script"], let targetUrl = map["url"] else { return nil }
            return PlatformNetworkMonitor.shared.evalPacJson(script: script, targetUrl: targetUrl)
        case "icloudRoot":
            // Cay 3.0 起下线 iCloud 容器访问；保留该 op 以兼容书源 JS 协议调用，返回 nil 表示无容器。
            return nil
        case "uiAppearance":
            return Self.buildRuntimeConfigJson()
        case "entity.get":
            return CayHostEntityStore.queryJson(payloadJson: payloadJson)
        default:
            return nil
        }
    }

    // 5. Unidirectional JVM -> Swift UI domain events
    func onDomainEvent(withTopic topic: String, payloadJson: String?) {
        switch topic {
        case "cancelSubTask":
            if let tid = payloadJson?.trimmingCharacters(in: .whitespacesAndNewlines), !tid.isEmpty {
                CayIOCancellation.trigger(taskId: tid)
            }
            return
        case "sourceDebug", "sourceCheck", "bookSearch", "changeSource", "changeCover":
            onEvent?(topic, payloadJson)
            return
        default:
            break
        }
        let dict = CayPlatformRequestExecutor.parseDict(payloadJson)
        switch topic {
        case "log":
            let msg = (dict["message"] as? String) ?? (payloadJson ?? "")
            DebugCapture.shared.appendJsLog(msg)
            Logger.debug("[CayEngine][JS] \(msg)")
        case "explore":
            if (dict["op"] as? String) == "refresh" {
                let sourceKey = source.id
                DispatchQueue.main.async {
                    NotificationCenter.default.post(name: Notification.Name("JSBridgeRefreshExplore"), object: nil, userInfo: ["sourceKey": sourceKey])
                }
            }
        case "readAloud":
            if (dict["op"] as? String) == "clearTtsCache", let ttsId = httpTtsId {
                Task { @MainActor in HttpTtsAudioCache.shared.remove(sourceID: ttsId) }
            }
        case "reader":
            if let op = dict["op"] as? String {
                let sourceKey = source.id
                DispatchQueue.main.async {
                    NotificationCenter.default.post(name: Notification.Name("JSBridge_\(op)"), object: nil, userInfo: ["sourceKey": sourceKey, "payload": payloadJson ?? ""])
                }
            }
        default:
            break
        }
    }

    static func buildRuntimeConfigJson(defaults d: UserDefaults = .standard) -> String? {
        let dark = SystemAppearanceDispatcher.latestIsDark.value
        let bgLight = normalizedHex(d.string(forKey: "backgroundColorLight") ?? (dark ? nil : d.string(forKey: "backgroundColor")), fallback: "#F7F3E9")
        let bgNight = normalizedHex(d.string(forKey: "backgroundColorDark") ?? (dark ? d.string(forKey: "backgroundColor") : nil), fallback: "#1C1C1E")
        let fgLight = normalizedHex(d.string(forKey: "textColorLight") ?? (dark ? nil : d.string(forKey: "textColor")), fallback: "#3E3D3B")
        let fgNight = normalizedHex(d.string(forKey: "textColorDark") ?? (dark ? d.string(forKey: "textColor") : nil), fallback: "#ADADAD")
        let ac = normalizedHex(d.string(forKey: dark ? "ttsHighlightColorDark" : "ttsHighlightColorLight"), fallback: "#4A90E2")
        let sz = d.double(forKey: "fontSize")
        let indentCount: Int = d.object(forKey: "textIndent") != nil ? max(0, min(8, d.integer(forKey: "textIndent"))) : 2
        let indent = d.string(forKey: "paragraphIndent") ?? String(repeating: "　", count: indentCount)
        let lineSpacing = d.object(forKey: "lineSpacing") != nil ? Int(d.double(forKey: "lineSpacing").rounded()) : 12
        let paragraphSpacing = d.object(forKey: "paragraphSpacing") != nil ? Int(d.double(forKey: "paragraphSpacing").rounded()) : 2
        let letterSpacing = d.object(forKey: "letterSpacing") != nil ? Float(d.double(forKey: "letterSpacing")) : 0.1
        let rawThreadCount: Int? = d.object(forKey: "searchThreadCount") != nil
            ? d.integer(forKey: "searchThreadCount")
            : (d.object(forKey: "threadCount") != nil ? d.integer(forKey: "threadCount") : nil)
        let threadCount = rawThreadCount.map { max(1, min(16, $0)) } ?? 8
        let cfg: [String: Any] = [
            "androidId": JSBridgeDeviceIdentifier.value ?? "cay-ios-device",
            "userAgent": NetworkConstants.fullUserAgent,
            "sandboxRootPath": sandboxDirectory.path,
            "isDark": dark,
            "bgStr": bgLight,
            "bgStrNight": bgNight,
            "textColor": fgLight,
            "textColorNight": fgNight,
            "accentColor": ac,
            "textSize": sz > 0 ? Int(sz.rounded()) : 18,
            "lineSpacingExtra": lineSpacing,
            "paragraphSpacing": paragraphSpacing,
            "letterSpacing": letterSpacing,
            "paragraphIndent": indent,
            "threadCount": threadCount,
            "debugRecording": DebugCapture.shared.isEnabled
        ]
        return (try? JSONSerialization.data(withJSONObject: cfg)).flatMap { String(data: $0, encoding: .utf8) }
    }

    private static func buildDeviceInfoJson() -> String? {
        var info: [String: Any] = [
            "androidId": JSBridgeDeviceIdentifier.value ?? "cay-ios-device",
            "userAgent": NetworkConstants.fullUserAgent,
            "sandboxRootPath": Self.sandboxDirectory.path
        ]
        if let rawSettings = CFNetworkCopySystemProxySettings()?.takeRetainedValue() as? [String: Any] {
            if (rawSettings[kCFNetworkProxiesHTTPEnable as String] as? NSNumber)?.intValue == 1,
               let host = rawSettings[kCFNetworkProxiesHTTPProxy as String] as? String, !host.isEmpty,
               let port = (rawSettings[kCFNetworkProxiesHTTPPort as String] as? NSNumber)?.intValue, port > 0 {
                info["httpProxyHost"] = host; info["httpProxyPort"] = port
            }
            if (rawSettings["HTTPSEnable"] as? NSNumber)?.intValue == 1,
               let host = rawSettings["HTTPSProxy"] as? String, !host.isEmpty,
               let port = (rawSettings["HTTPSPort"] as? NSNumber)?.intValue, port > 0 {
                info["httpsProxyHost"] = host; info["httpsProxyPort"] = port
            }
            if (rawSettings["SOCKSEnable"] as? NSNumber)?.intValue == 1,
               let host = rawSettings["SOCKSProxy"] as? String, !host.isEmpty,
               let port = (rawSettings["SOCKSPort"] as? NSNumber)?.intValue, port > 0 {
                info["socksProxyHost"] = host; info["socksProxyPort"] = port
            }
            if let exceptions = rawSettings["ExceptionsList"] as? [String], !exceptions.isEmpty {
                info["proxyExceptions"] = exceptions
            }
            if (rawSettings["ProxyAutoConfigEnable"] as? NSNumber)?.intValue == 1,
               let pac = rawSettings["ProxyAutoConfigURLString"] as? String, !pac.isEmpty {
                info["pacUrl"] = pac
            }
        }
        return (try? JSONSerialization.data(withJSONObject: info)).flatMap { String(data: $0, encoding: .utf8) }
    }

    private static func normalizedHex(_ raw: String?, fallback: String) -> String {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return fallback }
        return trimmed.hasPrefix("#") ? trimmed : "#\(trimmed)"
    }

    private static var sandboxDirectory: URL {
        CayStoragePaths.jsSandboxDirectory
    }
}
