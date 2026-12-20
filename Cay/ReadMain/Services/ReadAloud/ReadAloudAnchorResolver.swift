import Foundation

nonisolated enum ReadAloudAnchorResolver {
    static func resolve(_ anchor: ReadAloudAnchor, in pages: [PageData]) -> ReadAloudAnchor? {
        if anchor.isChapterTitle, anchor.rangeInChapter != nil {
            guard let page = pages.first(where: {
                $0.chapterIndex == anchor.location.chapterIndex && $0.isFirstPageOfChapter
            }) else { return nil }
            return relocated(anchor, to: page, rangeInPage: anchor.rangeInPage)
        }

        guard let rangeInChapter = anchor.rangeInChapter else {
            guard let page = pages.first(where: {
                $0.chapterIndex == anchor.location.chapterIndex
                    && $0.pageIndex == anchor.location.pageIndex
            }) else { return nil }
            return relocated(anchor, to: page, rangeInPage: anchor.rangeInPage)
        }

        for page in pages where page.chapterIndex == anchor.location.chapterIndex {
            guard let rangeInPage = page.rangeInPage(for: rangeInChapter) else { continue }
            return relocated(anchor, to: page, rangeInPage: rangeInPage)
        }
        return nil
    }

    private static func relocated(
        _ anchor: ReadAloudAnchor,
        to page: PageData,
        rangeInPage: NSRange
    ) -> ReadAloudAnchor {
        ReadAloudAnchor(
            location: ReadAloudLocation(
                chapterIndex: page.chapterIndex,
                pageIndex: page.pageIndex
            ),
            rangeInPage: rangeInPage,
            rangeInChapter: anchor.rangeInChapter,
            startUTF16Offset: anchor.startUTF16Offset,
            isChapterTitle: anchor.isChapterTitle
        )
    }
}
