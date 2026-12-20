import Foundation
import SwiftSoup

/// XPath 规则解析引擎。对齐规则协议中 `@xpath:` 与 `/`、`//` 开头的 XPath 规则。
///
/// 支持范围（书源/朗读源常用子集）：
/// - 轴缩写：`/`(child)、`//`(descendant-or-self)、`@`(attribute)、`text()`、`.`(self)、`..`(parent)
/// - 谓词：`[n]`、`[last()]`、`[position()=n]`、`[@attr]`、`[@attr='v']`、`[@attr!='v']`、
///   `[contains(@attr,'v')]`、`[text()='v']`、文本包含 `[contains(text(),'v')]`
/// - 通配：`*`、`@*`
///
/// 组合规则 `||`、`&&`、`%%` 由 RuleEngine 的 splitTopLevel 负责，本引擎只处理单条 XPath。
nonisolated struct XPathEngine {

    // MARK: - 节点结果

    enum XPathNode {
        case element(Element)
        case attribute(name: String, value: String)
        case text(String)

        /// 单值语义：元素取 text，属性/文本取自身。
        var stringValue: String {
            switch self {
            case .element(let el): return (try? el.text()) ?? ""
            case .attribute(_, let v): return v
            case .text(let t): return t
            }
        }

        /// 列表节点语义：只有元素节点能作为下一级列表的输入。
        var elementNode: Element? {
            if case .element(let el) = self { return el }
            return nil
        }
    }

    private enum Axis {
        case child
        case descendantOrSelf
        case attribute
        case selfAxis
        case parent
    }

    private struct NodeTest {
        enum Kind { case name, wildcard, text, attribute, attributeWildcard }
        var kind: Kind
        var value: String = ""
    }

    private struct Step {
        var axis: Axis
        var test: NodeTest
        var predicates: [String] = []
    }

    // MARK: - 公开入口

    /// 解析单条 XPath 并在给定 HTML 上求值，返回命中节点序列。
    static func select(_ path: String, from html: String) throws -> [XPathNode] {
        let doc: Document
        if html.contains("<html") || html.contains("<body") || html.contains("<HTML") {
            doc = try SwiftSoup.parse(html)
        } else if html.hasPrefix("<?xml") {
            doc = try SwiftSoup.parse(html, "", Parser.xmlParser())
        } else {
            doc = try SwiftSoup.parseBodyFragment(html)
        }
        let steps = parse(path)
        guard !steps.isEmpty else { return [] }
        var current: [XPathNode] = [.element(doc)]
        for step in steps {
            var next: [XPathNode] = []
            for node in current {
                guard let el = node.elementNode else { continue }
                next.append(contentsOf: apply(step, on: el))
            }
            current = next
            if current.isEmpty { break }
        }
        return current
    }

    /// 抽取列表节点：返回每个命中元素的 outerHtml，供列表字段二次解析。
    static func selectNodes(_ path: String, from html: String) throws -> [Element] {
        try select(path, from: html).compactMap { $0.elementNode }
    }

    // MARK: - 解析

    private static func parse(_ raw: String) -> [Step] {
        let path = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if path.isEmpty { return [] }

        var steps: [Step] = []
        var i = path.startIndex
        // 分隔符语义："/" 令下一 step 走 child；"//" 令下一 step 走 descendant-or-self。
        var pendingAxis: Axis = .child

        while i < path.endIndex {
            if path[i] == "/" {
                let double = path.index(after: i) < path.endIndex && path[path.index(after: i)] == "/"
                pendingAxis = double ? .descendantOrSelf : .child
                i = path.index(i, offsetBy: double ? 2 : 1)
                while i < path.endIndex, path[i] == " " { i = path.index(after: i) }
                if i >= path.endIndex { break }
                continue
            }
            if path[i] == " " { i = path.index(after: i); continue }

            let (step, end) = parseStep(path, from: i)
            if var step {
                // 显式轴（attribute::/self::/parent::/child::）优先；否则用分隔符隐含的轴。
                if step.axis == .child {
                    step.axis = pendingAxis
                }
                steps.append(step)
            }
            if end <= i { break }
            i = end
            pendingAxis = .child
        }
        return steps
    }

    /// 解析单个 step，返回 step 与结束位置。
    private static func parseStep(_ path: String, from start: String.Index) -> (Step?, String.Index) {
        var i = start
        var axis: Axis = .child
        var test = NodeTest(kind: .name)
        var consumedAxis = false

        // 轴前缀：`child::` / `descendant-or-self::` / `attribute::` / `self::` / `parent::`
        if let colon = path[i...].range(of: "::")?.lowerBound {
            let axisName = String(path[i..<colon]).trimmingCharacters(in: .whitespaces)
            switch axisName {
            case "child": axis = .child
            case "descendant", "descendant-or-self": axis = .descendantOrSelf
            case "attribute": axis = .attribute
            case "self": axis = .selfAxis
            case "parent": axis = .parent
            default: axis = .child
            }
            i = path.index(colon, offsetBy: 2)
            consumedAxis = true
        }

        // 节点测试
        if i < path.endIndex, path[i] == "@" {
            axis = .attribute
            i = path.index(after: i)
            if i < path.endIndex, path[i] == "*" {
                test = NodeTest(kind: .attributeWildcard)
                i = path.index(after: i)
            } else {
                let (name, end) = readName(path, from: i)
                test = NodeTest(kind: .attribute, value: name)
                i = end
            }
        } else if i < path.endIndex, path[i] == "*" {
            test = NodeTest(kind: .wildcard)
            i = path.index(after: i)
        } else if path[i...].hasPrefix("text()") {
            test = NodeTest(kind: .text)
            i = path.index(i, offsetBy: 6)
        } else if path[i...].hasPrefix(".") {
            axis = .selfAxis
            test = NodeTest(kind: .wildcard)
            i = path.index(after: i)
        } else if path[i...].hasPrefix("..") {
            axis = .parent
            test = NodeTest(kind: .wildcard)
            i = path.index(i, offsetBy: 2)
        } else {
            let (name, end) = readName(path, from: i)
            if name.isEmpty {
                return (consumedAxis ? Step(axis: axis, test: NodeTest(kind: .wildcard)) : nil, end)
            }
            test = NodeTest(kind: .name, value: name)
            i = end
        }

        // 谓词
        var predicates: [String] = []
        while i < path.endIndex, path[i] == "[" {
            guard let close = matchBracket(path, from: i) else { break }
            predicates.append(String(path[path.index(after: i)..<close]))
            i = path.index(after: close)
        }

        return (Step(axis: axis, test: test, predicates: predicates), i)
    }

    private static func readName(_ path: String, from start: String.Index) -> (String, String.Index) {
        var i = start
        while i < path.endIndex {
            let ch = path[i]
            if ch == "/" || ch == "[" || ch == "]" || ch == " " { break }
            i = path.index(after: i)
        }
        return (String(path[start..<i]), i)
    }

    /// 找到与 from 处 `[` 匹配的 `]`（考虑引号与嵌套）。
    private static func matchBracket(_ path: String, from: String.Index) -> String.Index? {
        var depth = 0
        var i = from
        var quote: Character? = nil
        while i < path.endIndex {
            let ch = path[i]
            if let q = quote {
                if ch == q { quote = nil }
            } else if ch == "'" || ch == "\"" {
                quote = ch
            } else if ch == "[" {
                depth += 1
            } else if ch == "]" {
                depth -= 1
                if depth == 0 { return i }
            }
            i = path.index(after: i)
        }
        return nil
    }

    // MARK: - 求值

    private static func apply(_ step: Step, on element: Element) -> [XPathNode] {
        var candidates: [XPathNode] = []

        switch step.axis {
        case .child:
            candidates = childNodes(of: element).compactMap { node in
                if let el = node as? Element { return .element(el) }
                if let tn = node as? TextNode {
                    let t = tn.getWholeText().trimmingCharacters(in: .whitespacesAndNewlines)
                    return t.isEmpty ? nil : .text(t)
                }
                return nil
            }
        case .descendantOrSelf:
            candidates.append(.element(element))
            if let all = try? element.getAllElements() {
                candidates.append(contentsOf: all.array().map { .element($0) })
            }
        case .attribute:
            guard let attrs = element.getAttributes() else { break }
            candidates = attrs.asList().map { .attribute(name: $0.getKey(), value: $0.getValue()) }
        case .selfAxis:
            candidates = [.element(element)]
        case .parent:
            if let p = element.parent() { candidates = [.element(p)] }
        }

        // 节点测试过滤
        candidates = candidates.filter { node in
            switch step.test.kind {
            case .wildcard:
                return node.elementNode != nil
            case .name:
                guard let el = node.elementNode else { return false }
                return el.tagName().lowercased() == step.test.value.lowercased()
            case .text:
                if case .text = node { return true }
                return false
            case .attribute:
                if case .attribute(let name, _) = node {
                    return name.lowercased() == step.test.value.lowercased()
                }
                return false
            case .attributeWildcard:
                if case .attribute = node { return true }
                return false
            }
        }

        // 谓词过滤
        for predicate in step.predicates {
            candidates = applyPredicate(predicate, to: candidates)
        }
        return candidates
    }

    private static func childNodes(of element: Element) -> [Node] {
        element.getChildNodes()
    }

    private static func applyPredicate(_ raw: String, to nodes: [XPathNode]) -> [XPathNode] {
        let expr = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !expr.isEmpty else { return nodes }
        let total = nodes.count

        return nodes.enumerated().filter { index, node in
            evaluatePredicate(expr, node: node, position: index + 1, last: total)
        }.map { $0.element }
    }

    private static func evaluatePredicate(_ expr: String, node: XPathNode, position: Int, last: Int) -> Bool {
        let e = expr.trimmingCharacters(in: .whitespacesAndNewlines)

        // [n] / [last()] / [position()=n]
        if let n = Int(e) { return position == n }
        if e == "last()" { return position == last }
        if e.hasPrefix("position()") {
            let tail = String(e.dropFirst("position()".count)).trimmingCharacters(in: .whitespaces)
            if tail.hasPrefix("=") {
                return position == Int(tail.dropFirst().trimmingCharacters(in: .whitespaces))
            }
            if tail.hasPrefix(">=") {
                return position >= Int(tail.dropFirst(2).trimmingCharacters(in: .whitespaces) ) ?? 0
            }
            if tail.hasPrefix("<=") {
                return position <= Int(tail.dropFirst(2).trimmingCharacters(in: .whitespaces) ) ?? 0
            }
            if tail.hasPrefix(">") {
                return position > Int(tail.dropFirst().trimmingCharacters(in: .whitespaces) ) ?? 0
            }
            if tail.hasPrefix("<") {
                return position < Int(tail.dropFirst().trimmingCharacters(in: .whitespaces) ) ?? 0
            }
        }

        // contains(@attr,'v') / contains(text(),'v') / contains(.,'v')
        if e.hasPrefix("contains("), e.hasSuffix(")") {
            let inner = String(e.dropFirst("contains(".count).dropLast())
            let parts = splitFunctionArgs(inner)
            guard parts.count == 2 else { return false }
            let haystack = predicateValue(parts[0], node: node)
            let needle = unquote(parts[1])
            return haystack.contains(needle)
        }

        // starts-with(@attr,'v')
        if e.hasPrefix("starts-with("), e.hasSuffix(")") {
            let inner = String(e.dropFirst("starts-with(".count).dropLast())
            let parts = splitFunctionArgs(inner)
            guard parts.count == 2 else { return false }
            return predicateValue(parts[0], node: node).hasPrefix(unquote(parts[1]))
        }

        // [@attr!='v'] / [@attr='v']
        if let neq = rangeOfComparison(e, op: "!=") {
            let lhs = predicateValue(String(e[..<neq.lowerBound]), node: node)
            let rhs = unquote(String(e[neq.upperBound...]).trimmingCharacters(in: .whitespaces))
            return lhs != rhs
        }
        if let eq = rangeOfComparison(e, op: "=") {
            let lhs = predicateValue(String(e[..<eq.lowerBound]), node: node)
            let rhs = unquote(String(e[eq.upperBound...]).trimmingCharacters(in: .whitespaces))
            return lhs == rhs
        }

        // [@attr] 属性存在性
        if e.hasPrefix("@") {
            let name = String(e.dropFirst()).trimmingCharacters(in: .whitespaces)
            if case .attribute(let key, _) = node { return key.lowercased() == name.lowercased() }
            guard let el = node.elementNode else { return false }
            return el.hasAttr(name)
        }

        return false
    }

    private static func rangeOfComparison(_ text: String, op: String) -> Range<String.Index>? {
        var i = text.startIndex
        var quote: Character? = nil
        while i < text.endIndex {
            let ch = text[i]
            if let q = quote {
                if ch == q { quote = nil }
            } else if ch == "'" || ch == "\"" {
                quote = ch
            } else if text[i...].hasPrefix(op) {
                return i..<text.index(i, offsetBy: op.count)
            }
            i = text.index(after: i)
        }
        return nil
    }

    private static func splitFunctionArgs(_ inner: String) -> [String] {
        var parts: [String] = []
        var current = ""
        var quote: Character? = nil
        for ch in inner {
            if let q = quote {
                current.append(ch)
                if ch == q { quote = nil }
            } else if ch == "'" || ch == "\"" {
                quote = ch
                current.append(ch)
            } else if ch == "," {
                parts.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
            } else {
                current.append(ch)
            }
        }
        parts.append(current.trimmingCharacters(in: .whitespaces))
        return parts
    }

    private static func unquote(_ text: String) -> String {
        let t = text.trimmingCharacters(in: .whitespaces)
        guard t.count >= 2 else { return t }
        let first = t.first!, last = t.last!
        if (first == "'" && last == "'") || (first == "\"" && last == "\"") {
            return String(t.dropFirst().dropLast())
        }
        return t
    }

    private static func predicateValue(_ expr: String, node: XPathNode) -> String {
        let e = expr.trimmingCharacters(in: .whitespaces)
        if e == "text()" || e == "." {
            return node.stringValue
        }
        if e.hasPrefix("@") {
            let name = String(e.dropFirst())
            if case .attribute(let key, let value) = node, key.lowercased() == name.lowercased() {
                return value
            }
            guard let el = node.elementNode else { return "" }
            return (try? el.attr(name)) ?? ""
        }
        return unquote(e)
    }
}
