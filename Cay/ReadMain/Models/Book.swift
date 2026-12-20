import Foundation
import CryptoKit

/// 与 Cay `BaseBook.getKindList()` 一致的展示标签。
/// 独立的字数字段在前，kind 仅按英文逗号和换行拆分，其余内容原样保留。
nonisolated struct BookTagMetadata: Equatable, Sendable {
    let tags: [String]

    init(kind: String?, wordCount: String?) {
        var tags: [String] = []
        if let wordCount {
            if !wordCount.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                tags.append(wordCount)
            }
        }

        tags.append(contentsOf: Self.parseKind(kind))
        self.tags = tags
    }

    init(book: Book) {
        self.init(kind: book.kind, wordCount: book.wordCount)
    }

    var isEmpty: Bool {
        tags.isEmpty
    }

    private static func parseKind(_ kind: String?) -> [String] {
        guard let kind, !kind.isEmpty else { return [] }
        return kind
            .components(separatedBy: CharacterSet(charactersIn: ",\n"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }
}

// MARK: - 书籍模型
nonisolated struct Book: Codable, Identifiable, Hashable, Sendable, ShelfBook {
    /// 书籍唯一标识（持久化存储，不随换源变化）
    var bookId: String
    
    var id: String { bookId }
    var displayTitle: String { bookname }
    var displayAuthor: String? { author }

    static func normalizedIdentifier(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func resolvedBookId(savedId: String?, bookUrl: String, bookSourceUrl: String?) -> String {
        if let savedId = normalizedIdentifier(savedId) {
            return savedId
        }
        if let normalizedBookUrl = normalizedIdentifier(bookUrl),
           let normalizedSourceUrl = normalizedIdentifier(bookSourceUrl) {
            return "\(normalizedSourceUrl)@\(normalizedBookUrl)"
        }
        if let normalizedBookUrl = normalizedIdentifier(bookUrl) {
            return normalizedBookUrl
        }
        return UUID().uuidString
    }

    @discardableResult
    mutating func normalizeBookIdIfNeeded() -> Bool {
        let normalized = Self.resolvedBookId(savedId: bookId, bookUrl: bookUrl, bookSourceUrl: bookSourceUrl)
        guard normalized != bookId else { return false }
        bookId = normalized
        return true
    }

    /// 唯一复合业务键：`<bookSourceUrl>@<bookUrl>`（无历史 `"0_"` 前缀）
    static func originKey(bookUrl: String, bookSourceUrl: String?) -> String {
        let normalizedBookUrl = normalizedIdentifier(bookUrl) ?? bookUrl
        let normalizedSourceUrl = normalizedIdentifier(bookSourceUrl) ?? ""
        return "\(normalizedSourceUrl)@\(normalizedBookUrl)"
    }

    var originKey: String {
        Self.originKey(bookUrl: bookUrl, bookSourceUrl: bookSourceUrl)
    }
    
    /// 书籍内容指纹（10 位 MD5），基于书名+作者，不包含配置信息
    /// 用于换源缓存等跨配置场景的稳定标识
    var contentFingerprint: String {
        let raw = "\(bookname)@\(author ?? "")"
        let data = Data(raw.utf8)
        let digest = Insecure.MD5.hash(data: data)
        return digest.prefix(5).map { String(format: "%02x", $0) }.joined()  // 5 bytes = 10 hex chars
    }
    
    /// 判断两本书是否为同一内容（同名同作者），忽略大小写和首尾空白差异
    /// 用于书架去重、加入书架判断等场景，比 contentFingerprint 直接比较更健壮
    nonisolated func isSameContent(as other: Book) -> Bool {
        // 快速路径：指纹完全一致
        if contentFingerprint == other.contentFingerprint { return true }
        // 慢速路径：标准化后比较（忽略大小写 + 首尾空白）
        let name1 = bookname.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let name2 = other.bookname.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !name1.isEmpty, name1 == name2 else { return false }
        let author1 = (author ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let author2 = (other.author ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return author1 == author2
    }

    nonisolated func matchesSourceScope(as other: Book) -> Bool {
        Self.normalizedIdentifier(bookSourceUrl) == Self.normalizedIdentifier(other.id)
    }

    nonisolated func matchesBookshelfIdentity(as other: Book) -> Bool {
        Self.normalizedIdentifier(bookUrl) == Self.normalizedIdentifier(other.bookUrl)
            && matchesSourceScope(as: other)
    }

    var bookUrl: String
    var bookname: String
    var author: String?
    var coverUrl: String?
    /// 用户手动选择或自动保存的封面 URL（优先级高于 coverUrl，不会被换源覆盖）
    var customCoverUrl: String?
    var intro: String?
    var kind: String?
    var wordCount: String?
    var lastChapter: String?
    let bookSourceUrl: String?
    var durChapterIndex: Int?
    var durChapterPos: Double?
    var durChapterTitle: String?
    var webViewScrollProgress: WebViewScrollProgress?
    var totalChapterCount: Int?
    var group: String?
    var useReplaceRule: Int?
    /// 书架置顶状态（一等公民字段，存储于 `books.is_pinned`）
    var isPinned: Bool = false
    /// 最后阅读时间（一等公民字段，存储于 `books.last_read_time`）
    var lastReadTime: Date?

    /// 是否启用净化替换规则（默认开启，对齐 Cay Book.getUseReplaceRule() 默认 true）
    var isReplaceRuleEnabled: Bool {
        (useReplaceRule ?? 1) != 0
    }
    
    /// 存储书籍变量的 JSON 字符串（用于 cay.store.get/set 跨请求传递数据）
    var variable: String?
    /// 目录 URL（独立于 variable 存储，避免污染 book.variable）
    var tocUrl: String?
    /// 书源解析的反向目录标记
    var reverseToc: Bool?
    /// Cay BookType 位标志（8=TEXT, 32=AUDIO, 64=IMAGE, 128=WEB_FILE, 512=VIDEO）
    var bookType: Int?
    /// 网盘/文件书源解析出的下载链接列表
    var downloadUrls: [String]?
    /// 内存瞬态缓存：搜索直跳详情页或 tocUrl == bookUrl 时复用 HTML，避免重复请求触发 WAF（不落盘）
    var infoHtml: String?
    var tocHtml: String?
    /// 无损透传的上游 Cay `Book.kt` 扩展字段 JSON（保存 readConfig / charset / latestChapterTime 等，零字段截断）
    var cayOverlayJson: String?

    static func chapterCacheKey(bookUrl: String, bookSourceUrl: String?) -> String {
        originKey(bookUrl: bookUrl, bookSourceUrl: bookSourceUrl)
    }

    var chapterCacheKey: String {
        originKey
    }
    
    /// 书籍变量映射（计算属性，从 variable JSON 解析；兼容数字/布尔/嵌套 JSON 值，不会静默清空）
    var variableMap: [String: String] {
        get {
            guard let variable = variable,
                  let data = variable.data(using: .utf8),
                  let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return [:]
            }
            var out: [String: String] = [:]
            out.reserveCapacity(raw.count)
            for (k, v) in raw {
                if let s = v as? String {
                    out[k] = s
                } else if JSONSerialization.isValidJSONObject(v),
                          let nested = try? JSONSerialization.data(withJSONObject: v),
                          let nestedStr = String(data: nested, encoding: .utf8) {
                    out[k] = nestedStr
                } else if !(v is NSNull) {
                    out[k] = String(describing: v)
                }
            }
            return out
        }
        set {
            if newValue.isEmpty {
                variable = nil
            } else if let data = try? JSONSerialization.data(withJSONObject: newValue),
                      let str = String(data: data, encoding: .utf8) {
                variable = str
            }
        }
    }

    mutating func putVariable(_ key: String, _ value: String?) {
        var map = variableMap
        if let value { map[key] = value } else { map.removeValue(forKey: key) }
        variableMap = map
    }

    func getVariable(_ key: String) -> String? {
        variableMap[key]
    }
    
    // 使用动态key同时支持不同API返回的字段名
    enum CodingKeys: String, CodingKey {
        case bookId
        case bookUrl
        case name  // 搜索API返回的字段
        case bookname  // 书架API返回的字段
        case author
        case coverUrl
        case customCoverUrl
        case intro
        case kind
        case wordCount
        case lastChapter  // 搜索API返回的字段
        case latestChapterTitle  // 书架API返回的字段
        case bookSourceUrl
        case origin  // 书架API可能用 origin 代替 bookSourceUrl
        case durChapterIndex
        case durChapterPos
        case durChapterTitle
        case webViewScrollProgress
        case totalChapterCount
        case group
        case useReplaceRule
        case isPinned
        case lastReadTime
        case variable  // 书籍变量存储
        case tocUrl
        case reverseToc
        case bookType
        case downloadUrls
        case cayOverlayJson
    }

    // 自定义解码，同时支持 "name" 和 "bookname"
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        
        bookUrl = try container.decode(String.self, forKey: .bookUrl)        
        // 优先尝试 "name"，然后尝试 "bookname"（空字符串视为缺失）
        if let name = try? container.decode(String.self, forKey: .name), !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            bookname = name
        } else if let name = try? container.decode(String.self, forKey: .bookname), !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            bookname = name
        } else {
            bookname = "未知书名"
        }
        
        author = try container.decodeIfPresent(String.self, forKey: .author)
        coverUrl = try container.decodeIfPresent(String.self, forKey: .coverUrl)
        customCoverUrl = try container.decodeIfPresent(String.self, forKey: .customCoverUrl)
        intro = try container.decodeIfPresent(String.self, forKey: .intro)
        kind = try container.decodeIfPresent(String.self, forKey: .kind)
        wordCount = try container.decodeIfPresent(String.self, forKey: .wordCount)
        
        // lastChapter 可能是 "lastChapter" 或 "latestChapterTitle"
        let chapter1 = try? container.decodeIfPresent(String.self, forKey: .lastChapter)
        let chapter2 = try? container.decodeIfPresent(String.self, forKey: .latestChapterTitle)
        if let c = chapter1 ?? nil, !c.isEmpty {
            lastChapter = c
        } else if let c = chapter2 ?? nil, !c.isEmpty {
            lastChapter = c
        } else {
            lastChapter = nil
        }
        
        // bookSourceUrl 可能是 "bookSourceUrl" 或 "origin"
        if let sourceUrl = try? container.decodeIfPresent(String.self, forKey: .bookSourceUrl), !sourceUrl.isEmpty {
            bookSourceUrl = sourceUrl
        } else if let sourceUrl = try? container.decodeIfPresent(String.self, forKey: .origin), !sourceUrl.isEmpty {
            bookSourceUrl = sourceUrl
        } else {
            bookSourceUrl = nil
        }
        
        // bookId：优先读取已存值；旧数据为空时回退到 legacyId，再兜底 UUID，避免空标识进入同步层
        let savedBookId: String?
        do {
            savedBookId = try container.decodeIfPresent(String.self, forKey: .bookId)
        } catch {
            savedBookId = nil
        }
        bookId = Self.resolvedBookId(savedId: savedBookId, bookUrl: bookUrl, bookSourceUrl: bookSourceUrl)
        
        durChapterIndex = try container.decodeIfPresent(Int.self, forKey: .durChapterIndex)
        durChapterPos = try container.decodeIfPresent(Double.self, forKey: .durChapterPos)
        durChapterTitle = try container.decodeIfPresent(String.self, forKey: .durChapterTitle)
        webViewScrollProgress = try container.decodeIfPresent(WebViewScrollProgress.self, forKey: .webViewScrollProgress)
        totalChapterCount = try container.decodeIfPresent(Int.self, forKey: .totalChapterCount)
        group = try container.decodeIfPresent(String.self, forKey: .group)
        
        // useReplaceRule 可能是 Int 或 Bool，需要同时处理
        if let intValue = try? container.decodeIfPresent(Int.self, forKey: .useReplaceRule) {
            useReplaceRule = intValue
        } else if let boolValue = try? container.decodeIfPresent(Bool.self, forKey: .useReplaceRule) {
            useReplaceRule = boolValue ? 1 : 0
        } else {
            useReplaceRule = nil
        }

        isPinned = (try? container.decodeIfPresent(Bool.self, forKey: .isPinned)) ?? false
        lastReadTime = try? container.decodeIfPresent(Date.self, forKey: .lastReadTime)
        
        // 解码书籍变量
        variable = try container.decodeIfPresent(String.self, forKey: .variable)
        tocUrl = try container.decodeIfPresent(String.self, forKey: .tocUrl)
        reverseToc = try container.decodeIfPresent(Bool.self, forKey: .reverseToc)
        bookType = try container.decodeIfPresent(Int.self, forKey: .bookType)
        downloadUrls = try container.decodeIfPresent([String].self, forKey: .downloadUrls)
        // 覆盖数据
        cayOverlayJson = try container.decodeIfPresent(String.self, forKey: .cayOverlayJson)
        infoHtml = nil
        tocHtml = nil
    }
    
    // 自定义编码，使用 "name" 和 "origin" 以兼容 saveBook API
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        
        try container.encode(bookId, forKey: .bookId)
        try container.encode(bookUrl, forKey: .bookUrl)
        try container.encode(bookname, forKey: .name)  // 编码为 "name" 以兼容API
        try container.encodeIfPresent(author, forKey: .author)
        try container.encodeIfPresent(coverUrl, forKey: .coverUrl)
        try container.encodeIfPresent(customCoverUrl, forKey: .customCoverUrl)
        try container.encodeIfPresent(intro, forKey: .intro)
        try container.encodeIfPresent(kind, forKey: .kind)
        try container.encodeIfPresent(wordCount, forKey: .wordCount)
        try container.encodeIfPresent(lastChapter, forKey: .lastChapter)
        try container.encodeIfPresent(bookSourceUrl, forKey: .origin)  // 编码为 "origin" 以兼容API
        try container.encodeIfPresent(durChapterIndex, forKey: .durChapterIndex)
        try container.encodeIfPresent(durChapterPos, forKey: .durChapterPos)
        try container.encodeIfPresent(durChapterTitle, forKey: .durChapterTitle)
        try container.encodeIfPresent(webViewScrollProgress, forKey: .webViewScrollProgress)
        try container.encodeIfPresent(totalChapterCount, forKey: .totalChapterCount)
        try container.encodeIfPresent(group, forKey: .group)
        try container.encodeIfPresent(useReplaceRule, forKey: .useReplaceRule)
        if isPinned { try container.encode(isPinned, forKey: .isPinned) }
        try container.encodeIfPresent(lastReadTime, forKey: .lastReadTime)
        try container.encodeIfPresent(variable, forKey: .variable)
        try container.encodeIfPresent(tocUrl, forKey: .tocUrl)
        try container.encodeIfPresent(reverseToc, forKey: .reverseToc)
        try container.encodeIfPresent(bookType, forKey: .bookType)
        try container.encodeIfPresent(downloadUrls, forKey: .downloadUrls)
        try container.encodeIfPresent(cayOverlayJson, forKey: .cayOverlayJson)
    }
    
    // 手动初始化方法
    nonisolated init(
        bookUrl: String,
        bookname: String,
        author: String? = nil,
        coverUrl: String? = nil,
        customCoverUrl: String? = nil,
        intro: String? = nil,
        kind: String? = nil,
        wordCount: String? = nil,
        lastChapter: String? = nil,
        bookSourceUrl: String? = nil,
        durChapterIndex: Int? = nil,
        durChapterPos: Double? = nil,
        durChapterTitle: String? = nil,
        webViewScrollProgress: WebViewScrollProgress? = nil,
        totalChapterCount: Int? = nil,
        group: String? = nil,
        useReplaceRule: Int? = nil,
        isPinned: Bool = false,
        lastReadTime: Date? = nil,
        variable: String? = nil,
        tocUrl: String? = nil,
        reverseToc: Bool? = nil,
        bookType: Int? = nil,
        downloadUrls: [String]? = nil,
        infoHtml: String? = nil,
        tocHtml: String? = nil,
        cayOverlayJson: String? = nil
    ) {
        self.bookUrl = bookUrl
        self.bookname = bookname
        self.author = author
        self.coverUrl = coverUrl
        self.customCoverUrl = customCoverUrl
        self.intro = intro
        self.kind = kind
        self.wordCount = wordCount
        self.lastChapter = lastChapter
        self.bookSourceUrl = bookSourceUrl
        self.durChapterIndex = durChapterIndex
        self.durChapterPos = durChapterPos
        self.durChapterTitle = durChapterTitle
        self.webViewScrollProgress = webViewScrollProgress
        self.totalChapterCount = totalChapterCount
        self.group = group
        self.useReplaceRule = useReplaceRule
        self.isPinned = isPinned
        self.lastReadTime = lastReadTime
        self.variable = variable
        self.tocUrl = tocUrl
        self.reverseToc = reverseToc
        self.bookType = bookType
        self.downloadUrls = downloadUrls
        self.infoHtml = infoHtml
        self.tocHtml = tocHtml
        self.cayOverlayJson = cayOverlayJson
        self.bookId = UUID().uuidString
    }
    
    /// 实际显示用的封面 URL（优先级：customCoverUrl > coverUrl）
    /// 确保用户手动选择或搜索时自动保存的封面不会被换源覆盖
    var effectiveCoverUrl: String? {
        if let custom = customCoverUrl, !custom.isEmpty { return custom }
        return coverUrl
    }
    
    // MARK: - 书架卡片显示属性与统一媒体类型判断

    enum MediaKind: Sendable, Equatable {
        case novel
        case audio
        case manga
    }

    nonisolated func resolvedMediaKind(source: BookSource?) -> MediaKind {
        let resolvedType = bookType ?? getVariable("bookType").flatMap(Int.init)
        if let type = resolvedType, type > 0 {
            if type == 1 || (type & 32) != 0 { return .audio }
            if type == 2 || (type & 64) != 0 { return .manga }
            if (type & 8) != 0 { return .novel }
        }
        if let source {
            if source.mediaType == .audio { return .audio }
            if source.mediaType == .comic { return .manga }
        }
        return .novel
    }

    @MainActor
    var resolvedMediaKind: MediaKind {
        let source = bookSourceUrl.flatMap { SourceService.shared.getSource(byUrl: $0) }
        return resolvedMediaKind(source: source)
    }
    
    /// 书籍语言标签（默认中文简体）
    var displayLanguage: String { "ZH-HANS" }
    
    /// 书籍格式标签（漫画 / 小说 / 听书）
    @MainActor
    var displayFormat: String {
        switch resolvedMediaKind {
        case .audio: return "AUDIO"
        case .manga: return "MANGA"
        case .novel: return "NOVEL"
        }
    }
    
    /// 阅读状态标签
    var displayStatus: String {
        guard let idx = durChapterIndex, idx >= 0 else { return "IDLE" }
        return "READING"
    }
    
    /// 阅读进度百分比文本（如 "35%"）
    /// durChapterIndex 是 0-based，进度 = (idx+1) / total
    var readingProgressText: String {
        guard let idx = durChapterIndex, idx >= 0 else { return "0%" }
        guard let total = totalChapterCount, total > 0 else { return "0%" }
        let pct = Int(min(Double(idx + 1) / Double(total) * 100, 100))
        return "\(pct)%"
    }
    
    /// 阅读进度 0.0~1.0
    /// durChapterIndex 是 0-based，进度 = (idx+1) / total
    var readingProgress: Double {
        guard let idx = durChapterIndex, idx >= 0 else { return 0 }
        guard let total = totalChapterCount, total > 0 else { return 0 }
        return min(Double(idx + 1) / Double(total), 1.0)
    }

    /// 返回保留搜索/换源及 Cay 分类匹配所需字段的轻量副本
    /// 保留 kind/wordCount/intro（对齐 Cay SearchBook）以及 variable transport 供后续详情/目录/正文使用
    nonisolated func searchMinimal() -> Book {
        let trimmedIntro: String? = intro.flatMap { raw in
            let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty else { return nil }
            return cleaned.count > 300 ? String(cleaned.prefix(300)) : cleaned
        }
        return Book(
            bookUrl: bookUrl,
            bookname: bookname,
            author: author,
            coverUrl: coverUrl,
            intro: trimmedIntro,
            kind: kind,
            wordCount: wordCount,
            lastChapter: lastChapter,
            bookSourceUrl: bookSourceUrl,
            variable: variable,
            tocUrl: tocUrl,
            reverseToc: reverseToc,
            bookType: bookType,
            downloadUrls: downloadUrls,
            infoHtml: infoHtml,
            tocHtml: tocHtml,
            cayOverlayJson: cayOverlayJson
        )
    }

    nonisolated func hash(into hasher: inout Hasher) {
        hasher.combine(bookId)
        hasher.combine(bookUrl)
        hasher.combine(bookSourceUrl)
        hasher.combine(bookname)
        hasher.combine(author)
        hasher.combine(coverUrl)
        hasher.combine(customCoverUrl)
        hasher.combine(intro)
        hasher.combine(kind)
        hasher.combine(wordCount)
        hasher.combine(lastChapter)
        hasher.combine(durChapterIndex)
        hasher.combine(durChapterPos)
        hasher.combine(durChapterTitle)
        hasher.combine(webViewScrollProgress)
        hasher.combine(totalChapterCount)
        hasher.combine(group)
        hasher.combine(useReplaceRule)
        hasher.combine(isPinned)
        hasher.combine(lastReadTime)
        hasher.combine(variable)
        hasher.combine(tocUrl)
        hasher.combine(reverseToc)
        hasher.combine(bookType)
        hasher.combine(downloadUrls)
        hasher.combine(cayOverlayJson)
    }

    nonisolated static func == (lhs: Book, rhs: Book) -> Bool {
        lhs.bookId == rhs.bookId
            && lhs.bookUrl == rhs.bookUrl
            && lhs.id == rhs.id
            && lhs.bookname == rhs.bookname
            && lhs.author == rhs.author
            && lhs.coverUrl == rhs.coverUrl
            && lhs.customCoverUrl == rhs.customCoverUrl
            && lhs.intro == rhs.intro
            && lhs.kind == rhs.kind
            && lhs.wordCount == rhs.wordCount
            && lhs.lastChapter == rhs.lastChapter
            && lhs.durChapterIndex == rhs.durChapterIndex
            && lhs.durChapterPos == rhs.durChapterPos
            && lhs.durChapterTitle == rhs.durChapterTitle
            && lhs.webViewScrollProgress == rhs.webViewScrollProgress
            && lhs.totalChapterCount == rhs.totalChapterCount
            && lhs.group == rhs.group
            && lhs.useReplaceRule == rhs.useReplaceRule
            && lhs.isPinned == rhs.isPinned
            && lhs.lastReadTime == rhs.lastReadTime
            && lhs.variable == rhs.variable
            && lhs.tocUrl == rhs.tocUrl
            && lhs.reverseToc == rhs.reverseToc
            && lhs.bookType == rhs.bookType
            && lhs.downloadUrls == rhs.downloadUrls
            && lhs.cayOverlayJson == rhs.cayOverlayJson
    }
}

// MARK: - Typed Canonical Cay Book Wire Schema (Single Codable Schema + Lossless Extra Fields)

nonisolated enum CayJsonValue: Codable, Sendable, Equatable {
    case string(String)
    case int(Int64)
    case double(Double)
    case bool(Bool)
    case array([CayJsonValue])
    case object([String: CayJsonValue])
    case null

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let i = try? c.decode(Int64.self) { self = .int(i) }
        else if let d = try? c.decode(Double.self) { self = .double(d) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([CayJsonValue].self) { self = .array(a) }
        else if let o = try? c.decode([String: CayJsonValue].self) { self = .object(o) }
        else { self = .null }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .string(let s): try c.encode(s)
        case .int(let i): try c.encode(i)
        case .double(let d): try c.encode(d)
        case .bool(let b): try c.encode(b)
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        case .null: try c.encodeNil()
        }
    }

    var boolValue: Bool? {
        switch self {
        case .bool(let b): return b
        case .int(let i): return i != 0
        default: return nil
        }
    }

    var stringValue: String? {
        if case .string(let s) = self { return s }
        return nil
    }

    var intValue: Int? {
        switch self {
        case .int(let i): return Int(i)
        case .double(let d): return Int(d)
        default: return nil
        }
    }

    var objectValue: [String: CayJsonValue]? {
        if case .object(let o) = self { return o }
        return nil
    }

    var stringArrayValue: [String]? {
        if case .array(let arr) = self { return arr.compactMap(\.stringValue) }
        return nil
    }
}

private nonisolated struct CayDynamicCodingKey: CodingKey {
    var stringValue: String
    var intValue: Int?
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { self.intValue = intValue; self.stringValue = String(intValue) }
    init(_ name: String) { self.stringValue = name }
}

/// Lossless canonical upstream `io.cay.app.data.entities.Book` JSON wire representation.
nonisolated struct CayBookWire: Codable, Sendable {
    var fields: [String: CayJsonValue]

    private static let mappedKeys: Set<String> = [
        "bookUrl", "tocUrl", "origin", "originName", "name", "author", "kind",
        "coverUrl", "intro", "wordCount", "latestChapterTitle", "variable",
        "infoHtml", "tocHtml", "downloadUrls", "type", "totalChapterNum",
        "durChapterIndex", "durChapterPos", "durChapterTitle", "customCoverUrl",
        "useReplaceRule"
    ]

    init(fields: [String: CayJsonValue] = [:]) {
        self.fields = fields
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CayDynamicCodingKey.self)
        var out: [String: CayJsonValue] = [:]
        out.reserveCapacity(c.allKeys.count)
        for key in c.allKeys {
            out[key.stringValue] = (try? c.decode(CayJsonValue.self, forKey: key)) ?? .null
        }
        self.fields = out
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CayDynamicCodingKey.self)
        for (k, v) in fields where v != .null {
            try c.encode(v, forKey: CayDynamicCodingKey(k))
        }
    }

    private func nonEmptyString(_ key: String) -> String? {
        guard let s = fields[key]?.stringValue, !s.isEmpty else { return nil }
        return s
    }

    func toBook(merging original: Book? = nil, source: BookSource) -> Book {
        let readConfig = fields["readConfig"]?.objectValue
        let revToc = readConfig?["reverseToc"]?.boolValue
        let decodedUseReplace: Int? = (readConfig?["useReplaceRule"]?.boolValue ?? fields["useReplaceRule"]?.boolValue).map { $0 ? 1 : 0 }

        var overlay: [String: CayJsonValue] = [:]
        if let existing = original?.cayOverlayJson,
           let data = existing.data(using: .utf8),
           let prev = try? JSONDecoder().decode([String: CayJsonValue].self, from: data) {
            overlay = prev
        }
        for (k, v) in fields where !Self.mappedKeys.contains(k) {
            if v == .null { overlay.removeValue(forKey: k) } else { overlay[k] = v }
        }
        let overlayJson: String? = overlay.isEmpty ? nil : (try? JSONEncoder().encode(overlay)).flatMap { String(data: $0, encoding: .utf8) }

        if var u = original {
            if let v = nonEmptyString("bookUrl") { u.bookUrl = v }
            if let v = nonEmptyString("name") { u.bookname = v }
            if let v = nonEmptyString("author") { u.author = v }
            if let v = nonEmptyString("coverUrl") { u.coverUrl = v }
            if fields.keys.contains("customCoverUrl") { u.customCoverUrl = fields["customCoverUrl"]?.stringValue }
            if let v = nonEmptyString("intro") { u.intro = v }
            if let v = nonEmptyString("kind") { u.kind = v }
            if let v = nonEmptyString("wordCount") { u.wordCount = v }
            if let v = nonEmptyString("latestChapterTitle") { u.lastChapter = v }
            if fields.keys.contains("variable") { u.variable = fields["variable"]?.stringValue }
            if let v = nonEmptyString("tocUrl") { u.tocUrl = v }
            if let v = fields["type"]?.intValue, v > 0 { u.bookType = v }
            if let v = nonEmptyString("infoHtml") { u.infoHtml = v }
            if let v = nonEmptyString("tocHtml") { u.tocHtml = v }
            if let v = fields["downloadUrls"]?.stringArrayValue, !v.isEmpty { u.downloadUrls = v }
            if let v = fields["totalChapterNum"]?.intValue, v > 0 { u.totalChapterCount = v }
            // Protect local reading progress from JVM default 0 / Int truncation while honoring explicit non-zero JS mutations.
            if let v = fields["durChapterIndex"]?.intValue, (v > 0 || u.durChapterIndex == nil), v >= 0 {
                u.durChapterIndex = v
            }
            if let v = fields["durChapterPos"]?.intValue, v >= 0 {
                if u.durChapterPos == nil {
                    u.durChapterPos = Double(v)
                } else if v > 0, Int(u.durChapterPos!) != v {
                    u.durChapterPos = Double(v)
                }
            }
            if let v = nonEmptyString("durChapterTitle") { u.durChapterTitle = v }
            if let rev = revToc { u.reverseToc = rev }
            if let ur = decodedUseReplace { u.useReplaceRule = ur }
            u.cayOverlayJson = overlayJson
            return u
        }

        var book = Book(
            bookUrl: fields["bookUrl"]?.stringValue ?? "",
            bookname: fields["name"]?.stringValue ?? "",
            author: fields["author"]?.stringValue,
            coverUrl: fields["coverUrl"]?.stringValue,
            intro: fields["intro"]?.stringValue,
            kind: fields["kind"]?.stringValue,
            wordCount: fields["wordCount"]?.stringValue,
            lastChapter: fields["latestChapterTitle"]?.stringValue,
            bookSourceUrl: nonEmptyString("origin") ?? source.id,
            useReplaceRule: decodedUseReplace,
            variable: fields["variable"]?.stringValue,
            tocUrl: nonEmptyString("tocUrl"),
            bookType: fields["type"]?.intValue.flatMap { $0 > 0 ? $0 : nil },
            infoHtml: fields["infoHtml"]?.stringValue,
            tocHtml: fields["tocHtml"]?.stringValue,
            cayOverlayJson: overlayJson
        )
        if let v = nonEmptyString("customCoverUrl") { book.customCoverUrl = v }
        if let v = fields["durChapterIndex"]?.intValue, v >= 0 { book.durChapterIndex = v }
        if let v = fields["durChapterPos"]?.intValue, v >= 0 { book.durChapterPos = Double(v) }
        if let v = nonEmptyString("durChapterTitle") { book.durChapterTitle = v }
        if let urls = fields["downloadUrls"]?.stringArrayValue, !urls.isEmpty { book.downloadUrls = urls }
        if let count = fields["totalChapterNum"]?.intValue, count > 0 { book.totalChapterCount = count }
        if let rev = revToc { book.reverseToc = rev }
        return book
    }
}

extension Book {
    nonisolated func toCayWire(source: BookSource? = nil, overrideTocUrl: String? = nil) -> CayBookWire {
        var fields: [String: CayJsonValue] = [:]
        if let overlay = cayOverlayJson,
           let data = overlay.data(using: .utf8),
           let extra = try? JSONDecoder().decode([String: CayJsonValue].self, from: data) {
            fields = extra
        }
        fields["bookUrl"] = .string(bookUrl)
        fields["tocUrl"] = .string(overrideTocUrl ?? (tocUrl?.isEmpty == false ? tocUrl! : ""))
        fields["origin"] = .string(bookSourceUrl ?? source?.id ?? "")
        if let originName = source?.name, !originName.isEmpty {
            fields["originName"] = .string(originName)
        } else if fields["originName"] == nil {
            fields["originName"] = .string("")
        }
        fields["name"] = .string(bookname)
        fields["author"] = .string(author ?? "")
        if let v = kind { fields["kind"] = .string(v) }
        if let v = coverUrl { fields["coverUrl"] = .string(v) }
        if let v = customCoverUrl { fields["customCoverUrl"] = .string(v) }
        if let v = intro { fields["intro"] = .string(v) }
        if let v = wordCount { fields["wordCount"] = .string(v) }
        if let v = lastChapter { fields["latestChapterTitle"] = .string(v) }
        if let v = variable { fields["variable"] = .string(v) } else { fields.removeValue(forKey: "variable") }
        if let v = infoHtml { fields["infoHtml"] = .string(v) }
        if let v = tocHtml { fields["tocHtml"] = .string(v) }
        if let v = downloadUrls { fields["downloadUrls"] = .array(v.map(CayJsonValue.string)) }
        if let v = bookType, v > 0 { fields["type"] = .int(Int64(v)) }
        if let v = totalChapterCount { fields["totalChapterNum"] = .int(Int64(v)) }
        if let v = durChapterIndex { fields["durChapterIndex"] = .int(Int64(v)) }
        if let v = durChapterPos { fields["durChapterPos"] = .int(Int64(v)) }
        if let v = durChapterTitle { fields["durChapterTitle"] = .string(v) }

        var rc = fields["readConfig"]?.objectValue ?? [:]
        if let rev = reverseToc { rc["reverseToc"] = .bool(rev) }
        let useReplace = isReplaceRuleEnabled
        rc["useReplaceRule"] = .bool(useReplace)
        fields["useReplaceRule"] = .bool(useReplace)
        fields["readConfig"] = .object(rc)
        return CayBookWire(fields: fields)
    }

    nonisolated func toCayWireJSON(source: BookSource? = nil, overrideTocUrl: String? = nil) throws -> String {
        let data = try JSONEncoder().encode(toCayWire(source: source, overrideTocUrl: overrideTocUrl))
        guard let str = String(data: data, encoding: .utf8) else {
            throw SourceParserError.decodingFailed
        }
        return str
    }
}
