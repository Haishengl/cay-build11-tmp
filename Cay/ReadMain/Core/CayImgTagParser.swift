import Foundation
import UIKit
import WebKit

/// Brand-new character-by-character state-machine parser for Cay `<img ...>` tags,
/// inline `UrlOption` JSON (`url,{"click":"...","headers":{...}}`), HTML entity decoding,
/// render-time paragraph-comment bubble derivation, and legacy `\u{200B}` cache rehydration.
nonisolated enum CayImgTagParser {
    static let paragraphCommentMarker = "\u{200B}"

    struct InlineImageOption: Sendable, Equatable {
        let url: String
        let style: String?
        let width: String?
        let height: String?
        let click: String?
        let hasRequestOptions: Bool
    }

    struct ParsedImgTag: Sendable, Equatable {
        let rawTag: String
        let range: NSRange
        let rawSource: String
        let url: String
        let style: String?
        let width: String?
        let height: String?
        let click: String?
        let alt: String?
        let hasRequestOptions: Bool

        var effectiveFetchSource: String {
            hasRequestOptions ? rawSource : url
        }
    }

    private static let layoutAndActionOptionKeys: Set<String> = [
        "style", "width", "height", "click"
    ]

    // MARK: - HTML Entity Decoding

    private static let namedEntities: [String: String] = [
        "amp": "&",
        "lt": "<",
        "gt": ">",
        "quot": "\"",
        "apos": "'",
        "nbsp": "\u{00A0}",
        "#39": "'"
    ]

    /// Decodes standard HTML named entities (`&amp;`, `&lt;`, `&gt;`, `&quot;`, `&apos;`, `&nbsp;`)
    /// plus decimal (`&#123;`) and hexadecimal (`&#x7B;`) numeric character references.
    static func decodeHtmlEntities(_ input: String) -> String {
        guard input.contains("&") else { return input }
        var result = String()
        result.reserveCapacity(input.count)
        var i = input.startIndex
        let end = input.endIndex

        while i < end {
            if input[i] == "&",
               let semi = input[i..<end].firstIndex(of: ";"),
               input.distance(from: i, to: semi) <= 12 {
                let entityStart = input.index(after: i)
                let body = String(input[entityStart..<semi])
                if let decoded = decodeSingleEntity(body) {
                    result.append(decoded)
                    i = input.index(after: semi)
                    continue
                }
            }
            result.append(input[i])
            i = input.index(after: i)
        }
        return result
    }

    private static func decodeSingleEntity(_ body: String) -> String? {
        guard !body.isEmpty else { return nil }
        if body.hasPrefix("#") {
            let digits = body.dropFirst()
            let codePoint: UInt32?
            if digits.hasPrefix("x") || digits.hasPrefix("X") {
                codePoint = UInt32(digits.dropFirst(), radix: 16)
            } else {
                codePoint = UInt32(digits, radix: 10)
            }
            if let cp = codePoint, let scalar = UnicodeScalar(cp) {
                return String(scalar)
            }
            return nil
        }
        return namedEntities[body.lowercased()]
    }

    static func escapeHtmlAttribute(_ value: String) -> String {
        var out = String()
        out.reserveCapacity(value.count)
        for ch in value {
            switch ch {
            case "&": out.append("&amp;")
            case "\"": out.append("&quot;")
            case "<": out.append("&lt;")
            case ">": out.append("&gt;")
            default: out.append(ch)
            }
        }
        return out
    }

    // MARK: - State-Machine `<img ...>` Scanner

    /// Scans all `<img ...>` tags using a character-by-character state machine that correctly
    /// tracks quotes, backslash escapes, and nested Cay `UrlOption` JSON (`url,{"click":"..."}`)
    /// so unescaped quotes or `>` inside JSON values never break tag boundaries.
    static func scanImgTags(in text: String) -> [ParsedImgTag] {
        guard text.localizedCaseInsensitiveContains("<img") else { return [] }
        let scalars = Array(text.unicodeScalars)
        let count = scalars.count
        var utf16Offsets = [Int](repeating: 0, count: count + 1)
        var acc = 0
        for idx in 0..<count {
            utf16Offsets[idx] = acc
            acc += scalars[idx].utf16.count
        }
        utf16Offsets[count] = acc

        var results: [ParsedImgTag] = []
        var i = 0

        while i < count {
            guard scalars[i] == "<", isImgTagStart(scalars, at: i) else {
                i += 1
                continue
            }
            let tagStart = i
            var cursor = i + 4 // skip "<img"
            var attributes: [(name: String, value: String)] = []
            var tagEnd = -1

            while cursor < count {
                // Skip whitespace
                while cursor < count && isAsciiWhitespace(scalars[cursor]) {
                    cursor += 1
                }
                guard cursor < count else { break }

                if scalars[cursor] == ">" {
                    tagEnd = cursor + 1
                    break
                }
                if scalars[cursor] == "/" {
                    if cursor + 1 < count && scalars[cursor + 1] == ">" {
                        tagEnd = cursor + 2
                        break
                    }
                    cursor += 1
                    continue
                }

                // Read attribute name
                let nameStart = cursor
                while cursor < count && !isAttrNameTerminator(scalars[cursor]) {
                    cursor += 1
                }
                if cursor == nameStart {
                    cursor += 1
                    continue
                }
                let attrName = stringFromScalars(scalars, nameStart..<cursor).lowercased()

                while cursor < count && isAsciiWhitespace(scalars[cursor]) {
                    cursor += 1
                }

                var attrValue = ""
                if cursor < count && scalars[cursor] == "=" {
                    cursor += 1
                    while cursor < count && isAsciiWhitespace(scalars[cursor]) {
                        cursor += 1
                    }
                    if cursor < count && (scalars[cursor] == "\"" || scalars[cursor] == "'") {
                        let quote = scalars[cursor]
                        cursor += 1
                        let (val, nextCursor) = readQuotedAttributeValue(scalars, from: cursor, quote: quote)
                        attrValue = val
                        cursor = nextCursor
                    } else {
                        let valStart = cursor
                        while cursor < count && !isAsciiWhitespace(scalars[cursor]) && scalars[cursor] != ">" {
                            cursor += 1
                        }
                        attrValue = stringFromScalars(scalars, valStart..<cursor)
                    }
                }
                attributes.append((attrName, attrValue))
            }

            if tagEnd < 0 {
                // Unterminated tag: advance past "<img" and continue scanning
                i = tagStart + 4
                continue
            }

            let rawTag = stringFromScalars(scalars, tagStart..<tagEnd)
            let nsRange = NSRange(
                location: utf16Offsets[tagStart],
                length: utf16Offsets[tagEnd] - utf16Offsets[tagStart]
            )
            if let parsed = buildParsedImgTag(rawTag: rawTag, range: nsRange, attributes: attributes) {
                results.append(parsed)
            }
            i = tagEnd
        }

        return results
    }

    private static func isImgTagStart(_ scalars: [UnicodeScalar], at idx: Int) -> Bool {
        guard idx + 4 < scalars.count else { return false }
        let c1 = scalars[idx + 1].value
        let c2 = scalars[idx + 2].value
        let c3 = scalars[idx + 3].value
        let isImg = (c1 == 0x69 || c1 == 0x49) // i/I
            && (c2 == 0x6D || c2 == 0x4D)      // m/M
            && (c3 == 0x67 || c3 == 0x47)      // g/G
        guard isImg else { return false }
        let next = scalars[idx + 4]
        return isAsciiWhitespace(next) || next == "/" || next == ">"
    }

    private static func isAsciiWhitespace(_ scalar: UnicodeScalar) -> Bool {
        scalar == " " || scalar == "\t" || scalar == "\n" || scalar == "\r" || scalar == "\u{000C}"
    }

    private static func isAttrNameTerminator(_ scalar: UnicodeScalar) -> Bool {
        isAsciiWhitespace(scalar) || scalar == "=" || scalar == ">" || scalar == "/"
    }

    private static func stringFromScalars(_ scalars: [UnicodeScalar], _ range: Range<Int>) -> String {
        var view = String.UnicodeScalarView()
        view.reserveCapacity(range.count)
        for idx in range {
            view.append(scalars[idx])
        }
        return String(view)
    }

    /// Reads a quoted HTML attribute value, tracking Cay's embedded `,{"...":...}` JSON option
    /// blocks so unescaped quotes or `>` inside JSON strings do not prematurely end the attribute.
    private static func readQuotedAttributeValue(
        _ scalars: [UnicodeScalar],
        from start: Int,
        quote: UnicodeScalar
    ) -> (value: String, nextCursor: Int) {
        let count = scalars.count
        var cursor = start
        var inOptionJson = false
        var braceDepth = 0
        var inJsonString = false
        var jsonStringQuote: UnicodeScalar = "\""
        var jsonEscaped = false

        while cursor < count {
            let ch = scalars[cursor]
            if !inOptionJson {
                if ch == "," {
                    var lookahead = cursor + 1
                    while lookahead < count && isAsciiWhitespace(scalars[lookahead]) {
                        lookahead += 1
                    }
                    if lookahead < count && scalars[lookahead] == "{" {
                        inOptionJson = true
                        braceDepth = 1
                        inJsonString = false
                        jsonEscaped = false
                        cursor = lookahead + 1
                        continue
                    }
                } else if ch == quote {
                    let value = stringFromScalars(scalars, start..<cursor)
                    return (value, cursor + 1)
                }
                cursor += 1
            } else {
                if inJsonString {
                    if jsonEscaped {
                        jsonEscaped = false
                    } else if ch == "\\" {
                        jsonEscaped = true
                    } else if ch == jsonStringQuote {
                        inJsonString = false
                    }
                } else {
                    if ch == "\"" || ch == "'" {
                        inJsonString = true
                        jsonStringQuote = ch
                        jsonEscaped = false
                    } else if ch == "{" {
                        braceDepth += 1
                    } else if ch == "}" {
                        braceDepth -= 1
                        if braceDepth <= 0 {
                            inOptionJson = false
                            braceDepth = 0
                        }
                    }
                }
                cursor += 1
            }
        }

        // Unclosed quote fallback: recover up to the first matching quote or `>`
        var fallback = start
        while fallback < count && scalars[fallback] != quote && scalars[fallback] != ">" {
            fallback += 1
        }
        let value = stringFromScalars(scalars, start..<fallback)
        let next = (fallback < count && scalars[fallback] == quote) ? fallback + 1 : fallback
        return (value, next)
    }

    private static func buildParsedImgTag(
        rawTag: String,
        range: NSRange,
        attributes: [(name: String, value: String)]
    ) -> ParsedImgTag? {
        func attr(_ names: [String]) -> String? {
            for target in names {
                if let match = attributes.first(where: { $0.name == target && !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
                    return match.value
                }
            }
            return nil
        }

        guard let rawAttrSrc = attr(["src", "data-src", "data-original", "data-url"]) else {
            return nil
        }
        let decodedSource = decodeHtmlEntities(rawAttrSrc).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !decodedSource.isEmpty else { return nil }

        let option = parseInlineOption(decodedSource)
        let attrOnclick = attr(["onclick"]).map { decodeHtmlEntities($0).trimmingCharacters(in: .whitespacesAndNewlines) }
        let effectiveClick = (option.click?.isEmpty == false ? option.click : nil)
            ?? (attrOnclick?.isEmpty == false ? attrOnclick : nil)
        let style = option.style ?? attr(["style"])?.trimmingCharacters(in: .whitespacesAndNewlines)
        let width = option.width ?? attr(["width"])?.trimmingCharacters(in: .whitespacesAndNewlines)
        let height = option.height ?? attr(["height"])?.trimmingCharacters(in: .whitespacesAndNewlines)
        let alt = attr(["alt"]).map { decodeHtmlEntities($0) }

        return ParsedImgTag(
            rawTag: rawTag,
            range: range,
            rawSource: decodedSource,
            url: option.url,
            style: style?.isEmpty == false ? style : nil,
            width: width?.isEmpty == false ? width : nil,
            height: height?.isEmpty == false ? height : nil,
            click: effectiveClick,
            alt: alt,
            hasRequestOptions: option.hasRequestOptions
        )
    }

    // MARK: - Pure Swift `UrlOption` Parser

    /// Parses `url,{"headers":...,"style":"text","click":"..."}` purely in Swift (zero JNI).
    static func parseInlineOption(_ rawSource: String) -> InlineImageOption {
        let trimmed = rawSource.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let split = splitUrlAndOptionJson(trimmed),
              let dict = parseLenientJsonObject(split.optionJson) else {
            return InlineImageOption(url: trimmed, style: nil, width: nil, height: nil, click: nil, hasRequestOptions: false)
        }

        let style = stringValue(dict["style"])
        let width = stringValue(dict["width"])
        let height = stringValue(dict["height"])
        let click = stringValue(dict["click"])
        let hasRequestOptions = dict.keys.contains { key in
            !layoutAndActionOptionKeys.contains(key) && !(dict[key] is NSNull)
        }

        return InlineImageOption(
            url: split.url,
            style: style,
            width: width,
            height: height,
            click: click,
            hasRequestOptions: hasRequestOptions
        )
    }

    private static func splitUrlAndOptionJson(_ raw: String) -> (url: String, optionJson: String)? {
        // Avoid splitting inside `data:...;base64,...` unless a trailing `,{...}` exists after the payload.
        let scalars = Array(raw.unicodeScalars)
        let count = scalars.count
        guard count >= 3, scalars.last == "}" else { return nil }

        // Walk backward from the trailing `}` to find the matching `{` (respecting JSON strings/escapes).
        var depth = 0
        var inString = false
        var stringQuote: UnicodeScalar = "\""
        var idx = count - 1
        var openBraceIdx = -1

        while idx >= 0 {
            let ch = scalars[idx]
            if inString {
                if ch == stringQuote && !isEscaped(scalars, at: idx) {
                    inString = false
                }
            } else {
                if ch == "\"" || ch == "'" {
                    inString = true
                    stringQuote = ch
                } else if ch == "}" {
                    depth += 1
                } else if ch == "{" {
                    depth -= 1
                    if depth == 0 {
                        openBraceIdx = idx
                        break
                    }
                }
            }
            idx -= 1
        }

        guard openBraceIdx > 0 else { return nil }
        var beforeBrace = openBraceIdx - 1
        while beforeBrace >= 0 && isAsciiWhitespace(scalars[beforeBrace]) {
            beforeBrace -= 1
        }
        guard beforeBrace > 0, scalars[beforeBrace] == "," else { return nil }

        let urlPart = stringFromScalars(scalars, 0..<beforeBrace).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !urlPart.isEmpty else { return nil }
        let jsonPart = stringFromScalars(scalars, openBraceIdx..<count)
        return (urlPart, jsonPart)
    }

    private static func isEscaped(_ scalars: [UnicodeScalar], at idx: Int) -> Bool {
        var backslashes = 0
        var cursor = idx - 1
        while cursor >= 0 && scalars[cursor] == "\\" {
            backslashes += 1
            cursor -= 1
        }
        return (backslashes % 2) == 1
    }

    private static func parseLenientJsonObject(_ raw: String) -> [String: Any]? {
        if let data = raw.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            return obj
        }
        // Lenient fallback for Cay single-quoted or unquoted keys in UrlOption JSON
        let normalized = normalizeSingleQuotedJson(raw)
        if let data = normalized.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            return obj
        }
        return nil
    }

    private static func normalizeSingleQuotedJson(_ input: String) -> String {
        var out = String()
        out.reserveCapacity(input.count + 8)
        let chars = Array(input)
        var i = 0
        var inDouble = false
        var inSingle = false
        var escaped = false

        while i < chars.count {
            let ch = chars[i]
            if inDouble {
                out.append(ch)
                if escaped { escaped = false }
                else if ch == "\\" { escaped = true }
                else if ch == "\"" { inDouble = false }
            } else if inSingle {
                if escaped {
                    out.append(ch == "'" ? "'" : "\\\(ch)")
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == "'" {
                    out.append("\"")
                    inSingle = false
                } else if ch == "\"" {
                    out.append("\\\"")
                } else {
                    out.append(ch)
                }
            } else {
                if ch == "\"" {
                    inDouble = true
                    out.append(ch)
                } else if ch == "'" {
                    inSingle = true
                    out.append("\"")
                } else {
                    out.append(ch)
                }
            }
            i += 1
        }
        return out
    }

    private static func stringValue(_ value: Any?) -> String? {
        guard let value, !(value is NSNull) else { return nil }
        if let str = value as? String {
            let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        if let num = value as? NSNumber {
            return num.stringValue
        }
        return nil
    }

    // MARK: - Manga Image URL Extraction

    static func extractMangaImageUrls(_ content: String, allowBareUrlLines: Bool = false) -> [String] {
        var urls: [String] = []
        var seen = Set<String>()
        func appendUnique(_ raw: String) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { return }
            urls.append(trimmed)
        }

        let tags = scanImgTags(in: content)
        for tag in tags {
            appendUnique(tag.effectiveFetchSource)
        }

        if urls.isEmpty && allowBareUrlLines {
            for rawLine in content.components(separatedBy: .newlines) {
                let line = decodeHtmlEntities(rawLine).trimmingCharacters(in: .whitespacesAndNewlines)
                let lower = line.lowercased()
                if lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("data:image/") {
                    appendUnique(line)
                }
            }
        }
        return urls
    }

    // MARK: - Render-Time Bubble Derivation (In-Memory Only)

    /// Derives in-memory `(displayText, comments)` from verbatim upstream chapter content right before rendering.
    /// - Interactive `<img>` tags (those with `click` option or `onclick`) are replaced with `\u{200B}`
    ///   and emitted into `comments`.
    /// - Non-clickable `data:image/svg+xml` cards recognized by `CommentPresentationClassifier` (e.g. 作家说)
    ///   are likewise extracted so they can render as native cards when enabled.
    /// - Regular inline `<img>` tags remain untouched verbatim in `displayText`.
    static func extractRenderComments(from verbatimContent: String) -> (displayText: String, comments: [ParagraphComment]) {
        guard verbatimContent.localizedCaseInsensitiveContains("<img") else {
            return (verbatimContent, [])
        }
        let tags = scanImgTags(in: verbatimContent)
        guard !tags.isEmpty else { return (verbatimContent, []) }

        let nsContent = verbatimContent as NSString
        var output = String()
        output.reserveCapacity(verbatimContent.count)
        var comments: [ParagraphComment] = []
        var cursorUTF16 = 0

        for tag in tags {
            let hasClick = tag.click?.isEmpty == false
            let normalizedTag = buildNormalizedImgTag(
                src: tag.effectiveFetchSource,
                style: tag.style,
                width: tag.width,
                height: tag.height,
                alt: tag.alt
            )
            let isRecognizedPassiveSvgCard: Bool = {
                guard !hasClick, ImageCacheService.isSVGDataUrl(tag.url) else { return false }
                let probe = ParagraphComment(imageSource: tag.rawSource, clickActionScript: nil, imageTag: normalizedTag)
                let ctx = CommentPresentationClassifier.MarkerContext(
                    paragraphIndex: 0,
                    totalParagraphs: 1,
                    isStandaloneParagraph: true,
                    isInChapterEndRegion: true
                )
                return CommentPresentationClassifier.classify(comment: probe, context: ctx) != nil
            }()

            guard hasClick || isRecognizedPassiveSvgCard else {
                continue
            }

            if tag.range.location > cursorUTF16 {
                output.append(nsContent.substring(with: NSRange(location: cursorUTF16, length: tag.range.location - cursorUTF16)))
            }
            output.append(paragraphCommentMarker)
            comments.append(
                ParagraphComment(
                    imageSource: tag.rawSource,
                    clickActionScript: tag.click,
                    imageTag: normalizedTag
                )
            )
            cursorUTF16 = tag.range.location + tag.range.length
        }

        if comments.isEmpty {
            return (verbatimContent, [])
        }
        if cursorUTF16 < nsContent.length {
            output.append(nsContent.substring(from: cursorUTF16))
        }
        return (output, comments)
    }

    static func buildNormalizedImgTag(
        src: String,
        style: String? = nil,
        width: String? = nil,
        height: String? = nil,
        alt: String? = nil,
        onclick: String? = nil
    ) -> String {
        var tag = "<img src=\"\(escapeHtmlAttribute(src))\""
        if let style, !style.isEmpty {
            tag += " style=\"\(escapeHtmlAttribute(style))\""
        }
        if let width, !width.isEmpty {
            tag += " width=\"\(escapeHtmlAttribute(width))\""
        }
        if let height, !height.isEmpty {
            tag += " height=\"\(escapeHtmlAttribute(height))\""
        }
        if let alt, !alt.isEmpty {
            tag += " alt=\"\(escapeHtmlAttribute(alt))\""
        }
        if let onclick, !onclick.isEmpty {
            tag += " onclick=\"\(escapeHtmlAttribute(onclick))\""
        }
        tag += ">"
        return tag
    }

    // MARK: - Legacy Cache Auto-Rehydration

    /// Rehydrates a legacy cached chapter containing `\u{200B}` markers + `comments_N.json`
    /// back into verbatim `<img ...>` markup so every reader path sees the single canonical format.
    static func rehydrateLegacyCachedContent(_ content: String, legacyComments: [ParagraphComment]) -> String {
        guard !legacyComments.isEmpty, content.contains(paragraphCommentMarker) else {
            return content
        }
        var result = String()
        result.reserveCapacity(content.count + legacyComments.count * 64)
        var commentIndex = 0

        for ch in content {
            if ch == "\u{200B}", commentIndex < legacyComments.count {
                result.append(reconstructVerbatimImgTag(from: legacyComments[commentIndex]))
                commentIndex += 1
            } else {
                result.append(ch)
            }
        }
        return result
    }

    private static func reconstructVerbatimImgTag(from comment: ParagraphComment) -> String {
        let parsedExisting = scanImgTags(in: comment.imageTag).first
        let parsedSourceOption = parseInlineOption(comment.imageSource)
        let style = parsedExisting?.style ?? parsedSourceOption.style
        let width = parsedExisting?.width ?? parsedSourceOption.width
        let height = parsedExisting?.height ?? parsedSourceOption.height
        let alt = parsedExisting?.alt
        let clickInSource = parsedSourceOption.click?.isEmpty == false
        let onclick: String? = (!clickInSource && comment.clickActionScript?.isEmpty == false)
            ? comment.clickActionScript
            : nil

        // Preserve `comment.imageSource` verbatim (including `,{"click":...}` if present)
        // without double-escaping quotes inside UrlOption when unnecessary.
        if comment.imageSource.contains(",{") || comment.imageSource.contains(", {") {
            var tag = "<img src=\"\(comment.imageSource)\""
            if let style, !style.isEmpty { tag += " style=\"\(escapeHtmlAttribute(style))\"" }
            if let width, !width.isEmpty { tag += " width=\"\(escapeHtmlAttribute(width))\"" }
            if let height, !height.isEmpty { tag += " height=\"\(escapeHtmlAttribute(height))\"" }
            if let alt, !alt.isEmpty { tag += " alt=\"\(escapeHtmlAttribute(alt))\"" }
            if let onclick, !onclick.isEmpty { tag += " onclick=\"\(escapeHtmlAttribute(onclick))\"" }
            tag += ">"
            return tag
        }

        return buildNormalizedImgTag(
            src: comment.imageSource,
            style: style,
            width: width,
            height: height,
            alt: alt,
            onclick: onclick
        )
    }

    // MARK: - WebView Inline Image Rewriting (`cay-img://`)

    /// Rewrites book-source `<img ...>` tags in WebView render text to `cay-img://fetch?token=<id>`
    /// so `WKWebView` loads inline images via `CayInlineImageURLSchemeHandler` -> `ImageCacheService`
    /// -> JVM OkHttp + `CookieStore` + `ruleContent.imageDecode`.
    static func rewriteWebViewImageTags(
        in text: String,
        sourceUrl: String?,
        baseUrl: String?,
        book: Book?,
        chapter: Chapter?,
        hasImageDecode: Bool
    ) -> String {
        guard let sourceUrl, !sourceUrl.isEmpty, text.localizedCaseInsensitiveContains("<img") else {
            return text
        }
        let tags = scanImgTags(in: text)
        guard !tags.isEmpty else { return text }

        let nsText = text as NSString
        var output = String()
        output.reserveCapacity(text.count)
        var cursorUTF16 = 0
        var didRewrite = false

        for tag in tags {
            let lowerUrl = tag.url.lowercased()
            // Already routed or local file: leave untouched.
            if lowerUrl.hasPrefix("\(CayInlineImageURLSchemeHandler.scheme):") || lowerUrl.hasPrefix("file://") {
                continue
            }
            // Data URIs stay inline directly in WebView UNLESS the source defines `imageDecode`
            // (in which case JVM must decode the data URI bytes first).
            if lowerUrl.hasPrefix("data:") && !hasImageDecode {
                continue
            }
            guard let descriptor = ImageRequestDescriptor(
                urlString: tag.effectiveFetchSource,
                sourceUrl: sourceUrl,
                baseUrl: baseUrl,
                isCover: false,
                book: book,
                chapter: chapter
            ) else {
                continue
            }
            let proxyURL = CayInlineImageRegistry.shared.register(descriptor)
            if tag.range.location > cursorUTF16 {
                output.append(nsText.substring(with: NSRange(location: cursorUTF16, length: tag.range.location - cursorUTF16)))
            }
            output.append(
                buildNormalizedImgTag(
                    src: proxyURL,
                    style: tag.style,
                    width: tag.width,
                    height: tag.height,
                    alt: tag.alt
                )
            )
            cursorUTF16 = tag.range.location + tag.range.length
            didRewrite = true
        }

        guard didRewrite else { return text }
        if cursorUTF16 < nsText.length {
            output.append(nsText.substring(from: cursorUTF16))
        }
        return output
    }
}

// MARK: - WebView Inline Image Proxy (`cay-img://`)

nonisolated final class CayInlineImageRegistry: Sendable {
    static let shared = CayInlineImageRegistry()
    private static let maxEntries = 2048

    private struct Storage {
        var byToken: [String: ImageRequestDescriptor] = [:]
        var tokenBySeed: [String: String] = [:]
        var insertionOrder: [String] = []
    }

    private let state = LockedState(Storage())

    func register(_ descriptor: ImageRequestDescriptor) -> String {
        let seed = descriptor.cacheKeySeed
        let token = state.withValue { storage -> String in
            if let existing = storage.tokenBySeed[seed] {
                // Refresh descriptor so latest book/chapter variables are attached
                storage.byToken[existing] = descriptor
                return existing
            }
            let newToken = UUID().uuidString.lowercased()
            storage.byToken[newToken] = descriptor
            storage.tokenBySeed[seed] = newToken
            storage.insertionOrder.append(newToken)
            while storage.insertionOrder.count > Self.maxEntries {
                let evicted = storage.insertionOrder.removeFirst()
                if let evictedDesc = storage.byToken.removeValue(forKey: evicted) {
                    storage.tokenBySeed.removeValue(forKey: evictedDesc.cacheKeySeed)
                }
            }
            return newToken
        }
        return "\(CayInlineImageURLSchemeHandler.scheme)://fetch?token=\(token)"
    }

    func descriptor(forToken token: String) -> ImageRequestDescriptor? {
        state.withValue { $0.byToken[token] }
    }
}

@MainActor
final class CayInlineImageURLSchemeHandler: NSObject, WKURLSchemeHandler {
    nonisolated static let scheme = "cay-img"

    private var activeTasks: [ObjectIdentifier: Task<Void, Never>] = [:]
    private var stoppedTasks: Set<ObjectIdentifier> = []

    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        let taskId = ObjectIdentifier(urlSchemeTask)
        stoppedTasks.remove(taskId)

        guard let url = urlSchemeTask.request.url,
              url.scheme == Self.scheme,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let token = components.queryItems?.first(where: { $0.name == "token" })?.value,
              let descriptor = CayInlineImageRegistry.shared.descriptor(forToken: token) else {
            urlSchemeTask.didFailWithError(URLError(.badURL))
            return
        }

        let task = Task { @MainActor [weak self] in
            defer {
                self?.activeTasks.removeValue(forKey: taskId)
                self?.stoppedTasks.remove(taskId)
            }
            let payload = await ImageCacheService.shared.downloadAndEncodeImageData(for: descriptor)
            guard let self, !Task.isCancelled, !self.stoppedTasks.contains(taskId) else { return }
            guard let payload else {
                urlSchemeTask.didFailWithError(URLError(.cannotDecodeRawData))
                return
            }
            let response = URLResponse(
                url: url,
                mimeType: payload.mimeType,
                expectedContentLength: payload.data.count,
                textEncodingName: nil
            )
            urlSchemeTask.didReceive(response)
            urlSchemeTask.didReceive(payload.data)
            urlSchemeTask.didFinish()
        }
        activeTasks[taskId] = task
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {
        let taskId = ObjectIdentifier(urlSchemeTask)
        stoppedTasks.insert(taskId)
        activeTasks.removeValue(forKey: taskId)?.cancel()
    }
}
