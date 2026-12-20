import Foundation

nonisolated struct PageTurnPageID: Hashable, Equatable, Sendable {
    let chapterIndex: Int
    let pageIndex: Int

    init(chapterIndex: Int, pageIndex: Int) {
        self.chapterIndex = chapterIndex
        self.pageIndex = pageIndex
    }

    init(_ page: PageData) {
        self.init(chapterIndex: page.chapterIndex, pageIndex: page.pageIndex)
    }
}

nonisolated struct PageTurnSequence: Equatable, Sendable {
    nonisolated struct Page: Equatable, Sendable {
        let id: PageTurnPageID
        let isLoadingPlaceholder: Bool
        let isErrorPlaceholder: Bool

        init(
            id: PageTurnPageID,
            isLoadingPlaceholder: Bool = false,
            isErrorPlaceholder: Bool = false
        ) {
            self.id = id
            self.isLoadingPlaceholder = isLoadingPlaceholder
            self.isErrorPlaceholder = isErrorPlaceholder
        }

        init(_ page: PageData) {
            self.init(
                id: PageTurnPageID(page),
                isLoadingPlaceholder: page.isLoadingPlaceholder,
                isErrorPlaceholder: page.isErrorPlaceholder
            )
        }
    }

    let pages: [Page]
    let isDoublePage: Bool

    init(pages: [Page], isDoublePage: Bool) {
        self.pages = pages
        self.isDoublePage = isDoublePage
    }

    init(pages: [PageData], isDoublePage: Bool) {
        self.init(pages: pages.map(Page.init), isDoublePage: isDoublePage)
    }
}

nonisolated struct PageTurnResolver: Sendable {
    let sequence: PageTurnSequence
    private let indices: [PageTurnPageID: Int]

    init(sequence: PageTurnSequence) {
        self.sequence = sequence
        var indices: [PageTurnPageID: Int] = [:]
        indices.reserveCapacity(sequence.pages.count)
        for (index, page) in sequence.pages.enumerated() where indices[page.id] == nil {
            indices[page.id] = index
        }
        self.indices = indices
    }

    func canonicalIndex(_ index: Int) -> Int {
        guard !sequence.pages.isEmpty else { return 0 }
        let safeIndex = min(max(index, 0), sequence.pages.count - 1)
        return sequence.isDoublePage ? safeIndex - safeIndex % 2 : safeIndex
    }

    func index(for id: PageTurnPageID) -> Int? {
        indices[id].map(canonicalIndex)
    }

    func targetIndex(
        from index: Int,
        direction: ReaderPageTurnDirection
    ) -> Int? {
        guard !sequence.pages.isEmpty else { return nil }
        let sourceIndex = canonicalIndex(index)
        let targetIndex: Int

        if sequence.isDoublePage {
            targetIndex = direction == .next ? sourceIndex + 2 : sourceIndex - 2
        } else {
            targetIndex = direction == .next ? sourceIndex + 1 : sourceIndex - 1
        }

        guard sequence.pages.indices.contains(targetIndex) else { return nil }
        guard canTurn(
            from: sourceIndex,
            to: targetIndex,
            direction: direction
        ) else {
            return nil
        }
        return canonicalIndex(targetIndex)
    }

    func direction(
        from sourceID: PageTurnPageID,
        to targetID: PageTurnPageID
    ) -> ReaderPageTurnDirection? {
        guard let sourceIndex = index(for: sourceID),
              let targetIndex = index(for: targetID) else {
            return nil
        }
        if self.targetIndex(from: sourceIndex, direction: .next) == targetIndex {
            return .next
        }
        if self.targetIndex(from: sourceIndex, direction: .previous) == targetIndex {
            return .previous
        }
        return nil
    }

    private func canTurn(
        from sourceIndex: Int,
        to targetIndex: Int,
        direction: ReaderPageTurnDirection
    ) -> Bool {
        guard displayContainsLoadingPlaceholder(at: sourceIndex) else { return true }
        if direction == .next { return false }
        return !displayContainsPlaceholder(at: targetIndex)
    }

    private func displayContainsLoadingPlaceholder(at index: Int) -> Bool {
        visibleIndices(at: index).contains {
            page(at: $0)?.isLoadingPlaceholder == true
        }
    }

    private func displayContainsPlaceholder(at index: Int) -> Bool {
        visibleIndices(at: index).contains {
            guard let page = page(at: $0) else { return false }
            return page.isLoadingPlaceholder || page.isErrorPlaceholder
        }
    }

    private func visibleIndices(at index: Int) -> [Int] {
        let startIndex = canonicalIndex(index)
        guard sequence.isDoublePage,
              sequence.pages.indices.contains(startIndex + 1) else {
            return [startIndex]
        }
        return [startIndex, startIndex + 1]
    }

    private func page(at index: Int) -> PageTurnSequence.Page? {
        guard sequence.pages.indices.contains(index) else { return nil }
        return sequence.pages[index]
    }
}
