import Foundation
import UIKit

// MARK: - Cay 原生正文后处理
//
// 替换掉旧 JVM `content.process` action：替换净化规则、重新分段、简繁转换、去重复标题。
// 规则来源与 Cay 文档一致——书源 `replaceRules` / 用户保存的替换净化规则库。

nonisolated enum CayContentService {

    /// 正文处理选项。
    nonisolated struct Options: Sendable {
        var useReplace: Bool = true
        var reSegment: Bool = false
        /// 0=不转换，1=简体，2=繁体
        var chineseConverterType: Int = 0
        var includeTitle: Bool = false
        var removeSameTitle: Bool = false
        /// 标题替换时的书名（用于 `{{bookName}}` 之类变量）
        var bookName: String?
        /// 标题替换时的来源标识
        var origin: String?
    }

    /// 对正文套用替换净化规则（等价旧 JVM `content.process` 的 replace 部分）。
    static func process(rawContent: String, rulesJson: String, options: Options) -> String {
        var out = rawContent

        // 1. 替换净化
        if options.useReplace, !rulesJson.isEmpty {
            out = CayContentProcessor.apply(content: out, rulesJson: rulesJson)
        }

        // 2. 去重复标题（正文开头与章节标题重复时移除）
        if options.removeSameTitle {
            out = removeDuplicateTitle(out)
        }

        // 3. 重新分段：把 HTML 重新切段，补齐段落标记
        if options.reSegment {
            out = resegment(out)
        }

        // 4. 简繁转换
        switch options.chineseConverterType {
        case 1:
            out = convertChinese(out, toSimplified: true)
        case 2:
            out = convertChinese(out, toSimplified: false)
        default:
            break
        }

        return out
    }

    /// 标题替换：只跑替换净化规则，并处理标题里的书名/来源变量。
    static func processDisplayTitle(title: String, bookName: String?, origin: String?, rulesJson: String) -> String {
        var out = title
        if let bookName, !bookName.isEmpty {
            out = out.replacingOccurrences(of: "{{bookName}}", with: bookName)
            out = out.replacingOccurrences(of: "{{bookname}}", with: bookName)
        }
        if let origin, !origin.isEmpty {
            out = out.replacingOccurrences(of: "{{origin}}", with: origin)
            out = out.replacingOccurrences(of: "{{source}}", with: origin)
        }
        if !rulesJson.isEmpty {
            out = CayContentProcessor.apply(content: out, rulesJson: rulesJson)
        }
        return out.isEmpty ? title : out
    }

    /// 单条替换规则试跑（等价旧 JVM `content.process op=testRule`）。
    static func testRule(text: String, pattern: String, replacement: String, isRegex: Bool) -> String {
        guard !pattern.isEmpty else { return text }
        if isRegex {
            let rule = CayReplaceRule(
                id: "cay.replace.test",
                name: "试跑",
                pattern: pattern,
                replacement: replacement,
                mode: .replace,
                builtin: false,
                enabled: true
            )
            return CayContentProcessor.apply(rule: rule, to: text)
        }
        // 非正则：按字面量替换
        return text.replacingOccurrences(of: pattern, with: replacement)
    }

    /// 正则合法性校验（等价旧 JVM `content.process op=validateRegex`）。
    static func validateRegex(_ pattern: String) -> String? {
        guard !pattern.isEmpty else { return nil }
        do {
            _ = try NSRegularExpression(pattern: pattern)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    // MARK: - 私有实现

    /// 去掉正文开头与章节标题重复的一段。
    private static func removeDuplicateTitle(_ content: String) -> String {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return content }
        // 取第一段（按空行或换行切分）
        let separators = ["\n\n", "\r\n\r\n", "\n"]
        for sep in separators {
            let parts = trimmed.components(separatedBy: sep)
            if parts.count >= 2 {
                let head = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
                let second = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
                if !head.isEmpty, head == second {
                    return parts.dropFirst().joined(separator: sep)
                }
                break
            }
        }
        return content
    }

    /// 重新分段：把 HTML 按段落切开，再拼回带换行的 HTML。
    private static func resegment(_ content: String) -> String {
        let paragraphs = ContentParser.fromHTML(
            content, paragraphBase: 0, skipEmpty: true, replace: []
        )
        guard !paragraphs.isEmpty else { return content }
        let body = paragraphs
            .compactMap { paragraph -> String? in
                guard let text = paragraph.text else { return nil }
                return text.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            .filter { !$0.isEmpty }
            .map { "<p>\($0)</p>" }
            .joined()
        return body.isEmpty ? content : body
    }

    /// 简繁转换（系统 CFStringTransform，无需外部词库）。
    private static func convertChinese(_ text: String, toSimplified: Bool) -> String {
        guard !text.isEmpty else { return text }
        let mutable = NSMutableString(string: text) as CFMutableString
        // CFStringTransform 的 transform 名表示「源 → 目标」：
        // Traditional-Simplified = 繁转简；Simplified-Traditional = 简转繁。
        let transform = toSimplified ? "Traditional-Simplified" : "Simplified-Traditional"
        CFStringTransform(mutable, nil, transform as CFString, false)
        return mutable as String
    }
}
