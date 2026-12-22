import Foundation
import JavaScriptCore
import CryptoKit

private nonisolated enum CayWsFrame: Sendable {
    case text(String)
    case data(Data)
}

private nonisolated final class CayWsTaskBox: @unchecked Sendable {
    let task: URLSessionWebSocketTask
    init(_ task: URLSessionWebSocketTask) { self.task = task }
}

nonisolated enum CayTtsWebSocketSession {
    private static let defaultConnectTimeout: TimeInterval = 12
    private static let defaultReceiveTimeout: TimeInterval = 30
    private static let defaultMaxAudioBytes = 16 * 1024 * 1024
    private static let maxAllowedAudioBytes = 64 * 1024 * 1024

    static func run(config: [String: Any], source: HttpTts, speakText: String, speakSpeed: Int) async throws -> Data {
        guard let urlString = config["url"] as? String,
              let url = URL(string: urlString),
              let scheme = url.scheme?.lowercased(),
              scheme == "ws" || scheme == "wss" else {
            throw NSError(domain: "CayTtsWebSocket", code: -1,
                          userInfo: [NSLocalizedDescriptionKey: "TTS_WS_INVALID_URL"])
        }
        let headers = (config["headers"] as? [String: Any])?.compactMapValues { $0 as? String } ?? [:]
        let connectTimeout = ms(config["connectTimeout"], fallback: defaultConnectTimeout)
        let receiveTimeout = ms(config["receiveTimeout"], fallback: defaultReceiveTimeout)
        let maxAudioBytes = min(max((config["maxAudioBytes"] as? Int) ?? defaultMaxAudioBytes,
                                    defaultMaxAudioBytes), maxAllowedAudioBytes)
        let initialMessages = config["send"] as? [Any] ?? []
        guard !initialMessages.isEmpty else {
            throw NSError(domain: "CayTtsWebSocket", code: -2,
                          userInfo: [NSLocalizedDescriptionKey: "TTS_WS_MISSING_SEND"])
        }
        guard let context = JSContext() else {
            throw NSError(domain: "CayTtsWebSocket", code: -3,
                          userInfo: [NSLocalizedDescriptionKey: "TTS_WS_JS_CONTEXT"])
        }
        var jsException: String?
        context.exceptionHandler = { _, error in jsException = error?.toString() }

        if let lib = source.jsLib, !lib.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            context.evaluateScript(lib, withSourceURL: URL(string: "cay-tts://jslib"))
            if let jsException {
                throw NSError(domain: "CayTtsWebSocket", code: -4,
                              userInfo: [NSLocalizedDescriptionKey: "TTS_WS_JSLIB:\(jsException)"])
            }
        }
        context.setObject(speakText, forKeyedSubscript: "speakText" as NSString)
        context.setObject(speakSpeed, forKeyedSubscript: "speakSpeed" as NSString)
        installCayBridge(context, source: source)

        let onMessage = try resolveHandler(config["onMessage"], in: context)
        var state: JSValue = context.objectForKeyedSubscript("__cayState") ?? context.evaluateScript("null")!
        var audio = Data()
        var pendingSends: [Any] = initialMessages

        var request = URLRequest(url: url)
        request.timeoutInterval = connectTimeout
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        let session = URLSession(configuration: .default)
        let task = session.webSocketTask(with: request)
        task.maximumMessageSize = maxAudioBytes + 1024 * 1024
        task.resume()
        let box = CayWsTaskBox(task)

        defer {
            task.cancel(with: .normalClosure, reason: nil)
            session.invalidateAndCancel()
        }

        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                try await withTaskCancellationHandler {
                    try Task.checkCancellation()
                    try await waitForConnection(box, timeout: connectTimeout)
                } onCancel: {
                    box.task.cancel()
                }
            }
            try await group.next()
            group.cancelAll()
        }

        while true {
            try Task.checkCancellation()
            while !pendingSends.isEmpty {
                let item = pendingSends.removeFirst()
                try await sendFrame(item, task: box)
            }
            let frame: CayWsFrame
            do {
                frame = try await withThrowingTaskGroup(of: CayWsFrame.self) { group in
                    group.addTask {
                        let message = try await box.task.receive()
                        switch message {
                        case .string(let text): return .text(text)
                        case .data(let data): return .data(data)
                        @unknown default: return .text("")
                        }
                    }
                    group.addTask {
                        try await Task.sleep(nanoseconds: UInt64(receiveTimeout * 1_000_000_000))
                        throw NSError(domain: "CayTtsWebSocket", code: -5,
                                      userInfo: [NSLocalizedDescriptionKey: "TTS_WS_RECEIVE_TIMEOUT"])
                    }
                    let value = try await group.next() ?? .text("")
                    group.cancelAll()
                    return value
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                task.cancel()
                throw error
            }

            jsException = nil
            let messageObject = makeMessage(frame, in: context)
            let result = onMessage.call(withArguments: [messageObject, state])
            if let jsException {
                throw NSError(domain: "CayTtsWebSocket", code: -6,
                              userInfo: [NSLocalizedDescriptionKey: "TTS_WS_ONMESSAGE:\(jsException)"])
            }
            let reply = result?.objectForKeyedSubscript("reply")
            let fields = reply ?? result
            if let errorText = fields?.objectForKeyedSubscript("error")?.toString(), !errorText.isEmpty {
                throw NSError(domain: "CayTtsWebSocket", code: -7,
                              userInfo: [NSLocalizedDescriptionKey: "TTS_WS_ERROR:\(errorText)"])
            }
            if let audioBase64 = fields?.objectForKeyedSubscript("audio")?.toString(), !audioBase64.isEmpty {
                let normalized = audioBase64.replacingOccurrences(of: "-", with: "+")
                    .replacingOccurrences(of: "_", with: "/")
                guard let chunk = Data(base64Encoded: paddedBase64(normalized)) else {
                    throw NSError(domain: "CayTtsWebSocket", code: -8,
                                  userInfo: [NSLocalizedDescriptionKey: "TTS_WS_INVALID_AUDIO"])
                }
                audio.append(chunk)
                if audio.count > maxAudioBytes {
                    throw NSError(domain: "CayTtsWebSocket", code: -9,
                                  userInfo: [NSLocalizedDescriptionKey: "TTS_WS_AUDIO_TOO_LARGE"])
                }
            }
            if let nextState = fields?.objectForKeyedSubscript("state"), !nextState.isUndefined, !nextState.isNull {
                state = nextState
            }
            if let nextSend = fields?.objectForKeyedSubscript("send"), !nextSend.isUndefined, !nextSend.isNull {
                pendingSends.append(contentsOf: expandSends(nextSend))
            }
            if fields?.objectForKeyedSubscript("done")?.toBool() == true {
                break
            }
        }
        return audio
    }

    private static func ms(_ value: Any?, fallback: TimeInterval) -> TimeInterval {
        let number = (value as? NSNumber)?.doubleValue ?? (value as? Double) ?? (value as? Int).map(Double.init)
        guard let number, number > 0 else { return fallback }
        return min(max(number / 1000.0, 0.1), 120)
    }

    private static func paddedBase64(_ value: String) -> String {
        var out = value
        while out.count % 4 != 0 { out += "=" }
        return out
    }

    private static func waitForConnection(_ box: CayWsTaskBox, timeout: TimeInterval) async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                try await withCheckedThrowingContinuation { continuation in
                    let deadline = Date().addingTimeInterval(timeout)
                    func poll() {
                        if box.task.state == .running {
                            continuation.resume()
                        } else if Date() > deadline {
                            continuation.resume(throwing: NSError(
                                domain: "CayTtsWebSocket", code: -10,
                                userInfo: [NSLocalizedDescriptionKey: "TTS_WS_CONNECT_TIMEOUT"]))
                        } else {
                            DispatchQueue.global().asyncAfter(deadline: .now() + 0.02, execute: poll)
                        }
                    }
                    poll()
                }
            }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                throw NSError(domain: "CayTtsWebSocket", code: -10,
                              userInfo: [NSLocalizedDescriptionKey: "TTS_WS_CONNECT_TIMEOUT"])
            }
            try await group.next()
            group.cancelAll()
        }
    }

    private static func sendFrame(_ item: Any, task: CayWsTaskBox) async throws {
        let socket = task.task
        if let text = item as? String {
            try await socket.send(.string(text))
            return
        }
        if let dict = item as? [String: Any] {
            let type = (dict["type"] as? String)?.lowercased()
            let data = dict["data"] as? String ?? dict["base64"] as? String ?? ""
            if type == "binary" || type == "base64" {
                let normalized = data.replacingOccurrences(of: "-", with: "+")
                    .replacingOccurrences(of: "_", with: "/")
                guard let bytes = Data(base64Encoded: paddedBase64(normalized)) else {
                    throw NSError(domain: "CayTtsWebSocket", code: -11,
                                  userInfo: [NSLocalizedDescriptionKey: "TTS_WS_INVALID_SEND"])
                }
                try await socket.send(.data(bytes))
                return
            }
            if let raw = dict["text"] as? String {
                try await socket.send(.string(raw))
                return
            }
        }
        throw NSError(domain: "CayTtsWebSocket", code: -11,
                      userInfo: [NSLocalizedDescriptionKey: "TTS_WS_INVALID_SEND"])
    }

    private static func expandSends(_ value: JSValue) -> [Any] {
        if value.isArray {
            let count = value.objectForKeyedSubscript("length")?.toInt32() ?? 0
            var out: [Any] = []
            for index in 0..<count {
                if let item = value.objectForKeyedSubscript(String(index))?.toObject() {
                    out.append(item)
                }
            }
            return out
        }
        if let object = value.toObject() { return [object] }
        return []
    }

    private static func resolveHandler(_ value: Any?, in context: JSContext) throws -> JSValue {
        if let name = value as? String {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            let direct = context.objectForKeyedSubscript(trimmed)
            if let direct, !direct.isUndefined, !direct.isNull { return direct }
            let expr = context.evaluateScript("(\(trimmed))")
            if let expr, !expr.isUndefined, !expr.isNull { return expr }
            throw NSError(domain: "CayTtsWebSocket", code: -12,
                          userInfo: [NSLocalizedDescriptionKey: "TTS_WS_INVALID_ONMESSAGE"])
        }
        throw NSError(domain: "CayTtsWebSocket", code: -12,
                      userInfo: [NSLocalizedDescriptionKey: "TTS_WS_INVALID_ONMESSAGE"])
    }

    private static func makeMessage(_ frame: CayWsFrame, in context: JSContext) -> JSValue {
        let object = JSValue(newObjectIn: context)!
        let bytes: Data
        switch frame {
        case .text(let text):
            bytes = Data(text.utf8)
            object.setObject("text", forKeyedSubscript: "type" as NSString)
            object.setObject(text, forKeyedSubscript: "text" as NSString)
        case .data(let data):
            bytes = data
            object.setObject("binary", forKeyedSubscript: "type" as NSString)
            object.setObject(String(data: data, encoding: .utf8) ?? "", forKeyedSubscript: "text" as NSString)
        }
        object.setObject(bytes.count, forKeyedSubscript: "count" as NSString)
        object.setObject(bytes.base64EncodedString(), forKeyedSubscript: "base64All" as NSString)

        let byteAt: @convention(block) (Int) -> Int = { offset in
            guard offset >= 0, offset < bytes.count else { return -1 }
            return Int(bytes[bytes.startIndex + offset])
        }
        let uint16BE: @convention(block) (Int) -> Int = { offset in
            guard offset >= 0, offset + 1 < bytes.count else { return 0 }
            let start = bytes.startIndex + offset
            return Int(bytes[start]) << 8 | Int(bytes[bytes.index(start, offsetBy: 1)])
        }
        let utf8: @convention(block) (Int, Int) -> String = { offset, length in
            guard offset >= 0, offset < bytes.count else { return "" }
            let start = bytes.startIndex + offset
            let end = length < 0 ? bytes.endIndex : min(bytes.index(start, offsetBy: length, limitedBy: bytes.endIndex) ?? bytes.endIndex, bytes.endIndex)
            return String(data: Data(bytes[start..<end]), encoding: .utf8) ?? ""
        }
        let base64: @convention(block) (Int, Int) -> String = { offset, length in
            guard offset >= 0, offset < bytes.count else { return "" }
            let start = bytes.startIndex + offset
            let end = length < 0 ? bytes.endIndex : min(bytes.index(start, offsetBy: length, limitedBy: bytes.endIndex) ?? bytes.endIndex, bytes.endIndex)
            return Data(bytes[start..<end]).base64EncodedString()
        }
        object.setObject(byteAt, forKeyedSubscript: "byteAt" as NSString)
        object.setObject(uint16BE, forKeyedSubscript: "uint16BE" as NSString)
        object.setObject(utf8, forKeyedSubscript: "utf8" as NSString)
        object.setObject(base64, forKeyedSubscript: "base64" as NSString)
        return object
    }

    private static func installCayBridge(_ context: JSContext, source: HttpTts) {
        let logBlock: @convention(block) (String) -> Void = { message in
            CayLog.info("tts", message)
        }
        let encodeURIBlock: @convention(block) (String) -> String = { value in
            var allowed = CharacterSet.alphanumerics
            allowed.insert(charactersIn: "-._*")
            let encoded = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
            return encoded.replacingOccurrences(of: "%20", with: "+")
        }
        let encodeURIComponentBlock: @convention(block) (String) -> String = { value in
            var allowed = CharacterSet.alphanumerics
            allowed.insert(charactersIn: "-._")
            return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
        }
        let md5Block: @convention(block) (String) -> String = { value in
            Insecure.MD5.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
        }
        let sha256Block: @convention(block) (String) -> String = { value in
            SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
        }
        let base64EncodeBlock: @convention(block) (String) -> String = { value in
            Data(value.utf8).base64EncodedString()
        }
        let base64DecodeBlock: @convention(block) (String) -> String = { value in
            let normalized = value.replacingOccurrences(of: "-", with: "+")
                .replacingOccurrences(of: "_", with: "/")
            guard let data = Data(base64Encoded: paddedBase64(normalized)) else { return "" }
            return String(data: data, encoding: .utf8) ?? ""
        }
        let toastBlock: @convention(block) (String) -> Void = { message in
            JSToastBridge.post(message)
        }
        if let cayObject = JSValue(newObjectIn: context) {
            cayObject.setObject(logBlock, forKeyedSubscript: "log" as NSString)
            cayObject.setObject(encodeURIBlock, forKeyedSubscript: "encodeURI" as NSString)
            cayObject.setObject(encodeURIComponentBlock, forKeyedSubscript: "encodeURIComponent" as NSString)
            cayObject.setObject(md5Block, forKeyedSubscript: "md5Encode" as NSString)
            cayObject.setObject(sha256Block, forKeyedSubscript: "sha256Encode" as NSString)
            cayObject.setObject(base64EncodeBlock, forKeyedSubscript: "base64Encode" as NSString)
            cayObject.setObject(base64DecodeBlock, forKeyedSubscript: "base64Decode" as NSString)
            cayObject.setObject(toastBlock, forKeyedSubscript: "toast" as NSString)
            context.setObject(cayObject, forKeyedSubscript: "cay" as NSString)
        }
    }
}
