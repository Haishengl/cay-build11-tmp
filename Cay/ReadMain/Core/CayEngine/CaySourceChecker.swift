import Foundation

// MARK: - Cay 原生批量书源校验
//
// 用 Cay 纯 Swift 引擎（SourceRunner）逐个书源跑 search / explore / detail / toc / content，
// 产出与旧 JVM `source.debug mode=checkBatch` 同构的事件流，保证校验页 UI 消费契约不变。
//
// 判定语义：
// - 搜索：能返回条目即视为通过（空结果不算失败，只提示）
// - 发现：存在可执行 explore 条目且能返回条目
// - 详情 / 目录 / 正文：以第一本书为样本跑通链路
// - 失效分组：把失败环节映射到中文分组名，供「失效分组」筛选使用

nonisolated enum CaySourceChecker {

    /// 单条校验结果条目（与 CaySourceCheckBatchResultItem 同构）。
    nonisolated struct ResultItem: Sendable {
        var sourceUrl: String
        var valid: Bool
        var respondTime: Int64
        var bookSourceGroup: String?
        var bookSourceComment: String?
        var invalidGroups: [String]?
        var finalMessage: String

        var asCheckResult: CaySourceCheckResult {
            CaySourceCheckResult(
                valid: valid,
                respondTime: respondTime,
                bookSourceGroup: bookSourceGroup,
                bookSourceComment: bookSourceComment,
                invalidGroups: invalidGroups ?? [],
                finalMessage: finalMessage
            )
        }
    }

    /// 单个书源的校验结论。
    nonisolated struct Outcome: Sendable {
        var sourceUrl: String
        var valid: Bool
        var respondTime: Int64
        var bookSourceGroup: String?
        var bookSourceComment: String?
        var invalidGroups: [String]
        var finalMessage: String
    }

    /// 校验事件（与 `CaySourceCheckBatchEvent` 同构）。
    nonisolated struct Event: Sendable {
        var kind: String?
        var sessionId: String?
        var sourceUrl: String?
        var elapsedMs: Int64?
        var message: String?
        var completedCount: Int?
        var totalCount: Int?
        var isFinal: Bool?
        var progress: [String: String]?
        var results: [ResultItem]?
        var valid: Bool?
        var respondTime: Int64?
        var bookSourceGroup: String?
        var bookSourceComment: String?
        var invalidGroups: [String]?
        var finalMessage: String?

        var allResults: [(sourceUrl: String, result: CaySourceCheckResult)] {
            if let results, !results.isEmpty {
                return results.map { ($0.sourceUrl, $0.asCheckResult) }
            }
            if let sourceUrl, let single = asCheckResult {
                return [(sourceUrl, single)]
            }
            return []
        }

        var asCheckResult: CaySourceCheckResult? {
            guard kind == "result", let valid, let respondTime, let finalMessage else { return nil }
            return CaySourceCheckResult(
                valid: valid,
                respondTime: respondTime,
                bookSourceGroup: bookSourceGroup,
                bookSourceComment: bookSourceComment,
                invalidGroups: invalidGroups ?? [],
                finalMessage: finalMessage
            )
        }
    }

    nonisolated struct Summary: Sendable {
        var sessionId: String
        var totalCount: Int
        var completedCount: Int
    }

    // MARK: - 分组名（对应校验页「失效分组」筛选）

    nonisolated enum Group {
        static let search = "搜索"
        static let discovery = "发现"
        static let info = "详情"
        static let category = "分类"
        static let content = "正文"
    }

    // MARK: - 单书源校验

    /// 校验单个书源。
    static func check(
        source: BookSource,
        config: CaySourceCheckConfig,
        timeoutSeconds: Int
    ) async -> Outcome {
        let started = DispatchTime.now()
        let deadline = timeoutSeconds > 0
            ? DispatchTime.now() + .seconds(timeoutSeconds)
            : nil

        var invalidGroups: [String] = []
        var notes: [String] = []
        let runner = CaySourceBridge.makeRunner(source)

        // 1. 域名可达性
        if config.checkDomain {
            let domain = source.baseUrl
            if !domain.isEmpty, !(await isDomainReachable(domain)) {
                invalidGroups.append(Group.search)
                notes.append("域名不可达")
            }
        }

        // 2. 搜索
        var sample: CayBook?
        if config.checkSearch {
            do {
                let books = try await runner.search(key: config.keyword, page: 1)
                if books.isEmpty {
                    notes.append("搜索无结果")
                } else {
                    sample = books.first
                }
            } catch {
                invalidGroups.append(Group.search)
                notes.append("搜索失败：\(short(error.localizedDescription))")
            }
        }

        // 3. 发现
        if config.checkDiscovery {
            if let entries = source.explore, !entries.isEmpty {
                do {
                    let books = try await runner.explore(entry: entries[0], page: 1)
                    if books.isEmpty {
                        notes.append("发现无结果")
                    } else if sample == nil {
                        sample = books.first
                    }
                } catch {
                    invalidGroups.append(Group.discovery)
                    notes.append("发现失败：\(short(error.localizedDescription))")
                }
            } else {
                notes.append("未配置发现")
            }
        }

        // 4. 详情 / 目录 / 正文（需要样本书）
        if let book = sample {
            if config.checkInfo {
                do {
                    _ = try await runner.detail(book: book)
                } catch {
                    invalidGroups.append(Group.info)
                    notes.append("详情失败：\(short(error.localizedDescription))")
                }
            }
            if config.checkCategory {
                do {
                    let chapters = try await runner.toc(book: book)
                    if chapters.isEmpty {
                        notes.append("目录为空")
                    } else if config.checkContent {
                        do {
                            _ = try await runner.content(book: book, chapter: chapters[0])
                        } catch {
                            invalidGroups.append(Group.content)
                            notes.append("正文失败：\(short(error.localizedDescription))")
                        }
                    }
                } catch {
                    invalidGroups.append(Group.category)
                    notes.append("目录失败：\(short(error.localizedDescription))")
                }
            }
        } else if config.checkInfo || config.checkCategory {
            notes.append("缺少样本书，跳过详情/目录/正文")
        }

        // 超时判定
        if let deadline, DispatchTime.now() > deadline {
            invalidGroups.append(Group.search)
            notes.append("校验超时")
        }

        let elapsed = Int64(DispatchTime.now().uptimeNanoseconds / 1_000_000)
        let valid = invalidGroups.isEmpty
        var message: String
        if valid {
            message = notes.isEmpty ? "校验通过" : "校验通过（\(notes.joined(separator: "；"))）"
        } else {
            message = notes.isEmpty
                ? "校验失败：\(invalidGroups.joined(separator: "、"))"
                : notes.joined(separator: "；")
        }

        return Outcome(
            sourceUrl: source.id,
            valid: valid,
            respondTime: elapsed,
            bookSourceGroup: source.group,
            bookSourceComment: source.comment,
            invalidGroups: invalidGroups,
            finalMessage: message
        )
    }

    // MARK: - 批量校验

    /// 并发跑全量书源校验，逐个产出事件。
    static func checkBatch(
        sessionId: String,
        sources: [BookSource],
        config: CaySourceCheckConfig,
        threadCount: Int,
        control: CheckControl,
        onEvent: @escaping @Sendable (Event) -> Void
    ) async -> Summary {
        let total = sources.count
        let concurrency = max(1, min(16, threadCount))
        let timeout = max(1, config.timeoutSeconds)

        let completedBox = LockedState<Int>(0)

        await withTaskGroup(of: Void.self) { group in
            var iterator = sources.makeIterator()

            func addNext() -> Bool {
                guard let source = iterator.next() else { return false }
                group.addTask {
                    // 暂停等待
                    while control.isPaused, !control.isStopped {
                        try? await Task.sleep(nanoseconds: 120_000_000)
                    }
                    guard !control.isStopped else { return }

                    onEvent(Event(
                        kind: "progress", sessionId: sessionId, sourceUrl: source.id,
                        elapsedMs: nil, message: "正在校验…", completedCount: nil, totalCount: nil,
                        isFinal: nil, progress: nil, results: nil, valid: nil, respondTime: nil,
                        bookSourceGroup: nil, bookSourceComment: nil, invalidGroups: nil, finalMessage: nil
                    ))

                    let outcome = await CaySourceChecker.check(source: source, config: config, timeoutSeconds: timeout)

                    let done = completedBox.withValue { value -> Int in
                        value += 1
                        return value
                    }

                    onEvent(Event(
                        kind: "result", sessionId: sessionId, sourceUrl: outcome.sourceUrl,
                        elapsedMs: outcome.respondTime, message: outcome.finalMessage,
                        completedCount: done, totalCount: total, isFinal: false,
                        progress: nil, results: nil,
                        valid: outcome.valid, respondTime: outcome.respondTime,
                        bookSourceGroup: outcome.bookSourceGroup,
                        bookSourceComment: outcome.bookSourceComment,
                        invalidGroups: outcome.invalidGroups,
                        finalMessage: outcome.finalMessage
                    ))
                }
                return true
            }

            for _ in 0..<min(concurrency, sources.count) {
                if !addNext() { break }
            }
            while await group.next() != nil {
                if control.isStopped { break }
                if !addNext() { break }
            }
        }

        let completed = completedBox.value
        onEvent(Event(
            kind: "final", sessionId: sessionId, sourceUrl: nil, elapsedMs: nil,
            message: "校验完成", completedCount: completed, totalCount: total, isFinal: true,
            progress: nil, results: nil, valid: nil, respondTime: nil,
            bookSourceGroup: nil, bookSourceComment: nil, invalidGroups: nil, finalMessage: nil
        ))

        return Summary(sessionId: sessionId, totalCount: total, completedCount: completed)
    }

    // MARK: - 校验会话控制（暂停 / 停止）

    /// 批量校验的会话控制开关，由 UI 层在主线程上切换、由校验任务在后台读取。
    nonisolated final class CheckControl: @unchecked Sendable {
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

    // MARK: - 辅助

    private static func isDomainReachable(_ domain: String) async -> Bool {
        var text = domain
        if !text.lowercased().hasPrefix("http") { text = "https://\(text)" }
        guard let url = URL(string: text) else { return false }
        var req = URLRequest(url: url)
        req.httpMethod = "HEAD"
        req.timeoutInterval = 8
        do {
            let (_, resp) = try await URLSession.shared.data(for: req)
            if let http = resp as? HTTPURLResponse {
                return http.statusCode < 500
            }
            return true
        } catch {
            return false
        }
    }

    private static func short(_ message: String) -> String {
        let single = message.replacingOccurrences(of: "\n", with: " ")
        return single.count > 80 ? String(single.prefix(80)) + "…" : single
    }
}
