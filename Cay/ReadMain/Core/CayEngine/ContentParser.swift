import Foundation
import SwiftSoup





nonisolated enum ContentParser {

    static func fromHTML(_ html: String, paragraphBase: Int, skipEmpty: Bool,
                         replace: [[String]]) -> [Paragraph] {
        let cleaned = applyReplace(html, replace)
        guard let doc = try? SwiftSoup.parseBodyFragment(cleaned) else {
            return fromText(cleaned, paragraphBase: paragraphBase, skipEmpty: skipEmpty, replace: [])
        }
        _ = try? doc.select("script, style, noscript").remove()
        guard let body = doc.body() else {
            return fromText(cleaned, paragraphBase: paragraphBase, skipEmpty: skipEmpty, replace: [])
        }
        var blocks: [BlockItem] = []
        collect(from: body, into: &blocks)
        if blocks.isEmpty {
            let text = (try? body.text()) ?? ""
            return fromText(text, paragraphBase: paragraphBase, skipEmpty: skipEmpty, replace: [])
        }
        return number(blocks, paragraphBase: paragraphBase, skipEmpty: skipEmpty)
    }

    static func fromText(_ text: String, paragraphBase: Int, skipEmpty: Bool,
                         replace: [[String]]) -> [Paragraph] {
        var normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        normalized = applyReplace(normalized, replace)
        let lines = normalized.components(separatedBy: "\n")
        var blocks: [BlockItem] = []
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                blocks.append(.text(""))
            } else {
                blocks.append(.text(trimmed))
            }
        }
        return number(blocks, paragraphBase: paragraphBase, skipEmpty: skipEmpty)
    }

    
    static func fromExplicit(_ values: [JSONValue], paragraphBase: Int, skipEmpty: Bool) -> [Paragraph] {
        var blocks: [BlockItem] = []
        for value in values {
            switch value {
            case .string(let s): blocks.append(.text(s))
            case .object(let obj):
                if let image = obj["image"]?.text, !image.isEmpty {
                    blocks.append(.image(image))
                } else if let text = obj["text"]?.text {
                    blocks.append(.text(text))
                }
            default:
                let text = value.text
                if !text.isEmpty { blocks.append(.text(text)) }
            }
        }
        return number(blocks, paragraphBase: paragraphBase, skipEmpty: skipEmpty)
    }

    

    private enum BlockItem {
        case text(String)
        case image(String)
    }

    private static let blockTags: Set<String> = [
        "p", "div", "section", "article", "blockquote", "li", "ul", "ol",
        "h1", "h2", "h3", "h4", "h5", "h6", "tr", "td", "th", "pre", "figure"
    ]

    private static func collect(from element: SwiftSoup.Element, into blocks: inout [BlockItem]) {
        let children = element.getChildNodes()
        var hasBlockChild = false
        for child in children {
            if let el = child as? SwiftSoup.Element, blockTags.contains(el.tagName().lowercased()) {
                hasBlockChild = true
                break
            }
        }
        if hasBlockChild {
            for child in children {
                if let el = child as? SwiftSoup.Element {
                    if blockTags.contains(el.tagName().lowercased()) {
                        collect(from: el, into: &blocks)
                    } else if el.tagName().lowercased() == "img" {
                        if let src = try? el.attr("src"), !src.isEmpty { blocks.append(.image(src)) }
                    } else if el.tagName().lowercased() == "br" {
                        blocks.append(.text(""))
                    }
                } else if let text = child as? SwiftSoup.TextNode {
                    let trimmed = text.getWholeText().trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { blocks.append(.text(trimmed)) }
                }
            }
        } else {
            
            var text = ""
            var images: [String] = []
            for node in element.getChildNodes() {
                Self.collectInline(node, text: &text, images: &images)
            }
            let normalized = text.replacingOccurrences(of: "\r", with: "")
            let lines = normalized.components(separatedBy: "\n")
            for line in lines {
                blocks.append(.text(line.trimmingCharacters(in: .whitespaces)))
            }
            for src in images where !src.isEmpty {
                blocks.append(.image(src))
            }
        }
    }

    private static func collectInline(_ node: SwiftSoup.Node, text: inout String, images: inout [String]) {
        if let textNode = node as? SwiftSoup.TextNode {
            text += textNode.getWholeText()
            return
        }
        guard let element = node as? SwiftSoup.Element else { return }
        let tag = element.tagName().lowercased()
        if tag == "br" {
            text += "\n"
            return
        }
        if tag == "img" {
            if let src = try? element.attr("src"), !src.isEmpty { images.append(src) }
            return
        }
        if tag == "script" || tag == "style" { return }
        for child in element.getChildNodes() {
            collectInline(child, text: &text, images: &images)
        }
    }

    private static func number(_ blocks: [BlockItem], paragraphBase: Int, skipEmpty: Bool) -> [Paragraph] {
        var out: [Paragraph] = []
        var index = paragraphBase
        for block in blocks {
            switch block {
            case .text(let raw):
                let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if text.isEmpty && skipEmpty { continue }
                out.append(Paragraph(id: index, text: text, image: nil))
                index += 1
            case .image(let url):
                out.append(Paragraph(id: index, text: nil, image: url))
                index += 1
            }
        }
        return out
    }

    private static func applyReplace(_ text: String, _ pairs: [[String]]) -> String {
        guard !pairs.isEmpty else { return text }
        return (RuleEngine.applyReplace(.string(text), pairs)).text
    }
}
