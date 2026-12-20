import Foundation

// MARK: - Cay 书源桥接
//
// 书源模型本身已经是 Cay 格式（`cay:1` / `name` / `baseUrl` / `search` / `detail` /
// `toc` / `explore` / `content` / `mediaType`），与 `.cay` 文件一一对应，
// 因此这里不再做 cay → Cay 的规则翻译，只负责：
//   - 构造 Cay 引擎执行器
//   - Cay 模型 ↔ Cay 模型（Book / Chapter）互转
//
// 命名规范：对外一律 cay 短名（cay.get / cay.md5 / cay.json …）。

nonisolated enum CaySourceBridge {

    // MARK: - 书源 → 引擎

    /// 构造 Cay 引擎执行器。
    static func makeRunner(_ src: BookSource) -> SourceRunner {
        SourceRunner(source: src, logHandler: { msg in
            CayLog.debug("cay", msg)
        })
    }

    // MARK: - Cay Book → Cay Book

    /// Cay `Book` → Cay `CayBook`。
    static func cayBook(from book: Book, source: BookSource) -> CayBook {
        var out = CayBook(id: book.bookUrl.isEmpty ? book.bookId : book.bookUrl,
                          name: book.bookname,
                          sourceId: source.id)
        out.author = book.author
        out.cover = book.coverUrl
        out.intro = book.intro
        out.kind = book.kind
        out.wordCount = book.wordCount
        out.lastChapter = book.lastChapter
        out.url = book.bookUrl
        out.mediaType = source.mediaType
        if let variable = book.variable,
           let data = variable.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            var vars: [String: JSONValue] = [:]
            for (k, v) in obj {
                if let s = v as? String { vars[k] = .string(s) }
                else if let n = v as? Double { vars[k] = .number(n) }
                else if let b = v as? Bool { vars[k] = .bool(b) }
            }
            out.vars = vars
        }
        return out
    }

    /// Cay `Chapter` → Cay `CayChapter`。
    static func cayChapter(from chapter: Chapter, source: BookSource) -> CayChapter {
        var out = CayChapter(id: chapter.url.isEmpty ? chapter.name : chapter.url,
                             title: chapter.name)
        out.isVolume = chapter.isVolume
        out.isVip = chapter.isVip
        out.info = chapter.updateTime
        return out
    }

    // MARK: - Cay 结果 → Cay 模型

    /// Cay `CayBook` → Cay `Book`。
    static func cayBookModel(from book: CayBook, source: BookSource) -> Book {
        Book(
            bookUrl: book.url ?? "",
            bookname: book.name,
            author: book.author,
            coverUrl: book.cover,
            intro: book.intro,
            kind: book.kind,
            wordCount: book.wordCount,
            lastChapter: book.lastChapter,
            bookSourceUrl: source.id,
            bookType: book.mediaType?.bookSourceType
        )
    }

    /// Cay `CayChapter` → Cay `Chapter`。
    static func cayChapterModel(from chapter: CayChapter, index: Int) -> Chapter {
        Chapter(
            name: chapter.title,
            url: chapter.id,
            index: index,
            isVip: chapter.isVip,
            isVolume: chapter.isVolume,
            updateTime: chapter.info
        )
    }

    /// Cay `CayChapterContent` → HTML 字符串（Cay 正文协议）。
    static func html(from content: CayChapterContent) -> String {
        var parts: [String] = []
        for p in content.paragraphs {
            if let text = p.text, !text.isEmpty {
                parts.append(text)
            } else if let image = p.image, !image.isEmpty {
                parts.append("<img src=\"\(image)\" />")
            }
        }
        return parts.joined(separator: "\n")
    }
}
