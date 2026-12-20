import Foundation

nonisolated enum CayChapterNormalizeKind: String, Codable, CaseIterable {
    case keep
    case stripBracket
    case stripLeadingIndex
    case stripSeparator
    case chineseToArabic
    case romanToArabic

    var title: String {
        switch self {
        case .keep: return "原样保留"
        case .stripBracket: return "去掉书名号括号"
        case .stripLeadingIndex: return "去掉序号前缀"
        case .stripSeparator: return "去掉分隔符"
        case .chineseToArabic: return "中文数字转阿拉伯"
        case .romanToArabic: return "罗马数字转阿拉伯"
        }
    }
}

nonisolated struct CayChapterRule: Codable, Identifiable, Equatable {
    static let idPrefix = "cay.toc."
    static let fileTag = "chapter-rules/1"

    var id: String
    var name: String
    var pattern: String
    var normalize: CayChapterNormalizeKind
    var builtin: Bool
    var enabled: Bool

    init(id: String, name: String, pattern: String, normalize: CayChapterNormalizeKind,
         builtin: Bool, enabled: Bool = true) {
        self.id = id
        self.name = name
        self.pattern = pattern
        self.normalize = normalize
        self.builtin = builtin
        self.enabled = enabled
    }

    static func makeId() -> String {
        idPrefix + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(10).lowercased()
    }

    func validationError() -> String? {
        guard id.hasPrefix(Self.idPrefix) else { return "规则 id 必须以 \(Self.idPrefix) 开头" }
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return "名称不能为空" }
        guard !pattern.isEmpty else { return "正则不能为空" }
        do {
            _ = try NSRegularExpression(pattern: pattern)
        } catch {
            return "正则无效：\(error.localizedDescription)"
        }
        return nil
    }
}

nonisolated enum CayReplaceMode: String, Codable, CaseIterable, Identifiable {
    case replace
    case removeLine

    var id: String { rawValue }

    var title: String {
        switch self {
        case .replace: return "替换文本"
        case .removeLine: return "删除整行"
        }
    }
}

nonisolated struct CayReplaceRule: Codable, Identifiable, Equatable {
    static let idPrefix = "cay.replace."
    static let fileTag = "replace-rules/1"

    var id: String
    var name: String
    var pattern: String
    var replacement: String
    var mode: CayReplaceMode
    var builtin: Bool
    var enabled: Bool

    init(id: String, name: String, pattern: String, replacement: String = "",
         mode: CayReplaceMode, builtin: Bool, enabled: Bool = true) {
        self.id = id
        self.name = name
        self.pattern = pattern
        self.replacement = replacement
        self.mode = mode
        self.builtin = builtin
        self.enabled = enabled
    }

    static func makeId() -> String {
        idPrefix + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(10).lowercased()
    }

    func validationError() -> String? {
        guard id.hasPrefix(Self.idPrefix) else { return "规则 id 必须以 \(Self.idPrefix) 开头" }
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return "名称不能为空" }
        guard !pattern.isEmpty else { return "正则不能为空" }
        do {
            _ = try NSRegularExpression(pattern: pattern)
        } catch {
            return "正则无效：\(error.localizedDescription)"
        }
        if mode == .replace && replacement.isEmpty { return "替换模式下必须写替换文本" }
        return nil
    }
}

nonisolated enum CayNumberText {
    private static let chineseDigits: [Character: Int] = [
        "零": 0, "〇": 0, "一": 1, "二": 2, "两": 2, "三": 3, "四": 4,
        "五": 5, "六": 6, "七": 7, "八": 8, "九": 9
    ]

    private static let chineseUnitChars: Set<Character> = ["章", "节", "回", "卷", "部", "篇", "集"]

    static func chineseDigitsOnly(_ text: String) -> String {
        var chars = Array(text)
        if let first = chars.first, first == "第" { chars.removeFirst() }
        if let last = chars.last, chineseUnitChars.contains(last) { chars.removeLast() }
        return String(chars)
    }

    static func arabic(fromChinese text: String) -> String? {
        let chars = Array(text)
        guard !chars.isEmpty else { return nil }
        var total = 0
        var section = 0
        var digit = 0
        var matched = false
        for ch in chars {
            if let value = chineseDigits[ch] {
                digit = value
                matched = true
                continue
            }
            let unit: Int
            switch ch {
            case "十": unit = 10
            case "百": unit = 100
            case "千": unit = 1000
            case "万": unit = 10000
            default: return nil
            }
            matched = true
            if unit == 10000 {
                section = (section + digit) * unit
                total += section
                section = 0
            } else {
                section += (digit == 0 ? 1 : digit) * unit
            }
            digit = 0
        }
        guard matched else { return nil }
        total += section + digit
        return total > 0 ? String(total) : nil
    }

    private static let romanValues: [Character: Int] = [
        "I": 1, "V": 5, "X": 10, "L": 50, "C": 100, "D": 500, "M": 1000
    ]

    static func arabic(fromRoman text: String) -> String? {
        let chars = Array(text.uppercased())
        guard !chars.isEmpty else { return nil }
        var total = 0
        var previous = 0
        for ch in chars.reversed() {
            guard let value = romanValues[ch] else { return nil }
            if value < previous {
                total -= value
            } else {
                total += value
                previous = value
            }
        }
        guard total > 0, total <= 500 else { return nil }
        return String(total)
    }
}

nonisolated enum CayChapterNormalizer {
    static func normalize(_ raw: String, rules: [CayChapterRule]) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return text }

        let structural: [CayChapterNormalizeKind] = [.stripSeparator, .stripBracket, .stripLeadingIndex]
        for kind in structural {
            for rule in rules where rule.enabled && rule.normalize == kind {
                text = apply(kind, to: text, rule: rule) ?? text
            }
        }

        for kind in [CayChapterNormalizeKind.chineseToArabic, .romanToArabic] {
            for rule in rules where rule.enabled && rule.normalize == kind {
                text = apply(kind, to: text, rule: rule) ?? text
            }
        }

        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func apply(_ kind: CayChapterNormalizeKind, to text: String, rule: CayChapterRule) -> String? {
        guard let re = try? NSRegularExpression(pattern: rule.pattern) else { return nil }
        let ns = text as NSString
        let range = NSRange(location: 0, length: ns.length)

        switch kind {
        case .keep:
            return nil
        case .stripBracket:
            guard let match = re.firstMatch(in: text, options: [], range: range), match.numberOfRanges >= 4 else { return nil }
            let inner = match.range(at: 2)
            guard inner.location != NSNotFound, inner.length > 0 else { return nil }
            let prefix = ns.substring(to: match.range(at: 1).location)
            let suffix = ns.substring(from: NSMaxRange(match.range(at: 3)))
            return prefix + ns.substring(with: inner) + suffix
        case .stripLeadingIndex:
            guard let match = re.firstMatch(in: text, options: [], range: range), match.numberOfRanges >= 2 else { return nil }
            let group = match.range(at: 1)
            guard group.location != NSNotFound, group.length > 0 else { return nil }
            let rest = ns.substring(from: NSMaxRange(group)).trimmingCharacters(in: .whitespaces)
            guard !rest.isEmpty else { return nil }
            return rest
        case .stripSeparator:
            guard re.firstMatch(in: text, options: [], range: range) != nil else { return nil }
            var out = text
            out = out.replacingOccurrences(of: #"^=+"#, with: "", options: .regularExpression)
            out = out.replacingOccurrences(of: #"=+$"#, with: "", options: .regularExpression)
            out = out.replacingOccurrences(of: #"^-{2,}"#, with: "", options: .regularExpression)
            out = out.replacingOccurrences(of: #"-{2,}$"#, with: "", options: .regularExpression)
            out = out.replacingOccurrences(of: #"\s+$"#, with: "", options: .regularExpression)
            out = out.trimmingCharacters(in: .whitespacesAndNewlines)
            return out.isEmpty ? nil : out
        case .chineseToArabic:
            guard let match = re.firstMatch(in: text, options: [], range: range), match.numberOfRanges >= 2 else { return nil }
            let head = match.range(at: 1)
            guard head.location != NSNotFound, head.length > 0 else { return nil }
            let headText = ns.substring(with: head)
            let digits = CayNumberText.chineseDigitsOnly(headText)
            guard !digits.isEmpty, let arabic = CayNumberText.arabic(fromChinese: digits) else { return nil }
            let newHead = headText.replacingOccurrences(of: digits, with: arabic)
            let prefix = ns.substring(to: head.location)
            let suffix = ns.substring(from: NSMaxRange(head))
            return prefix + newHead + suffix
        case .romanToArabic:
            guard let match = re.firstMatch(in: text, options: [], range: range), match.numberOfRanges >= 2 else { return nil }
            let head = match.range(at: 1)
            guard head.location != NSNotFound, head.length > 0 else { return nil }
            let headText = ns.substring(with: head)
            guard let arabic = CayNumberText.arabic(fromRoman: headText) else { return nil }
            let prefix = ns.substring(to: head.location)
            let suffix = ns.substring(from: NSMaxRange(head))
            return prefix + arabic + suffix
        }
    }
}

nonisolated enum CayContentCleaner {
    static func apply(_ content: CayChapterContent) -> CayChapterContent {
        let rules = CayReplaceRuleStore.shared.activeRules()
        guard !rules.isEmpty else { return content }
        var out = content
        var kept: [Paragraph] = []
        kept.reserveCapacity(content.paragraphs.count)
        for paragraph in content.paragraphs {
            guard let text = paragraph.text else {
                kept.append(paragraph)
                continue
            }
            var current = text
            var dropped = false
            for rule in rules {
                guard let re = CayReplaceRuleStore.shared.regex(for: rule) else { continue }
                let range = NSRange(location: 0, length: (current as NSString).length)
                switch rule.mode {
                case .replace:
                    current = re.stringByReplacingMatches(in: current, options: [], range: range, withTemplate: rule.replacement)
                case .removeLine:
                    if re.firstMatch(in: current, options: [], range: range) != nil {
                        dropped = true
                        break
                    }
                }
            }
            if dropped { continue }
            if current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
            var next = paragraph
            next.text = current
            kept.append(next)
        }
        out.paragraphs = kept
        return out
    }
}

nonisolated final class CayChapterRuleStore {
    nonisolated(unsafe) static let shared = CayChapterRuleStore()

    private let lock = NSLock()
    private let fileURL: URL
    private var custom: [CayChapterRule] = []

    private struct FileBody: Codable {
        var cay: String
        var rules: [CayChapterRule]
    }

    init(fileURL: URL = AppPaths.root.appendingPathComponent("cay-chapter-rules.json")) {
        self.fileURL = fileURL
        load()
    }

    private func load() {
        lock.lock(); defer { lock.unlock() }
        guard let data = try? Data(contentsOf: fileURL) else { custom = []; return }
        guard let body = try? JSONDecoder().decode(FileBody.self, from: data), body.cay == CayChapterRule.fileTag else {
            custom = []
            return
        }
        custom = body.rules.filter { $0.validationError() == nil }
    }

    private func persistLocked() {
        let body = FileBody(cay: CayChapterRule.fileTag, rules: custom)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? enc.encode(body) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    static func builtins() -> [CayChapterRule] {
        [
            CayChapterRule(id: "cay.toc.chapter", name: "第X章 / 序 / 回",
                           pattern: #"^(第[0-9一二三四五六七八九十百千万零〇两]+[章节回卷部篇])?(第[0-9,.\-]{1,30}[章回节])?$"#,
                           normalize: .keep, builtin: true),
            CayChapterRule(id: "cay.toc.volume", name: "第X话 / 卷",
                           pattern: #"^(卷[0-9一二三四五六七八九十百千万零〇两]+[部篇卷])?(第[0-9,.\-]{1,30}[章节回])?$"#,
                           normalize: .keep, builtin: true),
            CayChapterRule(id: "cay.toc.volumeChapter", name: "卷 + 章组合",
                           pattern: #"^(第[0-9一二三四五六七八九十百千万零〇两]+[卷部])?[ \t\-—、,，.。\-]{0,9}(第[0-9一二三四五六七八九十百千万零〇两]+[章节回卷部篇])?$"#,
                           normalize: .keep, builtin: true),
            CayChapterRule(id: "cay.toc.prologue", name: "序章 / 楔子 / 尾声",
                           pattern: #"^(序章|楔子|引子|前言|序言|后记|尾声|终章|番外|后话|自序|序)\s*([0-9,.．、\-]{1,30})?$"#,
                           normalize: .keep, builtin: true),
            CayChapterRule(id: "cay.toc.chapterEn", name: "CayChapter N",
                           pattern: #"^CayChapter\s*\d+(.+)?$"#,
                           normalize: .keep, builtin: true),
            CayChapterRule(id: "cay.toc.chapterEnUpper", name: "CHAPTER N",
                           pattern: #"^CHAPTER\s*\d+(.+)?$"#,
                           normalize: .keep, builtin: true),
            CayChapterRule(id: "cay.toc.roman", name: "罗马数字标题",
                           pattern: #"^(?:CayChapter)?\s*([IVXLCDM]+)([\s.、:：\-—]|$)(.+)?$"#,
                           normalize: .romanToArabic, builtin: true),
            CayChapterRule(id: "cay.toc.number", name: "数字 标题",
                           pattern: #"^(\d+)[.、\s]*(.+)?$"#,
                           normalize: .keep, builtin: true),
            CayChapterRule(id: "cay.toc.chineseNumber", name: "中文数字 标题",
                           pattern: #"^(第[一二三四五六七八九十百千万零〇两]+[章节回卷部篇集])(.+)?$"#,
                           normalize: .chineseToArabic, builtin: true),
            CayChapterRule(id: "cay.toc.bracketChapter", name: "【第X章】",
                           pattern: #"^(【|\[)(第[0-9一二三四五六七八九十百千万零〇两]+[章节回卷部篇集])(】|\])(.+)?$"#,
                           normalize: .stripBracket, builtin: true),
            CayChapterRule(id: "cay.toc.bracketTitle", name: "【标题】",
                           pattern: #"^(【|\[)(.+?)(】|\])(.+)?$"#,
                           normalize: .stripBracket, builtin: true),
            CayChapterRule(id: "cay.toc.chapterVolume", name: "第X卷",
                           pattern: #"^(第[0-9一二三四五六七八九十百千万零〇两]+[卷部])(.+)?$"#,
                           normalize: .keep, builtin: true),
            CayChapterRule(id: "cay.toc.indexTitle", name: "序号 + 空格 + 标题",
                           pattern: #"^(第[0-9]+[.、]?\s+)(.+)$"#,
                           normalize: .stripLeadingIndex, builtin: true),
            CayChapterRule(id: "cay.toc.equalsSeparator", name: "===分隔符===",
                           pattern: #"^=+.*=+$"#,
                           normalize: .stripSeparator, builtin: true),
            CayChapterRule(id: "cay.toc.dashSeparator", name: "---分隔符---",
                           pattern: #"^-{2,}\s*.*$"#,
                           normalize: .stripSeparator, builtin: true)
        ]
    }

    private let overridesKey = "cay.chapterRuleDisabled"

    func rules() -> [CayChapterRule] {
        lock.lock(); defer { lock.unlock() }
        let disabled = Set(UserDefaults.standard.stringArray(forKey: overridesKey) ?? [])
        return Self.builtins().map { rule in
            var copy = rule
            copy.enabled = !disabled.contains(rule.id)
            return copy
        } + custom
    }

    func activeRules() -> [CayChapterRule] {
        rules().filter { $0.enabled }
    }

    func customRules() -> [CayChapterRule] {
        lock.lock(); defer { lock.unlock() }
        return custom
    }

    func upsert(_ rule: CayChapterRule) throws {
        if let reason = rule.validationError() { throw CayReadingRuleError.invalid(reason) }
        lock.lock(); defer { lock.unlock() }
        if let i = custom.firstIndex(where: { $0.id == rule.id }) { custom[i] = rule } else { custom.append(rule) }
        persistLocked()
    }

    func remove(id: String) {
        lock.lock(); defer { lock.unlock() }
        custom.removeAll { $0.id == id }
        persistLocked()
    }

    func setEnabled(id: String, _ on: Bool) {
        lock.lock(); defer { lock.unlock() }
        if let i = custom.firstIndex(where: { $0.id == id }) {
            custom[i].enabled = on
            persistLocked()
            return
        }
        guard Self.builtins().contains(where: { $0.id == id }) else { return }
        var disabled = Set(UserDefaults.standard.stringArray(forKey: overridesKey) ?? [])
        if on { disabled.remove(id) } else { disabled.insert(id) }
        UserDefaults.standard.set(disabled.sorted(), forKey: overridesKey)
    }

    func removeAll() {
        lock.lock(); defer { lock.unlock() }
        custom = []
        persistLocked()
    }

    @discardableResult
    func replaceAll(_ incoming: [CayChapterRule]) -> Int {
        let valid = incoming.filter { $0.validationError() == nil }
        lock.lock(); defer { lock.unlock() }
        custom = valid.filter { !$0.builtin }
        persistLocked()
        return valid.count
    }
}

nonisolated final class CayReplaceRuleStore: @unchecked Sendable {
    static let shared = CayReplaceRuleStore()

    private let lock = NSLock()
    private let fileURL: URL
    private var custom: [CayReplaceRule] = []
    private var compiled: [String: NSRegularExpression] = [:]

    private struct FileBody: Codable {
        var cay: String
        var rules: [CayReplaceRule]
    }

    init(fileURL: URL = AppPaths.root.appendingPathComponent("cay-replace-rules.json")) {
        self.fileURL = fileURL
        load()
    }

    private func load() {
        lock.lock(); defer { lock.unlock() }
        guard let data = try? Data(contentsOf: fileURL) else { custom = []; return }
        guard let body = try? JSONDecoder().decode(FileBody.self, from: data), body.cay == CayReplaceRule.fileTag else {
            custom = []
            return
        }
        custom = body.rules.filter { $0.validationError() == nil }
    }

    private func persistLocked() {
        let body = FileBody(cay: CayReplaceRule.fileTag, rules: custom)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? enc.encode(body) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    static func builtins() -> [CayReplaceRule] {
        [
            CayReplaceRule(id: "cay.replace.ad", name: "删除广告行",
                           pattern: #"(?i)(本书来自|本书由|免费阅读|免费小说|最新章节|章节错误|内容举报|请收藏本站|求收藏|求月票|求推荐票|加入书架|笔趣阁|铅笔小说|txt下载|无弹窗|全文阅读|请记住本书首发域名)"#,
                           mode: .removeLine, builtin: true),
            CayReplaceRule(id: "cay.replace.footer", name: "删除页眉页脚",
                           pattern: #"(?i)^(.*?)(上一章|下一章|返回目录|返回首页|加入书签|章节报错|更新最快|无错章节).*$"#,
                           mode: .removeLine, builtin: true),
            CayReplaceRule(id: "cay.replace.site", name: "删除站点水印",
                           pattern: #"(?i)(www\.[a-z0-9\-]+\.(com|net|cc|org|cn)|[a-z0-9\-]+\.(com|net|cc|org)/)"#,
                           mode: .removeLine, builtin: true),
            CayReplaceRule(id: "cay.replace.note", name: "删除作者提示",
                           pattern: #"(?i)^(.*?)(作者的话|作者有话说|未完待续.*|求读者支持).*$"#,
                           mode: .removeLine, builtin: true),
            CayReplaceRule(id: "cay.replace.space", name: "压缩多余空格",
                           pattern: #"[ \t　]{2,}"#,
                           replacement: " ", mode: .replace, builtin: true)
        ]
    }

    private let overridesKey = "cay.replaceRuleDisabled"

    func rules() -> [CayReplaceRule] {
        lock.lock(); defer { lock.unlock() }
        let disabled = Set(UserDefaults.standard.stringArray(forKey: overridesKey) ?? [])
        return Self.builtins().map { rule in
            var copy = rule
            copy.enabled = !disabled.contains(rule.id)
            return copy
        } + custom
    }

    func activeRules() -> [CayReplaceRule] {
        rules().filter { $0.enabled }
    }

    func customRules() -> [CayReplaceRule] {
        lock.lock(); defer { lock.unlock() }
        return custom
    }

    func regex(for rule: CayReplaceRule) -> NSRegularExpression? {
        lock.lock(); defer { lock.unlock() }
        if let re = compiled[rule.id] { return re }
        guard let re = try? NSRegularExpression(pattern: rule.pattern) else { return nil }
        compiled[rule.id] = re
        return re
    }

    func upsert(_ rule: CayReplaceRule) throws {
        if let reason = rule.validationError() { throw CayReadingRuleError.invalid(reason) }
        lock.lock(); defer { lock.unlock() }
        if let i = custom.firstIndex(where: { $0.id == rule.id }) { custom[i] = rule } else { custom.append(rule) }
        compiled[rule.id] = try? NSRegularExpression(pattern: rule.pattern)
        persistLocked()
    }

    func remove(id: String) {
        lock.lock(); defer { lock.unlock() }
        custom.removeAll { $0.id == id }
        compiled[id] = nil
        persistLocked()
    }

    func setEnabled(id: String, _ on: Bool) {
        lock.lock(); defer { lock.unlock() }
        if let i = custom.firstIndex(where: { $0.id == id }) {
            custom[i].enabled = on
            persistLocked()
            return
        }
        guard Self.builtins().contains(where: { $0.id == id }) else { return }
        var disabled = Set(UserDefaults.standard.stringArray(forKey: overridesKey) ?? [])
        if on { disabled.remove(id) } else { disabled.insert(id) }
        UserDefaults.standard.set(disabled.sorted(), forKey: overridesKey)
    }

    func removeAll() {
        lock.lock(); defer { lock.unlock() }
        custom = []
        persistLocked()
    }

    @discardableResult
    func replaceAll(_ incoming: [CayReplaceRule]) -> Int {
        let valid = incoming.filter { $0.validationError() == nil }
        lock.lock(); defer { lock.unlock() }
        custom = valid.filter { !$0.builtin }
        compiled = [:]
        persistLocked()
        return valid.count
    }
}

nonisolated enum CayReadingRuleError: LocalizedError {
    case invalid(String)
    var errorDescription: String? {
        switch self { case .invalid(let s): return s }
    }
}
