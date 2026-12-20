import Foundation

struct ReaderReplaceRuleDraft: Identifiable, Equatable {
    let id = UUID()
    let sourceText: String
}

enum ReaderReplaceRuleCreation {
    static func makeRule(pattern: String, replacement: String) -> ReplaceRule {
        ReplaceRule(
            name: "阅读页添加: \(String(pattern.prefix(20)))",
            pattern: pattern,
            replacement: replacement,
            isRegex: false,
            enabled: true
        )
    }

    @discardableResult
    static func enableReplaceRuleIfNeeded(_ useReplaceRule: inout Int?) -> Bool {
        guard (useReplaceRule ?? 0) == 0 else { return false }
        useReplaceRule = 1
        return true
    }
}
