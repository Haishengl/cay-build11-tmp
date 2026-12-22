import Foundation
import os

nonisolated struct HTTPResponse {
    var status: Int
    var url: String
    var headers: [String: String]
    var body: String

    var json: JSONValue? { JSONValue.parse(body) }

    func toJSON() -> [String: Any] {
        ["status": status, "url": url, "headers": headers, "body": body]
    }
}

nonisolated enum HTTPError: LocalizedError {
    case invalidURL(String)
    case badStatus(Int, String)
    case transport(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL(let u): return "URL 无效：\(u)"
        case .badStatus(let code, let u): return "HTTP \(code)：\(u)"
        case .transport(let m): return m
        }
    }
}


nonisolated final class CookieJar {
    nonisolated(unsafe) static let shared = CookieJar()
    private let storage = HTTPCookieStorage.shared

    func cookieString(for url: URL?) -> String {
        guard let url, let cookies = storage.cookies(for: url) else { return "" }
        return cookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
    }

    func set(_ cookie: String, for rawURL: String) {
        let url = Self.normalize(rawURL)
        for piece in cookie.split(separator: ";") {
            let pair = piece.trimmingCharacters(in: .whitespaces)
            guard let eq = pair.firstIndex(of: "=") else { continue }
            let name = String(pair[pair.startIndex..<eq]).trimmingCharacters(in: .whitespaces)
            let value = String(pair[pair.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            
            
            guard !name.isEmpty, !Self.cookieAttributes.contains(name.lowercased()) else { continue }
            let props: [HTTPCookiePropertyKey: Any] = [
                .name: name, .value: value, .path: "/",
                .domain: url.host ?? "",
                .originURL: url,
                .version: 0
            ]
            if let c = HTTPCookie(properties: props) { storage.setCookie(c) }
        }
    }

    
    static let cookieAttributes: Set<String> = [
        "path", "domain", "expires", "max-age", "samesite",
        "secure", "httponly", "priority", "partitioned"
    ]

    func remove(for rawURL: String) {
        let url = Self.normalize(rawURL)
        guard let cookies = storage.cookies(for: url) else { return }
        cookies.forEach { storage.deleteCookie($0) }
    }

    
    
    
    
    
    
    
    func scopedCookieString(for rawURL: String, sourceBaseURL: String) -> String {
        let req = Self.normalize(rawURL)
        let src = Self.normalize(sourceBaseURL)
        guard let reqHost = req.host, let srcHost = src.host else { return "" }
        guard Self.isSameSite(reqHost, srcHost) else { return "" }
        return cookieString(for: req)
    }

    
    private static func isSameSite(_ a: String, _ b: String) -> Bool {
        let a = a.lowercased(), b = b.lowercased()
        return a == b || a.hasSuffix("." + b) || b.hasSuffix("." + a)
    }

    static func normalize(_ raw: String) -> URL {
        if let url = URL(string: raw), url.scheme != nil { return url }
        if let url = URL(string: "https://" + raw) { return url }
        return URL(string: "https://localhost")!
    }
}

nonisolated final class HTTPClient: @unchecked Sendable {
    static let shared = HTTPClient()
    
    static let defaultUA = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"

    private let session: URLSession
    private var cache: [String: (date: Date, response: HTTPResponse)] = [:]
    private let cacheLock = OSAllocatedUnfairLock<Void>()
    private var rateSlots: [String: Date] = [:]
    private let rateLock = OSAllocatedUnfairLock<Void>()

    private func concurrentRateDelay(for source: BookSource) -> TimeInterval {
        guard let raw = source.concurrentRate else { return 0 }
        let parts = raw.split(separator: "/")
        guard parts.count == 2,
              let count = Double(parts[0].trimmingCharacters(in: .whitespaces)),
              let seconds = Double(parts[1].trimmingCharacters(in: .whitespaces)),
              count > 0, seconds > 0 else { return 0 }
        let interval = seconds / count
        return rateLock.withLock { () -> TimeInterval in
            let now = Date()
            let next = (rateSlots[source.id] ?? .distantPast).addingTimeInterval(interval)
            let delay = max(0, next.timeIntervalSince(now))
            rateSlots[source.id] = now.addingTimeInterval(delay + interval)
            return delay
        }
    }

    private func loginHeaders(for source: BookSource) -> [String: String] {
        let store = SourceStore(sourceId: source.id)
        var result: [String: String] = [:]
        if let object = store.get("loginHeaders")?.objectValue {
            for (key, value) in object where !value.text.isEmpty { result[key] = value.text }
        }
        if let raw = store.get("loginHeader")?.text, !raw.isEmpty {
            for line in raw.split(separator: "\n") {
                let parts = line.split(separator: ":", maxSplits: 1)
                guard parts.count == 2 else { continue }
                let key = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
                let value = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
                if !key.isEmpty, !value.isEmpty { result[key] = value }
            }
        }
        return result
    }

    init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 20
        config.httpCookieStorage = HTTPCookieStorage.shared
        config.httpCookieAcceptPolicy = .always
        config.httpShouldSetCookies = true
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: config)
    }

    
    func send(spec: CayRequestSpec, source: BookSource, ctx: RunContext,
              extraHeaders: [String: String] = [:]) async throws -> HTTPResponse {
        let rateDelay = concurrentRateDelay(for: source)
        if rateDelay > 0 { try? await Task.sleep(nanoseconds: UInt64(min(rateDelay, 30) * 1_000_000_000)) }
        let urlString = render(spec.url, ctx: ctx, node: nil, baseUrl: source.baseUrl)
        let method = (spec.method ?? (spec.body == nil ? "GET" : "POST")).uppercased()
        var headers: [String: String] = [
            "User-Agent": RuntimeConfig.userAgent.isEmpty ? Self.defaultUA : RuntimeConfig.userAgent
        ]
        for (k, v) in source.headers ?? [:] {
            let rendered = render(v, ctx: ctx, node: nil, baseUrl: source.baseUrl)
            if !rendered.isEmpty { headers[k] = rendered }
        }
        for (k, v) in spec.headers ?? [:] {
            let rendered = render(v, ctx: ctx, node: nil, baseUrl: source.baseUrl)
            if !rendered.isEmpty { headers[k] = rendered }
        }
        for (k, v) in extraHeaders where !v.isEmpty { headers[k] = v }
        for (k, v) in loginHeaders(for: source) where !v.isEmpty { headers[k] = v }

        let body = spec.body.map { render($0, ctx: ctx, node: nil, baseUrl: source.baseUrl) }
        let absoluteURL = resolve(urlString, baseUrl: source.baseUrl)
        
        let timeout = spec.timeout ?? source.timeout
        return try await perform(urlString: absoluteURL, method: method, headers: headers,
                                 body: body, charset: spec.charset, useCache: method == "GET",
                                 timeout: timeout, cookieJarEnabled: source.enabledCookieJar != false)
    }

    
    
    func perform(urlString: String, method: String, headers: [String: String],
                 body: String?, charset: String?, useCache: Bool,
                 timeout: TimeInterval? = nil,
                 challengeRetried: Bool = false,
                 cookieJarEnabled: Bool = true) async throws -> HTTPResponse {
        let resolved = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: resolved) else { throw HTTPError.invalidURL(urlString) }
        if !NetworkMonitor.shared.allowed {
            CayLog.warn("http", "已开启「仅 Wi-Fi 联网」，跳过请求：\(resolved)")
            throw HTTPError.transport("已开启「仅 Wi-Fi 联网」，当前为移动网络")
        }

        var allHeaders = headers
        if allHeaders["Content-Type"] == nil, let body {
            let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("{") || trimmed.hasPrefix("[") {
                allHeaders["Content-Type"] = "application/json"
            } else if !trimmed.isEmpty {
                allHeaders["Content-Type"] = "application/x-www-form-urlencoded"
            }
        }
        if cookieJarEnabled && allHeaders["Cookie"] == nil {
            let cookie = CookieJar.shared.cookieString(for: url)
            if !cookie.isEmpty { allHeaders["Cookie"] = cookie }
        }

        
        
        
        
        
        
        var effectiveURL = url
        var effectiveBody = body
        if let body, !body.isEmpty, method == "GET" || method == "HEAD" {
            if let merged = Self.mergedQueryURL(url, body: body) {
                effectiveURL = merged
                effectiveBody = nil
                CayLog.warn("http", "\(method) 带 body：URLSession 不允许 GET 携带 body（发了必 -1103），已把 body 还原成 query 参数发出：\(merged.absoluteString)")
            } else {
                effectiveBody = nil
                CayLog.warn("http", "\(method) 带 body：URLSession 不允许 GET 携带 body（发了必 -1103），且该 body 无法还原成 query 参数，已忽略 \(body.count) 字节：\(CayLog.snippet(body, limit: 80))；请改用 POST 或把参数放进 query")
            }
        }

        let cacheKey = "\(method) \(effectiveURL.absoluteString) \(allHeaders.sorted { $0.key < $1.key }.description) \(effectiveBody ?? "")"
        if useCache {
            let cached = cacheLock.withLock { () -> HTTPResponse? in
                if let hit = cache[cacheKey], Date().timeIntervalSince(hit.date) < 30 {
                    return hit.response
                }
                return nil
            }
            if let hit = cached {
                CayLog.debug("http", "缓存命中（30 秒内）：\(effectiveURL.absoluteString)")
                return hit
            }
        }

        var request = URLRequest(url: effectiveURL)
        request.httpMethod = method
        
        let effectiveTimeout = timeout.map { max($0, 1) } ?? max(RuntimeConfig.timeout, 5)
        request.timeoutInterval = effectiveTimeout
        for (k, v) in allHeaders { request.setValue(v, forHTTPHeaderField: k) }
        if let body = effectiveBody, !body.isEmpty {
            request.httpBody = body.data(using: .utf8)
        }

        let started = CFAbsoluteTimeGetCurrent()
        let bodyHint = body.map { " body=\(CayLog.snippet($0, limit: 160))" } ?? ""
        CayLog.debug("http", "→ \(method) \(resolved)\(bodyHint)")

        var http: HTTPURLResponse!
        var finalURL: String = resolved
        let data: Data
        do {
            
            
            let (asyncBytes, resp) = try await session.bytes(for: request)
            guard let r = resp as? HTTPURLResponse else {
                CayLog.error("http", "非 HTTP 响应：\(resolved)")
                throw HTTPError.transport("非 HTTP 响应")
            }
            http = r
            finalURL = r.url?.absoluteString ?? resolved
            let maxBytes = RuntimeConfig.maxResponseBytes
            var collected = Data()
            collected.reserveCapacity(min(maxBytes, 1_048_576))
            
            
            for try await chunk in asyncBytes {
                collected.append(chunk)
                if collected.count > maxBytes {
                    CayLog.error("http", "✗ \(method) \(finalURL) 响应体过大（> \(maxBytes)B），已中止")
                    throw HTTPError.transport("响应体超过 \(maxBytes) 字节上限，已中止")
                }
            }
            data = collected
        } catch let e as HTTPError {
            throw e
        } catch {
            let ms = Int((CFAbsoluteTimeGetCurrent() - started) * 1000)
            CayLog.error("http", "✗ \(method) \(resolved) 失败（\(ms)ms）：\(error.localizedDescription)")
            throw HTTPError.transport(error.localizedDescription)
        }
        var headerDict: [String: String] = [:]
        for (k, v) in http.allHeaderFields {
            headerDict[String(describing: k).lowercased()] = String(describing: v)
        }
        let text = Self.decodeBody(data, charset: charset, response: http)

        let elapsed = Int((CFAbsoluteTimeGetCurrent() - started) * 1000)
        let result = HTTPResponse(status: http.statusCode, url: finalURL, headers: headerDict, body: text)
        if http.statusCode >= 200 && http.statusCode < 400 {
            CayLog.info("http", "← \(http.statusCode) \(elapsed)ms \(data.count)B \(finalURL)")
        } else {
            CayLog.warn("http", "← \(http.statusCode) \(elapsed)ms \(finalURL) 响应=\(CayLog.snippet(text, limit: 120))")
        }
        if CayChallenge.enabled,
           let kind = CayChallengeDetector.detect(status: result.status, headers: result.headers, body: result.body) {
            let host = effectiveURL.host ?? resolved
            CayLog.warn("http", "疑似\(kind.rawValue)：\(finalURL)（HTTP \(result.status)）")
            if challengeRetried {
                throw CayChallengeError.needsVerification(host: host, kind: kind)
            }
            guard CayChallenge.interactive else {
                throw CayChallengeError.needsVerification(host: host, kind: kind)
            }
            let challengeUA = allHeaders["User-Agent"] ?? Self.defaultUA
            let solved = await CayChallengeSolver.shared.solve(url: finalURL, userAgent: challengeUA)
            if solved {
                CayLog.info("http", "人机验证已通过，重试：\(resolved)")
                var retryHeaders = headers
                retryHeaders["Cookie"] = nil   
                if retryHeaders["User-Agent"] == nil { retryHeaders["User-Agent"] = challengeUA }
                return try await perform(urlString: urlString, method: method, headers: retryHeaders,
                                         body: body, charset: charset, useCache: false,
                                         timeout: timeout, challengeRetried: true, cookieJarEnabled: cookieJarEnabled)
            }
            throw CayChallengeError.needsVerification(host: host, kind: kind)
        }
        if statusIsOK(result.status) {
            cacheLock.withLock {
                cache[cacheKey] = (Date(), result)
                if cache.count > 200 { cache.removeAll() }
            }
        }
        return result
    }

    
    
    
    
    func performData(urlString: String, method: String, headers: [String: String],
                     body: Data?, timeout: TimeInterval?,
                     cookieJarEnabled: Bool = true) async throws
        -> (data: Data, status: Int, headers: [String: String]) {
        let resolved = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: resolved) else { throw HTTPError.invalidURL(urlString) }
        if !NetworkMonitor.shared.allowed {
            CayLog.warn("http", "已开启「仅 Wi-Fi 联网」，跳过请求：\(resolved)")
            throw HTTPError.transport("已开启「仅 Wi-Fi 联网」，当前为移动网络")
        }
        var allHeaders = headers
        if cookieJarEnabled && allHeaders["Cookie"] == nil {
            let cookie = CookieJar.shared.cookieString(for: url)
            if !cookie.isEmpty { allHeaders["Cookie"] = cookie }
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = timeout.map { max($0, 1) } ?? max(RuntimeConfig.timeout, 5)
        for (key, value) in allHeaders { request.setValue(value, forHTTPHeaderField: key) }
        if let body, !body.isEmpty { request.httpBody = body }

        let maxBytes = RuntimeConfig.maxResponseBytes
        var collected = Data()
        do {
            let (asyncBytes, resp) = try await session.bytes(for: request)
            guard let http = resp as? HTTPURLResponse else { throw HTTPError.transport("非 HTTP 响应") }
            for try await chunk in asyncBytes {
                collected.append(chunk)
                if collected.count > maxBytes {
                    throw HTTPError.transport("响应体超过 \(maxBytes) 字节上限，已中止")
                }
            }
            var headerDict: [String: String] = [:]
            for (key, value) in http.allHeaderFields {
                headerDict[String(describing: key).lowercased()] = String(describing: value)
            }
            CayLog.info("http", "← \(http.statusCode) \(collected.count)B \(resolved)（二进制）")
            return (collected, http.statusCode, headerDict)
        } catch let error as HTTPError {
            throw error
        } catch {
            CayLog.error("http", "✗ \(method) \(resolved) 失败：\(error.localizedDescription)")
            throw HTTPError.transport(error.localizedDescription)
        }
    }

    
    
    
    
    
    static func mergedQueryURL(_ url: URL, body: String) -> URL? {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var pairs: [URLQueryItem] = []
        if trimmed.hasPrefix("{"), let data = trimmed.data(using: .utf8),
           let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            
            
            for key in obj.keys.sorted() {
                guard let value = obj[key] else { continue }
                pairs.append(contentsOf: queryValues(for: key, value: value))
            }
        } else {
            
            
            for chunk in trimmed.split(separator: "&") {
                let kv = chunk.split(separator: "=", maxSplits: 1).map(String.init)
                guard let key = kv.first, !key.isEmpty else { continue }
                guard kv.count > 1 else { return nil }
                pairs.append(URLQueryItem(name: key, value: kv[1]))
            }
        }
        guard !pairs.isEmpty else { return nil }
        guard var comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        var items = comps.queryItems ?? []
        let bodyNames = Set(pairs.map(\.name))
        
        
        items.removeAll { bodyNames.contains($0.name) }
        for pair in pairs {
            
            items.append(URLQueryItem(name: pair.name.removingPercentEncoding ?? pair.name,
                                      value: (pair.value ?? "").removingPercentEncoding ?? pair.value))
        }
        comps.queryItems = items
        return comps.url
    }

    
    
    
    
    private static func queryValues(for key: String, value: Any) -> [URLQueryItem] {
        if value is NSNull { return [] }
        if let number = value as? NSNumber {
            
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                return [URLQueryItem(name: key, value: number.boolValue ? "true" : "false")]
            }
            return [URLQueryItem(name: key, value: number.stringValue)]
        }
        if let dict = value as? [String: Any] {
            return [URLQueryItem(name: key, value: jsonString(dict))]
        }
        if let list = value as? [Any] {
            
            return list.flatMap { element -> [URLQueryItem] in
                if let d = element as? [String: Any] {
                    return [URLQueryItem(name: key, value: jsonString(d))]
                }
                return queryValues(for: key, value: element)
            }
        }
        return [URLQueryItem(name: key, value: String(describing: value))]
    }

    
    private static func jsonString(_ dict: [String: Any]) -> String {
        guard JSONSerialization.isValidJSONObject(dict),
              let data = try? JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys]) else {
            return "{}"
        }
        return String(data: data, encoding: .utf8) ?? "{}"
    }

    func statusIsOK(_ code: Int) -> Bool { code >= 200 && code < 400 }

    func clearCache() {
        cacheLock.withLock { cache.removeAll() }
    }

    

    func render(_ template: String, ctx: RunContext, node: JSONValue?, baseUrl: String) -> String {
        TemplateEngine.render(template, ctx: ctx.flattened(), node: node, baseUrl: baseUrl)
    }

    func resolve(_ urlString: String, baseUrl: String) -> String {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://") { return trimmed }
        guard let base = URL(string: baseUrl) else { return trimmed }
        return URL(string: trimmed, relativeTo: base)?.absoluteString ?? trimmed
    }

    static func splitInlineRequest(_ raw: String) -> (url: String, config: [String: Any]?) {
        var searchStart = raw.startIndex
        while let range = raw.range(of: ",{", range: searchStart..<raw.endIndex) {
            let candidate = String(raw[range.upperBound...])
            if let data = candidate.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data),
               let dict = obj as? [String: Any] {
                return (String(raw[..<range.lowerBound]), dict)
            }
            searchStart = range.upperBound
        }
        return (raw, nil)
    }

    
    static func explicitCharset(_ charset: String?, response: HTTPURLResponse) -> String? {
        var name = charset?.lowercased()
        if name == nil {
            let contentType = (response.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
            if let range = contentType.range(of: "charset=") {
                name = String(contentType[range.upperBound...])
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\"; "))
            }
        }
        guard let name, !name.isEmpty else { return nil }
        return name
    }

    
    static func encoding(forName name: String) -> String.Encoding {
        switch name.lowercased() {
        case "utf-8", "utf8": return .utf8
        case "gbk", "gb2312", "gb-2312", "gb18030", "gb-18030":
            let cf = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))
            return String.Encoding(rawValue: cf)
        case "big5", "big-5":
            let cf = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.big5.rawValue))
            return String.Encoding(rawValue: cf)
        case "iso-8859-1", "latin1":
            return .isoLatin1
        default:
            return .utf8
        }
    }

    
    static func encoding(for charset: String?, response: HTTPURLResponse) -> String.Encoding {
        explicitCharset(charset, response: response).map { encoding(forName: $0) } ?? .utf8
    }

    
    
    
    
    static func decodeBody(_ data: Data, charset: String?, response: HTTPURLResponse) -> String {
        if let name = explicitCharset(charset, response: response),
           let text = String(data: data, encoding: encoding(forName: name)) {
            return text
        }
        let head = String(decoding: data.prefix(2048), as: UTF8.self).lowercased()
        if let r = head.range(of: #"charset\s*=\s*["']?([a-z0-9_\-]+)"#, options: .regularExpression) {
            let name = head[r].replacingOccurrences(of: #"charset\s*=\s*["']?"#, with: "",
                                                   options: .regularExpression)
            if let text = String(data: data, encoding: encoding(forName: name)) { return text }
        }
        if let text = String(data: data, encoding: .utf8) { return text }
        if let text = String(data: data, encoding: encoding(forName: "gb18030")) { return text }
        
        return String(decoding: data, as: UTF8.self)
    }
}
