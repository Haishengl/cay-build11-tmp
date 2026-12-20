import Foundation
import UIKit

nonisolated struct ReaderSpeechHighlight: Equatable {
    private struct WebParagraph: Equatable {
        let documentID: UUID
        let range: NSRange
    }

    static let none = ReaderSpeechHighlight(
        pageIndex: nil,
        range: NSRange(location: NSNotFound, length: 0),
        highlightsChapterTitle: false
    )

    let pageIndex: Int?
    let range: NSRange
    let highlightsChapterTitle: Bool
    private let webParagraph: WebParagraph?

    init(anchor: ReadAloudAnchor?, pages: [PageData]) {
        guard let anchor else {
            self = .none
            return
        }
        let resolved = ReadAloudAnchorResolver.resolve(anchor, in: pages)
        let pageIndex = resolved.flatMap { resolved in
            pages.firstIndex(where: {
                $0.chapterIndex == resolved.location.chapterIndex
                    && $0.pageIndex == resolved.location.pageIndex
            })
        }
        #if DEBUG
        TTSHighlightDiagnostics.logHighlightResolution(
            anchor: anchor,
            resolved: resolved,
            absolutePageIndex: pageIndex,
            pages: pages
        )
        #endif
        guard let resolved, let pageIndex else {
            self = .none
            return
        }
        let page = pages[pageIndex]
        let webParagraph: WebParagraph?
        if !resolved.isChapterTitle, resolved.rangeInPage.location != NSNotFound,
           let document = page.webDocument,
           let paragraph = document.paragraph(containing: page.webRawStart + resolved.rangeInPage.location) {
            webParagraph = WebParagraph(documentID: document.id, range: paragraph)
        } else {
            webParagraph = nil
        }
        self.init(
            pageIndex: pageIndex,
            range: resolved.rangeInPage,
            highlightsChapterTitle: resolved.isChapterTitle,
            webParagraph: webParagraph
        )
    }

    private init(pageIndex: Int?, range: NSRange, highlightsChapterTitle: Bool, webParagraph: WebParagraph? = nil) {
        self.pageIndex = pageIndex
        self.range = range
        self.highlightsChapterTitle = highlightsChapterTitle
        self.webParagraph = webParagraph
    }

    func applies(to pageIndex: Int) -> Bool {
        self.pageIndex == pageIndex
    }

    func webParagraphRange(in page: PageData) -> NSRange? {
        guard let webParagraph, page.webDocument?.id == webParagraph.documentID else { return nil }
        let pageRange = NSRange(location: page.webRawStart, length: page.content.utf16.count)
        guard NSIntersectionRange(pageRange, webParagraph.range).length > 0 else { return nil }
        return webParagraph.range
    }

}
