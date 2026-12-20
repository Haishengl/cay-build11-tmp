import ObjectiveC
import UIKit

nonisolated struct ReaderInlineImageContext: Sendable, Equatable, Hashable {
    let sourceUrl: String?
    let baseUrl: String?
    let defaultStyle: String?
    let book: Book?
    let chapter: Chapter?

    nonisolated static func == (lhs: ReaderInlineImageContext, rhs: ReaderInlineImageContext) -> Bool {
        lhs.sourceUrl == rhs.sourceUrl
            && lhs.baseUrl == rhs.baseUrl
            && lhs.defaultStyle == rhs.defaultStyle
    }

    nonisolated func hash(into hasher: inout Hasher) {
        hasher.combine(sourceUrl)
        hasher.combine(baseUrl)
        hasher.combine(defaultStyle)
    }

    nonisolated init(
        sourceUrl: String?,
        baseUrl: String?,
        defaultStyle: String?,
        book: Book? = nil,
        chapter: Chapter? = nil
    ) {
        let trimmedSourceUrl = sourceUrl?.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedBaseUrl = baseUrl?.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedStyle = defaultStyle?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.sourceUrl = (trimmedSourceUrl?.isEmpty == false) ? trimmedSourceUrl : nil
        self.baseUrl = (trimmedBaseUrl?.isEmpty == false) ? trimmedBaseUrl : nil
        self.defaultStyle = (trimmedStyle?.isEmpty == false) ? trimmedStyle : nil
        self.book = book
        self.chapter = chapter
    }
}

nonisolated struct ReaderInlineImageFontMetrics: Sendable, Equatable, Hashable {
    let lineHeight: CGFloat
    let capHeight: CGFloat
    let pointSize: CGFloat

    nonisolated init(font: UIFont) {
        lineHeight = font.lineHeight
        capHeight = font.capHeight
        pointSize = font.pointSize
    }
}

nonisolated enum ReaderInlineImageSupport {
    private static let imgTagRegex = try! NSRegularExpression(pattern: #"<img\b[^>]*>"#, options: [.caseInsensitive])
    private static let placeholderCornerRadius: CGFloat = 14
    private static let parsedTagCache = UncheckedLockedState({
        let cache = NSCache<ParsedTagCacheKey, _SendableBox<ParsedTag>>()
        cache.countLimit = 512
        cache.totalCostLimit = 8 * 1024 * 1024
        return cache
    }())

    struct ParsedTag: Sendable {
        let tag: String
        var range: NSRange
        let source: String
        let styleToken: String?
        let widthToken: String?
        let referenceSize: CGSize?

        func descriptor(context: ReaderInlineImageContext?) -> ImageRequestDescriptor? {
            ImageRequestDescriptor(
                urlString: source, sourceUrl: context?.sourceUrl,
                baseUrl: context?.baseUrl,
                isCover: false,
                book: context?.book,
                chapter: context?.chapter
            )
        }
    }

    private final class ParsedTagCacheKey: NSObject {
        let tag: String
        private let cachedHash: Int

        init(tag: String) {
            self.tag = tag
            cachedHash = tag.hashValue
        }

        override var hash: Int { cachedHash }

        override func isEqual(_ object: Any?) -> Bool {
            guard let other = object as? ParsedTagCacheKey else { return false }
            return tag == other.tag
        }
    }

    private enum ResolvedStyle {
        case inlineText
        case inlineCompact
        case block(alignment: BlockAlignment, forceFullWidth: Bool)
    }

    private enum BlockAlignment {
        case leading
        case center
        case trailing
    }

    private struct LayoutMetrics {
        let attachmentSize: CGSize
        let drawRect: CGRect
        let baselineOffset: CGFloat
        let isBlock: Bool
    }

    static func imageTagCount(in text: String) -> Int {
        let nsText = text as NSString
        return imgTagRegex.numberOfMatches(in: text, range: NSRange(location: 0, length: nsText.length))
    }

    static func firstTagPreview(in text: String) -> String? {
        let nsText = text as NSString
        guard let match = imgTagRegex.firstMatch(in: text, range: NSRange(location: 0, length: nsText.length)) else {
            return nil
        }
        return logPreview(nsText.substring(with: match.range))
    }

    @concurrent
    private nonisolated static func parsedTagsConcurrent(in text: String) async -> [ParsedTag] {
        parsedTags(in: text)
    }

    @discardableResult
    static func prefetchImages(
        in text: String,
        context: ReaderInlineImageContext?,
        contentWidth: CGFloat? = nil,
        fontMetrics: ReaderInlineImageFontMetrics? = nil
    ) async -> Bool {
        guard text.localizedCaseInsensitiveContains("<img") else { return false }
        let parsedTags = await parsedTagsConcurrent(in: text)
        guard !parsedTags.isEmpty else { return false }

        Logger.debug(
            "[ReaderInlineImage] prefetch tags=\(parsedTags.count)",
            module: .reader
        )

        var seen = Set<String>()
        var loadedAny = false
        for parsedTag in parsedTags {
            guard !Task.isCancelled else { break }
            guard let descriptor = parsedTag.descriptor(context: context) else { continue }
            let preferredSize = preferredRenderSize(
                for: parsedTag,
                descriptor: descriptor,
                contentWidth: contentWidth,
                fontMetrics: fontMetrics,
                context: context
            )
            let requestIdentity = prefetchIdentity(for: descriptor, preferredSize: preferredSize)
                + "|style=\(parsedTag.styleToken ?? context?.defaultStyle ?? "")"
            guard seen.insert(requestIdentity).inserted else { continue }
            let image = await ImageCacheService.shared.downloadAndCache(for: descriptor, preferredSize: preferredSize)
            loadedAny = loadedAny || image != nil
            if let image, let contentWidth, let fontMetrics,
               ImageCacheService.isSVGDataUrl(descriptor.urlString) {
                let referenceSize = parsedTag.referenceSize ?? image.size
                let style = resolveStyle(for: parsedTag, referenceImageSize: referenceSize, context: context)
                let metrics = layoutMetrics(
                    for: parsedTag, referenceImageSize: referenceSize,
                    style: style, contentWidth: max(44, contentWidth), fontMetrics: fontMetrics
                )
                await BlockingIOExecutor.run {
                    _ = ImageCacheService.shared.svgAttachmentImage(
                        image, for: descriptor, canvasSize: metrics.attachmentSize, drawRect: metrics.drawRect
                    )
                }
            }
        }
        return loadedAny
    }

    static func containsUnloadedImages(in text: NSAttributedString) -> Bool {
        var missing = false
        text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: text.length)) { value, _, stop in
            if (value as? NSTextAttachment)?.readerInlineImageNeedsLoading == true {
                missing = true
                stop.pointee = true
            }
        }
        return missing
    }

    static func replaceImageTags(
        in attributedText: NSMutableAttributedString,
        contentWidth: CGFloat,
        font: UIFont,
        baseAttributes: [NSAttributedString.Key: Any],
        context: ReaderInlineImageContext?,
        forPagination: Bool = false
    ) {
        let parseStart = ReaderPerformanceTrace.now()
        let tags = parsedTags(in: attributedText.string)
        let parseEnd = ReaderPerformanceTrace.now()
        if ReaderPerformanceTrace.enabled, parseEnd - parseStart >= 0.004 {
            ReaderPerformanceTrace.log(
                "event=inline.image.parse from=\(ReaderPerformanceTrace.ms(parseStart)) to=\(ReaderPerformanceTrace.ms(parseEnd)) totalMs=\(ReaderPerformanceTrace.ms(parseEnd - parseStart)) tags=\(tags.count) main=\(Thread.isMainThread ? 1 : 0)"
            )
        }
        replaceImageTags(
            in: attributedText, parsedTags: tags,
            contentWidth: contentWidth, font: font, baseAttributes: baseAttributes,
            context: context, forPagination: forPagination
        )
    }

    static func replaceImageTags(
        in attributedText: NSMutableAttributedString,
        parsedTags: [ParsedTag],
        contentWidth: CGFloat,
        font: UIFont,
        baseAttributes: [NSAttributedString.Key: Any],
        context: ReaderInlineImageContext?,
        forPagination: Bool = false
    ) {
        guard !parsedTags.isEmpty else { return }

        let textColor = (baseAttributes[.foregroundColor] as? UIColor) ?? .secondaryLabel
        let originalText = attributedText.string as NSString
        let fontMetrics = ReaderInlineImageFontMetrics(font: font)
        let boundedContentWidth = max(44, contentWidth)

        for parsedTag in parsedTags.reversed() {
            let tagStart = ReaderPerformanceTrace.now()
            let descriptor = parsedTag.descriptor(context: context)
            let initialReferenceSize = parsedTag.referenceSize
            let initialStyle = resolveStyle(for: parsedTag, referenceImageSize: initialReferenceSize, context: context)
            let initialMetrics = layoutMetrics(
                for: parsedTag,
                referenceImageSize: initialReferenceSize,
                style: initialStyle,
                contentWidth: boundedContentWidth,
                fontMetrics: fontMetrics
            )
            let lookupStart = ReaderPerformanceTrace.now()
            let cachedImage = forPagination && initialReferenceSize != nil
                ? nil : descriptor.flatMap {
                    ImageCacheService.shared.cachedImageSync(for: $0, preferredSize: initialMetrics.drawRect.size)
                }
            let lookupEnd = ReaderPerformanceTrace.now()
            let resolvedReferenceSize = initialReferenceSize ?? cachedImage?.size
            let resolvedStyle = resolveStyle(for: parsedTag, referenceImageSize: resolvedReferenceSize, context: context)
            let metrics = layoutMetrics(
                for: parsedTag,
                referenceImageSize: resolvedReferenceSize,
                style: resolvedStyle,
                contentWidth: boundedContentWidth,
                fontMetrics: fontMetrics
            )

            let attachment = NSTextAttachment()
            attachment.readerInlineImageTag = parsedTag.tag
            attachment.readerInlineImageNeedsLoading = cachedImage == nil && descriptor != nil
            attachment.readerInlineImageIsBlock = metrics.isBlock
            let renderStart = ReaderPerformanceTrace.now()
            attachment.image = forPagination ? nil : renderImage(
                cachedImage,
                descriptor: descriptor,
                metrics: metrics,
                textColor: textColor
            )
            let renderEnd = ReaderPerformanceTrace.now()
            attachment.bounds = CGRect(
                x: 0,
                y: metrics.baselineOffset,
                width: metrics.attachmentSize.width,
                height: metrics.attachmentSize.height
            )

            let replaceRange = adjustedReplacementRange(
                for: parsedTag.range,
                in: originalText,
                isBlock: metrics.isBlock
            )
            var attachmentAttributes = baseAttributes
            attachmentAttributes[.attachment] = attachment
            attributedText.replaceCharacters(
                in: replaceRange,
                with: NSAttributedString(string: "\u{FFFC}", attributes: attachmentAttributes)
            )
            let tagEnd = ReaderPerformanceTrace.now()
            if ReaderPerformanceTrace.enabled, tagEnd - tagStart >= 0.004 {
                let lookup = lookupEnd - lookupStart
                let render = renderEnd - renderStart
                let other = max(0, tagEnd - tagStart - lookup - render)
                ReaderPerformanceTrace.log(
                    "event=inline.image.replace from=\(ReaderPerformanceTrace.ms(tagStart)) to=\(ReaderPerformanceTrace.ms(tagEnd)) totalMs=\(ReaderPerformanceTrace.ms(tagEnd - tagStart)) lookupMs=\(ReaderPerformanceTrace.ms(lookup)) renderMs=\(ReaderPerformanceTrace.ms(render)) otherMs=\(ReaderPerformanceTrace.ms(other)) cached=\(cachedImage == nil ? 0 : 1) imageType=\(descriptor.map { ImageCacheService.isSVGDataUrl($0.urlString) ? "svg" : "raster" } ?? "none") main=\(Thread.isMainThread ? 1 : 0)"
                )
            }
        }
    }

    static func normalizedText(from attributedText: NSAttributedString, paragraphCommentMarker: String) -> String {
        guard attributedText.length > 0 else { return "" }
        let nsText = attributedText.string as NSString
        var result = String()
        result.reserveCapacity(nsText.length)

        attributedText.enumerateAttributes(
            in: NSRange(location: 0, length: attributedText.length),
            options: []
        ) { attributes, range, _ in
            if let attachment = attributes[.attachment] as? NSTextAttachment {
                if let tag = attachment.readerInlineImageTag {
                    result.append(tag)
                } else if attachment.paragraphComment != nil {
                    result.append(paragraphCommentMarker)
                }
                return
            }

            result.append(nsText.substring(with: range))
        }

        return result.replacingOccurrences(of: ReaderTextLayout.paragraphIndentPlaceholder, with: ReaderTextLayout.paragraphIndentString)
    }

    static func plainVisibleText(from text: String) -> String {
        let nsText = text as NSString
        return imgTagRegex.stringByReplacingMatches(
            in: text,
            options: [],
            range: NSRange(location: 0, length: nsText.length),
            withTemplate: ""
        )
    }

    static func parsedTags(in text: String) -> [ParsedTag] {
        guard text.localizedCaseInsensitiveContains("<img") else { return [] }

        // Reuse complete tags as well as tags embedded in ordinary chapter content.
        let key = ParsedTagCacheKey(tag: text)
        if var cached = parsedTagCache.withValue({ $0.object(forKey: key)?.value }) {
            cached.range = NSRange(location: 0, length: (text as NSString).length)
            return [cached]
        }

        let scanned = CayImgTagParser.scanImgTags(in: text)
        guard !scanned.isEmpty else { return [] }

        return scanned.map { scannedTag in
            let tagKey = ParsedTagCacheKey(tag: scannedTag.rawTag)
            if var cached = parsedTagCache.withValue({ $0.object(forKey: tagKey)?.value }) {
                cached.range = scannedTag.range
                return cached
            }
            ReaderPerformanceTrace.recordSVGCache(.tagParse)
            let parsed = ParsedTag(
                tag: scannedTag.rawTag,
                range: scannedTag.range,
                source: scannedTag.effectiveFetchSource,
                styleToken: scannedTag.style,
                widthToken: scannedTag.width,
                referenceSize: ImageCacheService.svgIntrinsicSize(fromDataUrl: scannedTag.url)
            )
            parsedTagCache.withValue { $0.setObject(_SendableBox(parsed), forKey: tagKey, cost: scannedTag.rawTag.utf8.count * 2) }
            return parsed
        }
    }

    #if DEBUG
    static func clearParsedTagCache() {
        parsedTagCache.withValue { $0.removeAllObjects() }
    }
    #endif

    private static func resolveStyle(
        for parsedTag: ParsedTag,
        referenceImageSize: CGSize?,
        context: ReaderInlineImageContext?
    ) -> ResolvedStyle {
        let rawToken = (parsedTag.styleToken ?? context?.defaultStyle ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let imageSize = referenceImageSize ?? .zero

        if rawToken.isEmpty,
           imageSize.width > 0,
           imageSize.height > 0,
           imageSize.width <= 80,
           imageSize.height <= 80 {
            return .inlineText
        }

        switch rawToken {
        case "TEXT":
            return .inlineCompact
        case "text":
            return .inlineText
        case "left", "LEFT":
            return .block(alignment: .leading, forceFullWidth: false)
        case "right", "RIGHT":
            return .block(alignment: .trailing, forceFullWidth: false)
        case "full", "FULL", "single", "SINGLE":
            return .block(alignment: .center, forceFullWidth: true)
        default:
            return .block(alignment: .center, forceFullWidth: false)
        }
    }

    private static func styleIsCompact(_ style: ResolvedStyle) -> Bool {
        if case .inlineCompact = style { return true }
        return false
    }

    private static func layoutMetrics(
        for parsedTag: ParsedTag,
        referenceImageSize: CGSize?,
        style: ResolvedStyle,
        contentWidth: CGFloat,
        fontMetrics: ReaderInlineImageFontMetrics
    ) -> LayoutMetrics {
        let imageSize = referenceImageSize ?? .zero
        let aspectRatio: CGFloat = {
            guard imageSize.width > 0, imageSize.height > 0 else { return 0.75 }
            return max(0.1, imageSize.height / imageSize.width)
        }()

        switch style {
        case .inlineText, .inlineCompact:
            let width = min(contentWidth, fontMetrics.pointSize * (styleIsCompact(style) ? 1.5556 : 1))
            let height = width * aspectRatio
            let size = CGSize(width: ceil(width), height: ceil(height))
            return LayoutMetrics(
                attachmentSize: size,
                drawRect: CGRect(origin: .zero, size: size),
                baselineOffset: -(size.height - round(fontMetrics.capHeight)) / 2,
                isBlock: false
            )
        case let .block(alignment, forceFullWidth):
            let resolvedWidth = resolvedBlockWidth(
                widthToken: parsedTag.widthToken,
                imageSize: imageSize,
                contentWidth: contentWidth,
                forceFullWidth: forceFullWidth
            )
            let maxHeight = max(120, contentWidth * 1.6)
            let scale = min(1, maxHeight / max(1, resolvedWidth * aspectRatio))
            let drawWidth = resolvedWidth * scale
            let drawHeight = drawWidth * aspectRatio
            let canvasHeight = ceil(drawHeight + 8)
            let drawX: CGFloat
            switch alignment {
            case .leading:
                drawX = 0
            case .trailing:
                drawX = max(0, contentWidth - drawWidth)
            case .center:
                drawX = max(0, (contentWidth - drawWidth) / 2)
            }
            return LayoutMetrics(
                attachmentSize: CGSize(width: ceil(contentWidth), height: canvasHeight),
                drawRect: CGRect(x: floor(drawX), y: 4, width: ceil(drawWidth), height: ceil(drawHeight)),
                baselineOffset: 0,
                isBlock: true
            )
        }
    }

    private static func resolvedBlockWidth(
        widthToken: String?,
        imageSize: CGSize,
        contentWidth: CGFloat,
        forceFullWidth: Bool
    ) -> CGFloat {
        if let explicitWidth = explicitWidth(from: widthToken, contentWidth: contentWidth) {
            return explicitWidth
        }
        if forceFullWidth { return contentWidth }
        if imageSize.width > 0 {
            return min(contentWidth, max(80, imageSize.width))
        }
        return min(contentWidth, max(120, contentWidth * 0.72))
    }

    private static func explicitWidth(from widthToken: String?, contentWidth: CGFloat) -> CGFloat? {
        guard let widthToken = widthToken?.trimmingCharacters(in: .whitespacesAndNewlines), !widthToken.isEmpty else {
            return nil
        }
        if widthToken.hasSuffix("%") {
            let percentageText = String(widthToken.dropLast())
            guard let percentage = Double(percentageText) else { return nil }
            return min(contentWidth, max(24, contentWidth * CGFloat(percentage) / 100))
        }
        guard let absolute = Double(widthToken) else { return nil }
        return min(contentWidth, max(24, CGFloat(absolute)))
    }

    private static func preferredRenderSize(
        for parsedTag: ParsedTag,
        descriptor: ImageRequestDescriptor,
        contentWidth: CGFloat?,
        fontMetrics: ReaderInlineImageFontMetrics?,
        context: ReaderInlineImageContext?
    ) -> CGSize? {
        guard ImageCacheService.isSVGDataUrl(descriptor.urlString),
              let contentWidth,
              let fontMetrics else {
            return nil
        }

        let referenceSize = parsedTag.referenceSize
        let style = resolveStyle(for: parsedTag, referenceImageSize: referenceSize, context: context)
        let metrics = layoutMetrics(
            for: parsedTag,
            referenceImageSize: referenceSize,
            style: style,
            contentWidth: max(44, contentWidth),
            fontMetrics: fontMetrics
        )
        return metrics.drawRect.size
    }

    private static func prefetchIdentity(for descriptor: ImageRequestDescriptor, preferredSize: CGSize?) -> String {
        guard ImageCacheService.isSVGDataUrl(descriptor.urlString), let preferredSize else {
            return descriptor.cacheKeySeed
        }
        return "\(descriptor.cacheKeySeed)|svg=\(Int(ceil(max(1, preferredSize.width))))x\(Int(ceil(max(1, preferredSize.height))))"
    }

    private static func renderImage(
        _ image: UIImage?,
        descriptor: ImageRequestDescriptor?,
        metrics: LayoutMetrics,
        textColor: UIColor
    ) -> UIImage {
        if let image, let descriptor, ImageCacheService.isSVGDataUrl(descriptor.urlString) {
            return ImageCacheService.shared.svgAttachmentImage(
                image, for: descriptor, canvasSize: metrics.attachmentSize, drawRect: metrics.drawRect
            )
        }
        let renderer = UIGraphicsImageRenderer(size: metrics.attachmentSize)
        return renderer.image { _ in
            if let image {
                image.draw(in: metrics.drawRect)
                return
            }

            let placeholderRect = metrics.drawRect.insetBy(dx: 1, dy: 1)
            let placeholderPath = UIBezierPath(
                roundedRect: placeholderRect,
                cornerRadius: min(placeholderCornerRadius, placeholderRect.height / 4)
            )
            textColor.withAlphaComponent(0.08).setFill()
            placeholderPath.fill()
            textColor.withAlphaComponent(0.18).setStroke()
            placeholderPath.lineWidth = 1
            placeholderPath.stroke()

            let insetRect = placeholderRect.insetBy(dx: 10, dy: 10)
            if insetRect.width > 12, insetRect.height > 12 {
                let mountainPath = UIBezierPath()
                mountainPath.move(to: CGPoint(x: insetRect.minX, y: insetRect.maxY))
                mountainPath.addLine(to: CGPoint(x: insetRect.midX, y: insetRect.minY + insetRect.height * 0.46))
                mountainPath.addLine(to: CGPoint(x: insetRect.maxX, y: insetRect.maxY))
                textColor.withAlphaComponent(0.22).setStroke()
                mountainPath.lineWidth = max(1, min(2, insetRect.height / 18))
                mountainPath.stroke()

                let dotDiameter = min(insetRect.width, insetRect.height) * 0.16
                let dotRect = CGRect(x: insetRect.minX + 4, y: insetRect.minY + 2, width: dotDiameter, height: dotDiameter)
                let dotPath = UIBezierPath(ovalIn: dotRect)
                textColor.withAlphaComponent(0.22).setFill()
                dotPath.fill()
            }

        }
    }

    static func adjustedReplacementRange(for range: NSRange, in text: NSString, isBlock: Bool) -> NSRange {
        guard isBlock, range.location > 0 else { return range }

        var start = range.location
        while start > 0 {
            guard let scalar = UnicodeScalar(text.character(at: start - 1)) else { break }
            if scalar == "\u{3000}" || scalar == " " || scalar == "\t" {
                start -= 1
                continue
            }
            break
        }

        return NSRange(location: start, length: range.location + range.length - start)
    }

    private static func logPreview(_ value: String?, maxLength: Int = 180) -> String {
        guard let value, !value.isEmpty else { return "-" }
        let singleLine = value
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
        if singleLine.count <= maxLength { return singleLine }
        return String(singleLine.prefix(maxLength)) + "..."
    }
}

private enum ReaderInlineImageAttachmentKey {
    nonisolated(unsafe) static var tag: UInt8 = 0
    nonisolated(unsafe) static var needsLoading: UInt8 = 0
    nonisolated(unsafe) static var isBlock: UInt8 = 0
}

extension NSTextAttachment {
    nonisolated var readerInlineImageIsBlock: Bool {
        get { (objc_getAssociatedObject(self, &ReaderInlineImageAttachmentKey.isBlock) as? Bool) ?? false }
        set { objc_setAssociatedObject(self, &ReaderInlineImageAttachmentKey.isBlock, newValue, .OBJC_ASSOCIATION_RETAIN_NONATOMIC) }
    }

    nonisolated var readerInlineImageNeedsLoading: Bool {
        get { (objc_getAssociatedObject(self, &ReaderInlineImageAttachmentKey.needsLoading) as? Bool) ?? false }
        set { objc_setAssociatedObject(self, &ReaderInlineImageAttachmentKey.needsLoading, newValue, .OBJC_ASSOCIATION_RETAIN_NONATOMIC) }
    }

    nonisolated var readerInlineImageTag: String? {
        get { objc_getAssociatedObject(self, &ReaderInlineImageAttachmentKey.tag) as? String }
        set { objc_setAssociatedObject(self, &ReaderInlineImageAttachmentKey.tag, newValue, .OBJC_ASSOCIATION_RETAIN_NONATOMIC) }
    }
}

private enum CommentAttachmentKey {
    nonisolated(unsafe) static var comment: UInt8 = 0
}

extension NSTextAttachment {
    nonisolated var paragraphComment: ParagraphComment? {
        get { objc_getAssociatedObject(self, &CommentAttachmentKey.comment) as? ParagraphComment }
        set { objc_setAssociatedObject(self, &CommentAttachmentKey.comment, newValue, .OBJC_ASSOCIATION_RETAIN_NONATOMIC) }
    }
}
