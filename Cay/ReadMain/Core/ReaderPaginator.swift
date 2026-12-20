import UIKit

/// 阅读器分页辅助工具（分页本身由 WebPageCurlPaginator 在 WebView 中完成）
enum ReaderPaginator {

    /// 字号变化后按正文位置定位；没有正文坐标的页面沿用章内页码。
    nonisolated static func pageIndex(preserving page: PageData, in pages: [PageData]) -> Int? {
        if let offset = page.contentRangeInChapter?.location {
            return pages.firstIndex {
                $0.chapterIndex == page.chapterIndex
                    && $0.contentRangeInChapter.map { NSLocationInRange(offset, $0) } == true
            }
        }
        return pages.firstIndex {
            $0.chapterIndex == page.chapterIndex && $0.pageIndex == page.pageIndex
        }
    }

    nonisolated static func displayText(_ text: String, prefersSimplifiedChinese: Bool) -> String {
        guard prefersSimplifiedChinese, !text.isEmpty else { return text }
        let mutableString = NSMutableString(string: text) as CFMutableString
        CFStringTransform(mutableString, nil, "Simplified-Traditional" as CFString, true)
        return mutableString as String
    }

    nonisolated static func mapCommentsToPages(
        _ pages: [PageData],
        comments: [ParagraphComment],
        chapterIndex: Int
    ) -> [PageData] {
        guard !comments.isEmpty else { return pages }

        Logger.debug("[PARA-CMT-MAP] chapter=\(chapterIndex) totalComments=\(comments.count) totalPages=\(pages.count)")

        let marker: Character = "\u{200B}"
        var commentCursor = 0
        var mappedPages = pages

        for index in mappedPages.indices {
            let markerCount = mappedPages[index].content.reduce(into: 0) { count, character in
                if character == marker { count += 1 }
            }
            let upper = min(commentCursor + max(0, markerCount), comments.count)
            let pageComments = commentCursor < upper ? Array(comments[commentCursor..<upper]) : []
            if markerCount != pageComments.count {
                Logger.warning("[PARA-CMT-MISMATCH] chapter=\(chapterIndex) page=\(mappedPages[index].pageIndex) markers=\(markerCount) mapped=\(pageComments.count) cursor=\(commentCursor)")
            }
            commentCursor = upper
            mappedPages[index].comments = pageComments
        }

        if commentCursor != comments.count {
            Logger.warning("[PARA-CMT-UNUSED] chapter=\(chapterIndex) consumed=\(commentCursor) total=\(comments.count)")
        }

        return mappedPages
    }

    static func buildChapterPageMeta(from pages: [PageData]) -> [Int: (start: Int, end: Int, count: Int)] {
        var meta: [Int: (start: Int, end: Int, count: Int)] = [:]
        meta.reserveCapacity(32)

        for (index, page) in pages.enumerated() {
            let chapterIndex = page.chapterIndex
            if var existing = meta[chapterIndex] {
                existing.end = index
                existing.count += 1
                meta[chapterIndex] = existing
            } else {
                meta[chapterIndex] = (start: index, end: index, count: 1)
            }
        }

        return meta
    }
    
}
