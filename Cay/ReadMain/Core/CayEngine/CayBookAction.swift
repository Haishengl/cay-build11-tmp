import Foundation

// MARK: - Cay 原生书籍动作
//
// 替换旧 JVM `book.action` action：
// - op=payAction：执行书源 `content.payAction`（付费解锁）
// - op=callback：执行书源 `content.callBackJs`（阅读事件回调）
// - op=evalScript：执行一段书源 JS，返回执行结果
//
// 全部走 Cay 引擎的 JSRuntime（书源 script 的执行环境）。

nonisolated enum CayBookAction {

    /// 付费操作结果。
    nonisolated struct PayActionOutcome: Sendable {
        var ok: Bool
        var paid: Bool
        var url: String?
        var result: String
        var updatedBook: Book?
        var updatedChapter: Chapter?
    }

    /// 书源回调结果。
    nonisolated struct SourceCallbackOutcome: Sendable {
        var intercepted: Bool
        var result: String?
    }

    /// JS 执行结果。
    nonisolated struct JavaScriptOutcome: @unchecked Sendable {
        var stringValue: String?
        var booleanValue: Bool?
        var isNullOrUndefined: Bool
        var exceptionMessage: String?
        var updatedBook: Book?
        var updatedChapter: Chapter?
        var updatedVariableMap: [String: String]
    }

    // MARK: - 付费

    /// 执行付费解锁动作。
    static func payAction(
        source: BookSource,
        book: Book,
        chapter: Chapter,
        payAction: String? = nil
    ) async throws -> PayActionOutcome {
        // 优先用调用方指定的 payAction，否则取书源 content.payAction
        let callerScript = payAction?.trimmingCharacters(in: .whitespacesAndNewlines)
        let script = (callerScript?.isEmpty == false ? callerScript : nil)
            ?? source.content?.payAction?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let script, !script.isEmpty else {
            throw SourceParserError.parsingFailed("书源未定义 payAction")
        }

        let runner = CaySourceBridge.makeRunner(source)
        let outcome = try await runner.runPayAction(
            script: script,
            book: book,
            chapter: chapter
        )

        return PayActionOutcome(
            ok: true,
            paid: outcome.paid,
            url: outcome.url,
            result: outcome.result,
            updatedBook: outcome.updatedBook,
            updatedChapter: outcome.updatedChapter
        )
    }

    // MARK: - 书源回调

    /// 执行书源的阅读事件回调（startRead / endRead 等）。
    static func sourceCallback(
        source: BookSource,
        event: String,
        book: Book? = nil,
        chapter: Chapter? = nil,
        result: String? = nil
    ) async -> SourceCallbackOutcome {
        guard source.eventListener == true,
              let js = source.content?.callBackJs?.trimmingCharacters(in: .whitespacesAndNewlines),
              !js.isEmpty else {
            return SourceCallbackOutcome(intercepted: false, result: nil)
        }

        let runner = CaySourceBridge.makeRunner(source)
        do {
            let outcome = try await runner.runSourceCallback(
                script: js,
                event: event,
                book: book,
                chapter: chapter,
                result: result
            )
            return SourceCallbackOutcome(intercepted: true, result: outcome)
        } catch {
            Logger.warning("[CayBookAction] 书源回调失败: \(error.localizedDescription)")
            return SourceCallbackOutcome(intercepted: false, result: nil)
        }
    }

    // MARK: - JS 执行

    /// 执行一段书源 JS，返回结果。
    static func evalJavaScript(
        _ script: String,
        source: BookSource? = nil,
        book: Book? = nil,
        chapter: Chapter? = nil,
        variableMap: [String: String] = [:],
        result: Any? = nil,
        baseUrl: String? = nil
    ) async -> JavaScriptOutcome {
        let eff = source ?? BookSource(id: baseUrl ?? "", name: "")
        let runner = CaySourceBridge.makeRunner(eff)
        do {
            let outcome = try await runner.runReaderScript(
                script: script,
                book: book,
                chapter: chapter,
                variableMap: variableMap,
                result: result,
                baseUrl: baseUrl
            )
            return JavaScriptOutcome(
                stringValue: outcome.stringValue,
                booleanValue: outcome.booleanValue,
                isNullOrUndefined: outcome.isNullOrUndefined,
                exceptionMessage: nil,
                updatedBook: outcome.updatedBook,
                updatedChapter: outcome.updatedChapter,
                updatedVariableMap: outcome.variableMap
            )
        } catch {
            return JavaScriptOutcome(
                stringValue: nil,
                booleanValue: nil,
                isNullOrUndefined: true,
                exceptionMessage: error.localizedDescription,
                updatedBook: book,
                updatedChapter: chapter,
                updatedVariableMap: variableMap
            )
        }
    }
}
