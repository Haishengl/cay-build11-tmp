import Foundation
import Network

#if DEBUG

/// 云端模拟器全量验证探针（仅 DEBUG 编译）。
/// 覆盖：规则语法、JSONPath 谓词、模板过滤器、加密、正文多页、段评 6 项、
/// cay.* JS API、cay.webview.open 登录弹窗与 DOM 导出。
nonisolated enum CayAuditProbe {

    private nonisolated(unsafe) static var listener: NWListener?
    private nonisolated(unsafe) static var port: UInt16 = 0

    @MainActor
    static func run() async {
        CayAutomation.record("audit-start", "true")
        startMockServer()
        guard port != 0 else {
            CayAutomation.record("audit-mock-server", "FAIL")
            return
        }
        CayAutomation.record("audit-mock-server", "127.0.0.1:\(port)")

        let base = "http://127.0.0.1:\(port)"
        let source = makeAuditSource(base: base)
        let runner = SourceRunner(source: source)
        let book = CayBook(id: "audit-book", name: "审计书", sourceId: "audit-source")
        let chapter = CayChapter(id: "audit-ch", title: "审计章")

        await auditRuleSyntax(runner)
        await auditJSSuite(runner)
        await auditContentNextUrl(runner, book: book, chapter: chapter)
        await auditComments(runner, book: book, chapter: chapter)
        await auditWebViewLoginDOM(runner, base: base)

        listener?.cancel()
        listener = nil
        CayAutomation.record("audit-done", "true")
    }

    // MARK: - 本地 HTTP 服务

    private static func startMockServer() {
        let params = NWParameters.tcp
        params.requiredInterfaceType = .loopback
        guard let l = try? NWListener(using: params, on: .any) else { return }
        l.newConnectionHandler = { conn in
            conn.start(queue: .global(qos: .userInitiated))
            conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, _, _ in
                let request = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                let path = request.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
                let (status, body, contentType) = response(for: path)
                let header = "HTTP/1.1 \(status)\r\nContent-Type: \(contentType)\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n"
                conn.send(content: (header + body).data(using: .utf8), completion: .contentProcessed { _ in
                    conn.cancel()
                })
            }
        }
        l.stateUpdateHandler = { state in
            if case .ready = state, let p = l.port {
                port = p.rawValue
            }
        }
        l.start(queue: .global(qos: .userInitiated))
        listener = l
        for _ in 0..<50 where port == 0 { Thread.sleep(forTimeInterval: 0.02) }
    }

    private static func response(for path: String) -> (String, String, String) {
        let json = "application/json; charset=utf-8"
        let html = "text/html; charset=utf-8"
        switch path {
        case "/next1":
            return ("200 OK", "<html><body><p>第一页段落一</p><p>第一页段落二</p><a href=\"/next2\">下一页</a></body></html>", html)
        case "/next2":
            return ("200 OK", "<html><body><p>第二页段落一</p><p>第二页段落二</p></body></html>", html)
        case "/comments/hot":
            return ("200 OK", "{\"code\":0,\"data\":[{\"id\":\"h1\",\"user\":\"热评用户\",\"content\":\"热评内容\",\"likes\":12,\"badge\":\"热\"}]}", json)
        case "/comments/chapter":
            return ("200 OK", "{\"code\":0,\"data\":[{\"id\":\"c1\",\"user\":\"本章说用户\",\"content\":\"本章说内容\",\"replyCount\":2}],\"hasMore\":false}", json)
        case "/comments/author":
            return ("200 OK", "{\"code\":0,\"data\":[{\"text\":\"作者说内容\",\"time\":\"2026-12-23 05:00\"}]}", json)
        case "/comments/counts":
            return ("200 OK", "{\"code\":0,\"data\":[{\"paragraph\":1,\"count\":3,\"hot\":true}]}", json)
        case "/comments/paragraph":
            return ("200 OK", "{\"code\":0,\"data\":[{\"id\":\"p1\",\"user\":\"段评用户\",\"content\":\"段评内容\",\"paragraph\":1}],\"hasMore\":false}", json)
        case "/comments/replies":
            return ("200 OK", "{\"code\":0,\"data\":[{\"id\":\"r1\",\"user\":\"回复用户\",\"content\":\"回复内容\",\"replyTo\":\"热评用户\"}],\"hasMore\":false}", json)
        case "/login":
            return ("200 OK", "<html><head><title>Cay Login DOM</title></head><body><h1 id=\"banner\">登录弹窗 DOM 探针</h1><script>document.cookie='cay_session=ok; path=/';</script></body></html>", html)
        default:
            return ("200 OK", "{\"ok\":true}", json)
        }
    }

    private static func makeAuditSource(base: String) -> BookSource {
        var src = BookSource(id: "audit-source", name: "审计源", baseUrl: base)
        src.cay = 1
        src.enabled = true
        let op = { (url: String) -> CayOperation in
            CayOperation(request: .text(url), list: CayRule.text("@json:$.data[*]"),
                         fields: [
                            "id": .text("@json:$.id"),
                            "user": .text("@json:$.user"),
                            "content": .text("@json:$.content"),
                            "likes": .text("@json:$.likes"),
                            "replyCount": .text("@json:$.replyCount"),
                            "badge": .text("@json:$.badge"),
                            "paragraph": .text("@json:$.paragraph"),
                            "count": .text("@json:$.count"),
                            "hot": .text("@json:$.hot"),
                            "replyTo": .text("@json:$.replyTo"),
                            "text": .text("@json:$.text"),
                            "time": .text("@json:$.time"),
                            "name": .text("@json:$.name")
                         ],
                         meta: ["hasMore": .text("@json:$.hasMore")])
        }
        src.comments = CommentSpec(
            paragraphCounts: op(base + "/comments/counts"),
            paragraphList: op(base + "/comments/paragraph"),
            replies: op(base + "/comments/replies"),
            hot: op(base + "/comments/hot"),
            chapter: op(base + "/comments/chapter"),
            authorNote: op(base + "/comments/author")
        )
        var content = CayContentOperation()
        content.request = .text(base + "/next1")
        content.text = .text("@css:p@text")
        content.nextUrl = "@css:a@href"
        src.content = content
        return src
    }

    // MARK: - 规则语法

    private static func auditRuleSyntax(_ runner: SourceRunner) async {
        let engine = RuleEngine(baseUrl: "http://127.0.0.1", ctx: [:], js: runner.js, variables: RuleVariables())
        let json = JSONValue.parse("{\"items\":[{\"id\":1,\"name\":\"A\"},{\"id\":2,\"name\":\"B\"},{\"id\":3,\"name\":\"C\"}]}")!
        let input = RuleInput.json(json)

        let checks: [(String, String, String)] = [
            ("jsonpath-predicate-gt", "@json:$.items[?(@.id>1)].name", "B\nC"),
            ("jsonpath-predicate-eq", "@json:$.items[?(@.name=='B')].id", "2"),
            ("inline-replace", "@put:v=abc123##b##X##", "aXc123"),
            ("template-filter-upper", "{{'abc'|upper}}", "ABC"),
            ("template-filter-add", "{{'3'|add:4}}", "7"),
            ("css-rule", "@css:p@text", ""),
            ("xpath-rule", "//p/text()", "")
        ]
        for (name, rule, expected) in checks where name != "css-rule" && name != "xpath-rule" {
            do {
                let value = try engine.evaluateString(rule, on: input)
                let ok = expected.isEmpty ? !value.text.isEmpty : value.text == expected
                CayAutomation.record("audit-\(name)", "\(ok ? "PASS" : "FAIL") got=\(value.text.prefix(80)) expected=\(expected)")
            } catch {
                CayAutomation.record("audit-\(name)", "FAIL err=\(error.localizedDescription)")
            }
        }
        do {
            _ = try engine.evaluateString("@put:token=abc123", on: input)
            let got = try engine.evaluateString("@get:token", on: input)
            CayAutomation.record("audit-put-get", got.text == "abc123" ? "PASS" : "FAIL got=\(got.text)")
        } catch {
            CayAutomation.record("audit-put-get", "FAIL err=\(error.localizedDescription)")
        }
        let cssVal = try? engine.evaluateString("@css:p@text", on: .html("<p>段落甲</p><p>段落乙</p>"))
        CayAutomation.record("audit-css-rule", cssVal?.text.contains("段落甲") == true ? "PASS" : "FAIL")
        let xpathVal = try? engine.evaluateString("//p/text()", on: .html("<p>路径甲</p>"))
        CayAutomation.record("audit-xpath-rule", xpathVal?.text.contains("路径甲") == true ? "PASS" : "FAIL")

        // 加密往返（通过 JS 宿主）
        let cryptoScript = """
        (function(){
          var key='0123456789abcdef';
          var enc=cay.crypto.aesEncrypt({mode:'gcm',key:key,input:'cay18-ok'});
          var dec=cay.crypto.aesDecrypt({mode:'gcm',key:key,input:enc,ivPrefix:true});
          var h224=cay.crypto.hmac('sha224',key,'cay18-ok');
          var h384=cay.crypto.hmac('sha384',key,'cay18-ok');
          return JSON.stringify({gcm:dec==='cay18-ok',h224:h224.length,h384:h384.length});
        })()
        """
        do {
            let out = try await runner.runWebScript(cryptoScript)
            CayAutomation.record("audit-crypto", out)
        } catch {
            CayAutomation.record("audit-crypto", "FAIL err=\(error.localizedDescription)")
        }
    }

    // MARK: - JS 桥全量 smoke

    private static func auditJSSuite(_ runner: SourceRunner) async {
        let script = """
        (function(){
          var checks = {};
          checks.base64 = cay.base64Encode('cay18') === 'Y2F5MTg';
          checks.md5 = cay.crypto.md5('cay18').length === 32;
          checks.sha256 = cay.crypto.sha256('cay18').length === 64;
          checks.encodeURI = cay.encodeURI('第一章 测试').indexOf('%E7%AC%AC') === 0;
          checks.getString = typeof cay.getString === 'function';
          checks.ajaxType = typeof cay.ajax === 'function';
          checks.webViewGetSource = typeof cay.webViewGetSource === 'function';
          checks.webviewOpen = typeof cay.webview.open === 'function';
          checks.store = typeof cay.store.set === 'function' && typeof cay.store.get === 'function';
          checks.toast = typeof cay.toast === 'function';
          checks.log = typeof cay.log === 'function';
          return JSON.stringify(checks);
        })()
        """
        do {
            let out = try await runner.runWebScript(script)
            CayAutomation.record("audit-js-api", out)
        } catch {
            CayAutomation.record("audit-js-api", "FAIL err=\(error.localizedDescription)")
        }
    }

    // MARK: - 正文多页

    private static func auditContentNextUrl(_ runner: SourceRunner, book: CayBook, chapter: CayChapter) async {
        do {
            let content = try await runner.content(book: book, chapter: chapter)
            let texts = content.paragraphs.compactMap { $0.text }
            let ok = texts.contains("第一页段落一") && texts.contains("第二页段落二")
            CayAutomation.record("audit-content-nextUrl", "\(ok ? "PASS" : "FAIL") paragraphs=\(texts.count) texts=\(texts)")
        } catch {
            CayAutomation.record("audit-content-nextUrl", "FAIL err=\(error.localizedDescription)")
        }
    }

    // MARK: - 段评 6 项

    private static func auditComments(_ runner: SourceRunner, book: CayBook, chapter: CayChapter) async {
        do {
            let hot = try await runner.commentHot(book: book, chapter: chapter)
            CayAutomation.record("audit-comment-hot", "\(hot.count > 0 ? "PASS" : "FAIL") count=\(hot.count) first=\(hot.first?.content ?? "")")
            let chapterPage = try await runner.commentChapterComments(book: book, chapter: chapter, page: 1)
            CayAutomation.record("audit-comment-chapter", "\(chapterPage.items.count > 0 ? "PASS" : "FAIL") count=\(chapterPage.items.count)")
            let note = try await runner.commentAuthorNote(book: book, chapter: chapter)
            CayAutomation.record("audit-comment-authorNote", "\(note != nil ? "PASS" : "FAIL") text=\(note?.text ?? "")")
            let counts = try await runner.commentParagraphCounts(book: book, chapter: chapter)
            CayAutomation.record("audit-comment-counts", "\(counts.count > 0 ? "PASS" : "FAIL") count=\(counts.count)")
            let paragraph = try await runner.commentParagraphList(book: book, chapter: chapter, paragraph: 1, paragraphKey: nil, page: 1, cursor: "")
            CayAutomation.record("audit-comment-paragraph", "\(paragraph.items.count > 0 ? "PASS" : "FAIL") count=\(paragraph.items.count)")
            if let first = hot.first {
                let replies = try await runner.commentReplies(book: book, chapter: chapter, comment: first)
                CayAutomation.record("audit-comment-replies", "\(replies.items.count > 0 ? "PASS" : "FAIL") count=\(replies.items.count) first=\(replies.items.first?.content ?? "")")
            } else {
                CayAutomation.record("audit-comment-replies", "FAIL no-parent-comment")
            }
        } catch {
            CayAutomation.record("audit-comments", "FAIL err=\(error.localizedDescription)")
        }
    }

    // MARK: - 登录弹窗与 DOM

    private static func auditWebViewLoginDOM(_ runner: SourceRunner, base: String) async {
        CayAutomation.record("audit-webview-before", "true")
        CayAutomation.dumpReport()
        let script = """
        (function(){
          var r = cay.webview.open({url:'\(base)/login', title:'审计登录', until:{cookie:{names:['cay_session']}}});
          return JSON.stringify({url:r.url, cookies:r.cookies, domLen:(r.html||'').length, hasBanner:(r.html||'').indexOf('登录弹窗 DOM 探针')>=0});
        })()
        """
        do {
            let out = try await runner.runWebScript(script)
            CayAutomation.record("audit-webview-open-dom", out)
        } catch {
            CayAutomation.record("audit-webview-open-dom", "FAIL err=\(error.localizedDescription)")
        }
    }
}

#endif
