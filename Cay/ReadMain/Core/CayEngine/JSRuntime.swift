import Foundation
import CryptoKit
import JavaScriptCore
import SwiftSoup
import CommonCrypto
import Security
import UIKit
import WebKit







private nonisolated final class JSSourceBox: @unchecked Sendable {
    let source: BookSource
    init(_ source: BookSource) { self.source = source }
}

nonisolated final class JSRuntime: JSEvaluating {
    // 当前解析内容：getString / getElement 的默认读取源
    private var pendingContent: JSONValue? = nil
    private var pendingBaseURL: String = ""
    private var pendingResponse: HTTPResponse? = nil

    let context: JSContext
    private let queue = DispatchQueue(label: "cay.js.runtime")
    private var source: BookSource
    private var store: SourceStore
    private var loginValues: [String: JSONValue] = [:]
    private var optionValues: [String: JSONValue] = [:]
    var logHandler: ((String) -> Void)?
    
    
    var traceEnabled = false
    private var traceSeq = 0
    
    
    private var pendingException: JSValue?

    init(source: BookSource, store: SourceStore) {
        self.source = source
        self.store = store
        self.context = JSContext()!
        queue.setSpecific(key: Self.queueMarker, value: 1)
        setup()
    }

    func update(source: BookSource, store: SourceStore) {
        self.source = source
        self.store = store
        setup()
    }

    func setLogin(_ values: [String: JSONValue]) { loginValues = values }
    func setOptions(_ values: [String: JSONValue]) { optionValues = values }

    var storeSnapshot: [String: JSONValue] { store.snapshot() }

    

    private func setup() {
        pendingException = nil
        pendingContent = nil
        pendingBaseURL = ""
        pendingResponse = nil
        context.exceptionHandler = { [weak self] _, exception in
            guard let self, let exception else { return }
            self.pendingException = exception
            
            if !self.traceEnabled, let message = exception.toString() {
                NSLog("[CayJS] %@", message)
            }
        }
        installHost()
        
        armSandbox()
        context.evaluateScript(Self.prelude)
        if let script = source.script, !script.isEmpty {
            armSandbox()
            context.evaluateScript(script)
        }
    }

    private func installHost() {
        let ctx = context
        let host: @convention(block) (String, String) -> String = { [weak self] name, argsJSON in
            guard let self else { return "null" }
            let args = (JSONValue.parse(argsJSON)?.arrayValue) ?? []
            do {
                
                try self.checkTimeout("调用")
                let value = try self.handleHostCall(name: name, args: args)
                return JSONValue.stringify(value) ?? "null"
            } catch {
                let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                ctx.exception = JSValue(newErrorFromMessage: message, in: ctx)
                return "null"
            }
        }
        context.setObject(unsafeBitCast(host, to: AnyObject.self), forKeyedSubscript: "__cayHost" as NSString)
    }

    

    private func handleHostCall(name: String, args: [JSONValue]) throws -> JSONValue {
        func arg(_ index: Int) -> JSONValue { index < args.count ? args[index] : .null }

        switch name {
        case "cay.http.request":
            let opts = arg(0).objectValue ?? [:]
            return try performHTTP(opts: opts)

        case "cay.log":
            let message = arg(1).text
            let level = arg(0).text.lowercased()
            switch level {
            case "warn": CayLog.warn("script", "\(source.name)：\(message)")
            case "error": CayLog.error("script", "\(source.name)：\(message)")
            case "debug": CayLog.debug("script", "\(source.name)：\(message)")
            default: CayLog.info("script", "\(source.name)：\(message)")
            }
            CayDebugCapture.shared.recordJSLog("[\(level.uppercased())] \(message)")
            logHandler?(message)
            return .null

        case "cay.rule.eval":
            let inputArg = arg(0)
            let input = inputArg.isNull ? (pendingContent ?? .null) : inputArg
            let rule = arg(1).text
            let base = pendingBaseURL.isEmpty ? source.baseUrl : pendingBaseURL
            let engine = RuleEngine(baseUrl: base, ctx: [:], js: nil, allowJS: false)
            return try engine.evaluateString(rule, on: .json(input))

        case "cay.html.select":
            let html = arg(0).text
            let selector = arg(1).text
            let attr = arg(2).text.isEmpty ? "text" : arg(2).text
            return try selectHTML(html: html, selector: selector, attr: attr)

        case "cay.native.getElement":
            let html = pendingContent?.text ?? ""
            let selector = arg(0).text
            return try selectHTML(html: html, selector: selector, attr: "element")

        case "cay.store.get":
            return store.get(arg(0).text) ?? .null

        case "cay.store.set":
            store.set(arg(0).text, arg(1))
            return .null

        case "cay.store.remove":
            store.remove(arg(0).text)
            return .null

        case "cay.cookie.get":
            
            return .string(CookieJar.shared.scopedCookieString(for: arg(0).text, sourceBaseURL: source.baseUrl))

        case "cay.cookie.set":
            CookieJar.shared.set(arg(1).text, for: arg(0).text)
            return .null

        case "cay.cookie.remove":
            CookieJar.shared.remove(for: arg(0).text)
            return .null

        case "cay.webview.open":
            return try presentWebView(opts: arg(0))

        case "cay.encoding.base64Encode":
            return .string(Data(arg(0).text.utf8).base64EncodedString())

        case "cay.encoding.base64Decode":
            let text = arg(0).text
            var normalized = text.replacingOccurrences(of: "-", with: "+")
                .replacingOccurrences(of: "_", with: "/")
            while normalized.count % 4 != 0 { normalized += "=" }
            guard let data = Data(base64Encoded: normalized),
                  let decoded = String(data: data, encoding: .utf8) else {
                throw RuleError.evaluation("Base64 解码失败")
            }
            return .string(decoded)

        case "cay.encoding.hexEncode":
            return .string(arg(0).text.utf8.map { String(format: "%02x", $0) }.joined())

        case "cay.encoding.hexDecode":
            let hex = arg(0).text
            var bytes: [UInt8] = []
            var index = hex.startIndex
            while index < hex.endIndex {
                let next = hex.index(index, offsetBy: 2, limitedBy: hex.endIndex) ?? hex.endIndex
                guard let byte = UInt8(hex[index..<next], radix: 16) else {
                    throw RuleError.evaluation("Hex 解码失败")
                }
                bytes.append(byte)
                index = next
            }
            return .string(String(data: Data(bytes), encoding: .utf8) ?? "")

        case "cay.crypto.digest":
            let algo = arg(0).text.lowercased()
            return .string(try Crypto.digest(algo, arg(1).text))

        case "cay.crypto.hmac":
            let algo = arg(0).text.lowercased()
            return .string(try Crypto.hmac(algo, key: arg(1).text, text: arg(2).text))

        case "cay.crypto.aes":
            let op = arg(0).text
            return .string(try Crypto.aes(op: op, options: arg(1).objectValue ?? [:]))

        case "cay.json.isJson":
            return .bool((try? JSONSerialization.jsonObject(with: Data(arg(0).text.utf8),
                                                             options: [.fragmentsAllowed])) != nil)

        case "cay.json.toString":
            guard let obj = try? JSONSerialization.jsonObject(with: Data(arg(0).text.utf8),
                                                             options: [.fragmentsAllowed]) else {
                return .null
            }
            guard let out = try? JSONSerialization.data(withJSONObject: obj,
                                                        options: [.sortedKeys, .fragmentsAllowed]) else {
                return .null
            }
            return .string(String(data: out, encoding: .utf8) ?? "")

        case "cay.json.parse":
            guard let obj = try? JSONSerialization.jsonObject(with: Data(arg(0).text.utf8),
                                                             options: [.fragmentsAllowed]) else {
                return .null
            }
            return JSONValue.from(obj)

        case "cay.bytes.toBytes":
            return .array(Array(arg(0).text.utf8).map { .number(Double($0)) })

        case "cay.bytes.toStr":
            let bytes = (arg(0).arrayValue ?? []).compactMap { v -> UInt8? in
                if case .number(let n) = v { return UInt8(exactly: n) }
                return nil
            }
            let code = arg(1).text.isEmpty ? "utf-8" : arg(1).text.lowercased()
            let data = Data(bytes)
            if code == "gbk" || code == "gb2312" || code == "gb18030" {
                if let s = Crypto.decodeGBK(data) { return .string(s) }
                return .null
            }
            return .string(String(data: data, encoding: .utf8) ?? "")

        case "cay.time.format":
            return .string(Crypto.formatTimestamp(arg(0), format: arg(1).text))

        case "cay.unicode.enc":
            var out = ""
            for scalar in arg(0).text.unicodeScalars {
                out += String(format: "\\u%04x", scalar.value)
            }
            return .string(out)

        case "cay.unicode.dec":
            guard let decoded = Crypto.decodeUnicodeEscapes(arg(0).text) else { return .null }
            return .string(decoded)

        case "cay.string.toGBK":
            guard let data = Crypto.encodeGBK(arg(0).text) else { return .null }
            return .string(data.map { String(format: "%02X", $0) }.joined())

        case "cay.string.toUTF8":
            
            let hex = arg(0).text
            var bytes: [UInt8] = []
            var buf = ""
            for ch in hex {
                buf.append(ch)
                if buf.count == 2, let b = UInt8(buf, radix: 16) { bytes.append(b); buf = "" }
            }
            guard let s = Crypto.decodeGBK(Data(bytes)) else { return .null }
            return .string(s)

        case "cay.encoding.base64ToBytes":
            let text = arg(0).text
            var normalized = text.replacingOccurrences(of: "-", with: "+")
                .replacingOccurrences(of: "_", with: "/")
            while normalized.count % 4 != 0 { normalized += "=" }
            guard let data = Data(base64Encoded: normalized) else { return .null }
            return .array(data.map { .number(Double($0)) })

        case "cay.source.info":
            return .object(["id": .string(source.id), "name": .string(source.name),
                            "baseUrl": .string(source.baseUrl)])

        case "cay.source.login":
            return .object(loginValues)

        case "cay.source.options":
            return .object(optionValues)

        // ===== 编码 / 摘要 / 基础工具 =====
        case "cay.native.base64Encode":
            let raw = Data(arg(0).text.utf8)
            let flags = arg(1).intValue ?? 0
            var encoded = raw.base64EncodedString()
            if flags & 2 != 0 { encoded = encoded.replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_") }
            if flags & 1 == 0 { encoded = encoded.replacingOccurrences(of: "=", with: "") }
            return .string(encoded)

        case "cay.native.hexDecodeToString":
            let hex = arg(0).text
            var bytes: [UInt8] = []; var i = hex.startIndex
            while i < hex.endIndex {
                let j = hex.index(i, offsetBy: 2, limitedBy: hex.endIndex) ?? hex.endIndex
                guard let b = UInt8(hex[i..<j], radix: 16) else { throw RuleError.evaluation("Hex 解码失败") }
                bytes.append(b); i = j
            }
            return .string(String(data: Data(bytes), encoding: .utf8) ?? "")

        case "cay.native.digestBase64":
            let algo = arg(0).text.lowercased()
            let hex = try Crypto.digest(algo, arg(1).text)
            var bytes: [UInt8] = []; var i = hex.startIndex
            while i < hex.endIndex {
                let j = hex.index(i, offsetBy: 2, limitedBy: hex.endIndex) ?? hex.endIndex
                if let b = UInt8(hex[i..<j], radix: 16) { bytes.append(b) }
                i = j
            }
            return .string(Data(bytes).base64EncodedString())

        case "cay.native.hmacBase64":
            let algo = arg(0).text.lowercased()
            let hex = try Crypto.hmac(algo, key: arg(1).text, text: arg(2).text)
            var bytes: [UInt8] = []; var i = hex.startIndex
            while i < hex.endIndex {
                let j = hex.index(i, offsetBy: 2, limitedBy: hex.endIndex) ?? hex.endIndex
                if let b = UInt8(hex[i..<j], radix: 16) { bytes.append(b) }
                i = j
            }
            return .string(Data(bytes).base64EncodedString())

        case "cay.native.timeFormatUTC":
            let t = arg(0).text
            let fmt = arg(1).text
            let sh = arg(2).intValue ?? 0
            guard var sec = Double(t) else { return .null }
            if sec > 10_000_000_000 { sec /= 1000 }
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = TimeZone(secondsFromGMT: sh * 3600) ?? TimeZone(identifier: "UTC")!
            f.dateFormat = fmt.isEmpty ? "yyyy-MM-dd HH:mm:ss" : fmt
            return .string(f.string(from: Date(timeIntervalSince1970: sec)))

        case "cay.native.htmlFormat":
            let html = arg(0).text
            do {
                let doc = try SwiftSoup.parseBodyFragment(html)
                return .string(try doc.text())
            } catch { return .string(html) }

        case "cay.native.androidId":
            let id = UIDevice.current.identifierForVendor?.uuidString.replacingOccurrences(of: "-", with: "") ?? ""
            return .string(id)

        case "cay.native.getWebViewUA":
            let ua = WKWebView().value(forKey: "userAgent") as? String
                ?? "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15"
            return .string(ua)

        case "cay.native.t2s", "cay.native.s2t":
            let text = arg(0).text
            guard !text.isEmpty else { return .string(text) }
            let mutable = NSMutableString(string: text) as CFMutableString
            let transform = name == "cay.native.t2s" ? "Traditional-Simplified" : "Simplified-Traditional"
            CFStringTransform(mutable, nil, transform as CFString, false)
            return .string(mutable as String)

        case "cay.native.toURL":
            let url = arg(0).text
            let base = arg(1).text
            let resolved = base.isEmpty ? url : (URL(string: url, relativeTo: URL(string: base))?.absoluteString ?? url)
            return .object(["href": .string(resolved), "host": .string(URL(string: resolved)?.host ?? ""),
                            "path": .string(URL(string: resolved)?.path ?? "")])

        // ===== 规则解析 API =====
        case "cay.native.getStringList":
            let rule = arg(0).text
            let inputArg = arg(1)
            let input = inputArg.isNull ? (pendingContent ?? .null) : inputArg
            let base = pendingBaseURL.isEmpty ? source.baseUrl : pendingBaseURL
            let engine = RuleEngine(baseUrl: base, ctx: [:], js: nil, allowJS: false)
            let value = try engine.evaluateString(rule, on: .json(input))
            return .array(value.arrayValue ?? (value.text.isEmpty ? [] : [value]))

        case "cay.native.setContent":
            // 设置当前 JS 上下文的解析内容：后续 getString/getElement 不带 content 时使用
            let content = arg(0)
            let base = arg(1).text
            pendingContent = content
            if !base.isEmpty { pendingBaseURL = base }
            return .bool(true)

        case "cay.native.getElements":
            let rule = arg(0).text
            let html = pendingContent?.text ?? ""
            return try selectHTML(html: html, selector: rule, attr: "element")

        // ===== UI / 交互 API =====
        case "cay.native.toast":
            let msg = arg(0).text
            let isLong = arg(1).boolValue ?? false
            let type = arg(2).text.isEmpty ? nil : arg(2).text
            JSToastBridge.post(msg, isLong: isLong, type: type)
            return .bool(true)

        case "cay.native.copyText":
            UIPasteboard.general.string = arg(0).text
            return .bool(true)

        case "cay.native.open":
            let name = arg(0).text
            let url = arg(1).text.isEmpty ? nil : arg(1).text
            let title = arg(2).text.isEmpty ? nil : arg(2).text
            let origin = arg(3).text.isEmpty ? nil : arg(3).text
            let lower = name.lowercased()
            if lower == "url" || lower == "bookinfo" {
                JSOpenBridge.post(name: lower, url: url, title: title, origin: origin,
                                  sourceKey: source.id, presentationContext: .automatic)
                return .object(["opened": .bool(url != nil), "name": arg(0), "url": arg(1)])
            }
            let known = ["login", "explore", "search", "rss", "sort"].contains(lower)
            if known {
                JSOpenBridge.post(name: name, url: url, title: title, origin: origin,
                                  sourceKey: source.id, presentationContext: .automatic)
                return .object(["opened": .bool(true), "name": arg(0), "url": arg(1)])
            }
            if let url, !url.isEmpty {
                JSOpenBridge.post(name: "url", url: url, title: title, origin: origin,
                                  sourceKey: source.id, presentationContext: .automatic)
                return .object(["opened": .bool(true), "name": arg(0), "url": arg(1)])
            }
            return .object(["opened": .bool(false), "name": arg(0), "url": arg(1)])

        case "cay.native.showPhoto":
            let src = arg(0).text
            guard !src.isEmpty else { return .object(["photo": arg(0), "opened": .bool(false)]) }
            let photoSourceKey = source.id
            Task { @MainActor in
                CayPhotoViewerController.shared.show(url: src, sourceKey: photoSourceKey)
            }
            return .object(["photo": arg(0), "opened": .bool(true)])

        case "cay.native.startBrowser", "cay.native.startBrowserAwait":
            let request = JSBrowserRequest(
                url: arg(0).text,
                title: arg(1).text,
                html: arg(2).text.isEmpty ? nil : arg(2).text,
                refetchAfterSuccess: name == "cay.native.startBrowserAwait" ? (arg(3).boolValue ?? false) : true,
                source: source,
                sourceKey: source.id,
                presentationContext: .automatic)
            if name == "cay.native.startBrowserAwait" {
                guard let result = SourceVerificationCoordinator.shared.presentBrowserAwait(request) else {
                    return .object(["body": .string(""), "code": .number(0)])
                }
                if !result.cookieHeader.isEmpty {
                    CookieJar.shared.set(result.cookieHeader, for: result.url)
                }
                return .object(["body": .string(result.body), "code": .number(200), "url": .string(result.url)])
            }
            SourceVerificationCoordinator.shared.presentBrowserSideEffect(request)
            return .bool(true)

        case "cay.native.getVerificationCode":
            let imageURL = arg(0).text
            guard !imageURL.isEmpty else { return .string("") }
            let verificationSource = source
            let verificationBase = source.baseUrl
            let resolvedImage = HTTPClient.shared.resolve(imageURL, baseUrl: verificationBase)
            let preloaded = try? CayEngineHost.awaitRunner {
                await SourceVerificationCoordinator.fetchVerificationImageData(
                    rawUrl: imageURL, resolvedUrl: resolvedImage,
                    source: verificationSource, baseUrl: verificationBase)
            }
            return .string(SourceVerificationCoordinator.shared.requestVerificationCode(
                imageUrl: resolvedImage,
                preloadedImageData: preloaded, source: verificationSource, baseUrl: verificationBase))

        case "cay.native.upLoginData":
            let raw = arg(0).text
            guard !raw.isEmpty else { return .bool(false) }
            let loginStore = SourceStore(sourceId: source.id)
            if let parsed = JSONValue.parse(raw), let object = parsed.objectValue {
                if let header = object["loginHeader"]?.text, !header.isEmpty {
                    loginStore.set("loginHeader", .string(header))
                } else {
                    loginStore.set("loginHeader", .string(raw))
                }
                if let headers = object["loginHeaders"] {
                    loginStore.set("loginHeaders", headers)
                } else {
                    loginStore.set("loginHeaders", .object(object))
                }
            } else {
                loginStore.set("loginHeader", .string(raw))
                loginStore.remove("loginHeaders")
            }
            let sourceKey = source.id
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: Notification.Name("JSBridgeLoginUpdated"),
                                                object: nil, userInfo: ["sourceKey": sourceKey])
            }
            return .bool(true)

        case "cay.native.reLoginView":
            let deltaUp = arg(0).boolValue ?? false
            let sourceKey = source.id
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: Notification.Name("JSBridgeReLoginView"),
                                                object: nil,
                                                userInfo: ["sourceKey": sourceKey, "deltaUp": deltaUp])
            }
            JSOpenBridge.post(name: "login", url: nil, title: nil, origin: nil,
                              sourceKey: sourceKey, presentationContext: .automatic,
                              deltaUp: deltaUp)
            return .bool(true)

        case "cay.native.refresh":
            let op = arg(0).text
            let notification: String
            switch op {
            case "info": notification = "JSBridge_refreshBookInfo"
            case "toc": notification = "JSBridge_refreshBookToc"
            case "content": notification = "JSBridge_refreshContent"
            case "explore": notification = "JSBridgeRefreshExplore"
            case "tocUrl": notification = "JSBridge_refreshTocUrl"
            case "book": notification = "JSBridge_reGetBook"
            default: return .bool(false)
            }
            let sourceKey = source.id
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: Notification.Name(notification),
                                                object: nil, userInfo: ["sourceKey": sourceKey])
            }
            return .bool(true)

        case "cay.native.clearTtsCache":
            HttpTtsAudioCache.shared.clear()
            return .bool(true)

        case "cay.native.sleep":
            let ms = min(max(arg(0).intValue ?? 0, 0), 10_000)
            if ms > 0 { Thread.sleep(forTimeInterval: Double(ms) / 1000.0) }
            return .null

        case "cay.native.getThemeMode":
            let dark = SystemAppearanceDispatcher.latestIsDark.value
            return .string(dark ? "dark" : "light")

        case "cay.native.unsupportedArchive":
            throw RuleError.evaluation("当前 Cay 引擎仅内置 ZIP 解压，不支持 \(arg(0).text) 压缩包直读")

        case "cay.native.legacyCrypto":
            let encrypting = arg(0).text == "encrypt"
            let text = arg(1).text
            let key = Data(arg(2).text.utf8)
            let iv = arg(3).text.isEmpty ? nil : Data(arg(3).text.utf8)
            let algorithm = arg(4).text.uppercased()
            let mode = algorithm.contains("ECB") ? "ECB" : "CBC"
            let algoName = algorithm.contains("3DES") ? "3DES"
                : (algorithm.contains("DES") ? "DES" : "AES")
            let spec = "\(algoName)/\(mode)/PKCS7Padding"
            let rawData: Data
            if encrypting {
                rawData = Data(text.utf8)
            } else if let hex = Crypto.hexData(text), !hex.isEmpty {
                rawData = hex
            } else if let b64 = Self.base64Data(text) {
                rawData = b64
            } else {
                rawData = Data(text.utf8)
            }
            let output = try Crypto.symmetric(op: encrypting ? "encrypt" : "decrypt",
                                              algorithm: spec, key: key, iv: iv, input: rawData)
            return .string(encrypting ? output.base64EncodedString()
                                      : (String(data: output, encoding: .utf8) ?? Crypto.decodeGBK(output) ?? ""))

        // ===== 文件 / 章节 API =====
        case "cay.native.deleteFile":
            let file = cayFilePath(arg(0).text)
            guard FileManager.default.fileExists(atPath: file.path) else { return .bool(false) }
            return .bool((try? FileManager.default.removeItem(at: file)) == nil)

        case "cay.native.readTxtFile":
            let file = cayFilePath(arg(0).text)
            guard let data = try? Data(contentsOf: file) else { return .string("") }
            if arg(1).text.isEmpty {
                return .string(String(data: data, encoding: .utf8) ?? Crypto.decodeGBK(data) ?? "")
            }
            return .string(String(data: data, encoding: .utf8) ?? "")

        case "cay.native.getTxtInFolder":
            let folder = cayFilePath(arg(0).text)
            guard let entries = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else {
                return .string("")
            }
            var contents: [String] = []
            for name in entries.sorted() {
                let file = folder.appendingPathComponent(name)
                guard let data = try? Data(contentsOf: file) else { continue }
                contents.append(String(data: data, encoding: .utf8) ?? Crypto.decodeGBK(data) ?? "")
            }
            try? FileManager.default.removeItem(at: folder)
            return .string(contents.joined(separator: "\n"))

        case "cay.native.getCookie":
            let tag = arg(0).text.isEmpty ? source.id : arg(0).text
            let raw = CookiePersistenceService.shared.getCookies(for: tag)
            let key = arg(1).text
            if key.isEmpty { return .string(raw) }
            for pair in raw.split(separator: ";") {
                let parts = pair.split(separator: "=", maxSplits: 1)
                if parts.count == 2, parts[0].trimmingCharacters(in: .whitespaces) == key {
                    return .string(String(parts[1]).trimmingCharacters(in: .whitespaces))
                }
            }
            return .string("")

        case "cay.native.toNumChapter":
            let raw = arg(0).text
            guard let range = raw.range(of: "第", range: raw.startIndex..<raw.endIndex),
                  let end = raw.range(of: "章", range: range.upperBound..<raw.endIndex) else {
                return .string(raw)
            }
            let middle = String(raw[range.upperBound..<end.lowerBound])
            let fullwidth = NSMutableString(string: middle) as CFMutableString
            CFStringTransform(fullwidth, nil, "Fullwidth-Halfwidth" as CFString, false)
            let half = (fullwidth as String).filter { !$0.isWhitespace }
            let number = Int(half) ?? Int(CayNumberText.arabic(fromChinese: half) ?? "") ?? -1
            return .string(String(raw[raw.startIndex..<range.lowerBound])
                          + "第" + String(number) + "章"
                          + String(raw[end.lowerBound...]))

        // ===== 网络 API =====
        case "cay.native.ajax":
            let url = arg(0).text
            let timeout = arg(1).intValue
            var opts: [String: JSONValue] = ["url": .string(url), "method": .string("GET")]
            if let t = timeout { opts["timeout"] = .number(Double(t)) }
            do {
                let r = try performHTTP(opts: opts)
                return .object((r.objectValue ?? [:]).merging(["callTime": .number(0)]) { _, new in new })
            } catch {
                return .object(["body": .string(error.localizedDescription), "code": .number(0),
                                "callTime": .number(-7), "message": .string(error.localizedDescription)])
            }

        case "cay.native.connect":
            let url = arg(0).text
            var headers: [String: JSONValue] = [:]
            if let h = arg(1).objectValue { headers = h }
            let timeout = arg(2).intValue
            var opts: [String: JSONValue] = ["url": .string(url), "method": .string("GET"), "headers": .object(headers)]
            if let t = timeout { opts["timeout"] = .number(Double(t)) }
            do {
                let r = try performHTTP(opts: opts)
                return .object((r.objectValue ?? [:]).merging(["code": .number(Double(r.objectValue?["status"]?.intValue ?? 200)), "callTime": .number(0)]) { old, _ in old })
            } catch {
                return .object(["body": .string(error.localizedDescription), "code": .number(0), "callTime": .number(-7)])
            }

        case "cay.native.ajaxAll", "cay.native.ajaxTestAll":
            let urls = (arg(0).arrayValue ?? []).map { $0.text }.filter { !$0.isEmpty }
            let isTest = name == "cay.native.ajaxTestAll"
            let timeout = isTest ? arg(1).intValue : nil
            let results: [JSONValue] = urls.map { u in
                var opts: [String: JSONValue] = ["url": .string(u), "method": .string("GET")]
                if let t = timeout { opts["timeout"] = .number(Double(t)) }
                let start = Date()
                do {
                    let r = try performHTTP(opts: opts)
                    let ms = Int(Date().timeIntervalSince(start) * 1000)
                    return .object((r.objectValue ?? [:]).merging(["code": .number(Double(r.objectValue?["status"]?.intValue ?? 200)), "callTime": .number(Double(ms))]) { old, _ in old })
                } catch {
                    // 错误码：-1 超时 -2 连接超时 -3 域名 -4 拒绝 -5 重置 -6 SSL -7 其它
                    let code: Double = -7
                    return .object(["body": .string(error.localizedDescription), "code": .number(code), "callTime": .number(code)])
                }
            }
            return .array(results)

        // ===== WebView / 配置 / 文件 / 搜索 =====
        case "cay.native.webView", "cay.native.webViewGetOverrideUrl", "cay.native.webViewGetSource":
            let isOverride = name == "cay.native.webViewGetOverrideUrl"
            let isSource = name == "cay.native.webViewGetSource"
            let html = arg(0).text.isEmpty ? nil : arg(0).text
            let url = arg(1).text
            let js = arg(2).text.isEmpty ? nil : arg(2).text
            let regex = (isOverride || isSource) ? arg(3).text : ""
            let cacheFirst = ((isOverride || isSource) ? arg(4).boolValue : arg(3).boolValue) ?? false
            let delay = (isOverride || isSource) ? (arg(5).intValue ?? 0) : 0
            guard let loaded = SyncWebViewBridge.executeWebView(
                url: url, html: html, headers: source.headers ?? [:], webJs: js,
                sourceRegex: isSource && !regex.isEmpty ? regex : nil,
                overrideUrlRegex: isOverride && !regex.isEmpty ? regex : nil,
                logPrefix: "[\(source.name)]", delayTime: delay,
                cacheFirst: cacheFirst, sourceUrl: source.baseUrl) else {
                return .object(["body": .string(""), "code": .number(0), "url": .string(url)])
            }
            if !loaded.cookieHeader.isEmpty {
                CookieJar.shared.set(loaded.cookieHeader, for: loaded.finalURL)
            }
            return .object([
                "body": .string(loaded.body),
                "code": .number(Double(loaded.statusCode)),
                "url": .string(loaded.finalURL),
                "headers": .object(loaded.responseHeaders.reduce(into: [String: JSONValue]()) { $0[$1.key] = JSONValue.string($1.value) })
            ])

        case "cay.native.getReadBookConfig", "cay.native.getReadBookConfigMap",
             "cay.native.getThemeConfig", "cay.native.getThemeConfigMap":
            let raw = CayPlatformIOHost.buildRuntimeConfigJson()
            let value = Self.jsonValue(from: raw)
            if name.hasSuffix("Map") { return value }
            return .string(raw ?? "")

        case "cay.native.searchBook":
            let key = arg(0).text
            let box = JSSourceBox(source)
            do {
                let books = try CayEngineHost.awaitRunner {
                    try await CaySourceBridge.makeRunner(box.source).search(key: key)
                }
                guard let data = try? JSONEncoder().encode(books),
                      let raw = String(data: data, encoding: .utf8) else { return .array([]) }
                return Self.jsonValue(from: raw)
            } catch {
                return .array([])
            }

        case "cay.native.addBook":
            let payload = arg(0).text
            guard !payload.isEmpty else { return .bool(false) }
            var candidates: [Data] = [Data(payload.utf8)]
            if let obj = JSONValue.parse(payload)?.objectValue,
               let nested = obj["book"] {
                candidates.append(Data((JSONValue.stringify(nested) ?? "").utf8))
                candidates.append((try? JSONSerialization.data(withJSONObject: nested.any)) ?? Data())
            }
            let book = candidates.compactMap { try? JSONDecoder().decode(Book.self, from: $0) }.first
            guard let book else { return .bool(false) }
            let added = (try? CayEngineHost.awaitRunner {
                await MainActor.run { BookService.shared.addBook(book) }
            }) ?? false
            if added {
                let sourceKey = source.id
                DispatchQueue.main.async {
                    NotificationCenter.default.post(name: Notification.Name("JSBridge_addBook"),
                                                    object: nil, userInfo: ["sourceKey": sourceKey])
                }
            }
            return .bool(added)

        case "cay.native.openVideoPlayer":
            JSOpenBridge.post(name: "video", url: arg(0).text, title: arg(1).text,
                              origin: source.id, sourceKey: source.id,
                              presentationContext: .automatic)
            return .bool(true)

        case "cay.native.getHeaderMap":
            return .object((source.headers ?? [:]).reduce(into: [String: JSONValue]()) { $0[$1.key] = .string($1.value) })

        case "cay.native.initUrl":
            return .string(source.baseUrl)

        case "cay.native.getResponse":
            guard let response = pendingResponse else {
                return .object(["body": .string(""), "code": .number(0)])
            }
            return .object([
                "body": .string(response.body),
                "status": .number(Double(response.status)),
                "code": .number(Double(response.status)),
                "url": .string(response.url),
                "headers": .object(response.headers.reduce(into: [String: JSONValue]()) { $0[$1.key] = .string($1.value) })
            ])

        case "cay.native.setResponseBase64":
            guard let b64 = arg(0).text as String?, !b64.isEmpty,
                  let data = Data(base64Encoded: b64),
                  let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
                return .bool(false)
            }
            guard pendingResponse != nil else { return .bool(false) }
            pendingResponse?.body = text
            return .bool(true)

        case "cay.native.webSocket":
            let config = arg(0)
            guard let object = config.objectValue else {
                throw RuleError.evaluation("cay.webSocket 需要配置对象")
            }
            let scheme = URL(string: object["url"]?.text ?? "")?.scheme?.lowercased()
            guard scheme == "ws" || scheme == "wss" else {
                throw RuleError.evaluation("cay.webSocket 配置缺少合法的 ws:// 或 wss:// url")
            }
            guard let json = JSONValue.stringify(config) else {
                throw RuleError.evaluation("cay.webSocket 配置序列化失败")
            }
            let encoded = Data(json.utf8).base64EncodedString()
            return .string("cayws:" + encoded)

        case "cay.native.importScript":
            let rawPath = arg(0).text
            if rawPath.lowercased().hasPrefix("http") {
                return .string(try cayCacheFile(rawPath, saveTime: 0))
            }
            let url = cayFilePath(rawPath)
            return .string((try? String(contentsOf: url, encoding: .utf8)) ?? "")

        case "cay.native.cacheFile":
            return .string(try cayCacheFile(arg(0).text, saveTime: arg(1).intValue ?? 0))

        case "cay.native.downloadFile":
            return .string(try cayDownloadFile(arg(0).text))

        case "cay.native.unArchive":
            let src = cayFilePath(arg(0).text)
            guard FileManager.default.fileExists(atPath: src.path) else { return .string("") }
            let dir = cayFilePath("archives/" + String((try? Crypto.digest("md5", src.lastPathComponent))?.prefix(16) ?? "default"))
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? ZipUtility.extractZip(from: src, to: dir)
            return .string(dir.path)

        case "cay.native.getArchiveString", "cay.native.getArchiveBytes":
            let raw = arg(0).text
            let innerPath = arg(1).text
            let archive: Data
            if raw.lowercased().hasPrefix("http") {
                let resolved = HTTPClient.shared.resolve(raw, baseUrl: source.baseUrl)
                let headers = source.headers ?? [:]
                let (data, _, _) = try CayEngineHost.awaitRunner {
                    try await HTTPClient.shared.performData(
                        urlString: resolved, method: "GET", headers: headers, body: nil,
                        timeout: nil)
                }
                archive = data
            } else if let hex = Crypto.hexData(raw) {
                archive = hex
            } else {
                archive = (try? Data(contentsOf: cayFilePath(raw))) ?? Data()
            }
            let temp = FileManager.default.temporaryDirectory
                .appendingPathComponent("cay-archive-" + UUID().uuidString + ".zip")
            try archive.write(to: temp)
            let out = FileManager.default.temporaryDirectory
                .appendingPathComponent("cay-archive-" + UUID().uuidString, isDirectory: true)
            defer {
                try? FileManager.default.removeItem(at: temp)
                try? FileManager.default.removeItem(at: out)
            }
            try ZipUtility.extractZip(from: temp, to: out)
            let sanitized = innerPath.replacingOccurrences(of: "..", with: "_")
            let data = (try? Data(contentsOf: out.appendingPathComponent(sanitized))) ?? Data()
            if name == "cay.native.getArchiveBytes" {
                return .array(data.map { .number(Double($0)) })
            }
            let charset = arg(2).text.lowercased()
            if charset == "gbk" || charset == "gb2312" || charset == "gb18030" {
                return .string(Crypto.decodeGBK(data) ?? "")
            }
            return .string(String(data: data, encoding: .utf8) ?? "")

        // ===== 高级加密对象 =====
        case "cay.native.symCrypt", "cay.native.asymCrypt", "cay.native.sign":
            let op = arg(0).text
            let algorithm = arg(1).text
            let keyBox = arg(2).objectValue ?? [:]
            let ivBox = arg(3)
            let inputValue = arg(4)
            let usePublicKey = arg(5).boolValue ?? true

            if name == "cay.native.symCrypt" {
                guard let key = Crypto.bytesData(keyBox["key"] ?? .null) else {
                    throw RuleError.evaluation("对称密钥格式错误")
                }
                var iv: Data?
                if case .null = ivBox {} else { iv = Crypto.bytesData(ivBox) }
                let decoded: Data
                if op.hasPrefix("decrypt"), case .string(let text) = inputValue {
                    if let hex = Crypto.hexData(text), !hex.isEmpty {
                        decoded = hex
                    } else if let b64 = Self.base64Data(text) {
                        decoded = b64
                    } else {
                        decoded = Data(text.utf8)
                    }
                } else {
                    guard let bytes = Crypto.bytesData(inputValue) else {
                        throw RuleError.evaluation("加密输入格式错误")
                    }
                    decoded = bytes
                }
                let encrypting = op.hasPrefix("encrypt")
                let result = try Crypto.symmetric(
                    op: encrypting ? "encrypt" : "decrypt",
                    algorithm: algorithm, key: key, iv: iv, input: decoded)
                if op == "encrypt" || op == "decrypt" {
                    return .array(result.map { .number(Double($0)) })
                }
                if op == "encryptStr" || op == "decryptStr" {
                    return .string(String(data: result, encoding: .utf8) ?? "")
                }
                return .string(result.base64EncodedString())
            }

            if name == "cay.native.asymCrypt" {
                let keyText = (usePublicKey ? keyBox["public"] : keyBox["private"])?.text ?? ""
                let key = try Crypto.rsaKey(keyText, isPrivate: !usePublicKey)
                let data = try Self.cryptoInputData(inputValue)
                let result = try Crypto.rsaTransform(key, data: data, encrypt: op.hasPrefix("encrypt"))
                if op == "encrypt" || op == "decrypt" {
                    return .array(result.map { .number(Double($0)) })
                }
                if op == "encryptStr" || op == "decryptStr" {
                    return .string(String(data: result, encoding: .utf8) ?? "")
                }
                return .string(result.base64EncodedString())
            }

            let privateKey = try Crypto.rsaKey(keyBox["private"]?.text ?? "", isPrivate: true)
            let publicKey = try Crypto.rsaKey(keyBox["public"]?.text ?? "", isPrivate: false)
            let data = try Self.cryptoInputData(inputValue)
            if op == "verify" {
                return .bool(try Crypto.rsaVerify(publicKey, data: data,
                                                 signature: Self.cryptoInputData(arg(6))))
            }
            let signature = try Crypto.rsaSign(privateKey, data: data)
            if op == "sign" { return .array(signature.map { .number(Double($0)) }) }
            return .string(signature.map { String(format: "%02x", $0) }.joined())

        default:
            throw RuleError.evaluation("未实现的宿主调用：\(name)")
        }
    }

    private static func jsonValue(from raw: String?) -> JSONValue {
        guard let raw, let data = raw.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) else { return .null }
        return JSONValue.from(obj)
    }

    private func cayFilePath(_ raw: String) -> URL {
        let root = CayStoragePaths.stateDirectory.appendingPathComponent("files", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        if raw.hasPrefix("/") { return URL(fileURLWithPath: raw) }
        return root.appendingPathComponent(raw)
    }

    private func cayDownloadFile(_ raw: String) throws -> String {
        let resolved = HTTPClient.shared.resolve(raw, baseUrl: source.baseUrl)
        let headers = source.headers ?? [:]
        let (data, status, _) = try CayEngineHost.awaitRunner {
            try await HTTPClient.shared.performData(
                urlString: resolved, method: "GET", headers: headers,
                body: nil, timeout: nil)
        }
        guard status == 200 || (200..<300).contains(status) else {
            throw RuleError.evaluation("下载失败：HTTP \(status)")
        }
        let name = (try? Crypto.digest("md5", raw).prefix(16)).map(String.init) ?? UUID().uuidString
        let ext = URL(string: resolved)?.pathExtension.isEmpty == false
            ? URL(string: resolved)!.pathExtension : "txt"
        let url = cayFilePath("downloads/\(name).\(ext)")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try data.write(to: url)
        return url.path
    }

    private func cayCacheFile(_ url: String, saveTime: Int) throws -> String {
        let name = (try? Crypto.digest("md5", url).prefix(16)).map(String.init) ?? UUID().uuidString
        let path = cayFilePath("cache/\(name).txt")
        if saveTime > 0,
           let attrs = try? FileManager.default.attributesOfItem(atPath: path.path),
           let modified = attrs[.modificationDate] as? Date,
           Date().timeIntervalSince(modified) < Double(saveTime),
           let cached = try? String(contentsOf: path, encoding: .utf8) {
            return cached
        }
        let downloaded = try cayDownloadFile(url)
        let text = (try? String(contentsOf: URL(fileURLWithPath: downloaded), encoding: .utf8)) ?? ""
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try text.write(to: path, atomically: true, encoding: .utf8)
        return text
    }

    private static func base64Data(_ text: String) -> Data? {
        var normalized = text.replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while normalized.count % 4 != 0 { normalized += "=" }
        return Data(base64Encoded: normalized)
    }

    private static func cryptoInputData(_ value: JSONValue) throws -> Data {
        if let bytes = Crypto.bytesData(value) { return bytes }
        throw RuleError.evaluation("加密输入格式错误")
    }

    private func selectHTML(html: String, selector: String, attr: String) throws -> JSONValue {
        do {
            let doc = html.contains("<html") ? try SwiftSoup.parse(html) : try SwiftSoup.parseBodyFragment(html)
            let elements = try doc.select(selector).array()
            let values = try elements.map {
                try RuleEngine.extractValue(from: $0, method: attr, baseUrl: source.baseUrl)
            }
            return .array(values.map { JSONValue.string($0) })
        } catch {
            throw RuleError.evaluation("CSS 选择失败：\(error.localizedDescription)")
        }
    }

    
    
    
    
    private func presentWebView(opts: JSONValue) throws -> JSONValue {
        guard let host = webViewHost else {
            throw RuleError.evaluation("当前环境不支持网页登录（无内置浏览器宿主）")
        }
        let options = try WebViewOpenOptions.parse(opts)
        CayLog.info("script", "[\(source.name)] 打开网页登录：\(options.url)"
                    + (options.hasUntilCookie ? "（等待 Cookie：\(options.untilCookieNames.joined(separator: ",")))" : ""))
        let result: (url: String, cookies: String, html: String)
        do {
            result = try host.presentLogin(
                url: options.url,
                title: options.title,
                untilCookie: options.hasUntilCookie ? (options.untilCookieURL ?? options.url, options.untilCookieNames) : nil)
        } catch {
            CayLog.error("script", "[\(source.name)] 网页登录失败：\(error.localizedDescription)")
            throw error
        }
        
        if !result.cookies.isEmpty {
            CookieJar.shared.set(result.cookies, for: result.url)
        }
        CayLog.info("script", "[\(source.name)] 网页登录结束：\(result.url)")
        return .object([
            "url": .string(result.url),
            "cookies": .string(result.cookies),
            "html": .string(result.html)
        ])
    }

    private func performHTTP(opts: [String: JSONValue]) throws -> JSONValue {
        let rawURL = opts["url"]?.text ?? ""
        guard !rawURL.isEmpty else { throw HTTPError.invalidURL(rawURL) }
        let (cleanURL, inline) = HTTPClient.splitInlineRequest(rawURL)
        let url = HTTPClient.shared.resolve(cleanURL, baseUrl: source.baseUrl)
        var method = (opts["method"]?.text ?? "GET").uppercased()
        var headerMap: [String: String] = [:]
        for (k, v) in opts["headers"]?.objectValue ?? [:] { headerMap[k] = v.text }
        var body = opts["body"]?.text
        var charset = opts["charset"]?.text
        var timeout = opts["timeout"]?.doubleValue
        if let inline {
            if let m = inline["method"] as? String { method = m.uppercased() }
            if let b = inline["body"] as? String { body = b }
            if let c = inline["charset"] as? String { charset = c }
            if let t = inline["timeout"] as? NSNumber { timeout = t.doubleValue }
            let hs = inline["headers"] as? [String: Any] ?? inline
            for (k, v) in hs {
                if let s = v as? String { headerMap[k] = s }
                else if let n = v as? NSNumber { headerMap[k] = n.stringValue }
            }
        }
        
        
        let effectiveTimeout = timeout.map { max($0, 1) } ?? max(RuntimeConfig.timeout, 5)

        
        for (k, v) in source.headers ?? [:] {
            if headerMap[k] == nil, !v.isEmpty, !v.contains("{{") { headerMap[k] = v }
        }

        let box = HTTPResultBox()
        let semaphore = DispatchSemaphore(value: 0)
        let requestHeaders = headerMap

        let task = Task.detached {
            do {
                let response = try await HTTPClient.shared.perform(
                    urlString: url, method: method, headers: requestHeaders,
                    body: body, charset: charset, useCache: false,
                    timeout: effectiveTimeout)
                box.response = response
            } catch {
                box.failure = error
            }
            semaphore.signal()
        }
        
        let waitResult = semaphore.wait(timeout: .now() + effectiveTimeout + 2)
        if waitResult == .timedOut {
            
            task.cancel()
            throw HTTPError.transport("请求超时（\(Int(effectiveTimeout))s）：\(url)")
        }
        if let failure = box.failure { throw failure }
        guard let response = box.response else { throw HTTPError.transport("请求失败：\(url)") }
        return .object([
            "status": .number(Double(response.status)),
            "url": .string(response.url),
            "headers": .object(response.headers.mapValues { JSONValue.string($0) }),
            "body": .string(response.body)
        ])
    }

    

    /// 在 JS 运行时队列上执行一段规则表达式（异步）。
    ///
    /// 供宿主层一次性 JS 计算使用；内部保证在串行队列上执行，与其它 JS 调用不并发。
    func evaluateRuleExpressionAsync(code: String, value: JSONValue, ctx: [String: Any]) async throws -> JSONValue {
        // 关键：必须在 queue.async 内调用「不带 queue.sync」的实现。
        // 原先这里调用 evaluateRuleExpression（内部 queue.sync 同一串行队列）→ 自锁死锁，
        // 导致 continuation 永不 resume、MCP 调用堆积，最终 App 被系统杀死。
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<JSONValue, Error>) in
            queue.async {
                do {
                    let result = try self.evaluateRuleExpressionOnQueue(code: code, value: value, ctx: ctx)
                    cont.resume(returning: result)
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }

    func evaluateRuleExpression(code: String, value: JSONValue, ctx: [String: Any]) throws -> JSONValue {
        // 重入保护：若当前线程已经持有本队列（JS 宿主回调里再次求值），
        // 直接执行，避免 queue.sync 撞上同一队列 → libdispatch 断言崩溃
        // （"dispatch_sync called on queue already owned by current thread" → SIGTRAP）。
        if DispatchQueue.getSpecific(key: Self.queueMarker) != nil {
            return try evaluateRuleExpressionOnQueue(code: code, value: value, ctx: ctx)
        }
        return try queue.sync {
            try evaluateRuleExpressionOnQueue(code: code, value: value, ctx: ctx)
        }
    }

    /// 标记「当前线程正运行在 cay.js.runtime 队列上」，用于检测同队列重入。
    private static let queueMarker = DispatchSpecificKey<UInt8>()

    /// 在 `queue` 已持有的前提下执行 JS 求值（不得自带 queue.sync）。
    private func evaluateRuleExpressionOnQueue(code: String, value: JSONValue, ctx: [String: Any]) throws -> JSONValue {
        if Self.containsAwaitKeyword(code) {
            throw RuleError.evaluation("""
            @js: 规则里不能写 await（它跑在同步函数中）。
            异步逻辑请写进书源顶层 script 的 async 函数，再用 call / parse 调用，例如：
              "script": "async function fetchIt(){ const r = await cay.http.get(url); return r.body; }"
              "content": { "parse": "fetchIt" }
            """)
        }
        guard let fn = context.objectForKeyedSubscript("__cayEvalRule"), !fn.isUndefined else {
            throw RuleError.evaluation("JS 环境未就绪")
        }
        let seq = nextTraceSeq()
        traceBegin(seq, code: code)
        let ctxValue = JSValue(object: ctx, in: context)
        let valueJS = JSValue(object: value.any, in: context)
        armSandbox()
        let result = fn.call(withArguments: [code, valueJS as Any, ctxValue as Any])
        do {
            try self.throwIfException(code: code)
        } catch {
            traceEnd(seq, error: error)
            throw error
        }

        if let result, result.objectForKeyedSubscript("then")?.isUndefined == false {
            traceEnd(seq, error: RuleError.evaluation("@js: 规则返回了 Promise"))
            throw RuleError.evaluation("""
            @js: 规则返回了 Promise，@js: 不会等它（拿到的会是空对象）。
            请去掉 .then(...) 直接返回数据，或把异步逻辑写进顶层 script 的 async 函数后用 call / parse 调用。
            """)
        }
        let output = JSONValue.from(result?.toObject())
        traceEnd(seq, value: output)
        return output
    }

    
    private static func containsAwaitKeyword(_ code: String) -> Bool {
        guard let regex = try? NSRegularExpression(pattern: "\\bawait\\b") else { return false }
        let range = NSRange(code.startIndex..., in: code)
        return regex.firstMatch(in: code, options: [], range: range) != nil
    }

    
    
    var callTimeout: TimeInterval = 30
    
    private var callDeadline: DispatchTime?

    
    private func remainingSeconds() -> TimeInterval {
        guard let deadline = callDeadline else { return .greatestFiniteMagnitude }
        let now = DispatchTime.now().uptimeNanoseconds
        let end = deadline.uptimeNanoseconds
        if now >= end { return -1 }
        return TimeInterval(end - now) / 1_000_000_000
    }

    
    private func checkTimeout(_ what: String) throws {
        let left = remainingSeconds()
        guard left < 0 else { return }
        throw RuleError.evaluation("""
        脚本\(what)超时（上限 \(Int(callTimeout)) 秒）。\
        若是分页循环，请加上结束条件与页数上限，不要靠调大 timeout 掩盖死循环。
        """)
    }

    
    
    
    
    private static let maxComputeSeconds: TimeInterval = 30

    
    
    
    private func armSandbox() {
        let budget: TimeInterval
        if callDeadline == nil {
            budget = min(callTimeout, Self.maxComputeSeconds)
        } else {
            budget = min(max(remainingSeconds(), 1), Self.maxComputeSeconds)
        }
        JSSandbox.arm(context, seconds: budget)
    }

    
    weak var webViewHost: WebViewHost?

    
    
    
    func callFunctionAsync(_ name: String, ctx: [String: Any], parse: Bool = false,
                           response: HTTPResponse? = nil) async throws -> JSONValue {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<JSONValue, Error>) in
            queue.async {
                do {
                    let result = try self.callFunctionSync(name: name, ctx: ctx, parse: parse, response: response)
                    cont.resume(returning: result)
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }

    /// 同步调用书源 script 里定义的函数（供同步回调场景使用）。
    ///
    /// 注意：这里刻意**不**切到 `cay.js.runtime` 队列。
    /// 该入口由 WebView 桥接在主线程回调中触发，而 JS 队列上的求值可能反过来
    /// 等主线程（`cay.native.webView` → MainActor → 同步回 JS），
    /// 若此处再 `queue.sync` 就会形成主线程 ↔ JS 队列互锁。
    func callFunctionSyncPublic(_ name: String, ctx: [String: Any], parse: Bool = false,
                                response: HTTPResponse? = nil) throws -> JSONValue {
        try callFunctionSync(name: name, ctx: ctx, parse: parse, response: response)
    }

    private func callFunctionSync(name: String, ctx: [String: Any], parse: Bool, response: HTTPResponse?) throws -> JSONValue {
        pendingResponse = response
        callDeadline = DispatchTime.now() + .nanoseconds(Int(callTimeout * 1_000_000_000))
        defer { callDeadline = nil }
        guard let fn = context.objectForKeyedSubscript(name), !fn.isUndefined else {
            context.exception = nil
            throw RuleError.evaluation("脚本函数不存在：\(name)")
        }
        var args: [Any] = []
        let ctxValue = JSValue(object: ctx, in: context)
        if parse {
            args.append(JSValue(object: response?.toJSON() ?? [:], in: context) as Any)
            args.append(ctxValue as Any)
        } else {
            args.append(ctxValue as Any)
        }
        let seq = nextTraceSeq()
        traceBegin(seq, label: "函数 \(name)()")
        
        
        context.exception = nil
        pendingException = nil
        armSandbox()
        let result = fn.call(withArguments: args)
        do {
            try self.throwIfException()
        } catch {
            let wrapped = RuleError.evaluation("函数 \(name) 执行出错：\(error.localizedDescription)")
            traceEnd(seq, error: wrapped)
            throw wrapped
        }
        let output = try self.resolvedValue(result)
        traceEnd(seq, value: output)
        return output
    }

    private func throwIfException(code: String? = nil) throws {
        if let exception = context.exception ?? pendingException {
            context.exception = nil
            pendingException = nil
            let raw = exception.objectForKeyedSubscript("message")?.toString()
                ?? exception.toString() ?? "脚本执行失败"
            
            let message = JSSandbox.isTerminationMessage(raw)
                ? "脚本执行超时（疑似死循环），已被强制终止。单次允许 \(Int(callTimeout)) 秒，请给循环加上结束条件与页数上限，不要靠调大 timeout 掩盖死循环。"
                : raw
            throw RuleError.evaluation(locate(message, exception: exception, code: code))
        }
    }

    
    
    private func locate(_ message: String, exception: JSValue, code: String?) -> String {
        guard let code, !code.isEmpty else { return message }
        let lines = code.components(separatedBy: "\n")
        let raw = exception.objectForKeyedSubscript("line")?.toInt32() ?? 0
        guard raw > 0 else { return message }
        let line = max(1, Int(raw) - 1)
        guard line <= lines.count else { return "\(message)（脚本共 \(lines.count) 行）" }
        let source = lines[line - 1].trimmingCharacters(in: .whitespaces)
        let shown = source.isEmpty ? "（空行）" : CayLog.snippet(source, limit: 60)
        return "第 \(line)/\(lines.count) 行：\(message) ｜ 源码：\(shown)"
    }

    

    private func nextTraceSeq() -> Int {
        traceSeq += 1
        return traceSeq
    }

    private func emit(_ text: String) {
        logHandler?(text)
    }

    private func traceBegin(_ seq: Int, code: String) {
        guard traceEnabled else { return }
        let lines = code.components(separatedBy: "\n")
        
        let head = lines
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty } ?? ""
        emit("[js] ▸#\(seq) \(lines.count) 行 · \(CayLog.snippet(head, limit: 60))")
    }

    private func traceBegin(_ seq: Int, label: String) {
        guard traceEnabled else { return }
        emit("[js] ▸#\(seq) \(label)")
    }

    private func traceEnd(_ seq: Int, value: JSONValue) {
        guard traceEnabled else { return }
        emit("[js] ✔#\(seq) → \(Self.summary(value))")
    }

    private func traceEnd(_ seq: Int, error: Error) {
        guard traceEnabled else { return }
        emit("[js] ✘#\(seq) \(error.localizedDescription)")
    }

    
    static func summary(_ value: JSONValue) -> String {
        switch value {
        case .null:
            return "空（null / undefined）"
        case .bool(let flag):
            return flag ? "true" : "false"
        case .number(let number):
            guard number.isFinite else { return "\(number)" }
            return number == number.rounded() && abs(number) < 1e15 ? String(Int(number)) : String(number)
        case .string(let text):
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                return text.isEmpty ? "空字符串 \"\"" : "空白字符串（\(text.count) 字）"
            }
            let flat = trimmed.replacingOccurrences(of: "\n", with: " ")
            let shown = flat.count > 36 ? String(flat.prefix(36)) + "…" : flat
            return "\"\(shown)\"（\(trimmed.count) 字）"
        case .array(let items):
            if items.isEmpty { return "空数组 []" }
            let head = items.first.map { summary($0) } ?? ""
            return "[\(items.count) 项] 首项 \(head)"
        case .object(let object):
            if object.isEmpty { return "空对象 {}" }
            let keys = object.keys.sorted().prefix(6).joined(separator: "、")
            return "{\(object.count) 字段：\(keys)}"
        }
    }

    
    private func resolvedValue(_ value: JSValue?) throws -> JSONValue {
        guard let value else { return .null }
        let isThenable = value.objectForKeyedSubscript("then")?.isUndefined == false
        guard isThenable else { return JSONValue.from(value.toObject()) }

        var settled = false
        var resultValue: JSValue?
        var errorMessage: String?

        let onFulfilled: @convention(block) (JSValue?) -> Void = { v in
            settled = true
            resultValue = v
        }
        let onRejected: @convention(block) (JSValue?) -> Void = { e in
            settled = true
            errorMessage = e?.objectForKeyedSubscript("message")?.toString() ?? e?.toString() ?? "脚本 Promise 失败"
        }
        _ = value.invokeMethod("then", withArguments: [
            unsafeBitCast(onFulfilled, to: AnyObject.self),
            unsafeBitCast(onRejected, to: AnyObject.self)
        ])

        
        
        
        var spins = 0
        while !settled {
            try checkTimeout("等待结果")
            
            armSandbox()
            _ = context.evaluateScript("0")
            if settled { break }
            spins += 1
            usleep(2000)
        }
        if let errorMessage { throw RuleError.evaluation(errorMessage) }
        guard settled else { throw RuleError.evaluation("脚本执行超时") }
        try throwIfException()
        return JSONValue.from(resultValue?.toObject())
    }

    

    static let prelude = """
    "use strict";
    (function () {
        const host = function (name) {
            if (typeof name !== "string" || name.indexOf("cay.") !== 0) {
                throw new Error("非法宿主调用名，必须以 cay. 开头：" + String(name));
            }
            const args = Array.prototype.slice.call(arguments, 1);
            return JSON.parse(__cayHost(name, JSON.stringify(args)));
        };
        const byteValue = function (v) {
            if (v === undefined || v === null) return null;
            if (Array.isArray(v) || ArrayBuffer.isView(v)) return Array.prototype.slice.call(v);
            return v;
        };
        const format = (args) => args.map((a) => {
            if (typeof a === "string") return a;
            if (a instanceof Error) return a.name + ": " + a.message;
            try { return JSON.stringify(a); } catch (e) { return String(a); }
        }).join(" ");
        // StrResponse：把宿主返回的 JSON 包装成带 body()/code()/... 方法的对象
        const wrapResponse = function (r) {
            if (!r || typeof r !== "object") return { body: function () { return String(r || ""); }, code: function () { return 0; }, callTime: function () { return -7; }, headers: function () { return {}; }, message: function () { return ""; }, raw: function () { return r; }, toString: function () { return String(r || ""); } };
            return {
                body: function () { return r.body === undefined ? "" : r.body; },
                code: function () { return r.code !== undefined ? r.code : (r.status !== undefined ? r.status : 0); },
                message: function () { return r.message === undefined ? "" : r.message; },
                headers: function () { return r.headers || {}; },
                raw: function () { return r.raw === undefined ? r : r.raw; },
                callTime: function () { return r.callTime === undefined ? 0 : r.callTime; },
                toString: function () { return r.body === undefined ? "" : String(r.body); }
            };
        };
        const http = {
            async request(opts) {
                if (typeof opts === "string") opts = { url: opts };
                const body = opts.body;
                if (body !== undefined && body !== null && typeof body !== "string") {
                    opts = Object.assign({}, opts, { body: JSON.stringify(body) });
                }
                return host("cay.http.request", opts);
            },
            async get(url, opts) { return http.request(Object.assign({}, opts || {}, { url: url, method: "GET" })); },
            async post(url, body, opts) { return http.request(Object.assign({}, opts || {}, { url: url, method: "POST", body: body })); },
            async json(url, opts) {
                const res = await http.request(Object.assign({}, opts || {}, { url: url }));
                return JSON.parse(res.body);
            }
        };
        const cookies = {
            get: function (u) { return host("cay.cookie.get", u); },
            set: function (u, c) { host("cay.cookie.set", u, c); },
            remove: function (u) { host("cay.cookie.remove", u); }
        };
        const encoding = {
            base64Encode: function (s) { return host("cay.encoding.base64Encode", String(s)); },
            base64Decode: function (s) { return host("cay.encoding.base64Decode", String(s)); },
            base64DecodeToBytes: function (s) { return host("cay.encoding.base64ToBytes", String(s)); },
            hexEncode: function (t) { return host("cay.encoding.hexEncode", String(t)); },
            hexDecode: function (t) { return host("cay.encoding.hexDecode", String(t)); },
            urlEncode: function (t) { return encodeURIComponent(String(t)); }
        };
        const crypto = {
            md5: function (t) { return host("cay.crypto.digest", "md5", String(t)); },
            sha1: function (t) { return host("cay.crypto.digest", "sha1", String(t)); },
            sha224: function (t) { return host("cay.crypto.digest", "sha224", String(t)); },
            sha256: function (t) { return host("cay.crypto.digest", "sha256", String(t)); },
            sha384: function (t) { return host("cay.crypto.digest", "sha384", String(t)); },
            sha512: function (t) { return host("cay.crypto.digest", "sha512", String(t)); },
            hmac: function (a, k, t) { return host("cay.crypto.hmac", a, String(k), String(t)); },
            aesEncrypt: function (opts) { return host("cay.crypto.aes", "encrypt", opts); },
            aesDecrypt: function (opts) { return host("cay.crypto.aes", "decrypt", opts); }
        };
        const cay = {
            // ===== 统一 cay.* 命名空间，函数名与语义保持不变 =====
            http: http,
            cookies: cookies,
            encoding: encoding,
            crypto: crypto,
            store: {
                get: function (k) { return host("cay.store.get", String(k)); },
                set: function (k, v) { return host("cay.store.set", String(k), v); },
                remove: function (k) { return host("cay.store.remove", String(k)); }
            },
            // --- 书源/搜索控制 ---
            searchBook: function (key, scope) { return host("cay.native.searchBook", String(key), scope === undefined ? null : String(scope)); },
            addBook: function (bookUrl) { return host("cay.native.addBook", String(bookUrl)); },
            get: function (a, b, c) {
                if (arguments.length <= 1) return host("cay.store.get", String(a));
                return http.request({ url: String(a), method: "GET", headers: b || null, timeout: c });
            },
            post: function (url, body, headers, timeout) { return http.request({ url: String(url), method: "POST", body: body, headers: headers || null, timeout: timeout }); },
            head: function (url, headers, timeout) { return http.request({ url: String(url), method: "HEAD", headers: headers || null, timeout: timeout }); },
            put: function (key, value) { return host("cay.store.set", String(key), value); },
            remove: function (key) { return host("cay.store.remove", String(key)); },
            // --- UI 交互 ---
            open: function (name, url, title, origin) { return host("cay.native.open", String(name), url || null, title || null, origin || null); },
            openUrl: function (url) { return host("cay.native.open", "url", String(url), null, null); },
            showPhoto: function (src) { return host("cay.native.showPhoto", String(src)); },
            showBrowser: function (url, html, preloadJs, config) { return host("cay.webview.open", { url: String(url), html: html || null, js: preloadJs || null, config: config || null, title: (config && config.title) || null, until: (config && config.until) || null }); },
            webview: {
                open: function (opts) { return host("cay.webview.open", opts); }
            },
            startBrowser: function (url, title, html) { return host("cay.native.startBrowser", String(url), String(title), html || null); },
            startBrowserAwait: function (url, title, refetchAfterSuccess, html) { return wrapResponse(host("cay.native.startBrowserAwait", String(url), String(title), !!refetchAfterSuccess, html || null)); },
            copyText: function (text) { return host("cay.native.copyText", String(text)); },
            getCookie: function (tag, key) { return host("cay.native.getCookie", String(tag === undefined ? "" : tag), key === undefined ? "" : String(key)); },
            getVerificationCode: function (imageUrl) { return host("cay.native.getVerificationCode", String(imageUrl)); },
            toast: function (msg, type) { host("cay.native.toast", typeof msg === "string" ? msg : format([msg]), false, type == null ? null : String(type)); },
            longToast: function (msg, type) { host("cay.native.toast", typeof msg === "string" ? msg : format([msg]), true, type == null ? null : String(type)); },
            log: function () { host("cay.log", "info", format(Array.prototype.slice.call(arguments))); },
            logType: function (v) { host("cay.log", typeof v, format([v])); },
            // --- 登录/刷新控制 ---
            upLoginData: function (data) { return host("cay.native.upLoginData", data || null); },
            reLoginView: function (deltaUp) { return host("cay.native.reLoginView", !!deltaUp); },
            refreshBookInfo: function () { return host("cay.native.refresh", "info"); },
            refreshBookToc: function () { return host("cay.native.refresh", "toc"); },
            refreshContent: function () { return host("cay.native.refresh", "content"); },
            refreshExplore: function () { return host("cay.native.refresh", "explore"); },
            refreshTocUrl: function () { return host("cay.native.refresh", "tocUrl"); },
            reGetBook: function () { return host("cay.native.refresh", "book"); },
            clearTtsCache: function () { return host("cay.native.clearTtsCache"); },
            // --- AnalyzeUrl（登录检测 JS 专用）---
            initUrl: function () { return host("cay.native.initUrl"); },
            getResponse: function () { return host("cay.native.getResponse"); },
            getHeaderMap: function () { return host("cay.native.getHeaderMap"); },
            setResponseBase64: function (b64, contentType) { return host("cay.native.setResponseBase64", String(b64), String(contentType)); },
            // --- AnalyzeRule 解析 ---
            getString: function (rule, content, isUrl) { return host("cay.rule.eval", content === undefined || content === null ? null : content, String(rule), !!isUrl); },
            getStringList: function (rule, content, isUrl) { return host("cay.native.getStringList", String(rule), content === undefined ? null : content, !!isUrl); },
            setContent: function (content, baseUrl) { return host("cay.native.setContent", content, baseUrl || null); },
            getElement: function (rule) { return host("cay.native.getElement", String(rule)); },
            getElements: function (rule) { return host("cay.native.getElements", String(rule)); },
            // --- WebView 网络 ---
            webView: function (html, url, js, cacheFirst) { return host("cay.native.webView", html || null, url || null, js || null, !!cacheFirst); },
            webViewGetOverrideUrl: function (html, url, js, regex, cacheFirst, delayTime) { return host("cay.native.webViewGetOverrideUrl", html || null, url || null, js || null, String(regex), !!cacheFirst, delayTime || 0); },
            webViewGetSource: function (html, url, js, regex, cacheFirst, delayTime) { return host("cay.native.webViewGetSource", html || null, url || null, js || null, String(regex), !!cacheFirst, delayTime || 0); },
            openVideoPlayer: function (url, title, isFloat) { return host("cay.native.openVideoPlayer", String(url), String(title || ""), !!isFloat); },
            // --- 网络请求 ---
            ajax: function (url, timeout) {
                var r = host("cay.native.ajax", String(url), timeout === undefined ? null : timeout);
                return r && typeof r === "object" ? (r.body === undefined ? "" : r.body) : String(r || "");
            },
            ajaxAll: function (urls, skipRateLimit) { var rs = host("cay.native.ajaxAll", urls, !!skipRateLimit) || []; return rs.map(wrapResponse); },
            ajaxTestAll: function (urls, timeout, skipRateLimit) { var rs = host("cay.native.ajaxTestAll", urls, timeout, !!skipRateLimit) || []; return rs.map(wrapResponse); },
            connect: function (url, headers, timeout) { return wrapResponse(host("cay.native.connect", String(url), headers || null, timeout === undefined ? null : timeout)); },
            getWebViewUA: function () { return host("cay.native.getWebViewUA"); },
            // --- 配置读取 ---
            getReadBookConfig: function () { return host("cay.native.getReadBookConfig"); },
            getReadBookConfigMap: function () { return host("cay.native.getReadBookConfigMap"); },
            getThemeConfig: function () { return host("cay.native.getThemeConfig"); },
            getThemeConfigMap: function () { return host("cay.native.getThemeConfigMap"); },
            getThemeMode: function () { return host("cay.native.getThemeMode"); },
            // --- 脚本/缓存/文件 ---
            importScript: function (path) { return host("cay.native.importScript", String(path)); },
            cacheFile: function (url, saveTime) { return host("cay.native.cacheFile", String(url), saveTime === undefined ? null : saveTime); },
            getStringContent: function (url, path, charset) { return host("cay.native.getArchiveString", String(url), String(path), charset || null); },
            getByteArrayContent: function (url, path) { return host("cay.native.getArchiveBytes", String(url), String(path)); },
            getZipStringContent: function (url, path, charset) { return host("cay.native.getArchiveString", String(url), String(path), charset || null); },
            getZipByteArrayContent: function (url, path) { return host("cay.native.getArchiveBytes", String(url), String(path)); },
            getRarStringContent: function () { return host("cay.native.unsupportedArchive", "RAR"); },
            get7zStringContent: function () { return host("cay.native.unsupportedArchive", "7z"); },
            getFile: function (p, charset) { return host("cay.native.readTxtFile", String(p), charset || null); },
            readFile: function (p, charset) { return host("cay.native.readTxtFile", String(p), charset || null); },
            downloadFile: function (url) { return host("cay.native.downloadFile", String(url)); },
            unArchiveFile: function (p) { return host("cay.native.unArchive", String(p)); },
            unzipFile: function (p) { return host("cay.native.unArchive", String(p)); },
            un7zFile: function (p) { return host("cay.native.unArchive", String(p)); },
            unrarFile: function (p) { return host("cay.native.unArchive", String(p)); },
            deleteFile: function (p) { return host("cay.native.deleteFile", String(p)); },
            readTxtFile: function (p, charset) { return host("cay.native.readTxtFile", String(p), charset === undefined ? null : String(charset)); },
            getTxtInFolder: function (p) { return host("cay.native.getTxtInFolder", String(p)); },
            // --- 编码/URL ---
            encodeURI: function (s, enc) { return encodeURI(String(s)); },
            decodeURI: function (s) { return decodeURI(String(s)); },
            encodeURIComponent: function (s) { return encodeURIComponent(String(s)); },
            toURL: function (url, base) { return host("cay.native.toURL", String(url), base || null); },
            // --- Base64 ---
            base64Encode: function (s, flags) { return host("cay.native.base64Encode", String(s), flags === undefined ? 0 : flags); },
            base64Decode: function (s, charset) { return host("cay.encoding.base64Decode", String(s), charset || "utf-8"); },
            base64DecodeToByteArray: function (s, flags) { return host("cay.encoding.base64ToBytes", String(s), flags === undefined ? 0 : flags); },
            // --- ByteArray ---
            strToBytes: function (s, charset) { return host("cay.bytes.toBytes", String(s), charset || "utf-8"); },
            bytesToStr: function (b, charset) { return host("cay.bytes.toStr", b, charset || "utf-8"); },
            // --- Hex ---
            hexDecodeToByteArray: function (hex) { return host("cay.encoding.hexDecode", String(hex)); },
            hexDecodeToString: function (hex) { return host("cay.native.hexDecodeToString", String(hex)); },
            hexEncode: function (s) { return host("cay.encoding.hexEncode", String(s)); },
            hexDecode: function (s) { return host("cay.encoding.hexDecode", String(s)); },
            hexEncodeToString: function (utf8) { return host("cay.encoding.hexEncode", String(utf8)); },
            // --- 摘要/加密 ---
            md5Encode: function (s) { return host("cay.crypto.digest", "md5", String(s)); },
            md5Encode16: function (s) { var h = host("cay.crypto.digest", "md5", String(s)); return h.substring(8, 24); },
            digestHex: function (data, algorithm) { return host("cay.crypto.digest", String(algorithm), String(data)); },
            digestBase64Str: function (data, algorithm) { return host("cay.native.digestBase64", String(algorithm), String(data)); },
            HMacHex: function (data, algorithm, key) { return host("cay.crypto.hmac", String(algorithm), String(key), String(data)); },
            HMacBase64: function (data, algorithm, key) { return host("cay.native.hmacBase64", String(algorithm), String(key), String(data)); },
            aesDecodeToString: function (t, k, iv) { return host("cay.native.legacyCrypto", "decrypt", String(t), String(k), iv || null, "AES/CBC/PKCS7Padding"); },
            aesBase64DecodeToString: function (t, k, iv) { return host("cay.native.legacyCrypto", "decrypt", String(t), String(k), iv || null, "AES/CBC/PKCS7Padding"); },
            aesEncodeToBase64String: function (t, k, iv) { return host("cay.native.legacyCrypto", "encrypt", String(t), String(k), iv || null, "AES/CBC/PKCS7Padding"); },
            desDecodeToString: function (t, k, iv) { return host("cay.native.legacyCrypto", "decrypt", String(t), String(k), iv || null, "DES/CBC/PKCS7Padding"); },
            tripleDESDecodeStr: function (t, k, iv) { return host("cay.native.legacyCrypto", "decrypt", String(t), String(k), iv || null, "3DES/CBC/PKCS7Padding"); },
            createSymmetricCrypto: function (algorithm, key, iv) {
                const spec = { key: byteValue(key) };
                const keyIV = byteValue(iv);
                const call = function (op, data) { return host("cay.native.symCrypt", op, String(algorithm), spec, keyIV, byteValue(data), true); };
                const hex = function (data) { return Array.prototype.map.call(new Uint8Array(data), function (b) { return ('0' + b.toString(16)).slice(-2); }).join(''); };
                return Object.freeze({
                    encrypt: function (d) { return call("encrypt", d); },
                    decrypt: function (d) { return call("decrypt", d); },
                    encryptStr: function (d) { return call("encryptStr", d); },
                    decryptStr: function (d) { return call("decryptStr", d); },
                    encryptBase64: function (d) { return call("encryptBase64", d); },
                    decryptBase64: function (d) { return call("decryptBase64", d); },
                    encryptHex: function (d) { return hex(call("encrypt", d)); },
                    decryptHex: function (d) { return call("decryptStr", d); }
                });
            },
            createAsymmetricCrypto: function (algorithm) {
                const spec = {};
                const call = function (op, data, usePublicKey) {
                    return host("cay.native.asymCrypt", op, String(algorithm), spec, null, byteValue(data), usePublicKey !== false);
                };
                const api = {
                    setPublicKey: function (k) { spec.public = byteValue(k); return api; },
                    setPrivateKey: function (k) { spec.private = byteValue(k); return api; },
                    encrypt: function (d, usePublicKey) { return call("encrypt", d, usePublicKey); },
                    decrypt: function (d, usePublicKey) { return call("decrypt", d, usePublicKey); },
                    encryptStr: function (d, usePublicKey) { return call("encryptStr", d, usePublicKey); },
                    decryptStr: function (d, usePublicKey) { return call("decryptStr", d, usePublicKey); },
                    encryptBase64: function (d, usePublicKey) { return call("encryptBase64", d, usePublicKey); },
                    decryptBase64: function (d, usePublicKey) { return call("decryptBase64", d, usePublicKey); },
                    encryptHex: function (d, usePublicKey) { return call("encrypt", d, usePublicKey).map(function (b) { return ('0' + b.toString(16)).slice(-2); }).join(''); },
                    decryptHex: function (d, usePublicKey) { return call("decryptStr", d, usePublicKey); }
                };
                return Object.freeze(api);
            },
            createSign: function (algorithm) {
                const spec = {};
                const call = function (op, data, signature) {
                    return host("cay.native.sign", op, String(algorithm), spec, null, byteValue(data), true, byteValue(signature));
                };
                const api = {
                    setPublicKey: function (k) { spec.public = byteValue(k); return api; },
                    setPrivateKey: function (k) { spec.private = byteValue(k); return api; },
                    sign: function (d) { return call("sign", d, null); },
                    signHex: function (d) { return call("signHex", d, null); },
                    verify: function (d, signature) { return call("verify", d, signature); }
                };
                return Object.freeze(api);
            },
            // --- id/繁简/时间/html ---
            randomUUID: function () { return 'xxxxxxxx-xxxx-4xxx-yxxx-xxxxxxxxxxxx'.replace(/[xy]/g, function (c) { var r = Math.random() * 16 | 0, v = c === 'x' ? r : (r & 0x3 | 0x8); return v.toString(16); }); },
            androidId: function () { return host("cay.native.androidId"); },
            t2s: function (t) { return host("cay.native.t2s", String(t)); },
            s2t: function (t) { return host("cay.native.s2t", String(t)); },
            toNumChapter: function (s) { return host("cay.native.toNumChapter", String(s)); },
            sleep: function (ms) { return host("cay.native.sleep", ms); },
            timeFormat: function (t, f) { return host("cay.time.format", t, f === undefined ? "" : String(f)); },
            timeFormatUTC: function (t, f, sh) { return host("cay.native.timeFormatUTC", t, String(f), sh || 0); },
            htmlFormat: function (s) { return host("cay.native.htmlFormat", String(s)); },
            // --- TTS 会话 ---
            webSocket: function (config) { return host("cay.native.webSocket", config); }
        };
        globalThis.cay = Object.freeze(cay);
        globalThis.console = Object.freeze({
            log: function () { host("cay.log", "info", format(Array.prototype.slice.call(arguments))); },
            info: function () { host("cay.log", "info", format(Array.prototype.slice.call(arguments))); },
            debug: function () { host("cay.log", "debug", format(Array.prototype.slice.call(arguments))); },
            warn: function () { host("cay.log", "warn", format(Array.prototype.slice.call(arguments))); },
            error: function () { host("cay.log", "error", format(Array.prototype.slice.call(arguments))); }
        });
        Object.defineProperty(globalThis, "__cayEvalRule", {
            value: function (code, value, ctx) {
                const expr = code.replace(/[;\\s]+$/, "");
                // result 是上游规则求值结果的别名（兼容内联 `规则@js:...result` 写法）
                const result = value;
                // 把 ctx 的键展开为裸变量（book/chapter/baseUrl/source/key/page…），
                // 书源里写的 `book.bookUrl` / `chapter.title` / `baseUrl` 才能取到值。
                const names = ["value", "result", "cay", "ctx"];
                const values = [value, result, cay, ctx];
                if (ctx && typeof ctx === "object") {
                    const skip = new Set(["value", "result", "cay", "ctx", "eval", "arguments"]);
                    for (const k in ctx) {
                        if (skip.has(k)) continue;
                        if (!/^[A-Za-z_$][A-Za-z0-9_$]*$/.test(k)) continue;
                        let reserved = false;
                        try { new Function(k, "return 0;"); } catch (e) { reserved = true; }
                        if (reserved) continue;
                        names.push(k);
                        values.push(ctx[k]);
                    }
                }
                let fn;
                try {
                    fn = new Function(...names, "return (" + expr + "\\n);");
                } catch (e) {
                    // 多语句规则（含 var/if/for）：用 eval 取最后一条表达式的值，
                    // 与脚本引擎的多语句求值语义一致。
                    fn = new Function(...names, "return eval(" + JSON.stringify(code) + ");");
                }
                return fn(...values);
            }
        });
    })();
    """
}




nonisolated final class HTTPResultBox: @unchecked Sendable {
    var response: HTTPResponse?
    var failure: Error?
}

nonisolated enum Crypto {
    

    
    static func decodeGBK(_ data: Data) -> String? {
        let encoding = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        return String(data: data, encoding: encoding)
    }

    
    static func encodeGBK(_ text: String) -> Data? {
        let encoding = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        return text.data(using: encoding, allowLossyConversion: false)
    }

    
    static func formatTimestamp(_ value: JSONValue, format: String) -> String {
        var seconds: Double? = nil
        switch value {
        case .number(let n): seconds = n
        case .string(let s):
            if let n = Double(s.trimmingCharacters(in: .whitespaces)) { seconds = n }
        default: break
        }
        guard var sec = seconds else { return "" }
        if sec > 10_000_000_000 { sec /= 1000 }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "Asia/Shanghai")
        f.dateFormat = format.isEmpty ? "yyyy-MM-dd HH:mm:ss" : format
        return f.string(from: Date(timeIntervalSince1970: sec))
    }

    
    
    static func decodeUnicodeEscapes(_ text: String) -> String? {
        guard text.contains("\\u") else { return text }
        guard let regex = try? NSRegularExpression(pattern: "\\\\u([0-9a-fA-F]{4})") else { return text }
        let ns = text as NSString
        var out = ""
        var last = 0
        regex.enumerateMatches(in: text, options: [], range: NSRange(location: 0, length: ns.length)) { m, _, _ in
            guard let m, m.numberOfRanges > 1 else { return }
            let full = m.range
            let hex = ns.substring(with: m.range(at: 1))
            out += ns.substring(with: NSRange(location: last, length: full.location - last))
            if let code = UInt32(hex, radix: 16), let scalar = Unicode.Scalar(code) {
                out.unicodeScalars.append(scalar)
            } else {
                out += ns.substring(with: full)     
            }
            last = full.location + full.length
        }
        if last == 0 { return text }
        out += ns.substring(from: last)
        return out
    }

    static func digest(_ algorithm: String, _ text: String) throws -> String {
        let data = Data(text.utf8)
        switch algorithm {
        case "md5":
            var digest = [UInt8](repeating: 0, count: Int(CC_MD5_DIGEST_LENGTH))
            data.withUnsafeBytes { _ = CC_MD5($0.baseAddress, CC_LONG(data.count), &digest) }
            return digest.map { String(format: "%02x", $0) }.joined()
        case "sha1":
            var digest = [UInt8](repeating: 0, count: Int(CC_SHA1_DIGEST_LENGTH))
            data.withUnsafeBytes { _ = CC_SHA1($0.baseAddress, CC_LONG(data.count), &digest) }
            return digest.map { String(format: "%02x", $0) }.joined()
        case "sha256":
            var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
            data.withUnsafeBytes { _ = CC_SHA256($0.baseAddress, CC_LONG(data.count), &digest) }
            return digest.map { String(format: "%02x", $0) }.joined()
        case "sha224":
            var digest = [UInt8](repeating: 0, count: Int(CC_SHA224_DIGEST_LENGTH))
            data.withUnsafeBytes { _ = CC_SHA224($0.baseAddress, CC_LONG(data.count), &digest) }
            return digest.map { String(format: "%02x", $0) }.joined()
        case "sha384":
            var digest = [UInt8](repeating: 0, count: Int(CC_SHA384_DIGEST_LENGTH))
            data.withUnsafeBytes { _ = CC_SHA384($0.baseAddress, CC_LONG(data.count), &digest) }
            return digest.map { String(format: "%02x", $0) }.joined()
        case "sha512":
            var digest = [UInt8](repeating: 0, count: Int(CC_SHA512_DIGEST_LENGTH))
            data.withUnsafeBytes { _ = CC_SHA512($0.baseAddress, CC_LONG(data.count), &digest) }
            return digest.map { String(format: "%02x", $0) }.joined()
        default:
            throw RuleError.evaluation("不支持的摘要算法：\(algorithm)")
        }
    }

    static func hmac(_ algorithm: String, key: String, text: String) throws -> String {
        let keyData = Data(key.utf8)
        let data = Data(text.utf8)
        var length = 0
        let algo: CCHmacAlgorithm
        switch algorithm {
        case "md5": algo = CCHmacAlgorithm(kCCHmacAlgMD5); length = Int(CC_MD5_DIGEST_LENGTH)
        case "sha1": algo = CCHmacAlgorithm(kCCHmacAlgSHA1); length = Int(CC_SHA1_DIGEST_LENGTH)
        case "sha224": algo = CCHmacAlgorithm(kCCHmacAlgSHA224); length = Int(CC_SHA224_DIGEST_LENGTH)
        case "sha256": algo = CCHmacAlgorithm(kCCHmacAlgSHA256); length = Int(CC_SHA256_DIGEST_LENGTH)
        case "sha384": algo = CCHmacAlgorithm(kCCHmacAlgSHA384); length = Int(CC_SHA384_DIGEST_LENGTH)
        case "sha512": algo = CCHmacAlgorithm(kCCHmacAlgSHA512); length = Int(CC_SHA512_DIGEST_LENGTH)
        default: throw RuleError.evaluation("不支持的 HMAC 算法：\(algorithm)")
        }
        var digest = [UInt8](repeating: 0, count: length)
        keyData.withUnsafeBytes { keyBytes in
            data.withUnsafeBytes { dataBytes in
                CCHmac(algo, keyBytes.baseAddress, keyData.count, dataBytes.baseAddress, data.count, &digest)
            }
        }
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    static func aes(op: String, options: [String: JSONValue]) throws -> String {
        
        
        
        let rawMode = (options["mode"]?.text ?? "cbc").lowercased()
        let mode: String
        if rawMode.contains("gcm") {
            mode = "gcm"
        } else if rawMode.contains("ecb") {
            mode = "ecb"
        } else if rawMode.contains("cbc") {
            mode = "cbc"
        } else {
            throw RuleError.evaluation("AES mode 无法识别：\(options["mode"]?.text ?? "")（支持 cbc / ecb）")
        }
        guard let keyText = options["key"]?.text, let input = options["input"]?.text else {
            throw RuleError.evaluation("AES 缺少 key 或 input")
        }
        let keyEncoding = options["keyEncoding"]?.text ?? "utf8"
        let ivEncoding = options["ivEncoding"]?.text ?? "utf8"
        let inputEncoding = options["inputEncoding"]?.text ?? (op == "encrypt" ? "utf8" : "base64")
        let outputEncoding = options["outputEncoding"]?.text ?? (op == "encrypt" ? "base64" : "utf8")

        guard let keyData = decodeBytes(keyText, encoding: keyEncoding) else {
            throw RuleError.evaluation("AES key 解码失败")
        }
        guard [16, 24, 32].contains(keyData.count) else {
            throw RuleError.evaluation("AES key 长度必须为 16/24/32 字节")
        }
        if mode == "gcm" {
            return try aesGCM(op: op, keyData: keyData, options: options)
        }
        
        
        
        var ivData = Data(repeating: 0, count: 16)
        if mode == "cbc" {
            let ivText = options["iv"]?.text ?? ""
            let usesCipherPrefix = options["ivPrefix"]?.boolValue == true && op == "decrypt"
            if !usesCipherPrefix, !ivText.isEmpty {
                guard let decoded = decodeBytes(ivText, encoding: ivEncoding) else {
                    throw RuleError.evaluation("AES iv 解码失败（ivEncoding=\(ivEncoding)）")
                }
                guard decoded.count >= 16 else {
                    throw RuleError.evaluation("AES iv 长度不足：需要 16 字节，实际 \(decoded.count) 字节")
                }
                ivData = decoded.prefix(16)
            }
        }
        guard var inputData = decodeBytes(input, encoding: inputEncoding) else {
            throw RuleError.evaluation("AES 输入解码失败")
        }
        if mode == "cbc", options["ivPrefix"]?.boolValue == true, op == "decrypt" {
            guard inputData.count > 16 else { throw RuleError.evaluation("密文长度不足，无法取前置 IV") }
            ivData = inputData.prefix(16)
            inputData = inputData.dropFirst(16)
        }

        let operation = op == "encrypt" ? CCOperation(kCCEncrypt) : CCOperation(kCCDecrypt)
        let algorithm = CCAlgorithm(kCCAlgorithmAES)
        var flags = CCOptions(kCCOptionPKCS7Padding)
        if mode == "ecb" { flags |= CCOptions(kCCOptionECBMode) }

        let bufferSize = inputData.count + kCCBlockSizeAES128
        var output = Data(count: bufferSize)
        var moved = 0

        let status = output.withUnsafeMutableBytes { outBytes -> CCCryptorStatus in
            keyData.withUnsafeBytes { keyBytes in
                ivData.withUnsafeBytes { ivBytes in
                    inputData.withUnsafeBytes { inBytes in
                        CCCrypt(operation, algorithm, flags,
                                keyBytes.baseAddress, keyData.count,
                                ivBytes.baseAddress,
                                inBytes.baseAddress, inputData.count,
                                outBytes.baseAddress, bufferSize, &moved)
                    }
                }
            }
        }
        guard status == kCCSuccess else { throw RuleError.evaluation("AES 运算失败（\(status)）") }
        output.removeSubrange(moved..<output.count)

        switch outputEncoding {
        case "base64": return output.base64EncodedString()
        case "hex": return output.map { String(format: "%02x", $0) }.joined()
        default: return String(data: output, encoding: .utf8) ?? ""
        }
    }

    /// AES-GCM：加密输出 nonce(12B) || ciphertext || tag；
    /// 解密若 ivPrefix=true 则从前 12 字节取 nonce，否则取 options["iv"]。
    private static func aesGCM(op: String, keyData: Data, options: [String: JSONValue]) throws -> String {
        guard let input = options["input"]?.text else { throw RuleError.evaluation("AES 缺少 input") }
        let inputEncoding = options["inputEncoding"]?.text ?? (op == "encrypt" ? "utf8" : "base64")
        let outputEncoding = options["outputEncoding"]?.text ?? (op == "encrypt" ? "base64" : "utf8")
        let ivEncoding = options["ivEncoding"]?.text ?? "utf8"
        guard let inputData = decodeBytes(input, encoding: inputEncoding) else {
            throw RuleError.evaluation("AES 输入解码失败")
        }
        let key = SymmetricKey(data: keyData)
        if op == "encrypt" {
            let sealed = try AES.GCM.seal(inputData, using: key)
            guard let combined = sealed.combined else { throw RuleError.evaluation("AES-GCM 封装失败") }
            let out = Data(combined)
            switch outputEncoding {
            case "base64": return out.base64EncodedString()
            case "hex": return out.map { String(format: "%02x", $0) }.joined()
            default: return String(data: out, encoding: .utf8) ?? ""
            }
        }
        let usesCipherPrefix = options["ivPrefix"]?.boolValue == true
        let nonceData: Data
        let cipherData: Data
        if usesCipherPrefix {
            guard inputData.count > 12 else { throw RuleError.evaluation("AES-GCM 密文长度不足，无法取前置 nonce") }
            nonceData = inputData.prefix(12)
            cipherData = inputData.dropFirst(12)
        } else {
            guard let ivText = options["iv"]?.text,
                  let decoded = decodeBytes(ivText, encoding: ivEncoding),
                  decoded.count == 12 else {
                throw RuleError.evaluation("AES-GCM 解密需要 12 字节 iv 或 ivPrefix=true")
            }
            nonceData = decoded
            cipherData = inputData
        }
        let box = try AES.GCM.SealedBox(combined: nonceData + cipherData)
        let plain = try AES.GCM.open(box, using: key)
        switch outputEncoding {
        case "base64": return plain.base64EncodedString()
        case "hex": return plain.map { String(format: "%02x", $0) }.joined()
        default: return String(data: plain, encoding: .utf8) ?? ""
        }
    }

    // MARK: - 高级加密对象所用原语

    static func symmetric(op: String, algorithm: String, key: Data, iv: Data?, input: Data) throws -> Data {
        let upper = algorithm.uppercased()
        let algo: CCAlgorithm
        var keyData = key
        if upper.contains("3DES") {
            algo = CCAlgorithm(kCCAlgorithm3DES)
            if keyData.count < 24 { keyData.append(Data(repeating: 0, count: 24 - keyData.count)) }
            else if keyData.count > 24 { keyData = keyData.prefix(24) }
        } else if upper.contains("DES") {
            algo = CCAlgorithm(kCCAlgorithmDES)
            if keyData.count < 8 { keyData.append(Data(repeating: 0, count: 8 - keyData.count)) }
            else if keyData.count > 8 { keyData = keyData.prefix(8) }
        } else {
            algo = CCAlgorithm(kCCAlgorithmAES)
            let valid = [16, 24, 32]
            if !valid.contains(keyData.count) {
                let target = valid.first { $0 > keyData.count } ?? 32
                keyData.append(Data(repeating: 0, count: target - keyData.count))
            }
            if keyData.count > 32 { keyData = keyData.prefix(32) }
        }
        var options: CCOptions = 0
        let ecb = upper.contains("ECB")
        if ecb { options |= CCOptions(kCCOptionECBMode) }
        if !upper.contains("NOPADDING") { options |= CCOptions(kCCOptionPKCS7Padding) }

        let ivData = (iv ?? Data()).prefix(algo == kCCAlgorithmDES || algo == kCCAlgorithm3DES ? kCCBlockSizeDES : kCCBlockSizeAES128)
        let operation = CCOperation(op == "encrypt" ? kCCEncrypt : kCCDecrypt)
        let bufferSize = input.count + kCCBlockSizeAES128 * 2
        var output = Data(count: bufferSize)
        var moved = 0
        let status = output.withUnsafeMutableBytes { outBytes in
            keyData.withUnsafeBytes { keyBytes in
                ivData.withUnsafeBytes { ivBytes in
                    input.withUnsafeBytes { inBytes in
                        CCCrypt(operation, algo, options,
                                keyBytes.baseAddress, keyData.count,
                                ecb ? nil : ivBytes.baseAddress,
                                inBytes.baseAddress, input.count,
                                outBytes.baseAddress, bufferSize, &moved)
                    }
                }
            }
        }
        guard status == kCCSuccess else { throw RuleError.evaluation("对称加密失败（\(status)）") }
        return Data(output.prefix(moved))
    }

    static func rsaKey(_ text: String, isPrivate: Bool) throws -> SecKey {
        var cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.contains("-----") {
            cleaned = cleaned
                .components(separatedBy: "-----")
                .filter { !$0.contains("BEGIN") && !$0.contains("END") }
                .joined()
        }
        cleaned = cleaned.filter { !$0.isWhitespace }
        guard !cleaned.isEmpty else { throw RuleError.evaluation("RSA 密钥为空") }
        var candidates: [Data] = []
        if let base64 = Data(base64Encoded: cleaned) { candidates.append(base64) }
        if let hex = hexData(cleaned) { candidates.append(hex) }
        candidates.append(Data(cleaned.utf8))
        let attributes: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass: isPrivate ? kSecAttrKeyClassPrivate : kSecAttrKeyClassPublic
        ]
        for candidate in candidates {
            var error: Unmanaged<CFError>?
            if let key = SecKeyCreateWithData(candidate as CFData, attributes as CFDictionary, &error) {
                return key
            }
            error?.release()
        }
        throw RuleError.evaluation("RSA 密钥格式不受支持")
    }

    static func rsaTransform(_ key: SecKey, data: Data, encrypt: Bool) throws -> Data {
        var error: Unmanaged<CFError>?
        let result = encrypt
            ? SecKeyCreateEncryptedData(key, .rsaEncryptionPKCS1, data as CFData, &error)
            : SecKeyCreateDecryptedData(key, .rsaEncryptionPKCS1, data as CFData, &error)
        guard let result else {
            error?.release()
            throw RuleError.evaluation("RSA 运算失败")
        }
        return result as Data
    }

    private static func sha256(_ data: Data) -> Data {
        var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        data.withUnsafeBytes { _ = CC_SHA256($0.baseAddress, CC_LONG(data.count), &digest) }
        return Data(digest)
    }

    static func rsaSign(_ key: SecKey, data: Data) throws -> Data {
        var error: Unmanaged<CFError>?
        guard let signature = SecKeyCreateSignature(
            key, .rsaSignatureDigestPKCS1v15SHA256, sha256(data) as CFData, &error) else {
            error?.release()
            throw RuleError.evaluation("RSA 签名失败")
        }
        return signature as Data
    }

    static func rsaVerify(_ key: SecKey, data: Data, signature: Data) throws -> Bool {
        var error: Unmanaged<CFError>?
        return SecKeyVerifySignature(
            key, .rsaSignatureDigestPKCS1v15SHA256, sha256(data) as CFData,
            signature as CFData, &error)
    }

    static func hexData(_ text: String) -> Data? {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned.count % 2 == 0, !cleaned.isEmpty else { return nil }
        var bytes: [UInt8] = []
        var index = cleaned.startIndex
        while index < cleaned.endIndex {
            let next = cleaned.index(index, offsetBy: 2)
            guard let byte = UInt8(cleaned[index..<next], radix: 16) else { return nil }
            bytes.append(byte)
            index = next
        }
        return Data(bytes)
    }

    static func bytesData(_ value: JSONValue) -> Data? {
        switch value {
        case .string(let text):
            if let decoded = decodeBytes(text, encoding: "base64") { return decoded }
            return Data(text.utf8)
        case .array(let values):
            var bytes: [UInt8] = []
            for value in values {
                guard let n = value.intValue, let byte = UInt8(exactly: n) else { return nil }
                bytes.append(byte)
            }
            return Data(bytes)
        default:
            return nil
        }
    }

    private static func decodeBytes(_ text: String, encoding: String) -> Data? {
        switch encoding {
        case "base64":
            var normalized = text.replacingOccurrences(of: "-", with: "+")
                .replacingOccurrences(of: "_", with: "/")
            while normalized.count % 4 != 0 { normalized += "=" }
            return Data(base64Encoded: normalized)
        case "hex":
            var bytes: [UInt8] = []
            var index = text.startIndex
            while index < text.endIndex {
                let next = text.index(index, offsetBy: 2, limitedBy: text.endIndex) ?? text.endIndex
                guard let byte = UInt8(text[index..<next], radix: 16) else { return nil }
                bytes.append(byte)
                index = next
            }
            return Data(bytes)
        default:
            return Data(text.utf8)
        }
    }
}
