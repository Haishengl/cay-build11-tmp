

































import Foundation

internal final class SoupLRUCache<Key: Hashable & Sendable, Value>: @unchecked Sendable {
    private var values: [Key: Container] = [:]
    private var _countLimit: Int
    private unowned(unsafe) var head: Container?
    private unowned(unsafe) var tail: Container?
    private let lock: NSLock = .init()

    
    init(countLimit: Int = .max) {
        self._countLimit = countLimit
    }

    
    var countLimit: Int {
        get { atomic { _countLimit } }
        set {
            atomic {
                _countLimit = newValue
                clean()
            }
        }
    }

    
    func setValue(_ value: Value?, forKey key: Key) {
        guard let value else {
            removeValue(forKey: key)
            return
        }
        atomic {
            if let container = values[key] {
                container.value = value
                remove(container)
                append(container)
            } else {
                let container = Container(value: value, key: key)
                values[key] = container
                append(container)
            }
            clean()
        }
    }

    
    func value(forKey key: Key) -> Value? {
        atomic {
            if let container = values[key] {
                remove(container)
                append(container)
                return container.value
            }
            return nil
        }
    }

    
    @discardableResult func removeValue(forKey key: Key) -> Value? {
        atomic {
            guard let container = values.removeValue(forKey: key) else {
                return nil
            }
            remove(container)
            return container.value
        }
    }

    
    func removeAll() {
        atomic {
            values.removeAll()
            head = nil
            tail = nil
        }
    }
}



private extension SoupLRUCache {
    final class Container {
        var value: Value
        let key: Key
        unowned(unsafe) var prev: Container?
        unowned(unsafe) var next: Container?

        init(value: Value, key: Key) {
            self.value = value
            self.key = key
        }
    }

    func atomic<T>(_ action: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return action()
    }

    func remove(_ container: Container) {
        if head === container {
            head = container.next
        }
        if tail === container {
            tail = container.prev
        }
        container.next?.prev = container.prev
        container.prev?.next = container.next
        container.next = nil
    }

    func append(_ container: Container) {
        if head == nil {
            head = container
        }
        container.prev = tail
        tail?.next = container
        tail = container
    }

    func clean() {
        while values.count > _countLimit, let container = head {
            remove(container)
            values.removeValue(forKey: container.key)
        }
    }
}
