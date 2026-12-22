import Foundation
import SwiftUI

// MARK: - Cay 自动化验证入口（仅 DEBUG 编译进 Release 之外的构建）
//
// 用途：云端 CI 用 iOS 模拟器实机验证「调试页有响应」与「发现页显示书源」，
//      避免只靠静态分析交付。生产构建（Release）不包含本文件的任何行为。
//
// 触发方式（模拟器启动时注入环境变量）：
//   CAY_AUTOMATION=1                仅启动并输出诊断日志
//   CAY_AUTOMATION=debug            导入书源 → 跑调试链路 → 输出结果
//   CAY_AUTOMATION=explore          导入书源 → 切到发现页
//   CAY_AUTOMATION=sourcefile=<path> 指定要导入的 .cay 文件路径
//
// 所有结果都写到标准输出，CI 用 `xcrun simctl spawn ... log` 或
// App 退出时的 dump 文件采集。

#if DEBUG

nonisolated enum CayAutomation {

    /// 当前自动化模式（nil = 未启用）。
    nonisolated static var mode: String? {
        let raw = ProcessInfo.processInfo.environment["CAY_AUTOMATION"]
        guard let raw, !raw.isEmpty, raw != "0" else { return nil }
        return raw
    }

    /// 待导入书源文件路径。
    nonisolated static var sourceFilePath: String? {
        ProcessInfo.processInfo.environment["CAY_AUTOMATION_SOURCE"]
    }

    /// 四类加密测试文件所在目录（书源/朗读源/主题/高亮）。
    nonisolated static var formatDir: String? {
        ProcessInfo.processInfo.environment["CAY_AUTOMATION_FORMATS"]
    }

    /// 云端模拟器视觉核验：主题导入后停在设置页供截图。
    nonisolated static var stayInSettings: Bool {
        ProcessInfo.processInfo.environment["CAY_AUTOMATION_STAY_SETTINGS"] == "1"
    }

    /// 自动化结论汇总（供 dump 采集）。
    nonisolated(unsafe) static var report: [String: String] = [:]

    nonisolated static func record(_ key: String, _ value: String) {
        lock.lock()
        report[key] = value
        lock.unlock()
        print("[CAY-AUTO] \(key) = \(value)")
        fflush(stdout)
    }

    private nonisolated(unsafe) static let lock = NSLock()

    /// 自动化完成时把结论写到临时文件，供 CI 读取。
    nonisolated static func dumpReport() {
        guard mode != nil else { return }
        lock.lock()
        let snapshot = report
        lock.unlock()
        var lines: [String] = []
        for key in snapshot.keys.sorted() {
            lines.append("\(key)=\(snapshot[key]!)")
        }
        let text = lines.joined(separator: "\n")
        let path = ProcessInfo.processInfo.environment["CAY_AUTOMATION_REPORT"]
            ?? NSTemporaryDirectory() + "cay-automation-report.txt"
        try? text.write(toFile: path, atomically: true, encoding: .utf8)
        print("[CAY-AUTO] ---- 报告 ----")
        print(text)
        print("[CAY-AUTO] 报告路径: \(path)")
        fflush(stdout)
    }

    /// 导入指定的 .cay 书源文件。
    @MainActor
    static func importSourceFile() async -> BookSource? {
        guard let path = sourceFilePath else {
            record("import", "no-source-file")
            return nil
        }
        let url = URL(fileURLWithPath: path)
        guard let data = try? Data(contentsOf: url) else {
            record("import", "read-failed: \(path)")
            return nil
        }
        record("import-bytes", "\(data.count)")
        guard let jsonString = String(data: data, encoding: .utf8) else {
            record("import", "decode-failed: \(path)")
            return nil
        }
        guard let result = await SmartImportService.smartImport(from: jsonString) else {
            record("import", "smart-import-nil")
            return nil
        }
        record("import-success", result.isSuccess ? "true" : "false")
        record("import-message", result.message)
        let sources = SourceService.shared.bookSources
        record("source-count", "\(sources.count)")
        for s in sources {
            record("source-\(s.id)", "\(s.name) explore=\(s.explore?.count ?? -1) enabledExplore=\(String(describing: s.enabledExplore))")
        }
        return sources.first { $0.name.contains("得奇") } ?? sources.first
    }

    /// 自动化主流程：导入书源 → 按模式执行调试 / 发现页过滤诊断 → 输出报告。
    @MainActor
    static func runIfNeeded() async {
        guard let mode = mode else { return }
        record("mode", mode)

        // 等待书源加载完成（最多 20s）
        for _ in 0..<200 {
            if !SourceService.shared.bookSources.isEmpty { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        record("initial-source-count", "\(SourceService.shared.bookSources.count)")

        var source: BookSource?
        if sourceFilePath != nil {
            source = await importSourceFile()
        } else {
            source = SourceService.shared.bookSources.first
        }

        switch mode {
        case "debug":
            if let source {
                record("debug-source", "\(source.name) id=\(source.id)")
                await runDebug(source)
            } else {
                record("debug", "no-source")
            }
        case "explore":
            reportExploreFilter()
        case "mcp":
            await runMcpChecks(source)
        case "login":
            await runLoginChecks(source)
        case "audit":
            await CayAuditProbe.run()
        case "preview":
            record("preview", "tab-sequence")
            dumpReport()
            return
        case "formats":
            await runFormatChecks()
            if stayInSettings {
                if let imported = AppThemeManager.shared.themes.first(where: { $0.name.contains("小新") }) {
                    AppThemeManager.shared.currentThemeId = imported.id
                    record("theme-preview-active", imported.name)
                }
                dumpReport()
                for delay in [1.0, 3.0, 5.0] {
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                        NotificationCenter.default.post(name: NSNotification.Name("cay.automation.settingsTab"), object: nil)
                    }
                }
                return
            }
        default:
            reportExploreFilter()
        }

        dumpReport()

        // 自动化跑完后主动退出 App：CI 用 `xcrun simctl launch --console-pty` 启动，
        // 该命令会阻塞到 App 退出，若不主动退出 CI 会一直挂住。
        // 留一点时间让报告文件与 stdout 完全落盘，再退出。
        try? await Task.sleep(for: .milliseconds(500))
        exit(0)
    }

    // MARK: - MCP 验证

    /// 用真实 RPC 调用验证 MCP 工具链（全部走 Cay 引擎）。
    @MainActor
    static func runMcpChecks(_ source: BookSource?) async {
        let handler = BookSourceMcpHandler()

        // initialize
        let initResp = await handler.handleRpcRequest(McpRpcRequest(
            jsonrpc: "2.0", id: .int(1), method: "initialize", params: nil))
        record("mcp-initialize", initResp == nil ? "nil-response" : "ok")

        // tools/list
        if let resp = await handler.handleRpcRequest(McpRpcRequest(
            jsonrpc: "2.0", id: .int(2), method: "tools/list", params: nil)),
           let tools = resp.result?["tools"]?.arrayValue {
            record("mcp-tools-count", "\(tools.count)")
        } else {
            record("mcp-tools-count", "0")
        }

        // list_sources
        if let resp = await handler.handleRpcRequest(McpRpcRequest(
            jsonrpc: "2.0", id: .int(3), method: "tools/call",
            params: .object(["name": .string("list_sources"), "arguments": .object([:])]))) {
            record("mcp-list-sources", summarize(resp))
        }

        guard let source else {
            record("mcp", "no-source")
            return
        }

        // test_search（Cay 引擎跑搜索）
        if let resp = await handler.handleRpcRequest(McpRpcRequest(
            jsonrpc: "2.0", id: .int(4), method: "tools/call",
            params: .object([
                "name": .string("test_search"),
                "arguments": .object(["sourceUrl": .string(source.id),
                                      "keyword": .string(SourceDebugViewModel.defaultKeyword(for: source))])
            ]))) {
            record("mcp-test-search", summarize(resp))
        }

        // eval_js（cay.* JS API 是否可用）
        if let resp = await handler.handleRpcRequest(McpRpcRequest(
            jsonrpc: "2.0", id: .int(5), method: "tools/call",
            params: .object([
                "name": .string("eval_js"),
                "arguments": .object(["sourceUrl": .string(source.id),
                                      "script": .string("cay.md5('cay'); cay.log('auto-verify'); 'ok'")])
            ]))) {
            record("mcp-eval-js", summarize(resp))
        }

        // source_state（登录态读写）
        if let resp = await handler.handleRpcRequest(McpRpcRequest(
            jsonrpc: "2.0", id: .int(6), method: "tools/call",
            params: .object([
                "name": .string("source_state"),
                "arguments": .object(["sourceUrl": .string(source.id), "op": .string("get")])
            ]))) {
            record("mcp-source-state", summarize(resp))
        }
    }

    /// 把 MCP 响应压成短摘要，便于报告阅读。
    private static func summarize(_ resp: McpRpcResponse) -> String {
        if let err = resp.error {
            return "error: \(err.message)"
        }
        guard let result = resp.result else { return "no-result" }
        let text = result["content"]?.arrayValue?.first?["text"]?.stringValue ?? ""
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.count > 220 ? String(trimmed.prefix(220)) : trimmed
    }

    // MARK: - 登录态验证

    /// 验证登录引擎：字段抽取、动作执行、check 校验、登录头读取。
    @MainActor
    static func runLoginChecks(_ source: BookSource?) async {
        guard let source else {
            record("login", "no-source")
            return
        }
        record("login-source", "\(source.name)")
        record("login-has-spec", source.login != nil ? "true" : "false")
        record("login-has-url", source.loginUrl ?? "(nil)")

        let fields = CayLoginEngine.fields(from: source)
        record("login-fields", "\(fields.count) [\(fields.map(\.name).joined(separator: ","))]")

        let initResult = CayLoginEngine.loginInit(source: source)
        record("login-init-rows", "\(initResult.rows.count)")
        record("login-init-mode", initResult.mode)
        record("login-init-webview", initResult.webViewURL ?? "(nil)")

        // 登录头读取（应能返回结构，不应崩溃）
        let auth = CayLoginEngine.loginAuthInfo(source: source, extraHeaders: [:], observedCookie: "")
        record("login-headers-count", "\(auth.headers.count)")
        record("login-raw-header", auth.rawLoginHeader ?? "(nil)")

        // 状态存储读写
        let store = SourceStore(sourceId: source.id)
        store.set("cay_auto_verify", .string("ok"))
        let readBack = store.get("cay_auto_verify")
        record("login-state-store", readBack?.stringValue ?? "(nil)")
        store.remove("cay_auto_verify")
    }

    /// 跑一遍 Cay 调试链路，验证四阶段是否都有响应。
    @MainActor
    static func runDebug(_ source: BookSource) async {
        let key = SourceDebugViewModel.defaultKeyword(for: source)
        record("debug-key", key)

        let runner = CaySourceBridge.makeRunner(source)
        var lines: [String] = []

        do {
            let books = try await runner.search(key: key, page: 1)
            record("debug-search", "ok count=\(books.count)")
            lines.append("搜索 → \(books.count) 本")
            if let first = books.first {
                lines.append("首本: \(first.name) author=\(first.author ?? "-") url=\(first.url ?? "-")")
                record("debug-first-book", "\(first.name)|\(first.url ?? "")")
                do {
                    let detail = try await runner.detail(book: first)
                    record("debug-detail", "ok name=\(detail.name) author=\(detail.author ?? "-")")
                    lines.append("详情 → \(detail.name) / \(detail.author ?? "-")")
                } catch {
                    record("debug-detail", "fail \(error.localizedDescription)")
                }
                do {
                    let chapters = try await runner.toc(book: first)
                    record("debug-toc", "ok count=\(chapters.count)")
                    lines.append("目录 → \(chapters.count) 章")
                    if let ch = chapters.first {
                        do {
                            let content = try await runner.content(book: first, chapter: ch)
                            let text = content.paragraphs.compactMap(\.text).joined(separator: " ")
                            record("debug-content", "ok paragraphs=\(content.paragraphs.count) chars=\(text.count)")
                            lines.append("正文 → \(content.paragraphs.count) 段 / \(text.count) 字")
                            lines.append("正文首段: \(String(text.prefix(80)))")
                        } catch {
                            record("debug-content", "fail \(error.localizedDescription)")
                        }
                    }
                } catch {
                    record("debug-toc", "fail \(error.localizedDescription)")
                }
            }
        } catch {
            record("debug-search", "fail \(error.localizedDescription)")
            lines.append("搜索失败: \(error.localizedDescription)")
        }

        record("debug-log", lines.joined(separator: " | "))
    }

    // MARK: - 四类加密格式唯一性验证

    /// 验证书源 / 朗读源 / 主题 / 高亮四类的加密导入可用性，以及非 cay 格式一律被拒。
    @MainActor
    static func runFormatChecks() async {
        guard let dir = formatDir else {
            record("formats", "no-format-dir")
            return
        }
        let fm = FileManager.default
        let root = URL(fileURLWithPath: dir)

        // ① 书源 .cay：解密 → 导入 → 源出现在列表
        await checkSource(root: root, fm: fm)

        // ② 朗读源 .cav：解密 → cay:1 校验 → 导入 → 源出现在列表
        await checkTts(root: root, fm: fm)

        // ③ 主题 .ctx：解密 → 解压 → 导入 → 主题出现
        await checkTheme(root: root, fm: fm)

        // ④ 高亮 .ctm：解密 → 解压 → 导入 → 样式出现
        await checkHighlight(root: root, fm: fm)

        // ⑤ 非法格式一律被拒
        await checkRejects(root: root, fm: fm)
    }

    @MainActor
    private static func checkSource(root: URL, fm: FileManager) async {
        let url = root.appendingPathComponent("source.cay")
        guard fm.fileExists(atPath: url.path) else {
            record("fmt-source", "missing-file")
            return
        }
        do {
            let raw = try Data(contentsOf: url)
            record("fmt-source-bytes", "\(raw.count)")
            let plain = try CaySourceCipher.unseal(raw)
            guard let json = String(data: plain, encoding: .utf8) else {
                record("fmt-source", "decode-failed")
                return
            }
            let count = SourceService.shared.importSources(from: json)
            record("fmt-source-imported", "\(count)")
            let names = SourceService.shared.bookSources.map(\.name)
            record("fmt-source-present", names.contains(where: { $0.contains("Cay 测试书源") }) ? "true" : "false")
            record("fmt-source-total", "\(SourceService.shared.bookSources.count)")
        } catch {
            record("fmt-source", "fail \(error.localizedDescription)")
        }
    }

    @MainActor
    private static func checkTts(root: URL, fm: FileManager) async {
        let url = root.appendingPathComponent("tts.cav")
        guard fm.fileExists(atPath: url.path) else {
            record("fmt-tts", "missing-file")
            return
        }
        do {
            let raw = try Data(contentsOf: url)
            record("fmt-tts-bytes", "\(raw.count)")
            let plain = try CaySecureContainer.unseal(raw, kind: .tts)
            guard CayImportFormat.isCayTtsPayload(plain) else {
                record("fmt-tts", "cay1-check-failed")
                return
            }
            guard let json = String(data: plain, encoding: .utf8) else {
                record("fmt-tts", "decode-failed")
                return
            }
            let before = HttpTtsSourceRepository.shared.sources.count
            let count = HttpTtsSourceRepository.shared.importSources(from: json)
            let after = HttpTtsSourceRepository.shared.sources.count
            record("fmt-tts-imported", "\(count)")
            record("fmt-tts-count", "\(before)->\(after)")
            let names = HttpTtsSourceRepository.shared.sources.map(\.name)
            record("fmt-tts-present", names.contains(where: { $0.contains("纳米AI-文心") }) ? "true" : "false")
            record("fmt-tts-nonempty", HttpTtsSourceRepository.shared.sources.contains(where: { !$0.url.isEmpty }) ? "true" : "false")
        } catch {
            record("fmt-tts", "fail \(error.localizedDescription)")
        }
    }

    @MainActor
    private static func checkTheme(root: URL, fm: FileManager) async {
        let url = root.appendingPathComponent("theme.ctx")
        guard fm.fileExists(atPath: url.path) else {
            record("fmt-theme", "missing-file")
            return
        }
        do {
            let raw = try Data(contentsOf: url)
            record("fmt-theme-bytes", "\(raw.count)")
            let plain = try CaySecureContainer.unseal(raw, kind: .theme)
            record("fmt-theme-plain-bytes", "\(plain.count)")
            let theme = try AppThemeManager.shared.importTheme(from: url)
            record("fmt-theme-imported", theme.name)
            record("fmt-theme-id", theme.id)
        } catch {
            record("fmt-theme", "fail \(error.localizedDescription)")
        }
    }

    @MainActor
    private static func checkHighlight(root: URL, fm: FileManager) async {
        let url = root.appendingPathComponent("highlight.ctm")
        guard fm.fileExists(atPath: url.path) else {
            record("fmt-highlight", "missing-file")
            return
        }
        do {
            let raw = try Data(contentsOf: url)
            record("fmt-highlight-bytes", "\(raw.count)")
            let plain = try CaySecureContainer.unseal(raw, kind: .highlight)
            record("fmt-highlight-plain-bytes", "\(plain.count)")
            let summary = try HighlightRuleFileService.importFile(from: url, enableScripts: false)
            record("fmt-highlight-imported", "styles=\(summary.styleCount) rules=\(summary.ruleCount) snippets=\(summary.snippetCount)")
        } catch {
            record("fmt-highlight", "fail \(error.localizedDescription)")
        }
    }

    @MainActor
    private static func checkRejects(root: URL, fm: FileManager) async {
        let tmp = fm.temporaryDirectory.appendingPathComponent("cay_fmt_reject_\(UUID().uuidString)", isDirectory: true)
        try? fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }

        // 明文 JSON 改名成 .cay → 必须被拒
        let plainJSON = #"{"cay":1,"name":"明文伪装","url":"https://example.com/x"}"#
        let fakeSource = tmp.appendingPathComponent("plain.cay")
        try? plainJSON.data(using: .utf8)?.write(to: fakeSource)
        do {
            let raw = try Data(contentsOf: fakeSource)
            _ = try CaySourceCipher.unseal(raw)
            record("reject-plain-source", "NOT-REJECTED")
        } catch {
            record("reject-plain-source", "rejected")
        }

        // 书源密文改名成 .cav → 必须被拒
        let sourceFile = root.appendingPathComponent("source.cay")
        if let raw = try? Data(contentsOf: sourceFile) {
            let fakeTTS = tmp.appendingPathComponent("cross.cav")
            try? raw.write(to: fakeTTS)
            do {
                _ = try CaySecureContainer.unseal(raw, kind: .tts)
                record("reject-cross-tts", "NOT-REJECTED")
            } catch {
                record("reject-cross-tts", "rejected")
            }
        }

        // 书源密文改名成 .ctx → 必须被拒
        if let raw = try? Data(contentsOf: sourceFile) {
            do {
                _ = try CaySecureContainer.unseal(raw, kind: .theme)
                record("reject-cross-theme", "NOT-REJECTED")
            } catch {
                record("reject-cross-theme", "rejected")
            }
        }

        // 明文 JSON 改名成 .cav → 必须被拒
        let fakeTTSPlain = tmp.appendingPathComponent("plain.cav")
        try? plainJSON.data(using: .utf8)?.write(to: fakeTTSPlain)
        do {
            let raw = try Data(contentsOf: fakeTTSPlain)
            _ = try CaySecureContainer.unseal(raw, kind: .tts)
            record("reject-plain-tts", "NOT-REJECTED")
        } catch {
            record("reject-plain-tts", "rejected")
        }

        // 明文 JSON 改名成 .ctm → 必须被拒
        let fakeHLPlain = tmp.appendingPathComponent("plain.ctm")
        try? plainJSON.data(using: .utf8)?.write(to: fakeHLPlain)
        do {
            let raw = try Data(contentsOf: fakeHLPlain)
            _ = try CaySecureContainer.unseal(raw, kind: .highlight)
            record("reject-plain-highlight", "NOT-REJECTED")
        } catch {
            record("reject-plain-highlight", "rejected")
        }

        // 朗读源 cay 短名 API 是否可用
        let apiCheck = CayTTSFormatProbe.run()
        record("fmt-tts-cay-api", apiCheck)
    }

    /// 复现发现页的书源过滤逻辑，输出每个书源为何被过滤。
    @MainActor
    static func reportExploreFilter() {
        let all = SourceService.shared.bookSources
        record("explore-total-sources", "\(all.count)")
        var shown: [String] = []
        for source in all {
            let reason = CayExploreFilter.rejectionReason(for: source)
            let passes = reason == nil
            record("explore-filter-\(source.id)", "pass=\(passes) enabledExplore=\(String(describing: source.enabledExplore)) reason=\(reason ?? "ok")")
            if passes { shown.append(source.name) }
        }
        record("explore-shown", shown.isEmpty ? "(none)" : shown.joined(separator: ", "))
    }
}

#endif
