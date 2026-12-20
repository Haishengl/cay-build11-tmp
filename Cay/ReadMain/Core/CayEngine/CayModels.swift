import Foundation




nonisolated struct ExploreEntry: Codable, @unchecked Sendable {
    var title: String
    var group: String?
    var vars: [String: JSONValue]?
    var operation: CayOperation

    enum CodingKeys: String, CodingKey {
        case title, group, vars, operation
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = (try? c.decodeIfPresent(String.self, forKey: .title)) ?? "未命名"
        group = try? c.decodeIfPresent(String.self, forKey: .group)
        vars = try? c.decodeIfPresent([String: JSONValue].self, forKey: .vars)
        // 标准结构：operation 是嵌套对象 { title, operation: {request,list,fields} }
        if let nested = try? c.decodeIfPresent(CayOperation.self, forKey: .operation) {
            operation = nested
        } else {
            // 兼容旧平铺结构：request/list/fields 直接写在条目上
            operation = (try? CayOperation(from: decoder)) ?? CayOperation()
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(title, forKey: .title)
        try c.encodeIfPresent(group, forKey: .group)
        try c.encodeIfPresent(vars, forKey: .vars)
        try c.encode(operation, forKey: .operation)
    }
}



nonisolated struct FormField: Codable, Identifiable {
    var key: String
    var label: String
    var type: String?
    var placeholder: String?
    var defaultValue: JSONValue?
    var choices: [FormChoice]?
    var action: String?
    var longClick: String?
    var style: JSONValue?

    var id: String { key }

    enum CodingKeys: String, CodingKey {
        case key, label, type, placeholder, defaultValue = "default", choices, action, longClick, style
    }
}

nonisolated struct FormChoice: Codable, Identifiable {
    var label: String
    var value: JSONValue

    var id: String { label }
}

nonisolated struct LoginAction: Codable {
    var label: String
    var call: String
}


nonisolated struct LoginCheckResult {
    let loggedIn: Bool
    let message: String?
}

nonisolated struct LoginSpec: Codable {
    var fields: [FormField]?
    var actions: [LoginAction]?
    var check: String?
}



nonisolated struct CommentSpec: Codable {
    var paragraphCounts: CayOperation?
    var paragraphList: CayOperation?
    var replies: CayOperation?
    var hot: CayOperation?
    var chapter: CayOperation?
    var authorNote: CayOperation?
    var emoji: EmojiSpec?
}

nonisolated struct EmojiSpec: Codable {
    var pattern: String?
    var map: [String: String]?
    var image: String?
}



nonisolated struct BookSource: Codable, Identifiable, @unchecked Sendable {
    var cay: Int?
    var id: String
    var name: String
    var baseUrl: String
    var group: String?
    var version: String?
    var author: String?
    var comment: String?
    var icon: String?
    var enabled: Bool?
    var headers: [String: String]?
    var timeout: Double?
    var error: CayRule?
    var script: String?
    var login: LoginSpec?
    var options: [FormField]?
    var search: CayOperation?
    var detail: CayOperation?
    var toc: CayOperation?
    var explore: [ExploreEntry]?
    var content: CayContentOperation?
    var comments: CommentSpec?

    // MARK: cay 扩展字段

    /// 是否启用发现页。
    var enabledExplore: Bool?
    /// 是否启用 Cookie 罐。
    var enabledCookieJar: Bool?
    /// 并发限速（如 "1/1000" 表示每 1000ms 最多 1 个请求）。
    var concurrentRate: String?
    /// 封面解码 JS。
    var coverDecodeJs: String?
    /// 发现页筛选规则。
    var exploreScreen: String?
    /// 响应耗时（毫秒）。
    var respondTime: Int64?
    /// 自定义排序权重。
    var customOrder: Int?
    /// 源权重。
    var weight: Int?
    /// 变量说明。
    var variableComment: String?
    /// 是否支持自定义按钮。
    var customButton: Bool?
    /// 是否启用事件监听。
    var eventListener: Bool?
    /// 提供方类型。
    var providerType: Int?
    /// 校验关键词（搜索源自检用）。
    var checkKeyWord: String?
    /// 目录规范化规则（cay chapter-rules/1）。
    var chapterRules: String?
    /// 替换净化规则（cay replace-rules/1）。
    var replaceRules: String?
    /// 自动高亮规则（cay .ctm）。
    var highlightRules: String?
    /// 段评规则（评论协议）。
    var ruleReview: CayOperation?
    /// 登录页地址。
    var loginUrl: String?
    /// 登录页 UI 描述（HTML）。
    var loginUi: String?
    /// 登录状态检查 JS。
    var loginCheckJs: String?
    /// 最近更新时间戳（毫秒字符串）。
    var lastUpdateTime: String?

    var mediaType: CayMediaType?

    var isEnabled: Bool { enabled ?? true }

    init(id: String = "", name: String = "", baseUrl: String = "") {
        self.cay = 1
        self.id = id
        self.name = name
        self.baseUrl = baseUrl
        self.group = nil
        self.version = nil
        self.author = nil
        self.comment = nil
        self.icon = nil
        self.enabled = true
        self.headers = nil
        self.timeout = nil
        self.error = nil
        self.script = nil
        self.login = nil
        self.options = nil
        self.search = nil
        self.detail = nil
        self.toc = nil
        self.explore = nil
        self.content = nil
        self.comments = nil
        self.mediaType = nil
        self.enabledExplore = nil
        self.enabledCookieJar = nil
        self.concurrentRate = nil
        self.coverDecodeJs = nil
        self.exploreScreen = nil
        self.respondTime = nil
        self.customOrder = nil
        self.weight = nil
        self.variableComment = nil
        self.customButton = nil
        self.eventListener = nil
        self.providerType = nil
        self.checkKeyWord = nil
        self.chapterRules = nil
        self.replaceRules = nil
        self.highlightRules = nil
        self.ruleReview = nil
        self.loginUrl = nil
        self.loginUi = nil
        self.loginCheckJs = nil
        self.lastUpdateTime = nil
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        cay = try? c.decodeIfPresent(Int.self, forKey: .cay)
        id = (try? c.decodeIfPresent(String.self, forKey: .id)) ?? ""
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? "未命名书源"
        baseUrl = (try? c.decodeIfPresent(String.self, forKey: .baseUrl)) ?? ""
        group = try? c.decodeIfPresent(String.self, forKey: .group)
        version = try? c.decodeIfPresent(String.self, forKey: .version)
        author = try? c.decodeIfPresent(String.self, forKey: .author)
        comment = try? c.decodeIfPresent(String.self, forKey: .comment)
        icon = try? c.decodeIfPresent(String.self, forKey: .icon)
        headers = try? c.decodeIfPresent([String: String].self, forKey: .headers)
        timeout = try? c.decodeIfPresent(Double.self, forKey: .timeout)
        error = try? c.decodeIfPresent(CayRule.self, forKey: .error)
        script = try? c.decodeIfPresent(String.self, forKey: .script)
        login = try? c.decodeIfPresent(LoginSpec.self, forKey: .login)
        options = try? c.decodeIfPresent([FormField].self, forKey: .options)
        search = try? c.decodeIfPresent(CayOperation.self, forKey: .search)
        detail = try? c.decodeIfPresent(CayOperation.self, forKey: .detail)
        toc = try? c.decodeIfPresent(CayOperation.self, forKey: .toc)
        explore = try? c.decodeIfPresent([ExploreEntry].self, forKey: .explore)
        content = try? c.decodeIfPresent(CayContentOperation.self, forKey: .content)
        comments = try? c.decodeIfPresent(CommentSpec.self, forKey: .comments)
        
        
        mediaType = try c.decodeIfPresent(CayMediaType.self, forKey: .mediaType)
        // `enabled` / `enabledExplore` 缺省时统一按「启用」处理：
        // 引擎侧（搜索、发现页过滤）本来就以「显式 false 才关闭」为准，
        // 若这里保留 nil，UI 开关会把未声明该字段的书源显示成关闭，
        // 造成「书源写了发现页但发现开关没打开」的错觉。
        enabled = (try? c.decodeIfPresent(Bool.self, forKey: .enabled)) ?? true
        enabledExplore = (try? c.decodeIfPresent(Bool.self, forKey: .enabledExplore)) ?? true
        enabledCookieJar = try? c.decodeIfPresent(Bool.self, forKey: .enabledCookieJar)
        concurrentRate = try? c.decodeIfPresent(String.self, forKey: .concurrentRate)
        coverDecodeJs = try? c.decodeIfPresent(String.self, forKey: .coverDecodeJs)
        exploreScreen = try? c.decodeIfPresent(String.self, forKey: .exploreScreen)
        respondTime = try? c.decodeIfPresent(Int64.self, forKey: .respondTime)
        customOrder = try? c.decodeIfPresent(Int.self, forKey: .customOrder)
        weight = try? c.decodeIfPresent(Int.self, forKey: .weight)
        variableComment = try? c.decodeIfPresent(String.self, forKey: .variableComment)
        customButton = try? c.decodeIfPresent(Bool.self, forKey: .customButton)
        eventListener = try? c.decodeIfPresent(Bool.self, forKey: .eventListener)
        providerType = try? c.decodeIfPresent(Int.self, forKey: .providerType)
        checkKeyWord = try? c.decodeIfPresent(String.self, forKey: .checkKeyWord)
        chapterRules = try? c.decodeIfPresent(String.self, forKey: .chapterRules)
        replaceRules = try? c.decodeIfPresent(String.self, forKey: .replaceRules)
        highlightRules = try? c.decodeIfPresent(String.self, forKey: .highlightRules)
        ruleReview = try? c.decodeIfPresent(CayOperation.self, forKey: .ruleReview)
        loginUrl = try? c.decodeIfPresent(String.self, forKey: .loginUrl)
        loginUi = try? c.decodeIfPresent(String.self, forKey: .loginUi)
        loginCheckJs = try? c.decodeIfPresent(String.self, forKey: .loginCheckJs)
        lastUpdateTime = try? c.decodeIfPresent(String.self, forKey: .lastUpdateTime)
    }

    
    
    
    
    
    
    
    func withGeneratedId() -> BookSource {
        var copy = self
        if copy.id.isEmpty {
            let host = URL(string: copy.baseUrl)?.host ?? "source"
            copy.id = host.replacingOccurrences(of: "www.", with: "")
        }
        return copy
    }

    /// 书源是否具备登录能力（Cay Source v1 规范）。
    ///
    /// 登录入口由 `login` 字段驱动：
    ///   - `login.fields`  → 动态表单字段
    ///   - `login.actions` → 登录动作（通常 `call` 顶层 script 里的 doLogin）
    ///   - `login.check`   → 登录态校验规则
    /// 另外 `loginUrl`（网页登录）与 `loginUi`（动态表单）作为兼容入口一并识别。
    var hasLoginCapability: Bool {
        if let spec = login {
            if !(spec.fields ?? []).isEmpty { return true }
            if !(spec.actions ?? []).isEmpty { return true }
            if let check = spec.check, !check.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        }
        if let url = loginUrl, !url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        if let ui = loginUi, !ui.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        return false
    }

    
    struct DecodeFailure: Identifiable {
        let index: Int      
        let name: String    
        let reason: String  
        
        let raw: [String: Any]?
        var id: Int { index }
    }

    
    struct DecodeResult {
        var sources: [BookSource] = []
        
        var failures: [DecodeFailure] = []
        
        var warnings: [DecodeFailure] = []
    }

    
    
    
    
    
    static func decodeList(_ data: Data) throws -> DecodeResult {
        let result = decodeListDetailed(data)
        if !result.failures.isEmpty {
            let detail = result.failures
                .map { "第 \($0.index) 条「\($0.name)」：\($0.reason)" }
                .joined(separator: "\n")
            throw SourceImportError.invalid("""
            有 \(result.failures.count) 条书源不合格，整份文件已拒收：
            \(detail)
            """)
        }
        guard !result.sources.isEmpty else { throw SourceImportError.empty }
        return result
    }

    
    
    static func decodeListDetailed(_ data: Data) -> DecodeResult {
        var result = DecodeResult()
        let decoder = JSONDecoder()

        var payload = data
        if payload.count > 3, payload[0] == 0xEF, payload[1] == 0xBB, payload[2] == 0xBF {
            payload = payload.subdata(in: 3..<payload.count)
        }
        guard !payload.isEmpty else {
            result.failures = [DecodeFailure(index: 1, name: "(整份文件)", reason: "文件是空的", raw: nil)]
            return result
        }
        guard let root = try? JSONSerialization.jsonObject(with: payload, options: [.fragmentsAllowed]) else {
            result.failures = [DecodeFailure(index: 1, name: "(整份文件)", reason: "不是合法的 JSON，检查是不是复制时少了括号", raw: nil)]
            return result
        }

        
        let foreignKeys: Set<String> = [
            "bookSourceName", "bookSourceUrl", "bookSourceGroup",
            "ruleSearch", "ruleExplore", "ruleBookInfo", "ruleToc", "ruleContent",
            "searchUrl", "exploreUrl", "bookUrlPattern", "ruleReview", "jsLib", "nextContentUrl"
        ]
        func looksForeign(_ object: [String: Any]) -> Bool {
            !Set(object.keys).isDisjoint(with: foreignKeys)
        }

        var rawItems: [[String: Any]] = []
        var structuralError: String? = nil
        if let array = root as? [Any] {
            rawItems = array.compactMap { $0 as? [String: Any] }
            if rawItems.count != array.count {
                structuralError = "数组里混了非对象的元素，Cay 书源每一项都必须是一个对象"
            }
        } else if let object = root as? [String: Any] {
            
            for key in ["sources", "bookSources", "book_sources", "data", "items", "list", "sourceList"] {
                guard let value = object[key] else { continue }
                if let array = value as? [Any] {
                    rawItems = array.compactMap { $0 as? [String: Any] }
                } else if let single = value as? [String: Any] {
                    rawItems = [single]
                }
                if !rawItems.isEmpty { break }
            }
            if rawItems.isEmpty { rawItems = [object] }
        } else {
            structuralError = "Cay 书源必须是 JSON 对象或对象数组"
        }
        if let structuralError {
            result.failures = [DecodeFailure(index: 1, name: "(整份文件)", reason: structuralError, raw: nil)]
            return result
        }

        var usedIds: Set<String> = []
        for (index, item) in rawItems.enumerated() {
            let label = "第 \(index + 1) 条"
            
            if looksForeign(item) {
                result.failures.append(DecodeFailure(index: index + 1, name: item["bookSourceName"] as? String ?? item["name"] as? String ?? "(无名)",
                                                      reason: "这是 Cay 原生书源格式，Cay 2.3 已切换为自研引擎，只认 Cay Source v1（cay: 1），不支持导入",
                                                      raw: item))
                continue
            }
            guard let itemData = try? JSONSerialization.data(withJSONObject: item),
                  var source = try? decoder.decode(BookSource.self, from: itemData) else {
                result.failures.append(DecodeFailure(index: index + 1, name: item["name"] as? String ?? "(无名)",
                                                      reason: "解析失败，检查字段类型", raw: item))
                continue
            }
            if source.mediaType == nil {
                let rawType = item["bookSourceType"] as? NSNumber
                if let n = rawType?.intValue, let mapped = CayMediaType(bookSourceType: n) {
                    source.mediaType = mapped
                } else if let s = item["bookSourceType"] as? String, let n = Int(s), let mapped = CayMediaType(bookSourceType: n) {
                    source.mediaType = mapped
                }
            }
            
            source = source.withGeneratedId()
            
            if usedIds.contains(source.id) {
                let base = source.id
                var suffix = 2
                while usedIds.contains("\(base)-\(suffix)") { suffix += 1 }
                let old = source.id
                source.id = "\(base)-\(suffix)"
                result.warnings.append(DecodeFailure(index: index + 1, name: source.name,
                                                      reason: "id 与前面的书源重复（都是「\(old)」），已自动改为「\(source.id)」；建议手写唯一 id",
                                                      raw: nil))
            }
            usedIds.insert(source.id)
            do {
                try validate(source, index: index)
            } catch {
                result.failures.append(DecodeFailure(index: index + 1, name: source.name,
                                                      reason: error.localizedDescription, raw: item))
                continue
            }
            result.sources.append(source)
        }
        return result
    }

    
    private static func validate(_ source: BookSource, index: Int) throws {
        let label = "第 \(index + 1) 个书源"
        
        
        guard source.cay == 1 else {
            throw SourceImportError.invalid("\(label) 不是 Cay Source v1（缺少或不等于 \"cay\": 1），Cay 不兼容其它 App 的书源格式，只认自家 cay: 1")
        }
        if source.name.isEmpty || source.name == "未命名书源" {
            throw SourceImportError.invalid("\(label) 缺少 name（书源名称）")
        }
        if source.id.isEmpty {
            throw SourceImportError.invalid("\(label) 缺少 id，且无法按 baseUrl 生成（请手写一个唯一 id）")
        }
        let operations = [source.search, source.detail, source.toc].compactMap { $0 }.count
            + (source.explore?.isEmpty == false ? 1 : 0)
            + (source.content == nil ? 0 : 1)
        if operations == 0 {
            throw SourceImportError.invalid("\(label)「\(source.name)」没有 search / explore / detail / toc / content 中任何一个操作，不是可用的 Cay 书源")
        }
        if source.baseUrl.isEmpty && source.search?.call == nil && source.detail?.call == nil
            && source.toc?.call == nil && source.content?.call == nil
            && (source.explore?.allSatisfy { $0.operation.call != nil } ?? true) {
            throw SourceImportError.invalid("\(label)「\(source.name)」缺少 baseUrl")
        }
    }
}







nonisolated struct CayBook: Codable, Identifiable, Equatable, @unchecked Sendable {
    var id: String
    var name: String
    var author: String?
    var cover: String?
    var intro: String?
    var kind: String?
    var wordCount: String?
    var lastChapter: String?
    var status: String?
    var url: String?
    var vars: [String: JSONValue]
    var sourceId: String
    
    var sourceIds: [String]
    
    var sourceBooks: [CayBook]?
    
    var mediaType: CayMediaType?

    init(id: String, name: String, sourceId: String) {
        self.id = id
        self.name = name
        self.sourceId = sourceId
        self.vars = [:]
        self.sourceIds = [sourceId]
        self.sourceBooks = nil
        self.mediaType = nil
    }

    
    
    enum CodingKeys: String, CodingKey {
        case id, name, author, cover, intro, kind, wordCount, lastChapter, status, url, vars, sourceId, sourceIds, mediaType
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        author = try c.decodeIfPresent(String.self, forKey: .author)
        cover = try c.decodeIfPresent(String.self, forKey: .cover)
        intro = try c.decodeIfPresent(String.self, forKey: .intro)
        kind = try c.decodeIfPresent(String.self, forKey: .kind)
        wordCount = try c.decodeIfPresent(String.self, forKey: .wordCount)
        lastChapter = try c.decodeIfPresent(String.self, forKey: .lastChapter)
        status = try c.decodeIfPresent(String.self, forKey: .status)
        url = try c.decodeIfPresent(String.self, forKey: .url)
        vars = (try c.decodeIfPresent([String: JSONValue].self, forKey: .vars)) ?? [:]
        sourceId = try c.decode(String.self, forKey: .sourceId)
        let ids = try c.decodeIfPresent([String].self, forKey: .sourceIds) ?? []
        sourceIds = ids.isEmpty ? [sourceId] : ids
        mediaType = try? c.decodeIfPresent(CayMediaType.self, forKey: .mediaType)
        sourceBooks = nil
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encodeIfPresent(author, forKey: .author)
        try c.encodeIfPresent(cover, forKey: .cover)
        try c.encodeIfPresent(intro, forKey: .intro)
        try c.encodeIfPresent(kind, forKey: .kind)
        try c.encodeIfPresent(wordCount, forKey: .wordCount)
        try c.encodeIfPresent(lastChapter, forKey: .lastChapter)
        try c.encodeIfPresent(status, forKey: .status)
        try c.encodeIfPresent(url, forKey: .url)
        try c.encode(vars, forKey: .vars)
        try c.encode(sourceId, forKey: .sourceId)
        try c.encode(sourceIds, forKey: .sourceIds)
        try c.encodeIfPresent(mediaType, forKey: .mediaType)
    }
}

nonisolated struct CayChapter: Codable, Identifiable, Equatable, @unchecked Sendable {
    var id: String
    var title: String
    var isVolume: Bool
    var isVip: Bool
    var info: String?
    var vars: [String: JSONValue]

    init(id: String, title: String) {
        self.id = id
        self.title = title
        self.isVolume = false
        self.isVip = false
        self.vars = [:]
    }
}

nonisolated extension CayChapter {
    
    
    var displayTitle: String { CayChapter.cleanTitle(title) }

    static func cleanTitle(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return trimmed }
        if let range = trimmed.range(of: #"^\d{1,4}\s*[.、．,，:：]\s*"#, options: .regularExpression) {
            let rest = String(trimmed[range.upperBound...]).trimmingCharacters(in: .whitespaces)
            if !rest.isEmpty { return rest }
        }
        return trimmed
    }
}


nonisolated struct Paragraph: Codable, Identifiable, Equatable, @unchecked Sendable {
    var id: Int
    var text: String?
    var image: String?

    var isImage: Bool { image != nil }
}

nonisolated struct CayChapterContent: Codable, Equatable, @unchecked Sendable {
    var title: String?
    var paragraphs: [Paragraph]
    var authorNote: String?
}




nonisolated struct RunContext {
    var source: BookSource
    var key: String = ""
    var page: Int = 1
    var pageIndex: Int = 0
    var entry: [String: JSONValue] = [:]
    var book: CayBook?
    var chapter: CayChapter?
    var login: [String: JSONValue] = [:]
    var options: [String: JSONValue] = [:]
    var store: [String: JSONValue] = [:]
    var paragraph: Int?
    var paragraphKey: String?
    var cursor: String = ""
    
    var comment: [String: Any]?

    
    func flattened() -> [String: Any] {
        var dict: [String: Any] = [:]
        dict["baseUrl"] = source.baseUrl
        dict["source"] = ["id": source.id, "name": source.name]
        dict["key"] = key
        dict["page"] = page
        dict["pageIndex"] = pageIndex
        dict["entry"] = entry.mapValues { $0.any }
        dict["login"] = login.mapValues { $0.any }
        dict["options"] = options.mapValues { $0.any }
        dict["store"] = store.mapValues { $0.any }
        if let comment { dict["comment"] = comment }
        if let book {
            var b: [String: Any] = [
                "id": book.id, "name": book.name,
                "vars": book.vars.mapValues { $0.any }
            ]
            if let v = book.author { b["author"] = v }
            if let v = book.cover { b["cover"] = v }
            if let v = book.intro { b["intro"] = v }
            if let v = book.kind { b["kind"] = v }
            if let v = book.wordCount { b["wordCount"] = v }
            if let v = book.lastChapter { b["lastChapter"] = v }
            if let v = book.status { b["status"] = v }
            if let v = book.url { b["url"] = v }
            dict["book"] = b
        }
        if let chapter {
            var ch: [String: Any] = [
                "id": chapter.id, "title": chapter.title,
                "isVolume": chapter.isVolume, "isVip": chapter.isVip,
                "vars": chapter.vars.mapValues { $0.any }
            ]
            if let v = chapter.info { ch["info"] = v }
            dict["chapter"] = ch
        }
        if let paragraph { dict["paragraph"] = paragraph }
        if let paragraphKey { dict["paragraphKey"] = paragraphKey }
        dict["cursor"] = cursor
        return dict
    }
}

nonisolated extension CayBook {
    
    
    var resultCardId: String { sourceId + "\u{1F}" + id }

    
    
    
    var latestChapterText: String? {
        guard let raw = lastChapter?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else { return nil }
        return raw.hasPrefix("最新") ? raw : "最新：" + raw
    }
}

// MARK: - 书源导入错误

nonisolated enum SourceImportError: LocalizedError {
    case empty
    case invalid(String)

    var errorDescription: String? {
        switch self {
        case .empty: return "没有解析到任何书源"
        case .invalid(let m): return m
        }
    }
}
