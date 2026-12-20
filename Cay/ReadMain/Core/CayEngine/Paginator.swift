import UIKit





nonisolated enum ReaderMarkupAttributeKey {
    
    static let paragraph = NSAttributedString.Key("cay.markup.paragraph")
    
    static let paragraphStart = NSAttributedString.Key("cay.markup.paragraphStart")
    
    static let paragraphUTF16Length = NSAttributedString.Key("cay.markup.paragraphUTF16Length")
    
    static let bubbleParagraph = NSAttributedString.Key("cay.markup.bubbleParagraph")
}



nonisolated enum ReaderMarkupPalette {
    static func uiColor(_ hex: String, opacity: Double = 1) -> UIColor? {
        var text = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("#") { text.removeFirst() }
        guard text.count == 6 || text.count == 8 else { return nil }
        var value: UInt64 = 0
        guard Scanner(string: text).scanHexInt64(&value) else { return nil }
        let r, g, b, a: CGFloat
        if text.count == 8 {
            r = CGFloat((value >> 24) & 0xFF) / 255
            g = CGFloat((value >> 16) & 0xFF) / 255
            b = CGFloat((value >> 8) & 0xFF) / 255
            a = CGFloat(value & 0xFF) / 255
        } else {
            r = CGFloat((value >> 16) & 0xFF) / 255
            g = CGFloat((value >> 8) & 0xFF) / 255
            b = CGFloat(value & 0xFF) / 255
            a = 1
        }
        return UIColor(red: r, green: g, blue: b, alpha: a * CGFloat(min(max(opacity, 0), 1)))
    }
}



nonisolated final class PaginatedChapter {
    let chapterIndex: Int
    let title: String
    let storage: NSTextStorage
    let layoutManager: NSLayoutManager
    let containers: [NSTextContainer]
    let ranges: [NSRange]
    
    
    let paragraphRanges: [NSRange]

    init(chapterIndex: Int, title: String, storage: NSTextStorage,
         layoutManager: NSLayoutManager, containers: [NSTextContainer], ranges: [NSRange],
         paragraphRanges: [NSRange] = []) {
        self.chapterIndex = chapterIndex
        self.title = title
        self.storage = storage
        self.layoutManager = layoutManager
        self.containers = containers
        self.ranges = ranges
        self.paragraphRanges = paragraphRanges
    }

    var pageCount: Int { max(containers.count, 1) }

    
    func plainText(at index: Int) -> String {
        guard ranges.indices.contains(index) else { return "" }
        let range = ranges[index]
        return (storage.string as NSString).substring(with: charRange(forGlyphRange: range))
    }

    private func charRange(forGlyphRange glyphRange: NSRange) -> NSRange {
        layoutManager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)
    }
}

nonisolated enum Paginator {

    
    struct BodyInset {
        var top: CGFloat
        var bottom: CGFloat
        var left: CGFloat
        var right: CGFloat
    }

    static func bodyInsets(in bounds: CGSize,
                           insets: UIEdgeInsets,
                           settings: ReaderSettings,
                           hasHeader: Bool,
                           hasFooter: Bool) -> BodyInset {
        
        
        let unit = max(settings.fontSize + settings.letterSpacing, 1)
        let leftMargin = CGFloat(settings.marginLeft)
        let rightMargin = CGFloat(settings.marginRight)
        let available = max(bounds.width - leftMargin - rightMargin, unit)
        let columns = max(1, floor(available / unit))
        let used = min(columns * unit, max(bounds.width - leftMargin - rightMargin, unit))
        let slack = max(available - used, 0) / 2

        if settings.fullScreenDisplay {
            return BodyInset(top: insets.top, bottom: insets.bottom,
                             left: leftMargin + slack, right: rightMargin + slack)
        }
        return BodyInset(top: insets.top + CGFloat(settings.marginTop) + (hasHeader ? 20 : 0),
                         bottom: insets.bottom + CGFloat(settings.marginBottom) + (hasFooter ? 18 : 0),
                         left: leftMargin + slack,
                         right: rightMargin + slack)
    }

    
    static func bodyRect(in bounds: CGRect,
                         insets: UIEdgeInsets,
                         settings: ReaderSettings,
                         hasHeader: Bool,
                         hasFooter: Bool) -> CGRect {
        let edge = bodyInsets(in: bounds.size, insets: insets,
                              settings: settings,
                              hasHeader: hasHeader, hasFooter: hasFooter)
        return CGRect(x: edge.left,
                      y: edge.top,
                      width: max(bounds.width - edge.left - edge.right, 80),
                      height: max(bounds.height - edge.top - edge.bottom, 80))
    }

    static func bodySize(in bounds: CGSize,
                         insets: UIEdgeInsets,
                         settings: ReaderSettings,
                         hasHeader: Bool,
                         hasFooter: Bool) -> CGSize {
        let rect = bodyRect(in: CGRect(origin: .zero, size: bounds),
                            insets: insets, settings: settings,
                            hasHeader: hasHeader, hasFooter: hasFooter)
        return rect.size
    }

    
    
    static func paginate(chapterIndex: Int,
                         title: String,
                         paragraphs: [Paragraph],
                         images: [Int: UIImage],
                         settings: ReaderSettings,
                         theme: CayReaderTheme,
                         font: UIFont,
                         pageSize: CGSize,
                         markup: ReaderMarkupContext? = nil) -> PaginatedChapter {

        let (attributed, paragraphRanges) = buildAttributed(title: title,
                                                            paragraphs: paragraphs,
                                                            images: images,
                                                            settings: settings,
                                                            theme: theme,
                                                            font: font,
                                                            maxImageWidth: pageSize.width,
                                                            pageHeight: pageSize.height,
                                                            markup: markup)

        let storage = NSTextStorage(attributedString: attributed)
        
        applyHighlights(to: storage, context: markup, theme: theme, paragraphRanges: paragraphRanges)
        let layoutManager = NSLayoutManager()
        layoutManager.usesFontLeading = true
        storage.addLayoutManager(layoutManager)

        var containers: [NSTextContainer] = []
        var ranges: [NSRange] = []
        var guardCount = 0
        
        
        let maxPages = 4000

        while guardCount < maxPages {
            guardCount += 1
            let container = NSTextContainer(size: pageSize)
            container.lineFragmentPadding = 0
            container.maximumNumberOfLines = 0
            container.lineBreakMode = .byWordWrapping
            layoutManager.addTextContainer(container)
            layoutManager.ensureLayout(for: container)
            let glyphRange = layoutManager.glyphRange(for: container)

            if glyphRange.length == 0 {
                
                let emptyIndex = layoutManager.textContainers.count - 1
                if emptyIndex >= 0 {
                    layoutManager.removeTextContainer(at: emptyIndex)
                }
                break
            }

            containers.append(container)
            ranges.append(glyphRange)

            if NSMaxRange(glyphRange) >= layoutManager.numberOfGlyphs { break }
        }

        if containers.isEmpty {
            
            let container = NSTextContainer(size: pageSize)
            container.lineFragmentPadding = 0
            layoutManager.addTextContainer(container)
            layoutManager.ensureLayout(for: container)
            containers = [container]
            ranges = [NSRange(location: 0, length: 0)]
        }

        
        if guardCount >= maxPages, let last = ranges.last,
           NSMaxRange(last) < layoutManager.numberOfGlyphs {
            CayLog.error("pager", """
            章节「\(title)」排版达到 \(maxPages) 页上限，剩余 \
            \(layoutManager.numberOfGlyphs - NSMaxRange(last)) 个字形未排入。
            通常是正文把整本书塞进了一章，建议检查书源正文规则。
            """)
        }

        return PaginatedChapter(chapterIndex: chapterIndex,
                                title: title,
                                storage: storage,
                                layoutManager: layoutManager,
                                containers: containers,
                                ranges: ranges,
                                paragraphRanges: paragraphRanges)
    }

    

    
    private static func buildAttributed(title: String,
                                        paragraphs: [Paragraph],
                                        images: [Int: UIImage],
                                        settings: ReaderSettings,
                                        theme: CayReaderTheme,
                                        font: UIFont,
                                        maxImageWidth: CGFloat,
                                        pageHeight: CGFloat,
                                        markup: ReaderMarkupContext? = nil) -> (NSAttributedString, [NSRange]) {

        let result = NSMutableAttributedString()
        let color = theme.uiTextColor

        
        if settings.showTitle, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let titleFont = titleFont(of: font, size: settings.fontSize * settings.titleScale)
            let style = NSMutableParagraphStyle()
            style.alignment = settings.titleCentered ? .center : .natural
            style.lineSpacing = 3
            
            style.paragraphSpacingBefore = round(settings.paragraphSpacing * 0.5)
            style.paragraphSpacing = settings.paragraphSpacing + 12
            style.lineBreakMode = .byWordWrapping
            let attrs: [NSAttributedString.Key: Any] = [
                .font: titleFont,
                .foregroundColor: color,
                .paragraphStyle: style,
                .kern: settings.letterSpacing
            ]
            result.append(NSAttributedString(string: title, attributes: attrs))
            result.append(NSAttributedString(string: "\n", attributes: attrs))
        }

        
        
        
        
        var effectiveLineSpacing = settings.lineSpacing
        if settings.verticalJustify {
            let bodyHeight = max(pageHeight, 1)
            var spacing = settings.lineSpacing
            for _ in 0..<2 {
                let lineHeight = font.lineHeight + spacing
                let lines = max(2, Int(floor(bodyHeight / max(lineHeight, 1))))
                let ideal = (bodyHeight - CGFloat(lines) * font.lineHeight) / CGFloat(max(lines - 1, 1))
                spacing = min(max(ideal, settings.lineSpacing), settings.lineSpacing + 18)
            }
            effectiveLineSpacing = spacing
        }

        let bodyStyle = NSMutableParagraphStyle()
        bodyStyle.lineSpacing = effectiveLineSpacing
        bodyStyle.paragraphSpacing = settings.paragraphSpacing + CGFloat(settings.paragraphBlankLines) * font.lineHeight
        switch settings.textAlignment {
        case 1: bodyStyle.alignment = .justified
        case 2: bodyStyle.alignment = .center
        default: bodyStyle.alignment = settings.fullJustify ? .justified : .natural
        }
        bodyStyle.firstLineHeadIndent = settings.indent * settings.fontSize
        bodyStyle.headIndent = 0
        bodyStyle.tailIndent = 0
        bodyStyle.lineBreakMode = .byWordWrapping
        bodyStyle.hyphenationFactor = 0

        var bodyAttrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: bodyStyle,
            .kern: settings.letterSpacing
        ]
        if settings.underlineEnabled {
            var style = NSUnderlineStyle.single
            if settings.underlineStyle == 1 { style = NSUnderlineStyle.double }
            if settings.underlineStyle == 3 { style = [.single, .patternDash] }
            if settings.underlineStyle == 4 { style = [.single, .patternDot] }
            if settings.underlineWidth >= 2.5 { style.insert(.thick) }
            if settings.underlineMode == 1 { style.insert(.byWord) }
            bodyAttrs[.underlineStyle] = style.rawValue
            if settings.underlineIndependentColor,
               let underline = ReaderMarkupPalette.uiColor(settings.underlineColor) {
                bodyAttrs[.underlineColor] = underline
            }
            if settings.underlineGap > 0 {
                bodyAttrs[.baselineOffset] = CGFloat(settings.underlineGap)
            }
        }

        var paragraphRanges: [NSRange] = []
        paragraphRanges.reserveCapacity(paragraphs.count)

        for (offset, paragraph) in paragraphs.enumerated() {
            let base = result.length

            if let imageURL = paragraph.image, let image = images[paragraph.id] {
                _ = imageURL
                let imageStyle = NSMutableParagraphStyle()
                imageStyle.alignment = .center
                imageStyle.paragraphSpacing = settings.paragraphSpacing
                imageStyle.lineSpacing = 0
                let attachment = NSTextAttachment()
                attachment.image = image
                let width = min(maxImageWidth, image.size.width)
                let ratio = width / max(image.size.width, 1)
                var height = image.size.height * ratio
                height = min(height, 420)
                attachment.bounds = CGRect(x: 0, y: 0, width: width, height: height)
                let attachmentString = NSMutableAttributedString(attachment: attachment)
                attachmentString.addAttributes([
                    .paragraphStyle: imageStyle,
                    .foregroundColor: color
                ], range: NSRange(location: 0, length: attachmentString.length))
                result.append(attachmentString)
                
                paragraphRanges.append(NSRange(location: base, length: 0))
                result.append(NSAttributedString(string: "\n", attributes: bodyAttrs))
            } else {
                let text = paragraph.text ?? ""
                if text.isEmpty && !paragraph.isImage {
                    paragraphRanges.append(NSRange(location: base, length: 0))
                    continue
                }

                let display = paragraph.isImage ? "［图片未加载］" : trimmedIndent(text)
                let utf16Length = (display as NSString).length
                let paraRange = NSRange(location: base, length: utf16Length)
                let isSeparator = settings.separatorLineCentered && Self.isSeparatorLine(display)
                let isChapterFirst = offset == 0

                var paraStyle = NSMutableParagraphStyle()
                paraStyle.lineSpacing = effectiveLineSpacing
                paraStyle.paragraphSpacing = settings.paragraphSpacing
                    + CGFloat(settings.paragraphBlankLines) * font.lineHeight
                switch settings.textAlignment {
                case 1: paraStyle.alignment = .justified
                case 2: paraStyle.alignment = .center
                default: paraStyle.alignment = settings.fullJustify ? .justified : .natural
                }
                if isSeparator {
                    paraStyle.alignment = .center
                }
                paraStyle.firstLineHeadIndent = settings.indent * settings.fontSize
                if isChapterFirst && settings.chapterFirstNoIndent {
                    paraStyle.firstLineHeadIndent = 0
                }
                paraStyle.headIndent = 0
                paraStyle.tailIndent = 0
                paraStyle.lineBreakMode = .byWordWrapping
                paraStyle.hyphenationFactor = 0

                var paraAttrs = bodyAttrs
                paraAttrs[.paragraphStyle] = paraStyle
                if isSeparator {
                    paraAttrs[.foregroundColor] = color.withAlphaComponent(0.55)
                }

                result.append(NSAttributedString(string: display, attributes: paraAttrs))
                if isChapterFirst && settings.chapterDropCap, utf16Length > 0 {
                    applyDropCap(to: result, length: utf16Length, base: base,
                                 font: font, settings: settings, theme: theme)
                }
                if utf16Length > 0 {


                    result.addAttributes([
                        ReaderMarkupAttributeKey.paragraph: offset,
                        ReaderMarkupAttributeKey.paragraphStart: base,
                        ReaderMarkupAttributeKey.paragraphUTF16Length: utf16Length
                    ], range: paraRange)
                }
                paragraphRanges.append(paraRange)


                if let markup, let count = markup.commentCounts[offset], count > 0,
                   let bubbleStyle = markup.bubble {
                    result.append(bubbleAttachment(count: count,
                                                   paragraphIndex: offset,
                                                   style: bubbleStyle,
                                                   isDark: theme.isDark,
                                                   font: font,
                                                   paragraphStyle: paraStyle,
                                                   foreground: color))
                }


                if offset < paragraphs.count - 1 {
                    result.append(NSAttributedString(string: "\n", attributes: bodyAttrs))
                }
            }
        }

        return (result, paragraphRanges)
    }

    static func isSeparatorLine(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return false }
        let marks: Set<Character> = ["*", "＊", "-", "—", "－", "_", "＿", "~", "～", "·", "•", "─", "═", "﹏", "="]
        return trimmed.allSatisfy { marks.contains($0) }
    }

    private static func applyDropCap(to storage: NSMutableAttributedString,
                                     length: Int, base: Int, font: UIFont,
                                     settings: ReaderSettings, theme: CayReaderTheme) {
        let text = storage.string as NSString
        guard base < text.length else { return }
        let capSize = settings.fontSize * 2
        let capFont = UIFont(descriptor: font.fontDescriptor, size: capSize)
        let range = NSRange(location: base, length: 1)
        storage.addAttributes([
            .font: capFont,
            .foregroundColor: theme.uiTextColor,
            .baselineOffset: capSize * 0.72
        ], range: range)
    }

    
    private static func trimmedIndent(_ text: String) -> String {
        var value = Substring(text)
        while let first = value.first, first == " " || first == "\u{3000}" || first == "\t" || first == "\u{00A0}" {
            value = value.dropFirst()
        }
        return String(value)
    }

    private static func titleFont(of font: UIFont, size: CGFloat) -> UIFont {
        let point = round(size)
        
        if font.fontName.hasPrefix(".") || font.familyName.hasPrefix(".SF") || font.familyName == "System Font" {
            return UIFont.systemFont(ofSize: point, weight: .semibold)
        }
        var descriptor = font.fontDescriptor
        if let bolded = descriptor.withSymbolicTraits(.traitBold) {
            descriptor = bolded
        }
        return UIFont(descriptor: descriptor, size: point)
    }

    

    
    
    
    
    static func applyHighlights(to storage: NSTextStorage,
                                context: ReaderMarkupContext?,
                                theme: CayReaderTheme,
                                paragraphRanges: [NSRange]) {
        guard let context, !context.highlights.isEmpty || !context.autoRules.isEmpty else { return }
        let dark = theme.isDark
        storage.beginEditing()
        defer { storage.endEditing() }
        
        applyAutoRules(to: storage, context: context, dark: dark, paragraphRanges: paragraphRanges)
        for r in context.highlights {
            guard paragraphRanges.indices.contains(r.paragraphIndex) else {
                CayLog.warn("markup", "高亮 \(r.id) 段号 \(r.paragraphIndex) 没有对应段落，已跳过")
                continue
            }
            let para = paragraphRanges[r.paragraphIndex]
            let local: NSRange
            do {
                local = try r.nsRange(paragraphUTF16Length: para.length)
            } catch {
                CayLog.warn("markup", "高亮 \(r.id) 区间非法：\(error.localizedDescription)，已跳过")
                continue
            }
            guard let style = context.style(for: r.styleId) else {
                CayLog.warn("markup", "高亮 \(r.id) 引用的样式 \(r.styleId) 不存在，已跳过")
                continue
            }
            let paint = dark ? style.dark : style.light
            var attrs: [NSAttributedString.Key: Any] = [:]
            if let hex = paint.backgroundHex,
               let c = ReaderMarkupPalette.uiColor(hex, opacity: paint.opacity) {
                attrs[.backgroundColor] = c
            }
            if let hex = paint.foregroundHex,
               let c = ReaderMarkupPalette.uiColor(hex, opacity: paint.opacity) {
                attrs[.foregroundColor] = c
            }
            if paint.underline { attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue }
            if paint.strikeThrough { attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            guard !attrs.isEmpty else {
                CayLog.warn("markup", "高亮 \(r.id) 的样式 \(r.styleId) 没有任何可见效果，已跳过")
                continue
            }
            storage.addAttributes(attrs, range: NSRange(location: para.location + local.location,
                                                        length: local.length))
        }
    }

    

    
    private static func paintAttributes(_ paint: HighlightPaint) -> [NSAttributedString.Key: Any] {
        var attrs: [NSAttributedString.Key: Any] = [:]
        if let hex = paint.backgroundHex,
           let c = ReaderMarkupPalette.uiColor(hex, opacity: paint.opacity) {
            attrs[.backgroundColor] = c
        }
        if let hex = paint.foregroundHex,
           let c = ReaderMarkupPalette.uiColor(hex, opacity: paint.opacity) {
            attrs[.foregroundColor] = c
        }
        if paint.underline { attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        if paint.strikeThrough { attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        return attrs
    }

    
    
    private static func applyAutoRules(to storage: NSTextStorage,
                                       context: ReaderMarkupContext,
                                       dark: Bool,
                                       paragraphRanges: [NSRange]) {
        guard !context.autoRules.isEmpty else { return }
        let whole = storage.string as NSString
        var paragraphs: [String] = []
        paragraphs.reserveCapacity(paragraphRanges.count)
        for pr in paragraphRanges {
            if pr.length > 0, NSMaxRange(pr) <= whole.length {
                paragraphs.append(whole.substring(with: pr))
            } else {
                paragraphs.append("")
            }
        }
        let store = CayHighlightRuleStore.shared
        let result = CayHighlightMatcher.match(rules: context.autoRules,
                                               paragraphs: paragraphs,
                                               cache: { store.regex(for: $0) })
        store.markTripped(result.tripped)
        for hit in result.hits {
            guard paragraphRanges.indices.contains(hit.paragraph) else { continue }
            guard let style = context.style(for: hit.styleId) else { continue }
            let attrs = paintAttributes(dark ? style.dark : style.light)
            guard !attrs.isEmpty else { continue }
            let para = paragraphRanges[hit.paragraph]
            guard hit.location >= 0, hit.length > 0, hit.location + hit.length <= para.length else { continue }
            storage.addAttributes(attrs, range: NSRange(location: para.location + hit.location, length: hit.length))
        }
    }

    

    
    
    private static func bubbleAttachment(count: Int,
                                         paragraphIndex: Int,
                                         style: CayCommentBubbleStyle,
                                         isDark: Bool,
                                         font: UIFont,
                                         paragraphStyle: NSParagraphStyle,
                                         foreground: UIColor) -> NSAttributedString {
        let width = CGFloat(max(style.width, 1))
        let height = CGFloat(max(style.height, 1))
        let margin = CGFloat(max(style.marginX, 0))
        let size = CGSize(width: width + margin * 2, height: height)
        let tintHex = isDark ? ReaderCardSpec.cardTintDarkHex : ReaderCardSpec.cardTintLightHex
        let lineHex = isDark ? ReaderCardSpec.cardLineDarkHex : ReaderCardSpec.cardLineLightHex
        let countColor = ReaderMarkupPalette.uiColor(style.countColorHex)
            ?? ReaderMarkupPalette.uiColor(ReaderCardSpec.bubbleCountColorHex)
            ?? UIColor.systemGray
        let countFont = UIFont.systemFont(ofSize: CGFloat(style.countFontSize), weight: .medium)

        let renderer = UIGraphicsImageRenderer(size: size)
        let image = renderer.image { _ in
            let bubbleRect = CGRect(x: margin, y: 1, width: width, height: height - 2)
            let path = UIBezierPath(roundedRect: bubbleRect,
                                    cornerRadius: min((height - 2) / 2, CGFloat(6)))
            (ReaderMarkupPalette.uiColor(tintHex) ?? UIColor.clear).setFill()
            path.fill()
            (ReaderMarkupPalette.uiColor(lineHex) ?? UIColor.separator).setStroke()
            path.lineWidth = 0.8
            path.stroke()
            
            let tail = UIBezierPath()
            tail.move(to: CGPoint(x: margin + 5, y: bubbleRect.maxY - 1))
            tail.addLine(to: CGPoint(x: margin + 5, y: bubbleRect.maxY + 2))
            tail.addLine(to: CGPoint(x: margin + 10, y: bubbleRect.maxY - 1))
            tail.close()
            (ReaderMarkupPalette.uiColor(tintHex) ?? UIColor.clear).setFill()
            tail.fill()

            let label = count > 999 ? "999+" : "\(count)"
            let attrs: [NSAttributedString.Key: Any] = [.font: countFont, .foregroundColor: countColor]
            let textSize = (label as NSString).size(withAttributes: attrs)
            let center = CGPoint(x: bubbleRect.midX + CGFloat(style.countX),
                                 y: bubbleRect.midY + CGFloat(style.countY))
            (label as NSString).draw(at: CGPoint(x: center.x - textSize.width / 2,
                                                 y: center.y - textSize.height / 2),
                                     withAttributes: attrs)
        }

        let attachment = NSTextAttachment()
        attachment.image = image
        attachment.bounds = CGRect(x: 0, y: CGFloat(style.yOffset),
                                   width: size.width, height: size.height)
        let string = NSMutableAttributedString(attachment: attachment)
        string.addAttributes([
            ReaderMarkupAttributeKey.bubbleParagraph: paragraphIndex,
            .font: font,
            .paragraphStyle: paragraphStyle,
            .foregroundColor: foreground
        ], range: NSRange(location: 0, length: string.length))
        return string
    }
}
