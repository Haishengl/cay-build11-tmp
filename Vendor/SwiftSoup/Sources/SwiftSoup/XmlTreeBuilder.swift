






import Foundation










public class XmlTreeBuilder: TreeBuilder {
    
    public override init() {
        super.init()
    }
    
    public override func defaultSettings() -> ParseSettings {
        return ParseSettings.preserveCase
    }
    
    public func parse(_ input: [UInt8], _ baseUri: [UInt8]) throws -> Document {
        return try parse(input, baseUri, ParseErrorList.noTracking(), ParseSettings.preserveCase)
    }
    
    public func parse(_ input: String, _ baseUri: String) throws -> Document {
        return try parse(input.utf8Array, baseUri.utf8Array, ParseErrorList.noTracking(), ParseSettings.preserveCase)
    }
    
    override public func initialiseParse(_ input: [UInt8], _ baseUri: [UInt8], _ errors: ParseErrorList, _ settings: ParseSettings) {
        super.initialiseParse(input, baseUri, errors, settings)
        stack.append(doc) 
        doc.outputSettings().syntax(syntax: OutputSettings.Syntax.xml)
        doc.parsedAsXml = true
    }
    
    override public func process(_ token: Token) throws -> Bool {
        
        switch (token.type) {
        case .StartTag:
            try insert(token.asStartTag())
            break
        case .EndTag:
            try popStackToClose(token.asEndTag())
            break
        case .Comment:
            try insert(token.asComment())
            break
        case .Char:
            try insert(token.asCharacter())
            break
        case .Doctype:
            try insert(token.asDoctype())
            break
        case .EOF: 
            break
            
            
        }
        return true
    }
    
    @inline(__always)
    private func insertNode(_ node: Node)throws {
        if stack.isEmpty {
            try doc.appendChild(node)
        } else {
            try currentElement()?.appendChild(node)
        }
        node.treeBuilder = self
        if node.sourceBuffer == nil {
            node.sourceBuffer = doc.sourceBuffer
        }
    }
    
    @discardableResult
    func insert(_ startTag: Token.StartTag) throws -> Element {
        startTag.ensureAttributes()
        
        let tag: SwiftSoup.Tag = try startTag.resolveTag(settings, isSelfClosing: startTag.isSelfClosing())
        
        let skipChildReserve = startTag.isSelfClosing() || isBulkBuilding
        let el: Element
        if let attributes = startTag._attributes {
            el = try Element(tag, baseUri, settings.normalizeAttributes(attributes), skipChildReserve: skipChildReserve)
        } else {
            el = Element(tag, baseUri, skipChildReserve: skipChildReserve)
        }
        el.treeBuilder = self
        if let range = startTag.sourceRange {
            if startTag.isSelfClosing() {
                el.setSourceRange(range, complete: true)
            } else {
                el.setSourceRange(range, complete: false)
            }
        }
        try insertNode(el)
        if (startTag.isSelfClosing()) {
            tokeniser.acknowledgeSelfClosingFlag()
        } else {
            stack.append(el)
        }
        return el
    }
    
    func insert(_ commentToken: Token.Comment)throws {
        let comment: Comment = Comment(slice: commentToken.getDataSlice(), baseUri)
        var insert: Node = comment
        if (commentToken.bogus) { 
                                  
            let data: String = comment.getData()
            if (data.count > 1 && (data.startsWith("!") || data.startsWith("?"))) {
                let doc: Document = try SwiftSoup.parse("<" + data.substring(1, data.count - 2) + ">", String(decoding: baseUri, as: UTF8.self), Parser.xmlParser())
                let el: Element = doc.child(0)
                insert = XmlDeclaration(settings.normalizeTag(el.tagNameUTF8()), comment.getBaseUriUTF8(), data.startsWith("!"))
                insert.getAttributes()?.addAll(incoming: el.getAttributes())
            }
        }
        if let range = commentToken.sourceRange {
            insert.setSourceRange(range, complete: true)
        }
        try insertNode(insert)
    }
    
    @inline(__always)
    func insert(_ characterToken: Token.Char)throws {
        let node: Node = {
            if let range = characterToken.sourceRange,
               let source = doc.sourceBuffer?.bytes,
               range.isValid,
               range.end <= source.count {
                return TextNode(slice: source[range.start..<range.end], baseUri: baseUri)
            }
            return TextNode(characterToken.getData()!, baseUri)
        }()
        if let range = characterToken.sourceRange {
            node.setSourceRange(range, complete: true)
        }
        try insertNode(node)
    }
    
    @inline(__always)
    func insert(_ d: Token.Doctype)throws {
        let doctypeNode = DocumentType(
            nameSlice: settings.normalizeTag(d.getNameSlice()),
            pubSysKeySlice: d.getPubSysKeySlice(),
            publicIdSlice: d.getPublicIdentifierSlice(),
            systemIdSlice: d.getSystemIdentifierSlice(),
            baseUri: baseUri
        )
        if let range = d.sourceRange {
            doctypeNode.setSourceRange(range, complete: true)
        }
        try insertNode(doctypeNode)
    }
    
    





    @inline(__always)
    private func popStackToClose(_ endTag: Token.EndTag) throws {
        let elName = try endTag.name()
        
        
        let targetIndex = stack.lastIndex {
            $0.nodeNameUTF8() == elName
        }
        
        
        if let index = targetIndex {
            if let endRange = endTag.sourceRange {
                stack[index].setSourceRangeEnd(endRange.end)
            }
            stack.removeSubrange(index..<stack.count)
        }
    }
    
    func parseFragment(_ inputFragment: [UInt8], _ baseUri: [UInt8], _ errors: ParseErrorList, _ settings: ParseSettings) throws -> Array<Node> {
        initialiseParse(inputFragment, baseUri, errors, settings)
        try runParser()
        return doc.getChildNodes()
    }
}
