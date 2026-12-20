import Foundation

// MARK: - 漫画阅读模式

enum MangaReadingMode: String, CaseIterable, Codable {
    case paged = "翻页"
    case webtoon = "条漫"
}

// MARK: - 漫画单页数据

struct MangaPage: Identifiable, Equatable, Sendable {
    let id: String
    let chapterIndex: Int
    let pageIndex: Int
    let imageURL: String
    /// 图片请求与二次解码所需的书源上下文。
    var imageRequestContext: MangaImageRequestContext?
    let chapterTitle: String

    init(
        chapterIndex: Int,
        pageIndex: Int,
        imageURL: String,
        imageRequestContext: MangaImageRequestContext? = nil,
        chapterTitle: String = ""
    ) {
        self.id = "\(chapterIndex)-\(pageIndex)"
        self.chapterIndex = chapterIndex
        self.pageIndex = pageIndex
        self.imageURL = imageURL
        self.imageRequestContext = imageRequestContext
        self.chapterTitle = chapterTitle
    }

    static func == (lhs: MangaPage, rhs: MangaPage) -> Bool {
        lhs.id == rhs.id && lhs.imageURL == rhs.imageURL
    }
}

/// 与一张漫画图片关联的书源上下文。
///
/// 请求层使用它构建与普通书源请求一致的 `AnalyzeUrl`（含章节上下文与章节绝对 `baseUrl`），
/// 二次解码层则按需在 JVM 内执行 `ruleContent.imageDecode`。
nonisolated struct MangaImageRequestContext: Sendable {
    let source: BookSource
    let book: Book
    let chapter: Chapter?

    init?(source: BookSource?, book: Book, chapter: Chapter? = nil) {
        guard let source else { return nil }
        self.source = source
        self.book = book
        self.chapter = chapter
    }

    var chapterBaseUrl: String {
        let baseCandidate: String = {
            if let chBase = chapter?.baseUrl, !chBase.isEmpty { return chBase }
            if let toc = book.tocUrl, !toc.isEmpty { return toc }
            if !book.bookUrl.isEmpty { return book.bookUrl }
            return source.id
        }()
        if let chUrl = chapter?.url.trimmingCharacters(in: .whitespacesAndNewlines), !chUrl.isEmpty {
            let lower = chUrl.lowercased()
            if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
                return chUrl
            }
            if let base = URL(string: baseCandidate),
               let resolved = URL(string: chUrl, relativeTo: base)?.absoluteURL.absoluteString {
                return resolved
            }
            return chUrl
        }
        return baseCandidate
    }

    var imageDecodeRule: String? {
        let rule = source.content?.imageDecode?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return rule.isEmpty ? nil : rule
    }
}
