






import Foundation




open class Elements: NSCopying {
	fileprivate var this: Array<Element> = Array<Element>()

	
	public init() {
	}
	
	public init(_ a: Array<Element>) {
		this = a
	}
	
	public init(_ a: OrderedSet<Element>) {
		this.append(contentsOf: a)
	}


	



	public func copy(with zone: NSZone? = nil) -> Any {
		let clone: Elements = Elements()
		for e: Element in this {
			clone.add(e.copy() as! Element)
		}
		return clone
	}
	
	
	
	
	







	open func attr(_ attributeKey: String) throws -> String {
        let keyBytes: [UInt8]
        if let lookup = UTF8Arrays.attributeLookup[attributeKey] {
            keyBytes = lookup
        } else {
            keyBytes = attributeKey.utf8Array
        }
        for element in this {
            if element.hasAttr(keyBytes) {
                return String(decoding: try element.attr(keyBytes), as: UTF8.self)
            }
        }
        return ""
	}

	




	open func hasAttr(_ attributeKey: String) -> Bool {
        let keyBytes: [UInt8]
        if let lookup = UTF8Arrays.attributeLookup[attributeKey] {
            keyBytes = lookup
        } else {
            keyBytes = attributeKey.utf8Array
        }
        for element in this {
            if element.hasAttr(keyBytes) { return true }
        }
        return false
	}

	





	@discardableResult
	open func attr(_ attributeKey: String, _ attributeValue: String)throws->Elements {
        let keyBytes: [UInt8]
        if let lookup = UTF8Arrays.attributeLookup[attributeKey] {
            keyBytes = lookup
        } else {
            keyBytes = attributeKey.utf8Array
        }
        let valueBytes = attributeValue.utf8Array
        for element in this {
            try element.attr(keyBytes, valueBytes)
        }
        return self
	}

	




	@discardableResult
	open func removeAttr(_ attributeKey: String) throws -> Elements {
        let keyBytes: [UInt8]
        if let lookup = UTF8Arrays.attributeLookup[attributeKey] {
            keyBytes = lookup
        } else {
            keyBytes = attributeKey.utf8Array
        }
        for element in this {
            try element.removeAttr(keyBytes)
        }
        return self
	}

	




	@discardableResult
	open func addClass(_ className: String)throws->Elements {
		for  element in this {
			try element.addClass(className)
		}
		return self
	}

	




	@discardableResult
	open func removeClass(_ className: String)throws->Elements {
		for element: Element in this {
			try element.removeClass(className)
		}
		return self
	}

	




	@discardableResult
	open func toggleClass(_ className: String)throws->Elements {
		for element: Element in this {
			try element.toggleClass(className)
		}
		return self
	}

	




	open func hasClass(_ className: String) -> Bool {
		for element: Element in this {
			if (element.hasClass(className)) {
				return true
			}
		}
		return false
	}
	
	
	
	
	




	open func val()throws->String {
		if (size() > 0) {
			return try first()!.val()
		}
		return ""
	}

	




	@discardableResult
	open func val(_ value: String)throws->Elements {
		for element: Element in this {
			try element.val(value)
		}
		return self
	}

	







	open func text(trimAndNormaliseWhitespace: Bool = true)throws->String {
		let sb: StringBuilder = StringBuilder()
		for element: Element in this {
			if !sb.isEmpty {
				sb.append(UTF8Arrays.whitespace)
			}
			sb.append(try element.text(trimAndNormaliseWhitespace: trimAndNormaliseWhitespace))
		}
		return sb.toString()
	}

	
	open func hasText() -> Bool {
		for element: Element in this {
			if (element.hasText()) {
				return true
			}
		}
		return false
	}
	
	






	public func eachText()throws->Array<String> {
		return try this.compactMap { $0.hasText() ? try $0.text() : nil }
	}
	
	




	open func html()throws->String {
		let sb: StringBuilder = StringBuilder()
		for element: Element in this {
			if !sb.isEmpty {
				sb.append("\n")
			}
			sb.append(try element.html())
		}
		return sb.toString()
	}

	




	open func outerHtml()throws->String {
		let sb: StringBuilder = StringBuilder()
		for element in this {
			if !sb.isEmpty {
				sb.append("\n")
			}
			sb.append(try element.outerHtml())
		}
		return sb.toString()
	}

	




	open func toString()throws->String {
		return try outerHtml()
	}

	







	@discardableResult
	open func tagName(_ tagName: String) throws -> Elements {
		for element: Element in this {
			try element.tagName(tagName)
		}
		return self
	}

	





	@discardableResult
	open func html(_ html: String)throws->Elements {
		for element: Element in this {
			try element.html(html)
		}
		return self
	}
	
	
	

	





	@discardableResult
	open func prepend(_ html: String)throws->Elements {
		for element: Element in this {
			try element.prepend(html)
		}
		return self
	}

	





	@discardableResult
	open func append(_ html: String)throws->Elements {
		for element: Element in this {
			try element.append(html)
		}
		return self
	}

	





	@discardableResult
	open func before(_ html: String)throws->Elements {
		for element: Element in this {
			try element.before(html)
		}
		return self
	}

	





	@discardableResult
	open func after(_ html: String)throws->Elements {
		for element: Element in this {
			try element.after(html)
		}
		return self
	}

	





















	@discardableResult
	open func wrap(_ html: String)throws->Elements {
		try Validate.notEmpty(string: html)
		for element: Element in this {
			try element.wrap(html)
		}
		return self
	}

	























	@discardableResult
	open func unwrap()throws->Elements {
		for element: Element in this {
			try element.unwrap()
		}
		return self
	}

	





















	@discardableResult
	open func empty() -> Elements {
		for element: Element in this {
			element.empty()
		}
		return self
	}

	





















	@discardableResult
	open func remove()throws->Elements {
		for element in this {
			try element.remove()
		}
		return self
	}

	

	




	open func select(_ query: String)throws->Elements {
		return try CssSelector.select(query, this)
	}

	





	open func select(_ evaluator: Evaluator)throws->Elements {
		return try CssSelector.select(evaluator, this)
	}

	




















	open func not(_ query: String)throws->Elements {
		let out: Elements = try CssSelector.select(query, this)
		return CssSelector.filterOut(this, out.this)
	}

	





	open func not(_ evaluator: Evaluator)throws->Elements {
		let out: Elements = try CssSelector.select(evaluator, this)
		return CssSelector.filterOut(this, out.this)
	}

	






	open func eq(_ index: Int) -> Elements {
		return size() > index ? Elements([get(index)]) : Elements()
	}

	





	open func iS(_ query: String)throws->Bool {
		let eval: Evaluator = try QueryParser.parse(query)
		for  e: Element in this {
			if (try e.iS(eval)) {
				return true
			}
		}
		return false
	}
	
	





	open func iS(_ eval: Evaluator)throws->Bool {
		for  e: Element in this {
			if (try e.iS(eval)) {
				return true
			}
		}
		return false
	}
	
	




	open func parents() -> Elements {
		let combo: OrderedSet<Element> = OrderedSet<Element>()
		for e: Element in this {
			combo.append(contentsOf: e.parents().array())
		}
		return Elements(combo)
	}
	
	
	
	
	



	open func first() -> Element? {
		return this.first
	}

	
	open func isEmpty() -> Bool {
		return this.isEmpty
	}

	
	open func size() -> Int {
		return this.count
	}

	@inline(__always)
	internal func reserveCapacity(_ capacity: Int) {
		this.reserveCapacity(capacity)
	}

	



	open func last() -> Element? {
		return this.last
	}

	




	@discardableResult
	open func traverse(_ nodeVisitor: NodeVisitor)throws->Elements {
		let traversor: NodeTraversor = NodeTraversor(nodeVisitor)
		for el: Element in this {
			try traversor.traverse(el)
		}
		return self
	}

	




	open func forms()->Array<FormElement> {
		return this.compactMap { $0 as? FormElement }
	}

	




	@inline(__always)
	open func add(_ e: Element) {
		this.append(e)
	}

	


	@inline(__always)
	open func add(_ index: Int, _ element: Element) {
		this.insert(element, at: index)
	}

	
	
	@inline(__always)
	open func get(_ i: Int) -> Element {
		return this[i]
	}

	
	open func array() -> Array<Element> {
		return this
	}
}



extension Elements: Equatable {
	
	
	
	
	
	
	
	
	public static func ==(lhs: Elements, rhs: Elements) -> Bool {
		return lhs.this == rhs.this
	}
}


extension Elements: RandomAccessCollection {
	public subscript(position: Int) -> Element {
		return this[position]
	}

	public var startIndex: Int {
		return this.startIndex
	}

	public var endIndex: Int {
		return this.endIndex
	}

	
	
	public var count: Int {
		return this.count
	}
}



public struct ElementsIterator: IteratorProtocol {
	
	let elements: Elements
	
	
	var index = 0

	
	init(_ countdown: Elements) {
		self.elements = countdown
	}

	
	mutating public func next() -> Element? {
		let result = index < elements.size() ? elements.get(index) : nil
		index += 1
		return result
	}
}



extension Elements: Sequence {
	
	public func makeIterator() -> ElementsIterator {
		return ElementsIterator(self)
	}
}
