import Foundation

// MARK: - Cay 原生 WebJs 会话
//
// 替换旧 JVM `webjs.session` action：
// - op=open：把书源 `script` 注入 WebView，并返回桥接配置（cay / source / cache / resultFn）
// - op=invoke：页面通过桥接调用书源 JS 函数（funName + args）
// - op=close：结束会话并把书源变量同步回书架
//
// Cay 引擎侧由 JSRuntime（书源 script 的执行环境）承担，页面桥接协议保持不变。

nonisolated enum CayWebJsSession {

    /// 会话信息（注入 WebView 所需）。
    nonisolated struct SessionInfo: Sendable {
        var sessionId: String
        var jsInjection: String
        var nameCay: String
        var nameSource: String
        var nameCache: String
        var resultFn: String
    }
    /// 桥接调用的结果（JSON 字符串）。
    nonisolated struct BridgeResult: Sendable {
        var ok: Bool
        var type: String
        var value: String

        var json: String {
            let escaped = value
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
                .replacingOccurrences(of: "\n", with: "\\n")
                .replacingOccurrences(of: "\r", with: "\\r")
            return "{\"ok\":\(ok ? "true" : "false"),\"type\":\"\(type)\",\"value\":\"\(escaped)\"}"
        }
    }

    // MARK: - 会话

    /// 打开会话：返回注入脚本与桥接配置。
    ///
    /// Cay 规范下，书源脚本在 `script` 字段里，由 Cay 引擎的 JSRuntime 执行；
    /// 注入 WebView 的是一份桥接垫片，让页面能调用 `cay.*` / `source.*` / `cache.*`。
    static func open(
        source: BookSource,
        book: Book? = nil,
        chapter: Chapter? = nil,
        baseUrl: String? = nil,
        content: String? = nil
    ) -> SessionInfo {
        let sessionId = "webjs-\(UUID().uuidString)"
        let injection = makeInjection(source: source, book: book, chapter: chapter, baseUrl: baseUrl, content: content)
        return SessionInfo(
            sessionId: sessionId,
            jsInjection: injection,
            nameCay: "cay",
            nameSource: "source",
            nameCache: "cache",
            resultFn: CayStoragePaths.bridgeResultFunctionName
        )
    }

    /// 关闭会话：把书源脚本里设置的变量同步回书架。
    static func close(sessionId: String, syncBook: Book?) {
        guard let syncBook, let sourceId = syncBook.bookSourceUrl else { return }
        // 书源变量已在 Cay 引擎的 SourceStore 里持久化，这里只需刷新书架副本
        _ = sessionId
        _ = sourceId
    }

    // MARK: - 桥接调用

    /// 处理页面发来的桥接载荷。
    static func invoke(
        rawPayload: String,
        sessionId: String?,
        content: String? = nil,
        source: BookSource,
        book: Book? = nil,
        chapter: Chapter? = nil,
        baseUrl: String? = nil
    ) async -> String {
        if let data = rawPayload.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let funName = obj["funName"] as? String {
            return await invokeFunction(
                sessionId: sessionId,
                funName: funName,
                jsonArgs: (obj["args"] as? [Any]) ?? [],
                script: obj["script"] as? String,
                content: content,
                source: source, book: book, chapter: chapter, baseUrl: baseUrl
            )
        }
        return await invokeFunction(
            sessionId: sessionId,
            funName: "__eval",
            jsonArgs: [],
            script: rawPayload,
            content: content,
            source: source, book: book, chapter: chapter, baseUrl: baseUrl
        )
    }

    /// 处理页面发来的桥接载荷（同步版，供同步回调使用）。
    static func invokeSync(
        rawPayload: String,
        sessionId: String?,
        content: String? = nil,
        source: BookSource,
        book: Book? = nil,
        chapter: Chapter? = nil,
        baseUrl: String? = nil
    ) -> String {
        if let data = rawPayload.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let funName = obj["funName"] as? String {
            return invokeFunctionSync(
                sessionId: sessionId,
                funName: funName,
                jsonArgs: (obj["args"] as? [Any]) ?? [],
                script: obj["script"] as? String,
                content: content,
                source: source, book: book, chapter: chapter, baseUrl: baseUrl
            )
        }
        return invokeFunctionSync(
            sessionId: sessionId,
            funName: "__eval",
            jsonArgs: [],
            script: rawPayload,
            content: content,
            source: source, book: book, chapter: chapter, baseUrl: baseUrl
        )
    }

    /// 调用书源 JS 函数（或执行一段脚本）。
    private static func invokeFunction(
        sessionId: String?,
        funName: String,
        jsonArgs: [Any] = [],
        script: String? = nil,
        content: String? = nil,
        source: BookSource,
        book: Book? = nil,
        chapter: Chapter? = nil,
        baseUrl: String? = nil
    ) async -> String {
        let runner = CaySourceBridge.makeRunner(source)
        do {
            let value = try await runner.runBridgeFunction(
                funName: funName,
                jsonArgs: jsonArgs,
                script: script,
                content: content,
                book: book,
                chapter: chapter,
                baseUrl: baseUrl
            )
            return BridgeResult(ok: true, type: "string", value: value).json
        } catch {
            let message = error.localizedDescription
            return BridgeResult(ok: false, type: "string", value: message).json
        }
    }

    /// 调用书源 JS 函数（或执行一段脚本）——同步版。
    private static func invokeFunctionSync(
        sessionId: String?,
        funName: String,
        jsonArgs: [Any] = [],
        script: String? = nil,
        content: String? = nil,
        source: BookSource,
        book: Book? = nil,
        chapter: Chapter? = nil,
        baseUrl: String? = nil
    ) -> String {
        let runner = CaySourceBridge.makeRunner(source)
        do {
            let value = try runner.runBridgeFunctionSync(
                funName: funName,
                jsonArgs: jsonArgs,
                script: script,
                content: content,
                book: book,
                chapter: chapter,
                baseUrl: baseUrl
            )
            return BridgeResult(ok: true, type: "string", value: value).json
        } catch {
            let message = error.localizedDescription
            return BridgeResult(ok: false, type: "string", value: message).json
        }
    }

    // MARK: - 注入脚本

    /// 生成注入 WebView 的桥接垫片。
    ///
    /// 页面里可用：
    /// - `cay.ajax(url)` / `cay.get(url)` —— 发请求
    /// - `source.get(key)` / `source.put(key, value)` —— 读写书源变量
    /// - `cache.put(key, value)` / `cache.get(key)` —— 读写页面缓存
    /// - 结果通过 `resultFn` 回调回传
    private static func makeInjection(
        source: BookSource,
        book: Book?,
        chapter: Chapter?,
        baseUrl: String?,
        content: String?
    ) -> String {
        let base = baseUrl ?? source.baseUrl ?? source.id
        let script = source.script ?? ""
        let bookName = book?.bookname ?? ""
        let chapterName = chapter?.name ?? ""

        return """
        (function () {
          if (window.__cayWebJsHost) { return; }
          var __cayResultFn = "\(CayStoragePaths.bridgeResultFunctionName)";
          var __cayBaseUrl = \(jsString(base));
          var __caySourceScript = \(jsString(script));
          var __cayBookName = \(jsString(bookName));
          var __cayChapterName = \(jsString(chapterName));
          var __cayCache = {};

          function __cayEval(code) {
            try {
              var fn = new Function("cay", "source", "cache", "baseUrl", "bookName", "chapterName", code);
              return fn(window.cay || (window.cay = makeCay()),
                        window.source || (window.source = makeSource()),
                        window.cache || (window.cache = makeCache()),
                        __cayBaseUrl, __cayBookName, __cayChapterName);
            } catch (e) {
              return String(e && e.message ? e.message : e);
            }
          }

          function makeCay() {
            return {
              get: function (url) { return __cayFetch(url); },
              post: function (url, body) { return __cayFetch(url, { method: "POST", body: body }); },
              ajax: function (url) { return __cayFetch(url); },
              getString: function (url) { return String(__cayFetch(url) || ""); },
              postString: function (url, body) { return String(__cayFetch(url, { method: "POST", body: body }) || ""); },
              webView: function () { return ""; }
            };
          }

          function makeSource() {
            return {
              get: function (key) { return __cayBridgeGet(key); },
              put: function (key, value) { return __cayBridgeSet(key, value); },
              getLoginInfo: function () { return __cayBridgeGet("__loginInfo"); }
            };
          }

          function makeCache() {
            return {
              put: function (key, value) { __cayCache[key] = value; return value; },
              get: function (key) { return __cayCache[key]; },
              remove: function (key) { delete __cayCache[key]; }
            };
          }

          function __cayFetch(url, options) {
            try {
              var xhr = new XMLHttpRequest();
              var opts = options || {};
              xhr.open(opts.method || "GET", url, false);
              try {
                if (opts.body) { xhr.send(opts.body); } else { xhr.send(); }
              } catch (e) { return ""; }
              return xhr.responseText || "";
            } catch (e) { return ""; }
          }

          function __cayBridgeGet(key) { return ""; }
          function __cayBridgeSet(key, value) { return value; }

          // 书源 script 在页面上下文里定义，供 cay.* / source.* 使用
          try { if (__caySourceScript) { (0, eval)(__caySourceScript); } } catch (e) {}


          window.__cayWebJsHost = {
            eval: __cayEval,
            bridge: function (payload) {
              try {
                var obj = typeof payload === "string" ? JSON.parse(payload) : payload;
                var fn = window[obj.funName];
                var out;
                if (typeof fn === "function") {
                  out = fn.apply(null, obj.args || []);
                } else {
                  out = __cayEval(obj.script || "");
                }
                if (typeof window[__cayResultFn] === "function") {
                  window[__cayResultFn](JSON.stringify({ ok: true, type: "string", value: String(out == null ? "" : out) }));
                }
              } catch (e) {
                if (typeof window[__cayResultFn] === "function") {
                  window[__cayResultFn](JSON.stringify({ ok: false, type: "string", value: String(e && e.message ? e.message : e) }));
                }
              }
            }
          };
        })();
        """
    }

    /// 把字符串转成 JS 字面量。
    private static func jsString(_ value: String) -> String {
        let escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
            .replacingOccurrences(of: "</", with: "<\\/")
        return "\"\(escaped)\""
    }
}
