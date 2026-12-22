import Foundation


nonisolated struct TemplateEngine {
    var ctx: [String: Any]
    var node: JSONValue?
    var baseUrl: String
    var cssResolver: (([String]) -> [JSONValue])?

    static func render(_ template: String, ctx: [String: Any], node: JSONValue? = nil,
                       baseUrl: String = "", cssResolver: (([String]) -> [JSONValue])? = nil) -> String {
        let engine = TemplateEngine(ctx: ctx, node: node, baseUrl: baseUrl, cssResolver: cssResolver)
        return engine.renderAll(template)
    }

    static func hasTemplate(_ s: String) -> Bool { s.contains("{{") && s.contains("}}") }

    
    
    
    
    private static let urlComponentAllowed = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()")

    func renderAll(_ template: String) -> String {
        var result = ""
        var rest = Substring(template)
        while let open = rest.range(of: "{{") {
            result += rest[rest.startIndex..<open.lowerBound]
            let afterOpen = rest[open.upperBound...]
            guard let close = afterOpen.range(of: "}}") else {
                result += rest[open.lowerBound...]
                return result
            }
            let expr = String(afterOpen[afterOpen.startIndex..<close.lowerBound])
            result += evaluatePipeline(expr)
            rest = afterOpen[close.upperBound...]
        }
        result += rest
        return result
    }

    

    private func evaluatePipeline(_ expr: String) -> String {
        let parts = expr.split(separator: "|", omittingEmptySubsequences: false).map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        guard let first = parts.first else { return "" }
        var value = resolve(first)
        for filter in parts.dropFirst() {
            value = applyFilter(filter, to: value)
        }
        return renderFinal(value)
    }

    private func resolve(_ expr: String) -> JSONValue {
        let text = expr.trimmingCharacters(in: .whitespaces)
        if text.isEmpty { return .null }
        if text.hasPrefix("$") {
            guard let node else { return .null }
            let results = JSONPath(text).evaluate(on: node)
            return results.first ?? .null
        }
        if text.hasPrefix("@css:") {
            let raw = String(text.dropFirst("@css:".count))
            return cssResolver?([raw]).first ?? .null
        }
        if text.hasPrefix("@json:") {
            guard let node else { return .null }
            return JSONPath(String(text.dropFirst("@json:".count))).evaluate(on: node).first ?? .null
        }
        if (text.hasPrefix("'") && text.hasSuffix("'")) || (text.hasPrefix("\"") && text.hasSuffix("\"")) {
            return .string(String(text.dropFirst().dropLast()))
        }
        if let n = Double(text) { return .number(n) }
        return lookupPath(text)
    }

    
    private func lookupPath(_ path: String) -> JSONValue {
        let keys = path.split(separator: ".").map(String.init)
        var current: Any = ctx
        for key in keys {
            if let dict = current as? [String: Any] {
                guard let next = dict[key] else { return .null }
                current = next
            } else if let value = current as? JSONValue, let dict = value.objectValue {
                guard let next = dict[key] else { return .null }
                current = next.any
            } else {
                return .null
            }
        }
        return JSONValue.from(current)
    }

    

    private func applyFilter(_ filter: String, to value: JSONValue) -> JSONValue {
        let name = filter.split(separator: ":", maxSplits: 1).first.map(String.init) ?? filter
        let arg = filter.contains(":") ? String(filter[filter.index(after: filter.firstIndex(of: ":")!)...]) : nil

        switch name {
        case "url":
            return .string(value.text.addingPercentEncoding(withAllowedCharacters: Self.urlComponentAllowed) ?? value.text)
        case "json":
            return .string(Self.jsonQuoted(value.text))
        case "trim":
            return .string(value.text.trimmingCharacters(in: .whitespacesAndNewlines))
        case "lower":
            return .string(value.text.lowercased())
        case "upper":
            return .string(value.text.uppercased())
        case "base64":
            return .string(Data(value.text.utf8).base64EncodedString())
        case "default":
            return value.isEmptyValue ? .string(arg ?? "") : value
        case "mul", "add":
            guard let a = Double(value.text), let b = Double(arg ?? "") else { return .number(0) }
            return .number(name == "mul" ? a * b : a + b)
        default:
            return value
        }
    }

    static func jsonQuoted(_ text: String) -> String {
        var out = "\""
        for ch in text.unicodeScalars {
            switch ch {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default:
                if ch.value < 0x20 {
                    out += String(format: "\\u%04x", ch.value)
                } else {
                    out.unicodeScalars.append(ch)
                }
            }
        }
        return out + "\""
    }

    private func renderFinal(_ value: JSONValue) -> String {
        switch value {
        case .null: return ""
        case .array(let arr): return arr.map { $0.text }.joined(separator: "\n")
        default: return value.text
        }
    }
}
