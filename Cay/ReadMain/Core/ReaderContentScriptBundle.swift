import CryptoKit
import Foundation

/// 用户 JS 钩子包。阅读器页面的 CSP 禁止 eval，脚本由原生侧通过 `evaluateJavaScript` 注入：
/// 每个脚本（规则 match、样式 decorate、正文 paragraph/chapter）被包成 `CayExt.define(kind, id, function (api) { … })`，页面里 `bundleHash` 相同则跳过。
/// 语法错误的脚本会被跳过（否则整个包都无法执行），编辑器会单独提示。
struct ReaderContentScriptBundle: Codable, Equatable, Hashable, Sendable {
    let hash: String
    let source: String

    static let empty = ReaderContentScriptBundle(hash: "", source: "")

    var isEmpty: Bool { hash.isEmpty }

    static func make(_ resolved: HighlightLibrary.Resolved) -> ReaderContentScriptBundle {
        var definitions: [(kind: String, id: String, script: String)] = resolved.rules
            .map(\.rule)
            .filter(\.hasScript)
            .map { ("rule", $0.id, $0.script) }
        definitions += resolved.styles.filter(\.hasScript).map { ("style", $0.id, $0.script) }
        definitions += resolved.snippets.filter(\.hasScript).map { ("global", $0.id, $0.script) }
        guard !definitions.isEmpty else { return .empty }

        var hasher = SHA256()
        for definition in definitions {
            hasher.update(data: Data("\(definition.kind)\u{0}\(definition.id)\u{0}\(definition.script)\u{0}".utf8))
        }
        let hash = hasher.finalize().prefix(12).map { String(format: "%02x", $0) }.joined()
        if let cached = cache[hash] { return cached }

        var lines = [
            "(() => {",
            "const ext = globalThis.CayExt;",
            "if (!ext || ext.bundleHash === \(jsonString(hash))) return;",
            "ext.reset(\(jsonString(hash)));"
        ]
        for definition in definitions {
            if let error = HighlightRuleValidator.scriptError(definition.script) {
                Logger.warning("[ReaderExt] skip script \(definition.kind):\(definition.id): \(error)", module: .reader)
                lines.append("ext.report(\(jsonString(definition.kind)), \(jsonString(definition.id)), \(jsonString("脚本语法错误：\(error)")));")
                continue
            }
            lines.append("ext.define(\(jsonString(definition.kind)), \(jsonString(definition.id)), function (api) {\n\(definition.script)\n});")
        }
        lines.append("})();")
        let bundle = ReaderContentScriptBundle(hash: hash, source: lines.joined(separator: "\n"))
        if cache.count > 64 { cache.removeAll() }
        cache[hash] = bundle
        return bundle
    }

    /// 用于让页面在没有任何脚本时清掉之前注入的钩子。
    static let resetSource = "globalThis.CayExt && globalThis.CayExt.bundleHash !== '' && globalThis.CayExt.reset('');"

    var injectionSource: String { isEmpty ? Self.resetSource : source }

    private static var cache: [String: ReaderContentScriptBundle] = [:]

    private static func jsonString(_ value: String) -> String {
        guard let data = try? JSONEncoder().encode(value), let string = String(data: data, encoding: .utf8) else {
            return "\"\""
        }
        return string
    }
}
