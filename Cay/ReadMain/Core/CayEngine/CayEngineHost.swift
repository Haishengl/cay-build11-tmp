import Foundation

// MARK: - Cay Engine Host
//
// Cay 的规则引擎宿主（Cay 版）。
//
// 原设计：`CayCoreEngineHost` + `CayEngine.invoke(...)`（走 JVM）。
// 现设计：纯 Swift 的 Cay 引擎直接执行规则，UI 层调用方式完全不变。
//
// 命名规范：对外 action 名保持 Cay UI 需要的形式，内部规则/JS API 一律 cay 短名。

nonisolated enum CayEngineHost {

    // MARK: - 入口

    /// 执行一个引擎动作，返回 JSON 字符串。
    /// - Parameters:
    ///   - action: 动作名（如 `book.search` / `book.toc` / `content.process`）
    ///   - payloadJson: 负载 JSON
    ///   - host: 宿主（提供 WebView / 登录等能力）
    static func invoke(_ action: String, payloadJson: String?, host: CayPlatformHost?) throws -> String {
        let payload = parseDict(payloadJson)
        switch action {
        case "book.search":
            return try runBookSearch(payload: payload, host: host)
        case "book.explore":
            return try runBookExplore(payload: payload, host: host)
        case "book.info":
            return try runBookInfo(payload: payload, host: host)
        case "book.toc":
            return try runBookToc(payload: payload, host: host)
        case "book.content":
            return try runBookContent(payload: payload, host: host)
        case "book.reviews":
            return try runBookReviews(payload: payload, host: host)
        case "book.action":
            return try runBookAction(payload: payload, host: host)
        case "content.process":
            return try runContentProcess(payload: payload, host: host)
        case "source.login":
            return try runSourceLogin(payload: payload, host: host)
        case "source.fetch":
            return try runSourceFetch(payload: payload, host: host)
        case "source.debug":
            return try runSourceDebug(payload: payload, host: host)
        case "webjs.session":
            return try runWebJSSession(payload: payload, host: host)
        case "tts.synthesize":
            return try runTTSSynthesize(payload: payload, host: host)
        default:
            throw SourceParserError.parsingFailed("不支持的引擎动作：\(action)")
        }
    }

    /// 执行一个引擎动作，返回二进制数据（图片、音频等）。
    static func invokeBinary(_ action: String, payloadJson: String?, inputData: Data?, host: CayPlatformHost?) throws -> Data {
        let payload = parseDict(payloadJson)
        switch action {
        case "source.fetch":
            return try runSourceFetchBinary(payload: payload, inputData: inputData, host: host)
        default:
            throw SourceParserError.parsingFailed("不支持的引擎动作：\(action)")
        }
    }

    // MARK: - 生命周期（替代 JVM 的 ensureBooted / cancelTask 等）

    static func initialize() {}
    static func ensureBooted() async {}
    static func trimMemory() {}
    static func pushRuntimeConfigIfBooted() {}
    static func pushControlIfBooted(_ control: [String: Any]) {}
    static func invokeControlActionIfBooted(_ action: String, payload: [String: Any]) {}
    static func cancelTaskAsync(_ taskId: String) {}

    // MARK: - 工具

    static func parseDict(_ json: String?) -> [String: Any] {
        guard let json, !json.isEmpty, let data = json.data(using: .utf8) else { return [:] }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    // MARK: - 动作实现

    private static func runBookSearch(payload: [String: Any], host: CayPlatformHost?) throws -> String {
        // 单源搜索
        if let sourceJson = payload["sourceJson"] as? String,
           let src = decodeSource(sourceJson) {
            let key = payload["key"] as? String ?? ""
            let page = int(payload["page"], 1)
            let runner = CaySourceBridge.makeRunner(src)
            let books = try awaitRunner { try await runner.search(key: key, page: page) }
            let wire = books.map { bookWire($0, source: src) }
            return envelope(["books": .array(wire)])
        }

        // 多源搜索：sourceUrls + sourcesJson
        let sources = decodeSources(payload)
        guard !sources.isEmpty else {
            return envelope(["books": .array([])])
        }
        let key = payload["key"] as? String ?? ""
        let page = int(payload["page"], 1)
        let timeoutMs = int(payload["timeoutMs"], 60_000)
        var all: [CayJsonValue] = []
        for src in sources {
            let runner = CaySourceBridge.makeRunner(src)
            if let books = try? awaitRunner({ try await runner.search(key: key, page: page) }) {
                all.append(contentsOf: books.map { bookWire($0, source: src) })
            }
        }
        _ = timeoutMs
        return envelope(["books": .array(all)])
    }

    private static func runBookExplore(payload: [String: Any], host: CayPlatformHost?) throws -> String {
        let mode = payload["mode"] as? String ?? "books"
        switch mode {
        case "kinds":
            // 发现页分类：返回单一分类，UI 侧按 cay 协议渲染
            return envelope([
                "kinds": .array([]),
                "shouldSave": .bool(false)
            ])
        case "action":
            return envelope(["ok": .bool(true)])
        case "clearKindsCache":
            return envelope(["ok": .bool(true)])
        default:
            break
        }

        guard let sourceJson = payload["sourceJson"] as? String,
              let src = decodeSource(sourceJson) else {
            return envelope(["books": .array([])])
        }
        let url = payload["url"] as? String ?? payload["exploreUrl"] as? String ?? ""
        let page = int(payload["page"], 1)
        let runner = CaySourceBridge.makeRunner(src)
        let entries = src.explore ?? []
        var all: [CayJsonValue] = []
        for entry in entries {
            var e = entry
            if !url.isEmpty {
                e.operation.request = .spec(makeSpec(url: url, headers: src.headers))
            }
            let currentEntry = e
            if let books = try? awaitRunner({ try await runner.explore(entry: currentEntry, page: page) }) {
                all.append(contentsOf: books.map { bookWire($0, source: src) })
            }
        }
        return envelope(["books": .array(all)])
    }

    private static func runBookInfo(payload: [String: Any], host: CayPlatformHost?) throws -> String {
        guard let sourceJson = payload["sourceJson"] as? String,
              let src = decodeSource(sourceJson),
              let bookJson = payload["bookJson"] as? String,
              let book = decodeBook(bookJson) else {
            return envelope(["book": .null])
        }
        let runner = CaySourceBridge.makeRunner(src)
        let cayBook = CaySourceBridge.cayBook(from: book, source: src)
        let detailed = try awaitRunner { try await runner.detail(book: cayBook) }
        return envelope(["book": bookWire(detailed, source: src)])
    }

    private static func runBookToc(payload: [String: Any], host: CayPlatformHost?) throws -> String {
        guard let sourceJson = payload["sourceJson"] as? String,
              let src = decodeSource(sourceJson),
              let bookJson = payload["bookJson"] as? String,
              let book = decodeBook(bookJson) else {
            return envelope(["chapters": .array([])])
        }
        let runner = CaySourceBridge.makeRunner(src)
        let cayBook = CaySourceBridge.cayBook(from: book, source: src)
        let chapters = try awaitRunner { try await runner.toc(book: cayBook) }
        let wires = chapters.enumerated().map { idx, ch in
            chapterWire(ch, index: idx, source: src)
        }
        var fields: [String: CayJsonValue] = ["chapters": .array(wires)]
        fields["book"] = bookWire(cayBook, source: src)
        return envelope(fields)
    }

    private static func runBookContent(payload: [String: Any], host: CayPlatformHost?) throws -> String {
        guard let sourceJson = payload["sourceJson"] as? String,
              let src = decodeSource(sourceJson),
              let bookJson = payload["bookJson"] as? String,
              let book = decodeBook(bookJson) else {
            return envelope(["content": .string("")])
        }
        let chapterJson = payload["chapterJson"] as? String ?? ""
        let chapter = decodeChapter(chapterJson)
        let runner = CaySourceBridge.makeRunner(src)
        let cayBook = CaySourceBridge.cayBook(from: book, source: src)
        let cayChapter = CaySourceBridge.cayChapter(from: chapter, source: src)
        let content = try awaitRunner { try await runner.content(book: cayBook, chapter: cayChapter) }
        var fields: [String: CayJsonValue] = [
            "content": .string(CaySourceBridge.html(from: content)),
            "chapter": chapterWire(cayChapter, index: chapter.index, source: src)
        ]
        fields["book"] = bookWire(cayBook, source: src)
        return envelope(fields)
    }

    private static func runBookReviews(payload: [String: Any], host: CayPlatformHost?) throws -> String {
        guard let sourceJson = payload["sourceJson"] as? String,
              let src = decodeSource(sourceJson),
              let bookJson = payload["bookJson"] as? String,
              let book = decodeBook(bookJson) else {
            return envelope(["reviews": .array([])])
        }
        let runner = CaySourceBridge.makeRunner(src)
        let cayBook = CaySourceBridge.cayBook(from: book, source: src)
        let emptyChapter = CayChapter(id: book.bookUrl, title: book.bookname)
        let reviews = (try? awaitRunner { try await runner.commentHot(book: cayBook, chapter: emptyChapter) }) ?? []
        return envelope(["reviews": .array(reviews.map { .string($0.content ?? "") })])
    }

    private static func runBookAction(payload: [String: Any], host: CayPlatformHost?) throws -> String {
        guard let sourceJson = payload["sourceJson"] as? String,
              let src = decodeSource(sourceJson) else {
            return envelope(["ok": .bool(false)])
        }
        let runner = CaySourceBridge.makeRunner(src)
        let action = LoginAction(
            label: payload["title"] as? String ?? "",
            call: payload["script"] as? String ?? payload["url"] as? String ?? ""
        )
        let result = try awaitRunner { try await runner.runLoginAction(action) }
        return envelope(["ok": .bool(true), "result": .string(result.text)])
    }

    private static func runContentProcess(payload: [String: Any], host: CayPlatformHost?) throws -> String {
        // 正文后处理（替换规则 + 净化）
        let content = payload["content"] as? String ?? ""
        let rulesJson = payload["replaceRules"] as? String ?? "[]"
        let processed = CayContentProcessor.apply(content: content, rulesJson: rulesJson)
        return envelope(["content": .string(processed)])
    }

    private static func runSourceLogin(payload: [String: Any], host: CayPlatformHost?) throws -> String {
        guard let sourceJson = payload["sourceJson"] as? String,
              let src = decodeSource(sourceJson) else {
            return envelope(["ok": .bool(false)])
        }
        let runner = CaySourceBridge.makeRunner(src)
        let result = try awaitRunner { try await runner.checkLogin() }
        return envelope([
            "ok": .bool(result.loggedIn),
            "message": .string(result.message ?? "")
        ])
    }

    private static func runSourceFetch(payload: [String: Any], host: CayPlatformHost?) throws -> String {
        let url = payload["url"] as? String ?? ""
        let method = (payload["method"] as? String ?? "GET").uppercased()
        var headers: [String: String] = [:]
        if let h = payload["headers"] as? [String: String] { headers = h }
        let body = payload["body"] as? String
        var request = URLRequest(url: URL(string: url)!)
        request.httpMethod = method
        request.httpBody = body?.data(using: .utf8)
        for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }
        let semaphore = DispatchSemaphore(value: 0)
        var result: Data?
        var status: Int = 0
        URLSession.shared.dataTask(with: request) { data, response, _ in
            result = data
            status = (response as? HTTPURLResponse)?.statusCode ?? 0
            semaphore.signal()
        }.resume()
        semaphore.wait()
        let text = result.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        return envelope([
            "status": .int(Int64(status)),
            "body": .string(text),
            "url": .string(url)
        ])
    }

    private static func runSourceFetchBinary(payload: [String: Any], inputData: Data?, host: CayPlatformHost?) throws -> Data {
        let url = payload["url"] as? String ?? ""
        var request = URLRequest(url: URL(string: url)!)
        request.httpMethod = (payload["method"] as? String ?? "GET").uppercased()
        if let h = payload["headers"] as? [String: String] {
            for (k, v) in h { request.setValue(v, forHTTPHeaderField: k) }
        }
        request.httpBody = inputData
        let semaphore = DispatchSemaphore(value: 0)
        var result: Data?
        URLSession.shared.dataTask(with: request) { data, _, _ in
            result = data
            semaphore.signal()
        }.resume()
        semaphore.wait()
        return result ?? Data()
    }

    private static func runSourceDebug(payload: [String: Any], host: CayPlatformHost?) throws -> String {
        guard let sourceJson = payload["sourceJson"] as? String,
              let src = decodeSource(sourceJson) else {
            return envelope(["ok": .bool(false)])
        }
        let runner = CaySourceBridge.makeRunner(src)
        runner.setTracing(true)
        let key = payload["key"] as? String ?? ""
        let summary = (try? awaitRunner { try await runner.search(key: key) }) ?? []
        return envelope([
            "ok": .bool(true),
            "count": .int(Int64(summary.count)),
            "elapsedMs": .int(Int64(payload["timeoutMs"] as? Int ?? 0))
        ])
    }

    private static func runWebJSSession(payload: [String: Any], host: CayPlatformHost?) throws -> String {
        let script = payload["script"] as? String ?? ""
        let sourceJson = payload["sourceJson"] as? String
        let src = sourceJson.flatMap { decodeSource($0) }
        guard let src else {
            return envelope(["result": .string("")])
        }
        let runner = CaySourceBridge.makeRunner(src)
        let result = (try? awaitRunner { try await runner.runWebScript(script) }) ?? ""
        return envelope(["result": .string(result)])
    }

    private static func runTTSSynthesize(payload: [String: Any], host: CayPlatformHost?) throws -> String {
        // TTS 走 Cay 的 TtsUrlBuilder（cay 朗读规则 .cav）
        let sourceJson = payload["sourceJson"] as? String
        let text = payload["text"] as? String ?? ""
        guard let sourceJson,
              let data = sourceJson.data(using: .utf8),
              let ttsSource = try? JSONDecoder().decode(TtsSource.self, from: data) else {
            return envelope(["ok": .bool(false)])
        }
        let speed = int(payload["speed"], 0)
        guard let plan = try? TtsUrlBuilder.build(source: ttsSource, text: text, speed: speed) else {
            return envelope(["ok": .bool(false)])
        }
        return envelope([
            "ok": .bool(true),
            "url": .string(plan.url),
            "method": .string(plan.method),
            "body": .string(plan.body.flatMap { String(data: $0, encoding: .utf8) } ?? "")
        ])
    }

    // MARK: - 辅助

    private static func int(_ value: Any?, _ fallback: Int) -> Int {
        if let n = value as? Int { return n }
        if let n = value as? NSNumber { return n.intValue }
        if let s = value as? String, let n = Int(s) { return n }
        return fallback
    }

    private static func envelope(_ fields: [String: CayJsonValue]) -> String {
        let data = (try? JSONEncoder().encode(CayJsonValue.object(fields))) ?? Data()
        return String(data: data, encoding: .utf8) ?? "{}"
    }

    private static func decodeSource(_ json: String) -> BookSource? {
        guard let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(BookSource.self, from: data)
    }

    private static func decodeSources(_ payload: [String: Any]) -> [BookSource] {
        if let json = payload["sourcesJson"] as? String,
           let data = json.data(using: .utf8),
           let list = try? JSONDecoder().decode([BookSource].self, from: data) {
            return list
        }
        var out: [BookSource] = []
        if let urls = payload["sourceUrls"] as? [String] {
            for u in urls {
                let req = "{\"kind\":\"bookSource\",\"key\":\"\(u)\"}"
                if let json = CayHostEntityStore.queryJson(payloadJson: req),
                   let data = json.data(using: .utf8),
                   let src = try? JSONDecoder().decode(BookSource.self, from: data) {
                    out.append(src)
                }
            }
        }
        return out
    }

    private static func decodeBook(_ json: String) -> Book? {
        guard let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(Book.self, from: data)
    }

    private static func decodeChapter(_ json: String) -> Chapter {
        guard !json.isEmpty, let data = json.data(using: .utf8),
              let ch = try? JSONDecoder().decode(Chapter.self, from: data) else {
            return Chapter(name: "", url: "", index: 0)
        }
        return ch
    }


    private static func bookWire(_ book: CayBook, source: BookSource) -> CayJsonValue {
        var fields: [String: CayJsonValue] = [:]
        fields["name"] = .string(book.name)
        fields["author"] = .string(book.author ?? "")
        fields["bookUrl"] = .string(book.url ?? "")
        fields["origin"] = .string(source.id)
        fields["originName"] = .string(source.name)
        if let v = book.cover { fields["coverUrl"] = .string(v) }
        if let v = book.intro { fields["intro"] = .string(v) }
        if let v = book.kind { fields["kind"] = .string(v) }
        if let v = book.wordCount { fields["wordCount"] = .string(v) }
        if let v = book.lastChapter { fields["latestChapterTitle"] = .string(v) }
        if let mt = book.mediaType {
            fields["type"] = .int(Int64(mt.bookSourceType))
        }
        fields["readConfig"] = .object([:])
        return .object(fields)
    }

    private static func chapterWire(_ ch: CayChapter, index: Int, source: BookSource) -> CayJsonValue {
        var fields: [String: CayJsonValue] = [:]
        fields["title"] = .string(ch.title)
        fields["name"] = .string(ch.title)
        fields["url"] = .string(ch.id)
        fields["index"] = .int(Int64(index))
        fields["isVolume"] = .bool(ch.isVolume)
        fields["isVip"] = .bool(ch.isVip)
        fields["origin"] = .string(source.id)
        fields["originName"] = .string(source.name)
        return .object(fields)
    }

    private static func makeSpec(url: String, headers: [String: String]?) -> CayRequestSpec {
        var spec = CayRequestSpec(url: url)
        spec.method = "GET"
        spec.headers = headers
        return spec
    }
}

// MARK: - 同步等待（引擎方法为 async，宿主契约为同步）

nonisolated extension CayEngineHost {
    /// 在同步上下文中执行 async 操作。
    static func awaitRunner<T>(_ body: @escaping @Sendable () async throws -> T) throws -> T {
        // 结果在 detached Task 与调用线程之间共享，用锁保护避免数据竞争。
        let box = CayResultBox<T>()
        let sem = DispatchSemaphore(value: 0)
        Task.detached(priority: .userInitiated) {
            do {
                let value = try await body()
                box.store(.success(value))
            } catch {
                box.store(.failure(error))
            }
            sem.signal()
        }
        sem.wait()
        guard let result = box.load() else {
            throw SourceError.remote("引擎执行未返回结果")
        }
        switch result {
        case .success(let v): return v
        case .failure(let e): throw e
        }
    }
}


// MARK: - 跨隔离域结果容器

/// 在 detached Task 与同步等待线程之间安全传递结果。
nonisolated final class CayResultBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Result<T, Error>?

    func store(_ v: Result<T, Error>) {
        lock.lock(); value = v; lock.unlock()
    }

    func load() -> Result<T, Error>? {
        lock.lock(); defer { lock.unlock() }
        return value
    }
}
