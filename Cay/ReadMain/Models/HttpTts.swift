import Foundation

// MARK: - TTS模型
nonisolated struct HttpTts: Codable, Identifiable, Sendable {
    /// 唯一数字 ID（与 cay 兼容）
    var numericId: Int64
    var name: String
    var url: String
    var contentType: String?       // 响应 Content-Type 校验正则（排除非音频响应）
    var concurrentRate: String?
    var enabledCookieJar: Bool?
    var loginUrl: String?
    var loginUi: String?
    var header: String?            // 请求头 JSON
    var jsLib: String?             // JS 库代码
    var loginCheckJs: String?      // 登录检查 JS
    var lastUpdateTime: TimeInterval?
    var enabled: Bool?             // 是否启用
    
    // MARK: - Identifiable
    var id: Int64 { numericId }
    
    // MARK: - CodingKeys（向后兼容旧 JSON 缺少新字段）
    enum CodingKeys: String, CodingKey {
        case numericId = "id"
        case name, url, contentType, concurrentRate
        case enabledCookieJar, loginUrl, loginUi, header
        case jsLib, loginCheckJs, lastUpdateTime, enabled
        case cay
    }
    
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedName = try container.decode(String.self, forKey: .name)
        self.name = decodedName
        if let numericID = try? container.decode(Int64.self, forKey: .numericId) {
            self.numericId = numericID
        } else if let stringID = try? container.decode(String.self, forKey: .numericId),
                  !stringID.isEmpty {
            self.numericId = Int64(stringID) ?? Self.stableNumericId(for: stringID)
        } else {
            self.numericId = Self.stableNumericId(for: decodedName)
        }
        self.url = try container.decode(String.self, forKey: .url)
        self.contentType = try container.decodeIfPresent(String.self, forKey: .contentType)
        self.concurrentRate = try container.decodeIfPresent(String.self, forKey: .concurrentRate)
        self.enabledCookieJar = try container.decodeIfPresent(Bool.self, forKey: .enabledCookieJar)
        self.loginUrl = try container.decodeIfPresent(String.self, forKey: .loginUrl)
        self.loginUi = try container.decodeIfPresent(String.self, forKey: .loginUi)
        self.header = try container.decodeIfPresent(String.self, forKey: .header)
        self.jsLib = try container.decodeIfPresent(String.self, forKey: .jsLib)
        self.loginCheckJs = try container.decodeIfPresent(String.self, forKey: .loginCheckJs)
        self.lastUpdateTime = try container.decodeIfPresent(TimeInterval.self, forKey: .lastUpdateTime)
        self.enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(1, forKey: .cay)
        try container.encode(numericId, forKey: .numericId)
        try container.encode(name, forKey: .name)
        try container.encode(url, forKey: .url)
        try container.encodeIfPresent(contentType, forKey: .contentType)
        try container.encodeIfPresent(concurrentRate, forKey: .concurrentRate)
        try container.encodeIfPresent(enabledCookieJar, forKey: .enabledCookieJar)
        try container.encodeIfPresent(loginUrl, forKey: .loginUrl)
        try container.encodeIfPresent(loginUi, forKey: .loginUi)
        try container.encodeIfPresent(header, forKey: .header)
        try container.encodeIfPresent(jsLib, forKey: .jsLib)
        try container.encodeIfPresent(loginCheckJs, forKey: .loginCheckJs)
        try container.encodeIfPresent(lastUpdateTime, forKey: .lastUpdateTime)
        try container.encodeIfPresent(enabled, forKey: .enabled)
    }

    init(numericId: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
         name: String, url: String,
         contentType: String? = nil, concurrentRate: String? = nil,
         enabledCookieJar: Bool? = nil, loginUrl: String? = nil,
         loginUi: String? = nil, header: String? = nil,
         jsLib: String? = nil, loginCheckJs: String? = nil,
         lastUpdateTime: TimeInterval? = nil, enabled: Bool? = true) {
        self.numericId = numericId
        self.name = name
        self.url = url
        self.contentType = contentType
        self.concurrentRate = concurrentRate
        self.enabledCookieJar = enabledCookieJar
        self.loginUrl = loginUrl
        self.loginUi = loginUi
        self.header = header
        self.jsLib = jsLib
        self.loginCheckJs = loginCheckJs
        self.lastUpdateTime = lastUpdateTime
        self.enabled = enabled
    }
    
    /// 是否包含 JS 脚本（@js: 前缀、<js> 标签、或 {{}} 内含 JS 表达式）
    var hasJsScript: Bool {
        url.contains("@js:") || url.contains("<js>") || url.contains("{{")
    }

    static func stableNumericId(for value: String) -> Int64 {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in value.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return Int64(hash & UInt64(Int64.max))
    }
}
