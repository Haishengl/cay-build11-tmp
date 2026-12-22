import Foundation



nonisolated struct JSONPath {
    private enum Step {
        case key(String)
        case index(Int)
        case wildcard
        case deepKey(String)
        case deepWildcard
        case multiKeys([String])
        case slice(Int?, Int?)
        case predicate(String)
    }

    private var steps: [Step] = []
    private let parseFailed: Bool

    init(_ path: String) {
        var text = path.trimmingCharacters(in: .whitespacesAndNewlines)
        var failed = false
        if text.hasPrefix("$") { text.removeFirst() }

        var i = text.startIndex
        while i < text.endIndex {
            let ch = text[i]
            if ch == "." {
                if text.index(after: i) < text.endIndex, text[text.index(after: i)] == "." {
                    
                    i = text.index(i, offsetBy: 2)
                    if i < text.endIndex, text[i] == "*" {
                        steps.append(.deepWildcard)
                        i = text.index(after: i)
                    } else {
                        let start = i
                        while i < text.endIndex, text[i] != ".", text[i] != "[" { i = text.index(after: i) }
                        let key = String(text[start..<i])
                        if !key.isEmpty { steps.append(.deepKey(key)) } else { failed = true }
                    }
                } else {
                    i = text.index(after: i)
                    if i < text.endIndex, text[i] == "*" {
                        steps.append(.wildcard)
                        i = text.index(after: i)
                    }
                }
                continue
            }
            if ch == "[" {
                guard let close = text[i...].firstIndex(of: "]") else { failed = true; break }
                let inner = String(text[text.index(after: i)..<close]).trimmingCharacters(in: .whitespaces)
                if inner.hasPrefix("?(") && inner.hasSuffix(")") {
                    let cond = String(inner.dropFirst(2).dropLast()).trimmingCharacters(in: .whitespaces)
                    if !cond.isEmpty { steps.append(.predicate(cond)) } else { failed = true }
                } else if inner == "*" {
                    steps.append(.wildcard)
                } else if inner.hasPrefix("'") || inner.hasPrefix("\"") {
                    let keys = inner.split(separator: ",").map {
                        $0.trimmingCharacters(in: CharacterSet(charactersIn: " '\""))
                    }
                    if keys.count > 1 {
                        steps.append(.multiKeys(keys))
                    } else if let k = keys.first {
                        steps.append(.key(k))
                    }
                } else if inner.contains(":") {
                    let parts = inner.split(separator: ":", omittingEmptySubsequences: false)
                    let start = parts.count > 0 ? Int(parts[0].trimmingCharacters(in: .whitespaces)) : nil
                    let end = parts.count > 1 ? Int(parts[1].trimmingCharacters(in: .whitespaces)) : nil
                    steps.append(.slice(start, end))
                } else if inner.contains(",") {
                    let idx = inner.split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
                    steps.append(.slice(idx.first, nil))
                    for extra in idx.dropFirst() { steps.append(.index(extra)) }
                } else if let n = Int(inner) {
                    steps.append(.index(n))
                } else {
                    steps.append(.key(inner))
                }
                i = text.index(after: close)
                continue
            }
            
            let start = i
            while i < text.endIndex, text[i] != ".", text[i] != "[" { i = text.index(after: i) }
            let key = String(text[start..<i])
            if !key.isEmpty { steps.append(.key(key)) }
        }
        parseFailed = failed
    }

    func evaluate(on root: JSONValue) -> [JSONValue] {
        guard !parseFailed else { return [] }
        var current: [JSONValue] = [root]
        for step in steps {
            var next: [JSONValue] = []
            for node in current {
                switch step {
                case .key(let k):
                    if let obj = node.objectValue, let v = obj[k] { next.append(v) }
                case .index(let n):
                    if let arr = node.arrayValue {
                        let idx = n < 0 ? arr.count + n : n
                        if idx >= 0 && idx < arr.count { next.append(arr[idx]) }
                    }
                case .wildcard:
                    if let arr = node.arrayValue { next.append(contentsOf: arr) }
                    else if let obj = node.objectValue { next.append(contentsOf: obj.keys.sorted().compactMap { obj[$0] }) }
                case .deepKey(let k):
                    next.append(contentsOf: Self.collect(node, key: k))
                case .deepWildcard:
                    next.append(contentsOf: Self.collectAll(node))
                case .multiKeys(let keys):
                    if let obj = node.objectValue {
                        for k in keys { if let v = obj[k] { next.append(v) } }
                    }
                case .slice(let start, let end):
                    if let arr = node.arrayValue {
                        let s = max(0, start ?? 0)
                        let e = min(arr.count, end ?? arr.count)
                        if s < e { next.append(contentsOf: arr[s..<e]) }
                    }
                case .predicate(let cond):
                    if let arr = node.arrayValue {
                        next.append(contentsOf: arr.filter { Self.match($0, condition: cond) })
                    } else if let obj = node.objectValue {
                        next.append(contentsOf: obj.keys.sorted().compactMap { obj[$0] }.filter { Self.match($0, condition: cond) })
                    }
                }
            }
            current = next
            if current.isEmpty { return [] }
        }
        return current
    }

    private static func collect(_ node: JSONValue, key: String) -> [JSONValue] {
        var out: [JSONValue] = []
        if let obj = node.objectValue {
            if let v = obj[key] { out.append(v) }
            for (_, v) in obj { out.append(contentsOf: collect(v, key: key)) }
        } else if let arr = node.arrayValue {
            for v in arr { out.append(contentsOf: collect(v, key: key)) }
        }
        return out
    }

    private static func collectAll(_ node: JSONValue) -> [JSONValue] {
        var out: [JSONValue] = []
        if let obj = node.objectValue {
            for (_, v) in obj { out.append(v); out.append(contentsOf: collectAll(v)) }
        } else if let arr = node.arrayValue {
            for v in arr { out.append(v); out.append(contentsOf: collectAll(v)) }
        }
        return out
    }

    /// 支持 `[?(@.key==值)]`、`[?(@.key!='值')]`、`[?(@.key>3)]`、`[?(@.key contains 'x')]` 等。
    private static func match(_ value: JSONValue, condition: String) -> Bool {
        let operators = ["contains", "!=", ">=", "<=", "==", ">", "<"]
        guard let op = operators.first(where: { condition.contains($0) }) else { return false }
        let parts = condition.split(separator: op, maxSplits: 1).map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard parts.count == 2 else { return false }
        let lhsPath = parts[0].hasPrefix("@") ? String(parts[0].dropFirst()) : parts[0]
        let lhs = JSONPath(lhsPath).evaluate(on: value).first
        let rhs = parseLiteral(parts[1])
        switch op {
        case "==": return lhs == rhs
        case "!=": return lhs != nil && lhs != rhs
        case "contains":
            guard let l = lhs?.stringValue, let r = rhs?.stringValue else { return false }
            return l.contains(r)
        case ">", "<", ">=", "<=":
            guard let l = lhs?.doubleValue, let r = rhs?.doubleValue else { return false }
            switch op {
            case ">": return l > r
            case "<": return l < r
            case ">=": return l >= r
            default: return l <= r
            }
        default: return false
        }
    }

    private static func parseLiteral(_ raw: String) -> JSONValue? {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasPrefix("'") && t.hasSuffix("'") { return .string(String(t.dropFirst().dropLast())) }
        if t.hasPrefix("\"") && t.hasSuffix("\"") { return .string(String(t.dropFirst().dropLast())) }
        if t == "true" { return .bool(true) }
        if t == "false" { return .bool(false) }
        if t == "null" { return .null }
        if let n = Double(t) { return .number(n) }
        return .string(t)
    }
}
