import Foundation

// MARK: - Cay 原生多源搜索
//
// 替换掉旧 JVM `book.search` action 的三种模式：
// - session.start / session.nextPage：搜索页的多书源流式搜索
// - changeSource：换源（按书名 + 作者在候选源里找同一本书）
// - changeCover：换封面（按书名 + 作者找带封面的书）
//
// 全部用 Cay 纯 Swift 引擎（SourceRunner.search）实现，事件契约与旧实现保持一致。

nonisolated enum CayMultiSearch {

    // MARK: - 结果聚合

    /// 按「书名 + 作者」聚合的搜索条目。
    nonisolated struct Item: Sendable {
        var key: String
        var primary: CayBookWire
        var sources: [CayBookWire]
        var originCount: Int
    }

    /// 多源搜索的实时事件。
    nonisolated struct Event: Sendable {
        var sessionId: String
        var page: Int
        var searchedCount: Int
        var totalCount: Int
        var failedCount: Int
        var hasMore: Bool
        var isFinal: Bool
        var isDelta: Bool?
        var rankedKeys: [String]?
        var upsertedItems: [Item]?
        var items: [Item]?
    }

    nonisolated struct Summary: Sendable {
        var sessionId: String
        var page: Int?
        var totalCount: Int?
        var searchedCount: Int?
        var failedCount: Int?
        var isEmpty: Bool
        var hasMore: Bool
        var expired: Bool?
        var error: String?
    }

    // MARK: - 搜索会话

    /// 搜索会话状态：持有已聚合结果、支持翻页。
    nonisolated final class Session: @unchecked Sendable {
        private let lock = LockedState<[String: Item]>([:])
        private let order = LockedState<[String]>([])
        private let counters = LockedState<(searched: Int, failed: Int)>((0, 0))
        let sessionId: String
        let keyword: String
        let page: Int

        init(sessionId: String, keyword: String, page: Int = 1) {
            self.sessionId = sessionId
            self.keyword = keyword
            self.page = page
        }

        func merge(_ items: [Item]) {
            lock.withValue { storage in
                for item in items {
                    if storage[item.key] == nil {
                        order.withValue { $0.append(item.key) }
                    }
                    storage[item.key] = item
                }
            }
        }

        func snapshot() -> [Item] {
            let all = lock.value
            let keys = order.value
            return keys.compactMap { all[$0] }
        }

        func bumpSearched() { counters.withValue { $0.searched += 1 } }
        func bumpFailed() { counters.withValue { $0.failed += 1 } }
        var counts: (searched: Int, failed: Int) { counters.value }
    }

    // MARK: - 搜索会话控制（暂停 / 恢复 / 停止）

    /// 多源搜索的会话控制开关。
    ///
    /// 暂停语义与原实现一致：正在跑的书源跑完当前请求后不再派发新任务；
    /// 已派发的任务会继续完成。恢复后继续派发剩余书源。
    nonisolated final class Control: @unchecked Sendable {
        private let state = LockedState<(paused: Bool, stopped: Bool)>((paused: false, stopped: false))

        var isPaused: Bool { state.value.paused }
        var isStopped: Bool { state.value.stopped }

        func setPaused(_ paused: Bool) {
            state.withValue { $0.paused = paused }
        }

        func stop() {
            state.withValue { $0.stopped = true }
        }
    }

    // MARK: - 多源搜索

    /// 并发在多个书源上搜索同一关键词，按书名聚合结果并流式回调。
    static func search(
        sessionId: String,
        keyword: String,
        sources: [BookSource],
        page: Int = 1,
        threadCount: Int = 8,
        scope: String = "",
        precision: Bool = false,
        session: Session? = nil,
        control: Control? = nil,
        onEvent: @escaping @Sendable (Event) -> Void
    ) async -> Summary {
        let total = sources.count
        let concurrency = max(1, min(16, threadCount))
        let activeSession = session ?? Session(sessionId: sessionId, keyword: keyword, page: page)

        await withTaskGroup(of: Void.self) { group in
            var iterator = sources.makeIterator()

            func addNext() -> Bool {
                guard let source = iterator.next() else { return false }
                group.addTask {
                    let runner = CaySourceBridge.makeRunner(source)
                    do {
                        let books = try await runner.search(key: keyword, page: page)
                        activeSession.bumpSearched()
                        let items = Self.aggregate(books: books, source: source)
                        guard !items.isEmpty else { return }
                        activeSession.merge(items)
                        onEvent(Event(
                            sessionId: sessionId, page: page,
                            searchedCount: activeSession.counts.searched,
                            totalCount: total,
                            failedCount: activeSession.counts.failed,
                            hasMore: false, isFinal: false,
                            isDelta: true,
                            rankedKeys: nil,
                            upsertedItems: items,
                            items: nil
                        ))
                    } catch {
                        activeSession.bumpFailed()
                    }
                }
                return true
            }

            // 暂停：不再派发新任务，等待已派发任务完成
            func waitWhilePaused() async {
                while let control, control.isPaused, !control.isStopped {
                    try? await Task.sleep(nanoseconds: 120_000_000)
                }
            }

            for _ in 0..<min(concurrency, sources.count) {
                await waitWhilePaused()
                if control?.isStopped == true { break }
                if !addNext() { break }
            }
            while await group.next() != nil {
                await waitWhilePaused()
                if control?.isStopped == true { break }
                if !addNext() { break }
            }
        }

        let all = activeSession.snapshot()
        let counts = activeSession.counts
        onEvent(Event(
            sessionId: sessionId, page: page,
            searchedCount: counts.searched, totalCount: total,
            failedCount: counts.failed, hasMore: false, isFinal: true,
            isDelta: false, rankedKeys: nil, upsertedItems: nil, items: all
        ))

        return Summary(
            sessionId: sessionId, page: page, totalCount: total,
            searchedCount: counts.searched, failedCount: counts.failed,
            isEmpty: all.isEmpty, hasMore: false, expired: nil, error: nil
        )
    }

    // MARK: - 换源

    /// 换源：在候选书源里找与目标书名（+作者）相同的书。
    static func changeSource(
        name: String,
        author: String?,
        sources: [BookSource],
        checkAuthor: Bool = true,
        loadInfo: Bool = false,
        loadToc: Bool = false,
        threadCount: Int = 8,
        timeout: TimeInterval = 20,
        onEvent: @escaping @Sendable (ChangeEvent) -> Void
    ) async -> ChangeSummary {
        let total = sources.count
        let concurrency = max(1, min(16, threadCount))
        let matched = LockedState<[CayBookWire]>([])
        let searched = LockedState<Int>(0)

        let targetName = normalize(name)
        let targetAuthor = normalize(author ?? "")

        await withTaskGroup(of: Void.self) { group in
            var iterator = sources.makeIterator()

            func addNext() -> Bool {
                guard let source = iterator.next() else { return false }
                group.addTask {
                    let runner = CaySourceBridge.makeRunner(source)
                    do {
                        let books = try await runner.search(key: name, page: 1)
                        searched.withValue { $0 += 1 }
                        for book in books {
                            let bookName = normalize(book.name)
                            guard bookName == targetName || bookName.contains(targetName) else { continue }
                            if checkAuthor, !targetAuthor.isEmpty {
                                let bookAuthor = normalize(book.author ?? "")
                                guard bookAuthor.isEmpty || targetAuthor.contains(bookAuthor) || bookAuthor.contains(targetAuthor) else { continue }
                            }
                            var wire = Self.wire(from: book, source: source)
                            if loadInfo {
                                let detailed = (try? await runner.detail(book: book)) ?? book
                                wire = Self.wire(from: detailed, source: source)
                            }
                            matched.withValue { $0.append(wire) }
                        }
                    } catch {
                        // 单源失败不影响整体
                    }
                }
                return true
            }

            for _ in 0..<min(concurrency, sources.count) {
                if !addNext() { break }
            }
            while await group.next() != nil {
                if !addNext() { break }
            }
        }

        let books = matched.value
        let searchedCount = searched.value
        onEvent(ChangeEvent(
            searchedCount: searchedCount, totalCount: total, isFinal: true, books: books
        ))
        return ChangeSummary(
            totalCount: total, searchedCount: searchedCount, matchedCount: books.count
        )
    }

    /// 换封面：在候选书源里找带封面的同名书。
    static func changeCover(
        name: String,
        author: String?,
        sources: [BookSource],
        threadCount: Int = 8,
        timeout: TimeInterval = 20,
        onEvent: @escaping @Sendable (CoverEvent) -> Void
    ) async -> CoverSummary {
        let total = sources.count
        let concurrency = max(1, min(16, threadCount))
        let found = LockedState<[CayBookWire]>([])
        let searched = LockedState<Int>(0)
        let targetName = normalize(name)

        await withTaskGroup(of: Void.self) { group in
            var iterator = sources.makeIterator()

            func addNext() -> Bool {
                guard let source = iterator.next() else { return false }
                group.addTask {
                    let runner = CaySourceBridge.makeRunner(source)
                    do {
                        let books = try await runner.search(key: name, page: 1)
                        searched.withValue { $0 += 1 }
                        for book in books {
                            let bookName = normalize(book.name)
                            guard bookName == targetName || bookName.contains(targetName) else { continue }
                            guard let cover = book.cover, !cover.isEmpty else { continue }
                            found.withValue { $0.append(Self.wire(from: book, source: source)) }
                        }
                    } catch {
                        // 单源失败不影响整体
                    }
                }
                return true
            }

            for _ in 0..<min(concurrency, sources.count) {
                if !addNext() { break }
            }
            while await group.next() != nil {
                if !addNext() { break }
            }
        }

        let books = found.value
        let searchedCount = searched.value
        onEvent(CoverEvent(
            searchedCount: searchedCount, totalCount: total, isFinal: true, books: books
        ))
        return CoverSummary(
            totalCount: total, searchedCount: searchedCount, coverCount: books.count
        )
    }

    // MARK: - 事件类型

    nonisolated struct ChangeEvent: Sendable {
        var searchedCount: Int
        var totalCount: Int
        var isFinal: Bool
        var books: [CayBookWire]
    }

    nonisolated struct ChangeSummary: Sendable {
        var totalCount: Int
        var searchedCount: Int
        var matchedCount: Int
    }

    nonisolated struct CoverEvent: Sendable {
        var searchedCount: Int
        var totalCount: Int
        var isFinal: Bool
        var books: [CayBookWire]
    }

    nonisolated struct CoverSummary: Sendable {
        var totalCount: Int
        var searchedCount: Int
        var coverCount: Int
    }

    // MARK: - 辅助

    /// 把多个源里同一本书聚合成一条。
    private static func aggregate(books: [CayBook], source: BookSource) -> [Item] {
        var buckets: [String: Item] = [:]
        var order: [String] = []
        for book in books {
            let name = book.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let author = (book.author ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let key = "\(name)\u{1F}\(author)"
            let wire = wire(from: book, source: source)
            if var existing = buckets[key] {
                existing.sources.append(wire)
                existing.originCount = existing.sources.count
                buckets[key] = existing
            } else {
                buckets[key] = Item(
                    key: key, primary: wire, sources: [wire], originCount: 1
                )
                order.append(key)
            }
        }
        return order.compactMap { buckets[$0] }
    }

    /// Cay 模型 → CayBookWire。
    private static func wire(from book: CayBook, source: BookSource) -> CayBookWire {
        var fields: [String: CayJsonValue] = [:]
        fields["bookUrl"] = .string(book.url ?? "")
        fields["name"] = .string(book.name)
        fields["author"] = .string(book.author ?? "")
        fields["origin"] = .string(source.id)
        fields["originName"] = .string(source.name)
        if let v = book.cover { fields["coverUrl"] = .string(v) }
        if let v = book.intro { fields["intro"] = .string(v) }
        if let v = book.kind { fields["kind"] = .string(v) }
        if let v = book.wordCount { fields["wordCount"] = .string(v) }
        if let v = book.lastChapter { fields["latestChapterTitle"] = .string(v) }
        if let v = book.status { fields["status"] = .string(v) }
        return CayBookWire(fields: fields)
    }

    /// 归一化书名/作者，用于比较。
    private static func normalize(_ value: String) -> String {
        var out = value
        for token in ["《", "》", "【", "】", "「", "」", "『", "』", "(", ")", "（", "）", "[", "]", "［", "］", "\u{00a0}", " "] {
            out = out.replacingOccurrences(of: token, with: "")
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}
