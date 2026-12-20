import Foundation

// MARK: - 页面数据模型

struct PageData: Identifiable, Equatable, Sendable {
    let webDocument: WebPageCurlDocument?
    let webRawStart: Int
    let id: String
    let chapterIndex: Int
    let pageIndex: Int
    let content: String
    /// 本页正文在稳定章节文本坐标系中的 UTF-16 区间。
    /// 不包含段评等仅用于布局的零宽标记。
    let contentRangeInChapter: NSRange?
    let imageSourceUrl: String?
    let imageBaseUrl: String?
    let imageStyle: String?
    let chapterTitle: String
    let isFirstPageOfChapter: Bool
    let continuesParagraphOnNextPage: Bool
    var chapterTotalPages: Int  // 预计算的章节总页数（可就地更新）
    let isLoadingPlaceholder: Bool  // 加载中占位页
    let isErrorPlaceholder: Bool    // 加载失败占位页
    /// 垂直两端对齐：额外行间距，使每页最后一行底部位置一致
    let extraLineSpacing: CGFloat
    /// 续段页最后一条可见文本行的填充率，用于决定是否保留页尾两端对齐
    let continuationLineFillRatio: CGFloat
    /// 当前页末尾用于稳定 isolated render 换行的后文预览（透明追加，不直接显示）
    let continuationTailPreview: String
    /// 分页阶段计算出的正文自然高度，供竖向滚动复用，避免再次主线程测高
    let bodyHeight: CGFloat
    /// 本页实际字数（不含缩进空格、换行等空白字符），用于精确统计阅读字数
    let charCount: Int
    /// 当前页可点击段评（按正文 marker 顺序映射）
    var comments: [ParagraphComment] {
        didSet { commentsRenderSignature = Self.commentRenderSignature(comments) }
    }

    // Compute payload hashes when pagination creates or changes data, never during a turn.
    private let contentRenderSignature: Int
    private let continuationRenderSignature: Int
    private var commentsRenderSignature: Int

    /// 布局身份标识：仅含 chapterIndex + pageIndex，不受段评数量变化影响。
    /// 用于截图缓存和 VC 缓存的键，显式刷新换到不同段评时缓存不连锁失效。
    nonisolated var layoutId: String { "\(chapterIndex)-\(pageIndex)" }

    var inlineImageContext: ReaderInlineImageContext? {
        ReaderInlineImageContext(
            sourceUrl: imageSourceUrl,
            baseUrl: imageBaseUrl,
            defaultStyle: imageStyle
        )
    }

    nonisolated func rangeInChapter(for rangeInPage: NSRange) -> NSRange? {
        ReaderStableTextCoordinate.stableRange(
            forPageRange: rangeInPage,
            in: content,
            pageRangeInChapter: contentRangeInChapter
        )
    }

    nonisolated func rangeInPage(for rangeInChapter: NSRange) -> NSRange? {
        ReaderStableTextCoordinate.pageRange(
            forStableRange: rangeInChapter,
            in: content,
            pageRangeInChapter: contentRangeInChapter
        )
    }
    
    nonisolated init(chapterIndex: Int, pageIndex: Int, content: String, contentRangeInChapter: NSRange? = nil, imageSourceUrl: String? = nil, imageBaseUrl: String? = nil, imageStyle: String? = nil, chapterTitle: String, isFirstPageOfChapter: Bool, continuesParagraphOnNextPage: Bool = false, chapterTotalPages: Int = 0, isLoadingPlaceholder: Bool = false, isErrorPlaceholder: Bool = false, extraLineSpacing: CGFloat = 0, continuationLineFillRatio: CGFloat = 0, continuationTailPreview: String = "", bodyHeight: CGFloat = 0, charCount: Int = 0, comments: [ParagraphComment] = [], webDocument: WebPageCurlDocument? = nil, webRawStart: Int = 0) {
        self.webDocument = webDocument
        self.webRawStart = webRawStart
        self.id = "\(chapterIndex)-\(pageIndex)-c\(comments.count)\(isLoadingPlaceholder ? "-L" : "")\(isErrorPlaceholder ? "-E" : "")"
        self.chapterIndex = chapterIndex
        self.pageIndex = pageIndex
        self.content = content
        self.contentRangeInChapter = contentRangeInChapter
        self.imageSourceUrl = imageSourceUrl
        self.imageBaseUrl = imageBaseUrl
        self.imageStyle = imageStyle
        self.chapterTitle = chapterTitle
        self.isFirstPageOfChapter = isFirstPageOfChapter
        self.continuesParagraphOnNextPage = continuesParagraphOnNextPage
        self.chapterTotalPages = chapterTotalPages
        self.isLoadingPlaceholder = isLoadingPlaceholder
        self.isErrorPlaceholder = isErrorPlaceholder
        self.extraLineSpacing = extraLineSpacing
        self.continuationLineFillRatio = continuationLineFillRatio
        self.continuationTailPreview = continuationTailPreview
        self.bodyHeight = bodyHeight
        self.charCount = charCount
        self.comments = comments
        self.contentRenderSignature = content.hashValue
        self.continuationRenderSignature = continuationTailPreview.hashValue
        self.commentsRenderSignature = Self.commentRenderSignature(comments)
    }

    nonisolated func hasSameRenderableState(as other: PageData) -> Bool {
        webDocument == other.webDocument
            && webRawStart == other.webRawStart
            && chapterIndex == other.chapterIndex
            && pageIndex == other.pageIndex
            && content == other.content
            && imageSourceUrl == other.imageSourceUrl
            && imageBaseUrl == other.imageBaseUrl
            && imageStyle == other.imageStyle
            && chapterTitle == other.chapterTitle
            && isFirstPageOfChapter == other.isFirstPageOfChapter
            && continuesParagraphOnNextPage == other.continuesParagraphOnNextPage
            && chapterTotalPages == other.chapterTotalPages
            && isLoadingPlaceholder == other.isLoadingPlaceholder
            && isErrorPlaceholder == other.isErrorPlaceholder
            && extraLineSpacing == other.extraLineSpacing
            && continuationLineFillRatio == other.continuationLineFillRatio
            && continuationTailPreview == other.continuationTailPreview
            && bodyHeight == other.bodyHeight
            && charCount == other.charCount
            && comments.count == other.comments.count
            && zip(comments, other.comments).allSatisfy { Self.isSameComment($0, $1) }
    }

    nonisolated func hashRenderableState(into hasher: inout Hasher) {
        hasher.combine(webDocument?.id)
        hasher.combine(webRawStart)
        hasher.combine(chapterIndex)
        hasher.combine(pageIndex)
        hasher.combine(contentRenderSignature)
        hasher.combine(imageSourceUrl)
        hasher.combine(imageBaseUrl)
        hasher.combine(imageStyle)
        hasher.combine(chapterTitle)
        hasher.combine(isFirstPageOfChapter)
        hasher.combine(continuesParagraphOnNextPage)
        hasher.combine(chapterTotalPages)
        hasher.combine(isLoadingPlaceholder)
        hasher.combine(isErrorPlaceholder)
        hasher.combine(extraLineSpacing)
        hasher.combine(continuationLineFillRatio)
        hasher.combine(continuationRenderSignature)
        hasher.combine(bodyHeight)
        hasher.combine(charCount)
        hasher.combine(commentsRenderSignature)
    }

    private nonisolated static func isSameComment(_ lhs: ParagraphComment, _ rhs: ParagraphComment) -> Bool {
        lhs == rhs
    }

    private nonisolated static func commentRenderSignature(_ comments: [ParagraphComment]) -> Int {
        var hasher = Hasher()
        hasher.combine(comments.count)
        for comment in comments {
            hasher.combine(comment.imageTag)
            hasher.combine(comment.imageSource)
            hasher.combine(comment.clickActionScript)
        }
        return hasher.finalize()
    }

    nonisolated static func == (lhs: PageData, rhs: PageData) -> Bool {
        lhs.hasSameRenderableState(as: rhs)
    }
}
