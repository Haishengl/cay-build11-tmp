import Foundation

// MARK: - Cay 原生 URL 解析与资源抓取
//
// 替换旧 JVM `source.fetch` action：
// - op=resolveUrl：把书源规则里的 URL 模板渲染成实际请求（补 baseUrl、渲染 {{}} 变量）
// - op=fetch：按渲染后的 URL 发起请求，返回文本或二进制
// - op=decodeImage：书源脚本里的图片解密（imageDecode JS）
//
// 全部用 Cay 引擎的 HTTPClient + TemplateEngine 实现。

nonisolated enum CayFetchService {

    /// 渲染后的请求描述。
    nonisolated struct ResolvedRequest: Sendable {
        var ruleUrl: String?
        var url: String?
        var fullUrl: String?
        var method: String?
        var headers: [String: String]?
        var body: String?
        var encodedForm: String?
    }

    /// 请求结果（文本）。
    nonisolated struct ExecutedResponse: Sendable {
        var url: String?
        var body: String?
        var dataBase64: String?
        var statusCode: Int?
        var headers: [String: String]?
        var redirect: Bool?
        var request: ResolvedRequest?

        var rawBodyData: Data? {
            if let b64 = dataBase64, !b64.isEmpty, let decoded = Data(base64Encoded: b64) {
                return decoded
            }
            return body?.data(using: .utf8)
        }
    }

    // MARK: - URL 解析

    /// 渲染规则里的 URL 模板，返回完整请求描述（不发起网络请求）。
    static func resolveUrl(
        source: BookSource?,
        book: Book? = nil,
        chapter: Chapter? = nil,
        ruleUrl: String,
        baseUrl: String? = nil,
        key: String? = nil,
        page: Int? = nil,
        speakText: String? = nil,
        speakSpeed: Int? = nil,
        infoValues: [String: String]? = nil
    ) throws -> ResolvedRequest {
        let eff = source ?? BookSource(id: baseUrl ?? "", name: "")
        var ctx = makeContext(
            source: eff, book: book, chapter: chapter,
            key: key ?? "", page: page ?? 1
        )
        // 音频地址：书源可声明 speakText / speakSpeed 变量（须在渲染 URL 之前写入，
        // 模板里可能通过 options.speakText 引用）。
        if let speakText {
            ctx.options["speakText"] = .string(speakText)
        }
        if let speakSpeed {
            ctx.options["speakSpeed"] = .number(Double(speakSpeed))
        }
        if let infoValues, !infoValues.isEmpty {
            for (k, v) in infoValues { ctx.options[k] = .string(v) }
        }

        let client = HTTPClient.shared
        let resolvedBase = baseUrl ?? eff.baseUrl ?? eff.id

        // 渲染 URL 模板
        let rendered = client.render(ruleUrl, ctx: ctx, node: nil, baseUrl: resolvedBase)
        let absolute = client.resolve(rendered, baseUrl: resolvedBase)

        // 渲染书源自带 headers
        var headers: [String: String] = [:]
        for (k, v) in eff.headers ?? [:] {
            let value = client.render(v, ctx: ctx, node: nil, baseUrl: resolvedBase)
            if !value.isEmpty { headers[k] = value }
        }

        // 从 URL 里解析 query，body 为空时 GET
        var method = "GET"
        var body: String?
        if let comps = URLComponents(string: absolute), let query = comps.query, !query.isEmpty {
            // 保留 query 供服务端使用
            _ = query
        }

        return ResolvedRequest(
            ruleUrl: ruleUrl,
            url: rendered,
            fullUrl: absolute,
            method: method,
            headers: headers.isEmpty ? nil : headers,
            body: body,
            encodedForm: nil
        )
    }

    /// 解析音频请求地址。
    ///
    /// Cay 规范里音频地址来自章节条目的 `vars.audioUrl`（或 `vars.url`），
    /// 由 Cay 引擎的模板渲染补全 baseUrl。
    static func resolveAudioRequest(
        source: BookSource?,
        book: Book? = nil,
        chapter: Chapter? = nil,
        rawContent: String
    ) throws -> ResolvedRequest? {
        let eff = source ?? BookSource(id: "", name: "")
        var ctx = makeContext(
            source: eff, book: book, chapter: chapter,
            key: "", page: 1
        )
        ctx.options["rawContent"] = .string(rawContent)
        ctx.options["isAudio"] = .bool(true)

        // 候选地址：章节 resourceUrl → 章节 vars.audioUrl → 正文里第一个音频链接
        var candidate: String?
        if let resourceUrl = chapter?.resourceUrl?.trimmingCharacters(in: .whitespacesAndNewlines),
           !resourceUrl.isEmpty {
            candidate = resourceUrl
        }
        if candidate == nil, let vars = chapter?.variable {
            if let dict = try? JSONSerialization.jsonObject(with: Data(vars.utf8)) as? [String: Any] {
                for key in ["audioUrl", "audio", "resourceUrl", "url"] {
                    if let v = dict[key] as? String, !v.isEmpty {
                        candidate = v
                        break
                    }
                }
            }
        }
        if candidate == nil {
            candidate = firstAudioLink(in: rawContent)
        }
        guard let candidate, !candidate.isEmpty else { return nil }

        let client = HTTPClient.shared
        let base = chapter?.url ?? eff.baseUrl ?? eff.id
        let rendered = client.render(candidate, ctx: ctx, node: nil, baseUrl: base)
        let absolute = client.resolve(rendered, baseUrl: base)

        // 音频请求要带上书源 Cookie
        var headers: [String: String] = [:]
        for (k, v) in eff.headers ?? [:] {
            let value = client.render(v, ctx: ctx, node: nil, baseUrl: base)
            if !value.isEmpty { headers[k] = value }
        }
        let cookie = CookieJar.shared.scopedCookieString(for: absolute, sourceBaseURL: eff.baseUrl)
        if !cookie.isEmpty { headers["Cookie"] = cookie }

        return ResolvedRequest(
            ruleUrl: candidate, url: rendered, fullUrl: absolute,
            method: "GET", headers: headers.isEmpty ? nil : headers,
            body: nil, encodedForm: nil
        )
    }

    /// 从正文里抓第一个音频链接。
    private static func firstAudioLink(in content: String) -> String? {
        let pattern = #"(https?://[^\s"'<>]+\.(?:mp3|m4a|aac|flac|wav|ogg)(?:\?[^\s"'<>]*)?)"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        let ns = content as NSString
        let range = NSRange(location: 0, length: ns.length)
        guard let match = regex.firstMatch(in: content, range: range) else { return nil }
        return ns.substring(with: match.range)
    }

    // MARK: - 抓取

    /// 按规则 URL 发起请求，返回文本响应。
    static func executeUrl(
        source: BookSource,
        book: Book? = nil,
        chapter: Chapter? = nil,
        ruleUrl: String,
        baseUrl: String? = nil,
        key: String? = nil,
        page: Int? = nil,
        infoValues: [String: String]? = nil,
        runLoginCheck: Bool = true,
        shouldDecodeImage: Bool = false,
        isCover: Bool = false
    ) async throws -> ExecutedResponse {
        let resolved = try resolveUrl(
            source: source, book: book, chapter: chapter,
            ruleUrl: ruleUrl, baseUrl: baseUrl, key: key, page: page,
            infoValues: infoValues
        )
        guard let fullUrl = resolved.fullUrl, !fullUrl.isEmpty else {
            throw HTTPError.invalidURL(ruleUrl)
        }

        let client = HTTPClient.shared
        let response = try await client.perform(
            urlString: fullUrl,
            method: resolved.method ?? "GET",
            headers: resolved.headers ?? [:],
            body: resolved.body,
            charset: nil,
            useCache: true
        )

        var data = Data(response.body.utf8)
        if shouldDecodeImage {
            data = try await decodeImage(
                source: source, book: book, chapter: chapter,
                imageUrl: fullUrl, inputData: data, isCover: isCover
            )
        }

        return ExecutedResponse(
            url: fullUrl,
            body: response.body,
            dataBase64: data.base64EncodedString(),
            statusCode: response.status,
            headers: response.headers,
            redirect: nil,
            request: resolved
        )
    }

    /// 按规则 URL 抓取二进制资源（音频、封面图等）。
    static func fetchResourceBinary(
        source: BookSource,
        book: Book? = nil,
        chapter: Chapter? = nil,
        ruleUrl: String,
        baseUrl: String? = nil,
        shouldDecodeImage: Bool = false,
        isCover: Bool = false,
        rejectTextContentType: Bool = false
    ) async throws -> Data {
        let resolved = try resolveUrl(
            source: source, book: book, chapter: chapter,
            ruleUrl: ruleUrl, baseUrl: baseUrl
        )
        guard let fullUrl = resolved.fullUrl, !fullUrl.isEmpty else {
            throw HTTPError.invalidURL(ruleUrl)
        }

        let client = HTTPClient.shared
        let (data, status, headers) = try await client.performData(
            urlString: fullUrl,
            method: resolved.method ?? "GET",
            headers: resolved.headers ?? [:],
            body: nil,
            timeout: source.timeout
        )

        if rejectTextContentType {
            let contentType = headers.first { $0.key.lowercased() == "content-type" }?.value.lowercased() ?? ""
            if contentType.contains("text/") || contentType.contains("json") {
                throw HTTPError.transport("资源返回了文本内容（\(contentType)），不是二进制")
            }
        }
        _ = status

        if shouldDecodeImage {
            return try await decodeImage(
                source: source, book: book, chapter: chapter,
                imageUrl: fullUrl, inputData: data, isCover: isCover
            )
        }
        return data
    }

    /// 抓取并解密图片（书源 `imageDecode` JS）。
    static func fetchDecodedImageBytes(
        source: BookSource,
        book: Book? = nil,
        chapter: Chapter? = nil,
        ruleUrl: String,
        baseUrl: String? = nil,
        isCover: Bool = false
    ) async throws -> Data {
        try await fetchResourceBinary(
            source: source, book: book, chapter: chapter,
            ruleUrl: ruleUrl, baseUrl: baseUrl,
            shouldDecodeImage: true, isCover: isCover
        )
    }

    /// 用书源的 coverDecodeJs 解密图片数据。
    static func decodeImage(
        source: BookSource,
        book: Book? = nil,
        chapter: Chapter? = nil,
        imageUrl: String,
        inputData: Data,
        isCover: Bool = false
    ) async throws -> Data {
        let script = isCover
            ? source.coverDecodeJs?.trimmingCharacters(in: .whitespacesAndNewlines)
            : source.coverDecodeJs?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let script, !script.isEmpty else {
            return inputData
        }
        let runner = CaySourceBridge.makeRunner(source)
        return try await runner.runImageDecode(
            script: script, imageUrl: imageUrl, data: inputData
        )
    }

    // MARK: - 辅助

    private static func makeContext(
        source: BookSource,
        book: Book?,
        chapter: Chapter?,
        key: String,
        page: Int
    ) -> RunContext {
        var ctx = RunContext(source: source)
        ctx.key = key
        ctx.page = page
        ctx.pageIndex = max(0, page - 1)
        if let book {
            ctx.book = CaySourceBridge.cayBook(from: book, source: source)
        }
        if let chapter {
            ctx.chapter = CaySourceBridge.cayChapter(from: chapter, source: source)
        }
        // 书源存储的变量（登录态、用户信息等）
        ctx.options = SourceRunner.mergeOptions(source: source, stored: [:])
        return ctx
    }
}
