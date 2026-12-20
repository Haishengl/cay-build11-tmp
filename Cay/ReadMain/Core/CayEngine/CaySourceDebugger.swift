import Foundation

nonisolated struct CaySourceDebugEvent: Sendable {
    let state: Int
    let elapsedMs: Int64
    let showTime: Bool
    let msg: String
}

nonisolated struct CaySourceDebugSummary: Sendable {
    let ok: Bool
    let elapsedMs: Int64
}

nonisolated struct CayExploreKind: Sendable {
    let title: String?
    let url: String?
    let viewName: String?
    let isActionUrl: Bool?
    let type: String?
    let chars: [String]?
    let defaultValue: String?
    let action: String?
}

nonisolated enum CaySourceDebugger {

    static func debug(
        source: BookSource,
        key: String,
        onEvent: @escaping @Sendable (CaySourceDebugEvent) -> Void
    ) async -> CaySourceDebugSummary {
        let start = Date()
        var ok = true
        defer { CayDebugCapture.shared.beginCapture() }

        emit(onEvent, state: 1, start: start, msg: "开始调试书源「\(source.name)」")
        emitLogs(onEvent, start: start)

        let runner = CaySourceBridge.makeRunner(source)
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)

        do {
            if trimmed.hasPrefix("++") {
                let url = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespacesAndNewlines)
                var book = CayBook(id: url, name: "", sourceId: source.id)
                book.url = url
                emit(onEvent, state: 0, start: start, msg: "▶ 正在解析目录…")
                let chapters = try await runner.toc(book: book)
                finishStage(30, chapters.map { "\($0.title) → \($0.id)" }.joined(separator: "\n"), start: start, onEvent: onEvent)
            } else if trimmed.hasPrefix("--") {
                let url = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespacesAndNewlines)
                var book = CayBook(id: url, name: "", sourceId: source.id)
                book.url = url
                let chapter = CayChapter(id: url, title: "")
                emit(onEvent, state: 0, start: start, msg: "▶ 正在解析正文…")
                let content = try await runner.content(book: book, chapter: chapter)
                finishStage(40, content.paragraphs.compactMap { $0.text }.joined(separator: "\n"), start: start, onEvent: onEvent)
            } else if trimmed.contains("::") {
                let parts = trimmed.split(separator: "::", maxSplits: 1, omittingEmptySubsequences: false)
                let title = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
                let exploreURL = parts.count > 1 ? String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines) : ""
                if let entry = source.explore?.first(where: { $0.operation.request?.urlString == exploreURL }) ?? source.explore?.first {
                    emit(onEvent, state: 0, start: start, msg: "▶ 正在解析发现分类「\(title)」…")
                    let books = try await runner.explore(entry: entry, page: 1)
                    finishStage(10, books.map { "\($0.name) → \($0.url ?? "")" }.joined(separator: "\n"), start: start, onEvent: onEvent)
                } else {
                    emit(onEvent, state: 0, start: start, msg: "未配置发现规则（\(title)）")
                }
            } else {
                emit(onEvent, state: 0, start: start, msg: "▶ 正在搜索「\(trimmed)」…")
                let books = try await runner.search(key: trimmed, page: 1)
                finishStage(10, books.map { "\($0.name) → \($0.url ?? "")" }.joined(separator: "\n"), start: start, onEvent: onEvent)

                if let first = books.first {
                    emit(onEvent, state: 0, start: start, msg: "▶ 正在解析详情「\(first.name)」…")
                    let detailed = try await runner.detail(book: first)
                    finishStage(20, detailed.intro ?? detailed.name, start: start, onEvent: onEvent)

                    emit(onEvent, state: 0, start: start, msg: "▶ 正在解析目录…")
                    let chapters = try await runner.toc(book: detailed)
                    finishStage(30, chapters.map { "\($0.title) → \($0.id)" }.joined(separator: "\n"), start: start, onEvent: onEvent)

                    if let chapter = chapters.first {
                        emit(onEvent, state: 0, start: start, msg: "▶ 正在解析正文「\(chapter.title)」…")
                        let content = try await runner.content(book: detailed, chapter: chapter)
                        finishStage(40, content.paragraphs.compactMap { $0.text }.joined(separator: "\n"), start: start, onEvent: onEvent)
                    }
                }
            }
            emit(onEvent, state: 1000, start: start, msg: "调试完成")
        } catch {
            ok = false
            emit(onEvent, state: -1, start: start, msg: "调试失败：\(error.localizedDescription)")
        }

        return CaySourceDebugSummary(ok: ok, elapsedMs: elapsedMs(start))
    }

    static func exploreKinds(source: BookSource) -> [CayExploreKind] {
        (source.explore ?? []).map { entry in
            CayExploreKind(
                title: entry.title,
                url: entry.operation.request?.urlString,
                viewName: nil,
                isActionUrl: false,
                type: nil,
                chars: nil,
                defaultValue: nil,
                action: nil
            )
        }
    }

    private static func elapsedMs(_ start: Date) -> Int64 {
        Int64(Date().timeIntervalSince(start) * 1000)
    }

    private static func emit(
        _ onEvent: @escaping @Sendable (CaySourceDebugEvent) -> Void,
        state: Int,
        start: Date,
        msg: String
    ) {
        onEvent(CaySourceDebugEvent(state: state, elapsedMs: elapsedMs(start), showTime: true, msg: msg))
    }

    private static func emitLogs(
        _ onEvent: @escaping @Sendable (CaySourceDebugEvent) -> Void,
        start: Date
    ) {
        for log in CayDebugCapture.shared.consumeJSLogs() {
            onEvent(CaySourceDebugEvent(state: 0, elapsedMs: elapsedMs(start), showTime: true, msg: log))
        }
    }

    private static func finishStage(
        _ state: Int,
        _ raw: String,
        start: Date,
        onEvent: @escaping @Sendable (CaySourceDebugEvent) -> Void
    ) {
        let response = CayDebugCapture.shared.consumeRawResponse() ?? ""
        let body = raw.isEmpty ? response : raw
        onEvent(CaySourceDebugEvent(state: state, elapsedMs: elapsedMs(start), showTime: true, msg: body))
        emitLogs(onEvent, start: start)
    }
}

