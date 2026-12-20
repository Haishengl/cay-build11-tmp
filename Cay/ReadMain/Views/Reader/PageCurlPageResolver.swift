import Foundation

nonisolated struct PageCurlPageKey: Hashable, Sendable, CustomStringConvertible {
    let chapterIndex: Int
    let pageIndex: Int

    var description: String {
        "ch\(chapterIndex)p\(pageIndex)"
    }
}

extension PageCurlPageKey {
    init(_ page: PageData) {
        self.init(chapterIndex: page.chapterIndex, pageIndex: page.pageIndex)
    }
}

struct PageCurlPageResolver {
    let pages: [PageData]
    let isSpreadMode: Bool

    var pageCount: Int { pages.count }

    private let turnResolver: PageTurnResolver

    init(pages: [PageData], isSpreadMode: Bool) {
        self.pages = pages
        self.isSpreadMode = isSpreadMode
        turnResolver = PageTurnResolver(sequence: PageTurnSequence(pages: pages, isDoublePage: isSpreadMode))
    }

    func key(at index: Int) -> PageCurlPageKey? {
        guard let page = pages[safe: turnResolver.canonicalIndex(index)] else { return nil }
        return PageCurlPageKey(page)
    }

    func key(for page: PageData?) -> PageCurlPageKey? {
        guard let page else { return nil }
        if isSpreadMode,
           let index = turnResolver.index(for: PageTurnPageID(page)) {
            return key(at: index)
        }
        return PageCurlPageKey(page)
    }

    func index(for key: PageCurlPageKey?) -> Int? {
        guard let key else { return nil }
        return turnResolver.index(
            for: PageTurnPageID(
                chapterIndex: key.chapterIndex,
                pageIndex: key.pageIndex
            )
        )
    }

    func pages(for key: PageCurlPageKey) -> [(offset: Int, element: PageData)]? {
        guard let index = index(for: key) else { return nil }
        let end = isSpreadMode ? min(index + 2, pages.endIndex) : index + 1
        return (index..<end).map { ($0, pages[$0]) }
    }

    func adjacentKey(from key: PageCurlPageKey, direction: ReaderPageTurnDirection) -> PageCurlPageKey? {
        guard let index = index(for: key),
              let targetIndex = turnResolver.targetIndex(
                from: index,
                direction: direction
              ) else {
            return nil
        }
        return self.key(at: targetIndex)
    }

    func direction(from source: PageCurlPageKey, to target: PageCurlPageKey) -> ReaderPageTurnDirection? {
        turnResolver.direction(
            from: PageTurnPageID(
                chapterIndex: source.chapterIndex,
                pageIndex: source.pageIndex
            ),
            to: PageTurnPageID(
                chapterIndex: target.chapterIndex,
                pageIndex: target.pageIndex
            )
        )
    }
}
