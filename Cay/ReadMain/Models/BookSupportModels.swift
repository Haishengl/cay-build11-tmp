import Foundation

// MARK: - 统一书架书籍抽象（网络书 Book 与本地书 LocalBook 共享）

/// Unified shelf contract eliminating dual-track field mapping between network `Book` and `LocalBook`.
nonisolated protocol ShelfBook: Identifiable, Sendable where ID == String {
    var displayTitle: String { get }
    var displayAuthor: String? { get }
    var group: String? { get set }
    var isPinned: Bool { get set }
    var lastReadTime: Date? { get set }
    var readingProgress: Double { get }
    var readingProgressText: String { get }
    var displayStatus: String { get }
    var isReplaceRuleEnabled: Bool { get }
}

// MARK: - 书签模型
nonisolated struct Bookmark: Codable, Identifiable, Equatable, Sendable {
    let id: String
    let bookUrl: String
    let name: String
    let chapterIndex: Int
    let chapterPos: Double
    let createTime: Date?
}

// MARK: - 分组模型
nonisolated struct BookGroup: Codable, Identifiable, Equatable, Sendable {
    var id: String { name }
    let name: String
    var order: Int?
}
