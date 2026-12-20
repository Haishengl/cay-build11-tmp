import Foundation

/// 线程安全的泛型 LRU 缓存（基于 Dictionary + 双向链表，get/put 均为 O(1)）
/// 当达到容量上限时，淘汰最近最少使用的条目
/// - 小容量缓存（maxSize ≤ 32）：逐条淘汰，保证缓存命中率
/// - 大容量缓存（maxSize > 32）：批量淘汰 25%，减少淘汰频率
nonisolated final class LRUCache<Key: Hashable, Value> {
    
    deinit {
        clear()
    }
    
    /// 双向链表节点
    /// key/value 为 Optional，哨兵节点（head/tail）的 key/value 为 nil
    private final class Node {
        let key: Key?
        var value: Value?
        weak var prev: Node?
        var next: Node?
        init(key: Key?, value: Value?) { self.key = key; self.value = value }
    }

    private struct Storage {
        var map: [Key: Node] = [:]
        let head = Node(key: nil, value: nil)
        let tail = Node(key: nil, value: nil)

        init() {
            head.next = tail
            tail.prev = head
        }
    }
    
    private let storage = UncheckedLockedState(Storage())
    private let maxSize: Int
    
    /// - Parameter maxSize: 缓存最大容量
    init(maxSize: Int) {
        self.maxSize = max(1, maxSize)
    }
    
    // MARK: - 链表操作（调用方已持有锁）
    
    /// 将节点从链表中移除
    private func removeNode(_ node: Node) {
        node.prev?.next = node.next
        node.next?.prev = node.prev
        node.prev = nil
        node.next = nil
    }
    
    /// 将节点插入到 tail 之前（最近使用位置）
    private func appendToTail(_ node: Node, before tail: Node) {
        node.prev = tail.prev
        node.next = tail
        tail.prev?.next = node
        tail.prev = node
    }
    
    /// 将节点移动到 tail 之前（标记为最近使用）
    private func moveToTail(_ node: Node, before tail: Node) {
        removeNode(node)
        appendToTail(node, before: tail)
    }
    
    // MARK: - 公开接口
    
    /// 查询缓存（命中时更新访问顺序）
    @inline(__always)
    func get(_ key: Key) -> Value? {
        storage.withValue { storage in
            guard let node = storage.map[key] else { return nil }
            moveToTail(node, before: storage.tail)
            return node.value
        }
    }
    
    /// 写入缓存（自动 LRU 淘汰）
    @inline(__always)
    func put(_ key: Key, value: Value) {
        storage.withValue { storage in
            if let existing = storage.map[key] {
                // 已存在：更新值并移动到最近使用位置
                existing.value = value
                moveToTail(existing, before: storage.tail)
                return
            }

            // 容量检查：小容量逐条淘汰，大容量批量淘汰 25%
            if storage.map.count >= maxSize {
                let removeCount = maxSize > 32 ? max(1, maxSize / 4) : 1
                for _ in 0..<removeCount {
                    guard let oldest = storage.head.next,
                          oldest !== storage.tail,
                          let key = oldest.key else { break }
                    removeNode(oldest)
                    storage.map.removeValue(forKey: key)
                }
            }

            let node = Node(key: key, value: value)
            storage.map[key] = node
            appendToTail(node, before: storage.tail)
        }
    }
    
    /// 获取或创建：缓存未命中时调用 factory 创建，成功则缓存
    @inline(__always)
    func getOrPut(_ key: Key, factory: () -> Value?) -> Value? {
        let cached = storage.withValue { storage -> Value? in
            if let node = storage.map[key] {
                moveToTail(node, before: storage.tail)
                return node.value
            }
            return nil
        }
        if let cached { return cached }
        
        guard let newValue = factory() else { return nil }
        put(key, value: newValue)
        return newValue
    }
    
    /// 清除所有缓存条目（迭代断链防止大链表释放时栈溢出）
    func clear() {
        storage.withValue { storage in
            var cur = storage.head.next
            while let node = cur, node !== storage.tail {
                let next = node.next
                node.prev = nil
                node.next = nil
                node.value = nil
                cur = next
            }
            storage.map.removeAll(keepingCapacity: true)
            storage.head.next = storage.tail
            storage.tail.prev = storage.head
        }
    }

    /// 移除指定 key 的缓存条目
    func remove(_ key: Key) {
        storage.withValue { storage in
            guard let node = storage.map.removeValue(forKey: key) else { return }
            removeNode(node)
        }
    }
    
    /// 当前条目数
    var count: Int {
        storage.withValue { $0.map.count }
    }
}

extension LRUCache: @unchecked Sendable where Key: Sendable, Value: Sendable {}
