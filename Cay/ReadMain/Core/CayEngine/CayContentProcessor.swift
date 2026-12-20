import Foundation

// MARK: - Cay 内容处理
//
// 正文后处理：套用 cay 替换净化规则（cay-replace-rules.json，文件头 `replace-rules/1`）。
// 这是 Cay 5 套规则体系里的「替换净化规则」。

nonisolated enum CayContentProcessor {

    /// 对正文套用替换净化规则。
    /// - Parameters:
    ///   - content: 原始正文（HTML 或纯文本）
    ///   - rulesJson: 可选的规则 JSON（`[{"pattern":"...","replacement":"...","mode":"..."}]`）。
    ///                为空时使用 Cay 内置/用户已保存的规则库。
    static func apply(content: String, rulesJson: String?) -> String {
        var rules = loadRules(from: rulesJson)
        if rules.isEmpty {
            rules = CayReplaceRuleStore.shared.activeRules()
        }
        guard !rules.isEmpty else { return content }

        var out = content
        for rule in rules {
            out = apply(rule: rule, to: out)
        }
        return out
    }

    /// 单条规则应用。
    static func apply(rule: CayReplaceRule, to text: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: rule.pattern) else { return text }
        let ns = text as NSString
        switch rule.mode {
        case .replace:
            return regex.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: ns.length),
                                                  withTemplate: rule.replacement)
        case .removeLine:
            // 整行删除：命中即删除该行
            let range = NSRange(location: 0, length: ns.length)
            var kept: [String] = []
            text.enumerateLines { line, _ in
                let full = NSRange(location: 0, length: (line as NSString).length)
                if regex.firstMatch(in: line, range: full) == nil {
                    kept.append(line)
                }
            }
            return kept.joined(separator: "\n")
        }
    }

    /// 解析外部规则 JSON。
    private static func loadRules(from json: String?) -> [CayReplaceRule] {
        guard let json, !json.isEmpty,
              let data = json.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) else { return [] }

        var raw: [[String: Any]] = []
        if let dict = obj as? [String: Any] {
            if let arr = dict["rules"] as? [[String: Any]] { raw = arr }
            else { raw = [dict] }
        } else if let arr = obj as? [[String: Any]] {
            raw = arr
        }

        return raw.enumerated().map { idx, item in
            let pattern = item["pattern"] as? String ?? ""
            let mode: CayReplaceMode = {
                switch (item["mode"] as? String)?.lowercased() {
                case "removeline": return .removeLine
                default: return .replace
                }
            }()
            return CayReplaceRule(
                id: item["id"] as? String ?? "cay.replace.inline.\(idx)",
                name: item["name"] as? String ?? "内联规则",
                pattern: pattern,
                replacement: item["replacement"] as? String ?? "",
                mode: mode,
                builtin: false,
                enabled: item["enabled"] as? Bool ?? true
            )
        }.filter { !$0.pattern.isEmpty }
    }
}
