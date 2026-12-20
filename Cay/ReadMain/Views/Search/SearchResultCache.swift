import Foundation

extension Notification.Name {
    static let searchResultCacheDidChange = Notification.Name("searchResultCacheDidChange")
}

/// 搜索结果缓存（单例）
/// ★ 仅缓存最近一次搜索的聚合结果（searchMinimal 精简过，但保留 Cay variable 链路上下文）
/// ★ 供换源（ChangeSourceView）复用搜索页已找到的配置，避免重复搜索
/// ★ 新搜索自动替换旧结果；手动清空时同步清除
@MainActor
final class SearchResultCache {
    static let shared = SearchResultCache()
    private init() {}

    /// 最近搜索的关键词
    private(set) var keyword: String = ""
    /// 聚合搜索结果（每个 SearchResultBook 包含同名书的多个配置）
    private(set) var results: [SearchResultBook] = []
    /// 搜索是否已完成（false = 搜索进行中，结果可能不完整）
    private(set) var isComplete: Bool = true
    /// 单调递增版本号，替代 O(N) 深数组比较
    private(set) var revision: UInt64 = 0

    /// 更新缓存（由 SearchViewModel 在搜索进行中和完成时调用）
    func update(keyword: String, results: [SearchResultBook], isComplete: Bool, revision incomingRevision: UInt64? = nil) {
        let hasChanged: Bool
        if let incomingRevision {
            hasChanged = self.keyword != keyword || self.revision != incomingRevision || self.isComplete != isComplete
            self.revision = incomingRevision
        } else {
            hasChanged = self.keyword != keyword || self.results.count != results.count || self.isComplete != isComplete || self.results != results
            if hasChanged { self.revision &+= 1 }
        }
        self.keyword = keyword
        self.results = results
        self.isComplete = isComplete
        guard hasChanged else { return }
        notifyChange()
    }

    /// 标记搜索完成（停止搜索时调用，不修改关键词和结果）
    func markComplete() {
        guard !isComplete else { return }
        isComplete = true
        notifyChange()
    }

    /// 查找指定书籍的已知配置（按书名+作者精确匹配，大小写不敏感）
    /// - Returns: 匹配的源列表（searchMinimal 精简过的 Book），无匹配返回空数组
    func sourcesForBook(bookname: String, author: String?) -> [Book] {
        let nameLower = bookname.lowercased()
        let authorLower = (author ?? "").lowercased()
        guard let entry = results.first(where: {
            $0.booknameLower == nameLower && $0.authorLower == authorLower
        }) else { return [] }
        return entry.sources
    }

    /// 清空缓存
    func clear() {
        let hasChanged = !keyword.isEmpty || !results.isEmpty || !isComplete
        keyword = ""
        results = []
        isComplete = true
        if hasChanged { revision &+= 1 }
        guard hasChanged else { return }
        notifyChange()
    }

    private func notifyChange() {
        NotificationCenter.default.post(
            name: .searchResultCacheDidChange,
            object: self,
            userInfo: [
                "keyword": keyword,
                "isComplete": isComplete
            ]
        )
    }
}
