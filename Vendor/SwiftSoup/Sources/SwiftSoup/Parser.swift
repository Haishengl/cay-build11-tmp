






import Foundation





public class Parser {
	private static let DEFAULT_MAX_ERRORS: Int = 0 
    private static let useTreeBuilderPool: Bool =
        ProcessInfo.processInfo.environment["SWIFTSOUP_TREEBUILDER_POOL"] == "1"
    private static let treeBuilderPoolLimit: Int = {
        if let raw = ProcessInfo.processInfo.environment["SWIFTSOUP_TREEBUILDER_POOL_LIMIT"],
           let value = Int(raw), value > 0 {
            return value
        }
        return 4
    }()
    private static let treeBuilderPoolLock = Mutex()
    private static var htmlTreeBuilderPool: [HtmlTreeBuilder] = []
    private static var xmlTreeBuilderPool: [XmlTreeBuilder] = []

	private var _treeBuilder: TreeBuilder
	private var _maxErrors: Int = DEFAULT_MAX_ERRORS
	private var _errors: ParseErrorList = ParseErrorList(16, 16)
	private var _settings: ParseSettings

	



	init(_ treeBuilder: TreeBuilder) {
		self._treeBuilder = treeBuilder
		_settings = treeBuilder.defaultSettings()
	}

	public func parseInput(_ html: [UInt8], _ baseUri: [UInt8]) throws -> Document {
		_errors = isTrackErrors() ? ParseErrorList.tracking(_maxErrors) : ParseErrorList.noTracking()
		return try _treeBuilder.parse(html, baseUri, _errors, _settings)
	}
    
    public func parseInput(_ html: String, _ baseUri: String) throws -> Document {
        return try parseInput(html.utf8Array, baseUri.utf8Array)
    }
    
    public func parseInput(_ html: [UInt8], _ baseUri: String) throws -> Document {
        return try parseInput(html, baseUri.utf8Array)
    }

	
	
	



	public func getTreeBuilder() -> TreeBuilder {
		return _treeBuilder
	}

	




	@discardableResult
	public func setTreeBuilder(_ treeBuilder: TreeBuilder) -> Parser {
		self._treeBuilder = treeBuilder
		return self
	}

	



	public func isTrackErrors() -> Bool {
		return _maxErrors > 0
	}

	




    @discardableResult
	public func setTrackErrors(_ maxErrors: Int) -> Parser {
		self._maxErrors = maxErrors
		return self
	}

	



	public func getErrors() -> ParseErrorList {
		return _errors
	}

	@discardableResult
	public func settings(_ settings: ParseSettings) -> Parser {
		self._settings = settings
		return self
	}

	public func settings() -> ParseSettings {
		return _settings
	}

	
	
	







    public static func parse(_ html: [UInt8], _ baseUri: [UInt8]) throws -> Document {
        let treeBuilder = acquireHtmlTreeBuilder()
        defer { releaseHtmlTreeBuilder(treeBuilder) }
        return try treeBuilder.parse(html, baseUri, ParseErrorList.noTracking(), treeBuilder.defaultSettings())
    }

    public static func parse(_ html: UnsafeBufferPointer<UInt8>, _ baseUri: [UInt8]) throws -> Document {
        let treeBuilder = acquireHtmlTreeBuilder()
        defer { releaseHtmlTreeBuilder(treeBuilder) }
        return try treeBuilder.parse(html, owner: nil, baseUri, ParseErrorList.noTracking(), treeBuilder.defaultSettings())
    }

    public static func parse(_ html: UnsafeBufferPointer<UInt8>, owner: AnyObject, _ baseUri: [UInt8]) throws -> Document {
        let treeBuilder = acquireHtmlTreeBuilder()
        defer { releaseHtmlTreeBuilder(treeBuilder) }
        return try treeBuilder.parse(html, owner: owner, baseUri, ParseErrorList.noTracking(), treeBuilder.defaultSettings())
    }
    
    public static func parse(_ html: String, _ baseUri: String) throws -> Document {
        return try parse(html.utf8Array, baseUri.utf8Array)
    }

    public static func parse(_ data: Data, _ baseUri: [UInt8]) throws -> Document {
        let treeBuilder = acquireHtmlTreeBuilder()
        defer { releaseHtmlTreeBuilder(treeBuilder) }
        return try treeBuilder.parse([UInt8](data), baseUri, ParseErrorList.noTracking(), treeBuilder.defaultSettings())
    }

    public static func parse(_ data: Data, _ baseUri: String) throws -> Document {
        return try parse([UInt8](data), baseUri.utf8Array)
    }

    public static func parse(_ baseUri: [UInt8],
                             withBytes provider: (_ parse: (UnsafeBufferPointer<UInt8>) throws -> Document) throws -> Document) rethrows -> Document {
        return try provider { buffer in
            return try Parser.parse(buffer, baseUri)
        }
    }

    public static func parse(_ baseUri: [UInt8],
                             withBytesOwned provider: (_ parse: (UnsafeBufferPointer<UInt8>, AnyObject) throws -> Document) throws -> Document) rethrows -> Document {
        return try provider { buffer, owner in
            return try Parser.parse(buffer, owner: owner, baseUri)
        }
    }

    public static func parse(_ baseUri: String,
                             withBytes provider: (_ parse: (UnsafeBufferPointer<UInt8>) throws -> Document) throws -> Document) rethrows -> Document {
        return try parse(baseUri.utf8Array, withBytes: provider)
    }

    public static func parse(_ baseUri: String,
                             withBytesOwned provider: (_ parse: (UnsafeBufferPointer<UInt8>, AnyObject) throws -> Document) throws -> Document) rethrows -> Document {
        return try parse(baseUri.utf8Array, withBytesOwned: provider)
    }

	









    public static func parseFragment(_ fragmentHtml: [UInt8], _ context: Element?, _ baseUri: [UInt8]) throws -> Array<Node> {
        let treeBuilder = acquireHtmlTreeBuilder()
        defer { releaseHtmlTreeBuilder(treeBuilder) }
        return try treeBuilder.parseFragment(fragmentHtml, context, baseUri, ParseErrorList.noTracking(), treeBuilder.defaultSettings())
    }
    
    public static func parseFragment(_ fragmentHtml: String, _ context: Element?, _ baseUri: [UInt8]) throws -> Array<Node> {
        return try parseFragment(fragmentHtml.utf8Array, context, baseUri)
    }

	






	public static func parseXmlFragment(_ fragmentXml: [UInt8], _ baseUri: [UInt8]) throws -> Array<Node> {
		let treeBuilder = acquireXmlTreeBuilder()
		defer { releaseXmlTreeBuilder(treeBuilder) }
		return try treeBuilder.parseFragment(fragmentXml, baseUri, ParseErrorList.noTracking(), treeBuilder.defaultSettings())
	}

    @inline(__always)
    private static func acquireHtmlTreeBuilder() -> HtmlTreeBuilder {
        if useTreeBuilderPool {
            treeBuilderPoolLock.lock()
            if let builder = htmlTreeBuilderPool.popLast() {
                treeBuilderPoolLock.unlock()
                builder.resetForReuse()
                return builder
            }
            treeBuilderPoolLock.unlock()
        }
        return HtmlTreeBuilder()
    }

    @inline(__always)
    private static func releaseHtmlTreeBuilder(_ builder: HtmlTreeBuilder) {
        guard useTreeBuilderPool else { return }
        builder.resetForReuse()
        treeBuilderPoolLock.lock()
        if htmlTreeBuilderPool.count < treeBuilderPoolLimit {
            htmlTreeBuilderPool.append(builder)
        }
        treeBuilderPoolLock.unlock()
    }

    @inline(__always)
    private static func acquireXmlTreeBuilder() -> XmlTreeBuilder {
        if useTreeBuilderPool {
            treeBuilderPoolLock.lock()
            if let builder = xmlTreeBuilderPool.popLast() {
                treeBuilderPoolLock.unlock()
                builder.resetForReuse()
                return builder
            }
            treeBuilderPoolLock.unlock()
        }
        return XmlTreeBuilder()
    }

    @inline(__always)
    private static func releaseXmlTreeBuilder(_ builder: XmlTreeBuilder) {
        guard useTreeBuilderPool else { return }
        builder.resetForReuse()
        treeBuilderPoolLock.lock()
        if xmlTreeBuilderPool.count < treeBuilderPoolLimit {
            xmlTreeBuilderPool.append(builder)
        }
        treeBuilderPoolLock.unlock()
    }

    public static func parseXmlFragment(_ fragmentXml: String, _ baseUri: String) throws -> Array<Node> {
        return try parseXmlFragment(fragmentXml.utf8Array, baseUri.utf8Array)
    }

	







	public static func parseBodyFragment(_ bodyHtml: String, _ baseUri: String) throws -> Document {
        let doc: Document = Document.createShell(baseUri)
        if let body: Element = doc.body() {
            let nodeList: Array<Node> = try parseFragment(bodyHtml, body, baseUri.utf8Array)
			
            if body.childNodes.isEmpty {
                body.childNodes.reserveCapacity(nodeList.count)
                var i = 0
                for node in nodeList {
                    node.parentNode = body
                    node.treeBuilder = body.treeBuilder
                    node.setSiblingIndex(i)
                    body.childNodes.append(node)
                    i &+= 1
                }
                body.markSourceDirty()
                body.bumpTextMutationVersion()
            } else {
                for node: Node in nodeList {
                    try body.appendChild(node)
                }
            }
		}
		return doc
	}

	





	public static func unescapeEntities(_ string: [UInt8], _ inAttribute: Bool) throws -> [UInt8] {
		let tokeniser: Tokeniser = Tokeniser(CharacterReader(string), ParseErrorList.noTracking(), nil)
		return try tokeniser.unescapeEntities(inAttribute)
	}
    
    public static func unescapeEntities(_ string: String, _ inAttribute: Bool) throws -> String {
        return try String(decoding: unescapeEntities(string.utf8Array, inAttribute), as: UTF8.self)
    }

	





	@available(*, deprecated, message: "Use `parseBodyFragment` or `parseFragment` instead.")
	public static func parseBodyFragmentRelaxed(_ bodyHtml: String, _ baseUri: String) throws -> Document {
        return try parse(bodyHtml.utf8Array, baseUri.utf8Array)
	}

	

	




	public static func htmlParser() -> Parser {
		return Parser(HtmlTreeBuilder())
	}

	




	public static func xmlParser() -> Parser {
		return Parser(XmlTreeBuilder())
	}
}
