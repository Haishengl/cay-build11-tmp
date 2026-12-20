import CoreGraphics
import Foundation

/// 书源可点击图片的展示分类结果。
/// `nil` 表示不替换（透传原始 `ParagraphComment.imageTag`）。
nonisolated enum CommentPresentation: Equatable, Sendable {
    struct ChapterEndCommentItem: Codable, Equatable, Sendable {
        let userName: String
        let likeCount: String?
        let content: String
    }

    case inlineBubble(countText: String)
    case hotReview(badge: String, content: String)
    case chapterEndBanner(title: String, trailingText: String?)
    case chapterEndCard(
        title: String,
        countText: String?,
        emptyMessage: String?,
        items: [ChapterEndCommentItem]
    )
    case authorSay(
        title: String,
        authorName: String?,
        body: String,
        expectLabel: String?,
        expectText: String?
    )
}

/// 严格白名单、零猜测的书源 SVG 评论分类器。
/// 规则遵循 Fail-Closed：只有同时满足载体、XML 结构、文本白名单、位置上下文与信息无损约束时才分类，
/// 其余一律返回 `nil` 透传书源原图，确保插图、脚注、购买/订阅按钮、装饰或复杂 SVG 绝不被误替换。
nonisolated enum CommentPresentationClassifier {
    struct ReplacementOptions: Equatable, Sendable {
        var replaceInlineBubble: Bool
        var replaceHotReview: Bool
        var replaceChapterEnd: Bool

        var isAnyEnabled: Bool {
            replaceInlineBubble || replaceHotReview || replaceChapterEnd
        }
    }

    struct MarkerContext: Equatable, Sendable {
        let paragraphIndex: Int
        let totalParagraphs: Int
        /// 当前段落除去段评占位符外没有任何正文文本（说明该图独立成段）
        let isStandaloneParagraph: Bool
        /// 当前段落位于章节末尾连续块区（其后所有段落均不含正文文本）
        let isInChapterEndRegion: Bool
    }

    /// 对一整章的 `ParagraphComment` 做位置感知分类，返回与 `comments` 等长的数组。
    static func classifyChapter(
        comments: [ParagraphComment],
        chapterText: String,
        options: ReplacementOptions
    ) -> [CommentPresentation?] {
        guard !comments.isEmpty else { return [] }
        guard options.isAnyEnabled else {
            return Array(repeating: nil, count: comments.count)
        }

        let contexts = markerContexts(in: chapterText, expectedCount: comments.count)
        return comments.enumerated().map { index, comment in
            guard index < contexts.count else { return nil }
            let context = contexts[index]
            guard let classified = classify(comment: comment, context: context) else { return nil }
            switch classified {
            case .inlineBubble:
                return options.replaceInlineBubble ? classified : nil
            case .hotReview:
                return options.replaceHotReview ? classified : nil
            case .chapterEndBanner, .chapterEndCard, .authorSay:
                return options.replaceChapterEnd ? classified : nil
            }
        }
    }

    /// 对单条 `ParagraphComment` 做严格白名单分类。
    static func classify(
        comment: ParagraphComment,
        context: MarkerContext
    ) -> CommentPresentation? {
        guard let imgMeta = extractImageMetadata(from: comment.imageTag),
              ImageCacheService.isSVGDataUrl(imgMeta.src),
              let svgString = ImageCacheService.svgString(fromDataUrl: imgMeta.src),
              let document = parseSVG(svgString) else {
            return nil
        }

        let hasClick = comment.clickActionScript?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .isEmpty == false

        // 1. 行内段评计数气泡：Android img style=text/TEXT、可点击、无内嵌位图、仅 1 个纯计数文本
        if hasClick,
           !document.hasEmbeddedImage,
           let bubble = matchInlineBubble(document: document, style: imgMeta.style) {
            return bubble
        }

        // 2. 块级卡片：不能是行内 text 样式（Android 块图一般为 FULL 或省略 style）
        guard !isTextStyle(imgMeta.style) else {
            return nil
        }

        // 2a. 行内热评 / 神评条：可点击、无内嵌位图、2~3 个文本且首徽章为热评/神评/神评论
        if hasClick,
           !document.hasEmbeddedImage,
           let hotReview = matchHotReview(document: document) {
            return hotReview
        }

        // 2b. 章末讨论/本章说/作家说：禁止大图合成，仅允许小尺寸头像 <image>（如起点X作家说头像）
        guard document.hasOnlyAllowedAvatarImages else {
            return nil
        }

        if hasClick, let chapterEnd = matchChapterEnd(document: document) {
            return chapterEnd
        }

        if let authorSay = matchAuthorSay(document: document) {
            return authorSay
        }

        return nil
    }

    // MARK: - 段落上下文映射（与 reader.js normalizedParagraphs 完全对齐）

    // Foundation 的 `.whitespacesAndNewlines` 包含 U+200B（零宽空格），
    private static let paragraphCommentMarker = "\u{200B}"

    // 而段评占位符正是 U+200B 且 JS 的 `String.prototype.trim()` 不会裁掉 U+200B，
    // 因此裁边时必须明确保留 U+200B 以与 reader.js 的 normalizedParagraphs 100% 对齐。
    private static let paragraphTrimCharacters: CharacterSet =
        CharacterSet.whitespacesAndNewlines.subtracting(
            CharacterSet(charactersIn: paragraphCommentMarker)
        )

    static func markerContexts(in chapterText: String, expectedCount: Int) -> [MarkerContext] {
        guard expectedCount > 0 else { return [] }
        let cleaned = chapterText
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let rawPieces = cleaned
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: paragraphTrimCharacters) }
            .filter { !$0.isEmpty }
        let paragraphs = rawPieces.isEmpty ? [cleaned] : rawPieces

        let marker = paragraphCommentMarker
        let hasBodyTextByParagraph: [Bool] = paragraphs.map { paragraph in
            !paragraph
                .replacingOccurrences(of: marker, with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .isEmpty
        }

        // 找到最后一个含正文的段落索引；严格在其后的所有独立段落均属于章末块区
        let lastBodyParagraphIndex = hasBodyTextByParagraph.lastIndex(of: true) ?? -1

        var result: [MarkerContext] = []
        result.reserveCapacity(expectedCount)
        for (paragraphIndex, paragraph) in paragraphs.enumerated() {
            var searchStart = paragraph.startIndex
            while let range = paragraph.range(of: marker, range: searchStart..<paragraph.endIndex) {
                let isStandalone = !hasBodyTextByParagraph[paragraphIndex]
                let isInChapterEndRegion = isStandalone && paragraphIndex > lastBodyParagraphIndex
                result.append(MarkerContext(
                    paragraphIndex: paragraphIndex,
                    totalParagraphs: paragraphs.count,
                    isStandaloneParagraph: isStandalone,
                    isInChapterEndRegion: isInChapterEndRegion
                ))
                searchStart = range.upperBound
            }
        }
        return result
    }

    // MARK: - 分类规则实现

    private static let inlineCountRegex = try! NSRegularExpression(
        pattern: #"^(?:\d{1,5}\+?|\d+(?:\.\d+)?[kKwW万]\+?)$"#
    )
    private static let likeCountRegex = try! NSRegularExpression(
        pattern: #"^(?:[♡♥❤👍赞]\s*)?(\d+(?:\.\d+)?[kKwW万]?\+?)$"#
    )
    private static let hotReviewBadges: Set<String> = ["热评", "神评", "神评论"]
    private static let chapterEndTitles: Set<String> = ["本章说", "本章讨论", "本书讨论"]
    private static let authorSayTitles: Set<String> = ["作家说", "作家的话"]
    private static let expectBadgeTitles: Set<String> = ["求票中", "求月票", "求推荐票", "求票", "期待"]
    private static let arrowOnlySet: Set<String> = ["›", "〉", "❯", ">", "»", "→"]

    private static func matchInlineBubble(
        document: ParsedSVGDocument,
        style: String?
    ) -> CommentPresentation? {
        guard isTextStyle(style) else { return nil }
        guard document.texts.count == 1 else { return nil }
        let text = document.texts[0].text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard matches(inlineCountRegex, text) else { return nil }
        return .inlineBubble(countText: text)
    }

    private static func matchHotReview(
        document: ParsedSVGDocument
    ) -> CommentPresentation? {
        guard (2...3).contains(document.texts.count) else { return nil }

        let sorted = document.texts.sorted { lhs, rhs in
            if abs(lhs.y - rhs.y) <= max(lhs.fontSize, rhs.fontSize) * 0.6 {
                return lhs.x < rhs.x
            }
            return lhs.y < rhs.y
        }
        let badge = sorted[0].text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard hotReviewBadges.contains(badge) else { return nil }

        let contentParts = sorted.dropFirst()
            .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !arrowOnlySet.contains($0) }
        guard !contentParts.isEmpty else { return nil }
        let content = contentParts.joined(separator: " ")
        return .hotReview(badge: badge, content: content)
    }

    private static func matchChapterEnd(document: ParsedSVGDocument) -> CommentPresentation? {
        guard !document.texts.isEmpty else { return nil }
        let rows = groupIntoRows(document.texts)
        guard let headerRow = rows.first, !headerRow.isEmpty else { return nil }

        let rawTitle = headerRow[0].text
        let normalizedTitle = stripLeadingDecorations(rawTitle)
        guard chapterEndTitles.contains(normalizedTitle) else { return nil }

        let headerTrailingParts = headerRow.dropFirst()
            .map { cleanTrailingActionText($0.text) }
            .filter { !$0.isEmpty }
        let trailingText = headerTrailingParts.isEmpty ? nil : headerTrailingParts.joined(separator: " ")

        var bodyRows = Array(rows.dropFirst())
        if bodyRows.isEmpty {
            return .chapterEndBanner(title: normalizedTitle, trailingText: trailingText)
        }

        // 起点 X 等书源在卡片底部自带「看完这章，说点什么吧…」模拟输入框，允许剥离
        if let lastRow = bodyRows.last, isComposerPromptRow(lastRow) {
            bodyRows.removeLast()
        }

        if bodyRows.isEmpty {
            return .chapterEndBanner(title: normalizedTitle, trailingText: trailingText)
        }

        // 单行空态提示（如「还没有评论，快来抢沙发吧~」）
        if bodyRows.count == 1 && bodyRows[0].count == 1 {
            let text = bodyRows[0][0].text.trimmingCharacters(in: .whitespacesAndNewlines)
            if isEmptyDiscussionPrompt(text) {
                return .chapterEndCard(
                    title: normalizedTitle,
                    countText: trailingText,
                    emptyMessage: text,
                    items: []
                )
            }
            return nil
        }

        guard let items = parseChapterEndItems(from: bodyRows), !items.isEmpty else {
            return nil
        }

        return .chapterEndCard(
            title: normalizedTitle,
            countText: trailingText,
            emptyMessage: nil,
            items: items
        )
    }

    private static func parseChapterEndItems(from rows: [[SVGTextRun]]) -> [CommentPresentation.ChapterEndCommentItem]? {
        // 先判断每行是否为「昵称行」：
        // 规则（必须具备结构特征，避免把正文错判成昵称）：
        // 1. 同行包含多个元素且最后一个元素是点赞数（或首元素为单字头像 + 昵称）
        // 2. 或加粗/明显大于正文或位于每段块首行且后续紧跟正文行
        var items: [CommentPresentation.ChapterEndCommentItem] = []
        var currentUserName: String?
        var currentLikeCount: String?
        var currentContentLines: [String] = []

        func flushCurrent() -> Bool {
            guard let user = currentUserName else { return true }
            let content = currentContentLines
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined()
            guard !user.isEmpty, !content.isEmpty else { return false }
            items.append(.init(userName: user, likeCount: currentLikeCount, content: content))
            currentUserName = nil
            currentLikeCount = nil
            currentContentLines = []
            return true
        }

        // 统计相邻行之间的纵向步长，用于识别无点赞徽章时的新评论起始（明显更大的垂直间距）
        let rowYs = rows.map { $0.map(\.y).min() ?? 0 }
        let lineGaps = zip(rowYs, rowYs.dropFirst()).map { $1 - $0 }.filter { $0 > 0 }
        let minLineGap = lineGaps.min() ?? 0

        for (rowIndex, row) in rows.enumerated() {
            if let header = parseCommentMetaRow(row) {
                guard flushCurrent() else { return nil }
                currentUserName = header.userName
                currentLikeCount = header.likeCount
                continue
            }

            // 单元素行：仅当还没有当前评论，或明确出现新评论边界（粗体用户名 / 明显大间距开启新块）时才作为用户名行
            if row.count == 1 {
                let run = row[0]
                let text = run.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }

                if currentUserName == nil {
                    // 首行无点赞数，作为用户名（前提是后面还有正文行）
                    guard rowIndex + 1 < rows.count else { return nil }
                    currentUserName = text
                    currentLikeCount = nil
                    continue
                }

                let gapFromPrev = rowIndex > 0 ? (rowYs[rowIndex] - rowYs[rowIndex - 1]) : 0
                let startsNewByBoldAndGap = run.isBold
                    && !currentContentLines.isEmpty
                    && minLineGap > 0
                    && gapFromPrev > minLineGap * 1.45
                    && rowIndex + 1 < rows.count

                if startsNewByBoldAndGap {
                    guard flushCurrent() else { return nil }
                    currentUserName = text
                    currentLikeCount = nil
                } else {
                    // 正文行（允许自动换行折成的最多 6 行预览正文）
                    guard currentContentLines.count < 6 else { return nil }
                    currentContentLines.append(text)
                }
                continue
            }

            // 出现了既不是标准昵称/点赞行、也不是单元素正文行的复杂多列行 → 放弃替换，原样透传
            return nil
        }

        guard flushCurrent() else { return nil }
        return items
    }

    private static func parseCommentMetaRow(_ row: [SVGTextRun]) -> (userName: String, likeCount: String?)? {
        guard (2...3).contains(row.count) else { return nil }
        var remaining = row

        // 剥离最左侧单字头像圆圈（例如云端聚合的 avatar 初始字符，x 明显靠左且为 1 个字符）
        if remaining.count >= 2 {
            let first = remaining[0].text.trimmingCharacters(in: .whitespacesAndNewlines)
            let second = remaining[1].text.trimmingCharacters(in: .whitespacesAndNewlines)
            if first.count == 1, !second.isEmpty, second.hasPrefix(first) || remaining.count == 3 {
                remaining.removeFirst()
            }
        }

        // 剥离最右侧点赞数（数字 / 1.2k / ♡ 12 / 👍 12）
        var likeCount: String?
        if remaining.count >= 2,
           let extractedLike = extractLikeCount(from: remaining[remaining.count - 1].text) {
            likeCount = extractedLike
            remaining.removeLast()
        }

        guard remaining.count == 1 else { return nil }
        let userName = remaining[0].text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !userName.isEmpty else { return nil }

        // 只有确实识别出了点赞数或头像首字才算明确的多列昵称行，防止把普通多列文本误判
        guard likeCount != nil || row.count >= 2 && remaining.count < row.count else { return nil }
        return (userName, likeCount)
    }

    private static func matchAuthorSay(document: ParsedSVGDocument) -> CommentPresentation? {
        guard !document.texts.isEmpty else { return nil }
        let rows = groupIntoRows(document.texts)
        guard let firstRow = rows.first, !firstRow.isEmpty else { return nil }

        var title: String?
        var authorName: String?
        let bodyStartRowIndex = 1

        // 形态 A：首行含「作家说」或「作家的话」（可能同行还带作者名或左侧单字头像）
        if let titleIndex = firstRow.firstIndex(where: { authorSayTitles.contains($0.text.trimmingCharacters(in: .whitespacesAndNewlines)) }) {
            title = firstRow[titleIndex].text.trimmingCharacters(in: .whitespacesAndNewlines)
            var others = firstRow
            others.remove(at: titleIndex)
            // 剥离同行左侧单字头像
            if others.count >= 2,
               others[0].text.trimmingCharacters(in: .whitespacesAndNewlines).count == 1 {
                others.removeFirst()
            }
            if others.count == 1 {
                authorName = others[0].text.trimmingCharacters(in: .whitespacesAndNewlines)
            } else if !others.isEmpty {
                return nil
            }
        } else {
            return nil
        }

        guard let resolvedTitle = title else { return nil }
        var bodyRows = Array(rows.dropFirst(bodyStartRowIndex))
        guard !bodyRows.isEmpty else { return nil }

        // 如果首行只有「作家说」徽章，第二行是单独的作者名（如小脸版/起点X：短单行且字号不小于正文或加粗）
        if authorName == nil,
           bodyRows.count >= 2,
           bodyRows[0].count == 1 {
            let candidate = bodyRows[0][0]
            let nextRun = bodyRows[1][0]
            let candidateText = candidate.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !candidateText.isEmpty,
               candidateText.count <= 24,
               candidate.fontSize >= nextRun.fontSize || candidate.isBold {
                authorName = candidateText
                bodyRows.removeFirst()
            }
        }

        // 检查末行是否为期待/求票附加信息（如「求票中」+ 文案，或「作者名：期待文案」）
        var expectLabel: String?
        var expectText: String?
        if bodyRows.count >= 2, let lastRow = bodyRows.last {
            if lastRow.count == 2 {
                let first = lastRow[0].text.trimmingCharacters(in: .whitespacesAndNewlines)
                let second = lastRow[1].text.trimmingCharacters(in: .whitespacesAndNewlines)
                if expectBadgeTitles.contains(first), !second.isEmpty {
                    expectLabel = first
                    expectText = second
                    bodyRows.removeLast()
                }
            } else if lastRow.count == 1,
                      let author = authorName,
                      !author.isEmpty {
                let lastText = lastRow[0].text.trimmingCharacters(in: .whitespacesAndNewlines)
                if lastText.hasPrefix("\(author)：") || lastText.hasPrefix("\(author):") {
                    let remainder = lastText.dropFirst(author.count + 1).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !remainder.isEmpty {
                        expectLabel = author
                        expectText = remainder
                        bodyRows.removeLast()
                    }
                }
            }
        }

        // 剥离底部可选的「查看 N 条回复」元信息行（如起点X作家说）
        if bodyRows.count >= 2, let lastRow = bodyRows.last, isReplyCountRow(lastRow) {
            bodyRows.removeLast()
        }

        // 剩余所有行必须是纯正文行（每行单列）
        var bodyLines: [String] = []
        for row in bodyRows {
            guard row.count == 1 else { return nil }
            let line = row[0].text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !line.isEmpty {
                bodyLines.append(line)
            }
        }
        guard !bodyLines.isEmpty else { return nil }

        return .authorSay(
            title: resolvedTitle,
            authorName: authorName?.isEmpty == false ? authorName : nil,
            body: bodyLines.joined(),
            expectLabel: expectLabel,
            expectText: expectText
        )
    }

    // MARK: - 文本与几何辅助

    private static let replyCountRegex = try! NSRegularExpression(
        pattern: #"^(?:查看\s*)?\d+\s*条回复\s*[›〉❯>]?$"#
    )

    private static func isTextStyle(_ style: String?) -> Bool {
        style?.caseInsensitiveCompare("text") == .orderedSame
    }

    private static func isReplyCountRow(_ row: [SVGTextRun]) -> Bool {
        guard row.count == 1 else { return false }
        let text = row[0].text.trimmingCharacters(in: .whitespacesAndNewlines)
        return matches(replyCountRegex, text)
    }

    private static func stripLeadingDecorations(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var scalars = trimmed.unicodeScalars[...]
        while let first = scalars.first {
            let isLetterOrCJK = CharacterSet.letters.contains(first) || CharacterSet.decimalDigits.contains(first)
            if isLetterOrCJK { break }
            scalars = scalars.dropFirst()
        }
        return String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func cleanTrailingActionText(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if arrowOnlySet.contains(text) { return "" }
        while let last = text.last, arrowOnlySet.contains(String(last)) {
            text.removeLast()
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return text
    }

    private static func isComposerPromptRow(_ row: [SVGTextRun]) -> Bool {
        guard row.count == 1 else { return false }
        let text = row[0].text.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.contains("说点什么") || text.contains("发表评论") || text.contains("写评论")
    }

    private static func isEmptyDiscussionPrompt(_ text: String) -> Bool {
        text.contains("还没有评论") || text.contains("暂无评论") || text.contains("抢沙发")
    }

    private static func extractLikeCount(from raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let ns = trimmed as NSString
        guard let match = likeCountRegex.firstMatch(in: trimmed, range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges >= 2 else {
            return nil
        }
        return ns.substring(with: match.range(at: 1))
    }

    private static func matches(_ regex: NSRegularExpression, _ text: String) -> Bool {
        let ns = text as NSString
        return regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) != nil
    }

    private static func groupIntoRows(_ runs: [SVGTextRun]) -> [[SVGTextRun]] {
        let sortedByY = runs.sorted { lhs, rhs in
            if abs(lhs.y - rhs.y) < 0.01 { return lhs.x < rhs.x }
            return lhs.y < rhs.y
        }
        var rows: [[SVGTextRun]] = []
        for run in sortedByY {
            if var lastRow = rows.last, let anchor = lastRow.first {
                let maxFont = max(anchor.fontSize, run.fontSize)
                // 不同列（x 坐标明显错开，例如头像首字 / 昵称 / 右侧点赞）允许更大的基线垂直偏移；
                // 同列堆叠的多行正文绝不合并到同一行。
                let collidesInX = lastRow.contains { abs($0.x - run.x) < max(maxFont * 0.8, 12) }
                let tolerance = max(maxFont * 0.85, 16)
                if !collidesInX && abs(run.y - anchor.y) <= tolerance {
                    lastRow.append(run)
                    lastRow.sort { $0.x < $1.x }
                    rows[rows.count - 1] = lastRow
                    continue
                }
            }
            rows.append([run])
        }
        return rows
    }

    // MARK: - <img> 属性解析

    private struct ImageTagMetadata {
        let src: String
        let style: String?
    }

    private static func extractImageMetadata(from imageTag: String) -> ImageTagMetadata? {
        guard let parsed = CayImgTagParser.scanImgTags(in: imageTag).first else {
            return nil
        }
        let src = parsed.url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !src.isEmpty else { return nil }
        return ImageTagMetadata(src: src, style: parsed.style)
    }

    // MARK: - 严格 XMLParser SVG 解析

    private struct SVGTextRun {
        let x: CGFloat
        let y: CGFloat
        let fontSize: CGFloat
        let isBold: Bool
        let text: String
    }

    private struct ParsedSVGDocument {
        let width: CGFloat?
        let height: CGFloat?
        let texts: [SVGTextRun]
        let hasEmbeddedImage: Bool
        let hasNonAvatarImage: Bool

        var hasOnlyAllowedAvatarImages: Bool { !hasNonAvatarImage }

        var aspectRatio: CGFloat? {
            guard let width, let height, width > 0, height > 0 else { return nil }
            return width / height
        }
    }

    private static func parseSVG(_ svg: String) -> ParsedSVGDocument? {
        guard let data = svg.data(using: .utf8) else { return nil }
        let delegate = SVGXMLParserDelegate()
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.delegate = delegate
        guard parser.parse(), delegate.foundSVGRoot, !delegate.hasForbiddenElement else {
            return nil
        }
        return ParsedSVGDocument(
            width: delegate.width,
            height: delegate.height,
            texts: delegate.texts,
            hasEmbeddedImage: delegate.hasEmbeddedImage,
            hasNonAvatarImage: delegate.hasNonAvatarImage
        )
    }

    private final class SVGXMLParserDelegate: NSObject, XMLParserDelegate {
        private static let forbiddenTags: Set<String> = [
            "foreignobject", "script", "animate", "animatetransform",
            "animatemotion", "set", "video", "audio"
        ]

        var foundSVGRoot = false
        var hasForbiddenElement = false
        var hasEmbeddedImage = false
        var hasNonAvatarImage = false
        var width: CGFloat?
        var height: CGFloat?
        var texts: [SVGTextRun] = []

        private struct TransformOffset {
            let dx: CGFloat
            let dy: CGFloat
        }

        private struct ActiveText {
            let x: CGFloat
            let y: CGFloat
            let fontSize: CGFloat
            var isBold: Bool
            var buffer: String
        }

        private var hiddenDepth = 0
        private var transformStack: [TransformOffset] = []
        private var currentText: ActiveText?
        private var textNestingDepth = 0

        func parser(
            _ parser: XMLParser,
            didStartElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?,
            attributes attributeDict: [String: String] = [:]
        ) {
            let lower = elementName.lowercased()

            if Self.forbiddenTags.contains(lower) {
                hasForbiddenElement = true
                parser.abortParsing()
                return
            }

            if lower == "image" {
                hasEmbeddedImage = true
                let imgW = parsePositiveLength(attributeDict["width"])
                let imgH = parsePositiveLength(attributeDict["height"])
                let hasClipPath = attributeDict["clip-path"]?.isEmpty == false
                let isSmallSquareAvatar: Bool = {
                    guard let w = imgW, let h = imgH else { return false }
                    let maxSide = max(w, h)
                    return maxSide <= 128 && abs(w - h) <= maxSide * 0.25
                }()
                if !(hasClipPath && isSmallSquareAvatar) {
                    hasNonAvatarImage = true
                }
            }

            let isHidden = isElementHidden(attributes: attributeDict)
            if hiddenDepth > 0 || isHidden {
                hiddenDepth += 1
            }

            let offset = parseTranslateOffset(attributes: attributeDict)
            transformStack.append(offset)

            if lower == "svg", !foundSVGRoot {
                foundSVGRoot = true
                let w = parsePositiveLength(attributeDict["width"])
                let h = parsePositiveLength(attributeDict["height"])
                if let w, let h {
                    width = w
                    height = h
                } else if let viewBox = parseViewBoxSize(attributeDict["viewBox"]) {
                    width = viewBox.width
                    height = viewBox.height
                }
            }

            guard hiddenDepth == 0 else { return }

            if lower == "text" {
                let totalOffset = cumulativeOffset()
                let x = (parseFloat(attributeDict["x"]) ?? 0) + totalOffset.dx
                let y = (parseFloat(attributeDict["y"]) ?? 0) + totalOffset.dy
                let fontSize = parseFontSize(attributes: attributeDict) ?? 16
                let bold = isBoldAttributes(attributeDict)
                currentText = ActiveText(x: x, y: y, fontSize: fontSize, isBold: bold, buffer: "")
                textNestingDepth = 1
            } else if currentText != nil {
                textNestingDepth += 1
                if lower == "tspan", isBoldAttributes(attributeDict) {
                    currentText?.isBold = true
                }
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            guard hiddenDepth == 0, currentText != nil else { return }
            currentText?.buffer.append(string)
        }

        func parser(
            _ parser: XMLParser,
            didEndElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?
        ) {
            if hiddenDepth == 0, currentText != nil {
                textNestingDepth -= 1
                if textNestingDepth == 0, let active = currentText {
                    currentText = nil
                    let normalized = active.buffer
                        .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if !normalized.isEmpty {
                        texts.append(SVGTextRun(
                            x: active.x,
                            y: active.y,
                            fontSize: active.fontSize,
                            isBold: active.isBold,
                            text: normalized
                        ))
                    }
                }
            }

            if !transformStack.isEmpty {
                transformStack.removeLast()
            }
            if hiddenDepth > 0 {
                hiddenDepth -= 1
            }
        }

        private func cumulativeOffset() -> TransformOffset {
            transformStack.reduce(TransformOffset(dx: 0, dy: 0)) { acc, item in
                TransformOffset(dx: acc.dx + item.dx, dy: acc.dy + item.dy)
            }
        }

        private func isElementHidden(attributes: [String: String]) -> Bool {
            if attributes["display"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "none" {
                return true
            }
            if attributes["visibility"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "hidden" {
                return true
            }
            if let opacity = parseFloat(attributes["opacity"]), opacity <= 0.001 {
                return true
            }
            if let style = attributes["style"]?.lowercased() {
                if style.contains("display:none") || style.contains("display: none")
                    || style.contains("visibility:hidden") || style.contains("visibility: hidden") {
                    return true
                }
            }
            return false
        }

        private func isBoldAttributes(_ attributes: [String: String]) -> Bool {
            let weight = attributes["font-weight"]?.lowercased() ?? styleValue("font-weight", in: attributes["style"])?.lowercased() ?? ""
            if weight.contains("bold") { return true }
            if let num = Int(weight.trimmingCharacters(in: .whitespacesAndNewlines)), num >= 600 {
                return true
            }
            return false
        }

        private func parseFontSize(attributes: [String: String]) -> CGFloat? {
            if let raw = attributes["font-size"], let value = parsePositiveLength(raw) {
                return value
            }
            if let raw = styleValue("font-size", in: attributes["style"]), let value = parsePositiveLength(raw) {
                return value
            }
            return nil
        }

        private func styleValue(_ property: String, in style: String?) -> String? {
            guard let style else { return nil }
            for declaration in style.split(separator: ";") {
                let parts = declaration.split(separator: ":", maxSplits: 1)
                guard parts.count == 2 else { continue }
                if parts[0].trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == property {
                    return parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
            return nil
        }

        private func parseTranslateOffset(attributes: [String: String]) -> TransformOffset {
            guard let transform = attributes["transform"],
                  let range = transform.range(of: #"translate\(\s*([+-]?\d+(?:\.\d+)?)(?:[\s,]+([+-]?\d+(?:\.\d+)?))?\s*\)"#, options: .regularExpression) else {
                return TransformOffset(dx: 0, dy: 0)
            }
            let snippet = String(transform[range])
            let inner = snippet
                .replacingOccurrences(of: "translate(", with: "")
                .replacingOccurrences(of: ")", with: "")
            let values = inner
                .split { $0 == "," || $0.isWhitespace }
                .compactMap { Double($0) }
            guard let dx = values.first else { return TransformOffset(dx: 0, dy: 0) }
            let dy = values.count >= 2 ? values[1] : 0
            return TransformOffset(dx: CGFloat(dx), dy: CGFloat(dy))
        }

        private func parseFloat(_ raw: String?) -> CGFloat? {
            guard let raw else { return nil }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !trimmed.contains("%") else { return nil }
            let numericPrefix = trimmed.prefix { $0.isNumber || $0 == "." || $0 == "+" || $0 == "-" }
            guard let value = Double(numericPrefix), value.isFinite else { return nil }
            return CGFloat(value)
        }

        private func parsePositiveLength(_ raw: String?) -> CGFloat? {
            guard let value = parseFloat(raw), value > 0 else { return nil }
            return value
        }

        private func parseViewBoxSize(_ raw: String?) -> CGSize? {
            guard let raw else { return nil }
            let values = raw
                .split { $0 == "," || $0.isWhitespace }
                .compactMap { Double($0) }
            guard values.count >= 4, values[2] > 0, values[3] > 0 else { return nil }
            return CGSize(width: values[2], height: values[3])
        }
    }
}
