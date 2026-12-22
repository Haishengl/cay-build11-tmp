import Foundation

// MARK: - 搜索、详情、目录、正文、发现（Cay 引擎执行，Cay Source v1 协议）
//
// 本文件是书源数据的主执行链路：全部走 Core/CayEngine 的 `SourceRunner`
// （QuickJS + cay.* 宿主 + @css/@json/@regex/@js 规则），不再经过
// CayWebBookClient / JVM 引擎。会话型辅助流程（换源聚合、书源校验、
// 调试器、登录 UI）仍走旧通道，后续逐个迁移。

extension SourceService {

    /// Cay 引擎统一执行入口：超时 + 取消映射 + 错误上报。
    private func runCay<T: Sendable>(
        context: String,
        _ operation: @escaping @Sendable () async throws -> T
    ) async -> T? {
        do {
            let timeout = ReadingSettings.shared.parsingTimeout
            return try await withTimeout(seconds: timeout, operation: operation)
        } catch is CancellationError {
            return nil
        } catch let urlError as URLError where urlError.code == .cancelled {
            return nil
        } catch {
            reportError(error, context: context)
            return nil
        }
    }

    // MARK: - 搜索

    func searchBook(sourceUrl: String, keyword: String, page: Int = 1) async -> [Book]? {
        guard let source = getSource(byUrl: sourceUrl) else {
            reportError(.sourceNotFound(url: sourceUrl))
            return nil
        }
        return await searchBook(source: source, keyword: keyword, page: page)
    }

    func searchBook(source: BookSource, keyword: String, page: Int = 1, maxResults: Int? = nil) async -> [Book]? {
        guard source.isEnabled else { return nil }
        return await runCay(context: "搜索解析失败(\(source.name))") {
            let runner = CaySourceBridge.makeRunner(source)
            var books = try await runner.search(key: keyword, page: page)
            if let max = maxResults, books.count > max {
                books = Array(books.prefix(max))
            }
            return books.map { CaySourceBridge.cayBookModel(from: $0, source: source) }
        }
    }

    // MARK: - 书籍详情 / 目录 / 正文

    func getBookInfo(source: BookSource, book: Book, canReName: Bool = true) async -> Book? {
        guard source.isEnabled else { return nil }
        return await runCay(context: "详情解析失败(\(source.name))") {
            let runner = CaySourceBridge.makeRunner(source)
            let cayBook = CaySourceBridge.cayBook(from: book, source: source)
            let updated = try await runner.detail(book: cayBook)
            // 协议约定：detail 返回非空字段补充已有 Book，保留原 book.id / bookUrl 主键。
            var result = book
            if !updated.name.isEmpty, canReName || book.bookname.isEmpty { result.bookname = updated.name }
            if let v = updated.author, !v.isEmpty { result.author = v }
            if let v = updated.cover, !v.isEmpty { result.coverUrl = v }
            if let v = updated.intro, !v.isEmpty { result.intro = v }
            if let v = updated.kind, !v.isEmpty { result.kind = v }
            if let v = updated.wordCount, !v.isEmpty { result.wordCount = v }
            if let v = updated.lastChapter, !v.isEmpty { result.lastChapter = v }
            // 协议：detail 的 tocUrl 字段 → book.vars.tocUrl；Cay 模型里是独立 tocUrl 字段。
            if case .string(let tocUrl)? = updated.vars["tocUrl"], !tocUrl.isEmpty {
                result.tocUrl = tocUrl
            }
            // 其余自定义字段写入 book.variable JSON
            let extraVars = updated.vars.filter { $0.key != "tocUrl" }
            if !extraVars.isEmpty {
                var dict: [String: Any] = [:]
                if let existing = result.variable,
                   let data = existing.data(using: .utf8),
                   let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    dict = obj
                }
                for (k, v) in extraVars {
                    dict[k] = v.any
                }
                if let data = try? JSONSerialization.data(withJSONObject: dict) {
                    result.variable = String(data: data, encoding: .utf8)
                }
            }
            return result
        }
    }

    func getChapterListWithBook(
        source: BookSource,
        book: Book,
        needRefresh: Bool = false,
        isFromBookInfo: Bool = false
    ) async -> (chapters: [Chapter], updatedBook: Book)? {
        guard source.isEnabled else { return nil }
        return await runCay(context: "getChapterList 解析失败(\(source.name))") {
            let runner = CaySourceBridge.makeRunner(source)
            let cayBook = CaySourceBridge.cayBook(from: book, source: source)
            let chapters = try await runner.toc(book: cayBook)
            let list = chapters.enumerated().map { idx, ch in
                CaySourceBridge.cayChapterModel(from: ch, index: idx)
            }
            return (list, book)
        }
    }

    func getChapterList(source: BookSource, book: Book, needRefresh: Bool = false) async -> [Chapter]? {
        await getChapterListWithBook(source: source, book: book, needRefresh: needRefresh)?.chapters
    }

    func getChapterContent(
        source: BookSource,
        book: Book,
        chapter: Chapter,
        nextChapterUrl: String? = nil,
        type: Int = 0,
        needRefresh: Bool = false,
        rawImageMode: Bool = false
    ) async -> ChapterContent? {
        if chapter.isVolumeHeader {
            return ChapterContent(content: chapter.updateTime ?? "")
        }
        guard source.isEnabled else { return nil }
        let content: ChapterContent? = await runCay(context: "getChapterContent 失败: \(chapter.name)") {
            let runner = CaySourceBridge.makeRunner(source)
            let cayBook = CaySourceBridge.cayBook(from: book, source: source)
            let cayChapter = CaySourceBridge.cayChapter(from: chapter, source: source)
            let result = try await runner.content(book: cayBook, chapter: cayChapter)
            let html = CaySourceBridge.html(from: result)
            return ChapterContent(content: html, chapterTitle: result.title)
        }
        guard let content else {
            return nil
        }
        let trimmed = content.content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard chapter.isVolume || !trimmed.isEmpty else {
            reportError(.invalidData(description: "章节内容为空"))
            return nil
        }
        return content
    }

    // MARK: - 发现

    func exploreBook(
        source: BookSource,
        exploreUrl: String,
        page: Int = 1
    ) async -> [Book]? {
        guard source.isEnabled else { return nil }
        return await runCay(context: "发现解析失败(\(source.name))") {
            let runner = CaySourceBridge.makeRunner(source)
            // 按 URL 匹配发现入口；匹配不到时回退第一个入口（与旧发现页行为一致）。
            let entry = source.explore?.first { $0.operation.request?.urlString == exploreUrl }
                ?? source.explore?.first
            guard let entry else {
                throw SourceParserError.parsingFailed("书源「\(source.name)」没有发现入口")
            }
            let books = try await runner.explore(entry: entry, page: page)
            return books.map { CaySourceBridge.cayBookModel(from: $0, source: source) }
        }
    }

    // MARK: - 段评

    /// 章节段评总览：热评、本章说、作者说、段落段评数，一次并发拉取。
    struct ChapterCommentsBundle: Sendable {
        var hot: [BookComment] = []
        var chapter: CommentPage = CommentPage()
        var authorNote: AuthorNote?
        var counts: [CommentCount] = []
    }

    func getReviews(source: BookSource, book: Book, chapter: Chapter) async -> [BookReview] {
        guard source.isEnabled else { return [] }
        return await runCay(context: "段评获取失败") {
            let runner = CaySourceBridge.makeRunner(source)
            let cayBook = CaySourceBridge.cayBook(from: book, source: source)
            let cayChapter = CaySourceBridge.cayChapter(from: chapter, source: source)
            let comments = try await runner.commentHot(book: cayBook, chapter: cayChapter)
            return comments.compactMap { c in
                guard let text = c.content, !text.isEmpty else { return nil }
                return BookReview(avatar: c.avatar, content: text, postTime: c.time, quote: nil)
            }
        } ?? []
    }

    func getChapterCommentsBundle(source: BookSource, book: Book, chapter: Chapter) async -> ChapterCommentsBundle {
        guard source.isEnabled else { return ChapterCommentsBundle() }
        return await runCay(context: "章节段评获取失败") {
            let runner = CaySourceBridge.makeRunner(source)
            let cayBook = CaySourceBridge.cayBook(from: book, source: source)
            let cayChapter = CaySourceBridge.cayChapter(from: chapter, source: source)
            async let hot = try? runner.commentHot(book: cayBook, chapter: cayChapter)
            async let chapterPage = try? runner.commentChapterComments(book: cayBook, chapter: cayChapter, page: 1)
            async let note = try? runner.commentAuthorNote(book: cayBook, chapter: cayChapter)
            async let counts = try? runner.commentParagraphCounts(book: cayBook, chapter: cayChapter)
            return ChapterCommentsBundle(
                hot: await hot ?? [],
                chapter: await chapterPage ?? CommentPage(),
                authorNote: await note,
                counts: await counts ?? []
            )
        } ?? ChapterCommentsBundle()
    }

    func getParagraphComments(source: BookSource, book: Book, chapter: Chapter,
                              paragraph: Int, paragraphKey: String? = nil,
                              page: Int = 1, cursor: String = "") async -> CommentPage {
        guard source.isEnabled else { return CommentPage() }
        return await runCay(context: "段落段评获取失败") {
            let runner = CaySourceBridge.makeRunner(source)
            let cayBook = CaySourceBridge.cayBook(from: book, source: source)
            let cayChapter = CaySourceBridge.cayChapter(from: chapter, source: source)
            return try await runner.commentParagraphList(
                book: cayBook, chapter: cayChapter,
                paragraph: paragraph, paragraphKey: paragraphKey,
                page: page, cursor: cursor
            )
        } ?? CommentPage()
    }

    func getChapterCommentsPage(source: BookSource, book: Book, chapter: Chapter,
                                page: Int) async -> CommentPage {
        guard source.isEnabled else { return CommentPage() }
        return await runCay(context: "本章说翻页失败") {
            let runner = CaySourceBridge.makeRunner(source)
            return try await runner.commentChapterComments(
                book: CaySourceBridge.cayBook(from: book, source: source),
                chapter: CaySourceBridge.cayChapter(from: chapter, source: source),
                page: page
            )
        } ?? CommentPage()
    }

    func getCommentReplies(source: BookSource, book: Book, chapter: Chapter,
                           comment: BookComment, page: Int = 1,
                           cursor: String = "") async -> CommentPage {
        guard source.isEnabled else { return CommentPage() }
        return await runCay(context: "段评回复获取失败") {
            let runner = CaySourceBridge.makeRunner(source)
            let cayBook = CaySourceBridge.cayBook(from: book, source: source)
            let cayChapter = CaySourceBridge.cayChapter(from: chapter, source: source)
            return try await runner.commentReplies(
                book: cayBook, chapter: cayChapter, comment: comment,
                page: page, cursor: cursor
            )
        } ?? CommentPage()
    }

    // MARK: - 超时与错误映射

    func withTimeout<T: Sendable>(
        seconds: TimeInterval,
        priority: TaskPriority? = nil,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        let race = TimeoutRace<T>()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                race.setContinuation(continuation)
                let operationTask = Task.detached(priority: priority) {
                    do {
                        race.complete(.success(try await operation()))
                    } catch {
                        race.complete(.failure(error))
                    }
                }
                let timeoutTask = Task.detached {
                    do {
                        var remaining = max(seconds, 0)
                        let step: TimeInterval = 0.5
                        while remaining > 0 {
                            let chunk = min(step, remaining)
                            try await Task.sleep(nanoseconds: UInt64(chunk * 1_000_000_000))
                            if !SourceVerificationCoordinator.shared.isInteractiveVerificationActive {
                                remaining -= chunk
                            }
                        }
                        race.complete(.failure(URLError(.timedOut)))
                    } catch {
                        race.complete(.failure(CancellationError()))
                    }
                }
                race.setTasks(operationTask: operationTask, timeoutTask: timeoutTask)
            }
        } onCancel: {
            race.cancel()
        }
    }

    private func unwrappedParserError(_ error: Error, depth: Int = 0) -> Error {
        guard depth < 6 else { return error }
        if case SourceParserError.networkError(let underlying) = error {
            return unwrappedParserError(underlying, depth: depth + 1)
        }
        if let underlying = (error as NSError).userInfo[NSUnderlyingErrorKey] as? Error {
            return unwrappedParserError(underlying, depth: depth + 1)
        }
        return error
    }

    private func isCancellationError(_ error: Error) -> Bool {
        let root = unwrappedParserError(error)
        if root is CancellationError { return true }
        if let urlError = root as? URLError, urlError.code == .cancelled { return true }
        return false
    }

    func classifyNetworkError(_ error: Error) -> AppError {
        let root = unwrappedParserError(error)
        if root is CancellationError { return .requestCancelled }
        if let urlError = root as? URLError {
            switch urlError.code {
            case .notConnectedToInternet: return .networkUnavailable
            case .timedOut: return .requestTimeout
            case .cancelled: return .requestCancelled
            case .secureConnectionFailed, .serverCertificateHasBadDate,
                 .serverCertificateUntrusted, .serverCertificateHasUnknownRoot,
                 .serverCertificateNotYetValid:
                return .sslError(underlying: urlError)
            default: return .networkError(underlying: urlError)
            }
        }
        return .networkError(underlying: root)
    }

    func mapNetworkError(_ error: Error) -> String {
        classifyNetworkError(error).errorDescription ?? error.localizedDescription
    }
}

nonisolated private struct TimeoutRaceState<T: Sendable> {
    var isCompleted = false
    var continuation: CheckedContinuation<T, Error>?
    var operationTask: Task<Void, Never>?
    var timeoutTask: Task<Void, Never>?
}

nonisolated private final class TimeoutRace<T: Sendable>: @unchecked Sendable {
    private let state = UncheckedLockedState(TimeoutRaceState<T>())

    func setContinuation(_ continuation: CheckedContinuation<T, Error>) {
        var shouldResume = false
        state.withValue { state in
            if state.isCompleted { shouldResume = true } else { state.continuation = continuation }
        }
        if shouldResume { continuation.resume(throwing: CancellationError()) }
    }

    func setTasks(operationTask: Task<Void, Never>, timeoutTask: Task<Void, Never>) {
        var shouldCancel = false
        state.withValue { state in
            if state.isCompleted { shouldCancel = true }
            else {
                state.operationTask = operationTask
                state.timeoutTask = timeoutTask
            }
        }
        if shouldCancel {
            operationTask.cancel()
            timeoutTask.cancel()
        }
    }

    func complete(_ result: Result<T, Error>) {
        let (continuation, operationTask, timeoutTask): (CheckedContinuation<T, Error>?, Task<Void, Never>?, Task<Void, Never>?) = state.withValue { state in
            guard !state.isCompleted else { return (nil, nil, nil) }
            state.isCompleted = true
            let c = state.continuation; let o = state.operationTask; let t = state.timeoutTask
            state.continuation = nil; state.operationTask = nil; state.timeoutTask = nil
            return (c, o, t)
        }
        operationTask?.cancel()
        timeoutTask?.cancel()
        switch result {
        case .success(let value): continuation?.resume(returning: value)
        case .failure(let error): continuation?.resume(throwing: error)
        }
    }

    func cancel() { complete(.failure(CancellationError())) }
}
