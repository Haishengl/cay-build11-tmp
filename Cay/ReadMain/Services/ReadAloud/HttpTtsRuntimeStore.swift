import Foundation

/// Single-source-of-truth HttpTTS runtime state adapter backed exclusively by `CayStateStore`.
nonisolated final class HttpTtsRuntimeStore: @unchecked Sendable {
    static let shared = HttpTtsRuntimeStore()

    private let stateStore: CayStateStore

    init(stateStore: CayStateStore = .shared) {
        self.stateStore = stateStore
    }

    private func sourceKey(_ sourceID: Int64) -> String { "httpTts:\(sourceID)" }
    private func cacheKey(_ key: String, sourceID: Int64) -> String { "ttsCache_\(sourceID)_\(key)" }

    func loginInfo(sourceID: Int64) -> String? {
        stateStore.getLoginInfo(sourceKey: sourceKey(sourceID))
    }

    func loginInfoMap(sourceID: Int64) -> [String: String] {
        decodeMap(loginInfo(sourceID: sourceID))
    }

    func setLoginInfo(_ value: String?, sourceID: Int64) {
        stateStore.putLoginInfo(sourceKey: sourceKey(sourceID), value: value)
    }

    func setLoginInfoMap(_ value: [String: String], sourceID: Int64) throws {
        let data = try JSONSerialization.data(withJSONObject: value, options: .sortedKeys)
        setLoginInfo(String(decoding: data, as: UTF8.self), sourceID: sourceID)
    }

    func loginHeader(sourceID: Int64) -> String? {
        stateStore.getLoginHeader(sourceKey: sourceKey(sourceID))
    }

    func loginHeaderMap(sourceID: Int64) -> [String: String] {
        decodeMap(loginHeader(sourceID: sourceID))
    }

    func setLoginHeader(_ value: String?, sourceID: Int64) {
        stateStore.putLoginHeader(sourceKey: sourceKey(sourceID), value: value)
    }

    func setLoginHeaderMap(_ value: [String: String], sourceID: Int64) throws {
        let data = try JSONSerialization.data(withJSONObject: value, options: .sortedKeys)
        setLoginHeader(String(decoding: data, as: UTF8.self), sourceID: sourceID)
    }

    func sourceVariable(sourceID: Int64) -> String? {
        stateStore.getSourceVariable(sourceKey: sourceKey(sourceID))
    }

    func setSourceVariable(_ value: String?, sourceID: Int64) {
        stateStore.putSourceVariable(sourceKey: sourceKey(sourceID), value: value)
    }

    func value(for key: String, sourceID: Int64) -> String? {
        stateStore.getSourceVariableEntry(sourceKey: sourceKey(sourceID), name: key)
    }

    func setValue(_ value: String?, for key: String, sourceID: Int64) {
        stateStore.putSourceVariableEntry(sourceKey: sourceKey(sourceID), name: key, value: value)
    }

    func cacheValue(for key: String, sourceID: Int64) -> String? {
        stateStore.getKV(key: cacheKey(key, sourceID: sourceID))?.value
    }

    func setCacheValue(_ value: String?, for key: String, sourceID: Int64) {
        let k = cacheKey(key, sourceID: sourceID)
        if let value { stateStore.setKV(key: k, value: value) } else { stateStore.deleteKV(key: k) }
    }

    func clearAuthentication(sourceID: Int64) {
        stateStore.putLoginInfo(sourceKey: sourceKey(sourceID), value: nil)
        stateStore.putLoginHeader(sourceKey: sourceKey(sourceID), value: nil)
    }

    func clearAll(sourceID: Int64) {
        clearAuthentication(sourceID: sourceID)
        stateStore.clearSourceState(sourceKey: sourceKey(sourceID))
        stateStore.deleteKVPrefix(cacheKey("", sourceID: sourceID))
    }

    private func decodeMap(_ value: String?) -> [String: String] {
        guard let value, !value.isEmpty,
              let data = value.data(using: .utf8),
              let raw = try? JSONSerialization.jsonObject(with: data, options: [.json5Allowed]) as? [String: Any] else {
            return [:]
        }
        var out: [String: String] = [:]
        for (k, v) in raw where !(v is NSNull) {
            if let s = v as? String {
                out[k] = s
            } else if let n = v as? NSNumber {
                out[k] = CFGetTypeID(n) == CFBooleanGetTypeID() ? (n.boolValue ? "true" : "false") : n.stringValue
            } else if JSONSerialization.isValidJSONObject(v),
                      let nested = try? JSONSerialization.data(withJSONObject: v, options: [.sortedKeys]) {
                out[k] = String(decoding: nested, as: UTF8.self)
            } else {
                out[k] = "\(v)"
            }
        }
        return out
    }
}
