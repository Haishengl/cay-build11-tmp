






import Foundation





public class FormElement: Element {
    private let _elements: Elements = Elements()

    







    public override init(
        _ tag: Tag,
        _ baseUri: [UInt8],
        _ attributes: Attributes,
        skipChildReserve: Bool = false
    ) {
        super.init(tag, baseUri, attributes, skipChildReserve: skipChildReserve)
    }
    
    






    public override init(
        _ tag: Tag,
        _ baseUri: [UInt8],
        skipChildReserve: Bool = false
    ) {
        super.init(tag, baseUri, skipChildReserve: skipChildReserve)
    }



    



    public func elements() -> Elements {
        return _elements
    }

    




    @discardableResult
    public func addElement(_ element: Element) -> FormElement {
        _elements.add(element)
        return self
    }

	
    

















    
    








































	public override func copy(with zone: NSZone? = nil) -> Any {
		let clone = FormElement(_tag, baseUri!, skipChildReserve: true)
		return copy(clone: clone)
	}

	public override func copy(parent: Node?) -> Node {
		let clone = FormElement(_tag, baseUri!, skipChildReserve: true)
		return copy(clone: clone, parent: parent)
	}

    override func copyForDeepClone(parent: Node?) -> Node {
        let clone = FormElement(_tag, baseUri!, skipChildReserve: true)
        for att in _elements.array() {
            clone._elements.add(att)
        }
        return copy(
            clone: clone,
            parent: parent,
            copyChildren: false,
            rebuildIndexes: false,
            suppressQueryIndexDirty: true
        )
    }
	public override func copy(clone: Node, parent: Node?) -> Node {
		let clone = clone as! FormElement
		for att in _elements.array() {
			clone._elements.add(att)
		}
		return super.copy(clone: clone, parent: parent)
	}
}
