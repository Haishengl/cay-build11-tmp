import Foundation

// MARK: - 搜索结果书籍模型（聚合同名书籍的多个配置，对齐 Cay SearchBook）
struct SearchResultBook: Identifiable, Equatable, Hashable, Sendable {
    var id: String {
        if sources.count == 1, let source = sources.first {
            return "\(bookname)_\(author ?? "")#\(source.originKey)"
        }
        return "\(bookname)_\(author ?? "")"
    }

    let bookname: String
    let author: String?
    /// 预计算的小写值（避免排序时重复调用 lowercased()）
    let booknameLower: String
    let authorLower: String
    let coverUrl: String?
    let lastChapter: String?
    var kind: String?
    var wordCount: String?
    var intro: String?
    var sources: [Book]
    /// 首次进入搜索结果的顺序序号（用于稳定排序和 otherData 保序）
    var insertionOrder: Int

    // 显示属性（从所有来源中选取最佳值）
    var displayCoverUrl: String?
    var displayAuthor: String?
    var displayLastChapter: String?
    var displayKind: String?
    var displayWordCount: String?
    var displayIntro: String?

    /// 去重后的独立书源数量（对齐 Cay `SearchBook.origins.size`）
    var sourceCount: Int {
        var uniqueOrigins = Set<String>()
        uniqueOrigins.reserveCapacity(sources.count)
        for book in sources {
            let origin = book.bookSourceUrl?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let origin, !origin.isEmpty {
                uniqueOrigins.insert(origin)
            } else {
                uniqueOrigins.insert(book.originKey)
            }
        }
        return uniqueOrigins.count
    }

    nonisolated init(
        bookname: String,
        author: String?,
        booknameLower: String,
        authorLower: String,
        coverUrl: String?,
        lastChapter: String?,
        kind: String? = nil,
        wordCount: String? = nil,
        intro: String? = nil,
        sources: [Book],
        insertionOrder: Int = 0,
        displayCoverUrl: String? = nil,
        displayAuthor: String? = nil,
        displayLastChapter: String? = nil,
        displayKind: String? = nil,
        displayWordCount: String? = nil,
        displayIntro: String? = nil
    ) {
        self.bookname = bookname
        self.author = author
        self.booknameLower = booknameLower
        self.authorLower = authorLower
        self.coverUrl = coverUrl
        self.lastChapter = lastChapter
        self.kind = kind
        self.wordCount = wordCount
        self.intro = intro
        self.sources = sources
        self.insertionOrder = insertionOrder
        self.displayCoverUrl = displayCoverUrl ?? coverUrl
        self.displayAuthor = displayAuthor ?? author
        self.displayLastChapter = displayLastChapter ?? lastChapter
        self.displayKind = displayKind ?? kind
        self.displayWordCount = displayWordCount ?? wordCount
        self.displayIntro = displayIntro ?? intro
    }

    nonisolated func hash(into hasher: inout Hasher) {
        hasher.combine(bookname)
        hasher.combine(author)
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.bookname == rhs.bookname &&
        lhs.author == rhs.author &&
        lhs.sources.count == rhs.sources.count &&
        lhs.sources.map(\.originKey) == rhs.sources.map(\.originKey) &&
        lhs.displayCoverUrl == rhs.displayCoverUrl &&
        lhs.displayAuthor == rhs.displayAuthor &&
        lhs.displayLastChapter == rhs.displayLastChapter &&
        lhs.displayKind == rhs.displayKind &&
        lhs.displayWordCount == rhs.displayWordCount &&
        lhs.displayIntro == rhs.displayIntro
    }

    nonisolated mutating func refreshDisplayProperties() {
        displayCoverUrl = sources.first(where: { $0.coverUrl != nil && !($0.coverUrl?.isEmpty ?? true) })?.coverUrl ?? coverUrl
        displayAuthor = sources.first(where: { $0.author != nil && !($0.author?.isEmpty ?? true) })?.author ?? author
        displayLastChapter = sources.first(where: { $0.lastChapter != nil && !($0.lastChapter?.isEmpty ?? true) })?.lastChapter ?? lastChapter
        displayKind = sources.first(where: { $0.kind != nil && !($0.kind?.isEmpty ?? true) })?.kind ?? kind
        displayWordCount = sources.first(where: { $0.wordCount != nil && !($0.wordCount?.isEmpty ?? true) })?.wordCount ?? wordCount
        displayIntro = sources.first(where: { $0.intro != nil && !($0.intro?.isEmpty ?? true) })?.intro ?? intro
    }

    nonisolated var displayCoverBook: Book? {
        if let displayCoverUrl,
           let matched = sources.first(where: {
               $0.effectiveCoverUrl == displayCoverUrl || $0.coverUrl == displayCoverUrl || $0.customCoverUrl == displayCoverUrl
           }) {
            return matched
        }
        return sources.first
    }
}
