import Foundation

// MARK: - 可显示章节协议

/// 统一章节显示协议，让 Chapter 和 LocalChapter 都能用于目录列表、搜索等通用 UI
protocol ReadableChapter: Identifiable where ID == Int {
    var displayTitle: String { get }
    var displaySubtitle: String? { get }
    var showsLockedIndicator: Bool { get }
    var isVolume: Bool { get }
}

extension ReadableChapter {
    nonisolated var displaySubtitle: String? { nil }
    nonisolated var showsLockedIndicator: Bool { false }
    nonisolated var isVolume: Bool { false }
}

// MARK: - 章节模型
nonisolated struct Chapter: Codable, Identifiable, ReadableChapter, Sendable {
    var id: Int { index }
    var displayTitle: String { name }
    nonisolated var displaySubtitle: String? {
        let trimmed = updateTime?.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed?.isEmpty == false ? trimmed : nil
    }
    nonisolated var showsLockedIndicator: Bool { isVip && isPay != true }
    var name: String
    var url: String
    var resourceUrl: String?
    var index: Int
    var isRead: Bool = false
    var isPay: Bool?
    var isVip: Bool = false          // 是否VIP章节
    var isVolume: Bool = false       // 是否为卷标题
    var updateTime: String?          // 更新时间
    var wordCount: String?           // 字数
    var variable: String?            // 保存 chapter.putVariable 的数据（JSON 格式）
    var baseUrl: String?             // 目录页/分页基准 URL，避免多页目录相对链接错位
    var imgUrl: String?              // 章节封面/标题图 URL

    /// Cay 用「卷名 + 序号」代替无链接卷的 URL；这种目录项无需请求正文。
    var isVolumeHeader: Bool {
        isVolume && (url.isEmpty || (!name.isEmpty && url.hasPrefix(name)))
    }
    
    enum CodingKeys: String, CodingKey {
        case name
        case title  // API可能返回 title 而不是 name
        case url
        case resourceUrl
        case index
        case isRead
        case isPay
        case isVip
        case isVolume
        case updateTime
        case tag  // cay 后端目录接口返回 BookChapter.tag 承载更新时间/附加信息
        case wordCount
        case variable
        case baseUrl
        case imgUrl
    }
    
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        
        // 章节名称可能是 "name" 或 "title"
        if let name = try? container.decode(String.self, forKey: .name) {
            self.name = name
        } else if let title = try? container.decode(String.self, forKey: .title) {
            self.name = title
        } else {
            self.name = "未知章节"
        }
        
        url = try container.decode(String.self, forKey: .url)
                resourceUrl = try container.decodeIfPresent(String.self, forKey: .resourceUrl)
        index = try container.decode(Int.self, forKey: .index)
        isRead = try container.decodeIfPresent(Bool.self, forKey: .isRead) ?? false
        isPay = try container.decodeIfPresent(Bool.self, forKey: .isPay)
        isVip = try container.decodeIfPresent(Bool.self, forKey: .isVip) ?? false
        isVolume = try container.decodeIfPresent(Bool.self, forKey: .isVolume) ?? false
        updateTime = try container.decodeIfPresent(String.self, forKey: .updateTime)
            ?? (try container.decodeIfPresent(String.self, forKey: .tag))
        wordCount = try container.decodeIfPresent(String.self, forKey: .wordCount)
        variable = try container.decodeIfPresent(String.self, forKey: .variable)
        baseUrl = try container.decodeIfPresent(String.self, forKey: .baseUrl)
        imgUrl = try container.decodeIfPresent(String.self, forKey: .imgUrl)
    }
    
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(name, forKey: .name)
        try container.encode(url, forKey: .url)
        try container.encodeIfPresent(resourceUrl, forKey: .resourceUrl)
        try container.encode(index, forKey: .index)
        try container.encode(isRead, forKey: .isRead)
        try container.encodeIfPresent(isPay, forKey: .isPay)
        try container.encode(isVip, forKey: .isVip)
        try container.encode(isVolume, forKey: .isVolume)
        try container.encodeIfPresent(updateTime, forKey: .updateTime)
        try container.encodeIfPresent(wordCount, forKey: .wordCount)
        try container.encodeIfPresent(variable, forKey: .variable)
        try container.encodeIfPresent(baseUrl, forKey: .baseUrl)
        try container.encodeIfPresent(imgUrl, forKey: .imgUrl)
    }
    
    /// 手动初始化方法
    init(name: String, url: String, index: Int, isRead: Bool = false, isPay: Bool? = nil, 
         resourceUrl: String? = nil, isVip: Bool = false, isVolume: Bool = false, updateTime: String? = nil, wordCount: String? = nil,
         variable: String? = nil, baseUrl: String? = nil, imgUrl: String? = nil) {
        self.name = name
        self.url = url
        self.resourceUrl = resourceUrl
        self.index = index
        self.isRead = isRead
        self.isPay = isPay
        self.isVip = isVip
        self.isVolume = isVolume
        self.updateTime = updateTime
        self.wordCount = wordCount
        self.variable = variable
        self.baseUrl = baseUrl
        self.imgUrl = imgUrl
    }

    var variableMap: [String: String] {
        guard let variable,
              let data = variable.data(using: .utf8),
              let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        var out: [String: String] = [:]
        for (k, v) in raw {
            if let s = v as? String { out[k] = s }
            else if !(v is NSNull) { out[k] = String(describing: v) }
        }
        return out
    }
}

nonisolated struct ChapterContent: Codable, Sendable {
    let content: String
    let nextUrl: String?
    let isPay: Bool?
    let comments: [ParagraphComment]?
    /// 阅读器实际访问正文时命中的 URL，可用于“在浏览器中打开”回到正文页。
    let readerAccessURL: String?
    /// 通过 contentRule.title 提取的章节标题（cay 兼容）
    let chapterTitle: String?
    /// Java 侧在正文抓取过程中通过 `chapter.putVariable(...)` 写入的最新章节变量 JSON
    let chapterVariable: String?
    /// Java 侧更新后的章节资源 URL（如有）
    var resourceUrl: String?
    /// Java 侧在正文抓取过程中通过 `book.putVariable(...)` 写入的最新书籍变量 JSON
    let bookVariable: String?
    /// Java 侧在正文抓取过程中更新的章节图片 URL（如有）
    let imgUrl: String?
    /// Java 侧已提取的漫画图片 URL 列表（如有）
    let mangaUrls: [String]?
    
    enum CodingKeys: String, CodingKey {
        case content
        case text  // API 可能返回 text 而不是 content
        case body  // 或者 body
        case nextUrl
        case isPay
        case readerAccessURL
        case chapterVariable
        case resourceUrl
        case bookVariable
        case imgUrl
        case mangaUrls
    }
    
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        
        // 内容可能是 "content"、"text" 或 "body"
        if let content = try? container.decode(String.self, forKey: .content) {
            self.content = content
        } else if let text = try? container.decode(String.self, forKey: .text) {
            self.content = text
        } else if let body = try? container.decode(String.self, forKey: .body) {
            self.content = body
        } else {
            self.content = "加载失败"
        }
        
        nextUrl = try container.decodeIfPresent(String.self, forKey: .nextUrl)
        isPay = try container.decodeIfPresent(Bool.self, forKey: .isPay)
        comments = nil
        readerAccessURL = try container.decodeIfPresent(String.self, forKey: .readerAccessURL)
        chapterTitle = nil
        chapterVariable = try container.decodeIfPresent(String.self, forKey: .chapterVariable)
        resourceUrl = try container.decodeIfPresent(String.self, forKey: .resourceUrl)
        bookVariable = try container.decodeIfPresent(String.self, forKey: .bookVariable)
        imgUrl = try container.decodeIfPresent(String.self, forKey: .imgUrl)
        mangaUrls = try container.decodeIfPresent([String].self, forKey: .mangaUrls)
    }
    
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(content, forKey: .content)
        try container.encodeIfPresent(nextUrl, forKey: .nextUrl)
        try container.encodeIfPresent(isPay, forKey: .isPay)
        try container.encodeIfPresent(readerAccessURL, forKey: .readerAccessURL)
        try container.encodeIfPresent(chapterVariable, forKey: .chapterVariable)
        try container.encodeIfPresent(resourceUrl, forKey: .resourceUrl)
        try container.encodeIfPresent(bookVariable, forKey: .bookVariable)
        try container.encodeIfPresent(imgUrl, forKey: .imgUrl)
        try container.encodeIfPresent(mangaUrls, forKey: .mangaUrls)
    }
    
    /// 手动初始化方法
    init(
        content: String,
        nextUrl: String? = nil,
        isPay: Bool? = nil,
        comments: [ParagraphComment]? = nil,
        readerAccessURL: String? = nil,
        chapterTitle: String? = nil,
        chapterVariable: String? = nil,
        resourceUrl: String? = nil,
        bookVariable: String? = nil,
        imgUrl: String? = nil,
        mangaUrls: [String]? = nil
    ) {
        self.content = content
        self.nextUrl = nextUrl
        self.isPay = isPay
        self.comments = comments
        self.readerAccessURL = readerAccessURL
        self.chapterTitle = chapterTitle
        self.chapterVariable = chapterVariable
        self.resourceUrl = resourceUrl
        self.bookVariable = bookVariable
        self.imgUrl = imgUrl
        self.mangaUrls = mangaUrls
    }
}

/// Canonical upstream `io.cay.app.data.entities.BookChapter` JSON wire representation.
nonisolated struct CayChapterWire: Codable, Sendable {
    var url: String
    var title: String
    var isVolume: Bool?
    var baseUrl: String?
    var bookUrl: String?
    var index: Int
    var isVip: Bool?
    var isPay: Bool?
    var resourceUrl: String?
    var tag: String?
    var wordCount: String?
    var variable: String?
    var imgUrl: String?

    func toChapter(preservingIsRead: Bool = false) -> Chapter {
        Chapter(
            name: title,
            url: url,
            index: index,
            isRead: preservingIsRead,
            isPay: isPay,
            resourceUrl: resourceUrl,
            isVip: isVip ?? false,
            isVolume: isVolume ?? false,
            updateTime: tag,
            wordCount: wordCount,
            variable: variable,
            baseUrl: baseUrl,
            imgUrl: imgUrl
        )
    }
}

extension Chapter {
    nonisolated func toCayWire(bookUrl: String, fallbackBaseUrl: String? = nil) -> CayChapterWire {
        CayChapterWire(
            url: url,
            title: name,
            isVolume: isVolume,
            baseUrl: baseUrl ?? fallbackBaseUrl ?? bookUrl,
            bookUrl: bookUrl,
            index: index,
            isVip: isVip,
            isPay: isPay,
            resourceUrl: resourceUrl,
            tag: updateTime,
            wordCount: wordCount,
            variable: variable,
            imgUrl: imgUrl
        )
    }

    nonisolated func toCayWire(book: Book) -> CayChapterWire {
        toCayWire(bookUrl: book.bookUrl, fallbackBaseUrl: book.tocUrl ?? book.bookUrl)
    }
}
