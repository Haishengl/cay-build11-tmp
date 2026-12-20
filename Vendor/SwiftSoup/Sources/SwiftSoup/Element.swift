






import Foundation





@usableFromInline
final class SelectorResultCache {
    @usableFromInline
    final class LRUNode {
        let key: String
        var value: Elements
        var prev: LRUNode?
        var next: LRUNode?

        init(key: String, value: Elements) {
            self.key = key
            self.value = value
        }
    }

    @usableFromInline
    final class LRUMap {
        let capacity: Int
        private var nodes: [String: LRUNode] = [:]
        private var head: LRUNode?
        private var tail: LRUNode?

        init(capacity: Int) {
            self.capacity = max(1, capacity)
        }

        @inline(__always)
        func contains(_ key: String) -> Bool {
            return nodes[key] != nil
        }

        @inline(__always)
        func get(_ key: String) -> Elements? {
            guard let node = nodes[key] else { return nil }
            moveToHead(node)
            return node.value
        }

        @inline(__always)
        func set(_ key: String, _ value: Elements) -> LRUNode? {
            if let node = nodes[key] {
                node.value = value
                moveToHead(node)
                return nil
            }
            let node = LRUNode(key: key, value: value)
            nodes[key] = node
            insertAtHead(node)
            if nodes.count > capacity {
                return popTail()
            }
            return nil
        }

        @inline(__always)
        func remove(_ key: String) -> Elements? {
            guard let node = nodes.removeValue(forKey: key) else { return nil }
            removeNode(node)
            return node.value
        }

        @inline(__always)
        func popTail() -> LRUNode? {
            guard let tail else { return nil }
            removeNode(tail)
            nodes.removeValue(forKey: tail.key)
            return tail
        }

        @inline(__always)
        func clear() {
            nodes.removeAll(keepingCapacity: true)
            head = nil
            tail = nil
        }

        @inline(__always)
        private func insertAtHead(_ node: LRUNode) {
            node.prev = nil
            node.next = head
            if let head {
                head.prev = node
            } else {
                tail = node
            }
            head = node
        }

        @inline(__always)
        private func moveToHead(_ node: LRUNode) {
            guard head !== node else { return }
            removeNode(node)
            insertAtHead(node)
        }

        @inline(__always)
        private func removeNode(_ node: LRUNode) {
            let prev = node.prev
            let next = node.next
            if let prev {
                prev.next = next
            } else {
                head = next
            }
            if let next {
                next.prev = prev
            } else {
                tail = prev
            }
            node.prev = nil
            node.next = nil
        }
    }

    @usableFromInline
    let probationary: LRUMap
    @usableFromInline
    let protected: LRUMap
    private let doorkeeperCapacity: Int
    private var doorkeeper: Set<String> = []
    private var doorkeeperOrder: [String] = []

    init(capacity: Int) {
        let protectedCap = max(1, (capacity * 3) / 4)
        let probationaryCap = max(1, capacity - protectedCap)
        probationary = LRUMap(capacity: probationaryCap)
        protected = LRUMap(capacity: protectedCap)
        doorkeeperCapacity = max(1, capacity)
        doorkeeper.reserveCapacity(doorkeeperCapacity)
        doorkeeperOrder.reserveCapacity(doorkeeperCapacity)
    }

    @inline(__always)
    func get(_ key: String) -> Elements? {
        if let value = protected.get(key) {
            return value
        }
        if let value = probationary.remove(key) {
            if let evicted = protected.set(key, value) {
                _ = probationary.set(evicted.key, evicted.value)
            }
            return value
        }
        return nil
    }

    @inline(__always)
    func put(_ key: String, _ value: Elements) {
        if protected.contains(key) {
            _ = protected.set(key, value)
            return
        }
        if probationary.contains(key) {
            _ = probationary.set(key, value)
            return
        }
        if doorkeeper.contains(key) {
            doorkeeper.remove(key)
            if let idx = doorkeeperOrder.firstIndex(of: key) {
                doorkeeperOrder.remove(at: idx)
            }
            _ = probationary.set(key, value)
            return
        }
        doorkeeper.insert(key)
        doorkeeperOrder.append(key)
        if doorkeeperOrder.count > doorkeeperCapacity {
            let removed = doorkeeperOrder.removeFirst()
            doorkeeper.remove(removed)
        }
    }

    @inline(__always)
    func clear() {
        probationary.clear()
        protected.clear()
        doorkeeper.removeAll(keepingCapacity: true)
        doorkeeperOrder.removeAll(keepingCapacity: true)
    }
}



@usableFromInline
final class SelectorQueryStats {
    let windowSize: Int
    private var queries: [String]
    private var hits: [UInt8]
    private var index: Int = 0
    private var filled: Bool = false
    private var uniqueCounts: [String: Int] = [:]
    private var hitCount: Int = 0

    init(windowSize: Int) {
        self.windowSize = max(1, windowSize)
        self.queries = Array(repeating: "", count: self.windowSize)
        self.hits = Array(repeating: 0, count: self.windowSize)
        self.uniqueCounts.reserveCapacity(self.windowSize)
    }

    @inline(__always)
    func record(_ query: String, hit: Bool) {
        if filled {
            let oldQuery = queries[index]
            let oldHit = hits[index]
            if oldHit != 0 {
                hitCount &-= 1
            }
            if let count = uniqueCounts[oldQuery] {
                if count <= 1 {
                    uniqueCounts.removeValue(forKey: oldQuery)
                } else {
                    uniqueCounts[oldQuery] = count - 1
                }
            }
        }
        queries[index] = query
        let hitByte: UInt8 = hit ? 1 : 0
        hits[index] = hitByte
        if hitByte != 0 {
            hitCount &+= 1
        }
        uniqueCounts[query, default: 0] &+= 1
        index &+= 1
        if index >= windowSize {
            index = 0
            filled = true
        }
    }

    @inline(__always)
    func totalCount() -> Int {
        return filled ? windowSize : index
    }

    @inline(__always)
    func uniqueCount() -> Int {
        return uniqueCounts.count
    }

    @inline(__always)
    func hitsInWindow() -> Int {
        return hitCount
    }

    @inline(__always)
    func reset() {
        uniqueCounts.removeAll(keepingCapacity: true)
        hitCount = 0
        index = 0
        filled = false
    }
}

open class Element: Node {
    var _tag: Tag
    
    private static let classString = "class".utf8Array
    private static let emptyString = "".utf8Array
    @usableFromInline
    internal static let idString = "id".utf8Array
    private static let rootString = "#root".utf8Array
    
    @usableFromInline
    internal static let dynamicAttributeValueIndexMaxKeys: Int = 8
    @usableFromInline
    internal static let hotAttributeIndexKeys: Set<ByteSlice> = Set([
        "href".utf8Array,
        "src".utf8Array,
        "srcset".utf8Array,
        "data-src".utf8Array,
        "data-srcset".utf8Array,
        "data-original".utf8Array,
        "data-lazy-src".utf8Array,
        "data-lazy-srcset".utf8Array,
        "rel".utf8Array,
        "itemtype".utf8Array,
        "itemprop".utf8Array,
        "property".utf8Array,
        "name".utf8Array,
        "content".utf8Array,
        "role".utf8Array,
        "aria-hidden".utf8Array,
        "type".utf8Array,
        "charset".utf8Array
    ].map { ByteSlice.fromArray($0.lowercased()) })


    
    
    @usableFromInline
    internal var normalizedTagNameIndex: [[UInt8]: [Weak<Element>]]? = nil
    @usableFromInline
    internal var isTagQueryIndexDirty: Bool = false
    
    
    
    @usableFromInline
    internal var normalizedClassNameIndex: [[UInt8]: [Weak<Element>]]? = nil
    @usableFromInline
    internal var isClassQueryIndexDirty: Bool = false
    
    
    
    @usableFromInline
    internal var normalizedIdIndex: [[UInt8]: [Weak<Element>]]? = nil
    @usableFromInline
    internal var isIdQueryIndexDirty: Bool = false
    
    
    
    @usableFromInline
    internal var normalizedAttributeNameIndex: [ByteSlice: [Weak<Element>]]? = nil
    @usableFromInline
    internal var isAttributeQueryIndexDirty: Bool = false

    
    
    
    @usableFromInline
    internal var normalizedAttributeValueIndex: [ByteSlice: [ByteSlice: [Weak<Element>]]]? = nil
    @usableFromInline
    internal var isAttributeValueQueryIndexDirty: Bool = false
    
    @usableFromInline
    internal var dynamicAttributeValueIndexKeySet: Set<ByteSlice>? = nil
    @usableFromInline
    internal var dynamicAttributeValueIndexKeyOrder: [ByteSlice]? = nil
    @usableFromInline
    internal var suppressQueryIndexDirty: Bool = false

    
    @usableFromInline
    internal static let selectorResultCacheCapacity: Int = 256
    @usableFromInline
    internal static let selectorResultCacheScanWindowMultiplier: Int = 2
    @usableFromInline
    internal static let selectorResultCacheScanUniqueThresholdNumerator: Int = 3
    @usableFromInline
    internal static let selectorResultCacheScanUniqueThresholdDenominator: Int = 2
    @usableFromInline
    internal static let selectorResultCacheScanHitRatePermille: Int = 20 
    @usableFromInline
    internal var selectorResultCache: SelectorResultCache? = nil
    @usableFromInline
    internal var selectorResultTextVersion: Int = 0
    @usableFromInline
    internal var selectorCacheBypassRemaining: Int = 0
    @usableFromInline
    internal var selectorQueryStats: SelectorQueryStats? = nil
    @usableFromInline
    internal weak var selectorResultCacheRoot: Node? = nil
    
    
    
    
    
    








    public convenience init(_ tag: Tag, _ baseUri: String, _ attributes: Attributes, skipChildReserve: Bool = false) {
        self.init(tag, baseUri.utf8Array, attributes, skipChildReserve: skipChildReserve)
        attributes.ownerElement = self
    }
    
    public init(_ tag: Tag, _ baseUri: [UInt8], _ attributes: Attributes, skipChildReserve: Bool = false) {
        self._tag = tag
        super.init(baseUri, attributes: attributes, skipChildReserve: skipChildReserve)
        attributes.ownerElement = self
    }
    








    public convenience init(_ tag: Tag, _ baseUri: String, skipChildReserve: Bool = false) {
        self.init(tag, baseUri.utf8Array, skipChildReserve: skipChildReserve)
        attributes?.ownerElement = self
    }
    
    public init(_ tag: Tag, _ baseUri: [UInt8], skipChildReserve: Bool = false) {
        self._tag = tag
        super.init(baseUri, attributes: nil, skipChildReserve: skipChildReserve)
    }
    
    public override func nodeNameUTF8() -> [UInt8] {
        return _tag.getNameUTF8()
    }
    
    public override func nodeName() -> String {
        return _tag.getName()
    }
    




    open func tagNameUTF8() -> [UInt8] {
        return _tag.getNameUTF8()
    }
    open func tagNameNormalUTF8() -> [UInt8] {
        return _tag.getNameNormalUTF8()
    }
    open func tagName() -> String {
        return _tag.getName()
    }
    open func tagNameNormal() -> String {
        return _tag.getNameNormal()
    }
    
    






    @discardableResult
    public func tagName(_ tagName: [UInt8]) throws -> Element {
        try Validate.notEmpty(string: tagName, msg: "Tag name must not be empty.")
        _tag = try Tag.valueOf(tagName, ParseSettings.preserveCase) 
        markTagQueryIndexDirty()
        bumpTextMutationVersion()
        markSourceDirty()
        return self
    }
    
    @discardableResult
    public func tagName(_ tagName: String) throws -> Element {
        return try self.tagName(tagName.utf8Array)
    }
    
    




    open func tag() -> Tag {
        return _tag
    }

    
    





    open func isBlock() -> Bool {
        return _tag.isBlock()
    }
    
    
    open func isEmpty() -> Bool {
        return childNodes.isEmpty
    }
    
    




    open func id() -> String {
        guard let attributes else { return "" }
        do {
            return try String(decoding: attributes.getIgnoreCase(key: Element.idString), as: UTF8.self)
        } catch {}
        return ""
    }

    @inline(__always)
    open func idUTF8() -> [UInt8] {
        guard let attributes else { return [] }
        do {
            return try attributes.getIgnoreCase(key: Element.idString)
        } catch {}
        return []
    }
    
    
    @inline(__always)
    private func ensureAttributes() -> Attributes {
        if let attributes {
            return attributes
        }
        let created = Attributes()
        created.ownerElement = self
        attributes = created
        return created
    }

    @inline(__always)
    open override func getAttributes() -> Attributes? {
        return ensureAttributes()
    }

    @inline(__always)
    open override func attr(_ attributeKey: [UInt8]) throws -> [UInt8] {
        guard attributes != nil else {
            if Element.isAbsAttributeKey(attributeKey) {
                return try absUrl(attributeKey.substring(UTF8Arrays.absPrefix.count))
            }
            return []
        }
        return try super.attr(attributeKey)
    }

    @inline(__always)
    internal func attrSlice(_ attributeKey: [UInt8]) -> ByteSlice? {
        guard let attributes else { return nil }
        if Element.isAbsAttributeKey(attributeKey) {
            return nil
        }
        return attributes.valueSliceCaseSensitive(attributeKey)
    }

    @usableFromInline
    @inline(__always)
    static func isAbsAttributeKey(_ attributeKey: [UInt8]) -> Bool {
        if attributeKey.count < UTF8Arrays.absPrefix.count {
            return false
        }
        @inline(__always)
        func lowerAscii(_ b: UInt8) -> UInt8 {
            return (b >= 65 && b <= 90) ? (b &+ 32) : b
        }
        return lowerAscii(attributeKey[0]) == UTF8Arrays.absPrefix[0] &&
            lowerAscii(attributeKey[1]) == UTF8Arrays.absPrefix[1] &&
            lowerAscii(attributeKey[2]) == UTF8Arrays.absPrefix[2] &&
            attributeKey[3] == UTF8Arrays.absPrefix[3]
    }

    @inline(__always)
    open override func attr(_ attributeKey: String) throws -> String {
        if let lookup = UTF8Arrays.attributeLookup[attributeKey] {
            return try String(decoding: attr(lookup), as: UTF8.self)
        }
        return try String(decoding: attr(attributeKey.utf8Array), as: UTF8.self)
    }
    
    





    @discardableResult
    @inline(__always)
    open override func attr(_ attributeKey: [UInt8], _ attributeValue: [UInt8]) throws -> Element {
        _ = ensureAttributes()
        try super.attr(attributeKey, attributeValue)
        return self
    }
    
    





    @discardableResult
    @inline(__always)
    open override func attr(_ attributeKey: String, _ attributeValue: String) throws -> Element {
        _ = ensureAttributes()
        if let lookup = UTF8Arrays.attributeLookup[attributeKey] {
            try super.attr(lookup, attributeValue.utf8Array)
            return self
        }
        try super.attr(attributeKey.utf8Array, attributeValue.utf8Array)
        return self
    }
    
    









    @discardableResult
    @inline(__always)
    open func attr(_ attributeKey: [UInt8], _ attributeValue: Bool) throws -> Element {
        _ = ensureAttributes()
        try attributes?.put(attributeKey, attributeValue)
        markSourceDirty()
        return self
    }
    
    









    @discardableResult
    @inline(__always)
    open func attr(_ attributeKey: String, _ attributeValue: Bool) throws -> Element {
        _ = ensureAttributes()
        if let lookup = UTF8Arrays.attributeLookup[attributeKey] {
            try attributes?.put(lookup, attributeValue)
            markSourceDirty()
            return self
        }
        try attributes?.put(attributeKey.utf8Array, attributeValue)
        markSourceDirty()
        return self
    }
    
    













    @inline(__always)
    open func dataset() -> Dictionary<String, String> {
        return ensureAttributes().dataset()
    }
    
    @inline(__always)
    open override func parent() -> Element? {
        return parentNode as? Element
    }
    
    



    @inline(__always)
    open func parents() -> Elements {
        let parents: Elements = Elements()
        Element.accumulateParents(self, parents)
        return parents
    }
    
    @inline(__always)
    private static func accumulateParents(_ el: Element, _ parents: Elements) {
        let parent: Element? = el.parent()
        if (parent != nil && !(parent!.tagNameUTF8() == Element.rootString)) {
            parents.add(parent!)
            accumulateParents(parent!, parents)
        }
    }
    
    










    @inline(__always)
    open func child(_ index: Int) -> Element {
        return children().get(index)
    }
    
    







    @inline(__always)
    open func children() -> Elements {
        
        return Elements(childNodes.lazy.compactMap { $0 as? Element })
    }
    
    














    @inline(__always)
    open func textNodes() -> Array<TextNode> {
        return childNodes.compactMap { $0 as? TextNode }
    }
    
    








    @inline(__always)
    open func dataNodes() -> Array<DataNode> {
        return childNodes.compactMap { $0 as? DataNode }
    }
    
    















    @inline(__always)
    public func select(_ cssQuery: String)throws->Elements {
        return try CssSelector.select(cssQuery, self)
    }
    
    









    @inline(__always)
    public func select(_ evaluator: Evaluator)throws->Elements {
        return try CssSelector.select(evaluator, self)
    }
    
    




    @inline(__always)
    public func iS(_ cssQuery: String)throws->Bool {
        return try iS(QueryParser.parse(cssQuery))
    }
    
    





    @inline(__always)
    public func iS(_ evaluator: Evaluator)throws->Bool {
        guard let od = self.ownerDocument() else {
            return false
        }
        return try evaluator.matches(od, self)
    }
    
    





    @discardableResult
    @inline(__always)
    public func appendChild(_ child: Node) throws -> Element {
        
        let isBulkBuilding = treeBuilder?.isBulkBuilding == true
        if isBulkBuilding, child.parentNode == nil {
            
            child.treeBuilder = treeBuilder
            child.parentNode = self
        } else {
            try reparentChild(child)
        }
        childNodes.append(child)
        child.setSiblingIndex(childNodes.count - 1)
        if !isBulkBuilding {
            child.markSourceDirty()
            markSourceDirty()
        }
        return self
    }
    
    





    @discardableResult
    @inline(__always)
    public func prependChild(_ child: Node)throws->Element {
        try addChildren(0, child)
        return self
    }
    
    








    @discardableResult
    @inline(__always)
    public func insertChildren(_ index: Int, _ children: Array<Node>)throws->Element {
        
        var index = index
        let currentSize: Int = childNodeSize()
        if (index < 0) { index += currentSize + 1} 
        try Validate.isTrue(val: index >= 0 && index <= currentSize, msg: "Insert position out of bounds.")
        
        try addChildren(index, children)
        return self
    }
    
    






    @discardableResult
    @inline(__always)
    public func appendElement(_ tagName: String) throws -> Element {
        return try appendElement(tagName.utf8Array)
    }
    
    @discardableResult
    @inline(__always)
    internal func appendElement(_ tagName: [UInt8]) throws -> Element {
        let child: Element = Element(try Tag.valueOf(tagName), getBaseUriUTF8())
        if let treeBuilder {
            child.treeBuilder = treeBuilder
        }
        try appendChild(child)
        return child
    }
    
    






    @discardableResult
    @inline(__always)
    public func prependElement(_ tagName: String) throws -> Element {
        return try prependElement(tagName.utf8Array)
    }
    
    @discardableResult
    @inline(__always)
    internal func prependElement(_ tagName: [UInt8]) throws -> Element {
        let child: Element = Element(try Tag.valueOf(tagName), getBaseUriUTF8())
        if let treeBuilder {
            child.treeBuilder = treeBuilder
        }
        try prependChild(child)
        return child
    }
    
    





    @discardableResult
    @inline(__always)
    public func appendText(_ text: String) throws -> Element {
        let node: TextNode = TextNode(text.utf8Array, getBaseUriUTF8())
        try appendChild(node)
        return self
    }
    
    





    @discardableResult
    public func prependText(_ text: String) throws -> Element {
        let node: TextNode = TextNode(text.utf8Array, getBaseUriUTF8())
        try prependChild(node)
        return self
    }
    
    





    @discardableResult
    @inline(__always)
    public func append(_ html: String) throws -> Element {
        let nodes: Array<Node> = try Parser.parseFragment(html.utf8Array, self, getBaseUriUTF8())
        try addChildren(nodes)
        return self
    }
    
    





    @discardableResult
    @inline(__always)
    public func prepend(_ html: String)throws->Element {
        let nodes: Array<Node> = try Parser.parseFragment(html.utf8Array, self, getBaseUriUTF8())
        try addChildren(0, nodes)
        return self
    }
    
    






    @discardableResult
    @inline(__always)
    open override func before(_ html: String)throws->Element {
        return try super.before(html) as! Element
    }
    
    





    @discardableResult
    @inline(__always)
    open override func before(_ node: Node)throws->Element {
        return try super.before(node) as! Element
    }
    
    






    @discardableResult
    @inline(__always)
    open override func after(_ html: String) throws -> Element {
        return try super.after(html) as! Element
    }
    
    





    @inline(__always)
    open override func after(_ node: Node) throws -> Element {
        return try super.after(node) as! Element
    }
    
    



    @discardableResult
    @inline(__always)
    public func empty() -> Element {
        markQueryIndexesDirty()
        childNodes.removeAll()
        bumpTextMutationVersion()
        markSourceDirty()
        return self
    }
    
    





    @discardableResult
    @inline(__always)
    open override func wrap(_ html: String) throws -> Element {
        return try super.wrap(html) as! Element
    }
    
    








    public func cssSelector() throws -> String {
        let elementId = id()
        if !elementId.isEmpty {
            return "#" + Element.cssEscapeIdentifier(elementId)
        }
        
        
        let tagName: String = self.tagName().replacingOccurrences(of: ":", with: "|")
        var selector: String = tagName
        let cl = try classNames()
        let classes: String = cl.map(Element.cssEscapeIdentifier).joined(separator: ".")
        if !classes.isEmpty {
            selector.append(".")
            selector.append(classes)
        }
        
        if (parent() == nil || ((parent() as? Document) != nil)) 
        {
            return selector
        }
        
        selector.insert(contentsOf: " > ", at: selector.startIndex)
        if (try parent()!.select(selector).array().count > 1) {
            selector.append(":nth-child(\(try elementSiblingIndex() + 1))")
        }
        
        return try parent()!.cssSelector() + (selector)
    }

    private static func cssEscapeIdentifier(_ identifier: String) -> String {
        var escaped = ""
        escaped.reserveCapacity(identifier.count)

        for character in identifier {
            if Character.isLetterOrDigit(character) || character == "-" || character == "_" {
                escaped.append(character)
            } else {
                escaped.append("\\")
                escaped.append(character)
            }
        }

        return escaped
    }
    
    




    public func siblingElements() -> Elements {
        if (parentNode == nil) {return Elements()}
        
        let elements: Array<Element>? = parent()?.children().array()
        let siblings: Elements = Elements()
        if let elements = elements {
            for el: Element in elements {
                if (el != self) {
                    siblings.add(el)
                }
            }
        }
        return siblings
    }
    
    








    public func nextElementSibling()throws->Element? {
        if (parentNode == nil) {return nil}
        let siblings: Array<Element>? = parent()?.children().array()
        let index: Int? = try Element.indexInList(self, siblings)
        try Validate.notNull(obj: index)
        if let siblings = siblings {
            if (siblings.count > index!+1) {
                return siblings[index!+1]
            } else {
                return nil
            }
        }
        return nil
    }
    
    




    public func previousElementSibling()throws->Element? {
        if (parentNode == nil) {return nil}
        let siblings: Array<Element>? = parent()?.children().array()
        let index: Int? = try Element.indexInList(self, siblings)
        try Validate.notNull(obj: index)
        if (index! > 0) {
            return siblings?[index!-1]
        } else {
            return nil
        }
    }
    
    



    public func firstElementSibling() -> Element? {
        
        let siblings: Array<Element>? = parent()?.children().array()
        return (siblings != nil && siblings!.count > 1) ? siblings![0] : nil
    }
    
    





    public func elementSiblingIndex()throws->Int {
        if (parent() == nil) {return 0}
        let x = try Element.indexInList(self, parent()?.children().array())
        return x == nil ? 0 : x!
    }
    
    



    @inline(__always)
    public func lastElementSibling() -> Element? {
        let siblings: Array<Element>? = parent()?.children().array()
        return (siblings != nil && siblings!.count > 1) ? siblings![siblings!.count - 1] : nil
    }
    
    private static func indexInList(_ search: Element, _ elements: Array<Element>?)throws->Int? {
        try Validate.notNull(obj: elements)
        return elements?.firstIndex(of: search)
    }
    
    
    

    




    @inline(__always)
    public func getElementsByTag(_ tagName: String) throws -> Elements {
        if let lookup = UTF8Arrays.tagLookup[tagName] {
            return try getElementsByTagNormalized(lookup)
        }
        let tagBytes = tagName.utf8Array
        if Attributes.containsAsciiUppercase(tagBytes) {
            let lowered = tagName.lowercased()
            if let lookup = UTF8Arrays.tagLookup[lowered] {
                return try getElementsByTagNormalized(lookup)
            }
        }
        return try getElementsByTag(tagBytes)
    }
    
    




    @inline(__always)
    public func getElementsByTag(_ tagName: [UInt8]) throws -> Elements {
        try Validate.notEmpty(string: tagName)
        let trimmed = tagName.trim()
        if trimmed.isEmpty {
            return Elements()
        }
        if !Attributes.containsAsciiUppercase(trimmed) {
            return try getElementsByTagNormalized(trimmed)
        }
        let normalizedTagName = trimmed.lowercased()
        let weakElements = tagQueryIndexForKey(normalizedTagName)
        return Elements(weakElements.compactMap { $0.value })
    }

    




    @inline(__always)
    public func getElementsByTagNormalized(_ normalizedTagName: [UInt8]) throws -> Elements {
        try Validate.notEmpty(string: normalizedTagName)
        let needsTrim = (normalizedTagName.first?.isWhitespace ?? false) || (normalizedTagName.last?.isWhitespace ?? false)
        let key = needsTrim ? normalizedTagName.trim() : normalizedTagName
        if key.isEmpty {
            return Elements()
        }
        let weakElements = tagQueryIndexForKey(key)
        return Elements(weakElements.compactMap { $0.value })
    }
    
    





    @usableFromInline
    func getElementsById(_ id: [UInt8]) -> Elements {
        let needsTrim = (id.first?.isWhitespace ?? false) || (id.last?.isWhitespace ?? false)
        let key = needsTrim ? id.trim() : id
        if key.isEmpty {
            return Elements()
        }
        if isIdQueryIndexDirty || normalizedIdIndex == nil {
            rebuildQueryIndexesForAllIds()
            isIdQueryIndexDirty = false
        }
        
        let results = normalizedIdIndex?[key]?.compactMap { $0.value } ?? []
        return Elements(results)
    }
    
    








    @inline(__always)
    public func getElementById(_ id: String) throws -> Element? {
        let idBytes = id.utf8Array
        try Validate.notEmpty(string: idBytes)
        let needsTrim = (idBytes.first?.isWhitespace ?? false) || (idBytes.last?.isWhitespace ?? false)
        let key = needsTrim ? idBytes.trim() : idBytes
        if key.isEmpty {
            return nil
        }
        if isIdQueryIndexDirty || normalizedIdIndex == nil {
            rebuildQueryIndexesForAllIds()
            isIdQueryIndexDirty = false
        }
        
        if let weakElements = normalizedIdIndex?[key] {
            for weak in weakElements {
                if let element = weak.value {
                    return element
                }
            }
        }
        return nil
    }
    
    









    @inline(__always)
    public func getElementsByClass(_ className: String) throws -> Elements {
        DebugTrace.log("Element.getElementsByClass: \(className)")
        let key = className.utf8Array
        if isClassQueryIndexDirty || normalizedClassNameIndex == nil {
            DebugTrace.log("Element.getElementsByClass: rebuilding class index")
            rebuildQueryIndexesForAllClasses()
            isClassQueryIndexDirty = false
        }
        let normalizedKey: [UInt8]
        if !Attributes.containsAsciiUppercase(key) {
            normalizedKey = key
        } else {
            normalizedKey = key.lowercased()
        }
        let results = normalizedClassNameIndex?[normalizedKey]?.compactMap { $0.value } ?? []
        return Elements(results)
    }

    @inline(__always)
    @usableFromInline
    internal func getElementsByClassNormalizedBytes(_ normalizedClassName: [UInt8]) -> Elements {
        if normalizedClassName.isEmpty {
            return Elements()
        }
        if isClassQueryIndexDirty || normalizedClassNameIndex == nil {
            rebuildQueryIndexesForAllClasses()
            isClassQueryIndexDirty = false
        }
        let results = normalizedClassNameIndex?[normalizedClassName]?.compactMap { $0.value } ?? []
        return Elements(results)
    }
    
    





    @inline(__always)
    public func getElementsByAttribute(_ key: String) throws -> Elements {
        try Validate.notEmpty(string: key.utf8Array)
        let keyBytes = key.utf8Array
        @inline(__always)
        func hasAbsPrefix(_ bytes: [UInt8]) -> Bool {
            if bytes.count < UTF8Arrays.absPrefix.count { return false }
            @inline(__always)
            func lowerAscii(_ b: UInt8) -> UInt8 {
                return (b >= 65 && b <= 90) ? b &+ 32 : b
            }
            return lowerAscii(bytes[0]) == UTF8Arrays.absPrefix[0] &&
                lowerAscii(bytes[1]) == UTF8Arrays.absPrefix[1] &&
                lowerAscii(bytes[2]) == UTF8Arrays.absPrefix[2] &&
                bytes[3] == UTF8Arrays.absPrefix[3]
        }
        let needsTrim = (keyBytes.first?.isWhitespace ?? false) || (keyBytes.last?.isWhitespace ?? false)
        let keyForPrefix = needsTrim ? keyBytes.trim() : keyBytes
        if hasAbsPrefix(keyForPrefix) {
            return try Collector.collect(Evaluator.Attribute(key), self)
        }
        let keySlice = ByteSlice.fromArray(keyBytes)
        let trimmedSlice = needsTrim ? keySlice.trim() : keySlice
        let normalizedKey = Attributes.containsAsciiUppercase(trimmedSlice) ? trimmedSlice.lowercased() : trimmedSlice
        if isAttributeQueryIndexDirty || normalizedAttributeNameIndex == nil {
            rebuildQueryIndexesForAllAttributes()
            isAttributeQueryIndexDirty = false
        }
        
        let results = normalizedAttributeNameIndex?[normalizedKey]?.compactMap { $0.value } ?? []
        return Elements(results)
    }

    




    @inline(__always)
    public func getElementsByAttributeNormalized(_ normalizedKey: [UInt8]) -> Elements {
        let needsTrim = (normalizedKey.first?.isWhitespace ?? false) || (normalizedKey.last?.isWhitespace ?? false)
        let key = needsTrim ? normalizedKey.trim() : normalizedKey
        if key.isEmpty {
            return Elements()
        }
        if isAttributeQueryIndexDirty || normalizedAttributeNameIndex == nil {
            rebuildQueryIndexesForAllAttributes()
            isAttributeQueryIndexDirty = false
        }
        let keySlice = ByteSlice.fromArray(key)
        let results = normalizedAttributeNameIndex?[keySlice]?.compactMap { $0.value } ?? []
        return Elements(results)
    }
    
    





    @inline(__always)
    public func getElementsByAttributeStarting(_ keyPrefix: String) throws -> Elements {
        try Validate.notEmpty(string: keyPrefix.utf8Array)
        let keyPrefix = keyPrefix.trim()
        return try Collector.collect(Evaluator.AttributeStarting(keyPrefix.utf8Array), self)
    }
    
    






    @inline(__always)
    public func getElementsByAttributeValue(_ key: String, _ value: String)throws->Elements {
        let keyBytes = key.utf8Array
        @inline(__always)
        func hasAbsPrefix(_ bytes: [UInt8]) -> Bool {
            if bytes.count < UTF8Arrays.absPrefix.count { return false }
            @inline(__always)
            func lowerAscii(_ b: UInt8) -> UInt8 {
                return (b >= 65 && b <= 90) ? b &+ 32 : b
            }
            return lowerAscii(bytes[0]) == UTF8Arrays.absPrefix[0] &&
                lowerAscii(bytes[1]) == UTF8Arrays.absPrefix[1] &&
                lowerAscii(bytes[2]) == UTF8Arrays.absPrefix[2] &&
                bytes[3] == UTF8Arrays.absPrefix[3]
        }
        if hasAbsPrefix(keyBytes) {
            return try Collector.collect(Evaluator.AttributeWithValue(key, value), self)
        }
        let needsTrim = (keyBytes.first?.isWhitespace ?? false) || (keyBytes.last?.isWhitespace ?? false)
        let keySlice = ByteSlice.fromArray(keyBytes)
        let trimmedKeySlice = needsTrim ? keySlice.trim() : keySlice
        let normalizedKey = Attributes.containsAsciiUppercase(trimmedKeySlice) ? trimmedKeySlice.lowercased() : trimmedKeySlice
        let isHotKey = Element.isHotAttributeKey(normalizedKey)
        if Element.dynamicAttributeValueIndexMaxKeys > 0,
           !isHotKey {
            ensureDynamicAttributeValueIndexKey(normalizedKey)
        }
        if isHotKey || (dynamicAttributeValueIndexKeySet?.contains(normalizedKey) ?? false) {
            if isAttributeValueQueryIndexDirty || normalizedAttributeValueIndex == nil {
                rebuildQueryIndexesForHotAttributes()
                isAttributeValueQueryIndexDirty = false
            }
            let normalizedValue = ByteSlice.fromArray(value.utf8Array).trim().lowercased()
            let results = normalizedAttributeValueIndex?[normalizedKey]?[normalizedValue]?.compactMap { $0.value } ?? []
            return Elements(results)
        }
        return try Collector.collect(Evaluator.AttributeWithValue(key, value), self)
    }

    @inline(__always)
    func getElementsByAttributeValueNormalized(
        _ keyBytes: [UInt8],
        _ valueBytes: [UInt8],
        _ key: String,
        _ value: String
    ) throws -> Elements {
        if keyBytes.starts(with: UTF8Arrays.absPrefix) {
            return try Collector.collect(Evaluator.AttributeWithValue(key, value), self)
        }
        let keySlice = ByteSlice.fromArray(keyBytes)
        let valueSlice = ByteSlice.fromArray(valueBytes)
        let isHotKey = Element.isHotAttributeKey(keySlice)
        if Element.dynamicAttributeValueIndexMaxKeys > 0,
           !isHotKey {
            ensureDynamicAttributeValueIndexKey(keySlice)
        }
        if isHotKey || (dynamicAttributeValueIndexKeySet?.contains(keySlice) ?? false) {
            if isAttributeValueQueryIndexDirty || normalizedAttributeValueIndex == nil {
                rebuildQueryIndexesForHotAttributes()
                isAttributeValueQueryIndexDirty = false
            }
            let results = normalizedAttributeValueIndex?[keySlice]?[valueSlice]?.compactMap { $0.value } ?? []
            return Elements(results)
        }
        return try Collector.collect(Evaluator.AttributeWithValue(key, value), self)
    }
    
    






    @inline(__always)
    public func getElementsByAttributeValueNot(_ key: String, _ value: String)throws->Elements {
        return try Collector.collect(Evaluator.AttributeWithValueNot(key, value), self)
    }
    
    






    @inline(__always)
    public func getElementsByAttributeValueStarting(_ key: String, _ valuePrefix: String)throws->Elements {
        return try Collector.collect(Evaluator.AttributeWithValueStarting(key, valuePrefix), self)
    }
    
    






    @inline(__always)
    public func getElementsByAttributeValueEnding(_ key: String, _ valueSuffix: String)throws->Elements {
        return try Collector.collect(Evaluator.AttributeWithValueEnding(key, valueSuffix), self)
    }
    
    






    @inline(__always)
    public func getElementsByAttributeValueContaining(_ key: String, _ match: String)throws->Elements {
        return try Collector.collect(Evaluator.AttributeWithValueContaining(key, match), self)
    }
    
    





    public func getElementsByAttributeValueMatching(_ key: String, _ pattern: Pattern)throws->Elements {
        return try Collector.collect(Evaluator.AttributeWithValueMatching(key, pattern), self)
        
    }
    
    





    public func getElementsByAttributeValueMatching(_ key: String, _ regex: String)throws->Elements {
        var pattern: Pattern
        do {
            pattern = Pattern.compile(regex)
            try pattern.validate()
        } catch {
            throw Exception.Error(type: ExceptionType.IllegalArgumentException, Message: "Pattern syntax error: \(regex)")
        }
        return try getElementsByAttributeValueMatching(key, pattern)
    }
    
    




    public func getElementsByIndexLessThan(_ index: Int)throws->Elements {
        return try Collector.collect(Evaluator.IndexLessThan(index), self)
    }
    
    




    public func getElementsByIndexGreaterThan(_ index: Int)throws->Elements {
        return try Collector.collect(Evaluator.IndexGreaterThan(index), self)
    }
    
    




    public func getElementsByIndexEquals(_ index: Int)throws->Elements {
        return try Collector.collect(Evaluator.IndexEquals(index), self)
    }
    
    






    public func getElementsContainingText(_ searchText: String)throws->Elements {
        return try Collector.collect(Evaluator.ContainsText(searchText), self)
    }
    
    






    public func getElementsContainingOwnText(_ searchText: String)throws->Elements {
        return try Collector.collect(Evaluator.ContainsOwnText(searchText), self)
    }
    
    





    public func getElementsMatchingText(_ pattern: Pattern)throws->Elements {
        return try Collector.collect(Evaluator.Matches(pattern), self)
    }
    
    





    public func getElementsMatchingText(_ regex: String)throws->Elements {
        let pattern: Pattern
        do {
            pattern = Pattern.compile(regex)
            try pattern.validate()
        } catch {
            throw Exception.Error(type: ExceptionType.IllegalArgumentException, Message: "Pattern syntax error: \(regex)")
        }
        return try getElementsMatchingText(pattern)
    }
    
    





    public func getElementsMatchingOwnText(_ pattern: Pattern)throws->Elements {
        return try Collector.collect(Evaluator.MatchesOwn(pattern), self)
    }
    
    





    public func getElementsMatchingOwnText(_ regex: String)throws->Elements {
        let pattern: Pattern
        do {
            pattern = Pattern.compile(regex)
            try pattern.validate()
        } catch {
            throw Exception.Error(type: ExceptionType.IllegalArgumentException, Message: "Pattern syntax error: \(regex)")
        }
        return try getElementsMatchingOwnText(pattern)
    }
    
    




    public func getAllElements()throws->Elements {
        return try Collector.collect(Evaluator.AllElements(), self)
    }
    
    







    class TextNodeVisitor: NodeVisitor {
        let accum: StringBuilder
        let trimAndNormaliseWhitespace: Bool
        init(_ accum: StringBuilder, trimAndNormaliseWhitespace: Bool) {
            self.accum = accum
            self.trimAndNormaliseWhitespace = trimAndNormaliseWhitespace
        }
        public func head(_ node: Node, _ depth: Int) {
            if let textNode = (node as? TextNode) {
                if trimAndNormaliseWhitespace {
                    Element.appendNormalisedText(accum, textNode)
                } else {
                    accum.append(textNode.getWholeTextUTF8())
                }
            } else if let element = (node as? Element) {
                if !accum.isEmpty &&
                    (element.isBlock() || element._tag.getNameUTF8() == UTF8Arrays.br) &&
                    !TextNode.lastCharIsWhitespace(accum) {
                    accum.append(UTF8Arrays.whitespace)
                }
            }
        }
        
        public func tail(_ node: Node, _ depth: Int) {
        }
    }

    @inline(__always)
    private func collectTextFast(_ accum: StringBuilder, trimAndNormaliseWhitespace: Bool) {
        var stack: ContiguousArray<Node> = []
        stack.reserveCapacity(childNodes.count + 1)
        stack.append(self)
        var lastWasWhite = false
        while let node = stack.popLast() {
            if let textNode = node as? TextNode {
                if trimAndNormaliseWhitespace {
                    Element.appendNormalisedTextTracking(accum, textNode, lastWasWhite: &lastWasWhite)
                } else {
                    let slice = textNode.wholeTextSlice()
                    accum.append(slice)
                    if let last = slice.last {
                        lastWasWhite = (last == TokeniserStateVars.spaceByte)
                    }
                }
                continue
            }
            if let element = node as? Element {
                if !accum.isEmpty &&
                    (element.isBlock() || Tag.isBr(element._tag)) &&
                    !lastWasWhite {
                    accum.append(UTF8Arrays.whitespace)
                    lastWasWhite = true
                }
            }
            let children = node.childNodes
            if !children.isEmpty {
                var i = children.count - 1
                while i >= 0 {
                    stack.append(children[i])
                    i -= 1
                }
            }
        }
    }

    @inline(__always)
    private func collectTextFastTrimmed(_ accum: StringBuilder) -> (Bool, Bool) {
        var stack: ContiguousArray<Node> = []
        stack.reserveCapacity(childNodes.count + 1)
        stack.append(self)
        var lastWasWhite = false
        var sawWhitespace = false
        while let node = stack.popLast() {
            if let textNode = node as? TextNode {
                Element.appendNormalisedTextTracking(
                    accum,
                    textNode,
                    lastWasWhite: &lastWasWhite,
                    sawWhitespace: &sawWhitespace
                )
                continue
            }
            if let element = node as? Element {
                if !accum.isEmpty &&
                    (element.isBlock() || Tag.isBr(element._tag)) &&
                    !lastWasWhite {
                    accum.append(UTF8Arrays.whitespace)
                    lastWasWhite = true
                    sawWhitespace = true
                }
            }
            let children = node.childNodes
            if !children.isEmpty {
                var i = children.count - 1
                while i >= 0 {
                    stack.append(children[i])
                    i -= 1
                }
            }
        }
        return (lastWasWhite, sawWhitespace)
    }

    @inline(__always)
    private func collectTextFastRaw(_ accum: StringBuilder) {
        var stack: ContiguousArray<Node> = []
        stack.reserveCapacity(childNodes.count + 1)
        stack.append(self)
        var lastWasWhite = false
        while let node = stack.popLast() {
            if let textNode = node as? TextNode {
                let slice = textNode.wholeTextSlice()
                accum.append(slice)
                if let last = slice.last {
                    lastWasWhite = (last == TokeniserStateVars.spaceByte)
                }
                continue
            }
            if let element = node as? Element {
                if !accum.isEmpty &&
                    (element.isBlock() || Tag.isBr(element._tag)) &&
                    !lastWasWhite {
                    accum.append(UTF8Arrays.whitespace)
                    lastWasWhite = true
                }
            }
            let children = node.childNodes
            if !children.isEmpty {
                var i = children.count - 1
                while i >= 0 {
                    stack.append(children[i])
                    i -= 1
                }
            }
        }
    }
    
    public func text(trimAndNormaliseWhitespace: Bool = true) throws -> String {
        if trimAndNormaliseWhitespace {
            if let slice = singleTextNoWhitespaceSlice() {
                return String(decoding: slice, as: UTF8.self)
            }
            if childNodes.count == 1, let textNode = childNodes.first as? TextNode {
                let accum = StringBuilder()
                Element.appendNormalisedText(accum, textNode)
                if let first = accum.buffer.first, first.isWhitespace {
                    let trimmed = accum.buffer.trim()
                    return String(decoding: trimmed, as: UTF8.self)
                }
                accum.trimTrailingWhitespace()
                let text = String(decoding: accum.buffer, as: UTF8.self)
                return text
            }
            let accum: StringBuilder = StringBuilder(max(64, childNodes.count * 8))
            let (lastWasWhite, sawWhitespace) = collectTextFastTrimmed(accum)
            if sawWhitespace, let first = accum.buffer.first, first.isWhitespace {
                let trimmed = accum.buffer.trim()
                return String(decoding: trimmed, as: UTF8.self)
            }
            if sawWhitespace, lastWasWhite {
                accum.trimTrailingWhitespace()
            }
            return String(decoding: accum.buffer, as: UTF8.self)
        }
        if childNodes.count == 1, let textNode = childNodes.first as? TextNode {
            return String(decoding: textNode.wholeTextSlice(), as: UTF8.self)
        }
        let accum: StringBuilder = StringBuilder(max(64, childNodes.count * 8))
        collectTextFastRaw(accum)
        return accum.toString()
    }
    
    public func textUTF8(trimAndNormaliseWhitespace: Bool = true) throws -> [UInt8] {
        if trimAndNormaliseWhitespace, let slice = singleTextNoWhitespaceSlice() {
            return Array(slice)
        }
        let accum: StringBuilder = StringBuilder(max(64, childNodes.count * 8))
        if trimAndNormaliseWhitespace {
            let (lastWasWhite, sawWhitespace) = collectTextFastTrimmed(accum)
            if sawWhitespace, let first = accum.buffer.first, first.isWhitespace {
                return Array(accum.buffer.trim())
            }
            if sawWhitespace, lastWasWhite {
                accum.trimTrailingWhitespace()
            }
            return Array(accum.buffer)
        }
        collectTextFastRaw(accum)
        return Array(accum.buffer)
    }
    
    public func textUTF8Slice(trimAndNormaliseWhitespace: Bool = true) throws -> ArraySlice<UInt8> {
        if trimAndNormaliseWhitespace, let slice = singleTextNoWhitespaceSlice() {
            return slice.toArraySlice()
        }
        let accum: StringBuilder = StringBuilder(max(64, childNodes.count * 8))
        if trimAndNormaliseWhitespace {
            let (lastWasWhite, sawWhitespace) = collectTextFastTrimmed(accum)
            if sawWhitespace, let first = accum.buffer.first, first.isWhitespace {
                return accum.buffer.trim()
            }
            if sawWhitespace, lastWasWhite {
                accum.trimTrailingWhitespace()
            }
            return accum.buffer
        }
        collectTextFastRaw(accum)
        return accum.buffer
    }

    @inline(__always)
    internal func textUTF8ByteSlice(trimAndNormaliseWhitespace: Bool = true) -> ByteSlice? {
        if trimAndNormaliseWhitespace, let slice = singleTextNoWhitespaceSlice() {
            return slice
        }
        return nil
    }

    @inline(__always)
    private func singleTextNoWhitespaceSlice() -> ByteSlice? {
        guard childNodes.count == 1, let textNode = childNodes.first as? TextNode else {
            return nil
        }
        let slice = textNode.wholeTextSlice()
        if slice.isEmpty {
            return slice
        }
        for b in slice {
            if StringUtil.isAsciiWhitespaceByte(b) ||
                b == StringUtil.utf8NBSPLead ||
                b == StringUtil.utf8NBSPTrail {
                return nil
            }
        }
        return slice
    }

    









    public func ownText() -> String {
        let sb: StringBuilder = StringBuilder()
        ownText(sb)
        return sb.toString().trim()
    }
    
    









    public func ownTextUTF8() -> [UInt8] {
        let sb: StringBuilder = StringBuilder()
        ownText(sb)
        if let first = sb.buffer.first, first.isWhitespace {
            return Array(sb.buffer.trim())
        }
        sb.trimTrailingWhitespace()
        return Array(sb.buffer)
    }
    
    private func ownText(_ accum: StringBuilder) {
        for child: Node in childNodes {
            if let textNode = (child as? TextNode) {
                Element.appendNormalisedText(accum, textNode)
            } else if let child =  (child as? Element) {
                Element.appendWhitespaceIfBr(child, accum)
            }
        }
    }
    
    private static func appendNormalisedText(_ accum: StringBuilder, _ textNode: TextNode) {
        let text = textNode.wholeTextSlice()
        if Element.preserveWhitespace(textNode.parentNode) {
            accum.append(text)
            return
        }
        StringUtil.appendNormalisedWhitespace(
            accum,
            string: text,
            stripLeading: accum.isEmpty || TextNode.lastCharIsWhitespace(accum)
        )
    }

    @inline(__always)
    private static func appendNormalisedTextTracking(_ accum: StringBuilder,
                                                     _ textNode: TextNode,
                                                     lastWasWhite: inout Bool) {
        let text = textNode.wholeTextSlice()
        if Element.preserveWhitespace(textNode.parentNode) {
            accum.append(text)
            if let last = text.last {
                lastWasWhite = (last == TokeniserStateVars.spaceByte)
            }
            return
        }
        StringUtil.appendNormalisedWhitespace(
            accum,
            string: text,
            stripLeading: accum.isEmpty || lastWasWhite,
            lastWasWhite: &lastWasWhite
        )
    }

    @inline(__always)
    private static func appendNormalisedTextTracking(_ accum: StringBuilder,
                                                     _ textNode: TextNode,
                                                     lastWasWhite: inout Bool,
                                                     sawWhitespace: inout Bool) {
        let text = textNode.wholeTextSlice()
        if Element.preserveWhitespace(textNode.parentNode) {
            accum.append(text)
            if let last = text.last {
                lastWasWhite = (last == TokeniserStateVars.spaceByte)
            }
            sawWhitespace = true
            return
        }
        StringUtil.appendNormalisedWhitespace(
            accum,
            string: text,
            stripLeading: accum.isEmpty || lastWasWhite,
            lastWasWhite: &lastWasWhite,
            sawWhitespace: &sawWhitespace
        )
    }

    @inline(__always)
    private static func lowerAscii(_ byte: UInt8) -> UInt8 {
        if byte >= 65 && byte <= 90 {
            return byte &+ 32
        }
        return byte
    }

    private struct AsciiKMPMatcher {
        let needle: [UInt8]
        let lps: [Int]
        var j: Int = 0

        init(_ needle: [UInt8]) {
            self.needle = needle
            var lps = [Int](repeating: 0, count: needle.count)
            var length = 0
            var i = 1
            while i < needle.count {
                if needle[i] == needle[length] {
                    length += 1
                    lps[i] = length
                    i += 1
                } else if length != 0 {
                    length = lps[length - 1]
                } else {
                    lps[i] = 0
                    i += 1
                }
            }
            self.lps = lps
        }

        @inline(__always)
        mutating func feed(_ byte: UInt8) -> Bool {
            let c = Element.lowerAscii(byte)
            while j > 0 && c != needle[j] {
                j = lps[j - 1]
            }
            if c == needle[j] {
                j += 1
                if j == needle.count {
                    return true
                }
            }
            return false
        }
    }

    @inline(__always)
    private static func emitNormalizedSlice(_ slice: ArraySlice<UInt8>,
                                            stripLeading: Bool,
                                            emittedAny: inout Bool,
                                            lastWasWhite: inout Bool,
                                            matcher: inout AsciiKMPMatcher) -> Bool {
        var reachedNonWhite = false
        var i = slice.startIndex
        let end = slice.endIndex
        while i < end {
            let firstByte = slice[i]
            if firstByte < TokeniserStateVars.asciiUpperLimitByte {
                if StringUtil.isAsciiWhitespaceByte(firstByte) {
                    if (stripLeading && !reachedNonWhite) || lastWasWhite {
                        i = slice.index(after: i)
                        continue
                    }
                    if matcher.feed(TokeniserStateVars.spaceByte) { return true }
                    lastWasWhite = true
                    emittedAny = true
                    i = slice.index(after: i)
                    continue
                }
                var j = i
                while j < end {
                    let b = slice[j]
                    if b >= TokeniserStateVars.asciiUpperLimitByte || StringUtil.isAsciiWhitespaceByte(b) {
                        break
                    }
                    if matcher.feed(b) { return true }
                    j = slice.index(after: j)
                }
                if i != j {
                    emittedAny = true
                    lastWasWhite = false
                    reachedNonWhite = true
                    i = j
                    continue
                }
                i = slice.index(after: i)
                continue
            }
            if firstByte == StringUtil.utf8NBSPLead {
                let next = slice.index(after: i)
                if next < end, slice[next] == StringUtil.utf8NBSPTrail {
                    if (stripLeading && !reachedNonWhite) || lastWasWhite {
                        i = slice.index(after: next)
                        continue
                    }
                    if matcher.feed(TokeniserStateVars.spaceByte) { return true }
                    lastWasWhite = true
                    emittedAny = true
                    reachedNonWhite = true
                    i = slice.index(after: next)
                    continue
                }
            }
            let scalarByteCount: Int
            if firstByte < StringUtil.utf8Lead3Min {
                scalarByteCount = 2
            } else if firstByte < StringUtil.utf8Lead4Min {
                scalarByteCount = 3
            } else {
                scalarByteCount = 4
            }
            var next = i
            for _ in 0..<scalarByteCount {
                if next == end { return false }
                let b = slice[next]
                if matcher.feed(b) { return true }
                next = slice.index(after: next)
            }
            emittedAny = true
            lastWasWhite = false
            reachedNonWhite = true
            i = next
        }
        return false
    }

    @inline(__always)
    private static func emitNormalizedSlice(_ slice: ByteSlice,
                                            stripLeading: Bool,
                                            emittedAny: inout Bool,
                                            lastWasWhite: inout Bool,
                                            matcher: inout AsciiKMPMatcher) -> Bool {
        var reachedNonWhite = false
        var i = 0
        let end = slice.count
        while i < end {
            let firstByte = slice[i]
            if firstByte < TokeniserStateVars.asciiUpperLimitByte {
                if StringUtil.isAsciiWhitespaceByte(firstByte) {
                    if (stripLeading && !reachedNonWhite) || lastWasWhite {
                        i &+= 1
                        continue
                    }
                    if matcher.feed(TokeniserStateVars.spaceByte) { return true }
                    lastWasWhite = true
                    emittedAny = true
                    i &+= 1
                    continue
                }
                var j = i
                while j < end {
                    let b = slice[j]
                    if b >= TokeniserStateVars.asciiUpperLimitByte || StringUtil.isAsciiWhitespaceByte(b) {
                        break
                    }
                    if matcher.feed(b) { return true }
                    j &+= 1
                }
                if i != j {
                    emittedAny = true
                    lastWasWhite = false
                    reachedNonWhite = true
                    i = j
                    continue
                }
                i &+= 1
                continue
            }
            if firstByte == StringUtil.utf8NBSPLead {
                let next = i &+ 1
                if next < end, slice[next] == StringUtil.utf8NBSPTrail {
                    if (stripLeading && !reachedNonWhite) || lastWasWhite {
                        i = next &+ 1
                        continue
                    }
                    if matcher.feed(TokeniserStateVars.spaceByte) { return true }
                    lastWasWhite = true
                    emittedAny = true
                    reachedNonWhite = true
                    i = next &+ 1
                    continue
                }
            }
            let scalarByteCount: Int
            if firstByte < StringUtil.utf8Lead3Min {
                scalarByteCount = 2
            } else if firstByte < StringUtil.utf8Lead4Min {
                scalarByteCount = 3
            } else {
                scalarByteCount = 4
            }
            var next = i
            for _ in 0..<scalarByteCount {
                if next == end { return false }
                let b = slice[next]
                if matcher.feed(b) { return true }
                next &+= 1
            }
            emittedAny = true
            lastWasWhite = false
            reachedNonWhite = true
            i = next
        }
        return false
    }

    @inline(__always)
    internal func containsNormalizedTextASCII(_ needleLower: [UInt8]) -> Bool {
        if needleLower.isEmpty {
            return true
        }
        var matcher = AsciiKMPMatcher(needleLower)
        var stack: ContiguousArray<Node> = []
        stack.reserveCapacity(childNodes.count + 1)
        stack.append(self)
        var lastWasWhite = false
        var emittedAny = false
        while let node = stack.popLast() {
            if let textNode = node as? TextNode {
                let slice = textNode.wholeTextSlice()
                let stripLeading = !emittedAny || lastWasWhite
                if Element.emitNormalizedSlice(slice,
                                               stripLeading: stripLeading,
                                               emittedAny: &emittedAny,
                                               lastWasWhite: &lastWasWhite,
                                               matcher: &matcher) {
                    return true
                }
                continue
            }
            if let element = node as? Element {
                if emittedAny,
                   (element.isBlock() || Tag.isBr(element._tag)),
                   !lastWasWhite {
                    if matcher.feed(TokeniserStateVars.spaceByte) { return true }
                    emittedAny = true
                    lastWasWhite = true
                }
            }
            let children = node.childNodes
            if !children.isEmpty {
                var i = children.count - 1
                while i >= 0 {
                    stack.append(children[i])
                    i -= 1
                }
            }
        }
        return false
    }

    @inline(__always)
    internal func containsOwnTextASCII(_ needleLower: [UInt8]) -> Bool {
        if needleLower.isEmpty {
            return true
        }
        var matcher = AsciiKMPMatcher(needleLower)
        var lastWasWhite = false
        var emittedAny = false
        let children = childNodes
        for child in children {
            if let textNode = child as? TextNode {
                let slice = textNode.wholeTextSlice()
                let stripLeading = !emittedAny || lastWasWhite
                if Element.emitNormalizedSlice(slice,
                                               stripLeading: stripLeading,
                                               emittedAny: &emittedAny,
                                               lastWasWhite: &lastWasWhite,
                                               matcher: &matcher) {
                    return true
                }
            } else if let element = child as? Element {
                if emittedAny, Tag.isBr(element._tag), !lastWasWhite {
                    if matcher.feed(TokeniserStateVars.spaceByte) { return true }
                    emittedAny = true
                    lastWasWhite = true
                }
            }
        }
        return false
    }
    
    private static func appendWhitespaceIfBr(_ element: Element, _ accum: StringBuilder) {
        if (Tag.isBr(element._tag) && !TextNode.lastCharIsWhitespace(accum)) {
            accum.append(UTF8Arrays.whitespace)
        }
    }
    
    static func preserveWhitespace(_ node: Node?) -> Bool {
        
        if let element = (node as? Element) {
            return element._tag.preserveWhitespace() || element.parent() != nil && element.parent()!._tag.preserveWhitespace()
        }
        return false
    }
    
    




    @discardableResult
    @inline(__always)
    public func text(_ text: String) throws -> Element {
        empty()
        let textNode: TextNode = TextNode(text.utf8Array, baseUri)
        try appendChild(textNode)
        return self
    }
    
    



    public func hasText() -> Bool {
        for child: Node in childNodes {
            if let textNode = (child as? TextNode) {
                if (!textNode.isBlank()) {
                    return true
                }
            } else if let el = (child as? Element) {
                if (el.hasText()) {
                    return true
                }
            }
        }
        return false
    }
    
    




    public func data() -> String {
        let sb: StringBuilder = StringBuilder()
        
        for childNode: Node in childNodes {
            if let data = (childNode as? DataNode) {
                sb.append(data.getWholeDataUTF8())
            } else if let element = (childNode as? Element) {
                let elementData: String = element.data()
                sb.append(elementData)
            }
        }
        return sb.toString()
    }
    
    




    public func className() throws -> String {
        return try String(decoding: attr(Element.classString).trim(), as: UTF8.self)
    }
    
    




    public func classNameUTF8() throws -> [UInt8] {
        return try attr(Element.classString).trim()
    }
    
    





    @inlinable
    public func unorderedClassNamesUTF8() throws -> [ArraySlice<UInt8>] {
        let input = try classNameUTF8()
        var result = [ArraySlice<UInt8>]()
        result.reserveCapacity(Int(ceil(CGFloat(input.underestimatedCount) / 10)))
        var i = 0
        let len = input.count
        
        while i < len {
            
            while i < len && input[i].isWhitespace {
                i += 1
            }
            let start = i
            
            
            while i < len && !input[i].isWhitespace {
                i += 1
            }
            
            if start < i {
                result.append(input[start..<i])
            }
        }
        
        return result
    }
    
    





    @inlinable
    public func classNamesUTF8() throws -> OrderedSet<[UInt8]> {
        let input = try classNameUTF8()
        let set = OrderedSet<[UInt8]>()
        var i = 0
        let len = input.count
        
        while i < len {
            
            while i < len && input[i].isWhitespace {
                i += 1
            }
            let start = i
            
            
            while i < len && !input[i].isWhitespace {
                i += 1
            }
            
            if start < i {
                set.append(Array(input[start..<i]))
            }
        }
        
        return set
    }
    
    





    public func classNames() throws -> OrderedSet<String> {
        let utf8ClassName = try classNameUTF8()
        let classNames = OrderedSet<String>()
        var currentStartIndex: Int? = nil
        
        for (i, byte) in utf8ClassName.enumerated() {
            if byte.isWhitespace {
                if let start = currentStartIndex {
                    let classBytes = utf8ClassName[start..<i]
                    if !classBytes.isEmpty {
                        classNames.append(String(decoding: classBytes, as: UTF8.self))
                    }
                    currentStartIndex = nil
                }
            } else {
                if currentStartIndex == nil {
                    currentStartIndex = i
                }
            }
        }
        
        if let start = currentStartIndex {
            let classBytes = utf8ClassName[start..<utf8ClassName.count]
            if !classBytes.isEmpty {
                classNames.append(String(decoding: classBytes, as: UTF8.self))
            }
        }
        
        return classNames
    }
    
    




    @discardableResult
    public func classNames(_ classNames: OrderedSet<String>) throws -> Element {
        _ = ensureAttributes()
        try attributes?.put(Element.classString, StringUtil.join(classNames, sep: " ").utf8Array)
        return self
    }
    
    




    
    @inline(__always)
    public func hasClass(_ className: String) -> Bool {
        hasClass(className.utf8Array)
    }
    
    




    
    public func hasClass(_ className: [UInt8]) -> Bool {
        DebugTrace.log("Element.hasClass(bytes): \(String(decoding: className, as: UTF8.self))")
        guard let classAttr = attributes?.get(key: Element.classString) else {
            DebugTrace.log("Element.hasClass: no class attr")
            return false
        }
        let len = classAttr.count
        let wantLen = className.count
        if len == 0 || len < wantLen || wantLen == 0 {
            DebugTrace.log("Element.hasClass: len mismatch")
            return false
        }
        if len == wantLen {
            return className.equalsIgnoreCase(string: classAttr)
        }

        @inline(__always)
        func equalsIgnoreCaseSlice(_ bytes: [UInt8], _ start: Int, _ length: Int, _ other: [UInt8]) -> Bool {
            if length != other.count { return false }
            var i = 0
            while i < length {
                let b = bytes[start + i]
                let o = other[i]
                let lowerB = (b >= 65 && b <= 90) ? (b &+ 32) : b
                let lowerO = (o >= 65 && o <= 90) ? (o &+ 32) : o
                if lowerB != lowerO {
                    return false
                }
                i &+= 1
            }
            return true
        }

        var i = 0
        var tokenStart = 0
        var inToken = false
        while i < len {
            let b = classAttr[i]
            if b.isWhitespace {
                if inToken {
                    let tokenLen = i - tokenStart
                    if tokenLen == wantLen && equalsIgnoreCaseSlice(classAttr, tokenStart, tokenLen, className) {
                        return true
                    }
                    inToken = false
                }
            } else if !inToken {
                inToken = true
                tokenStart = i
            }
            i &+= 1
        }
        if inToken {
            let tokenLen = len - tokenStart
            if tokenLen == wantLen && equalsIgnoreCaseSlice(classAttr, tokenStart, tokenLen, className) {
                return true
            }
        }
        return false
    }
    
    




    @discardableResult
    @inline(__always)
    public func addClass(_ className: String) throws -> Element {
        let classes: OrderedSet<String> = try classNames()
        classes.append(className)
        try classNames(classes)
        return self
    }
    
    




    @discardableResult
    @inline(__always)
    public func removeClass(_ className: String) throws -> Element {
        let classes: OrderedSet<String> = try classNames()
        classes.remove(className)
        try classNames(classes)
        return self
    }
    
    




    @discardableResult
    @inline(__always)
    public func toggleClass(_ className: String) throws -> Element {
        let classes: OrderedSet<String> = try classNames()
        if (classes.contains(className)) {classes.remove(className)
        } else {
            classes.append(className)
        }
        try classNames(classes)
        
        return self
    }
    
    



    @inline(__always)
    public func val() throws -> String {
        if (tagName() == "textarea") {
            return try text()
        } else {
            return try attr("value")
        }
    }
    
    




    @discardableResult
    @inline(__always)
    public func val(_ value: String) throws -> Element {
        if (tagName() == "textarea") {
            try text(value)
        } else {
            try attr("value", value)
        }
        return self
    }
    
    @inline(__always)
    override func outerHtmlHead(_ accum: StringBuilder, _ depth: Int, _ out: OutputSettings) throws {
        if (out.prettyPrint() && (_tag.formatAsBlock() || (parent() != nil && parent()!.tag().formatAsBlock()) || out.outline())) {
            if !accum.isEmpty {
                indent(accum, depth, out)
            }
        }
        accum
            .append(UTF8Arrays.tagStart)
            .append(tagNameUTF8())
        try attributes?.html(accum: accum, out: out)
        
        
        if (childNodes.isEmpty && _tag.isSelfClosing()) {
            if (out.syntax() == OutputSettings.Syntax.html && _tag.isEmpty()) {
                accum.append(UTF8Arrays.selfClosingTagEnd) 
            } else {
                accum.append(UTF8Arrays.selfClosingTagEnd) 
            }
        } else {
            accum.append(UTF8Arrays.tagEnd)
        }
    }
    
    @inline(__always)
    override func outerHtmlTail(_ accum: StringBuilder, _ depth: Int, _ out: OutputSettings) {
        if (!(childNodes.isEmpty && _tag.isSelfClosing())) {
            if (out.prettyPrint() && (!childNodes.isEmpty && (
                _tag.formatAsBlock() || (out.outline() && (childNodes.count > 1 || (childNodes.count == 1 && !(((childNodes[0] as? TextNode) != nil)))))
            ))) {
                indent(accum, depth, out)
            }
            accum.append(UTF8Arrays.endTagStart).append(tagNameUTF8()).append(UTF8Arrays.tagEnd)
        }
    }
    
    






    @inline(__always)
    public func html() throws -> String {
        let accum = StringBuilder.acquire(estimatedOuterHtmlCapacity())
        defer { StringBuilder.release(accum) }
        try html2(accum)
        let out = getOutputSettings()
        if out.prettyPrint() {
            return String(decoding: accum.buffer.trim(), as: UTF8.self)
        }
        return String(decoding: accum.buffer, as: UTF8.self)
    }
    
    






    @inline(__always)
    public func htmlUTF8() throws -> [UInt8] {
        let accum = StringBuilder.acquire(estimatedOuterHtmlCapacity())
        defer { StringBuilder.release(accum) }
        try html2(accum)
        return Array(getOutputSettings().prettyPrint() ? accum.buffer.trim() : accum.buffer)
    }
    
    @inline(__always)
    private func html2(_ accum: StringBuilder) throws {
        for node in childNodes {
            try node.outerHtml(accum)
        }
    }
    
    @inline(__always)
    open override func html(_ appendable: StringBuilder) throws -> StringBuilder {
        for node in childNodes {
            try node.outerHtml(appendable)
        }
        return appendable
    }
    
    





    @discardableResult
    @inline(__always)
    public func html(_ html: String) throws -> Element {
        empty()
        try append(html)
        return self
    }
    
    @inline(__always)
    public override func copy(with zone: NSZone? = nil) -> Any {
        let clone = Element(_tag, baseUri!, skipChildReserve: true)
        if let treeBuilder {
            clone.treeBuilder = treeBuilder
        }
        return copy(clone: clone)
    }
    
    @inline(__always)
    public override func copy(parent: Node?) -> Node {
        let clone = Element(_tag, baseUri!, skipChildReserve: true)
        if let treeBuilder {
            clone.treeBuilder = treeBuilder
        }
        return copy(clone: clone, parent: parent)
    }

    @inline(__always)
    override func copyForDeepClone(parent: Node?) -> Node {
        let clone = Element(_tag, baseUri!, skipChildReserve: true)
        if let treeBuilder {
            clone.treeBuilder = treeBuilder
        }
        return copy(
            clone: clone,
            parent: parent,
            copyChildren: false,
            rebuildIndexes: false,
            suppressQueryIndexDirty: true
        )
    }
    
    @inline(__always)
    public override func copy(clone: Node, parent: Node?) -> Node {
        return super.copy(clone: clone, parent: parent)
    }
    
    public static func ==(lhs: Element, rhs: Element) -> Bool {
        guard lhs as Node == rhs as Node else {
            return false
        }
        
        return lhs._tag == rhs._tag
    }
    
    override public func hash(into hasher: inout Hasher) {
        super.hash(into: &hasher)
        hasher.combine(_tag)
    }
}

internal extension Element {
    final class IndexBuilderVisitor: NodeVisitor {
        private let handler: (Element) -> Void
        
        init(_ handler: @escaping (Element) -> Void) {
            self.handler = handler
        }
        
        func head(_ node: Node, _ depth: Int) {
            if let element = node as? Element {
                handler(element)
            }
        }
        
        func tail(_ node: Node, _ depth: Int) {
            
        }
    }
    
    @usableFromInline
    @inline(__always)
    func markQueryIndexesDirty() {
        guard !(treeBuilder?.isBulkBuilding ?? false) else { return }
        var current: Node? = self
        while let node = current {
            if let el = node as? Element {
                el.isTagQueryIndexDirty = true
                el.isClassQueryIndexDirty = true
                el.isIdQueryIndexDirty = true
                el.isAttributeQueryIndexDirty = true
                el.isAttributeValueQueryIndexDirty = true
                el.invalidateSelectorResultCache()
            }
            current = node.parentNode
        }
    }
    
    @usableFromInline
    @inline(__always)
    func markTagQueryIndexDirty() {
        guard !(treeBuilder?.isBulkBuilding ?? false) else { return }
        var current: Node? = self
        while let node = current {
            if let el = node as? Element {
                el.isTagQueryIndexDirty = true
                el.invalidateSelectorResultCache()
            }
            current = node.parentNode
        }
    }
    
    @usableFromInline
    @inline(__always)
    func markClassQueryIndexDirty() {
        guard !(treeBuilder?.isBulkBuilding ?? false) else { return }
        var current: Node? = self
        while let node = current {
            if let el = node as? Element {
                el.isClassQueryIndexDirty = true
                el.invalidateSelectorResultCache()
            }
            current = node.parentNode
        }
    }
    
    @usableFromInline
    @inline(__always)
    func markIdQueryIndexDirty() {
        guard !(treeBuilder?.isBulkBuilding ?? false) else { return }
        var current: Node? = self
        while let node = current {
            if let el = node as? Element {
                el.isIdQueryIndexDirty = true
                el.invalidateSelectorResultCache()
            }
            current = node.parentNode
        }
    }
    
    @usableFromInline
    @inline(__always)
    func markAttributeQueryIndexDirty() {
        guard !(treeBuilder?.isBulkBuilding ?? false) else { return }
        var current: Node? = self
        while let node = current {
            if let el = node as? Element {
                el.isAttributeQueryIndexDirty = true
                el.invalidateSelectorResultCache()
            }
            current = node.parentNode
        }
    }
    
    @usableFromInline
    @inline(__always)
    func markAttributeValueQueryIndexDirty() {
        guard !(treeBuilder?.isBulkBuilding ?? false) else { return }
        var current: Node? = self
        while let node = current {
            if let el = node as? Element {
                el.isAttributeValueQueryIndexDirty = true
                el.invalidateSelectorResultCache()
            }
            current = node.parentNode
        }
    }
    
    @usableFromInline
    @inline(__always)
    func markAttributeValueQueryIndexDirty(for key: [UInt8]) {
        let normalizedKey = key.lowercased()
        if Element.isHotAttributeKey(normalizedKey) {
            markAttributeValueQueryIndexDirty()
        }
    }

    @usableFromInline
    @inline(__always)
    func cachedSelectorResult(_ query: String) -> Elements? {
        guard let cache = selectorResultCache else { return nil }
        let root: Node
        if let cachedRoot = selectorResultCacheRoot, cachedRoot.parentNode == nil {
            root = cachedRoot
        } else {
            root = textMutationRoot()
            selectorResultCacheRoot = root
        }
        let currentTextVersion = root.textMutationVersion
        if currentTextVersion != selectorResultTextVersion {
            invalidateSelectorResultCache()
            selectorResultTextVersion = currentTextVersion
            return nil
        }
        if let result = cache.get(query) {
            recordSelectorQuery(query, hit: true)
            return result
        }
        recordSelectorQuery(query, hit: false)
        return nil
    }

    @usableFromInline
    @inline(__always)
    func storeSelectorResult(_ query: String, _ result: Elements) {
        let hadCache = selectorResultCache != nil
        if selectorResultCache == nil {
            selectorResultCache = SelectorResultCache(capacity: Element.selectorResultCacheCapacity)
            selectorQueryStats = SelectorQueryStats(
                windowSize: Element.selectorResultCacheCapacity * Element.selectorResultCacheScanWindowMultiplier
            )
        }
        if !hadCache {
            recordSelectorQuery(query, hit: false)
        }
        if selectorResultCacheRoot == nil || selectorResultCacheRoot?.parentNode != nil {
            selectorResultCacheRoot = textMutationRoot()
        }
        if let root = selectorResultCacheRoot {
            selectorResultTextVersion = root.textMutationVersion
        } else {
            selectorResultTextVersion = textMutationVersionToken()
        }
        if selectorCacheBypassRemaining > 0 {
            selectorCacheBypassRemaining &-= 1
            return
        }
        selectorResultCache?.put(query, result)
    }

    @usableFromInline
    @inline(__always)
    func invalidateSelectorResultCache() {
        if selectorResultCache != nil {
            selectorResultCache?.clear()
            selectorResultCache = nil
            selectorResultCacheRoot = nil
            selectorCacheBypassRemaining = 0
            selectorQueryStats = nil
        }
    }

    @inline(__always)
    private func recordSelectorQuery(_ query: String, hit: Bool) {
        guard let stats = selectorQueryStats else { return }
        stats.record(query, hit: hit)
        guard selectorCacheBypassRemaining == 0 else { return }
        let total = stats.totalCount()
        if total < stats.windowSize { return }
        let uniqueCount = stats.uniqueCount()
        let uniqueThreshold = (Element.selectorResultCacheCapacity
                               * Element.selectorResultCacheScanUniqueThresholdNumerator)
                               / Element.selectorResultCacheScanUniqueThresholdDenominator
        if uniqueCount >= uniqueThreshold {
            let hits = stats.hitsInWindow()
            if hits * 1000 < total * Element.selectorResultCacheScanHitRatePermille {
                selectorCacheBypassRemaining = stats.windowSize
                stats.reset()
            }
        }
    }
    
    @usableFromInline
    @inline(__always)
    static func isHotAttributeKey(_ normalizedKey: ByteSlice) -> Bool {
        return hotAttributeIndexKeys.contains(normalizedKey)
    }

    @usableFromInline
    @inline(__always)
    static func isHotAttributeKey(_ normalizedKey: [UInt8]) -> Bool {
        return isHotAttributeKey(ByteSlice.fromArray(normalizedKey))
    }

    @inline(__always)
    private func traverseElementsDepthFirst(_ visitor: (Element) -> Void) {
        var stack: [Element] = []
        stack.reserveCapacity(childNodes.count + 1)
        stack.append(self)
        while let element = stack.popLast() {
            visitor(element)
            let children = element.childNodes
            if !children.isEmpty {
                for child in children.reversed() {
                    if let childElement = child as? Element {
                        stack.append(childElement)
                    }
                }
            }
        }
    }

    @usableFromInline
    @inline(__always)
    func materializeAttributesRecursively() {
        traverseElementsDepthFirst { element in
            element.attributes?.ensureMaterialized()
        }
    }

    @inline(__always)
    private static func forEachClassName(in bytes: [UInt8], _ visitor: (ArraySlice<UInt8>) -> Void) {
        var i = 0
        let len = bytes.count
        while i < len {
            while i < len && bytes[i].isWhitespace {
                i &+= 1
            }
            let start = i
            while i < len && !bytes[i].isWhitespace {
                i &+= 1
            }
            if start < i {
                visitor(bytes[start..<i])
            }
        }
    }

    @inline(__always)
    private static func forEachClassNameWithUppercase(in bytes: [UInt8], _ visitor: (ArraySlice<UInt8>, Bool) -> Void) {
        var i = 0
        let len = bytes.count
        while i < len {
            while i < len && bytes[i].isWhitespace {
                i &+= 1
            }
            let start = i
            var hasUppercase = false
            while i < len && !bytes[i].isWhitespace {
                let b = bytes[i]
                if !hasUppercase && b >= 65 && b <= 90 {
                    hasUppercase = true
                }
                i &+= 1
            }
            if start < i {
                visitor(bytes[start..<i], hasUppercase)
            }
        }
    }

    @inline(__always)
    private func ensureDynamicAttributeValueIndexKey(_ key: ByteSlice) {
        guard Element.dynamicAttributeValueIndexMaxKeys > 0,
              !Element.isHotAttributeKey(key) else {
            return
        }
        if dynamicAttributeValueIndexKeySet?.contains(key) == true {
            return
        }
        if dynamicAttributeValueIndexKeySet == nil {
            dynamicAttributeValueIndexKeySet = Set<ByteSlice>()
            dynamicAttributeValueIndexKeyOrder = []
        }
        dynamicAttributeValueIndexKeySet?.insert(key)
        dynamicAttributeValueIndexKeyOrder?.append(key)
        if let maxKeys = dynamicAttributeValueIndexKeyOrder?.count,
           maxKeys > Element.dynamicAttributeValueIndexMaxKeys {
            let overflow = maxKeys - Element.dynamicAttributeValueIndexMaxKeys
            if overflow > 0 {
                for _ in 0..<overflow {
                    if let removed = dynamicAttributeValueIndexKeyOrder?.removeFirst() {
                        dynamicAttributeValueIndexKeySet?.remove(removed)
                        normalizedAttributeValueIndex?.removeValue(forKey: removed)
                    }
                }
            }
        }
        isAttributeValueQueryIndexDirty = true
    }

    @inline(__always)
    private func rebuildQueryIndexesCombined(
        needsTags: Bool,
        needsClasses: Bool,
        needsIds: Bool,
        needsAttributes: Bool,
        needsHotAttributes: Bool
    ) {
        DebugTrace.log("Element.rebuildQueryIndexesCombined: tags=\(needsTags) classes=\(needsClasses) ids=\(needsIds) attrs=\(needsAttributes) hot=\(needsHotAttributes)")
        var tagIndex: [[UInt8]: [Weak<Element>]] = [:]
        var classIndex: [[UInt8]: [Weak<Element>]] = [:]
        var idIndex: [[UInt8]: [Weak<Element>]] = [:]
        var attributeIndex: [ByteSlice: [Weak<Element>]] = [:]
        var hotAttributeIndex: [ByteSlice: [ByteSlice: [Weak<Element>]]] = [:]
        let dynamicKeys = dynamicAttributeValueIndexKeySet

        let childNodeCount = childNodeSize()
        if needsTags {
            tagIndex.reserveCapacity(childNodeCount * 4)
        }
        if needsClasses {
            classIndex.reserveCapacity(childNodeCount * 4)
        }
        if needsIds {
            idIndex.reserveCapacity(childNodeCount)
        }
        if needsAttributes {
            attributeIndex.reserveCapacity(childNodeCount * 4)
        }
        if needsHotAttributes {
            hotAttributeIndex.reserveCapacity(Element.hotAttributeIndexKeys.count + (dynamicKeys?.count ?? 0))
        }

        traverseElementsDepthFirst { element in
            DebugTrace.log("rebuildQueryIndexesCombined: visiting \(element.tagName())")
            if needsTags {
                let key = element.tagNameNormalUTF8()
                tagIndex[key, default: []].append(Weak(element))
            }
            if needsClasses {
                DebugTrace.log("rebuildQueryIndexesCombined: classes for \(element.tagName())")
                if let attrs = element.attributes,
                   let classValue = try? attrs.getIgnoreCase(key: Element.classString),
                   !classValue.isEmpty {
                    let trimmed = classValue.trim()
                    if !trimmed.isEmpty {
                        Element.forEachClassNameWithUppercase(in: trimmed) { className, hasUppercase in
                            let key = hasUppercase ? Array(className.lowercased()) : Array(className)
                            classIndex[key, default: []].append(Weak(element))
                        }
                    }
                }
            }
            if needsIds {
                DebugTrace.log("rebuildQueryIndexesCombined: ids for \(element.tagName())")
                if let attrs = element.attributes,
                   let idValue = try? attrs.getIgnoreCase(key: Element.idString),
                   !idValue.isEmpty {
                    idIndex[idValue, default: []].append(Weak(element))
                }
            }
            if needsAttributes || needsHotAttributes {
                DebugTrace.log("rebuildQueryIndexesCombined: attrs for \(element.tagName())")
                if let attrs = element.attributes {
                    attrs.ensureMaterialized()
                    let lowerKeys = attrs.hasUppercaseKeys
                    for attr in attrs.attributes {
                        DebugTrace.log("rebuildQueryIndexesCombined: attr key \(String(decoding: attr.getKeyUTF8(), as: UTF8.self))")
                        let keySlice = attr.keySlice
                        let key = lowerKeys ? attr.lowerKeySlice() : keySlice
                        if needsAttributes {
                            attributeIndex[key, default: []].append(Weak(element))
                        }
                        if needsHotAttributes,
                           (Element.isHotAttributeKey(key) || (dynamicKeys?.contains(key) ?? false)) {
                            let value = attr.lowerTrimmedValueSlice()
                            var valueIndex = hotAttributeIndex[key] ?? [:]
                            valueIndex[value, default: []].append(Weak(element))
                            hotAttributeIndex[key] = valueIndex
                        }
                    }
                }
            }
        }

        if needsTags {
            normalizedTagNameIndex = tagIndex
            isTagQueryIndexDirty = false
        }
        if needsClasses {
            normalizedClassNameIndex = classIndex
            isClassQueryIndexDirty = false
        }
        if needsIds {
            normalizedIdIndex = idIndex
            isIdQueryIndexDirty = false
        }
        if needsAttributes {
            normalizedAttributeNameIndex = attributeIndex
            isAttributeQueryIndexDirty = false
        }
        if needsHotAttributes {
            normalizedAttributeValueIndex = hotAttributeIndex
            isAttributeValueQueryIndexDirty = false
        }
    }
    
    @usableFromInline
    @inline(__always)
    func rebuildQueryIndexesForAllTags() {
        let needsClasses = isClassQueryIndexDirty || normalizedClassNameIndex == nil
        let needsIds = isIdQueryIndexDirty || normalizedIdIndex == nil
        let needsAttributes = isAttributeQueryIndexDirty || normalizedAttributeNameIndex == nil
        let needsHotAttributes = isAttributeValueQueryIndexDirty || normalizedAttributeValueIndex == nil
        let combinedCount = 1 +
            (needsClasses ? 1 : 0) +
            (needsIds ? 1 : 0) +
            (needsAttributes ? 1 : 0) +
            (needsHotAttributes ? 1 : 0)
        if combinedCount > 1 {
            rebuildQueryIndexesCombined(
                needsTags: true,
                needsClasses: needsClasses,
                needsIds: needsIds,
                needsAttributes: needsAttributes,
                needsHotAttributes: needsHotAttributes
            )
            return
        }
        
        var newIndex: [[UInt8]: [Weak<Element>]] = [:]
        
        let childNodeCount = childNodeSize()
        newIndex.reserveCapacity(childNodeCount * 4)
        
        traverseElementsDepthFirst { element in
            let key = element.tagNameNormalUTF8()
            newIndex[key, default: []].append(Weak(element))
        }
        
        normalizedTagNameIndex = newIndex
        isTagQueryIndexDirty = false
    }

    @usableFromInline
    @inline(__always)
    func tagQueryIndexForKey(_ key: [UInt8]) -> [Weak<Element>] {
        if isTagQueryIndexDirty {
            normalizedTagNameIndex = nil
            isTagQueryIndexDirty = false
        }
        if normalizedTagNameIndex == nil {
            normalizedTagNameIndex = [:]
        }
        if let existing = normalizedTagNameIndex?[key] {
            return existing
        }
        var matches: [Weak<Element>] = []
        let childNodeCount = childNodeSize()
        matches.reserveCapacity(max(4, childNodeCount / 8))
        traverseElementsDepthFirst { element in
            if element.tagNameNormalUTF8() == key {
                matches.append(Weak(element))
            }
        }
        normalizedTagNameIndex?[key] = matches
        return matches
    }
    
    @usableFromInline
    @inline(__always)
    func rebuildQueryIndexesForAllClasses() {
        let needsIds = isIdQueryIndexDirty || normalizedIdIndex == nil
        let needsAttributes = isAttributeQueryIndexDirty || normalizedAttributeNameIndex == nil
        let needsHotAttributes = isAttributeValueQueryIndexDirty || normalizedAttributeValueIndex == nil
        let combinedCount = 1 +
            (needsIds ? 1 : 0) +
            (needsAttributes ? 1 : 0) +
            (needsHotAttributes ? 1 : 0)
        if combinedCount > 1 {
            DebugTrace.log("Element.rebuildQueryIndexesForAllClasses: combined rebuild")
            rebuildQueryIndexesCombined(
                needsTags: false,
                needsClasses: true,
                needsIds: needsIds,
                needsAttributes: needsAttributes,
                needsHotAttributes: needsHotAttributes
            )
            return
        }
        DebugTrace.log("Element.rebuildQueryIndexesForAllClasses: solo rebuild")
        
        var newIndex: [[UInt8]: [Weak<Element>]] = [:]
        let childNodeCount = childNodeSize()
        newIndex.reserveCapacity(childNodeCount * 4)

        traverseElementsDepthFirst { element in
            if let attrs = element.attributes,
               let classValue = try? attrs.getIgnoreCase(key: Element.classString),
               !classValue.isEmpty {
                let trimmed = classValue.trim()
                if !trimmed.isEmpty {
                    Element.forEachClassNameWithUppercase(in: trimmed) { className, hasUppercase in
                        let key = hasUppercase ? Array(className.lowercased()) : Array(className)
                        newIndex[key, default: []].append(Weak(element))
                    }
                }
            }
        }
        normalizedClassNameIndex = newIndex
        isClassQueryIndexDirty = false
    }
    
    @usableFromInline
    @inline(__always)
    func rebuildQueryIndexesForAllIds() {
        let needsClasses = isClassQueryIndexDirty || normalizedClassNameIndex == nil
        let needsAttributes = isAttributeQueryIndexDirty || normalizedAttributeNameIndex == nil
        let needsHotAttributes = isAttributeValueQueryIndexDirty || normalizedAttributeValueIndex == nil
        let combinedCount = 1 +
            (needsClasses ? 1 : 0) +
            (needsAttributes ? 1 : 0) +
            (needsHotAttributes ? 1 : 0)
        if combinedCount > 1 {
            rebuildQueryIndexesCombined(
                needsTags: false,
                needsClasses: needsClasses,
                needsIds: true,
                needsAttributes: needsAttributes,
                needsHotAttributes: needsHotAttributes
            )
            return
        }
        
        var newIndex: [[UInt8]: [Weak<Element>]] = [:]
        
        let childNodeCount = childNodeSize()
        newIndex.reserveCapacity(childNodeCount)
        
        traverseElementsDepthFirst { element in
            if let attrs = element.attributes {
                if let idValue = try? attrs.getIgnoreCase(key: Element.idString), !idValue.isEmpty {
                    newIndex[idValue, default: []].append(Weak(element))
                }
            }
        }
        
        normalizedIdIndex = newIndex
        isIdQueryIndexDirty = false
    }
    
    @usableFromInline
    @inline(__always)
    func rebuildQueryIndexesForAllAttributes() {
        let needsClasses = isClassQueryIndexDirty || normalizedClassNameIndex == nil
        let needsIds = isIdQueryIndexDirty || normalizedIdIndex == nil
        let needsHotAttributes = isAttributeValueQueryIndexDirty || normalizedAttributeValueIndex == nil
        let combinedCount = 1 +
            (needsClasses ? 1 : 0) +
            (needsIds ? 1 : 0) +
            (needsHotAttributes ? 1 : 0)
        if combinedCount > 1 {
            rebuildQueryIndexesCombined(
                needsTags: false,
                needsClasses: needsClasses,
                needsIds: needsIds,
                needsAttributes: true,
                needsHotAttributes: needsHotAttributes
            )
            return
        }
        
        var newIndex: [ByteSlice: [Weak<Element>]] = [:]
        
        let childNodeCount = childNodeSize()
        newIndex.reserveCapacity(childNodeCount * 4)
        
        traverseElementsDepthFirst { element in
            if let attrs = element.attributes {
                attrs.ensureMaterialized()
                let lowerKeys = attrs.hasUppercaseKeys
                for attr in attrs.attributes {
                    let keySlice = attr.keySlice
                    let key = lowerKeys ? attr.lowerKeySlice() : keySlice
                    newIndex[key, default: []].append(Weak(element))
                }
            }
        }
        
        normalizedAttributeNameIndex = newIndex
        isAttributeQueryIndexDirty = false
    }

    
    @usableFromInline
    @inline(__always)
    func rebuildQueryIndexesForHotAttributes() {
        let needsClasses = isClassQueryIndexDirty || normalizedClassNameIndex == nil
        let needsIds = isIdQueryIndexDirty || normalizedIdIndex == nil
        let needsAttributes = isAttributeQueryIndexDirty || normalizedAttributeNameIndex == nil
        let combinedCount = 1 +
            (needsClasses ? 1 : 0) +
            (needsIds ? 1 : 0) +
            (needsAttributes ? 1 : 0)
        if combinedCount > 1 {
            rebuildQueryIndexesCombined(
                needsTags: false,
                needsClasses: needsClasses,
                needsIds: needsIds,
                needsAttributes: needsAttributes,
                needsHotAttributes: true
            )
            return
        }
        
        var newIndex: [ByteSlice: [ByteSlice: [Weak<Element>]]] = [:]
        let dynamicKeys = dynamicAttributeValueIndexKeySet
        newIndex.reserveCapacity(Element.hotAttributeIndexKeys.count + (dynamicKeys?.count ?? 0))
        traverseElementsDepthFirst { element in
            if let attrs = element.getAttributes() {
                attrs.ensureMaterialized()
                let lowerKeys = attrs.hasUppercaseKeys
                for attr in attrs.attributes {
                    let keySlice = attr.keySlice
                    let key = lowerKeys ? attr.lowerKeySlice() : keySlice
                    guard Element.isHotAttributeKey(key) || (dynamicKeys?.contains(key) ?? false) else { continue }
                    let value = attr.lowerTrimmedValueSlice()
                    var valueIndex = newIndex[key] ?? [:]
                    valueIndex[value, default: []].append(Weak(element))
                    newIndex[key] = valueIndex
                }
            }
        }
        
        normalizedAttributeValueIndex = newIndex
        isAttributeValueQueryIndexDirty = false
    }
    
    @inlinable
    func rebuildQueryIndexesForThisNodeOnly() {
        normalizedTagNameIndex = nil
        normalizedClassNameIndex = nil
        normalizedIdIndex = nil
        normalizedAttributeNameIndex = nil
        normalizedAttributeValueIndex = nil
        markTagQueryIndexDirty()
        markClassQueryIndexDirty()
        markIdQueryIndexDirty()
        markAttributeQueryIndexDirty()
        markAttributeValueQueryIndexDirty()
    }
}
