import Foundation
import ZIPFoundation

nonisolated struct ParsedEpubBook: Sendable {
    let title: String?
    let author: String?
    let coverData: Data?
    let chapters: [ParsedEpubChapter]
}

nonisolated struct ParsedEpubChapter: Codable, Sendable {
    let title: String
    let content: String
}

nonisolated enum SimpleEpubParserError: LocalizedError {
    case containerNotFound
    case opfNotFound
    case chapterListEmpty

    var errorDescription: String? {
        switch self {
        case .containerNotFound:
            return "EPUB 容器文件缺失"
        case .opfNotFound:
            return "EPUB 目录文件缺失"
        case .chapterListEmpty:
            return "未解析到可阅读章节"
        }
    }
}

/// Pure native Swift EPUB parser (ZIPFoundation + Foundation.XMLParser, zero JVM / zero Kanna).
nonisolated enum SimpleEpubParser {

    private struct ManifestItem {
        let id: String
        let href: String
        let mediaType: String?
        let properties: String?
    }

    static func parse(epubURL: URL) throws -> ParsedEpubBook {
        let fm = FileManager.default
        let extractionURL = fm.temporaryDirectory
            .appendingPathComponent("cay_epub_\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: extractionURL, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: extractionURL) }

        try fm.unzipItem(at: epubURL, to: extractionURL, skipCRC32: true)

        // 1. Parse META-INF/container.xml -> locate OPF path
        let containerURL = extractionURL
            .appendingPathComponent("META-INF", isDirectory: true)
            .appendingPathComponent("container.xml")
        guard let containerData = try? Data(contentsOf: containerURL),
              let opfPath = parseContainerOpfPath(from: containerData) else {
            throw SimpleEpubParserError.containerNotFound
        }

        // 2. Parse content.opf -> metadata, manifest, spine, cover, NCX/Nav
        let opfURL = resolveRelativeURL(base: extractionURL, href: opfPath)
        guard let opfData = try? Data(contentsOf: opfURL),
              let opf = parseOpf(from: opfData) else {
            throw SimpleEpubParserError.opfNotFound
        }

        let opfBaseURL = opfURL.deletingLastPathComponent()

        // 3. Extract cover data if present
        let coverData = extractCoverData(opf: opf, opfBaseURL: opfBaseURL)

        // 4. Build href -> title map from NCX / EPUB3 Nav
        var tocTitles: [String: String] = [:]
        if let ncxItem = opf.ncxItem {
            let ncxURL = resolveRelativeURL(base: opfBaseURL, href: ncxItem.href)
            if let ncxData = try? Data(contentsOf: ncxURL) {
                for (src, label) in parseNcxTitles(from: ncxData) {
                    let resolved = resolveRelativeURL(base: ncxURL.deletingLastPathComponent(), href: src).standardizedFileURL.path
                    if tocTitles[resolved] == nil { tocTitles[resolved] = label }
                }
            }
        }
        if let navItem = opf.navItem {
            let navURL = resolveRelativeURL(base: opfBaseURL, href: navItem.href)
            if let navText = decodeTextFile(at: navURL) {
                for (href, label) in parseNavLinks(from: navText) {
                    let resolved = resolveRelativeURL(base: navURL.deletingLastPathComponent(), href: href).standardizedFileURL.path
                    if tocTitles[resolved] == nil { tocTitles[resolved] = label }
                }
            }
        }

        // 5. Walk spine in reading order (fallback to sorted HTML manifest items)
        var orderedHrefs: [String] = opf.spineIdRefs.compactMap { opf.manifest[$0]?.href }
        if orderedHrefs.isEmpty {
            orderedHrefs = opf.manifest.values
                .filter { looksLikeHtmlPath($0.href, mediaType: $0.mediaType) }
                .map(\.href)
                .sorted()
        }

        var chapters: [ParsedEpubChapter] = []
        var seenPaths = Set<String>()
        for href in orderedHrefs {
            guard looksLikeHtmlPath(href, mediaType: nil) else { continue }
            let htmlURL = resolveRelativeURL(base: opfBaseURL, href: href)
            let canonicalPath = htmlURL.standardizedFileURL.path
            guard seenPaths.insert(canonicalPath).inserted else { continue }
            guard let htmlText = decodeTextFile(at: htmlURL) else { continue }

            let tocTitle = tocTitles[canonicalPath]
            if let chapter = extractChapter(
                html: htmlText,
                tocTitle: tocTitle,
                fallbackTitle: "第\(chapters.count + 1)章"
            ) {
                chapters.append(chapter)
            }
        }

        guard !chapters.isEmpty else {
            throw SimpleEpubParserError.chapterListEmpty
        }

        return ParsedEpubBook(
            title: opf.title,
            author: opf.author,
            coverData: coverData,
            chapters: chapters
        )
    }

    // MARK: - Container XML

    private final class ContainerParserDelegate: NSObject, XMLParserDelegate {
        var fullPath: String?
        func parser(
            _ parser: XMLParser,
            didStartElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?,
            attributes attributeDict: [String: String] = [:]
        ) {
            let local = localName(elementName)
            if local == "rootfile", fullPath == nil, let path = attributeDict["full-path"], !path.isEmpty {
                fullPath = path
            }
        }
    }

    private static func parseContainerOpfPath(from data: Data) -> String? {
        let delegate = ContainerParserDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        return delegate.fullPath
    }

    // MARK: - OPF XML

    private struct ParsedOpf {
        let title: String?
        let author: String?
        let coverMetaId: String?
        let spineTocId: String?
        let manifest: [String: ManifestItem]
        let spineIdRefs: [String]

        var ncxItem: ManifestItem? {
            if let id = spineTocId, let item = manifest[id] { return item }
            return manifest.values.first { ($0.mediaType ?? "").lowercased().contains("dtbncx") || $0.href.lowercased().hasSuffix(".ncx") }
        }

        var navItem: ManifestItem? {
            manifest.values.first { ($0.properties ?? "").split(separator: " ").contains("nav") }
        }
    }

    private final class OpfParserDelegate: NSObject, XMLParserDelegate {
        var title: String?
        var author: String?
        var coverMetaId: String?
        var spineTocId: String?
        var manifest: [String: ManifestItem] = [:]
        var spineIdRefs: [String] = []

        private var currentElement: String?
        private var currentText = ""

        func parser(
            _ parser: XMLParser,
            didStartElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?,
            attributes attributeDict: [String: String] = [:]
        ) {
            let local = localName(elementName)
            currentElement = local
            currentText = ""

            switch local {
            case "meta":
                if attributeDict["name"]?.lowercased() == "cover",
                   let content = attributeDict["content"], !content.isEmpty {
                    coverMetaId = content
                }
            case "item":
                if let id = attributeDict["id"], let href = attributeDict["href"], !id.isEmpty, !href.isEmpty {
                    manifest[id] = ManifestItem(
                        id: id,
                        href: href,
                        mediaType: attributeDict["media-type"],
                        properties: attributeDict["properties"]
                    )
                }
            case "spine":
                if let toc = attributeDict["toc"], !toc.isEmpty {
                    spineTocId = toc
                }
            case "itemref":
                if let idref = attributeDict["idref"], !idref.isEmpty {
                    spineIdRefs.append(idref)
                }
            default:
                break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if currentElement == "title" || currentElement == "creator" {
                currentText.append(string)
            }
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            let local = localName(elementName)
            let trimmed = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
            if local == "title", title == nil, !trimmed.isEmpty {
                title = trimmed
            } else if local == "creator", author == nil, !trimmed.isEmpty {
                author = trimmed
            }
            currentElement = nil
            currentText = ""
        }
    }

    private static func parseOpf(from data: Data) -> ParsedOpf? {
        let delegate = OpfParserDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse() || !delegate.manifest.isEmpty else { return nil }
        return ParsedOpf(
            title: delegate.title,
            author: delegate.author,
            coverMetaId: delegate.coverMetaId,
            spineTocId: delegate.spineTocId,
            manifest: delegate.manifest,
            spineIdRefs: delegate.spineIdRefs
        )
    }

    // MARK: - NCX & Nav TOC

    private final class NcxParserDelegate: NSObject, XMLParserDelegate {
        var entries: [(src: String, label: String)] = []
        private var inNavLabel = false
        private var inText = false
        private var currentLabel = ""

        func parser(
            _ parser: XMLParser,
            didStartElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?,
            attributes attributeDict: [String: String] = [:]
        ) {
            let local = localName(elementName)
            if local == "navlabel" {
                inNavLabel = true
                currentLabel = ""
            } else if local == "text", inNavLabel {
                inText = true
            } else if local == "content", let src = attributeDict["src"], !src.isEmpty {
                let cleanLabel = currentLabel.trimmingCharacters(in: .whitespacesAndNewlines)
                if !cleanLabel.isEmpty {
                    entries.append((src: src, label: cleanLabel))
                }
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if inText { currentLabel.append(string) }
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            let local = localName(elementName)
            if local == "text" { inText = false }
            if local == "navlabel" { inNavLabel = false }
        }
    }

    private static func parseNcxTitles(from data: Data) -> [(src: String, label: String)] {
        let delegate = NcxParserDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        return delegate.entries
    }

    private static func parseNavLinks(from html: String) -> [(href: String, label: String)] {
        guard let regex = try? NSRegularExpression(
            pattern: #"<a\b[^>]*href\s*=\s*["']([^"']+)["'][^>]*>(.*?)</a>"#,
            options: [.caseInsensitive, .dotMatchesLineSeparators]
        ) else { return [] }
        let ns = html as NSString
        let matches = regex.matches(in: html, range: NSRange(location: 0, length: ns.length))
        var out: [(String, String)] = []
        for m in matches where m.numberOfRanges >= 3 {
            let href = ns.substring(with: m.range(at: 1))
            let rawLabel = stripTags(ns.substring(with: m.range(at: 2)))
            let label = decodeHtmlEntities(rawLabel).trimmingCharacters(in: .whitespacesAndNewlines)
            if !href.isEmpty, !label.isEmpty {
                out.append((href, label))
            }
        }
        return out
    }

    // MARK: - Cover Extraction

    private static func extractCoverData(opf: ParsedOpf, opfBaseURL: URL) -> Data? {
        if let coverId = opf.coverMetaId, let item = opf.manifest[coverId], isImageItem(item) {
            let url = resolveRelativeURL(base: opfBaseURL, href: item.href)
            if let data = try? Data(contentsOf: url), !data.isEmpty { return data }
        }
        if let propCover = opf.manifest.values.first(where: {
            ($0.properties ?? "").split(separator: " ").contains("cover-image") && isImageItem($0)
        }) {
            let url = resolveRelativeURL(base: opfBaseURL, href: propCover.href)
            if let data = try? Data(contentsOf: url), !data.isEmpty { return data }
        }
        if let namedCover = opf.manifest.values.first(where: {
            isImageItem($0) && ($0.id.lowercased().contains("cover") || $0.href.lowercased().contains("cover"))
        }) {
            let url = resolveRelativeURL(base: opfBaseURL, href: namedCover.href)
            if let data = try? Data(contentsOf: url), !data.isEmpty { return data }
        }
        return nil
    }

    private static func isImageItem(_ item: ManifestItem) -> Bool {
        if let mt = item.mediaType?.lowercased(), mt.hasPrefix("image/") { return true }
        let ext = (item.href as NSString).pathExtension.lowercased()
        return ["jpg", "jpeg", "png", "webp", "gif"].contains(ext)
    }

    // MARK: - XHTML Chapter Extraction

    private static func extractChapter(html: String, tocTitle: String?, fallbackTitle: String) -> ParsedEpubChapter? {
        let headingTitle = firstTagText(in: html, tags: ["h1", "h2", "h3", "title"])
        let resolvedTitle = [tocTitle, headingTitle]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty }) ?? fallbackTitle

        var body = html
        if let bodyRegex = try? NSRegularExpression(pattern: #"<body\b[^>]*>(.*?)</body>"#, options: [.caseInsensitive, .dotMatchesLineSeparators]),
           let match = bodyRegex.firstMatch(in: html, range: NSRange(location: 0, length: (html as NSString).length)),
           match.numberOfRanges >= 2 {
            body = (html as NSString).substring(with: match.range(at: 1))
        }

        // Remove non-content blocks
        body = replacing(body, pattern: #"<(script|style|head|svg)\b[^>]*>.*?</\1>"#, with: "", options: [.caseInsensitive, .dotMatchesLineSeparators])
        body = replacing(body, pattern: #"<!--.*?-->"#, with: "", options: [.dotMatchesLineSeparators])
        // Block-level line breaks
        body = replacing(body, pattern: #"<br\s*/?>"#, with: "\n", options: [.caseInsensitive])
        body = replacing(body, pattern: #"</(p|div|h[1-6]|li|blockquote|section|article|tr)>"#, with: "\n", options: [.caseInsensitive])
        body = stripTags(body)
        body = decodeHtmlEntities(body)

        let paragraphs = body
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        let joined = paragraphs.joined(separator: "\n")
        guard !joined.isEmpty else { return nil }
        return ParsedEpubChapter(title: resolvedTitle, content: joined)
    }

    // MARK: - Helpers

    private static func localName(_ elementName: String) -> String {
        let lower = elementName.lowercased()
        if let idx = lower.lastIndex(of: ":") {
            return String(lower[lower.index(after: idx)...])
        }
        return lower
    }

    private static func resolveRelativeURL(base: URL, href: String) -> URL {
        let cleanHref = href.components(separatedBy: "#").first ?? href
        let decoded = cleanHref.removingPercentEncoding ?? cleanHref
        return URL(fileURLWithPath: decoded, relativeTo: base).standardizedFileURL
    }

    private static func looksLikeHtmlPath(_ href: String, mediaType: String?) -> Bool {
        if let mt = mediaType?.lowercased(), mt.contains("html") { return true }
        let clean = (href.components(separatedBy: "#").first ?? href).lowercased()
        return clean.hasSuffix(".xhtml") || clean.hasSuffix(".html") || clean.hasSuffix(".htm") || clean.hasSuffix(".xml")
    }

    private static func decodeTextFile(at url: URL) -> String? {
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return nil }
        if let s = String(data: data, encoding: .utf8) { return s }
        if let s = String(data: data, encoding: .utf16) { return s }
        let gb18030 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        if let s = String(data: data, encoding: gb18030) { return s }
        return String(decoding: data, as: UTF8.self)
    }

    private static func firstTagText(in html: String, tags: [String]) -> String? {
        let ns = html as NSString
        for tag in tags {
            let pattern = "<\(tag)\\b[^>]*>(.*?)</\(tag)>"
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]),
                  let match = regex.firstMatch(in: html, range: NSRange(location: 0, length: ns.length)),
                  match.numberOfRanges >= 2 else { continue }
            let raw = stripTags(ns.substring(with: match.range(at: 1)))
            let text = decodeHtmlEntities(raw).trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { return text }
        }
        return nil
    }

    private static func stripTags(_ text: String) -> String {
        replacing(text, pattern: #"<[^>]+>"#, with: "", options: [])
    }

    private static func replacing(_ text: String, pattern: String, with template: String, options: NSRegularExpression.Options) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return text }
        let range = NSRange(location: 0, length: (text as NSString).length)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: template)
    }

    private static func decodeHtmlEntities(_ text: String) -> String {
        var result = text
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&mdash;", with: "—")
            .replacingOccurrences(of: "&ndash;", with: "–")
            .replacingOccurrences(of: "&hellip;", with: "…")
            .replacingOccurrences(of: "&ldquo;", with: "“")
            .replacingOccurrences(of: "&rdquo;", with: "”")
            .replacingOccurrences(of: "&lsquo;", with: "‘")
            .replacingOccurrences(of: "&rsquo;", with: "’")

        if result.contains("&#"),
           let regex = try? NSRegularExpression(pattern: #"&#(x[0-9a-fA-F]+|\d+);"#) {
            let ns = result as NSString
            let matches = regex.matches(in: result, range: NSRange(location: 0, length: ns.length)).reversed()
            let mutable = NSMutableString(string: result)
            for m in matches where m.numberOfRanges >= 2 {
                let token = ns.substring(with: m.range(at: 1))
                let code: UInt32? = token.hasPrefix("x") || token.hasPrefix("X")
                    ? UInt32(token.dropFirst(), radix: 16)
                    : UInt32(token, radix: 10)
                if let code, let scalar = UnicodeScalar(code) {
                    mutable.replaceCharacters(in: m.range, with: String(scalar))
                }
            }
            result = mutable as String
        }
        return result.replacingOccurrences(of: "&amp;", with: "&")
    }
}
