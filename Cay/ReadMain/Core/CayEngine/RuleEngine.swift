import Foundation
import SwiftSoup





nonisolated struct RuleInput {
    var html: String?
    var json: JSONValue?
    var text: String?

    static func html(_ s: String) -> RuleInput { RuleInput(html: s, json: nil, text: s) }
    static func json(_ v: JSONValue) -> RuleInput { RuleInput(html: nil, json: v, text: v.text) }
    static func plain(_ s: String) -> RuleInput { RuleInput(html: nil, json: nil, text: s) }

    var textValue: String {
        if let text { return text }
        if let html { return RuleEngine.plainText(fromHTML: html) }
        if let json { return json.text }
        return ""
    }
}

nonisolated protocol JSEvaluating: AnyObject {
    func evaluateRuleExpression(code: String, value: JSONValue, ctx: [String: Any]) throws -> JSONValue
}

nonisolated enum RuleError: LocalizedError {
    case invalidRegex(String)
    case css(String)
    case evaluation(String)

    var errorDescription: String? {
        switch self {
        case .invalidRegex(let p): return "正则无效：\(p)"
        case .css(let m): return "CSS 解析失败：\(m)"
        case .evaluation(let m): return m
        }
    }
}

/// 规则变量存储（@put / @get），引用语义，供一次操作内多个字段规则共享。
nonisolated final class RuleVariables: @unchecked Sendable {
    var values: [String: JSONValue] = [:]
    init() {}
}

nonisolated struct RuleEngine {
    var baseUrl: String
    var ctx: [String: Any]
    var js: JSEvaluating?
    var variables: RuleVariables?

    var listMode: Bool = false
    
    
    var allowJS: Bool = true

    

    
    func evaluate(_ rule: CayRule, on input: RuleInput, applyPostProcessing: Bool = true) throws -> JSONValue {
        switch rule {
        case .text(let s):
            let value = try evaluateString(s, on: input)
            return applyInlineReplace(value, raw: s)
        case .object(let obj):
            var value = try evaluateString(obj.rule ?? "", on: input)
            if applyPostProcessing {
                value = applyInlineReplace(value, raw: obj.rule ?? "")
            }
            guard applyPostProcessing else { return value }
            if let replace = obj.replace { value = Self.applyReplace(value, replace) }
            if let join = obj.join, case .array(let arr) = value {
                value = .string(arr.map { $0.text }.joined(separator: join))
            }
            if let code = obj.js, !code.isEmpty, let js {
                let result = try js.evaluateRuleExpression(code: code, value: value, ctx: ctx)
                value = result
            }
            let text = value.text
            if !text.isEmpty {
                var composed = text
                if let p = obj.prefix { composed = p + composed }
                if let s = obj.suffix { composed += s }
                if composed != text { value = .string(composed) }
            }
            return value
        }
    }

    
    func evaluateString(_ raw: String, on input: RuleInput) throws -> JSONValue {
        let rule = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if rule.isEmpty { return .null }

        
        
        
        if rule.hasPrefix("@js:") {
            guard allowJS else {
                throw RuleError.evaluation(
                    "cay.rule 不执行 JavaScript：@js: 只能出现在字段规则或 CayRule.js 里。")
            }
            return try evaluateJS(String(rule.dropFirst("@js:".count)), on: input)
        }

        
        if rule.hasPrefix("@get:") {
            let body = String(rule.dropFirst("@get:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
            let name = body.components(separatedBy: "##")[0].trimmingCharacters(in: .whitespacesAndNewlines)
            return applyInlineReplace(variables?.values[name] ?? .null, raw: rule)
        }
        if rule.hasPrefix("@put:") {
            let body = String(rule.dropFirst("@put:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
            let head = body.components(separatedBy: "##")[0].trimmingCharacters(in: .whitespacesAndNewlines)
            if let eq = head.firstIndex(of: "=") {
                let name = String(head[..<eq]).trimmingCharacters(in: .whitespacesAndNewlines)
                let expr = String(head[head.index(after: eq)...]).trimmingCharacters(in: .whitespacesAndNewlines)
                let value = try evaluateString(expr, on: input)
                if !name.isEmpty { variables?.values[name] = value }
                return applyInlineReplace(value, raw: rule)
            }
            let value = try evaluateString(head, on: input)
            variables?.values["result"] = value
            return applyInlineReplace(value, raw: rule)
        }

        if let parts = Self.splitTopLevel(rule, separator: "||"), parts.count > 1 {
            for part in parts {
                let value = try evaluateString(part, on: input)
                if !value.isEmptyValue { return value }
            }
            return .null
        }
        if let parts = Self.splitTopLevel(rule, separator: "&&"), parts.count > 1 {
            var results: [JSONValue] = []
            for part in parts {
                let value = try evaluateString(part, on: input)
                if case .array(let arr) = value { results.append(contentsOf: arr) }
                else if !value.isNull { results.append(value) }
            }
            return Self.collapse(results)
        }

        // 内联 `上游规则@js:表达式`：先算左侧规则，把结果作为 result/value 喂给右侧 JS。
        // 兼容从其它阅读器迁移来的书源（如 "$.id@js:'https://x.com/book?id='+result"）。
        // 放在 ||/&& 拆分之后：每段各自处理内联，避免把整条带 || 的规则误判为一段 JS。
        if let jsMark = Self.rangeOfInlineJS(rule) {
            guard allowJS, let js else {
                throw RuleError.evaluation("当前上下文不支持内联 @js: 规则")
            }
            let upstreamRaw = String(rule[rule.startIndex..<jsMark.lowerBound])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let code = String(rule[jsMark.upperBound...])
            let upstream = upstreamRaw.isEmpty
                ? (input.json ?? .string(input.textValue))
                : try evaluateString(upstreamRaw, on: input)
            return try js.evaluateRuleExpression(code: code, value: upstream, ctx: ctx)
        }

        // 前缀识别大小写不敏感，与规则协议一致（@css:/@CSS:、@json:/@Json:、@xpath:/@XPath:）。
        let lowered = rule.lowercased()
        if lowered.hasPrefix("@css:") {
            let body = String(rule.dropFirst("@css:".count))
            return try evaluateCSS(body, on: input)
        }
        if lowered.hasPrefix("@xpath:") {
            let path = String(rule.dropFirst("@xpath:".count))
            return try evaluateXPath(path, on: input)
        }
        if lowered.hasPrefix("@json:") {
            let path = String(rule.dropFirst("@json:".count))
            return try evaluateJSONPath(path, on: input)
        }
        if lowered.hasPrefix("@regex:") {
            let pattern = String(rule.dropFirst("@regex:".count))
            return try evaluateRegex(pattern, on: input)
        }
        if rule.hasPrefix("$") {
            return try evaluateJSONPath(rule, on: input)
        }
        // XPath 特征明显（/ 或 // 开头），无需独立标头。
        if rule.hasPrefix("//") || rule.hasPrefix("/") {
            return try evaluateXPath(rule, on: input)
        }
        if TemplateEngine.hasTemplate(rule) {
            let rendered = TemplateEngine.render(rule, ctx: ctx, node: input.json, baseUrl: baseUrl)
            return .string(rendered)
        }
        return .string(rule)
    }

    

    func evaluateCSS(_ body: String, on input: RuleInput) throws -> JSONValue {
        let (selector, method) = Self.splitCSSMethod(body)
        guard let html = input.html ?? input.text else { return .null }
        do {
            let doc: SwiftSoup.Document
            if html.contains("<html") || html.contains("<body") || html.contains("<HTML") {
                doc = try SwiftSoup.parse(html)
            } else {
                doc = try SwiftSoup.parseBodyFragment(html)
            }
            let elements = try doc.select(selector)
            if elements.isEmpty { return .null }
            var results: [JSONValue] = []
            for element in elements.array() {
                let value = try Self.extractValue(from: element, method: method, baseUrl: baseUrl)
                results.append(.string(value))
            }
            return Self.collapse(results)
        } catch {
            throw RuleError.css(error.localizedDescription)
        }
    }

    
    /// XPath 取值：单值返回 text/属性，多值折叠为数组。
    func evaluateXPath(_ path: String, on input: RuleInput) throws -> JSONValue {
        guard let html = input.html ?? input.text else { return .null }
        do {
            let nodes = try XPathEngine.select(path, from: html)
            return Self.collapse(nodes.map { .string($0.stringValue) })
        } catch {
            throw RuleError.evaluation("XPath 解析失败：\(error.localizedDescription)")
        }
    }

    /// XPath 列表节点：返回每个命中元素的 outerHtml。
    func extractXPathNodes(_ path: String, from html: String) throws -> [RuleInput] {
        do {
            return try XPathEngine.selectNodes(path, from: html).map { .html(try $0.outerHtml()) }
        } catch {
            throw RuleError.evaluation("XPath 列表解析失败：\(error.localizedDescription)")
        }
    }

    func extractCSSNodes(_ selector: String, from html: String) throws -> [RuleInput] {
        do {
            let doc: SwiftSoup.Document
            if html.contains("<html") || html.contains("<body") {
                doc = try SwiftSoup.parse(html)
            } else {
                doc = try SwiftSoup.parseBodyFragment(html)
            }
            return try doc.select(selector).array().map { RuleInput.html(try $0.outerHtml()) }
        } catch {
            throw RuleError.css(error.localizedDescription)
        }
    }

    private static func splitCSSMethod(_ body: String) -> (String, String) {
        if let range = body.range(of: "@", options: .backwards) {
            let selector = String(body[body.startIndex..<range.lowerBound])
            let method = String(body[range.upperBound...])
            if !selector.isEmpty {
                return (selector, method.isEmpty ? "text" : method)
            }
        }
        return (body, "text")
    }

    static func extractValue(from element: SwiftSoup.Element, method: String, baseUrl: String) throws -> String {
        switch method {
        case "text": return try element.text()
        case "ownText": return try element.ownText()
        case "html": return try element.html()
        case "outerHtml": return try element.outerHtml()
        case "textNodes":
            return element.getChildNodes().compactMap { ($0 as? SwiftSoup.TextNode)?.getWholeText() }.joined()
        default:
            let value = try element.attr(method)
            return absolutize(value, baseUrl: baseUrl, attribute: method)
        }
    }

    static func absolutize(_ value: String, baseUrl: String, attribute: String) -> String {
        guard attribute == "href" || attribute == "src" else { return value }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return trimmed }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") { return trimmed }
        if lower.hasPrefix("javascript:") || lower.hasPrefix("data:") || lower.hasPrefix("#") { return trimmed }
        guard let base = URL(string: baseUrl) else { return trimmed }
        return URL(string: trimmed, relativeTo: base)?.absoluteString ?? trimmed
    }

    

    func evaluateJSONPath(_ path: String, on input: RuleInput) throws -> JSONValue {
        var node = input.json
        
        
        
        if let existing = node, case .string(let s) = existing, let parsed = JSONValue.parse(s) {
            node = parsed
        }
        if node == nil, let text = input.text ?? input.html, let parsed = JSONValue.parse(text) {
            node = parsed
        }
        guard let root = node else { return .null }
        let results = JSONPath(path).evaluate(on: root)
        return Self.collapse(results)
    }

    

    func evaluateRegex(_ pattern: String, on input: RuleInput) throws -> JSONValue {
        let text = input.textValue
        guard !text.isEmpty else { return .null }
        let regex: NSRegularExpression
        do {
            regex = try NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators])
        } catch {
            throw RuleError.invalidRegex(pattern)
        }
        let range = NSRange(text.startIndex..., in: text)
        let matches = regex.matches(in: text, options: [], range: range)
        if matches.isEmpty { return .null }
        var results: [JSONValue] = []
        for match in matches {
            if match.numberOfRanges > 1, let r = Range(match.range(at: 1), in: text) {
                results.append(.string(String(text[r])))
            } else if let r = Range(match.range, in: text) {
                results.append(.string(String(text[r])))
            }
        }
        return Self.collapse(results)
    }

    

    func evaluateJS(_ code: String, on input: RuleInput) throws -> JSONValue {
        guard let js else { throw RuleError.evaluation("当前上下文不支持 @js 规则") }
        let value: JSONValue
        if let json = input.json { value = json }
        else if let text = input.text { value = .string(text) }
        else { value = .null }
        return try js.evaluateRuleExpression(code: code, value: value, ctx: ctx)
    }

    

    static func collapse(_ results: [JSONValue]) -> JSONValue {
        if results.isEmpty { return .null }
        if results.count == 1 { return results[0] }
        return .array(results)
    }

    static func applyReplace(_ value: JSONValue, _ pairs: [[String]]) -> JSONValue {
        func fix(_ input: String) -> String {
            var out = input
            for pair in pairs where pair.count >= 2 {
                guard let regex = try? NSRegularExpression(pattern: pair[0]) else { continue }
                let range = NSRange(out.startIndex..., in: out)
                out = regex.stringByReplacingMatches(in: out, options: [], range: range, withTemplate: pair[1])
            }
            return out
        }
        switch value {
        case .string(let s): return .string(fix(s))
        case .array(let arr): return .array(arr.map { $0.stringValue.map { .string(fix($0)) } ?? $0 })
        default: return value
        }
    }

    /// 查找内联 `@js:` 的位置（跳过单/双引号字符串内的匹配）。
    /// 用于 `$.id@js:'https://x.com/'+result` 这类「上游规则 + JS 后处理」语法。
    static func rangeOfInlineJS(_ text: String) -> Range<String.Index>? {
        let marker = "@js:"
        var inSingle = false
        var inDouble = false
        var i = text.startIndex
        while i < text.endIndex {
            let ch = text[i]
            if ch == "'" && !inDouble { inSingle.toggle() }
            else if ch == "\"" && !inSingle { inDouble.toggle() }
            else if !inSingle && !inDouble && ch == "@" {
                let rest = text[i...]
                if rest.hasPrefix(marker) {
                    let end = text.index(i, offsetBy: marker.count)
                    return i..<end
                }
            }
            i = text.index(after: i)
        }
        return nil
    }

    
    static func splitTopLevel(_ text: String, separator: String) -> [String]? {
        var parts: [String] = []
        var current = ""
        var depth = 0
        var inSingle = false
        var inDouble = false
        var i = text.startIndex
        let sepChars = Array(separator)
        while i < text.endIndex {
            let ch = text[i]
            if ch == "{" { depth += 1 }
            if ch == "}" { depth = max(0, depth - 1) }
            if ch == "'" && depth == 0 { inSingle.toggle() }
            if ch == "\"" && depth == 0 { inDouble.toggle() }
            if depth == 0 && !inSingle && !inDouble && ch == sepChars[0] {
                let next = text.index(after: i)
                if sepChars.count == 1 || (next < text.endIndex && text[next] == sepChars[1]) {
                    parts.append(current)
                    current = ""
                    i = text.index(i, offsetBy: sepChars.count)
                    continue
                }
            }
            current.append(ch)
            i = text.index(after: i)
        }
        if parts.isEmpty { return nil }
        parts.append(current)
        return parts.map { $0.trimmingCharacters(in: .whitespaces) }
    }

    
    static func plainText(fromHTML html: String) -> String {
        if let doc = try? SwiftSoup.parseBodyFragment(html) {
            _ = try? doc.select("script, style").remove()
            return (try? doc.text()) ?? html
        }
        return html
    }

    /// 内嵌正则替换：`规则##正则##替换##`，末尾 `###` 表示全局替换（默认只替换首处）。
    /// 两个 `##` 之间为正则，其后到 `###` 或结尾为替换串；仅一个 `##` 时为删除匹配。
    private func applyInlineReplace(_ value: JSONValue, raw: String) -> JSONValue {
        guard raw.contains("##"), !raw.hasPrefix("@js:") else { return value }
        let markers = raw.components(separatedBy: "###")
        let head = markers[0]
        let pairs = head.components(separatedBy: "##")
        guard pairs.count >= 2 else { return value }
        var replacements: [[String]] = []
        var idx = 1
        while idx + 1 < pairs.count {
            let pattern = pairs[idx]
            let template = pairs[idx + 1]
            if !pattern.isEmpty { replacements.append([pattern, template]) }
            idx += 2
        }
        if replacements.isEmpty { return value }
        return Self.applyReplace(value, replacements)
    }
}
