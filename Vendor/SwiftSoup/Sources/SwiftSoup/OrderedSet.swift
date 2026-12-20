





import Foundation


public class OrderedSet<T: Hashable> {
	public typealias Index = Int
	fileprivate var contents = [T: Index]() 
	fileprivate var sequencedContents = [T]()

	



	public init() { }

	







	public init<S: Sequence>(sequence: S) where S.Iterator.Element == T {
		for object in sequence {
			if contents[object] == nil {
				contents[object] = contents.count
				sequencedContents.append(object)
			}
		}
	}

	public required init(arrayLiteral elements: T...) {
		for object in elements {
			if contents[object] == nil {
				contents[object] = contents.count
				sequencedContents.append(object)
			}
		}
	}

	





	public func index(of object: T) -> Index? {
		if let index = contents[object] {
			return index
		}

		return nil
	}

	



	public func append(_ object: T) {

		if let lastIndex = index(of: object) {
			remove(object)
			insert(object, at: lastIndex)
		} else {
			contents[object] = contents.count
			sequencedContents.append(object)
		}
	}

	



	public func append<S: Sequence>(contentsOf sequence: S) where S.Iterator.Element == T {
		var gen = sequence.makeIterator()
		while let object: T = gen.next() {
			append(object)
		}
	}

	






	public func remove(_ object: T) {
		if let index = contents[object] {
			contents[object] = nil
			sequencedContents.remove(at: index)

			for (object, i) in contents {
				if i < index {
					continue
				}

				contents[object] = i - 1
			}
		}
	}

	



	public func remove<S: Sequence>(_ objects: S) where S.Iterator.Element == T {
		var gen = objects.makeIterator()
		while let object: T = gen.next() {
			remove(object)
		}
	}

	




	public func removeObject(at index: Index) {
		if index < 0 || index >= count {
			fatalError("Attempting to remove an object at an index that does not exist")
		}

		remove(sequencedContents[index])
	}

	


	public func removeAllObjects() {
		contents.removeAll()
		sequencedContents.removeAll()
	}

	





	public func swapObject(_ first: T, with second: T) {
		if let firstPosition = contents[first] {
			if let secondPosition = contents[second] {
				contents[first] = secondPosition
				contents[second] = firstPosition

				sequencedContents[firstPosition] = second
				sequencedContents[secondPosition] = first
			}
		}
	}

	




	public func intersects<S: Sequence>(_ other: S) -> Bool where S.Iterator.Element == T {
		var gen = other.makeIterator()
		while let object: T = gen.next() {
			if contains(object) {
				return true
			}
		}

		return false
	}

	




	public func isSubset<S: Sequence>(of sequence: S) -> Bool where S.Iterator.Element == T {
		for (object, _) in contents {
			if !sequence.contains(object) {
				return false
			}
		}

		return true
	}

	







	public func moveObject(_ object: T, toIndex index: Index) {
		if index < 0 || index >= count {
			fatalError("Attempting to move an object at an index that does not exist")
		}

		if let position = contents[object] {
			
			if position == index {
				return
			}

			let adjustment = position > index ? -1 : 1

			var currentIndex = position
			while currentIndex != index {
				let nextIndex = currentIndex + adjustment

				let firstObject = sequencedContents[currentIndex]
				let secondObject = sequencedContents[nextIndex]

				sequencedContents[currentIndex] = secondObject
				sequencedContents[nextIndex] = firstObject

				contents[firstObject] = nextIndex
				contents[secondObject] = currentIndex

				currentIndex += adjustment
			}
		}
	}

	







	public func moveObject(at index: Index, to toIndex: Index) {
		if ((index < 0 || index >= count) || (toIndex < 0 || toIndex >= count)) {
			fatalError("Attempting to move an object at or to an index that does not exist")
		}

		moveObject(self[index], toIndex: toIndex)
	}

	






	public func insert(_ object: T, at index: Index) {
		if index > count || index < 0 {
			fatalError("Attempting to insert an object at an index that does not exist")
		}

		if contents[object] != nil {
			return
		}

		
		append(object)

		for i in (index..<count-1).reversed() {
			swapObject(self[i], with: self[i+1])
		}
	}

	







	public func insert<S: Sequence>(_ objects: S, at index: Index) where S.Iterator.Element == T {
		if index > count || index < 0 {
			fatalError("Attempting to insert an object at an index that does not exist")
		}

		var addedObjectCount = 0

		for object in objects {
			if contents[object] == nil {
				let seqIdx = index + addedObjectCount
				sequencedContents.insert(object, at: seqIdx)
				contents[object] = seqIdx
				addedObjectCount += 1
			}
		}

		
		
		for i in index + addedObjectCount..<count {
			contents[sequencedContents[i]] = i
		}
	}

	
	public var last: T? {
		return sequencedContents.last
	}
}

extension OrderedSet: ExpressibleByArrayLiteral { }

extension OrderedSet where T: Comparable {}

extension OrderedSet {

	public var count: Int {
		return contents.count
	}

	public var isEmpty: Bool {
		return contents.isEmpty
	}

	public var first: T? {
		guard count > 0 else { return nil }
		return sequencedContents[0]
	}

	public func index(after i: Int) -> Int {
		return sequencedContents.index(after: i)
	}

	public var startIndex: Int {
		return 0
	}

	public var endIndex: Int {
		return contents.count
	}

	public subscript(index: Index) -> T {
		get {
			return sequencedContents[index]
		}

		set {
            let oldValue = sequencedContents[index]
            if oldValue == newValue {
                return
            }
            if let _ = contents[newValue] {
                
                contents[oldValue] = nil
                sequencedContents.remove(at: index)
                if index < sequencedContents.count {
                    for i in index..<sequencedContents.count {
                        contents[sequencedContents[i]] = i
                    }
                }
            } else {
                contents[oldValue] = nil
                contents[newValue] = index
                sequencedContents[index] = newValue
            }
		}
	}

}

extension  OrderedSet: Sequence {
	public typealias Iterator = OrderedSetGenerator<T>

	public func makeIterator() -> Iterator {
		return OrderedSetGenerator(set: self)
	}
}

public struct OrderedSetGenerator<T: Hashable>: IteratorProtocol {
	public typealias Element = T
	private var generator: IndexingIterator<[T]>

	public init(set: OrderedSet<T>) {
		generator = set.sequencedContents.makeIterator()
	}

	public mutating func next() -> Element? {
		return generator.next()
	}
}

extension OrderedSetGenerator where T: Comparable {}

public func +<T, S: Sequence> (lhs: OrderedSet<T>, rhs: S) -> OrderedSet<T> where S.Iterator.Element == T {
	let joinedSet = lhs
	joinedSet.append(contentsOf: rhs)

	return joinedSet
}

public func +=<T, S: Sequence> (lhs: inout OrderedSet<T>, rhs: S) where S.Iterator.Element == T {
	lhs.append(contentsOf: rhs)
}

public func -<T, S: Sequence> (lhs: OrderedSet<T>, rhs: S) -> OrderedSet<T> where S.Iterator.Element == T {
	let purgedSet = lhs
	purgedSet.remove(rhs)

	return purgedSet
}

public func -=<T, S: Sequence> (lhs: inout OrderedSet<T>, rhs: S) where S.Iterator.Element == T {
	lhs.remove(rhs)
}

extension OrderedSet: Equatable { }

public func ==<T> (lhs: OrderedSet<T>, rhs: OrderedSet<T>) -> Bool {
	if lhs.count != rhs.count {
		return false
	}

	for object in lhs {
		if lhs.contents[object] != rhs.contents[object] {
			return false
		}
	}

	return true
}

extension OrderedSet: CustomStringConvertible {
	public var description: String {
		let children = map({ "\($0)" }).joined(separator: ", ")
		return "OrderedSet (\(count) object(s)): [\(children)]"
	}
}
