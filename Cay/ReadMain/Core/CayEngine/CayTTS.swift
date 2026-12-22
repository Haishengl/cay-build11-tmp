import Foundation
import JavaScriptCore
import CryptoKit

// MARK: - Cay TTS（cay 朗读规则 .cav）
//
// 从 Cay 朗读实现中提取的引擎部分：朗读源模型 + 请求构造器。
// 命名规范：cay 短名。

// MARK: - 朗读错误

nonisolated enum ReadAloudError: LocalizedError {
    case badRule(String)
    case noSource

    var errorDescription: String? {
        switch self {
        case .badRule(let m): return m
        case .noSource: return "没有配置朗读源"
        }
    }
}

nonisolated enum TtsImportError: LocalizedError {
    case invalid(String)
    case empty

    var errorDescription: String? {
        switch self {
        case .invalid(let m): return m
        case .empty: return "没有可导入的朗读源"
        }
    }
}

nonisolated struct TtsSource: Codable, Identifiable, Equatable {
    
    var cay: Int?
    var id: String
    var name: String
    
    var url: String
    
    var contentType: String?
    
    var concurrentRate: Int?
    
    var enabledCookieJar: Bool?
    
    var header: [String: String]?
    
    var loginCheckJs: String?
    
    var jsLib: String?
    
    var loginUi: String?
    
    var values: [String: String]?
    var enabled: Bool?

    var isEnabled: Bool { enabled ?? true }

    
    func value(_ key: String) -> String? { values?[key] }

    
    
    
    
    static func decodeList(_ data: Data, requireProtocol: Bool = true) throws -> [TtsSource] {
        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        } catch {
            throw TtsImportError.invalid("不是合法的 JSON 结构")
        }
        var rawList: [[String: Any]]
        if let dict = object as? [String: Any] {
            if let array = dict["sources"] as? [[String: Any]] {
                rawList = array
            } else {
                rawList = [dict]
            }
        } else if let array = object as? [[String: Any]] {
            rawList = array
        } else {
            throw TtsImportError.invalid("顶层必须是对象或数组")
        }
        guard !rawList.isEmpty else { throw TtsImportError.empty }

        var result: [TtsSource] = []
        for (offset, raw) in rawList.enumerated() {
            let index = offset + 1
            if requireProtocol {
                guard let cay = raw["cay"] as? Int, cay == 1 else {
                    throw TtsImportError.invalid("第 \(index) 条不是 Cay TTS 源（缺少或不等于 cay: 1）")
                }
            }
            guard let name = raw["name"] as? String, !name.trimmingCharacters(in: .whitespaces).isEmpty else {
                throw TtsImportError.invalid("第 \(index) 条缺少 name")
            }
            guard let url = raw["url"] as? String, !url.trimmingCharacters(in: .whitespaces).isEmpty else {
                throw TtsImportError.invalid("第 \(index) 条缺少 url")
            }
            // id 常见为数字，字符串/NSNumber 都兼容
            var identifier: String = ""
            if let s = raw["id"] as? String {
                identifier = s
            } else if let n = raw["id"] as? NSNumber {
                identifier = n.stringValue
            }
            if identifier.trimmingCharacters(in: .whitespaces).isEmpty {
                identifier = "tts-" + name
            }
            // concurrentRate 可能是数字或字符串（如 "1500"）
            let rate: Int?
            if let n = raw["concurrentRate"] as? Int {
                rate = n
            } else if let s = raw["concurrentRate"] as? String {
                rate = Int(s.trimmingCharacters(in: .whitespaces))
            } else if let n = raw["concurrentRate"] as? NSNumber {
                rate = n.intValue
            } else {
                rate = nil
            }
            result.append(TtsSource(
                cay: 1,
                id: identifier,
                name: name,
                url: url,
                contentType: raw["contentType"] as? String,
                concurrentRate: rate,
                enabledCookieJar: raw["enabledCookieJar"] as? Bool,
                header: (raw["header"] as? [String: Any])?.compactMapValues { $0 as? String },
                loginCheckJs: raw["loginCheckJs"] as? String,
                jsLib: raw["jsLib"] as? String,
                loginUi: raw["loginUi"] as? String,
                values: (raw["values"] as? [String: Any])?.compactMapValues { $0 as? String },
                enabled: raw["enabled"] as? Bool
            ))
        }
        return result
    }
}


nonisolated struct TtsRequestPlan {
    var url: String
    var method: String
    var headers: [String: String]
    var body: Data?
    var webSocketConfig: [String: Any]?
}








nonisolated enum TtsUrlBuilder {

    static func build(source: TtsSource, text: String, speed: Int) throws -> TtsRequestPlan {
        var raw = source.url.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.hasPrefix("@js:") {
            let script = String(raw.dropFirst(4))
            raw = try evaluateJS(script: script, source: source, text: text, speed: speed)
        }
        if raw.hasPrefix("cayws:") {
            let payload = String(raw.dropFirst(6))
            guard let data = Data(base64Encoded: payload),
                  let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                throw ReadAloudError.badRule("cay.webSocket 配置解析失败")
            }
            return TtsRequestPlan(url: "", method: "GET", headers: [:], body: nil,
                                  webSocketConfig: object)
        }
        let parts = splitConfig(raw)
        let urlPart = substituteURL(parts.url, source: source, text: text, speed: speed)

        var method = parts.config.method ?? "GET"
        var headers = source.header ?? [:]
        var body: Data? = nil
        var bodyIsJSON = false
        if let spec = parts.config.body {
            switch spec {
            case .raw(let template):
                body = substituteBody(template, source: source, text: text, speed: speed)
                    .data(using: .utf8)
            case .json(let object):
                let replaced = substituteJSONBody(object, source: source, text: text, speed: speed)
                body = try? JSONSerialization.data(withJSONObject: replaced)
                bodyIsJSON = true
            }
            if method == "GET" { method = "POST" }
        }
        for (key, value) in parts.config.headers ?? [:] { headers[key] = value }
        if body != nil, headers["Content-Type"] == nil {
            
            
            headers["Content-Type"] = bodyIsJSON ? "application/json" : "application/x-www-form-urlencoded"
        }
        return TtsRequestPlan(url: urlPart, method: method, headers: headers, body: body,
                              webSocketConfig: nil)
    }

    

    
    private enum BodySpec {
        case raw(String)
        case json(Any)
    }

    private struct Config {
        var method: String?
        var body: BodySpec?
        var headers: [String: String]?
    }

    
    
    
    
    private static func splitConfig(_ raw: String) -> (url: String, config: Config) {
        let characters = Array(raw)
        for index in characters.indices where characters[index] == "," {
            let suffix = String(characters[characters.index(after: index)...])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard suffix.hasPrefix("{") else { continue }
            guard let data = suffix.data(using: .utf8),
                  let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { continue }
            var config = Config()
            config.method = object["method"] as? String
            if let bodyString = object["body"] as? String {
                config.body = .raw(bodyString)
            } else if let bodyObject = object["body"] {
                config.body = .json(bodyObject)
            }
            config.headers = (object["headers"] as? [String: Any])?.compactMapValues { $0 as? String }
            let url = String(characters[..<index]).trimmingCharacters(in: .whitespacesAndNewlines)
            return (url, config)
        }
        return (raw, Config())
    }

    

    
    
    
    
    
    
    static func substituteURL(_ template: String, source: TtsSource, text: String, speed: Int) -> String {
        var out = template
        out = out.replacingOccurrences(of: "{{speakText}}", with: percentEncode(text))
        out = out.replacingOccurrences(of: "{{speakSpeed}}", with: String(speed))
        out = replaceRemainingExpressions(out, source: source, text: text, speed: speed)
        return out
    }

    
    
    
    
    
    
    static func substituteBody(_ template: String, source: TtsSource, text: String, speed: Int) -> String {
        let isJSON = template.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("{")
        var out = template
        out = out.replacingOccurrences(of: "{{speakText}}",
                                       with: isJSON ? jsonStringLiteral(text) : text)
        out = out.replacingOccurrences(of: "{{speakSpeed}}", with: String(speed))
        out = replaceRemainingExpressions(out, source: source, text: text, speed: speed)
        return out
    }

    
    static func substituteJSONBody(_ object: Any, source: TtsSource, text: String, speed: Int) -> Any {
        if let dict = object as? [String: Any] {
            var result: [String: Any] = [:]
            for (key, value) in dict {
                result[key] = substituteJSONBody(value, source: source, text: text, speed: speed)
            }
            return result
        }
        if let array = object as? [Any] {
            return array.map { substituteJSONBody($0, source: source, text: text, speed: speed) }
        }
        if let string = object as? String {
            var replaced = string.replacingOccurrences(of: "{{speakText}}", with: text)
            replaced = replaced.replacingOccurrences(of: "{{speakSpeed}}", with: String(speed))
            return replaceRemainingExpressions(replaced, source: source, text: text, speed: speed)
        }
        return object
    }

    
    private static func replaceRemainingExpressions(_ template: String,
                                                   source: TtsSource,
                                                   text: String,
                                                   speed: Int) -> String {
        guard template.contains("{{") else { return template }
        let pattern = "\\{\\{(.+?)\\}\\}"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return template }
        let ns = template as NSString
        var result = template
        let matches = regex.matches(in: template, range: NSRange(location: 0, length: ns.length))
        for match in matches.reversed() {
            guard match.numberOfRanges == 2 else { continue }
            let expression = ns.substring(with: match.range(at: 1))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !expression.isEmpty else { continue }
            guard let value = try? evaluateJS(script: expression, source: source, text: text, speed: speed),
                  !value.isEmpty else { continue }
            let range = NSRange(location: match.range.location, length: match.range.length)
            result = (result as NSString).replacingCharacters(in: range, with: value)
        }
        return result
    }

    

    
    static func percentEncode(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    
    static func jsonStringLiteral(_ value: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: [value], options: []),
              let text = String(data: data, encoding: .utf8) else { return value }
        guard let open = text.firstIndex(of: "\""), let close = text.lastIndex(of: "\""), open < close else { return value }
        return String(text[text.index(after: open)..<close])
    }

    

    
    
    
    /// TTS JS 桥的同步 HTTP（JS block 无法 await，用信号量包一层）
    private static func syncHTTPBody(_ url: String) -> String {
        let box = HTTPResultBox()
        let sem = DispatchSemaphore(value: 0)
        Task.detached {
            do {
                box.response = try await HTTPClient.shared.perform(
                    urlString: url, method: "GET", headers: [:], body: nil,
                    charset: nil, useCache: false, timeout: 10)
            } catch { box.failure = error }
            sem.signal()
        }
        _ = sem.wait(timeout: .now() + 12)
        return box.response?.body ?? ""
    }

    static func evaluateJS(script: String, source: TtsSource, text: String, speed: Int) throws -> String {
        guard let context = JSContext() else { throw ReadAloudError.badRule("无法创建 JS 上下文") }
        var exceptionMessage: String?
        context.exceptionHandler = { _, error in
            exceptionMessage = error?.toString() ?? "未知异常"
        }

        
        if let lib = source.jsLib, !lib.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            context.evaluateScript(lib, withSourceURL: URL(string: "cay-tts://jslib"))
            if let exceptionMessage { throw ReadAloudError.badRule("jsLib 执行失败：\(exceptionMessage)") }
        }

        context.setObject(text, forKeyedSubscript: "speakText" as NSString)
        context.setObject(speed, forKeyedSubscript: "speakSpeed" as NSString)

        let values = source.values ?? [:]
        if let sourceObject = JSValue(newObjectIn: context) {
            let getLoginInfoMap: @convention(block) () -> JSValue = {
                let map = JSValue(newObjectIn: context)!
                for (key, value) in values { map.setObject(value as Any, forKeyedSubscript: key as NSString) }
                return map
            }
            sourceObject.setObject(getLoginInfoMap, forKeyedSubscript: "getLoginInfoMap" as NSString)
            context.setObject(sourceObject, forKeyedSubscript: "source" as NSString)
        }
        let logBlock: @convention(block) (String) -> Void = { message in
            CayLog.info("tts", message)
        }
        let encodeURIBlock: @convention(block) (String) -> String = { value in
            var allowed = CharacterSet.alphanumerics
            allowed.insert(charactersIn: "-._*")
            var encoded = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
            encoded = encoded.replacingOccurrences(of: "%20", with: "+")
            return encoded
        }
        let encodeURIComponentBlock: @convention(block) (String) -> String = { value in
            var allowed = CharacterSet.alphanumerics
            allowed.insert(charactersIn: "-._")
            return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
        }
        let md5EncodeBlock: @convention(block) (String) -> String = { value in
            Insecure.MD5.hash(data: Data(value.utf8))
                .map { String(format: "%02x", $0) }.joined()
        }
        let sha1EncodeBlock: @convention(block) (String) -> String = { value in
            Insecure.SHA1.hash(data: Data(value.utf8))
                .map { String(format: "%02x", $0) }.joined()
        }
        let sha256EncodeBlock: @convention(block) (String) -> String = { value in
            SHA256.hash(data: Data(value.utf8))
                .map { String(format: "%02x", $0) }.joined()
        }
        let base64EncodeBlock: @convention(block) (String) -> String = { value in
            Data(value.utf8).base64EncodedString()
        }
        // 统一 cay.* 命名空间，函数名与语义保持不变
        let toastBlock: @convention(block) (String, Bool) -> Void = { msg, isLong in
            JSToastBridge.post(msg, isLong: isLong)
        }
        let longToastBlock: @convention(block) (String) -> Void = { msg in
            JSToastBridge.post(msg, isLong: true)
        }
        let base64DecodeBlock: @convention(block) (String) -> String = { value in
            var normalized = value.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            while normalized.count % 4 != 0 { normalized += "=" }
            guard let data = Data(base64Encoded: normalized) else { return "" }
            return String(data: data, encoding: .utf8) ?? ""
        }
        let hexEncodeBlock: @convention(block) (String) -> String = { value in
            Data(value.utf8).map { String(format: "%02X", $0) }.joined()
        }
        let hexDecodeBlock: @convention(block) (String) -> String = { hex in
            var bytes: [UInt8] = []; var i = hex.startIndex
            while i < hex.endIndex {
                let j = hex.index(i, offsetBy: 2, limitedBy: hex.endIndex) ?? hex.endIndex
                if let b = UInt8(hex[i..<j], radix: 16) { bytes.append(b) }
                i = j
            }
            return String(data: Data(bytes), encoding: .utf8) ?? ""
        }
        let clearTtsCacheBlock: @convention(block) () -> Void = {
            NotificationCenter.default.post(name: Notification.Name("CayClearTTSCache"), object: nil)
        }
        let ajaxBlock: @convention(block) (String) -> String = { url in
            Self.syncHTTPBody(url)
        }
        let headerMapBlock: @convention(block) () -> JSValue = {
            let map = JSValue(newObjectIn: context)!
            for (k, v) in (source.header ?? [:]) { map.setObject(v, forKeyedSubscript: k as NSString) }
            return map
        }
        if let cayObject = JSValue(newObjectIn: context) {
            cayObject.setObject(logBlock, forKeyedSubscript: "log" as NSString)
            cayObject.setObject(md5EncodeBlock, forKeyedSubscript: "md5Encode" as NSString)
            cayObject.setObject(sha1EncodeBlock, forKeyedSubscript: "sha1Encode" as NSString)
            cayObject.setObject(sha256EncodeBlock, forKeyedSubscript: "sha256Encode" as NSString)
            cayObject.setObject(base64EncodeBlock, forKeyedSubscript: "base64Encode" as NSString)
            cayObject.setObject(base64DecodeBlock, forKeyedSubscript: "base64Decode" as NSString)
            cayObject.setObject(encodeURIComponentBlock, forKeyedSubscript: "encodeURIComponent" as NSString)
            cayObject.setObject(encodeURIBlock, forKeyedSubscript: "encodeURI" as NSString)
            cayObject.setObject(toastBlock, forKeyedSubscript: "toast" as NSString)
            cayObject.setObject(longToastBlock, forKeyedSubscript: "longToast" as NSString)
            cayObject.setObject(hexEncodeBlock, forKeyedSubscript: "hexEncode" as NSString)
            cayObject.setObject(hexDecodeBlock, forKeyedSubscript: "hexDecode" as NSString)
            cayObject.setObject(clearTtsCacheBlock, forKeyedSubscript: "clearTtsCache" as NSString)
            cayObject.setObject(ajaxBlock, forKeyedSubscript: "ajax" as NSString)
            cayObject.setObject(headerMapBlock, forKeyedSubscript: "getHeaderMap" as NSString)
            context.setObject(cayObject, forKeyedSubscript: "cay" as NSString)
        }

        let result = context.evaluateScript(script, withSourceURL: URL(string: "cay-tts://rule"))
        if let exceptionMessage { throw ReadAloudError.badRule("JS 规则执行失败：\(exceptionMessage)") }
        
        
        guard let value = result, !value.isUndefined, !value.isNull else {
            throw ReadAloudError.badRule("JS 规则没有返回 URL")
        }
        guard let text = value.toString(),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ReadAloudError.badRule("JS 规则没有返回 URL")
        }
        return text
    }
}
