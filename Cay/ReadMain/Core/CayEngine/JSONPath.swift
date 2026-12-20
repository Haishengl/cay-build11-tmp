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
                if inner == "*" {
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
}
