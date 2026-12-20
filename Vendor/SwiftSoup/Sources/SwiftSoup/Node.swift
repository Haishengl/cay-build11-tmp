






import Foundation

fileprivate let childNodesDiffAlgorithmThreshold: Int = 10

@usableFromInline
internal final class Weak<T: AnyObject> {
    @usableFromInline
    weak var value: T?
    
    @usableFromInline
    init(_ value: T) {
        self.value = value
    }
}

open class Node: Equatable, Hashable {
    var baseUri: [UInt8]?
    var attributes: Attributes?

    @inline(__always)
    internal func ensureAttributesForWrite() -> Attributes {
        if let attributes {
            return attributes
        }
        let created = Attributes()
        if let element = self as? Element {
            created.ownerElement = element
        }
        attributes = created
        return created
    }
    
    @usableFromInline
    internal var sourceRange: SourceRange? = nil
    
    @usableFromInline
    internal var sourceRangeIsComplete: Bool = false
    
    @usableFromInline
    internal var sourceRangeDirty: Bool = false
    
    @usableFromInline
    internal var sourceBuffer: SourceBuffer? = nil
    
    @usableFromInline
    weak var parentNode: Node? {
        @inline(__always)
        didSet {
            guard let element = self as? Element, oldValue !== parentNode else { return }
            if element.suppressQueryIndexDirty {
                return
            }
            if element.treeBuilder?.isBulkBuilding == true {
                return
            }
            element.markQueryIndexesDirty()
        }
    }
    
    
    @usableFromInline
    internal var textMutationVersion: Int = 0
    
    
    @usableFromInline
    weak var treeBuilder: TreeBuilder?
    
    @usableFromInline
    var childNodes: [Node]
    
    





    public private(set) var siblingIndex: Int = 0
    
    private static let abs = "abs:".utf8Array
    private static let absCount = abs.count
    fileprivate static let empty = "".utf8Array
    
    @inline(__always)
    private static func hasAbsPrefix(_ key: [UInt8]) -> Bool {
        if key.count < absCount { return false }
        for i in 0..<absCount {
            let b = key[i]
            let lower = (b >= 65 && b <= 90) ? b + 32 : b
            if lower != abs[i] {
                return false
            }
        }
        return true
    }
    
    





    public init(
        _ baseUri: [UInt8],
        _ attributes: Attributes,
        skipChildReserve: Bool = false
    ) {
        self.childNodes = []
        if !skipChildReserve && self is Element || self is DocumentType {
            childNodes.reserveCapacity(32)
        }
        self.baseUri = baseUri.trim()
        self.attributes = attributes
    }

    public init(
        _ baseUri: [UInt8],
        attributes: Attributes?,
        skipChildReserve: Bool = false
    ) {
        childNodes = []
        if !skipChildReserve && self is Element || self is DocumentType {
            childNodes.reserveCapacity(32)
        }
        self.baseUri = baseUri.trim()
        self.attributes = attributes
    }
    
    public init(
        _ baseUri: [UInt8],
        skipChildReserve: Bool = false
    ) {
        childNodes = []
        if !skipChildReserve && self is Element || self is DocumentType {
            childNodes.reserveCapacity(32)
        }
        self.baseUri = baseUri.trim()
        self.attributes = nil
    }
    
    


    public init(
        skipChildReserve: Bool = false
    ) {
        self.childNodes = []
        if !skipChildReserve && self is Element || self is DocumentType {
            childNodes.reserveCapacity(32)
        }
        
        self.attributes = nil
        self.baseUri = nil
    }
    
    



    public func nodeName() -> String {
        preconditionFailure("This method must be overridden")
    }
    
    public func nodeNameUTF8() -> [UInt8] {
        preconditionFailure("This method must be overridden")
    }
    
    














    open func attr(_ attributeKey: [UInt8]) throws -> [UInt8] {
        guard let attributes = attributes else {
            if Node.hasAbsPrefix(attributeKey) {
                return try absUrl(attributeKey.substring(Node.abs.count))
            }
            return Node.empty
        }
        let val: [UInt8] = try attributes.getIgnoreCase(key: attributeKey)
        if !val.isEmpty {
            return val
        } else if Node.hasAbsPrefix(attributeKey) {
            return try absUrl(attributeKey.substring(Node.abs.count))
        } else {
            return Node.empty
        }
    }
    
    open func attr(_ attributeKey: String) throws -> String {
        return try String(decoding: attr(attributeKey.utf8Array), as: UTF8.self)
    }
    
    



    open func getAttributes() -> Attributes? {
        return attributes
    }
    
    





    @discardableResult
    open func attr(_ attributeKey: [UInt8], _ attributeValue: [UInt8]) throws -> Node {
        try ensureAttributesForWrite().put(attributeKey, attributeValue)
        markSourceDirty()
        return self
    }
    
    @discardableResult
    open func attr(_ attributeKey: String, _ attributeValue: String) throws -> Node {
        if let lookup = UTF8Arrays.attributeLookup[attributeKey] {
            try ensureAttributesForWrite().put(lookup, attributeValue.utf8Array)
            markSourceDirty()
            return self
        }
        try ensureAttributesForWrite().put(attributeKey, attributeValue)
        markSourceDirty()
        return self
    }
    
    




    open func hasAttr(_ attributeKey: String) -> Bool {
        if let lookup = UTF8Arrays.attributeLookup[attributeKey] {
            return hasAttr(lookup)
        }
        return hasAttr(attributeKey.utf8Array)
    }
    
    




    open func hasAttr(_ attributeKey: [UInt8]) -> Bool {
        guard let attributes = attributes else {
            return false
        }
        if attributeKey.starts(with: Node.abs) {
            let key = ArraySlice(attributeKey.dropFirst(Node.absCount))
            do {
                let abs = try absUrl(key)
                if (attributes.hasKeyIgnoreCase(key: key) && !abs.isEmpty) {
                    return true
                }
            } catch {
                return false
            }
            
        }
        return attributes.hasKeyIgnoreCase(key: attributeKey)
    }

    
    




    @discardableResult
    open func removeAttr(_ attributeKey: [UInt8]) throws -> Node {
        try attributes?.removeIgnoreCase(key: attributeKey)
        markSourceDirty()
        return self
    }
    
    @discardableResult
    open func removeAttr(_ attributeKey: String) throws -> Node {
        if let lookup = UTF8Arrays.attributeLookup[attributeKey] {
            return try removeAttr(lookup)
        }
        return try removeAttr(attributeKey.utf8Array)
    }
    
    



    open func getBaseUri() -> String {
        return String(decoding: getBaseUriUTF8(), as: UTF8.self)
    }
    
    open func getBaseUriUTF8() -> [UInt8] {
        return baseUri ?? []
    }
    
    



    open func setBaseUri(_ baseUri: String) throws {
        try setBaseUri(baseUri.utf8Array)
    }
    
    open func setBaseUri(_ baseUri: [UInt8]) throws {
        class nodeVisitor: NodeVisitor {
            private let baseUri: [UInt8]
            init(_ baseUri: [UInt8]) {
                self.baseUri = baseUri
            }
            
            func head(_ node: Node, _ depth: Int) throws {
                node.baseUri = baseUri
            }
            
            func tail(_ node: Node, _ depth: Int) throws {
            }
        }
        try traverse(nodeVisitor(baseUri))
    }
    
    























    open func absUrl(_ attributeKey: String) throws -> String {
        return try String(decoding: absUrl(attributeKey.utf8Array), as: UTF8.self)
    }
    
    open func absUrl<T: Collection>(_ attributeKey: T) throws -> [UInt8] where T.Element == UInt8 {
        try Validate.notEmpty(string: attributeKey)
        
        let keyStr = String(decoding: attributeKey, as: UTF8.self)
        if (!hasAttr(keyStr)) {
            return Node.empty 
        } else {
            return StringUtil.resolve(String(decoding: baseUri!, as: UTF8.self), relUrl: try attr(keyStr)).utf8Array
        }
    }
    
    





    @inline(__always)
    open func childNode(_ index: Int) -> Node {
        return childNodes[index]
    }
    
    




    @inline(__always)
    open func getChildNodes() -> Array<Node> {
        return childNodes
    }
    
    




    @inline(__always)
    open func childNodesCopy() -> Array<Node> {
        return childNodes.map { $0.copy() as! Node }
    }
    
    



    @inline(__always)
    public func childNodeSize() -> Int {
        return childNodes.count
    }
    
    @inline(__always)
    public func hasChildNodes() -> Bool {
        return !childNodes.isEmpty
    }
    
    @inline(__always)
    final func childNodesAsArray() -> [Node] {
        return childNodes as Array
    }
    
    



    @inline(__always)
    open func parent() -> Node? {
        return parentNode
    }
    
    



    @inline(__always)
    final func getParentNode() -> Node? {
        return parentNode
    }
    
    



    @inline(__always)
    open func ownerDocument() -> Document? {
        if let this =  self as? Document {
            return this
        } else if (parentNode == nil) {
            return nil
        } else {
            return parentNode!.ownerDocument()
        }
    }

    
    
    @inline(__always)
    public func textMutationVersionToken() -> Int {
        var node: Node = self
        while let parent = node.parentNode {
            node = parent
        }
        return node.textMutationVersion
    }
    
    


    @inline(__always)
    open func remove() throws {
        try parentNode?.removeChild(self)
    }
    
    @inline(__always)
    @usableFromInline
    internal func textMutationRoot() -> Node {
        var node: Node = self
        while let parent = node.parentNode {
            node = parent
        }
        return node
    }
    
    @inline(__always)
    @usableFromInline
    internal func bumpTextMutationVersion() {
        let root = textMutationRoot()
        root.textMutationVersion &+= 1
    }

    @inline(__always)
    @usableFromInline
    internal func markSourceDirty(force: Bool = false) {
        if sourceRangeDirty {
            return
        }
        if !force, treeBuilder?.isBulkBuilding == true {
            return
        }
        sourceRangeDirty = true
        parentNode?.markSourceDirty(force: force)
    }

    @inline(__always)
    @usableFromInline
    internal func setSourceRange(_ range: SourceRange, complete: Bool) {
        sourceRange = range
        sourceRangeIsComplete = complete
        sourceRangeDirty = false
    }

    @inline(__always)
    @usableFromInline
    internal func setSourceRangeEnd(_ end: Int) {
        guard var range = sourceRange else { return }
        range.end = end
        sourceRange = range
        sourceRangeIsComplete = true
        sourceRangeDirty = false
    }
    
    





    @discardableResult
    @inline(__always)
    open func before(_ html: String) throws -> Node {
        try addSiblingHtml(siblingIndex, html)
        return self
    }
    
    





    @discardableResult
    @inline(__always)
    open func before(_ html: [UInt8]) throws -> Node {
        try addSiblingHtml(siblingIndex, html)
        return self
    }
    
    





    @discardableResult
    @inline(__always)
    open func before(_ node: Node) throws -> Node {
        try Validate.notNull(obj: node)
        try Validate.notNull(obj: parentNode)
        
        try parentNode?.addChildren(siblingIndex, node)
        return self
    }
    
    





    @discardableResult
    @inline(__always)
    open func after(_ html: String) throws -> Node {
        try addSiblingHtml(siblingIndex + 1, html)
        return self
    }
    
    





    @discardableResult
    @inline(__always)
    open func after(_ node: Node) throws -> Node {
        try Validate.notNull(obj: node)
        try Validate.notNull(obj: parentNode)
        
        try parentNode?.addChildren(siblingIndex+1, node)
        return self
    }
    
    private func addSiblingHtml(_ index: Int, _ html: String) throws {
        try Validate.notNull(obj: parentNode)
        
        let context: Element? = parent() as? Element
        
        let nodes: Array<Node> = try Parser.parseFragment(html, context, getBaseUriUTF8())
        try parentNode?.addChildren(index, nodes)
    }
    
    private func addSiblingHtml(_ index: Int, _ html: [UInt8]) throws {
        try Validate.notNull(obj: parentNode)
        
        let context: Element? = parent() as? Element
        
        let nodes: Array<Node> = try Parser.parseFragment(html, context, getBaseUriUTF8())
        try parentNode?.addChildren(index, nodes)
    }
    
    





    @discardableResult
    @inline(__always)
    open func after(html: String) throws -> Node {
        try addSiblingHtml(siblingIndex + 1, html)
        return self
    }
    
    





    @discardableResult
    @inline(__always)
    open func after(node: Node) throws -> Node {
        try Validate.notNull(obj: node)
        try Validate.notNull(obj: parentNode)
        
        try parentNode?.addChildren(siblingIndex + 1, node)
        return self
    }
    
    @inline(__always)
    open func addSiblingHtml(index: Int, _ html: String)throws {
        try Validate.notNull(obj: html)
        try Validate.notNull(obj: parentNode)
        
        let context: Element? = parent() as? Element
        let nodes: Array<Node> = try Parser.parseFragment(html, context, getBaseUriUTF8())
        try parentNode?.addChildren(index, nodes)
    }
    
    




    @discardableResult
    open func wrap(_ html: String) throws -> Node? {
        try Validate.notEmpty(string: html.utf8Array)
        
        let context: Element? = parent() as? Element
        var wrapChildren: Array<Node> = try Parser.parseFragment(html, context, getBaseUriUTF8())
        let wrapNode: Node? = !wrapChildren.isEmpty ? wrapChildren[0] : nil
        if (wrapNode == nil || !(((wrapNode as? Element) != nil))) { 
            return nil
        }
        
        let wrap: Element = wrapNode as! Element
        let deepest: Element = getDeepChild(el: wrap)
        try parentNode?.replaceChild(self, wrap)
        wrapChildren = wrapChildren.filter { $0 != wrap}
        try deepest.addChildren(self)
        
        
        if !wrapChildren.isEmpty {
            for i in  0..<wrapChildren.count {
                let remainder: Node = wrapChildren[i]
                try remainder.parentNode?.removeChild(remainder)
                try wrap.appendChild(remainder)
            }
        }
        return self
    }
    
    


















    @discardableResult
    open func unwrap() throws ->Node? {
        try Validate.notNull(obj: parentNode)
        
        let firstChild: Node? = !childNodes.isEmpty ? childNodes[0] : nil
        try parentNode?.addChildren(siblingIndex, self.childNodesAsArray())
        try self.remove()
        
        return firstChild
    }
    
    @inline(__always)
    private func getDeepChild(el: Element) -> Element {
        let children = el.children()
        if (children.size() > 0) {
            return getDeepChild(el: children.get(0))
        } else {
            return el
        }
    }
    
    



    @inlinable
    public func replaceWith(_ input: Node) throws {
        try Validate.notNull(obj: input)
        try Validate.notNull(obj: parentNode)
        try parentNode?.replaceChild(self, input)
    }
    
    @inline(__always)
    public func setParentNode(_ parentNode: Node) throws {
        if (self.parentNode != nil) {
            try self.parentNode?.removeChild(self)
        }
        self.parentNode = parentNode
    }
    
    @inlinable
    public func replaceChild(_ out: Node, _ input: Node) throws {
        try Validate.isTrue(val: out.parentNode === self)
        try Validate.notNull(obj: input)
        if (input.parentNode != nil) {
            try input.parentNode?.removeChild(input)
        }
        
        let index: Int = out.siblingIndex
        childNodes[index] = input
        input.parentNode = self
        input.setSiblingIndex(index)
        out.parentNode = nil
        markSourceDirty()
        out.markSourceDirty()
        input.markSourceDirty()
        if (out is Element) || (input is Element), let element = self as? Element {
            element.markQueryIndexesDirty()
        }
        bumpTextMutationVersion()
    }
    
    @inlinable
    public func removeChild(_ out: Node) throws {
        try Validate.isTrue(val: out.parentNode === self)
        let index: Int = out.siblingIndex
        childNodes.remove(at: index)
        reindexChildren(index)
        out.parentNode = nil
        markSourceDirty()
        if out is Element, let element = self as? Element {
            element.markQueryIndexesDirty()
        }
        bumpTextMutationVersion()
    }
    
    @inline(__always)
    public func addChildren(_ children: Node...) throws {
        
        try addChildren(children)
    }
    
    @inline(__always)
    public func addChildren(_ children: [Node]) throws {
        
        for child in children {
            try reparentChild(child)
            childNodes.append(child)
            child.setSiblingIndex(childNodes.count - 1)
            child.markSourceDirty()
        }
        markSourceDirty()
        bumpTextMutationVersion()
    }
    
    @inline(__always)
    public func addChildren(_ index: Int, _ children: Node...) throws {
        try addChildren(index, children)
    }
    
    @inline(__always)
    public func addChildren(_ index: Int, _ children: [Node]) throws {
        for input in children.reversed() {
            try reparentChild(input)
            childNodes.insert(input, at: index)
            reindexChildren(index)
            input.markSourceDirty()
        }
        markSourceDirty()
        bumpTextMutationVersion()
    }
    
    @inline(__always)
    public func reparentChild(_ child: Node)throws {
        try child.parentNode?.removeChild(child)
        try child.setParentNode(self)
        
        child.treeBuilder = self.treeBuilder
    }
    
    @usableFromInline
    internal func reindexChildren(_ start: Int) {
        for (index, node) in childNodes[start...].enumerated() {
            node.setSiblingIndex(start + index)
        }
    }
    
    




    open func siblingNodes() -> Array<Node> {
        if (parentNode == nil) {
            return Array<Node>()
        }
        
        let nodes: Array<Node> = parentNode!.childNodes
        var siblings: Array<Node> = Array<Node>()
        siblings.reserveCapacity(nodes.count - 1)
        for node in nodes where node !== self {
            siblings.append(node)
        }
        
        return siblings
    }

    @inline(__always)
    internal func hasSiblingNodes() -> Bool {
        guard let parent = parentNode else { return false }
        return parent.childNodes.count > 1
    }
    
    



    @inline(__always)
    open func nextSibling() -> Node? {
        guard let parent = parentNode else {
            return nil
        }
        let nextIndex = siblingIndex + 1
        let siblings = parent.childNodes
        guard nextIndex < siblings.count else {
            return nil
        }
        return siblings[nextIndex]
    }
    
    @inline(__always)
    open func hasNextSibling() -> Bool {
        guard let parent = parentNode else {
            return false
        }
        return parent.childNodes.count > siblingIndex + 1
    }
    
    



    @inline(__always)
    open func previousSibling() -> Node? {
        if (parentNode == nil) {
            return nil 
        }
        
        if siblingIndex > 0 {
            return parentNode?.childNodes[siblingIndex - 1]
        } else {
            return nil
        }
    }
    
    @inline(__always)
    public func setSiblingIndex(_ siblingIndex: Int) {
        self.siblingIndex = siblingIndex
    }
    
    




    @discardableResult
    @inline(__always)
    open func traverse(_ nodeVisitor: NodeVisitor) throws -> Node {
        let traversor: NodeTraversor = NodeTraversor(nodeVisitor)
        try traversor.traverse(self)
        return self
    }
    
    



    @inline(__always)
    open func outerHtml() throws -> String {
        let accum = StringBuilder.acquire(estimatedOuterHtmlCapacity())
        defer { StringBuilder.release(accum) }
        try outerHtml(accum)
        return accum.toString()
    }
    
    @inline(__always)
    public func outerHtml(_ accum: StringBuilder) throws {
        try outerHtmlFast(accum, 0, getOutputSettings(), allowRawSource: true)
    }

    @inline(__always)
    @usableFromInline
    internal func outerHtmlUTF8Internal() throws -> [UInt8] {
        let accum = StringBuilder.acquire(estimatedOuterHtmlCapacity())
        defer { StringBuilder.release(accum) }
        try outerHtmlFast(accum, 0, getOutputSettings(), allowRawSource: true)
        return Array(accum.buffer)
    }

    @inline(__always)
    @usableFromInline
    internal func outerHtmlUTF8Internal(_ out: OutputSettings, allowRawSource: Bool) throws -> [UInt8] {
        let accum = StringBuilder.acquire(estimatedOuterHtmlCapacity())
        defer { StringBuilder.release(accum) }
        try outerHtmlFast(accum, 0, out, allowRawSource: allowRawSource)
        return Array(accum.buffer)
    }

    @inline(__always)
    @usableFromInline
    internal func estimatedOuterHtmlCapacity() -> Int {
        guard let range = sourceRange, range.isValid else {
            return 1024
        }
        let length = range.end - range.start
        if length <= 0 {
            return 1024
        }
        return min(max(1024, length), 1_048_576)
    }
    
    
    func getOutputSettings() -> OutputSettings {
        return ownerDocument() != nil ? ownerDocument()!.outputSettings() : (Document([])).outputSettings()
    }
    
    




    func outerHtmlHead(_ accum: StringBuilder, _ depth: Int, _ out: OutputSettings) throws {
        preconditionFailure("This method must be overridden")
    }
    
    func outerHtmlTail(_ accum: StringBuilder, _ depth: Int, _ out: OutputSettings) throws {
        preconditionFailure("This method must be overridden")
    }

    @inline(__always)
    private func rawSourceSlice(_ out: OutputSettings, allowRawSource: Bool) -> ArraySlice<UInt8>? {
        guard allowRawSource,
              !out.prettyPrint(),
              !sourceRangeDirty,
              sourceRangeIsComplete,
              let range = sourceRange,
              range.isValid,
              let doc = ownerDocument(),
              let source = sourceBuffer?.bytes ?? doc.sourceBuffer?.bytes
        else {
            return nil
        }
        let syntax = out.syntax()
        if syntax == .xml && !doc.parsedAsXml {
            return nil
        }
        if syntax == .html || syntax == .xml {
            
        } else {
            return nil
        }
        if range.end > source.count {
            return nil
        }
        return source[range.start..<range.end]
    }

    @inline(__always)
    @usableFromInline
    internal func sourceSliceUTF8() -> ArraySlice<UInt8>? {
        guard let range = sourceRange,
              range.isValid,
              let source = sourceBuffer?.bytes ?? ownerDocument()?.sourceBuffer?.bytes,
              range.end <= source.count
        else {
            return nil
        }
        return source[range.start..<range.end]
    }

    @inline(__always)
    private func outerHtmlFast(_ accum: StringBuilder, _ depth: Int, _ out: OutputSettings, allowRawSource: Bool) throws {
        if let raw = rawSourceSlice(out, allowRawSource: allowRawSource) {
            accum.append(raw)
            return
        }
        try outerHtmlHead(accum, depth, out)
        if !childNodes.isEmpty {
            for child in childNodes {
                try child.outerHtmlFast(accum, depth + 1, out, allowRawSource: allowRawSource)
            }
        }
        try outerHtmlTail(accum, depth, out)
    }
    
    





    @inline(__always)
    open func html(_ appendable: StringBuilder)throws -> StringBuilder {
        try outerHtml(appendable)
        return appendable
    }
    
    @inline(__always)
    public func indent(_ accum: StringBuilder, _ depth: Int, _ out: OutputSettings) {
        accum.appendNewline()
        accum.appendSpaces(depth * Int(out.indentAmount()))
    }
    
    





    
    @inline(__always)
    open func equals(_ o: Node) -> Bool {
        
        return self === o
    }
    
    





    @inline(__always)
    open func hasSameValue(_ o: Node)throws->Bool {
        if (self === o) {return true}
        
        
        
        
        
        return try self.outerHtml() ==  o.outerHtml()
    }
    
    







    @inline(__always)
    public func copy(with zone: NSZone? = nil) -> Any {
        return copy(clone: Node(skipChildReserve: !hasChildNodes()))
    }
    
    @inline(__always)
    public func copy(parent: Node?) -> Node {
        let clone = Node(skipChildReserve: !hasChildNodes())
        return copy(clone: clone, parent: parent)
    }

    
    @inline(__always)
    func copyForDeepClone(parent: Node?) -> Node {
        let clone = Node(skipChildReserve: !hasChildNodes())
        return copy(clone: clone, parent: parent, copyChildren: false, rebuildIndexes: false, suppressQueryIndexDirty: true)
    }
    
    public func copy(clone: Node) -> Node {
        let thisClone = copy(clone: clone, parent: nil, copyChildren: true, rebuildIndexes: false, suppressQueryIndexDirty: false) 
        
        
        var queue: [(Node, Node)] = [(self, thisClone)]
        queue.reserveCapacity(8)
        var idx = 0
        while idx < queue.count {
            let (originalParent, cloneParent) = queue[idx]
            idx += 1
            
            let originalChildren = originalParent.childNodes
            if !originalChildren.isEmpty {
                var newChildren: [Node] = []
                newChildren.reserveCapacity(originalChildren.count)
                for child in originalChildren {
                    let childClone = child.copyForDeepClone(parent: cloneParent)
                    newChildren.append(childClone)
                    if child.hasChildNodes() {
                        queue.append((child, childClone))
                    }
                }
                cloneParent.childNodes = newChildren
            } else {
                cloneParent.childNodes.removeAll(keepingCapacity: true)
            }
        }
        
        return thisClone
    }
    
    



    public func copy(clone: Node, parent: Node?) -> Node {
        return copy(clone: clone, parent: parent, copyChildren: true, rebuildIndexes: true, suppressQueryIndexDirty: false)
    }

    @inline(__always)
    func copy(clone: Node, parent: Node?, copyChildren: Bool, rebuildIndexes: Bool) -> Node {
        return copy(clone: clone, parent: parent, copyChildren: copyChildren, rebuildIndexes: rebuildIndexes, suppressQueryIndexDirty: false)
    }

    @inline(__always)
    func copy(
        clone: Node,
        parent: Node?,
        copyChildren: Bool,
        rebuildIndexes: Bool,
        suppressQueryIndexDirty: Bool
    ) -> Node {
        if suppressQueryIndexDirty, let element = clone as? Element {
            element.suppressQueryIndexDirty = true
        }
        clone.parentNode = parent 
        if suppressQueryIndexDirty, let element = clone as? Element {
            element.suppressQueryIndexDirty = false
        }
        clone.siblingIndex = parent == nil ? 0 : siblingIndex
        if let attrs = attributes {
            if attrs.size() == 0 {
                clone.attributes = Attributes()
            } else {
                clone.attributes = attrs.clone()
            }
            clone.attributes?.ownerElement = clone as? Element
        } else {
            clone.attributes = nil
        }
        clone.baseUri = baseUri
        if copyChildren {
            clone.childNodes = childNodes
        } else {
            clone.childNodes.removeAll(keepingCapacity: true)
        }
        clone.sourceRange = nil
        clone.sourceRangeIsComplete = false
        clone.sourceRangeDirty = true
        clone.sourceBuffer = nil

        if rebuildIndexes, let cloneElement = clone as? Element {
            cloneElement.rebuildQueryIndexesForThisNodeOnly()
        }

        return clone
    }

    @inline(__always)
    func copy(clone: Node, parent: Node?, copyChildren: Bool) -> Node {
        return copy(clone: clone, parent: parent, copyChildren: copyChildren, rebuildIndexes: true, suppressQueryIndexDirty: false)
    }
    
    private class OuterHtmlVisitor: NodeVisitor {
        private var accum: StringBuilder
        private var out: OutputSettings
        static private let text = "#text".utf8Array
        
        init(_ accum: StringBuilder, _ out: OutputSettings) {
            self.accum = accum
            self.out = out
        }
        
        @inline(__always)
        open func head(_ node: Node, _ depth: Int) throws {
            try node.outerHtmlHead(accum, depth, out)
        }
        
        @inline(__always)
        open func tail(_ node: Node, _ depth: Int) throws {
            
            
#if os(Linux)
            try node.outerHtmlTail(accum, depth, out)
#else
            if (!(node.nodeNameUTF8() == OuterHtmlVisitor.text)) { 
                try node.outerHtmlTail(accum, depth, out)
            }
#endif
        }
    }
    
    
    
    
    
    
    
    
    
    @inline(__always)
    public static func ==(lhs: Node, rhs: Node) -> Bool {
        return lhs === rhs
    }
    
    
    
    
    
    @inline(__always)
    public func hash(into hasher: inout Hasher) {
        hasher.combine(description)
        hasher.combine(baseUri)
    }
}

extension Node: CustomStringConvertible {
    @inline(__always)
    public var description: String {
        do {
            return try outerHtml()
        } catch {
            
        }
        return ""
    }
}

extension Node: CustomDebugStringConvertible {
    private static let space = " "
    public var debugDescription: String {
        do {
            return try String(describing: type(of: self)) + Node.space + outerHtml()
        } catch {
            
        }
        return String(describing: type(of: self))
    }
}
