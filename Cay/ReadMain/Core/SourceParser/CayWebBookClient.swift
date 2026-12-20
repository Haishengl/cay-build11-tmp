import Foundation

/// 书源解析错误类型
nonisolated enum SourceParserError: Error, LocalizedError {
    case sourceNotFound
    case invalidUrl
    case networkError(Error)
    case parsingFailed(String)
    case decodingFailed
    case noSearchRule
    case noBookInfoRule
    case noTocRule
    case noContentRule
    case jsExecutionFailed(String)

    var errorDescription: String? {
        switch self {
        case .sourceNotFound: return "配置不存在"
        case .invalidUrl: return "无效的URL"
        case .networkError(let error): return "网络错误: \(error.localizedDescription)"
        case .parsingFailed(let message): return "解析失败: \(message)"
        case .decodingFailed: return "解码失败"
        case .noSearchRule: return "缺少搜索规则"
        case .noBookInfoRule: return "缺少书籍信息规则"
        case .noTocRule: return "缺少目录规则"
        case .noContentRule: return "缺少正文规则"
        case .jsExecutionFailed(let message): return "JS执行失败: \(message)"
        }
    }
}

// MARK: - Typed Wire DTOs


nonisolated struct CayExploreKindStyleDTO: Codable, Hashable, Sendable {
    let layoutFlexGrow: Double?
    let layoutFlexShrink: Double?
    let layoutAlignSelf: String?
    let layoutFlexBasisPercent: Double?
    let layoutWrapBefore: Bool?

    enum CodingKeys: String, CodingKey {
        case layoutFlexGrow = "layout_flexGrow"
        case layoutFlexShrink = "layout_flexShrink"
        case layoutAlignSelf = "layout_alignSelf"
        case layoutFlexBasisPercent = "layout_flexBasisPercent"
        case layoutWrapBefore = "layout_wrapBefore"
    }
}

nonisolated struct CaySourceCheckConfig: Codable, Equatable, Sendable {
    var keyword: String = "我的"
    var timeoutSeconds: Int = 180
    var wSourceComment: Bool = true
    var checkDomain: Bool = false
    var checkSearch: Bool = true
    var checkDiscovery: Bool = true
    var checkInfo: Bool = true
    var checkCategory: Bool = true
    var checkContent: Bool = true
    var concurrentCount: Int = 8
    var autoDisableInvalid: Bool = false
}

nonisolated struct CaySourceCheckResult: Decodable, Sendable {
    let valid: Bool
    let respondTime: Int64
    let bookSourceGroup: String?
    let bookSourceComment: String?
    let invalidGroups: [String]
    let finalMessage: String
}

nonisolated struct CaySourceCheckBatchResultItem: Decodable, Sendable {
    let sourceUrl: String
    let valid: Bool
    let respondTime: Int64
    let bookSourceGroup: String?
    let bookSourceComment: String?
    let invalidGroups: [String]?
    let finalMessage: String

    var asCheckResult: CaySourceCheckResult {
        CaySourceCheckResult(
            valid: valid,
            respondTime: respondTime,
            bookSourceGroup: bookSourceGroup,
            bookSourceComment: bookSourceComment,
            invalidGroups: invalidGroups ?? [],
            finalMessage: finalMessage
        )
    }
}

nonisolated struct CaySourceCheckBatchEvent: Decodable, Sendable {
    let kind: String?
    let sessionId: String?
    let sourceUrl: String?
    let elapsedMs: Int64?
    let message: String?
    let completedCount: Int?
    let totalCount: Int?
    let isFinal: Bool?
    let progress: [String: String]?
    let results: [CaySourceCheckBatchResultItem]?
    let valid: Bool?
    let respondTime: Int64?
    let bookSourceGroup: String?
    let bookSourceComment: String?
    let invalidGroups: [String]?
    let finalMessage: String?

    var allResults: [(sourceUrl: String, result: CaySourceCheckResult)] {
        if let results, !results.isEmpty {
            return results.map { ($0.sourceUrl, $0.asCheckResult) }
        }
        if let sourceUrl, let single = asCheckResult {
            return [(sourceUrl, single)]
        }
        return []
    }

    var asCheckResult: CaySourceCheckResult? {
        guard kind == "result", let valid, let respondTime, let finalMessage else { return nil }
        return CaySourceCheckResult(
            valid: valid,
            respondTime: respondTime,
            bookSourceGroup: bookSourceGroup,
            bookSourceComment: bookSourceComment,
            invalidGroups: invalidGroups ?? [],
            finalMessage: finalMessage
        )
    }

    /// 由 Cay 引擎原生校验事件（CaySourceChecker.Event）构造。
    init(cayEvent: CaySourceChecker.Event) {
        kind = cayEvent.kind
        sessionId = cayEvent.sessionId
        sourceUrl = cayEvent.sourceUrl
        elapsedMs = cayEvent.elapsedMs
        message = cayEvent.message
        completedCount = cayEvent.completedCount
        totalCount = cayEvent.totalCount
        isFinal = cayEvent.isFinal
        progress = cayEvent.progress
        if let items = cayEvent.results {
            results = items.map { item -> CaySourceCheckBatchResultItem in
                CaySourceCheckBatchResultItem(
                    sourceUrl: item.sourceUrl,
                    valid: item.valid,
                    respondTime: item.respondTime,
                    bookSourceGroup: item.bookSourceGroup,
                    bookSourceComment: item.bookSourceComment,
                    invalidGroups: item.invalidGroups,
                    finalMessage: item.finalMessage
                )
            }
        } else {
            results = nil
        }
        valid = cayEvent.valid
        respondTime = cayEvent.respondTime
        bookSourceGroup = cayEvent.bookSourceGroup
        bookSourceComment = cayEvent.bookSourceComment
        invalidGroups = cayEvent.invalidGroups
        finalMessage = cayEvent.finalMessage
    }
}

nonisolated struct CayBatchSearchItemDTO: Decodable, Sendable {
    let key: String?
    let primary: CayBookWire
    let sources: [CayBookWire]?
    let originCount: Int?

    init(key: String?, primary: CayBookWire, sources: [CayBookWire]?, originCount: Int?) {
        self.key = key
        self.primary = primary
        self.sources = sources
        self.originCount = originCount
    }

    var resolvedKey: String {
        if let key, !key.isEmpty { return key }
        let name = (primary.fields["name"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let author = (primary.fields["author"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return "\(name)\u{1F}\(author)"
    }

    func toSearchResultBook(sourceLookup: [String: BookSource], insertionOrder: Int) -> SearchResultBook {
        let convertedSources = (sources ?? []).map { $0.toBook(sourceLookup: sourceLookup).searchMinimal() }
        let primaryBook = primary.toBook(sourceLookup: sourceLookup).searchMinimal()
        let finalSources = convertedSources.isEmpty ? [primaryBook] : convertedSources
        var result = SearchResultBook(
            bookname: primaryBook.bookname,
            author: primaryBook.author,
            booknameLower: primaryBook.bookname.lowercased(),
            authorLower: (primaryBook.author ?? "").lowercased(),
            coverUrl: primaryBook.coverUrl,
            lastChapter: primaryBook.lastChapter,
            kind: primaryBook.kind,
            wordCount: primaryBook.wordCount,
            intro: primaryBook.intro,
            sources: finalSources,
            insertionOrder: insertionOrder
        )
        result.refreshDisplayProperties()
        return result
    }
}

nonisolated extension CayBookWire {
    var originUrl: String { fields["origin"]?.stringValue ?? "" }
    var originName: String { fields["originName"]?.stringValue ?? "" }

    func toBook(sourceLookup: [String: BookSource]) -> Book {
        let src = sourceLookup[originUrl] ?? BookSource(id: originUrl, name: originName)
        return toBook(source: src)
    }
}

nonisolated struct CayBatchSearchEvent: Decodable, Sendable {
    let sessionId: String
    let page: Int
    let searchedCount: Int
    let totalCount: Int
    let failedCount: Int
    let hasMore: Bool
    let isFinal: Bool
    let isDelta: Bool?
    let rankedKeys: [String]?
    let upsertedItems: [CayBatchSearchItemDTO]?
    let items: [CayBatchSearchItemDTO]?

    var effectiveUpserts: [CayBatchSearchItemDTO] {
        upsertedItems ?? items ?? []
    }

    /// 由 Cay 引擎原生多源搜索事件（CayMultiSearch.Event）构造。
    init(cayEvent: CayMultiSearch.Event) {
        sessionId = cayEvent.sessionId
        page = cayEvent.page
        searchedCount = cayEvent.searchedCount
        totalCount = cayEvent.totalCount
        failedCount = cayEvent.failedCount
        hasMore = cayEvent.hasMore
        isFinal = cayEvent.isFinal
        isDelta = cayEvent.isDelta
        rankedKeys = cayEvent.rankedKeys
        upsertedItems = cayEvent.upsertedItems?.map { Self.dto(from: $0) }
        items = cayEvent.items?.map { Self.dto(from: $0) }
    }

    private static func dto(from item: CayMultiSearch.Item) -> CayBatchSearchItemDTO {
        CayBatchSearchItemDTO(
            key: item.key,
            primary: item.primary,
            sources: item.sources,
            originCount: item.originCount
        )
    }
}

nonisolated struct CayBatchSearchSummary: Decodable, Sendable {
    let sessionId: String
    let page: Int?
    let totalCount: Int?
    let searchedCount: Int?
    let failedCount: Int?
    let isEmpty: Bool
    let hasMore: Bool
    let expired: Bool?
    let error: String?

    /// 由 Cay 引擎原生多源搜索汇总（CayMultiSearch.Summary）构造。
    init(caySummary: CayMultiSearch.Summary) {
        sessionId = caySummary.sessionId
        page = caySummary.page
        totalCount = caySummary.totalCount
        searchedCount = caySummary.searchedCount
        failedCount = caySummary.failedCount
        isEmpty = caySummary.isEmpty
        hasMore = caySummary.hasMore
        expired = caySummary.expired
        error = caySummary.error
    }
}

nonisolated struct CayChangeSourceEvent: Decodable, Sendable {
    let searchedCount: Int
    let totalCount: Int
    let isFinal: Bool
    let books: [CayBookWire]

    /// 由 Cay 引擎原生换源事件（CayMultiSearch.ChangeEvent）构造。
    init(cayEvent: CayMultiSearch.ChangeEvent) {
        searchedCount = cayEvent.searchedCount
        totalCount = cayEvent.totalCount
        isFinal = cayEvent.isFinal
        books = cayEvent.books
    }
}

nonisolated struct CayChangeCoverEvent: Decodable, Sendable {
    let searchedCount: Int
    let totalCount: Int
    let isFinal: Bool
    let books: [CayBookWire]

    /// 由 Cay 引擎原生换封面事件（CayMultiSearch.CoverEvent）构造。
    init(cayEvent: CayMultiSearch.CoverEvent) {
        searchedCount = cayEvent.searchedCount
        totalCount = cayEvent.totalCount
        isFinal = cayEvent.isFinal
        books = cayEvent.books
    }
}

nonisolated struct CayChangeCoverSummary: Decodable, Sendable {
    let totalCount: Int
    let searchedCount: Int
    let coverCount: Int
}

// MARK: - CayWebBookClient (Thin Typed 13-Action Swift Client -> OpenJDK Mobile CayEngine)

/// Cay 引擎客户端。
/// 注意：JVM/JSON-RPC 调用层已全面下线（`invoke` / `invokeBinary` 零调用点），
/// 所有能力均由 `CayEngine` 下的 Cay 原生 Swift 服务承接。
nonisolated enum CayWebBookClient {

    // MARK: - JSON Primitives

    static func encodeJSON<T: Encodable>(_ value: T) throws -> String {
        let data = try JSONEncoder().encode(value)
        guard let str = String(data: data, encoding: .utf8) else { throw SourceParserError.decodingFailed }
        return str
    }

    static func encodeSourceJSON(_ s: BookSource) throws -> String { try encodeJSON(s) }

    // MARK: - Runtime Controls

    static func setDebugRecordingEnabled(_ enabled: Bool) {
        CayCoreEngineRuntime.pushControlIfBooted(["debugRecording": enabled])
    }

    static func resetNetworkProxy() {
        CayCoreEngineRuntime.pushControlIfBooted(["resetProxy": true])
    }
}
