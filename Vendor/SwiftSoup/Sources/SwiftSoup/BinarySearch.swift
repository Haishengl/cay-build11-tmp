








import Foundation

extension Collection {
    
    
    
    
    
    
    
    
    
    
    
    
    
    
    
    
    
    
    
    
    

    func binarySearch(predicate: (Element) -> Bool) -> Index {
        var low = startIndex
        var high = endIndex
        while low != high {
            let mid = index(low, offsetBy: distance(from: low, to: high)/2)
            if predicate(self[mid]) {
                low = index(after: mid)
            } else {
                high = mid
            }
        }
        return low
    }

    
    
    
    
    
    
    
    
    
    
    
    
    
    
    
    
    
    
    
    
    
    

    func indexOfElement<T>(withValue value: T, atKeyPath keyPath: KeyPath<Element, T>) -> Index? where T: Comparable & Equatable {
        let ix = binarySearch { $0[keyPath: keyPath] < value }
        guard ix < endIndex else { return nil }
        guard self[ix][keyPath: keyPath] == value else { return nil }
        return ix
    }

    func element<T>(withValue value: T, atKeyPath keyPath: KeyPath<Element, T>) -> Element? where T: Comparable & Equatable {
        if let ix = indexOfElement(withValue: value, atKeyPath: keyPath) {
            return self[ix]
        }
        return nil
    }

    func elements<T>(withValue value: T, atKeyPath keyPath: KeyPath<Element, T>) -> [Element] where T: Comparable & Equatable {
        guard let start = indexOfElement(withValue: value, atKeyPath: keyPath) else { return [] }
        var end = index(after: start)
        while end < endIndex && self[end][keyPath: keyPath] == value {
            end = index(after: end)
        }
        return Array(self[start..<end])
    }
}
