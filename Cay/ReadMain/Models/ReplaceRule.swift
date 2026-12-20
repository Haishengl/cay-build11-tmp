import Foundation

nonisolated extension CodingUserInfoKey {
    static let replaceRuleStrictImportValidation = CodingUserInfoKey(rawValue: "replaceRuleStrictImportValidation")!
}

// MARK: - 替换规则模型（1:1 对齐上游 Cay ReplaceRule.kt Schema：Int64 id + isEnabled）
nonisolated struct ReplaceRule: Codable, Identifiable, Equatable, Sendable {
    var id: Int64
    var name: String
    var pattern: String
    var replacement: String
    var isRegex: Bool?
    var enabled: Bool?
    var scope: String?
    var scopeTitle: Bool?         // 是否应用于标题（默认 false，对齐上游 Cay ReplaceRule.kt）
    var scopeContent: Bool?       // 是否应用于正文（默认 true）
    var excludeScope: String?     // 排除范围（匹配的书名/源名不执行替换）
    var timeoutMillisecond: Int?  // 正则超时（毫秒），防止灾难性回溯
    var order: Int?
    var group: String?

    var isEnabledValue: Bool { enabled ?? true }
    var appliesToTitle: Bool { scopeTitle ?? false }
    var appliesToContent: Bool { scopeContent ?? true }

    private static let lastGeneratedIdState = LockedState<Int64>(0)

    static func nextNumericId() -> Int64 {
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        return lastGeneratedIdState.withValue { last in
            let next = max(nowMs, last + 1)
            last = next
            return next
        }
    }

    static func stableNumericId(for raw: String) -> Int64 {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let direct = Int64(trimmed) { return direct }
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in trimmed.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        let positive = Int64(hash & UInt64(Int64.max))
        return positive == 0 ? 1 : positive
    }

    /// 便捷初始化器 — 自动生成单调 Int64 ID（对齐上游 Cay）
    init(
        id: Int64 = ReplaceRule.nextNumericId(),
        name: String,
        pattern: String,
        replacement: String = "",
        isRegex: Bool? = false,
        enabled: Bool? = true,
        scope: String? = nil,
        scopeTitle: Bool? = nil,
        scopeContent: Bool? = nil,
        excludeScope: String? = nil,
        timeoutMillisecond: Int? = nil,
        order: Int? = 0,
        group: String? = nil
    ) {
        self.id = id
        self.name = name
        self.pattern = pattern
        self.replacement = replacement
        self.isRegex = isRegex
        self.enabled = enabled
        self.scope = scope
        self.scopeTitle = scopeTitle
        self.scopeContent = scopeContent
        self.excludeScope = excludeScope
        self.timeoutMillisecond = timeoutMillisecond
        self.order = order
        self.group = group
    }

    // MARK: - 自定义解码（同时兼容上游 Cay Int64/isEnabled 与旧版 UUID/enabled JSON）

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let requiresStrictImportValidation = decoder.userInfo[.replaceRuleStrictImportValidation] as? Bool == true

        if let intId = try? container.decode(Int64.self, forKey: .id) {
            self.id = intId
        } else if let stringId = try? container.decode(String.self, forKey: .id), !stringId.isEmpty {
            self.id = Self.stableNumericId(for: stringId)
        } else {
            self.id = Self.nextNumericId()
        }

        self.name = (try? container.decode(String.self, forKey: .name)) ?? ""
        if requiresStrictImportValidation {
            let decodedPattern = try container.decode(String.self, forKey: .pattern)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !decodedPattern.isEmpty else {
                throw DecodingError.dataCorruptedError(
                    forKey: .pattern,
                    in: container,
                    debugDescription: "导入替换规则时，pattern 不能为空"
                )
            }
            self.pattern = decodedPattern
        } else {
            self.pattern = (try? container.decode(String.self, forKey: .pattern)) ?? ""
        }
        self.replacement = (try? container.decode(String.self, forKey: .replacement)) ?? ""
        self.isRegex = try? container.decode(Bool.self, forKey: .isRegex)
        self.scope = try? container.decode(String.self, forKey: .scope)
        self.scopeTitle = try? container.decode(Bool.self, forKey: .scopeTitle)
        self.scopeContent = try? container.decode(Bool.self, forKey: .scopeContent)
        self.excludeScope = try? container.decode(String.self, forKey: .excludeScope)
        self.timeoutMillisecond = try? container.decode(Int.self, forKey: .timeoutMillisecond)
        self.order = try? container.decode(Int.self, forKey: .order)
        self.group = try? container.decode(String.self, forKey: .group)

        if let isEnabled = try? container.decode(Bool.self, forKey: .isEnabled) {
            self.enabled = isEnabled
        } else if let enabled = try? container.decode(Bool.self, forKey: .enabled) {
            self.enabled = enabled
        } else {
            self.enabled = true
        }
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, pattern, replacement, isRegex, isEnabled, scope, order, group
        case scopeTitle, scopeContent, excludeScope, timeoutMillisecond
        case enabled  // 仅向后兼容旧版 JSON 解码
    }

    // MARK: - 自定义编码（1:1 输出上游规范字段名 id: Int64 + isEnabled: Bool，消除 Kotlin 胶水）

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(pattern, forKey: .pattern)
        try container.encode(replacement, forKey: .replacement)
        try container.encodeIfPresent(isRegex, forKey: .isRegex)
        try container.encodeIfPresent(enabled, forKey: .isEnabled)
        try container.encodeIfPresent(scope, forKey: .scope)
        try container.encodeIfPresent(scopeTitle, forKey: .scopeTitle)
        try container.encodeIfPresent(scopeContent, forKey: .scopeContent)
        try container.encodeIfPresent(excludeScope, forKey: .excludeScope)
        try container.encodeIfPresent(timeoutMillisecond, forKey: .timeoutMillisecond)
        try container.encodeIfPresent(order, forKey: .order)
        try container.encodeIfPresent(group, forKey: .group)
    }
}
