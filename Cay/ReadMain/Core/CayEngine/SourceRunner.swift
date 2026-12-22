import Foundation

nonisolated enum SourceError: LocalizedError {
    case missingOperation(String)
    case emptyResult(String)
    case remote(String)
    case content(String)

    var errorDescription: String? {
        switch self {
        case .missingOperation(let n): return "书源未定义 \(n) 操作"
        case .emptyResult(let n): return "\(n) 没有返回结果"
        case .remote(let m): return m
        case .content(let m): return "正文提取失败：\(m)"
        }
    }
}


nonisolated final class SourceRunner: @unchecked Sendable {
    let source: BookSource
    let store: SourceStore
    let js: JSRuntime

    private var options: [String: JSONValue]
    private var login: [String: JSONValue]
    private let traceSink: ((String) -> Void)?
    private(set) var traceEnabled = false

    init(source: BookSource, options: [String: JSONValue] = [:], login: [String: JSONValue] = [:],
         logHandler: ((String) -> Void)? = nil,
         webViewHost: WebViewHost? = nil) {
        self.source = source
        self.store = SourceStore(sourceId: source.id)
        self.options = SourceRunner.mergeOptions(source: source, stored: options)
        self.login = login
        self.traceSink = logHandler
        self.js = JSRuntime(source: source, store: store)
        js.webViewHost = webViewHost ?? CayWebViewLoginHost.shared
        js.setOptions(self.options)
        js.setLogin(login)
        js.logHandler = { message in
            logHandler?("[\(source.name)] \(message)")
            CayLog.info("js", "[\(source.name)] \(message)")
        }
    }

    
    func setTracing(_ on: Bool) {
        traceEnabled = on
        js.traceEnabled = on
    }

    private func trace(_ text: String) {
        guard traceEnabled else { return }
        traceSink?("[\(source.name)] \(text)")
        CayLog.debug("rule", "[\(source.name)] \(text)")
    }

    
    
    private func traceField(_ label: String, rule: String, value: JSONValue) {
        guard traceEnabled else { return }
        trace("[rule] ▸ \(label) ← \(CayLog.snippet(rule, limit: 56)) ⇒ \(JSRuntime.summary(value))")
    }

    static func mergeOptions(source: BookSource, stored: [String: JSONValue]) -> [String: JSONValue] {
        var result: [String: JSONValue] = [:]
        for field in source.options ?? [] {
            if let def = field.defaultValue { result[field.key] = def }
        }
        for (k, v) in stored { result[k] = v }
        return result
    }

    func update(options: [String: JSONValue]? = nil, login: [String: JSONValue]? = nil) {
        if let options {
            self.options = SourceRunner.mergeOptions(source: source, stored: options)
            js.setOptions(self.options)
        }
        if let login {
            self.login = login
            js.setLogin(login)
        }
    }

    

    
    func commentParagraphCounts(book: CayBook, chapter: CayChapter) async throws -> [CommentCount] {
        guard let op = source.comments?.paragraphCounts else { return [] }
        var ctx = makeContext(book: book, chapter: chapter)
        ctx.page = 1
        let entries = try await run(op, ctx: ctx, name: "段评数").0
        return entries.compactMap { CommentParser.count(from: $0) }
    }

    
    func commentParagraphList(book: CayBook, chapter: CayChapter, paragraph: Int,
                              paragraphKey: String?, page: Int, cursor: String) async throws -> CommentPage {
        guard let op = source.comments?.paragraphList else { return CommentPage() }
        var ctx = makeContext(book: book, chapter: chapter)
        ctx.paragraph = paragraph
        ctx.paragraphKey = paragraphKey
        ctx.page = page
        ctx.cursor = cursor
        let (entries, meta) = try await run(op, ctx: ctx, name: "段评列表")
        return Self.commentPage(entries: entries, meta: meta, emoji: source.comments?.emoji)
    }

    
    func commentHot(book: CayBook, chapter: CayChapter) async throws -> [BookComment] {
        guard let op = source.comments?.hot else { return [] }
        var ctx = makeContext(book: book, chapter: chapter)
        ctx.page = 1
        let entries = try await run(op, ctx: ctx, name: "热评").0
        return entries.compactMap { CommentParser.comment(from: $0, emoji: source.comments?.emoji) }
    }

    /// 单条评论的回复列表。ctx.comment 传入当前评论的 id/user/content/vars，
    /// 书源可用 {{comment.id}} / {{comment.vars.xxx}} 拼下一页地址。
    func commentReplies(book: CayBook, chapter: CayChapter, comment: BookComment,
                        page: Int = 1, cursor: String = "") async throws -> CommentPage {
        guard let op = source.comments?.replies else { return CommentPage() }
        var ctx = makeContext(book: book, chapter: chapter)
        ctx.page = page
        ctx.cursor = cursor
        var info: [String: Any] = ["id": comment.id]
        if let user = comment.user { info["user"] = user }
        if let content = comment.content { info["content"] = content }
        if let paragraph = comment.paragraph { info["paragraph"] = paragraph }
        info["vars"] = comment.vars.mapValues { $0.any }
        ctx.comment = info
        let (entries, meta) = try await run(op, ctx: ctx, name: "回复列表")
        return Self.commentPage(entries: entries, meta: meta, emoji: source.comments?.emoji)
    }

    
    func commentChapterComments(book: CayBook, chapter: CayChapter, page: Int) async throws -> CommentPage {
        guard let op = source.comments?.chapter else { return CommentPage() }
        var ctx = makeContext(book: book, chapter: chapter)
        ctx.page = page
        let (entries, meta) = try await run(op, ctx: ctx, name: "本章说")
        return Self.commentPage(entries: entries, meta: meta, emoji: source.comments?.emoji)
    }

    
    
    func commentAuthorNote(book: CayBook, chapter: CayChapter) async throws -> AuthorNote? {
        guard let op = source.comments?.authorNote else { return nil }
        var ctx = makeContext(book: book, chapter: chapter)
        ctx.page = 1
        let entries = try await run(op, ctx: ctx, name: "作者说").0
        guard let first = entries.first else { return nil }
        return CommentParser.authorNote(from: first)
    }

    
    private static func commentPage(entries: [JSONValue], meta: [String: JSONValue],
                                    emoji: EmojiSpec?) -> CommentPage {
        var page = CommentPage()
        page.items = entries.compactMap { CommentParser.comment(from: $0, emoji: emoji) }
        page.hasMore = meta["hasMore"]?.boolValue
        page.isEnd = meta["isEnd"]?.boolValue
        page.total = meta["total"].flatMap { v -> Int? in
            if case .number(let n) = v { return Int(n) }
            if case .string(let s) = v { return Int(s) }
            return nil
        }
        if let cursor = meta["cursor"]?.stringValue { page.cursor = cursor }
        return page
    }

    

    
    
    /// 执行一段 JS 并返回字符串结果。
    ///
    /// 对应宿主层的 `webjs.session` 动作：把脚本交给 Cay 的 JS 运行时执行，
    /// 供宿主在需要一次性 JS 计算时调用。
    func runWebScript(_ script: String) async throws -> String {
        let code = script.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty else { return "" }
        let ctx = makeContext()
        js.callTimeout = 600
        defer { js.callTimeout = source.timeout ?? 30 }
        let value = try await js.evaluateRuleExpressionAsync(code: code, value: .null, ctx: ctx.flattened())
        return value.stringValue ?? ""
    }

    /// 付费解锁的执行结果。
    nonisolated struct PayActionResult: Sendable {
        var paid: Bool
        var url: String?
        var result: String
        var updatedBook: Book?
        var updatedChapter: Chapter?
    }

    /// 执行书源 `content.payAction`。
    ///
    /// 脚本返回值约定：
    /// - 对象 `{paid: true, url: "..."}` —— 解锁成功，`url` 是新的章节地址
    /// - 其它值 —— 视为未解锁
    func runPayAction(
        script: String,
        book: Book,
        chapter: Chapter
    ) async throws -> PayActionResult {
        let code = script.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty else {
            throw SourceError.remote("付费动作没有指定脚本")
        }
        var ctx = makeContext()
        ctx.book = CaySourceBridge.cayBook(from: book, source: source)
        ctx.chapter = CaySourceBridge.cayChapter(from: chapter, source: source)
        ctx.options["payAction"] = JSONValue.string(chapter.name)

        js.callTimeout = 600
        defer { js.callTimeout = source.timeout ?? 30 }
        let value = try await js.evaluateRuleExpressionAsync(code: code, value: .null, ctx: ctx.flattened())

        var paid = false
        var url: String?
        if let obj = value.objectValue {
            paid = obj["paid"]?.boolValue ?? false
            url = obj["url"]?.stringValue
        } else if let flag = value.boolValue {
            paid = flag
        }
        return PayActionResult(
            paid: paid,
            url: url,
            result: value.text,
            updatedBook: nil,
            updatedChapter: nil
        )
    }

    /// 执行书源 `content.callBackJs`（阅读事件回调）。
    func runSourceCallback(
        script: String,
        event: String,
        book: Book?,
        chapter: Chapter?,
        result: String?
    ) async throws -> String {
        let code = script.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty else { return "" }
        var ctx = makeContext()
        if let book { ctx.book = CaySourceBridge.cayBook(from: book, source: source) }
        if let chapter { ctx.chapter = CaySourceBridge.cayChapter(from: chapter, source: source) }
        ctx.options["event"] = JSONValue.string(event)
        if let result { ctx.options["result"] = JSONValue.string(result) }

        js.callTimeout = 600
        defer { js.callTimeout = source.timeout ?? 30 }
        let value = try await js.evaluateRuleExpressionAsync(code: code, value: .null, ctx: ctx.flattened())
        return value.text
    }

    /// 阅读器里执行一段书源 JS 的结果。
    nonisolated struct ReaderScriptResult: Sendable {
        var stringValue: String?
        var booleanValue: Bool?
        var isNullOrUndefined: Bool
        var updatedBook: Book?
        var updatedChapter: Chapter?
        var variableMap: [String: String]
    }

    /// 执行阅读器脚本（事件监听、变量注入等）。
    func runReaderScript(
        script: String,
        book: Book?,
        chapter: Chapter?,
        variableMap: [String: String],
        result: Any?,
        baseUrl: String?
    ) async throws -> ReaderScriptResult {
        let code = script.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty else {
            return ReaderScriptResult(
                stringValue: nil, booleanValue: nil, isNullOrUndefined: true,
                updatedBook: book, updatedChapter: chapter, variableMap: variableMap
            )
        }
        var ctx = makeContext()
        if let book { ctx.book = CaySourceBridge.cayBook(from: book, source: source) }
        if let chapter { ctx.chapter = CaySourceBridge.cayChapter(from: chapter, source: source) }
        if let baseUrl { ctx.options["baseUrl"] = JSONValue.string(baseUrl) }
        if !variableMap.isEmpty {
            var vars: [String: JSONValue] = [:]
            for (k, v) in variableMap { vars[k] = JSONValue.string(v) }
            ctx.options["variables"] = .object(vars)
        }
        if let result { ctx.options["result"] = Self.jsonValue(from: result) }

        js.callTimeout = 600
        defer { js.callTimeout = source.timeout ?? 30 }
        let value = try await js.evaluateRuleExpressionAsync(code: code, value: .null, ctx: ctx.flattened())

        var stringValue: String?
        var booleanValue: Bool?
        var isNullOrUndefined = false
        switch value {
        case .string(let s): stringValue = s
        case .bool(let b): booleanValue = b
        case .null: isNullOrUndefined = true
        default: stringValue = value.text
        }
        return ReaderScriptResult(
            stringValue: stringValue,
            booleanValue: booleanValue,
            isNullOrUndefined: isNullOrUndefined,
            updatedBook: book,
            updatedChapter: chapter,
            variableMap: variableMap
        )
    }

    /// 执行 WebView 桥接过来的调用（同步版，供同步回调使用）。
    func runBridgeFunctionSync(
        funName: String,
        jsonArgs: [Any],
        script: String?,
        content: String?,
        book: Book?,
        chapter: Chapter?,
        baseUrl: String?
    ) throws -> String {
        var ctx = makeContext()
        if let book { ctx.book = CaySourceBridge.cayBook(from: book, source: source) }
        if let chapter { ctx.chapter = CaySourceBridge.cayChapter(from: chapter, source: source) }
        if let content { ctx.options["content"] = JSONValue.string(content) }
        if let baseUrl { ctx.options["baseUrl"] = JSONValue.string(baseUrl) }
        let argsArray = jsonArgs.map { Self.jsonValue(from: $0) }
        ctx.options["args"] = .array(argsArray)

        js.callTimeout = 600
        defer { js.callTimeout = source.timeout ?? 30 }

        let trimmedName = funName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedName.isEmpty, trimmedName != "__eval" {
            do {
                let value = try js.callFunctionSyncPublic(trimmedName, ctx: ctx.flattened())
                return value.text
            } catch {
                if let script, !script.isEmpty {
                    let fallback = try js.evaluateRuleExpression(code: script, value: .null, ctx: ctx.flattened())
                    return fallback.text
                }
                throw error
            }
        }

        guard let script, !script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return ""
        }
        let value = try js.evaluateRuleExpression(code: script, value: .null, ctx: ctx.flattened())
        return value.text
    }

    /// 把任意 JSON 值转成 JSONValue。
    static func jsonValue(from any: Any) -> JSONValue {
        guard JSONSerialization.isValidJSONObject(any) else {
            if let s = any as? String { return .string(s) }
            return .null
        }
        guard let data = try? JSONSerialization.data(withJSONObject: any),
              let text = String(data: data, encoding: .utf8),
              let parsed = JSONValue.parse(text) else {
            return .null
        }
        return parsed
    }

    /// 执行 WebView 桥接过来的调用。
    ///
    /// - `funName` 命中书源 script 里定义的函数时直接调用；
    /// - 否则把 `script` 当表达式执行（等价旧实现的 `__eval`）。
    func runBridgeFunction(
        funName: String,
        jsonArgs: [Any],
        script: String?,
        content: String?,
        book: Book?,
        chapter: Chapter?,
        baseUrl: String?
    ) async throws -> String {
        var ctx = makeContext()
        if let book { ctx.book = CaySourceBridge.cayBook(from: book, source: source) }
        if let chapter { ctx.chapter = CaySourceBridge.cayChapter(from: chapter, source: source) }
        if let content { ctx.options["content"] = JSONValue.string(content) }
        if let baseUrl { ctx.options["baseUrl"] = JSONValue.string(baseUrl) }
        // 桥接参数统一放进 args 数组
        let argsArray = jsonArgs.map { Self.jsonValue(from: $0) }
        ctx.options["args"] = .array(argsArray)

        js.callTimeout = 600
        defer { js.callTimeout = source.timeout ?? 30 }

        let trimmedName = funName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedName.isEmpty, trimmedName != "__eval" {
            do {
                let value = try await js.callFunctionAsync(trimmedName, ctx: ctx.flattened())
                return value.text
            } catch {
                // 函数不存在时退回脚本求值
                if let script, !script.isEmpty {
                    let fallback = try await js.evaluateRuleExpressionAsync(
                        code: script, value: .null, ctx: ctx.flattened()
                    )
                    return fallback.text
                }
                throw error
            }
        }

        guard let script, !script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return ""
        }
        let value = try await js.evaluateRuleExpressionAsync(code: script, value: .null, ctx: ctx.flattened())
        return value.text
    }

    /// 用书源的解密 JS 处理图片二进制数据。
    ///
    /// 脚本在书源的 JS 运行时里执行，可访问 `cay.*` 短名 API；
    /// 约定：脚本返回一个 base64 字符串（解密后的图片数据）。
    func runImageDecode(script: String, imageUrl: String, data: Data) async throws -> Data {
        let code = script.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty else { return data }
        var ctx = makeContext()
        ctx.options["imageUrl"] = JSONValue.string(imageUrl)
        ctx.options["imageData"] = JSONValue.string(data.base64EncodedString())
        js.callTimeout = 600
        defer { js.callTimeout = source.timeout ?? 30 }
        let value = try await js.evaluateRuleExpressionAsync(code: code, value: .null, ctx: ctx.flattened())
        guard let text = value.stringValue, !text.isEmpty else { return data }
        // 脚本可能返回 base64，也可能返回普通字符串
        if let decoded = Data(base64Encoded: text, options: [.ignoreUnknownCharacters]), !decoded.isEmpty {
            return decoded
        }
        return data
    }

    /// 发现页动作脚本的执行结果。
    nonisolated struct ExploreActionOutcome: Sendable {
        var infoMap: [String: String]?
    }

    /// 执行发现页控件绑定的 JS 动作。
    ///
    /// 脚本在书源的 JS 运行时里执行，可访问 `cay.*` 短名 API。
    /// 若脚本返回对象且含 `infoMap`，则把它当作筛选状态回传。
    func runExploreActionScript(
        script: String,
        title: String?,
        value: String?,
        url: String?
    ) async throws -> ExploreActionOutcome {
        let code = script.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty else { return ExploreActionOutcome(infoMap: nil) }
        var ctx = makeContext()
        ctx.options["exploreTitle"] = JSONValue.string(title ?? "")
        ctx.options["exploreValue"] = JSONValue.string(value ?? "")
        ctx.options["exploreUrl"] = JSONValue.string(url ?? "")
        js.callTimeout = 600
        defer { js.callTimeout = source.timeout ?? 30 }
        let result = try await js.evaluateRuleExpressionAsync(code: code, value: .null, ctx: ctx.flattened())
        guard let obj = result.objectValue,
              let raw = obj["infoMap"]?.objectValue else {
            return ExploreActionOutcome(infoMap: nil)
        }
        var map: [String: String] = [:]
        for (k, v) in raw {
            map[k] = v.text
        }
        return ExploreActionOutcome(infoMap: map.isEmpty ? nil : map)
    }

    /// 执行发现页的纯 URL 动作（发起一次请求，副作用由书源脚本承担）。
    func runExploreUrlAction(url: String, title: String?, value: String?) async throws {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var ctx = makeContext()
        ctx.options["exploreTitle"] = JSONValue.string(title ?? "")
        ctx.options["exploreValue"] = JSONValue.string(value ?? "")
        let request = CayRequestValue.text(trimmed)
        _ = try await fetch(request, ctx: ctx, opError: nil)
    }

    private func resolveRequest(_ request: CayRequestValue, ctx: RunContext) async throws -> CayRequestSpec {
        var spec = request.spec
        var raw = spec.url.trimmingCharacters(in: .whitespacesAndNewlines)
        for _ in 0..<4 {
            if raw.hasPrefix("@js:") {
                let code = String(raw.dropFirst("@js:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
                let value = try await js.evaluateRuleExpressionAsync(code: code, value: .null, ctx: ctx.flattened())
                raw = value.text.trimmingCharacters(in: .whitespacesAndNewlines)
                continue
            }
            let (urlPart, config) = HTTPClient.splitInlineRequest(raw)
            guard let config else { break }
            spec.url = urlPart
            if let jsCode = config["js"] as? String {
                let value = try await js.evaluateRuleExpressionAsync(code: jsCode, value: .null, ctx: ctx.flattened())
                raw = value.text.trimmingCharacters(in: .whitespacesAndNewlines)
                continue
            }
            if let method = config["method"] as? String { spec.method = method }
            if let body = config["body"] as? String { spec.body = body }
            if let charset = config["charset"] as? String { spec.charset = charset }
            if let timeout = config["timeout"] as? NSNumber { spec.timeout = timeout.doubleValue }
            var headers = spec.headers ?? [:]
            let headerMap = config["headers"] as? [String: Any] ?? config
            for (k, v) in headerMap {
                if let s = v as? String { headers[k] = s }
                else if let n = v as? NSNumber { headers[k] = n.stringValue }
            }
            if !headers.isEmpty { spec.headers = headers }
            break
        }
        return spec
    }

    func runLoginAction(_ action: LoginAction) async throws -> JSONValue {
        let fn = action.call.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !fn.isEmpty else {
            throw SourceError.remote("登录动作「\(action.label)」没有指定 call 函数名")
        }
        let ctx = makeContext()
        
        
        js.callTimeout = 600
        defer { js.callTimeout = source.timeout ?? 30 }
        CayLog.info("source", "[\(source.name)] 执行登录动作：\(action.label)（\(fn)）")
        do {
            let value = try await js.callFunctionAsync(fn, ctx: ctx.flattened())
            CayLog.info("source", "[\(source.name)] 登录动作完成：\(action.label)")
            return value
        } catch {
            CayLog.error("source", "[\(source.name)] 登录动作失败：\(action.label) —— \(error.localizedDescription)")
            throw error
        }
    }

    
    
    
    func checkLogin() async throws -> LoginCheckResult {
        let checkName = source.login?.check?.trimmingCharacters(in: .whitespacesAndNewlines)
        let checkJS = source.loginCheckJs?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let check = (checkName?.isEmpty == false ? checkName : checkJS), !check.isEmpty else {
            throw SourceError.missingOperation("login.check / loginCheckJs")
        }
        let ctx = makeContext()
        js.callTimeout = 600
        defer { js.callTimeout = source.timeout ?? 30 }
        let value = try await js.callFunctionAsync(check, ctx: ctx.flattened())
        if let flag = value.boolValue { return LoginCheckResult(loggedIn: flag, message: nil) }
        let parsed = value.objectValue == nil ? JSONValue.parse(value.text) : value
        guard let obj = parsed?.objectValue else {
            throw SourceError.remote(
                "login.check 必须返回 {loggedIn: 布尔, message?: 字符串}，实际返回：\(value.text)")
        }
        guard let raw = obj["loggedIn"] else {
            throw SourceError.remote("login.check 返回里缺少 loggedIn 字段")
        }
        guard case .bool(let flag) = raw else {
            throw SourceError.remote(
                "login.check 的 loggedIn 必须是布尔值，实际是「\(raw.text)」。请在脚本里明确返回 true / false，不要返回字符串。")
        }
        var message: String? = nil
        if let m = obj["message"] {
            guard case .string(let text) = m else {
                throw SourceError.remote(
                    "login.check 的 message 必须是字符串，实际是「\(m.text)」")
            }
            message = text
        }
        return LoginCheckResult(loggedIn: flag, message: message)
    }

    

    private func makeContext(key: String = "", page: Int = 1, pageIndex: Int = 0,
                             entry: [String: JSONValue] = [:], book: CayBook? = nil,
                             chapter: CayChapter? = nil) -> RunContext {
        var ctx = RunContext(source: source)
        ctx.key = key
        ctx.page = page
        ctx.pageIndex = pageIndex
        ctx.entry = entry
        ctx.book = book
        ctx.chapter = chapter
        ctx.login = login
        ctx.options = options
        ctx.store = store.snapshot()
        return ctx
    }

    

    func search(key: String, page: Int = 1) async throws -> [CayBook] {
        guard let op = source.search else {
            CayLog.error("source", "[\(source.name)] 未定义 search 操作")
            throw SourceError.missingOperation("search")
        }
        CayLog.info("source", "[\(source.name)] 搜索开始：key=\(key) page=\(page)")
        do {
            
            
            let ctx = makeContext(key: key, page: page, pageIndex: page - 1)
            let entries = try await run(op, ctx: ctx, name: "搜索").0
            let books = entries.compactMap { makeBook($0) }
            CayLog.info("source", "[\(source.name)] 搜索完成：\(books.count) 本（原始条目 \(entries.count)）")
            if books.isEmpty {
                CayLog.warn("source", "[\(source.name)] 搜索没有可用结果，检查 list / fields 是否与页面结构一致")
            }
            return books
        } catch {
            CayLog.error("source", "[\(source.name)] 搜索失败：\(error.localizedDescription)")
            throw error
        }
    }

    func explore(entry: ExploreEntry, page: Int = 1) async throws -> [CayBook] {
        let ctx = makeContext(page: page, pageIndex: page - 1, entry: entry.vars ?? [:])
        let entries = try await run(entry.operation, ctx: ctx, name: "发现").0
        return entries.compactMap { makeBook($0) }
    }

    func detail(book: CayBook) async throws -> CayBook {
        guard let op = source.detail else { return book }
        let ctx = makeContext(book: book)
        let entries = try await run(op, ctx: ctx, name: "详情").0
        guard let first = entries.first else { return book }
        var updated = book
        mergeBookFields(&updated, from: first, keepId: true)
        return updated
    }

    func toc(book: CayBook) async throws -> [CayChapter] {
        guard let op = source.toc else {
            CayLog.error("source", "[\(source.name)] 未定义 toc 操作")
            throw SourceError.missingOperation("toc")
        }
        CayLog.info("source", "[\(source.name)] 目录开始：\(book.name)")
        do {
            let ctx = makeContext(book: book)
            let entries = try await run(op, ctx: ctx, name: "目录").0
            let chapters = entries.compactMap { makeChapter($0) }
            CayLog.info("source", "[\(source.name)] 目录完成：\(chapters.count) 章（原始条目 \(entries.count)）")
            if chapters.count < entries.count {
                CayLog.warn("source", "[\(source.name)] 有 \(entries.count - chapters.count) 个条目缺少 id/title 被丢弃")
            }
            return applyChapterRules(chapters)
        } catch {
            CayLog.error("source", "[\(source.name)] 目录失败：\(error.localizedDescription)")
            throw error
        }
    }

    private func applyChapterRules(_ chapters: [CayChapter]) -> [CayChapter] {
        let rules = CayChapterRuleStore.shared.activeRules()
        guard !rules.isEmpty else { return chapters }
        return chapters.map { chapter in
            var next = chapter
            next.title = CayChapterNormalizer.normalize(chapter.title, rules: rules)
            return next
        }
    }

    func content(book: CayBook, chapter: CayChapter) async throws -> CayChapterContent {
        let raw = try await rawContent(book: book, chapter: chapter)
        return CayContentCleaner.apply(raw)
    }

    private func rawContent(book: CayBook, chapter: CayChapter) async throws -> CayChapterContent {
        guard let op = source.content else {
            CayLog.error("source", "[\(source.name)] 未定义 content 操作")
            throw SourceError.missingOperation("content")
        }
        CayLog.info("source", "[\(source.name)] 正文开始：\(chapter.title)")
        let ctx = makeContext(book: book, chapter: chapter)
        let format = op.format ?? "text"
        let base = op.paragraphBase ?? 1
        let skipEmpty = op.skipEmpty ?? true
        let replace = op.replace ?? []

        
        if let call = op.call {
            
            js.callTimeout = source.timeout ?? 30
            let value = try await js.callFunctionAsync(call, ctx: ctx.flattened())
            return stripDuplicateTitle(try interpretContent(value, format: format, base: base, skipEmpty: skipEmpty, replace: replace),
                                       chapter: chapter)
        }

        
        guard let request = op.request else {
            
            if let textRule = op.text {
                let engine = RuleEngine(baseUrl: source.baseUrl, ctx: ctx.flattened(), js: js)
                let value = try engine.evaluate(textRule, on: .plain(""))
                return stripDuplicateTitle(try interpretContent(value, format: format, base: base, skipEmpty: skipEmpty, replace: replace),
                                           chapter: chapter)
            }
            throw SourceError.missingOperation("content.request")
        }
        let response = try await fetch(request, ctx: ctx, opError: op.error)
        if let parse = op.parse {
            js.callTimeout = source.timeout ?? 30
            let value = try await js.callFunctionAsync(parse, ctx: ctx.flattened(), parse: true, response: response)
            return stripDuplicateTitle(try interpretContent(value, format: format, base: base, skipEmpty: skipEmpty, replace: replace),
                                       chapter: chapter)
        }
        guard let textRule = op.text else { throw SourceError.missingOperation("content.text") }
        let variables = RuleVariables()
        let engine = RuleEngine(baseUrl: source.baseUrl, ctx: ctx.flattened(), js: js, variables: variables)
        let input = responseInput(response)
        let value = try engine.evaluate(textRule, on: input)
        trace("[rule] ▸ 正文·text ← \(CayLog.snippet(textRule.raw, limit: 56)) ⇒ \(JSRuntime.summary(value))")
        var parsed = stripDuplicateTitle(try interpretContent(value, format: format, base: base, skipEmpty: skipEmpty, replace: replace),
                                         chapter: chapter)
        // 正文多页：按 nextUrl 规则逐页拉取并合并段落（防重复 URL、最多 20 页）。
        if let nextRule = op.nextUrl, !nextRule.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            var visited: Set<String> = [response.url]
            var lastInput = input
            var lastResponse = response
            var pageIndex = 1
            while pageIndex < 20 {
                var pageCtx = ctx
                pageCtx.page = pageIndex + 1
                let nextRaw = try engine.evaluateString(nextRule, on: lastInput).text
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !nextRaw.isEmpty else { break }
                let absolute = HTTPClient.shared.resolve(nextRaw, baseUrl: lastResponse.url)
                guard !visited.contains(absolute) else { break }
                visited.insert(absolute)
                let nextResponse = try await fetch(.text(absolute), ctx: pageCtx, opError: op.error)
                let nextInput = responseInput(nextResponse)
                let nextValue = try engine.evaluate(textRule, on: nextInput)
                let pageContent = try interpretContent(nextValue, format: format,
                                                       base: base + parsed.paragraphs.count,
                                                       skipEmpty: skipEmpty, replace: replace)
                let added = pageContent.paragraphs.filter { p in
                    guard let text = p.text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return false }
                    return true
                }
                if added.isEmpty { break }
                parsed.paragraphs.append(contentsOf: added)
                if parsed.title == nil { parsed.title = pageContent.title }
                if parsed.authorNote == nil { parsed.authorNote = pageContent.authorNote }
                lastInput = nextInput
                lastResponse = nextResponse
                pageIndex += 1
                trace("[rule] ▸ 正文·第 \(pageIndex + 1) 页 ⇒ 累计 \(parsed.paragraphs.count) 段")
            }
        }
        trace("[rule] ▸ 正文·分段 \(format)，跳过空行 \(skipEmpty ? "是" : "否") ⇒ \(parsed.paragraphs.count) 段")
        CayLog.info("source", "[\(source.name)] 正文完成：\(parsed.paragraphs.count) 段")
        if parsed.paragraphs.isEmpty {
            CayLog.warn("source", "[\(source.name)] 正文为空，检查 text 规则与 format")
        }
        return parsed
    }

    
    private func stripDuplicateTitle(_ content: CayChapterContent, chapter: CayChapter) -> CayChapterContent {
        var content = content
        guard let first = content.paragraphs.first,
              let text = first.text?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else { return content }
        let title = chapter.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let squash = { (value: String) in value.replacingOccurrences(of: " ", with: "") }
        if text == title || squash(text) == squash(title) {
            content.paragraphs.removeFirst()
            CayLog.debug("source", "[\(source.name)] 正文首段与章节标题相同，已自动跳过")
        }
        return content
    }

    private func interpretContent(_ value: JSONValue, format: String, base: Int,
                                  skipEmpty: Bool, replace: [[String]]) throws -> CayChapterContent {
        switch value {
        case .string(let text):
            let paragraphs = format == "html"
                ? ContentParser.fromHTML(text, paragraphBase: base, skipEmpty: skipEmpty, replace: replace)
                : ContentParser.fromText(text, paragraphBase: base, skipEmpty: skipEmpty, replace: replace)
            return CayChapterContent(title: nil, paragraphs: paragraphs, authorNote: nil)
        case .array(let items):
            return CayChapterContent(title: nil,
                                     paragraphs: ContentParser.fromExplicit(items, paragraphBase: base, skipEmpty: skipEmpty),
                                     authorNote: nil)
        case .object(let obj):
            let title = obj["title"]?.stringValue
            let authorNote = obj["authorNote"]?.stringValue
            if let array = obj["paragraphs"]?.arrayValue {
                return CayChapterContent(title: title,
                                      paragraphs: ContentParser.fromExplicit(array, paragraphBase: base, skipEmpty: skipEmpty),
                                      authorNote: authorNote)
            }
            if let text = obj["text"]?.stringValue {
                let paragraphs = format == "html"
                    ? ContentParser.fromHTML(text, paragraphBase: base, skipEmpty: skipEmpty, replace: replace)
                    : ContentParser.fromText(text, paragraphBase: base, skipEmpty: skipEmpty, replace: replace)
                return CayChapterContent(title: title, paragraphs: paragraphs, authorNote: authorNote)
            }
            return CayChapterContent(title: title, paragraphs: [], authorNote: authorNote)
        default:
            throw SourceError.content("脚本返回类型不支持")
        }
    }

    

    private func responseInput(_ response: HTTPResponse) -> RuleInput {
        var input = RuleInput.html(response.body)
        input.json = response.json
        return input
    }

    private func fetch(_ request: CayRequestValue, ctx: RunContext, opError: CayRule?) async throws -> HTTPResponse {
        
        
        let spec = try await resolveRequest(request, ctx: ctx)
        let response = try await HTTPClient.shared.send(spec: spec, source: source, ctx: ctx)
        CayLog.debug("net", "[\(source.name)] 响应 \(response.status)，\(response.body.count) 字符")
        CayDebugCapture.shared.record(url: response.url, status: response.status, body: response.body)
        
        
        
        
        let errorRule = opError ?? source.error
        if let errorRule, !errorRule.raw.isEmpty {
            let engine = RuleEngine(baseUrl: source.baseUrl, ctx: ctx.flattened(), js: js)
            do {
                let message = try engine.evaluateString(errorRule.raw, on: responseInput(response)).text
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !message.isEmpty {
                    CayLog.warn("source", "[\(source.name)] error 规则命中：\(message)")
                    throw SourceError.remote(message)
                }
            } catch let error as SourceError {
                throw error
            } catch {
                CayLog.warn("source", "[\(source.name)] error 规则求值失败：\(error.localizedDescription)")
            }
        }
        guard HTTPClient.shared.statusIsOK(response.status) else {
            throw SourceError.remote("HTTP \(response.status)")
        }
        return response
    }

    
    
    
    
    private func run(_ op: CayOperation, ctx: RunContext, name: String) async throws -> ([JSONValue], [String: JSONValue]) {
        
        
        js.callTimeout = source.timeout ?? 30
        
        if let call = op.call {
            let value = try await js.callFunctionAsync(call, ctx: ctx.flattened())
            return Self.entries(from: value)
        }
        guard let request = op.request else { throw SourceError.missingOperation("\(name).request") }
        let response = try await fetch(request, ctx: ctx, opError: op.error)

        if let parse = op.parse {
            let value = try await js.callFunctionAsync(parse, ctx: ctx.flattened(), parse: true, response: response)
            return Self.entries(from: value)
        }

        let engine = RuleEngine(baseUrl: source.baseUrl, ctx: ctx.flattened(), js: js)
        let input = responseInput(response)

        CayLog.debug("rule", "[\(source.name)] \(name)：list 规则\"\(op.list?.raw ?? "（省略）")\"")
        guard let listRule = op.list else {
            
            if let fields = op.fields, !fields.isEmpty {
                var entry: [String: JSONValue] = [:]
                for (key, rule) in fields {
                    do {
                        let value = try engine.evaluate(rule, on: input)
                        traceField("\(name)·\(key)", rule: rule.raw, value: value)
                        if !value.isNull { entry[key] = value }
                    } catch {
                        
                        CayLog.error("rule", "[\(source.name)] \(name)：字段 \(key) 规则出错 → \(error.localizedDescription)")
                        trace("[rule] ✘ \(name)·\(key) ← \(CayLog.snippet(rule.raw, limit: 56)) ⇒ \(error.localizedDescription)")
                    }
                }
                return (entry.isEmpty ? [] : [.object(entry)], [:])
            }
            if let json = input.json {
                if case .array(let arr) = json { return (arr, [:]) }
                return ([json], [:])
            }
            return ([], [:])
        }

        var nodes: [RuleInput] = []
        let listLower = listRule.raw.lowercased()
        if listLower.hasPrefix("@css:") {
            let body = String(listRule.raw.dropFirst("@css:".count))
            let selector = RuleEngine.listSelector(body)
            let html = input.html ?? ""
            nodes = try engine.extractCSSNodes(selector, from: html)
        } else if listLower.hasPrefix("@xpath:") || listRule.raw.hasPrefix("/") {
            let path = listLower.hasPrefix("@xpath:")
                ? String(listRule.raw.dropFirst("@xpath:".count))
                : listRule.raw
            let html = input.html ?? ""
            nodes = try engine.extractXPathNodes(path, from: html)
        } else {
            let value = try engine.evaluate(listRule, on: input, applyPostProcessing: false)
            switch value {
            case .array(let arr):
                nodes = arr.map { item in
                    if item.objectValue != nil { return RuleInput.json(item) }
                    return RuleInput.plain(item.text)
                }
            case .null:
                nodes = []
            default:
                nodes = [RuleInput.json(value)]
            }
        }

        CayLog.debug("rule", "[\(source.name)] \(name)：list 命中 \(nodes.count) 个节点")
        trace("[rule] ▸ \(name)·list ← \(CayLog.snippet(listRule.raw, limit: 56)) ⇒ \(nodes.count) 个节点")

        guard let fields = op.fields, !fields.isEmpty else {
            var meta: [String: JSONValue] = [:]
            if let metaRules = op.meta, !metaRules.isEmpty {
                for (k, rule) in metaRules {
                    if let v = try? engine.evaluate(rule, on: input), !v.isNull { meta[k] = v }
                }
            }
            return (nodes.map { node in
                node.json ?? .string(node.textValue)
            }, meta)
        }

        var results: [JSONValue] = []
        var emptyFields: [String: Int] = [:]
        for (index, node) in nodes.enumerated() {
            var entry: [String: JSONValue] = [:]
            for (key, rule) in fields {
                do {
                    let value = try engine.evaluate(rule, on: node)
                    if index == 0 { traceField("\(name)·\(key)", rule: rule.raw, value: value) }
                    if !value.isNull { entry[key] = value } else { emptyFields[key, default: 0] += 1 }
                } catch {
                    emptyFields[key, default: 0] += 1
                    CayLog.error("rule", "[\(source.name)] \(name)：字段 \(key) 规则出错 \(rule.raw.prefix(60)) → \(error.localizedDescription)")
                    if index == 0 { trace("[rule] ✘ \(name)·\(key) ← \(CayLog.snippet(rule.raw, limit: 56)) ⇒ \(error.localizedDescription)") }
                }
            }
            if !entry.isEmpty { results.append(.object(entry)) }
        }
        for (key, count) in emptyFields where count > 0 {
            CayLog.warn("rule", "[\(source.name)] \(name)：字段 \(key) 在 \(count)/\(nodes.count) 个节点上取值为空")
        }
        CayLog.info("source", "[\(source.name)] \(name)：生成 \(results.count) 条结果")
        
        var meta: [String: JSONValue] = [:]
        if let metaRules = op.meta, !metaRules.isEmpty {
            for (k, rule) in metaRules {
                do {
                    let v = try engine.evaluate(rule, on: input)
                    if !v.isNull { meta[k] = v }
                } catch {
                    CayLog.error("rule", "[\(source.name)] \(name)：meta 字段 \(k) 规则出错 \(rule.raw.prefix(60)) → \(error.localizedDescription)")
                }
            }
        }
        return (results, meta)
    }

    

    static func entries(from value: JSONValue) -> ([JSONValue], [String: JSONValue]) {
        switch value {
        case .array(let arr): return (arr, [:])
        case .object(var obj):
            if let items = obj["items"]?.arrayValue {
                obj.removeValue(forKey: "items")
                return (items, obj)
            }
            return ([value], [:])
        default:
            return ([], [:])
        }
    }

    private func makeBook(_ entry: JSONValue) -> CayBook? {
        guard let obj = entry.objectValue else { return nil }
        let name = obj["name"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var id = obj["id"]?.stringValue ?? ""
        if id.isEmpty { id = obj["url"]?.stringValue ?? "" }
        guard !id.isEmpty, !name.isEmpty else { return nil }
        var book = CayBook(id: id, name: name, sourceId: source.id)
        mergeBookFields(&book, from: entry, keepId: true)
        return book
    }

    private func mergeBookFields(_ book: inout CayBook, from entry: JSONValue, keepId: Bool) {
        
        
        
        if book.mediaType == nil { book.mediaType = source.mediaType }
        guard let obj = entry.objectValue else { return }
        let known: Set<String> = ["id", "name", "author", "cover", "intro", "kind",
                                  "wordCount", "lastChapter", "status", "url", "vars", "mediaType"]
        if let v = obj["mediaType"]?.stringValue, let t = CayMediaType(rawValue: v) {
            book.mediaType = t
        } else if let n = obj["bookSourceType"]?.intValue, let t = CayMediaType(bookSourceType: n) {
            book.mediaType = t
        }
        if !keepId, let id = obj["id"]?.stringValue, !id.isEmpty { book.id = id }
        if let v = obj["name"]?.stringValue, !v.isEmpty { book.name = v }
        if let v = obj["author"]?.stringValue, !v.isEmpty { book.author = v }
        if let v = obj["cover"]?.stringValue, !v.isEmpty { book.cover = v }
        if let v = obj["intro"]?.stringValue, !v.isEmpty { book.intro = v }
        if let v = obj["kind"]?.stringValue, !v.isEmpty { book.kind = v }
        if let v = obj["wordCount"]?.stringValue, !v.isEmpty { book.wordCount = v }
        if let v = obj["lastChapter"]?.stringValue, !v.isEmpty { book.lastChapter = v }
        if let v = obj["status"]?.stringValue, !v.isEmpty { book.status = v }
        if let v = obj["url"]?.stringValue, !v.isEmpty { book.url = v }
        for (k, v) in obj where !known.contains(k) {
            if !v.isEmptyValue { book.vars[k] = v }
        }
    }

    private func makeChapter(_ entry: JSONValue) -> CayChapter? {
        guard let obj = entry.objectValue else { return nil }
        var id = obj["id"]?.stringValue ?? ""
        if id.isEmpty { id = obj["url"]?.stringValue ?? "" }
        let title = obj["title"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !id.isEmpty, !title.isEmpty else { return nil }
        var chapter = CayChapter(id: id, title: title)
        chapter.isVolume = obj["isVolume"]?.boolValue ?? false
        chapter.isVip = obj["isVip"]?.boolValue ?? false
        chapter.info = obj["info"]?.stringValue
        let known: Set<String> = ["id", "title", "isVolume", "isVip", "info", "url", "vars"]
        for (k, v) in obj where !known.contains(k) {
            if !v.isEmptyValue { chapter.vars[k] = v }
        }
        return chapter
    }
}

nonisolated extension RuleEngine {
    
    static func listSelector(_ body: String) -> String {
        if let range = body.range(of: "@", options: .backwards) {
            let selector = String(body[body.startIndex..<range.lowerBound])
            if !selector.isEmpty { return selector }
        }
        return body
    }
}
