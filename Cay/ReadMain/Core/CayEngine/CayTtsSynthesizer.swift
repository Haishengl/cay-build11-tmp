import Foundation
import JavaScriptCore
import CryptoKit

// MARK: - Cay 原生 HttpTTS 合成
//
// 替换旧 JVM `tts.synthesize` action：
// 用 CayTTS 构建请求计划 → Cay HTTPClient 发请求 → 校验状态码 / Content-Type / 空音频。
//
// 错误码沿用原实现约定（TTS_HTTP_STATUS / TTS_INVALID_CONTENT_TYPE / TTS_EMPTY_AUDIO），
// 以便上层 `HttpTtsSynthesizer.mapJvmError` 的映射逻辑保持不变。

/// TTS 同步 HTTP 结果（跨并发域传递）
private nonisolated final class TTSHTTPBox: @unchecked Sendable {
    var body: String?
    var status: Int?
    var headers: [String: String]?
}

/// loginCheckJs 执行期的可变状态（JS block 捕获）
private nonisolated final class TTSCheckState: @unchecked Sendable {
    var replacement: Data?
    var replacementContentType: String?
    var currentURL: String
    var currentBody: String
    var currentStatus: Int
    var currentHeaders: [String: String]
    init(url: String, body: String, status: Int, headers: [String: String]) {
        self.currentURL = url; self.currentBody = body
        self.currentStatus = status; self.currentHeaders = headers
    }
}

nonisolated enum CayTtsSynthesizer {

    /// 合成音频数据。
    static func synthesize(tts: HttpTts, speakText: String, speakSpeed: Int) async throws -> Data {
        let plan = try TtsUrlBuilder.build(
            source: caySource(from: tts), text: speakText, speed: speakSpeed
        )

        if let wsConfig = plan.webSocketConfig {
            let audio = try await CayTtsWebSocketSession.run(
                config: wsConfig, source: tts, speakText: speakText, speakSpeed: speakSpeed
            )
            let contentType = (wsConfig["contentType"] as? String) ?? "audio/mpeg"
            if let pattern = tts.contentType?.trimmingCharacters(in: .whitespacesAndNewlines),
               !pattern.isEmpty,
               let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
               regex.firstMatch(in: contentType, range: NSRange(location: 0, length: (contentType as NSString).length)) == nil {
                throw NSError(domain: "CayTts", code: -2,
                              userInfo: [NSLocalizedDescriptionKey: "TTS_INVALID_CONTENT_TYPE:\(contentType)"])
            }
            guard !audio.isEmpty else {
                throw NSError(domain: "CayTts", code: -4,
                              userInfo: [NSLocalizedDescriptionKey: "TTS_EMPTY_AUDIO"])
            }
            return audio
        }

        var headers = plan.headers
        if headers["User-Agent"] == nil {
            headers["User-Agent"] = HTTPClient.defaultUA
        }
        // 启用 Cookie 罐时带上该 TTS 站点的 Cookie
        if tts.enabledCookieJar == true, let url = URL(string: plan.url) {
            let cookie = CookieJar.shared.cookieString(for: url)
            if !cookie.isEmpty { headers["Cookie"] = cookie }
        }

        let (data, status, responseHeaders) = try await HTTPClient.shared.performData(
            urlString: plan.url,
            method: plan.method,
            headers: headers,
            body: plan.body,
            timeout: nil
        )

        // loginCheckJs：每次 HTTP 响应后执行，支持 setResponseBase64 替换音频数据
        var finalData = data
        if let checkJS = tts.loginCheckJs, !checkJS.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            finalData = Self.applyLoginCheck(
                checkJS, source: tts, data: data, status: status,
                headers: responseHeaders, url: plan.url, headersOut: &headers
            )
        }

        guard status >= 200, status < 300 else {
            throw NSError(
                domain: "CayTts", code: status,
                userInfo: [NSLocalizedDescriptionKey: "TTS_HTTP_STATUS:\(status)"]
            )
        }

        // Content-Type 校验（书源可用 contentType 正则自定义）
        let contentType = responseHeaders.first {
            $0.key.lowercased() == "content-type"
        }?.value ?? ""
        if let pattern = tts.contentType?.trimmingCharacters(in: .whitespacesAndNewlines),
           !pattern.isEmpty {
            let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
            let ns = contentType as NSString
            let matched = regex?.firstMatch(
                in: contentType,
                range: NSRange(location: 0, length: ns.length)
            ) != nil
            if !matched {
                throw NSError(
                    domain: "CayTts", code: -2,
                    userInfo: [NSLocalizedDescriptionKey: "TTS_INVALID_CONTENT_TYPE:\(contentType)"]
                )
            }
        } else if !contentType.isEmpty, !contentType.lowercased().contains("audio") {
            throw NSError(
                domain: "CayTts", code: -3,
                userInfo: [NSLocalizedDescriptionKey: "TTS_INVALID_CONTENT_TYPE:\(contentType)"]
            )
        }

        guard !finalData.isEmpty else {
            throw NSError(
                domain: "CayTts", code: -4,
                userInfo: [NSLocalizedDescriptionKey: "TTS_EMPTY_AUDIO"]
            )
        }
        return finalData
    }

    /// 执行 loginCheckJs，返回（可能被 setResponseBase64 替换的）音频数据
    private static func applyLoginCheck(_ script: String, source: HttpTts, data: Data, status: Int,
                                        headers: [String: String], url: String,
                                        headersOut: inout [String: String]) -> Data {
        guard let ctx = JSContext() else { return data }
        let state = TTSCheckState(url: url, body: String(data: data, encoding: .utf8) ?? "",
                                  status: status, headers: headers)
        var exception: String?
        ctx.exceptionHandler = { _, err in exception = err?.toString() ?? "未知异常" }

        // JS 侧 result 对象：取值来自全局变量，getResponse 更新全局变量后 result 自动读到新值
        let setup = """
        var ruleUrl = __ruleURL;
        var result = {
          code: function(){ return __code; },
          body: function(){ return { string: function(){ return __body; }, bytes: function(){ return __body; } }; },
          headers: function(){ return __headers; },
          header: function(n){ var k=String(n).toLowerCase(); for (var key in __headers){ if(key.toLowerCase()===k) return __headers[key]; } return ''; },
          toString: function(){ return __body; }
        };
        var cay = {
          setResponseBase64: function(b64,ct){ __setResponseBase64(String(b64||''),String(ct||'')); },
          getResponse: function(){ __getResponse(); return result; },
          initUrl: function(){ __initUrl(); },
          ajax: function(u){ return __ajax(String(u)); },
          ajaxTestAll: function(urls,t){ return __ajaxTestAll(urls||[], Number(t||3000)).map(function(r){
            return { callTime: function(){ return r[2]; }, code: function(){ return r[1]; },
                     body: function(){ return { string: function(){ return r[0]; } }; } };
          }); },
          toast: function(m){ __toast(typeof m==='string'?m:JSON.stringify(m)); },
          longToast: function(m){ __toast(typeof m==='string'?m:JSON.stringify(m)); },
          log: function(m){ __log(String(m)); },
          clearTtsCache: function(){ __clearCache(); },
          getHeaderMap: function(){ var h = __headers; h.putAll = function(m){ __putHeaderMap(m||{}); return h; }; return h; },
          base64Encode: function(s){ return __base64Encode(String(s)); },
          base64Decode: function(s){ return __base64Decode(String(s)); },
          hexEncode: function(s){ return __hexEncode(String(s)); },
          hexDecode: function(s){ return __hexDecode(String(s)); },
          md5Encode: function(s){ return __md5(String(s)); },
          encodeURI: function(s){ return encodeURI(String(s)); },
          decodeURI: function(s){ return decodeURI(String(s)); }
        };
        """
        ctx.evaluateScript(setup)

        // 同步 HTTP（JS block 无法 await）
        func syncHTTP(_ u: String, _ method: String, _ body: String?) -> (String, Int, [String: String]) {
            let sem = DispatchSemaphore(value: 0)
            let box = TTSHTTPBox()
            let reqBody = body?.data(using: .utf8)
            Task.detached {
                do {
                    let (d, st, h) = try await HTTPClient.shared.performData(
                        urlString: u, method: method, headers: [:], body: reqBody, timeout: nil)
                    box.body = String(data: d, encoding: .utf8) ?? ""
                    box.status = st; box.headers = h
                } catch { box.body = error.localizedDescription }
                sem.signal()
            }
            _ = sem.wait(timeout: .now() + 12)
            return (box.body ?? "", box.status ?? 0, box.headers ?? [:])
        }
        func setGlobals(_ b: String, _ st: Int, _ h: [String: String]) {
            ctx.setObject(st, forKeyedSubscript: "__code" as NSString)
            ctx.setObject(b, forKeyedSubscript: "__body" as NSString)
            let hd = JSValue(newObjectIn: ctx)!
            for (k, v) in h { hd.setObject(v, forKeyedSubscript: k as NSString) }
            ctx.setObject(hd, forKeyedSubscript: "__headers" as NSString)
        }
        setGlobals(state.currentBody, state.currentStatus, state.currentHeaders)

        let setResp: @convention(block) (String, String) -> Void = { b64, contentType in
            var norm = b64.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            while norm.count % 4 != 0 { norm += "=" }
            if let d = Data(base64Encoded: norm) {
                state.replacement = d
                state.replacementContentType = contentType.isEmpty ? nil : contentType
            }
        }
        let putHeaderMap: @convention(block) ([String: String]) -> Void = { added in
            for (k, v) in added { state.currentHeaders[k] = v }
            setGlobals(state.currentBody, state.currentStatus, state.currentHeaders)
        }
        let getResp: @convention(block) () -> Void = {
            let (b, st, h) = syncHTTP(state.currentURL, "GET", nil)
            state.currentBody = b; state.currentStatus = st; state.currentHeaders = h
            setGlobals(b, st, h)
        }
        let initUrl: @convention(block) () -> Void = {
            // 重新解析 URL 规则：loginInfo 变化后由调用方重建计划，这里发信号
            NotificationCenter.default.post(name: Notification.Name("CayTTSRebuildURL"), object: nil)
        }
        let ajax: @convention(block) (String) -> String = { u in syncHTTP(u, "GET", nil).0 }
        let ajaxTestAll: @convention(block) ([String], Int) -> JSValue = { urls, timeout in
            let arr = JSValue(newArrayIn: ctx)!
            for (i, u) in urls.enumerated() {
                let start = Date()
                let (b, st, _) = syncHTTP(u, "GET", nil)
                let ms = Int(Date().timeIntervalSince(start) * 1000)
                let row = JSValue(newArrayIn: ctx)!
                row.setValue(b, at: 0); row.setValue(st, at: 1); row.setValue(ms, at: 2)
                arr.setValue(row, at: i)
            }
            return arr
        }
        let toast: @convention(block) (String) -> Void = { msg in JSToastBridge.post(msg, isLong: false) }
        let log: @convention(block) (String) -> Void = { msg in CayLog.info("tts", msg) }
        let clearCache: @convention(block) () -> Void = {
            NotificationCenter.default.post(name: Notification.Name("CayClearTTSCache"), object: nil)
        }
        let b64enc: @convention(block) (String) -> String = { Data($0.utf8).base64EncodedString() }
        let b64dec: @convention(block) (String) -> String = {
            var n = $0.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            while n.count % 4 != 0 { n += "=" }
            guard let d = Data(base64Encoded: n) else { return "" }
            return String(data: d, encoding: .utf8) ?? ""
        }
        let md5: @convention(block) (String) -> String = {
            Insecure.MD5.hash(data: Data($0.utf8)).map { String(format: "%02x", $0) }.joined()
        }
        let hexEncode: @convention(block) (String) -> String = {
            Array(Data($0.utf8)).map { String(format: "%02x", $0) }.joined()
        }
        let hexDecode: @convention(block) (String) -> String = {
            var bytes: [UInt8] = []
            var i = $0.startIndex
            while i < $0.endIndex {
                let j = $0.index(i, offsetBy: 2, limitedBy: $0.endIndex) ?? $0.endIndex
                guard let b = UInt8($0[i..<j], radix: 16) else { return "" }
                bytes.append(b); i = j
            }
            return String(data: Data(bytes), encoding: .utf8) ?? ""
        }
        ctx.setObject(url as NSString, forKeyedSubscript: "__ruleURL" as NSString)
        ctx.setObject(putHeaderMap, forKeyedSubscript: "__putHeaderMap" as NSString)
        ctx.setObject(setResp, forKeyedSubscript: "__setResponseBase64" as NSString)
        ctx.setObject(getResp, forKeyedSubscript: "__getResponse" as NSString)
        ctx.setObject(initUrl, forKeyedSubscript: "__initUrl" as NSString)
        ctx.setObject(ajax, forKeyedSubscript: "__ajax" as NSString)
        ctx.setObject(ajaxTestAll, forKeyedSubscript: "__ajaxTestAll" as NSString)
        ctx.setObject(toast, forKeyedSubscript: "__toast" as NSString)
        ctx.setObject(log, forKeyedSubscript: "__log" as NSString)
        ctx.setObject(clearCache, forKeyedSubscript: "__clearCache" as NSString)
        ctx.setObject(b64enc, forKeyedSubscript: "__base64Encode" as NSString)
        ctx.setObject(b64dec, forKeyedSubscript: "__base64Decode" as NSString)
        ctx.setObject(md5, forKeyedSubscript: "__md5" as NSString)
        ctx.setObject(hexEncode, forKeyedSubscript: "__hexEncode" as NSString)
        ctx.setObject(hexDecode, forKeyedSubscript: "__hexDecode" as NSString)

        _ = ctx.evaluateScript(script, withSourceURL: URL(string: "cay-tts://loginCheck"))
        if exception != nil { return data }   // 执行失败保留原始音频
        if state.replacement != nil, let contentType = state.replacementContentType {
            state.currentHeaders["Content-Type"] = contentType
        }
        headersOut = state.currentHeaders
        return state.replacement ?? data
    }

    /// 把 App 内保存的 HttpTts 转成 Cay 引擎的 TtsSource。
    private static func caySource(from tts: HttpTts) -> TtsSource {
        // header 是 JSON 字符串
        var headers: [String: String]?
        if let raw = tts.header?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty,
           let data = raw.data(using: .utf8),
           let dict = try? JSONDecoder().decode([String: String].self, from: data) {
            headers = dict
        }
        return TtsSource(
            cay: 1,
            id: String(tts.numericId),
            name: tts.name,
            url: tts.url,
            contentType: tts.contentType,
            concurrentRate: nil,
            enabledCookieJar: tts.enabledCookieJar,
            header: headers,
            loginCheckJs: tts.loginCheckJs,
            jsLib: tts.jsLib,
            loginUi: tts.loginUi,
            values: nil,
            enabled: tts.enabled
        )
    }
}
