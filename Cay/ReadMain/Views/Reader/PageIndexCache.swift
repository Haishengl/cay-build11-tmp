import Foundation

/// Compare live Array storage while retaining both values. A mutation must copy
/// that storage, so same-count replacements cannot be mistaken for an unchanged list.
nonisolated func readerPagesShareStorage(_ lhs: [PageData], _ rhs: [PageData]) -> Bool {
    guard lhs.count == rhs.count else { return false }
    return lhs.withUnsafeBufferPointer { left in
        rhs.withUnsafeBufferPointer { right in left.baseAddress == right.baseAddress }
    }
}

// MARK: - 页面索引缓存

final class PageIndexCache {
    private var pagesSnapshot: [PageData]?
    private var idToIndex: [String: Int] = [:]
    /// layoutId (chapterIndex-pageIndex) → index 的二级映射，
    /// 用于 pageId 因段评数量变化导致不匹配时的快速回退查找。
    private var layoutIdToIndex: [String: Int] = [:]
    
    @discardableResult
    func update(with pages: [PageData]) -> Bool {
        if let pagesSnapshot, readerPagesShareStorage(pagesSnapshot, pages) { return false }
        pagesSnapshot = pages
        idToIndex.removeAll(keepingCapacity: true)
        layoutIdToIndex.removeAll(keepingCapacity: true)
        
        for (index, page) in pages.enumerated() {
            idToIndex[page.id] = index
            layoutIdToIndex[page.layoutId] = index
        }
        return true
    }
    
    func index(for pageId: String) -> Int? {
        return idToIndex[pageId]
    }
    
    /// 通过 layoutId 查找索引（O(1) 回退，替代线性扫描）
    func index(forLayoutId layoutId: String) -> Int? {
        return layoutIdToIndex[layoutId]
    }
}
