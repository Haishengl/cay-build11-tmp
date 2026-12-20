import Foundation

/// Serializes Cay engine capture across concurrent MCP test tool calls
/// so each call receives its own cay.log and last raw response cleanly.
private actor McpDebugCaptureGate {
    static let shared = McpDebugCaptureGate()

    func run<T: Sendable>(
        timeout: TimeInterval,
        _ work: @escaping @Sendable () async throws -> T
    ) async -> (result: Result<T, Error>, rawResponse: String?, jsLogs: [String]) {
        CayDebugCapture.shared.beginCapture()
        do {
            let value = try await SourceService.shared.withTimeout(seconds: timeout, operation: work)
            let raw = CayDebugCapture.shared.consumeRawResponse()
            let logs = CayDebugCapture.shared.consumeJSLogs()
            return (.success(value), raw, logs)
        } catch {
            let raw = CayDebugCapture.shared.consumeRawResponse()
            let logs = CayDebugCapture.shared.consumeJSLogs()
            return (.failure(error), raw, logs)
        }
    }
}

/// Book-source MCP protocol router & tool executor.
/// Parsing/JS/HTTP 全部由 Cay 引擎（SourceRunner）执行，书源数据经 SourceService.shared。
nonisolated final class BookSourceMcpHandler: Sendable {
    private final class BundleToken {}

    struct HelpDocInfo: Sendable {
        let id: String
        let title: String
        let description: String
        var uri: String { "cay://help/\(id)" }
    }

    static let helpDocs: [HelpDocInfo] = [
        HelpDocInfo(id: "ruleHelp", title: "Cay 书源规则完整教程", description: "书源字段说明、@css/@json/@regex/@js 规则语法、URL 模板与参数选项"),
        HelpDocInfo(id: "jsHelp", title: "Cay JS 扩展文档", description: "cay.* 短名 API 全部运行时接口（http/json/crypto/cookie/store 等）"),
        HelpDocInfo(id: "jsonHelp", title: "Cay JSON 路径说明", description: "@json: JSONPath 选择器与过滤器参考"),
        HelpDocInfo(id: "regexHelp", title: "Cay 正则规则说明", description: "正则匹配、替换净化与捕获组语法"),
        HelpDocInfo(id: "debugHelp", title: "Cay 书源调试说明", description: "搜索、发现、详情、目录、正文各阶段调试符号说明"),
        HelpDocInfo(id: "ExtensionContentType", title: "扩展内容类型说明", description: "音频、漫画、文件等扩展书源类型说明")
    ]

    static let toolDescriptors: [McpToolDescriptor] = [
        McpToolDescriptor(
            name: "list_sources",
            description: "列出手机书源库中的书源摘要（名称、URL、分组、类型、启用状态），支持按关键词/分组/启用状态筛选。",
            inputSchema: McpSchema.object(properties: [
                "keyword": McpSchema.string("按书源名称、URL 或分组模糊搜索（可选）"),
                "group": McpSchema.string("按分组名筛选（可选）"),
                "enabled": McpSchema.boolean("按启用状态筛选（可选）"),
                "limit": McpSchema.integer("返回最大条数，默认 100")
            ])
        ),
        McpToolDescriptor(
            name: "get_source",
            description: "读取手机书源库中指定书源的完整 Cay 书源 JSON。",
            inputSchema: McpSchema.object(
                properties: ["sourceUrl": McpSchema.string("书源唯一 URL（sourceUrl）")],
                required: ["sourceUrl"]
            )
        ),
        McpToolDescriptor(
            name: "save_source",
            description: "新建或更新保存一个 Cay 书源到手机书源库（自动校验 JSON，保存后 App 内立即生效）。",
            inputSchema: McpSchema.object(
                properties: [
                    "sourceJson": McpSchema.string("完整的 Cay 书源 JSON 字符串（也可直接传 JSON 对象）")
                ],
                required: ["sourceJson"]
            )
        ),
        McpToolDescriptor(
            name: "manage_source",
            description: "对手机书源库中的书源执行删除、启用、禁用或修改分组。",
            inputSchema: McpSchema.object(
                properties: [
                    "sourceUrl": McpSchema.string("目标书源 URL"),
                    "action": McpSchema.string("操作类型", enumValues: ["delete", "enable", "disable", "set_group"]),
                    "group": McpSchema.string("新分组名（action 为 set_group 时使用，留空表示清除分组）")
                ],
                required: ["sourceUrl", "action"]
            )
        ),
        McpToolDescriptor(
            name: "fetch_page",
            description: "使用真机书源引擎的 AnalyzeUrl 抓取目标网页或 API 源码（支持书源 header、Cookie、编码、POST 及 webView: true）。",
            inputSchema: McpSchema.object(
                properties: [
                    "url": McpSchema.string("要抓取的 URL 或带 Cay 选项的 URL 规则"),
                    "sourceJson": McpSchema.string("可选草稿书源 JSON（用于继承 header/jsLib/Cookie）"),
                    "sourceUrl": McpSchema.string("可选手机已有书源 URL（与 sourceJson 二选一）"),
                    "maxLength": McpSchema.integer("返回正文最大字符数，默认 50000，传 0 表示不截断")
                ],
                required: ["url"]
            )
        ),
        McpToolDescriptor(
            name: "eval_js",
            description: "在手机 Cay JS 沙箱中执行书源脚本（带 cay.get/cay.md5/cay.cookie 等上下文），返回输出与 cay.log。",
            inputSchema: McpSchema.object(
                properties: [
                    "script": McpSchema.string("要执行的 JS 代码（可带或不带 @js:）"),
                    "sourceJson": McpSchema.string("可选草稿书源 JSON"),
                    "sourceUrl": McpSchema.string("可选手机已有书源 URL"),
                    "bookJson": McpSchema.string("可选测试书籍 JSON"),
                    "chapterJson": McpSchema.string("可选测试章节 JSON")
                ],
                required: ["script"]
            )
        ),
        McpToolDescriptor(
            name: "get_help_doc",
            description: "读取 Cay 书源规则/JS/JSON/正则帮助文档原文。",
            inputSchema: McpSchema.object(
                properties: [
                    "doc": McpSchema.string("文档名称", enumValues: helpDocs.map(\.id))
                ],
                required: ["doc"]
            )
        ),
        McpToolDescriptor(
            name: "test_search",
            description: "使用真机引擎测试书源搜索（book.search），返回搜索到的书籍列表、原始响应与 cay.log。",
            inputSchema: McpSchema.object(
                properties: [
                    "sourceJson": McpSchema.string("草稿书源 JSON（与 sourceUrl 二选一）"),
                    "sourceUrl": McpSchema.string("手机已有书源 URL（与 sourceJson 二选一）"),
                    "keyword": McpSchema.string("搜索关键词"),
                    "page": McpSchema.integer("页码，默认 1"),
                    "maxResults": McpSchema.integer("最大返回条数，默认 10")
                ],
                required: ["keyword"]
            )
        ),
        McpToolDescriptor(
            name: "test_explore",
            description: "测试书源发现页：不传 exploreUrl 时解析发现分类列表；传入分类 URL 时抓取该分类书籍列表。",
            inputSchema: McpSchema.object(
                properties: [
                    "sourceJson": McpSchema.string("草稿书源 JSON（与 sourceUrl 二选一）"),
                    "sourceUrl": McpSchema.string("手机已有书源 URL（与 sourceJson 二选一）"),
                    "exploreUrl": McpSchema.string("可选具体发现分类 URL；留空则测试发现分类解析"),
                    "page": McpSchema.integer("页码，默认 1"),
                    "forceRefresh": McpSchema.boolean("解析分类时是否强制忽略缓存，默认 true")
                ]
            )
        ),
        McpToolDescriptor(
            name: "test_book",
            description: "测试单本书籍的详情（info）、目录（toc）、正文（content）或一键全链路（all）。",
            inputSchema: McpSchema.object(
                properties: [
                    "sourceJson": McpSchema.string("草稿书源 JSON（与 sourceUrl 二选一）"),
                    "sourceUrl": McpSchema.string("手机已有书源 URL（与 sourceJson 二选一）"),
                    "bookUrl": McpSchema.string("书籍详情页 URL"),
                    "step": McpSchema.string("执行步骤，默认 all", enumValues: ["info", "toc", "content", "all"]),
                    "chapterIndex": McpSchema.integer("测试正文时的章节序号（0-based），默认 0")
                ],
                required: ["bookUrl"]
            )
        ),
        McpToolDescriptor(
            name: "source_state",
            description: "查看或修改书源在手机上的运行态（sourceVariable、Cookie、登录头概览、清理发现缓存）。",
            inputSchema: McpSchema.object(
                properties: [
                    "sourceUrl": McpSchema.string("书源 URL"),
                    "op": McpSchema.string("状态操作", enumValues: ["get", "set_variable", "set_cookie", "clear_explore_cache"]),
                    "value": McpSchema.string("写入的值（set_variable / set_cookie 时使用，留空表示清除）")
                ],
                required: ["sourceUrl", "op"]
            )
        )
    ]

    static var resourceDescriptors: [McpResourceDescriptor] {
        helpDocs.map { doc in
            McpResourceDescriptor(
                uri: doc.uri,
                name: doc.title,
                description: doc.description,
                mimeType: "text/markdown"
            )
        }
    }

    private let onRequestLogged: (@Sendable (_ method: String, _ detail: String, _ ok: Bool, _ durationMs: Int) -> Void)?

    init(onRequestLogged: (@Sendable (_ method: String, _ detail: String, _ ok: Bool, _ durationMs: Int) -> Void)? = nil) {
        self.onRequestLogged = onRequestLogged
    }

    // MARK: - HTTP Dispatch

    func handleHttpRequest(_ request: McpHttpRequest) async -> McpHttpResponse {
        if request.method == "GET" && (request.path == "/health" || request.path == "/") {
            let count = await MainActor.run { SourceService.shared.bookSources.count }
            let payload: McpJsonValue = .object([
                "ok": .bool(true),
                "server": .string("cay-booksource-mcp"),
                "version": .string((Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "1.0"),
                "sourceCount": .int(Int64(count)),
                "endpoint": .string("/mcp")
            ])
            return .jsonString(payload.prettyJSONString())
        }

        if request.method == "GET" && request.path == "/mcp" {
            return .empty(statusCode: 405, statusText: "Method Not Allowed")
        }

        if request.method == "DELETE" && request.path == "/mcp" {
            return .empty(statusCode: 204, statusText: "No Content")
        }

        guard request.method == "POST" && (request.path == "/mcp" || request.path == "/") else {
            return .jsonString(#"{"error":"Not Found. Use POST /mcp or GET /health"}"#, statusCode: 404, statusText: "Not Found")
        }

        let decoder = JSONDecoder()
        if let batch = try? decoder.decode([McpRpcRequest].self, from: request.body) {
            var responses: [McpRpcResponse] = []
            for req in batch {
                if let resp = await handleRpcRequest(req) {
                    responses.append(resp)
                }
            }
            if responses.isEmpty {
                return .empty(statusCode: 202, statusText: "Accepted")
            }
            let data = (try? JSONEncoder().encode(responses)) ?? Data("[]".utf8)
            return .json(data)
        }

        guard let rpcReq = try? decoder.decode(McpRpcRequest.self, from: request.body) else {
            let err = McpRpcResponse.failure(id: .null, code: -32700, message: "Parse error: invalid JSON-RPC 2.0 payload")
            let data = (try? JSONEncoder().encode(err)) ?? Data()
            return .json(data, statusCode: 400, statusText: "Bad Request")
        }

        guard let resp = await handleRpcRequest(rpcReq) else {
            return .empty(statusCode: 202, statusText: "Accepted")
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        let data = (try? encoder.encode(resp)) ?? Data()
        return .json(data)
    }

    // MARK: - JSON-RPC 2.0 Dispatch

    func handleRpcRequest(_ req: McpRpcRequest) async -> McpRpcResponse? {
        let start = Date()
        // JSON-RPC notifications have no id and expect HTTP 202 with empty body
        guard let id = req.id else {
            onRequestLogged?(req.method, "notification", true, 0)
            return nil
        }

        let response: McpRpcResponse
        var logDetail = ""

        switch req.method {
        case "initialize":
            let requestedVersion = req.params?["protocolVersion"]?.stringValue ?? "2025-03-26"
            let result: McpJsonValue = .object([
                "protocolVersion": .string(requestedVersion),
                "capabilities": .object([
                    "tools": .object(["listChanged": .bool(false)]),
                    "resources": .object(["subscribe": .bool(false), "listChanged": .bool(false)])
                ]),
                "serverInfo": .object([
                    "name": .string("cay-booksource-mcp"),
                    "version": .string((Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "1.0")
                ])
            ])
            response = .success(id: id, result: result)

        case "ping":
            response = .success(id: id, result: .object([:]))

        case "tools/list":
            response = .success(id: id, result: .object([
                "tools": .array(Self.toolDescriptors.map { $0.toJsonValue() })
            ]))

        case "resources/list":
            response = .success(id: id, result: .object([
                "resources": .array(Self.resourceDescriptors.map { $0.toJsonValue() })
            ]))

        case "resources/read":
            let uri = req.params?["uri"]?.stringValue ?? ""
            logDetail = uri
            let docId = uri.replacingOccurrences(of: "cay://help/", with: "")
            if let text = Self.loadHelpDoc(id: docId) {
                response = .success(id: id, result: .object([
                    "contents": .array([
                        .object([
                            "uri": .string(uri),
                            "mimeType": .string("text/markdown"),
                            "text": .string(text)
                        ])
                    ])
                ]))
            } else {
                response = .failure(id: id, code: -32602, message: "Resource not found: \(uri)")
            }

        case "tools/call":
            let toolName = req.params?["name"]?.stringValue ?? ""
            let args = req.params?["arguments"]?.objectValue ?? [:]
            logDetail = toolName
            let output = await executeTool(name: toolName, args: args)
            response = .success(id: id, result: output)

        default:
            response = .failure(id: id, code: -32601, message: "Method not found: \(req.method)")
        }

        let elapsedMs = Int(Date().timeIntervalSince(start) * 1000)
        let isError = response.error != nil || (response.result?["isError"]?.boolValue == true)
        onRequestLogged?(req.method, logDetail, !isError, elapsedMs)
        return response
    }

    // MARK: - Tool Implementations

    private func executeTool(name: String, args: [String: McpJsonValue]) async -> McpJsonValue {
        switch name {
        case "list_sources": return await toolListSources(args)
        case "get_source": return await toolGetSource(args)
        case "save_source": return await toolSaveSource(args)
        case "manage_source": return await toolManageSource(args)
        case "fetch_page": return await toolFetchPage(args)
        case "eval_js": return await toolEvalJs(args)
        case "get_help_doc": return toolGetHelpDoc(args)
        case "test_search": return await toolTestSearch(args)
        case "test_explore": return await toolTestExplore(args)
        case "test_book": return await toolTestBook(args)
        case "source_state": return await toolSourceState(args)
        default: return McpToolOutput.error("未知工具: \(name)")
        }
    }

    // 1. list_sources
    private func toolListSources(_ args: [String: McpJsonValue]) async -> McpJsonValue {
        let keyword = args["keyword"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let groupFilter = args["group"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let enabledFilter = args["enabled"]?.boolValue
        let limit = max(1, min(args["limit"]?.intValue ?? 100, 1000))

        let sources = await MainActor.run { SourceService.shared.bookSources }
        var matched: [BookSource] = []
        for s in sources {
            if let enabledFilter, (s.enabled ?? true) != enabledFilter { continue }
            if !groupFilter.isEmpty {
                let groups = (s.group ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                if !groups.contains(groupFilter) { continue }
            }
            if !keyword.isEmpty {
                let hit = s.name.lowercased().contains(keyword)
                    || s.id.lowercased().contains(keyword)
                    || (s.group?.lowercased().contains(keyword) ?? false)
                if !hit { continue }
            }
            matched.append(s)
        }

        let items: [McpJsonValue] = matched.prefix(limit).map { s in
            .object([
                "id": .string(s.id),
                "name": .string(s.name),
                "group": s.group.map(McpJsonValue.string) ?? .null,
                "mediaType": .string((s.mediaType ?? .text).rawValue),
                "enabled": .bool(s.enabled ?? true),
                "enabledExplore": .bool(s.enabledExplore ?? true),
                "hasSearch": .bool(!(s.search?.request?.urlString ?? "").isEmpty),
                "hasExplore": .bool(!(s.explore?.first?.operation.request?.urlString ?? "").isEmpty),
                "hasLogin": .bool(!(s.loginUrl ?? "").isEmpty)
            ])
        }

        return McpToolOutput.json(.object([
            "total": .int(Int64(sources.count)),
            "matched": .int(Int64(matched.count)),
            "returned": .int(Int64(items.count)),
            "sources": .array(items)
        ]))
    }

    // 2. get_source
    private func toolGetSource(_ args: [String: McpJsonValue]) async -> McpJsonValue {
        guard let url = args["sourceUrl"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !url.isEmpty else {
            return McpToolOutput.error("缺少参数: sourceUrl")
        }
        guard let source = await MainActor.run(body: { SourceService.shared.getSource(byUrl: url) }) else {
            return McpToolOutput.error("未找到书源: \(url)")
        }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            let data = try encoder.encode(source)
            return McpToolOutput.text(String(decoding: data, as: UTF8.self))
        } catch {
            return McpToolOutput.error("书源编码失败: \(error.localizedDescription)")
        }
    }

    // 3. save_source
    private func toolSaveSource(_ args: [String: McpJsonValue]) async -> McpJsonValue {
        guard let sourceVal = args["sourceJson"] else {
            return McpToolOutput.error("缺少参数: sourceJson")
        }
        let source: BookSource
        do {
            source = try decodeBookSource(from: sourceVal)
        } catch {
            return McpToolOutput.error("书源 JSON 解析失败: \(error.localizedDescription)")
        }
        guard !source.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return McpToolOutput.error("sourceUrl 不能为空")
        }
        guard !source.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return McpToolOutput.error("name 不能为空")
        }

        let (existed, ok) = await MainActor.run { () -> (Bool, Bool) in
            if SourceService.shared.getSource(byUrl: source.id) != nil {
                return (true, SourceService.shared.updateSource(source))
            } else {
                return (false, SourceService.shared.addSource(source))
            }
        }
        guard ok else {
            return McpToolOutput.error("保存书源失败: \(source.id)")
        }
        ExploreFeedCacheStore.remove(for: source)
        ExploreListCacheStore.remove(for: source)

        return McpToolOutput.json(.object([
            "ok": .bool(true),
            "operation": .string(existed ? "updated" : "created"),
            "sourceUrl": .string(source.id),
            "name": .string(source.name)
        ]))
    }

    // 4. manage_source
    private func toolManageSource(_ args: [String: McpJsonValue]) async -> McpJsonValue {
        guard let url = args["sourceUrl"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !url.isEmpty,
              let action = args["action"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) else {
            return McpToolOutput.error("缺少参数: sourceUrl 或 action")
        }
        let ok: Bool
        switch action {
        case "delete":
            ok = await SourceService.shared.deleteBookSource(url: url)
        case "enable":
            ok = await MainActor.run { SourceService.shared.toggleBookSource(url: url, enable: true) }
        case "disable":
            ok = await MainActor.run { SourceService.shared.toggleBookSource(url: url, enable: false) }
        case "set_group":
            let group = args["group"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
            ok = await MainActor.run { SourceService.shared.updateSourceGroup(url: url, group: group?.isEmpty == true ? nil : group) }
        default:
            return McpToolOutput.error("不支持的 action: \(action)")
        }
        guard ok else {
            return McpToolOutput.error("操作失败（可能未找到书源）: \(url)")
        }
        return McpToolOutput.json(.object([
            "ok": .bool(true),
            "action": .string(action),
            "sourceUrl": .string(url)
        ]))
    }

    // 5. fetch_page
    private func toolFetchPage(_ args: [String: McpJsonValue]) async -> McpJsonValue {
        guard let targetUrl = args["url"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !targetUrl.isEmpty else {
            return McpToolOutput.error("缺少参数: url")
        }
        let source: BookSource
        do {
            source = try await resolveOptionalSource(args) ?? BookSource(id: targetUrl, name: "MCPFetch")
        } catch {
            return McpToolOutput.error("书源解析失败: \(error.localizedDescription)")
        }
        let maxLength = args["maxLength"]?.intValue ?? 50_000
        let timeout = await MainActor.run { ReadingSettings.shared.parsingTimeout }

        let (result, _, jsLogs) = await McpDebugCaptureGate.shared.run(timeout: timeout) {
            let resolved = HTTPClient.shared.resolve(targetUrl, baseUrl: source.baseUrl)
            let resp = try await HTTPClient.shared.perform(
                urlString: resolved, method: "GET", headers: source.headers ?? [:],
                body: nil, charset: nil, useCache: false, timeout: timeout)
            CayDebugCapture.shared.record(url: resp.url, status: resp.status, body: resp.body)
            return resp
        }

        switch result {
        case .failure(let error):
            return McpToolOutput.json(.object([
                "ok": .bool(false),
                "error": .string(error.localizedDescription),
                "jsLogs": .array(jsLogs.map(McpJsonValue.string))
            ]), isError: true)

        case .success(let resp):
            let fullBody = resp.body
            let truncated = (maxLength > 0 && fullBody.count > maxLength)
            let bodyOut = truncated ? String(fullBody.prefix(maxLength)) : fullBody
            let headersVal: McpJsonValue = .object(resp.headers.mapValues(McpJsonValue.string))
            return McpToolOutput.json(.object([
                "ok": .bool(true),
                "statusCode": .int(Int64(resp.status)),
                "finalUrl": .string(resp.url.isEmpty ? targetUrl : resp.url),
                "redirect": .bool(false),
                "headers": headersVal,
                "bodyLength": .int(Int64(fullBody.count)),
                "truncated": .bool(truncated),
                "body": .string(bodyOut),
                "jsLogs": .array(jsLogs.map(McpJsonValue.string))
            ]))
        }
    }

    // 6. eval_js
    private func toolEvalJs(_ args: [String: McpJsonValue]) async -> McpJsonValue {
        guard let script = args["script"]?.stringValue, !script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return McpToolOutput.error("缺少参数: script")
        }
        let source: BookSource?
        do {
            source = try await resolveOptionalSource(args)
        } catch {
            return McpToolOutput.error("书源解析失败: \(error.localizedDescription)")
        }
        let book: Book? = decodeOptionalModel(Book.self, from: args["bookJson"])
        let chapter: Chapter? = decodeOptionalModel(Chapter.self, from: args["chapterJson"])
        let timeout = await MainActor.run { ReadingSettings.shared.parsingTimeout }

        let (result, rawResp, jsLogs) = await McpDebugCaptureGate.shared.run(timeout: timeout) {
            let src = source ?? BookSource(id: "", name: "MCPEval")
            let runner = CaySourceBridge.makeRunner(src)
            let output = try await runner.runWebScript(script)
            return output
        }

        switch result {
        case .failure(let error):
            return McpToolOutput.error("JS 执行失败: \(error.localizedDescription)")
        case .success(let output):
            var dict: [String: McpJsonValue] = [
                "ok": .bool(true),
                "isNullOrUndefined": .bool(output.isEmpty),
                "stringValue": .string(output),
                "booleanValue": .null,
                "updatedVariableMap": .object([:]),
                "jsLogs": .array(jsLogs.map(McpJsonValue.string))
            ]
            if let rawResp { dict["lastRawResponsePreview"] = .string(String(rawResp.prefix(4000))) }
            return McpToolOutput.json(.object(dict), isError: false)
        }
    }

    // 7. get_help_doc
    private func toolGetHelpDoc(_ args: [String: McpJsonValue]) -> McpJsonValue {
        guard let docId = args["doc"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !docId.isEmpty else {
            let available = Self.helpDocs.map { "\($0.id): \($0.title)" }.joined(separator: "\n")
            return McpToolOutput.error("缺少参数 doc。可用文档:\n\(available)")
        }
        guard let text = Self.loadHelpDoc(id: docId) else {
            return McpToolOutput.error("未找到帮助文档: \(docId)")
        }
        return McpToolOutput.text(text)
    }

    // 8. test_search
    private func toolTestSearch(_ args: [String: McpJsonValue]) async -> McpJsonValue {
        guard let keyword = args["keyword"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !keyword.isEmpty else {
            return McpToolOutput.error("缺少参数: keyword")
        }
        let source: BookSource
        do {
            source = try await resolveRequiredSource(args)
        } catch {
            return McpToolOutput.error(error.localizedDescription)
        }
        let page = max(1, args["page"]?.intValue ?? 1)
        let maxResults = max(1, min(args["maxResults"]?.intValue ?? 10, 50))
        let timeout = await MainActor.run { ReadingSettings.shared.parsingTimeout }

        let start = Date()
        let (result, rawResp, jsLogs) = await McpDebugCaptureGate.shared.run(timeout: timeout) {
            let runner = CaySourceBridge.makeRunner(source)
            let cayBooks = try await runner.search(key: keyword, page: page)
            let capped = maxResults > 0 ? Array(cayBooks.prefix(maxResults)) : cayBooks
            return capped.map { CaySourceBridge.cayBookModel(from: $0, source: source) }
        }
        let elapsedMs = Int(Date().timeIntervalSince(start) * 1000)

        switch result {
        case .failure(let error):
            return McpToolOutput.json(.object([
                "ok": .bool(false),
                "durationMs": .int(Int64(elapsedMs)),
                "error": .string(error.localizedDescription),
                "rawResponsePreview": rawResp.map { .string(String($0.prefix(8000))) } ?? .null,
                "jsLogs": .array(jsLogs.map(McpJsonValue.string))
            ]), isError: true)

        case .success(let books):
            return McpToolOutput.json(.object([
                "ok": .bool(true),
                "durationMs": .int(Int64(elapsedMs)),
                "count": .int(Int64(books.count)),
                "books": .array(books.map(serializeBookSummary)),
                "rawResponsePreview": rawResp.map { .string(String($0.prefix(4000))) } ?? .null,
                "jsLogs": .array(jsLogs.map(McpJsonValue.string))
            ]))
        }
    }

    // 9. test_explore
    private func toolTestExplore(_ args: [String: McpJsonValue]) async -> McpJsonValue {
        let source: BookSource
        do {
            source = try await resolveRequiredSource(args)
        } catch {
            return McpToolOutput.error(error.localizedDescription)
        }
        let timeout = await MainActor.run { ReadingSettings.shared.parsingTimeout }
        let exploreUrlArg = args["exploreUrl"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        if exploreUrlArg.isEmpty {
            let entries = source.explore ?? []
            let kinds: [McpJsonValue] = entries.map { entry in
                .object([
                    "title": .string(entry.title),
                    "url": .string(entry.operation.request?.urlString ?? ""),
                    "type": .null,
                    "isActionUrl": .bool(false)
                ])
            }
            return McpToolOutput.json(.object([
                "ok": .bool(true),
                "mode": .string("kinds"),
                "count": .int(Int64(kinds.count)),
                "kinds": .array(kinds),
                "exception": .null,
                "jsLogs": .array([])
            ]), isError: false)
        } else {
            let page = max(1, args["page"]?.intValue ?? 1)
            let (result, rawResp, jsLogs) = await McpDebugCaptureGate.shared.run(timeout: timeout) {
                let runner = CaySourceBridge.makeRunner(source)
                let entry = source.explore?.first { $0.operation.request?.urlString == exploreUrlArg }
                    ?? source.explore?.first
                guard let entry else { throw SourceParserError.noSearchRule }
                let cayBooks = try await runner.explore(entry: entry, page: page)
                return Array(cayBooks.prefix(20)).map { CaySourceBridge.cayBookModel(from: $0, source: source) }
            }
            switch result {
            case .failure(let error):
                return McpToolOutput.json(.object([
                    "ok": .bool(false),
                    "mode": .string("books"),
                    "error": .string(error.localizedDescription),
                    "rawResponsePreview": rawResp.map { .string(String($0.prefix(8000))) } ?? .null,
                    "jsLogs": .array(jsLogs.map(McpJsonValue.string))
                ]), isError: true)
            case .success(let books):
                return McpToolOutput.json(.object([
                    "ok": .bool(true),
                    "mode": .string("books"),
                    "count": .int(Int64(books.count)),
                    "books": .array(books.map(serializeBookSummary)),
                    "rawResponsePreview": rawResp.map { .string(String($0.prefix(4000))) } ?? .null,
                    "jsLogs": .array(jsLogs.map(McpJsonValue.string))
                ]))
            }
        }
    }

    // 10. test_book
    private func toolTestBook(_ args: [String: McpJsonValue]) async -> McpJsonValue {
        guard let bookUrl = args["bookUrl"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !bookUrl.isEmpty else {
            return McpToolOutput.error("缺少参数: bookUrl")
        }
        let source: BookSource
        do {
            source = try await resolveRequiredSource(args)
        } catch {
            return McpToolOutput.error(error.localizedDescription)
        }
        let step = args["step"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? "all"
        let chapterIndex = max(0, args["chapterIndex"]?.intValue ?? 0)
        let timeout = await MainActor.run { ReadingSettings.shared.parsingTimeout }

        var book = Book(bookUrl: bookUrl, bookname: "", bookSourceUrl: source.id)
        var report: [String: McpJsonValue] = ["step": .string(step)]
        var allLogs: [String] = []
        var anyError = false

        // Step A: book.info
        if step == "info" || step == "all" {
            let currentBook = book
            let (res, rawResp, logs) = await McpDebugCaptureGate.shared.run(timeout: timeout) {
                let runner = CaySourceBridge.makeRunner(source)
                let cayBook = CaySourceBridge.cayBook(from: currentBook, source: source)
                let updated = try await runner.detail(book: cayBook)
                var result = currentBook
                if !updated.name.isEmpty { result.bookname = updated.name }
                if let v = updated.author, !v.isEmpty { result.author = v }
                if let v = updated.cover, !v.isEmpty { result.coverUrl = v }
                if let v = updated.intro, !v.isEmpty { result.intro = v }
                if let v = updated.kind, !v.isEmpty { result.kind = v }
                if let v = updated.wordCount, !v.isEmpty { result.wordCount = v }
                if let v = updated.lastChapter, !v.isEmpty { result.lastChapter = v }
                if case .string(let tocUrl)? = updated.vars["tocUrl"], !tocUrl.isEmpty {
                    result.tocUrl = tocUrl
                }
                return result
            }
            allLogs.append(contentsOf: logs)
            switch res {
            case .success(let updated):
                book = updated
                report["info"] = .object([
                    "ok": .bool(true),
                    "book": serializeBookSummary(updated)
                ])
            case .failure(let error):
                anyError = true
                report["info"] = .object([
                    "ok": .bool(false),
                    "error": .string(error.localizedDescription),
                    "rawResponsePreview": rawResp.map { .string(String($0.prefix(6000))) } ?? .null
                ])
            }
        }

        // Step B: book.toc
        var chapters: [Chapter] = []
        if (step == "toc" || step == "content" || step == "all") && !anyError {
            let currentBook = book
            let fromInfo = (step == "all")
            let (res, rawResp, logs) = await McpDebugCaptureGate.shared.run(timeout: timeout) {
                let runner = CaySourceBridge.makeRunner(source)
                let cayBook = CaySourceBridge.cayBook(from: currentBook, source: source)
                let cayChapters = try await runner.toc(book: cayBook)
                let list = cayChapters.enumerated().map { idx, ch in
                    CaySourceBridge.cayChapterModel(from: ch, index: idx)
                }
                return (chapters: list, updatedBook: currentBook)
            }
            allLogs.append(contentsOf: logs)
            switch res {
            case .success(let tuple):
                chapters = tuple.chapters
                book = tuple.updatedBook
                let sample: [McpJsonValue] = (Array(chapters.prefix(5)) + (chapters.count > 5 ? Array(chapters.suffix(3)) : [])).map { ch in
                    .object([
                        "index": .int(Int64(ch.index)),
                        "name": .string(ch.name),
                        "url": .string(ch.url),
                        "isVip": .bool(ch.isVip),
                        "isVolume": .bool(ch.isVolume)
                    ])
                }
                report["toc"] = .object([
                    "ok": .bool(!chapters.isEmpty),
                    "totalChapters": .int(Int64(chapters.count)),
                    "sampleChapters": .array(sample)
                ])
                if chapters.isEmpty { anyError = true }
            case .failure(let error):
                anyError = true
                report["toc"] = .object([
                    "ok": .bool(false),
                    "error": .string(error.localizedDescription),
                    "rawResponsePreview": rawResp.map { .string(String($0.prefix(6000))) } ?? .null
                ])
            }
        }

        // Step C: book.content
        if (step == "content" || step == "all") && !anyError {
            let nonVolume = chapters.filter { !$0.isVolumeHeader }
            let targetChapter: Chapter? = (chapterIndex < chapters.count ? chapters[chapterIndex] : nil) ?? nonVolume.first
            if let chapter = targetChapter {
                let nextUrl = (chapter.index + 1 < chapters.count) ? chapters[chapter.index + 1].url : nil
                let currentBook = book
                let (res, rawResp, logs) = await McpDebugCaptureGate.shared.run(timeout: timeout) {
                    let runner = CaySourceBridge.makeRunner(source)
                    let cayBook = CaySourceBridge.cayBook(from: currentBook, source: source)
                    let cayChapter = CaySourceBridge.cayChapter(from: chapter, source: source)
                    let result = try await runner.content(book: cayBook, chapter: cayChapter)
                    return CaySourceBridge.html(from: result)
                }
                allLogs.append(contentsOf: logs)
                switch res {
                case .success(let content):
                    let text = content
                    report["content"] = .object([
                        "ok": .bool(!text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty),
                        "chapterIndex": .int(Int64(chapter.index)),
                        "chapterName": .string(chapter.name),
                        "chapterUrl": .string(chapter.url),
                        "charCount": .int(Int64(text.count)),
                        "contentPreview": .string(String(text.prefix(4000))),
                        "truncated": .bool(text.count > 4000)
                    ])
                case .failure(let error):
                    anyError = true
                    report["content"] = .object([
                        "ok": .bool(false),
                        "chapterName": .string(chapter.name),
                        "chapterUrl": .string(chapter.url),
                        "error": .string(error.localizedDescription),
                        "rawResponsePreview": rawResp.map { .string(String($0.prefix(6000))) } ?? .null
                    ])
                }
            } else {
                anyError = true
                report["content"] = .object(["ok": .bool(false), "error": .string("目录为空，无法测试正文")])
            }
        }

        report["ok"] = .bool(!anyError)
        report["jsLogs"] = .array(allLogs.map(McpJsonValue.string))
        return McpToolOutput.json(.object(report), isError: anyError)
    }

    // 11. source_state
    private func toolSourceState(_ args: [String: McpJsonValue]) async -> McpJsonValue {
        guard let url = args["sourceUrl"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !url.isEmpty,
              let op = args["op"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) else {
            return McpToolOutput.error("缺少参数: sourceUrl 或 op")
        }
        switch op {
        case "get":
            let variable = BookSource.sourceVariable(forUrl: url) ?? ""
            let cookie = CookiePersistenceService.shared.getCookies(for: url)
            let store = SourceStore(sourceId: url)
            let snapshot = store.snapshot()
            let loginHeader = snapshot["loginHeader"]?.text ?? ""
            let hasAuth = !loginHeader.isEmpty
            return McpToolOutput.json(.object([
                "ok": .bool(true),
                "sourceUrl": .string(url),
                "sourceVariable": .string(variable),
                "cookie": .string(cookie),
                "loginHeader": .string(loginHeader),
                "hasLoginAuth": .bool(hasAuth)
            ]))

        case "set_variable":
            let value = args["value"]?.stringValue
            BookSource.setSourceVariable(value, forUrl: url)
            return McpToolOutput.json(.object(["ok": .bool(true), "op": .string(op), "sourceUrl": .string(url)]))

        case "set_cookie":
            let value = args["value"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if value.isEmpty {
                CookiePersistenceService.shared.removeCookies(for: url)
            } else {
                CookiePersistenceService.shared.setCookies(for: url, cookies: value)
            }
            return McpToolOutput.json(.object(["ok": .bool(true), "op": .string(op), "sourceUrl": .string(url)]))

        case "clear_explore_cache":
            let source = await MainActor.run { SourceService.shared.getSource(byUrl: url) }
            if let source {
                ExploreFeedCacheStore.remove(for: source)
                ExploreListCacheStore.remove(for: source)
            }
            return McpToolOutput.json(.object(["ok": .bool(true), "op": .string(op), "sourceUrl": .string(url)]))

        default:
            return McpToolOutput.error("不支持的 op: \(op)")
        }
    }

    // MARK: - Helpers

    static func loadHelpDoc(id: String) -> String? {
        guard helpDocs.contains(where: { $0.id == id }) else { return nil }
        let bundles = [Bundle.main, Bundle(for: BundleToken.self)]
        for bundle in bundles {
            // Cay 规则帮助（HTML）
            if let url = bundle.url(forResource: id, withExtension: "html", subdirectory: "CayHelp"),
               let text = try? String(contentsOf: url, encoding: .utf8) {
                return text
            }
            if let url = bundle.url(forResource: id, withExtension: "html"),
               let text = try? String(contentsOf: url, encoding: .utf8) {
                return text
            }
            // 兜底：Markdown
            if let url = bundle.url(forResource: id, withExtension: "md"),
               let text = try? String(contentsOf: url, encoding: .utf8) {
                return text
            }
        }
        return nil
    }

    private func decodeBookSource(from val: McpJsonValue) throws -> BookSource {
        let data: Data
        switch val {
        case .string(let str):
            data = Data(str.utf8)
        case .object:
            data = try JSONEncoder().encode(val)
        default:
            throw NSError(domain: "BookSourceMcp", code: -1, userInfo: [NSLocalizedDescriptionKey: "sourceJson 必须为 JSON 字符串或 JSON 对象"])
        }
        return try JSONDecoder().decode(BookSource.self, from: data)
    }

    private func decodeOptionalModel<T: Decodable>(_ type: T.Type, from val: McpJsonValue?) -> T? {
        guard let val else { return nil }
        let data: Data?
        switch val {
        case .string(let s): data = s.data(using: .utf8)
        case .object: data = try? JSONEncoder().encode(val)
        default: data = nil
        }
        guard let data else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private func resolveOptionalSource(_ args: [String: McpJsonValue]) async throws -> BookSource? {
        if let raw = args["sourceJson"] {
            return try decodeBookSource(from: raw)
        }
        if let url = args["sourceUrl"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !url.isEmpty {
            guard let found = await MainActor.run(body: { SourceService.shared.getSource(byUrl: url) }) else {
                throw NSError(domain: "BookSourceMcp", code: -2, userInfo: [NSLocalizedDescriptionKey: "未找到书源: \(url)"])
            }
            return found
        }
        return nil
    }

    private func resolveRequiredSource(_ args: [String: McpJsonValue]) async throws -> BookSource {
        if let source = try await resolveOptionalSource(args) {
            return source
        }
        throw NSError(domain: "BookSourceMcp", code: -3, userInfo: [NSLocalizedDescriptionKey: "必须提供 sourceJson 或 sourceUrl"])
    }

    private func serializeBookSummary(_ book: Book) -> McpJsonValue {
        .object([
            "bookname": .string(book.bookname),
            "author": book.author.map(McpJsonValue.string) ?? .null,
            "bookUrl": .string(book.bookUrl),
            "tocUrl": book.tocUrl.map(McpJsonValue.string) ?? .null,
            "coverUrl": book.coverUrl.map(McpJsonValue.string) ?? .null,
            "kind": book.kind.map(McpJsonValue.string) ?? .null,
            "wordCount": book.wordCount.map(McpJsonValue.string) ?? .null,
            "lastChapter": book.lastChapter.map(McpJsonValue.string) ?? .null,
            "intro": book.intro.map { .string(String($0.prefix(500))) } ?? .null
        ])
    }
}
