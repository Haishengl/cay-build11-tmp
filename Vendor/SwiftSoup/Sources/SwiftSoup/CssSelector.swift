






import Foundation


@available(*, deprecated, renamed: "CssSelector")
typealias Selector = CssSelector































































open class CssSelector {
    private let evaluator: Evaluator
    private let root: Element
    
    private static let selectorCacheCapacity: Int = 128
    private final class SelectorCache: @unchecked Sendable {
        var items: [String: Evaluator] = [:]
        var order: [String] = []
        let lock = NSLock()
    }
    private static let selectorCache = SelectorCache()
    private static let fastQueryCacheCapacity: Int = selectorCacheCapacity
    private final class FastQueryCache: @unchecked Sendable {
        var items: [String: FastQueryPlan] = [:]
        var order: [String] = []
        let lock = NSLock()
    }
    private static let fastQueryCache = FastQueryCache()

    private init(_ query: String, _ root: Element)throws {
        let query = query.trim()
        try Validate.notEmpty(string: query.utf8Array)

        self.evaluator = try CssSelector.cachedEvaluatorTrimmed(query)

        self.root = root
    }

    private init(_ evaluator: Evaluator, _ root: Element) {
        self.evaluator = evaluator
        self.root = root
    }

    







    public static func select(_ query: String, _ root: Element)throws->Elements {
        let query = query.trim()
        try Validate.notEmpty(string: query.utf8Array)
        DebugTrace.log("CssSelector.select(query): \(query)")
        if let cached = root.cachedSelectorResult(query) {
            DebugTrace.log("CssSelector.select(query): selector cache hit")
            return cached
        }
        if let tagBytes = simpleTagQueryBytes(query) {
            DebugTrace.log("CssSelector.select(query): simple tag fast path")
            let result = try root.getElementsByTagNormalized(tagBytes)
            root.storeSelectorResult(query, result)
            return result
        }
        if let fast = try fastSelectQuery(query, root, query) {
            DebugTrace.log("CssSelector.select(query): fast path hit")
            root.storeSelectorResult(query, fast)
            return fast
        }
        DebugTrace.log("CssSelector.select(query): slow path")
        let evaluator = try cachedEvaluatorTrimmed(query)
        let result = try select(evaluator, root)
        root.storeSelectorResult(query, result)
        return result
    }

    






    public static func select(_ evaluator: Evaluator, _ root: Element)throws->Elements {
        return try CssSelector(evaluator, root).select()
    }

    






    public static func select(_ query: String, _ roots: Array<Element>)throws->Elements {
        let query = query.trim()
        try Validate.notEmpty(string: query.utf8Array)
        if roots.count == 1, let root = roots.first {
            if let cached = root.cachedSelectorResult(query) {
                return cached
            }
        }
        if let tagBytes = simpleTagQueryBytes(query) {
            if roots.count == 1, let root = roots.first {
                let result = try root.getElementsByTagNormalized(tagBytes)
                root.storeSelectorResult(query, result)
                return result
            }
            var elements: Array<Element> = []
            var seenIds = Set<ObjectIdentifier>()
            seenIds.reserveCapacity(roots.count * 8)
            for root in roots {
                let found = try root.getElementsByTagNormalized(tagBytes)
                for el in found.array() {
                    let id = ObjectIdentifier(el)
                    if seenIds.contains(id) {
                        continue
                    }
                    seenIds.insert(id)
                    elements.append(el)
                }
            }
            return Elements(elements)
        }
        if let fast = try fastSelectQuery(query, roots, query) {
            if roots.count == 1, let root = roots.first {
                root.storeSelectorResult(query, fast)
            }
            return fast
        }
        let evaluator: Evaluator = try cachedEvaluatorTrimmed(query)
        let result = try self.select(evaluator, roots)
        if roots.count == 1, let root = roots.first {
            root.storeSelectorResult(query, result)
        }
        return result
    }

    







    public static func select(_ evaluator: Evaluator, _ roots: Array<Element>)throws->Elements {
        if roots.count == 1, let root = roots.first {
            return try select(evaluator, root)
        }
        var elements: Array<Element> = []
        var seenIds = Set<ObjectIdentifier>()
        seenIds.reserveCapacity(roots.count * 8)
        
        for root: Element in roots {
            let found: Elements = try select(evaluator, root)
            for el: Element in found.array() {
                let id = ObjectIdentifier(el)
                if !seenIds.contains(id) {
                    seenIds.insert(id)
                    elements.append(el)
                }
            }
        }
        return Elements(elements)
    }

    private func select()throws->Elements {
        DebugTrace.log("CssSelector.select(evaluator): \(evaluator)")
        if let fast = try CssSelector.fastSelect(evaluator, root) {
            DebugTrace.log("CssSelector.select(evaluator): fast path hit")
            return fast
        }
        DebugTrace.log("CssSelector.select(evaluator): collector path")
        return try Collector.collect(evaluator, root)
    }
    
    private static func cachedEvaluatorTrimmed(_ key: String) throws -> Evaluator {
        selectorCache.lock.lock()
        if let cached = selectorCache.items[key] {
            selectorCache.lock.unlock()
            return cached
        }
        selectorCache.lock.unlock()
        
        let parsed = try QueryParser.parse(key)
        
        selectorCache.lock.lock()
        if selectorCache.items[key] == nil {
            selectorCache.items[key] = parsed
            selectorCache.order.append(key)
            if selectorCache.order.count > selectorCacheCapacity {
                let overflow = selectorCache.order.count - selectorCacheCapacity
                if overflow > 0 {
                    for _ in 0..<overflow {
                        let removedKey = selectorCache.order.removeFirst()
                        selectorCache.items.removeValue(forKey: removedKey)
                    }
                }
            }
        }
        selectorCache.lock.unlock()
        return parsed
    }

    private indirect enum FastQueryPlan: Sendable {
        case none
        case all
        case id([UInt8])
        case className([UInt8])
        case classes([UInt8], [[UInt8]])
        case tag([UInt8], Token.Tag.TagId?)
        case tagClass([UInt8], Token.Tag.TagId?, [UInt8])
        case tagClasses([UInt8], Token.Tag.TagId?, [UInt8], [[UInt8]])
        case tagId([UInt8], Token.Tag.TagId?, [UInt8])
        case attr([UInt8])
        case tagAttr([UInt8], Token.Tag.TagId?, [UInt8])
        case attrValue([UInt8], [UInt8], String, String)
        case tagAttrValue([UInt8], Token.Tag.TagId?, [UInt8], [UInt8], String, String)
        case descendant(FastQueryPlan, FastQueryPlan)
        
        func apply(_ root: Element) throws -> Elements? {
            DebugTrace.log("FastQueryPlan.apply: \(self)")
            switch self {
            case .none:
                return nil
            case .all:
                return try root.getAllElements()
            case .id(let idBytes):
                return root.getElementsById(idBytes)
            case .className(let className):
                return root.getElementsByClassNormalizedBytes(className)
            case .classes(let firstClass, let otherClasses):
                let classElements = root.getElementsByClassNormalizedBytes(firstClass)
                if classElements.isEmpty { return classElements }
                if otherClasses.isEmpty { return classElements }
                let output = Elements()
                output.reserveCapacity(classElements.size())
                for el in classElements.array() {
                    var matchesAll = true
                    for className in otherClasses where !el.hasClass(className) {
                        matchesAll = false
                        break
                    }
                    if matchesAll {
                        output.add(el)
                    }
                }
                return output
            case .tag(let tagBytes, _):
                return try root.getElementsByTagNormalized(tagBytes)
            case .tagClass(let tagBytes, let tagId, let className):
                let classElements = root.getElementsByClassNormalizedBytes(className)
                if classElements.isEmpty { return classElements }
                let output = Elements()
                output.reserveCapacity(classElements.size())
                for el in classElements.array() where CssSelector.matchesTagBytes(el, tagBytes, tagId) {
                    output.add(el)
                }
                return output
            case .tagClasses(let tagBytes, let tagId, let firstClass, let otherClasses):
                let classElements = root.getElementsByClassNormalizedBytes(firstClass)
                if classElements.isEmpty { return classElements }
                let output = Elements()
                output.reserveCapacity(classElements.size())
                for el in classElements.array() {
                    if !CssSelector.matchesTagBytes(el, tagBytes, tagId) {
                        continue
                    }
                    var matchesAll = true
                    for className in otherClasses where !el.hasClass(className) {
                        matchesAll = false
                        break
                    }
                    if matchesAll {
                        output.add(el)
                    }
                }
                return output
            case .tagId(let tagBytes, let tagId, let idBytes):
                let idElements = root.getElementsById(idBytes)
                if idElements.isEmpty { return idElements }
                let output = Elements()
                output.reserveCapacity(idElements.size())
                for el in idElements.array() where CssSelector.matchesTagBytes(el, tagBytes, tagId) {
                    output.add(el)
                }
                return output
            case .attr(let attrBytes):
                return root.getElementsByAttributeNormalized(attrBytes)
            case .tagAttr(let tagBytes, let tagId, let attrBytes):
                let attrElements = root.getElementsByAttributeNormalized(attrBytes)
                if attrElements.isEmpty { return attrElements }
                let output = Elements()
                output.reserveCapacity(attrElements.size())
                for el in attrElements.array() where CssSelector.matchesTagBytes(el, tagBytes, tagId) {
                    output.add(el)
                }
                return output
            case .attrValue(let keyBytes, let valueBytes, let key, let value):
                return try root.getElementsByAttributeValueNormalized(keyBytes, valueBytes, key, value)
            case .tagAttrValue(let tagBytes, let tagId, let keyBytes, let valueBytes, let key, let value):
                let attrElements = try root.getElementsByAttributeValueNormalized(keyBytes, valueBytes, key, value)
                if attrElements.isEmpty { return attrElements }
                let output = Elements()
                output.reserveCapacity(attrElements.size())
                for el in attrElements.array() where CssSelector.matchesTagBytes(el, tagBytes, tagId) {
                    output.add(el)
                }
                return output
            case .descendant(let left, let right):
                guard CssSelector.isSimplePlan(left), CssSelector.isSimplePlan(right) else {
                    return nil
                }
                guard let candidates = try right.apply(root) else {
                    return nil
                }
                if candidates.isEmpty {
                    return candidates
                }
                guard let leftElements = try left.apply(root) else {
                    return nil
                }
                if leftElements.isEmpty {
                    return Elements()
                }
                let leftCount = leftElements.size()
                if leftCount == 1 {
                    let target = leftElements.get(0)
                    if case .all = right {
                        let output = Elements()
                        let children = target.childNodes
                        if !children.isEmpty {
                            var stack: ContiguousArray<Element> = []
                            stack.reserveCapacity(children.count)
                            var i = children.count
                            while i > 0 {
                                i &-= 1
                                if let childEl = children[i] as? Element {
                                    stack.append(childEl)
                                }
                            }
                            while let el = stack.popLast() {
                                output.add(el)
                                let children = el.childNodes
                                var j = children.count
                                while j > 0 {
                                    j &-= 1
                                    if let childEl = children[j] as? Element {
                                        stack.append(childEl)
                                    }
                                }
                            }
                        }
                        return output
                    }
                    let output = Elements()
                    output.reserveCapacity(candidates.size())
                    for el in candidates.array() {
                        var parent = el.parent()
                        var matched = false
                        while let current = parent {
                            if current === target {
                                matched = true
                                break
                            }
                            parent = current.parent()
                        }
                        if matched {
                            output.add(el)
                        }
                    }
                    return output
                }
                let candidateCount = candidates.size()
                if leftCount <= 8 || candidateCount <= 16 {
                    let leftArray = leftElements.array()
                    let output = Elements()
                    output.reserveCapacity(candidateCount)
                    for el in candidates.array() {
                        var parent = el.parent()
                        var matched = false
                        while let current = parent {
                            for ancestor in leftArray where current === ancestor {
                                matched = true
                                break
                            }
                            if matched { break }
                            parent = current.parent()
                        }
                        if matched {
                            output.add(el)
                        }
                    }
                    return output
                }
                var leftIds = Set<ObjectIdentifier>()
                leftIds.reserveCapacity(leftCount)
                for el in leftElements.array() {
                    leftIds.insert(ObjectIdentifier(el))
                }
                let output = Elements()
                output.reserveCapacity(candidateCount)
                for el in candidates.array() {
                    var parent = el.parent()
                    var matched = false
                    while let current = parent {
                        if leftIds.contains(ObjectIdentifier(current)) {
                            matched = true
                            break
                        }
                        parent = current.parent()
                    }
                    if matched {
                        output.add(el)
                    }
                }
                return output
            }
        }
    }
    
    @inline(__always)
    private static func matchesTagBytes(_ element: Element, _ tagBytes: [UInt8], _ tagId: Token.Tag.TagId?) -> Bool {
        if let tagId, tagId != .none {
            let elTagId = element._tag.tagId
            if elTagId != .none {
                return elTagId == tagId
            }
        }
        return element.tagNameNormalUTF8() == tagBytes
    }

    @inline(__always)
    private static func isSimplePlan(_ plan: FastQueryPlan) -> Bool {
        switch plan {
        case .none, .descendant:
            return false
        default:
            return true
        }
    }

    
    private static func fastSelectQuery(_ query: String, _ root: Element, _ trimmed: String) throws -> Elements? {
        DebugTrace.log("CssSelector.fastSelectQuery: \(query)")
        let plan = cachedFastQueryPlan(trimmed)
        DebugTrace.log("CssSelector.fastSelectQuery: plan=\(plan)")
        return try plan.apply(root)
    }

    @inline(__always)
    private static func simpleTagQueryBytes(_ trimmed: String) -> [UInt8]? {
        if trimmed.isEmpty {
            return nil
        }
        if let lookup = UTF8Arrays.tagLookup[trimmed] {
            return lookup
        }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(trimmed.utf8.count)
        var sawNonAscii = false
        for b in trimmed.utf8 {
            switch b {
            case TokeniserStateVars.upperAByte...TokeniserStateVars.upperZByte:
                bytes.append(b &+ 32)
            case TokeniserStateVars.lowerAByte...TokeniserStateVars.lowerZByte,
                 TokeniserStateVars.zeroByte...TokeniserStateVars.nineByte,
                 TokeniserStateVars.hyphenByte,
                 TokeniserStateVars.underscoreByte:
                bytes.append(b)
            default:
                if b >= TokeniserStateVars.asciiUpperLimitByte {
                    sawNonAscii = true
                    break
                }
                return nil
            }
        }
        if sawNonAscii {
            let lowercased = trimmed.lowercased()
            if lowercased != trimmed, let lookup = UTF8Arrays.tagLookup[lowercased] {
                return lookup
            }
            return nil
        }
        return bytes.isEmpty ? nil : bytes
    }

    private static func cachedFastQueryPlan(_ trimmed: String) -> FastQueryPlan {
        fastQueryCache.lock.lock()
        if let cached = fastQueryCache.items[trimmed] {
            fastQueryCache.lock.unlock()
            DebugTrace.log("CssSelector.cachedFastQueryPlan: cache hit")
            return cached
        }
        fastQueryCache.lock.unlock()
        
        DebugTrace.log("CssSelector.cachedFastQueryPlan: cache miss")
        let plan = fastQueryPlan(trimmed)
        
        fastQueryCache.lock.lock()
        if fastQueryCache.items[trimmed] == nil {
            fastQueryCache.items[trimmed] = plan
            fastQueryCache.order.append(trimmed)
            if fastQueryCache.order.count > fastQueryCacheCapacity {
                let overflow = fastQueryCache.order.count - fastQueryCacheCapacity
                if overflow > 0 {
                    for _ in 0..<overflow {
                        let removedKey = fastQueryCache.order.removeFirst()
                        fastQueryCache.items.removeValue(forKey: removedKey)
                    }
                }
            }
        }
        fastQueryCache.lock.unlock()
        return plan
    }
    
    private static func fastQueryPlan(_ query: String) -> FastQueryPlan {
        DebugTrace.log("CssSelector.fastQueryPlan: \(query)")
        let trimmed = query
        if trimmed.isEmpty {
            return .none
        }
        var hasWhitespace = false
        var sawNonAscii = false
        for b in trimmed.utf8 {
            switch b {
            case TokeniserStateVars.commaByte,
                 TokeniserStateVars.greaterThanByte,
                 TokeniserStateVars.plusByte,
                 TokeniserStateVars.tildeByte,
                 TokeniserStateVars.colonByte,
                 TokeniserStateVars.pipeByte: 
                return .none
            case TokeniserStateVars.spaceByte,
                 TokeniserStateVars.newLineByte,
                 TokeniserStateVars.tabByte,
                 TokeniserStateVars.carriageReturnByte: 
                hasWhitespace = true
            default:
                if b >= TokeniserStateVars.asciiUpperLimitByte {
                    sawNonAscii = true
                    break
                }
            }
            if sawNonAscii {
                break
            }
        }
        if sawNonAscii {
            for ch in trimmed {
                switch ch {
                case ",", ">", "+", "~", ":", "|":
                    return .none
                case " ", "\n", "\t", "\r":
                    hasWhitespace = true
                default:
                    break
                }
            }
        }
        if hasWhitespace {
            if let (leftToken, rightToken) = splitDescendantTokens(trimmed[...]) {
                let leftPlan = fastSimpleQueryPlan(leftToken)
                if case .none = leftPlan { return .none }
                let rightPlan = fastSimpleQueryPlan(rightToken)
                if case .none = rightPlan { return .none }
                return .descendant(leftPlan, rightPlan)
            }
            return .none
        }
        return fastSimpleQueryPlan(trimmed[...])
    }

    @inline(__always)
    private static func isWhitespace(_ ch: Character) -> Bool {
        switch ch {
        case " ", "\n", "\t", "\r":
            return true
        default:
            return false
        }
    }

    private static func splitDescendantTokens(_ query: Substring) -> (Substring, Substring)? {
        var bracketDepth = 0
        var quote: Character? = nil
        var splitStart: String.Index? = nil
        var splitEnd: String.Index? = nil
        var idx = query.startIndex
        while idx < query.endIndex {
            let ch = query[idx]
            if let quoteChar = quote {
                if ch == quoteChar {
                    quote = nil
                }
                idx = query.index(after: idx)
                continue
            }
            if ch == "\"" || ch == "'" {
                quote = ch
                idx = query.index(after: idx)
                continue
            }
            if ch == "[" {
                bracketDepth += 1
                idx = query.index(after: idx)
                continue
            }
            if ch == "]" {
                if bracketDepth > 0 {
                    bracketDepth -= 1
                }
                idx = query.index(after: idx)
                continue
            }
            if bracketDepth == 0, isWhitespace(ch) {
                if splitStart != nil {
                    return nil
                }
                splitStart = idx
                var wsEnd = query.index(after: idx)
                while wsEnd < query.endIndex, isWhitespace(query[wsEnd]) {
                    wsEnd = query.index(after: wsEnd)
                }
                splitEnd = wsEnd
                idx = wsEnd
                continue
            }
            idx = query.index(after: idx)
        }
        guard let splitStart, let splitEnd else {
            return nil
        }
        let left = query[..<splitStart]
        let right = query[splitEnd...]
        if left.isEmpty || right.isEmpty {
            return nil
        }
        return (left, right)
    }

    private static func fastSimpleQueryPlan(_ trimmed: Substring) -> FastQueryPlan {
        DebugTrace.log("CssSelector.fastSimpleQueryPlan: \(trimmed)")
        if trimmed.isEmpty {
            return .none
        }
        @inline(__always)
        func isIdentChar(_ ch: Character) -> Bool {
            switch ch {
            case "a"..."z", "A"..."Z", "0"..."9", "-", "_":
                return true
            default:
                return false
            }
        }
        @inline(__always)
        func isSimpleIdent(_ s: Substring) -> Bool {
            guard !s.isEmpty else { return false }
            for ch in s {
                if !isIdentChar(ch) {
                    return false
                }
            }
            return true
        }
        @inline(__always)
        func asciiClassPartsLowercased(_ bytes: [UInt8]) -> [[UInt8]]? {
            var parts: [[UInt8]] = []
            var current: [UInt8] = []
            current.reserveCapacity(bytes.count)
            var i = 0
            while i < bytes.count {
                let b = bytes[i]
                if b == TokeniserStateVars.dotByte { 
                    if current.isEmpty {
                        return nil
                    }
                    parts.append(current)
                    current = []
                } else if (b >= TokeniserStateVars.zeroByte && b <= TokeniserStateVars.nineByte) || 
                            (b >= TokeniserStateVars.upperAByte && b <= TokeniserStateVars.upperZByte) || 
                            (b >= TokeniserStateVars.lowerAByte && b <= TokeniserStateVars.lowerZByte) || 
                            b == TokeniserStateVars.hyphenByte || b == TokeniserStateVars.underscoreByte { 
                    let lower = (b >= TokeniserStateVars.upperAByte && b <= TokeniserStateVars.upperZByte) ? (b &+ 32) : b
                    current.append(lower)
                } else {
                    return nil
                }
                i &+= 1
            }
            if current.isEmpty {
                return nil
            }
            parts.append(current)
            return parts
        }
        @inline(__always)
        func splitClassList(_ s: Substring) -> [Substring]? {
            if s.isEmpty {
                return nil
            }
            var parts: [Substring] = []
            var start = s.startIndex
            var idx = s.startIndex
            while idx < s.endIndex {
                let ch = s[idx]
                if ch == "." {
                    if start == idx {
                        return nil
                    }
                    let part = s[start..<idx]
                    if !isSimpleIdent(part) {
                        return nil
                    }
                    parts.append(part)
                    start = s.index(after: idx)
                    idx = start
                    continue
                }
                if !isIdentChar(ch) {
                    return nil
                }
                idx = s.index(after: idx)
            }
            if start == s.endIndex {
                return nil
            }
            let tail = s[start..<s.endIndex]
            if !isSimpleIdent(tail) {
                return nil
            }
            parts.append(tail)
            return parts
        }
        
        if trimmed.first == "#" {
            let id = trimmed.dropFirst()
            if id.isEmpty {
                return .none
            }
            var asciiOnly = true
            var bytes: [UInt8] = []
            bytes.reserveCapacity(id.count)
            for b in id.utf8 {
                bytes.append(b)
                if b >= TokeniserStateVars.asciiUpperLimitByte {
                    asciiOnly = false
                    continue
                }
                switch b {
                case TokeniserStateVars.spaceByte,
                     TokeniserStateVars.tabByte,
                     TokeniserStateVars.newLineByte,
                     TokeniserStateVars.carriageReturnByte,
                     TokeniserStateVars.commaByte,
                     TokeniserStateVars.greaterThanByte,
                     TokeniserStateVars.plusByte,
                     TokeniserStateVars.tildeByte,
                     TokeniserStateVars.colonByte,
                     TokeniserStateVars.dotByte,
                     TokeniserStateVars.leftBracketByte,
                     TokeniserStateVars.hashByte:
                    return .none
                default:
                    break
                }
            }
            let idBytes = asciiOnly ? bytes : bytes.trim()
            if !idBytes.isEmpty {
                return .id(idBytes)
            }
            return .none
        }
        if trimmed.first == "." {
            let className = trimmed.dropFirst()
            if className.isEmpty {
                return .none
            }
            let classBytes = Array(className.utf8)
            var asciiOnly = true
            for b in classBytes {
                if b >= TokeniserStateVars.asciiUpperLimitByte {
                    asciiOnly = false
                    break
                }
                switch b {
                case TokeniserStateVars.spaceByte,
                     TokeniserStateVars.tabByte,
                     TokeniserStateVars.newLineByte,
                     TokeniserStateVars.carriageReturnByte,
                     TokeniserStateVars.commaByte,
                     TokeniserStateVars.greaterThanByte,
                     TokeniserStateVars.plusByte,
                     TokeniserStateVars.tildeByte,
                     TokeniserStateVars.colonByte,
                     TokeniserStateVars.leftBracketByte,
                     TokeniserStateVars.hashByte:
                    return .none
                default:
                    break
                }
            }
            if asciiOnly {
                if let parts = asciiClassPartsLowercased(classBytes) {
                    let firstClassNormalized = parts[0]
                    if parts.count == 1 {
                        return .className(firstClassNormalized)
                    }
                    return .classes(firstClassNormalized, Array(parts.dropFirst()))
                }
            }
            if let classParts = splitClassList(className) {
                let firstClassBytes = Array(classParts[0].utf8)
                let firstClassNormalized = Attributes.containsAsciiUppercase(firstClassBytes)
                    ? firstClassBytes.lowercased()
                    : firstClassBytes
                if classParts.count == 1 {
                    return .className(firstClassNormalized)
                }
                let otherClasses = classParts.dropFirst().map { part -> [UInt8] in
                    let bytes = Array(part.utf8)
                    return Attributes.containsAsciiUppercase(bytes) ? bytes.lowercased() : bytes
                }
                return .classes(firstClassNormalized, otherClasses)
            }
            return .none
        }
        if trimmed == "*" {
            return .all
        }
        
        if let open = trimmed.firstIndex(of: "[") {
            
            
            var scanIdx = trimmed.index(after: open)
            var inQuote: Character? = nil
            var close: String.Index? = nil
            while scanIdx < trimmed.endIndex {
                let ch = trimmed[scanIdx]
                if let q = inQuote {
                    if ch == q { inQuote = nil }
                } else if ch == "'" || ch == "\"" {
                    inQuote = ch
                } else if ch == "]" {
                    close = scanIdx
                    break
                }
                scanIdx = trimmed.index(after: scanIdx)
            }
            guard let close, close == trimmed.index(before: trimmed.endIndex) else {
                return .none
            }
            let tagPart = trimmed[..<open]
            let attrPart = trimmed[trimmed.index(after: open)..<close]
            if attrPart.isEmpty {
                return .none
            }
            if let eq = attrPart.firstIndex(of: "=") {
                if eq != attrPart.startIndex {
                    let op = attrPart[attrPart.index(before: eq)]
                    if op == "!" || op == "^" || op == "$" || op == "*" || op == "~" || op == "|" {
                        return .none
                    }
                }
                let keyPart = attrPart[..<eq]
                var valuePart = attrPart[attrPart.index(after: eq)...]
                if keyPart.isEmpty || valuePart.isEmpty {
                    return .none
                }
                if (valuePart.first == "\"" && valuePart.last == "\"") || (valuePart.first == "'" && valuePart.last == "'") {
                    valuePart = valuePart.dropFirst().dropLast()
                }
                if valuePart.isEmpty {
                    return .none
                }
                let rawKeyBytes = Array(keyPart.utf8).trim()
                let rawValueBytes = Array(valuePart.utf8).trim()
                if rawKeyBytes.isEmpty || rawValueBytes.isEmpty {
                    return .none
                }
                let keyBytes = Attributes.containsAsciiUppercase(rawKeyBytes) ? rawKeyBytes.lowercased() : rawKeyBytes
                let valueBytes = Attributes.containsAsciiUppercase(rawValueBytes) ? rawValueBytes.lowercased() : rawValueBytes
                let needsOriginal = keyBytes.starts(with: UTF8Arrays.absPrefix)
                let key = needsOriginal ? String(keyPart) : ""
                let value = needsOriginal ? String(valuePart) : ""
                if tagPart.isEmpty {
                    return .attrValue(keyBytes, valueBytes, key, value)
                }
                guard isSimpleIdent(tagPart) else { return .none }
                let rawTagBytes = Array(tagPart.utf8).trim()
                if rawTagBytes.isEmpty { return .none }
                let tagBytes = Attributes.containsAsciiUppercase(rawTagBytes) ? rawTagBytes.lowercased() : rawTagBytes
                return .tagAttrValue(tagBytes, Token.Tag.tagIdForBytes(tagBytes), keyBytes, valueBytes, key, value)
            }
            guard isSimpleIdent(attrPart) else { return .none }
            let rawAttrBytes = Array(attrPart.utf8).trim()
            if rawAttrBytes.isEmpty { return .none }
            let attrBytes = Attributes.containsAsciiUppercase(rawAttrBytes) ? rawAttrBytes.lowercased() : rawAttrBytes
            if tagPart.isEmpty {
                return .attr(attrBytes)
            }
            guard isSimpleIdent(tagPart) else { return .none }
            let rawTagBytes = Array(tagPart.utf8).trim()
            if rawTagBytes.isEmpty { return .none }
            let tagBytes = Attributes.containsAsciiUppercase(rawTagBytes) ? rawTagBytes.lowercased() : rawTagBytes
            return .tagAttr(tagBytes, Token.Tag.tagIdForBytes(tagBytes), attrBytes)
        }
        
        if let dot = trimmed.firstIndex(of: ".") {
            let tagPart = trimmed[..<dot]
            let classPart = trimmed[trimmed.index(after: dot)...]
            let tagBytes = Array(tagPart.utf8)
            let classBytes = Array(classPart.utf8)
            var asciiTag = !tagBytes.isEmpty
            for b in tagBytes {
                if b >= TokeniserStateVars.asciiUpperLimitByte {
                    asciiTag = false
                    break
                }
                if (b >= TokeniserStateVars.zeroByte && b <= TokeniserStateVars.nineByte) ||
                    (b >= TokeniserStateVars.upperAByte && b <= TokeniserStateVars.upperZByte) ||
                    (b >= TokeniserStateVars.lowerAByte && b <= TokeniserStateVars.lowerZByte) ||
                    b == TokeniserStateVars.hyphenByte || b == TokeniserStateVars.underscoreByte {
                    continue
                }
                asciiTag = false
                break
            }
            var asciiClass = !classBytes.isEmpty
            if asciiClass {
                for b in classBytes {
                    if b >= TokeniserStateVars.asciiUpperLimitByte {
                        asciiClass = false
                        break
                    }
                    switch b {
                    case TokeniserStateVars.spaceByte,
                         TokeniserStateVars.tabByte,
                         TokeniserStateVars.newLineByte,
                         TokeniserStateVars.carriageReturnByte,
                         TokeniserStateVars.commaByte,
                         TokeniserStateVars.greaterThanByte,
                         TokeniserStateVars.plusByte,
                         TokeniserStateVars.tildeByte,
                         TokeniserStateVars.colonByte,
                         TokeniserStateVars.leftBracketByte,
                         TokeniserStateVars.hashByte:
                        asciiClass = false
                        break
                    default:
                        break
                    }
                    if !asciiClass { break }
                }
            }
            if asciiTag, asciiClass, let parts = asciiClassPartsLowercased(classBytes) {
                let tagLower: [UInt8] = {
                    var out: [UInt8] = []
                    out.reserveCapacity(tagBytes.count)
                    for b in tagBytes {
                        let lower = (b >= TokeniserStateVars.upperAByte && b <= TokeniserStateVars.upperZByte) ? (b &+ 32) : b
                        out.append(lower)
                    }
                    return out
                }()
                let firstClassNormalized = parts[0]
                if parts.count == 1 {
                    return .tagClass(tagLower, Token.Tag.tagIdForBytes(tagLower), firstClassNormalized)
                }
                return .tagClasses(tagLower, Token.Tag.tagIdForBytes(tagLower), firstClassNormalized, Array(parts.dropFirst()))
            }
            if isSimpleIdent(tagPart) {
                if let classParts = splitClassList(classPart) {
                    let rawTagBytes = Array(tagPart.utf8).trim()
                    if rawTagBytes.isEmpty { return .none }
                    let tagBytes = Attributes.containsAsciiUppercase(rawTagBytes) ? rawTagBytes.lowercased() : rawTagBytes
                    if tagBytes.isEmpty { return .none }
                    let firstClassBytes = Array(classParts[0].utf8)
                    let firstClassNormalized = Attributes.containsAsciiUppercase(firstClassBytes)
                        ? firstClassBytes.lowercased()
                        : firstClassBytes
                    if classParts.count == 1 {
                        return .tagClass(tagBytes, Token.Tag.tagIdForBytes(tagBytes), firstClassNormalized)
                    }
                    let otherClasses = classParts.dropFirst().map { part -> [UInt8] in
                        let bytes = Array(part.utf8)
                        return Attributes.containsAsciiUppercase(bytes) ? bytes.lowercased() : bytes
                    }
                    return .tagClasses(tagBytes, Token.Tag.tagIdForBytes(tagBytes), firstClassNormalized, otherClasses)
                }
            }
            return .none
        }
        if let hash = trimmed.firstIndex(of: "#") {
            let tagPart = trimmed[..<hash]
            let idPart = trimmed[trimmed.index(after: hash)...]
            if isSimpleIdent(tagPart), isSimpleIdent(idPart) {
                let idBytes = Array(idPart.utf8).trim()
                if idBytes.isEmpty { return .none }
                let rawTagBytes = Array(tagPart.utf8).trim()
                if rawTagBytes.isEmpty { return .none }
                let tagBytes = Attributes.containsAsciiUppercase(rawTagBytes) ? rawTagBytes.lowercased() : rawTagBytes
                if tagBytes.isEmpty { return .none }
                return .tagId(tagBytes, Token.Tag.tagIdForBytes(tagBytes), idBytes)
            }
            return .none
        }
        if isSimpleIdent(trimmed[...]) {
            let rawTagBytes = Array(trimmed.utf8).trim()
            if rawTagBytes.isEmpty { return .none }
            let tagBytes = Attributes.containsAsciiUppercase(rawTagBytes) ? rawTagBytes.lowercased() : rawTagBytes
            if tagBytes.isEmpty { return .none }
            return .tag(tagBytes, Token.Tag.tagIdForBytes(tagBytes))
        }
        return .none
    }

    private static func fastSelectQuery(_ query: String, _ roots: Array<Element>, _ trimmed: String) throws -> Elements? {
        let plan = cachedFastQueryPlan(trimmed)
        if case .none = plan {
            return nil
        }
        if roots.count == 1, let root = roots.first {
            return try plan.apply(root)
        }
        var elements: Array<Element> = []
        var seenIds = Set<ObjectIdentifier>()
        seenIds.reserveCapacity(roots.count * 8)
        for root in roots {
            guard let found = try plan.apply(root) else {
                return nil
            }
            for el in found.array() {
                let id = ObjectIdentifier(el)
                if seenIds.contains(id) {
                    continue
                }
                seenIds.insert(id)
                elements.append(el)
            }
        }
        return Elements(elements)
    }
    
    
    
    private static func fastSelect(_ evaluator: Evaluator, _ root: Element) throws -> Elements? {
        if let eval = evaluator as? Evaluator.Tag {
            return try root.getElementsByTag(eval.tagNameNormal)
        }
        if let eval = evaluator as? Evaluator.Id {
            return root.getElementsById(eval.idBytes)
        }
        if let eval = evaluator as? Evaluator.Class {
            let key = eval.classNameBytes
            let normalized = Attributes.containsAsciiUppercase(key) ? key.lowercased() : key
            return root.getElementsByClassNormalizedBytes(normalized)
        }
        if let eval = evaluator as? Evaluator.Attribute {
            return root.getElementsByAttributeNormalized(eval.keyBytes)
        }
        if let eval = evaluator as? Evaluator.AttributeWithValue {
            return try root.getElementsByAttributeValueNormalized(
                eval.keyBytes,
                eval.valueBytes,
                eval.key,
                eval.value
            )
        }
        if let eval = evaluator as? CombiningEvaluator.And {
            return try fastSelectAnd(eval, root)
        }
        return nil
    }

    private struct IndexedCandidate {
        let elements: Elements
        let priority: Int
        let evaluator: Evaluator
    }

    
    
    private static func fastSelectAnd(_ evaluator: CombiningEvaluator.And, _ root: Element) throws -> Elements? {
        var best: IndexedCandidate? = nil
        for sub in evaluator.evaluators {
            if let candidate = try indexedCandidate(for: sub, root) {
                if best == nil || candidate.priority < best!.priority {
                    best = candidate
                }
            }
        }
        guard let best else { return nil }

        let output = Elements()
        output.reserveCapacity(best.elements.size())
        let skipEval = best.evaluator
        for element in best.elements.array() {
            var matchesAll = true
            for sub in evaluator.evaluators {
                if sub === skipEval {
                    continue
                }
                if try !sub.matches(root, element) {
                    matchesAll = false
                    break
                }
            }
            if matchesAll {
                output.add(element)
            }
        }
        return output
    }

    private static func indexedCandidate(for evaluator: Evaluator, _ root: Element) throws -> IndexedCandidate? {
        if let eval = evaluator as? Evaluator.Id {
            return IndexedCandidate(elements: root.getElementsById(eval.idBytes), priority: 0, evaluator: evaluator)
        }
        if let eval = evaluator as? Evaluator.AttributeWithValue {
            let normalizedKey = eval.keyBytes
            guard Element.isHotAttributeKey(normalizedKey) else { return nil }
            return IndexedCandidate(
                elements: try root.getElementsByAttributeValueNormalized(
                    eval.keyBytes,
                    eval.valueBytes,
                    eval.key,
                    eval.value
                ),
                priority: 1,
                evaluator: evaluator
            )
        }
        if let eval = evaluator as? Evaluator.Class {
            let key = eval.classNameBytes
            let normalized = Attributes.containsAsciiUppercase(key) ? key.lowercased() : key
            return IndexedCandidate(elements: root.getElementsByClassNormalizedBytes(normalized), priority: 2, evaluator: evaluator)
        }
        if let eval = evaluator as? Evaluator.Attribute {
            return IndexedCandidate(elements: root.getElementsByAttributeNormalized(eval.keyBytes), priority: 3, evaluator: evaluator)
        }
        if let eval = evaluator as? Evaluator.Tag {
            return IndexedCandidate(elements: try root.getElementsByTag(eval.tagNameNormal), priority: 4, evaluator: evaluator)
        }
        return nil
    }

    
    static func filterOut(_ elements: Array<Element>, _ outs: Array<Element>) -> Elements {
        let output: Elements = Elements()
        for el: Element in elements where !outs.contains(el) {
            output.add(el)
        }
        return output
    }
}
