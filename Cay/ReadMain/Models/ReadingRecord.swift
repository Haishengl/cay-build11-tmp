import Foundation

// MARK: - 阅读统计记录

/// 每日每本书的阅读统计（按 bookFingerprint + date 唯一）
nonisolated struct ReadingRecord: Codable, Identifiable, Sendable {
    var id: String { "\(bookFingerprint)_\(date)" }
    
    /// 书籍内容指纹（同 Book.contentFingerprint）
    let bookFingerprint: String
    /// 书名（展示用，非唯一键）
    let bookName: String
    /// 日期键，格式 yyyy-MM-dd
    let date: String
    /// 累计阅读秒数
    var durationSeconds: Int
    /// 翻页次数
    var pageCount: Int
    /// 章节阅读数
    var chapterCount: Int
    /// 估算阅读字符数
    var estimatedCharCount: Int
    /// 累计听书秒数（TTS + AudioBook）
    var listeningSeconds: Int
    /// 最后更新时间
    var modifiedAt: Date
    
    init(
        bookFingerprint: String,
        bookName: String,
        date: String,
        durationSeconds: Int = 0,
        pageCount: Int = 0,
        chapterCount: Int = 0,
        estimatedCharCount: Int = 0,
        listeningSeconds: Int = 0,
        modifiedAt: Date = Date()
    ) {
        self.bookFingerprint = bookFingerprint
        self.bookName = bookName
        self.date = date
        self.durationSeconds = durationSeconds
        self.pageCount = pageCount
        self.chapterCount = chapterCount
        self.estimatedCharCount = estimatedCharCount
        self.listeningSeconds = listeningSeconds
        self.modifiedAt = modifiedAt
    }
    
    enum CodingKeys: String, CodingKey {
        case bookFingerprint, bookName, date, durationSeconds, pageCount
        case chapterCount, estimatedCharCount, listeningSeconds, modifiedAt
    }
    
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        bookFingerprint = try c.decode(String.self, forKey: .bookFingerprint)
        bookName = try c.decode(String.self, forKey: .bookName)
        date = try c.decode(String.self, forKey: .date)
        durationSeconds = try c.decode(Int.self, forKey: .durationSeconds)
        pageCount = try c.decode(Int.self, forKey: .pageCount)
        chapterCount = try c.decode(Int.self, forKey: .chapterCount)
        estimatedCharCount = try c.decode(Int.self, forKey: .estimatedCharCount)
        listeningSeconds = try c.decodeIfPresent(Int.self, forKey: .listeningSeconds) ?? 0
        modifiedAt = try c.decode(Date.self, forKey: .modifiedAt)
    }
}

// MARK: - 统计聚合模型

/// 每日统计（跨书籍汇总）
struct DailyStat: Identifiable {
    var id: String { date }
    let date: String
    var totalSeconds: Int
    var totalListeningSeconds: Int
    var totalPages: Int
    var totalChars: Int
    var bookCount: Int
}

/// 每本书统计（跨日期汇总）
struct BookStat: Identifiable {
    var id: String { bookFingerprint }
    let bookFingerprint: String
    let bookName: String
    var totalSeconds: Int
    var totalListeningSeconds: Int
    var totalPages: Int
    var totalChars: Int
    var dayCount: Int
}

/// 总览统计
struct TotalStat {
    var totalSeconds: Int
    var totalListeningSeconds: Int
    var totalPages: Int
    var totalChars: Int
    var totalBooks: Int
    var totalDays: Int
    var streakDays: Int
}
