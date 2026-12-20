import Foundation

/// Platform User-Agent & timeout settings read from iOS preferences.
nonisolated enum NetworkConstants {

    private static let _defaultUserAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/128.0.0.0 Safari/537.36"

    static var defaultUserAgent: String {
        let custom = UserDefaults.standard.string(forKey: "customUserAgent") ?? ""
        return custom.isEmpty ? _defaultUserAgent : custom
    }

    static var fullUserAgent: String { defaultUserAgent }

    /// 用户配置的解析超时（秒），范围 5-60s，默认 15s
    static var userTimeout: TimeInterval {
        let stored = UserDefaults.standard.double(forKey: "parsingTimeout")
        return stored > 0 ? min(max(stored, 5), 60) : 15
    }

    static var requestTimeout: TimeInterval { userTimeout }
    static var resourceTimeout: TimeInterval { userTimeout }

    static let imageRequestTimeout: TimeInterval = 30
    static let imageResourceTimeout: TimeInterval = 60
}
