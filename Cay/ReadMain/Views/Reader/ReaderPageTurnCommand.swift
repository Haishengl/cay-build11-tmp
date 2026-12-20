nonisolated enum ReaderPageTurnDirection: Equatable, Sendable {
    case previous
    case next
}

nonisolated struct ReaderPageCommit: Equatable, Sendable {
    let index: Int
    let characterCount: Int

    init(index: Int, characterCount: Int) {
        self.index = index
        self.characterCount = characterCount
    }

    init(index: Int, pages: [PageData], isDoublePage: Bool) {
        self.index = index
        guard pages.indices.contains(index) else {
            characterCount = 0
            return
        }
        guard isDoublePage else {
            characterCount = pages[index].charCount
            return
        }

        let spreadStart = index - index % 2
        characterCount = (spreadStart...min(spreadStart + 1, pages.count - 1))
            .reduce(0) { $0 + pages[$1].charCount }
    }

    func shouldApply(currentIndex: Int, pageCount: Int) -> Bool {
        index != currentIndex && (0..<pageCount).contains(index)
    }
}

nonisolated struct ReaderPageTurnCommand: Equatable, Sendable {
    let id: Int
    let direction: ReaderPageTurnDirection
}

nonisolated struct ReaderPageTurnCommandBuffer: Sendable {
    private var pendingCommand: ReaderPageTurnCommand?
    private(set) var lastConsumedCommandID: Int

    init(lastConsumedCommandID: Int = 0) {
        self.lastConsumedCommandID = lastConsumedCommandID
    }

    mutating func submit(_ command: ReaderPageTurnCommand?) {
        guard let command,
              command.id > lastConsumedCommandID,
              command.id > (pendingCommand?.id ?? 0) else {
            return
        }
        pendingCommand = command
    }

    mutating func consumeIfReady(_ isReady: Bool) -> ReaderPageTurnCommand? {
        guard isReady,
              let command = pendingCommand,
              command.id != lastConsumedCommandID else {
            return nil
        }
        pendingCommand = nil
        lastConsumedCommandID = command.id
        return command
    }
}

enum ReaderPageTurnTarget {
    nonisolated static func index(
        currentIndex: Int,
        pageCount: Int,
        direction: ReaderPageTurnDirection
    ) -> Int? {
        guard pageCount > 0, currentIndex >= 0, currentIndex < pageCount else { return nil }
        switch direction {
        case .previous:
            return currentIndex > 0 ? currentIndex - 1 : nil
        case .next:
            return currentIndex < pageCount - 1 ? currentIndex + 1 : nil
        }
    }
}

struct ReaderPageTurnCommandIssuer {
    private var nextID = 0

    mutating func command(
        direction: ReaderPageTurnDirection,
        currentIndex: Int,
        pageCount: Int
    ) -> ReaderPageTurnCommand? {
        guard ReaderPageTurnTarget.index(
            currentIndex: currentIndex,
            pageCount: pageCount,
            direction: direction
        ) != nil else {
            return nil
        }

        nextID &+= 1
        return ReaderPageTurnCommand(id: nextID, direction: direction)
    }
}
