import Foundation
import JavaScriptCore

// MARK: - 规则：只负责「匹配什么」

/// 正则规则。匹配在阅读器 WebView 内执行（`reader-ext.js`），使用 JavaScript `RegExp`。
/// 规则本身没有外观，由绑定它的「样式」决定如何呈现。
struct HighlightRule: Codable, Identifiable, Equatable, Hashable {
    /// 用户可选的 RegExp 标志；`g`、`d` 由引擎管理。
    static let userFlags: [Character] = ["i", "m", "s", "u", "v"]

    var id: String
    var name: String
    var enabled: Bool
    var pattern: String
    var flags: String
    /// 单次命中跨越段落时只高亮到段落末尾
    var noCrossParagraph: Bool
    /// 可选 JS：`return { match(m, ctx) { … } }`
    var script: String
    /// 编辑页预览用的示例文本
    var sample: String

    init(
        id: String = "rule-" + UUID().uuidString.lowercased(),
        name: String,
        pattern: String,
        flags: String = "",
        sample: String = "",
        script: String = "",
        enabled: Bool = true,
        noCrossParagraph: Bool = true
    ) {
        self.id = id
        self.name = name
        self.enabled = enabled
        self.pattern = pattern
        self.flags = Self.normalizedFlags(flags)
        self.noCrossParagraph = noCrossParagraph
        self.script = script
        self.sample = sample
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? "规则"
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        pattern = try container.decode(String.self, forKey: .pattern)
        flags = Self.normalizedFlags(try container.decodeIfPresent(String.self, forKey: .flags) ?? "")
        noCrossParagraph = try container.decodeIfPresent(Bool.self, forKey: .noCrossParagraph) ?? true
        script = try container.decodeIfPresent(String.self, forKey: .script) ?? ""
        sample = try container.decodeIfPresent(String.self, forKey: .sample) ?? ""
    }

    static func normalizedFlags(_ flags: String) -> String {
        var result = String(userFlags.filter { flags.contains($0) })
        if result.contains("v") { result.removeAll { $0 == "u" } }
        return result
    }

    var hasScript: Bool { !script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var isBuiltin: Bool { id.hasPrefix("builtin-") }
}

// MARK: - 样式：负责「长什么样」，可绑定多条规则

/// 样式 = 一段原生 CSS（嵌套在 `.hls-<id>` 内）+ 可选 JS，绑定任意多条规则。
/// 一条规则同一时间只属于一个样式。
struct HighlightStyle: Codable, Identifiable, Equatable, Hashable {
    var id: String
    var name: String
    /// 一句话描述样式的视觉手法
    var summary: String
    var enabled: Bool
    var css: String
    /// 可选 JS：`return { decorate(el, m, ctx) { … } }`
    var script: String
    var ruleIDs: [String]

    init(
        id: String = "style-" + UUID().uuidString.lowercased(),
        name: String,
        summary: String = "",
        css: String,
        script: String = "",
        ruleIDs: [String] = [],
        enabled: Bool = true
    ) {
        self.id = id
        self.name = name
        self.summary = summary
        self.enabled = enabled
        self.css = css
        self.script = script
        self.ruleIDs = ruleIDs
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? "样式"
        summary = try container.decodeIfPresent(String.self, forKey: .summary) ?? ""
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        css = try container.decodeIfPresent(String.self, forKey: .css) ?? ""
        script = try container.decodeIfPresent(String.self, forKey: .script) ?? ""
        ruleIDs = try container.decodeIfPresent([String].self, forKey: .ruleIDs) ?? []
    }

    var hasScript: Bool { !script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var isBuiltin: Bool { id.hasPrefix("builtin-") }
}

/// 正文片段：作用于整个正文、不绑定规则的 CSS / JS（如首字下沉）。可以有多个，各自开关。
struct ReaderBodySnippet: Codable, Identifiable, Equatable, Hashable {
    var id: String
    var name: String
    var summary: String
    var enabled: Bool
    var css: String
    /// 可选 JS：`return { paragraph(p, ctx) { … }, chapter(section, ctx) { … } }`
    var script: String

    init(
        id: String = "snippet-" + UUID().uuidString.lowercased(),
        name: String,
        summary: String = "",
        css: String,
        script: String = "",
        enabled: Bool = true
    ) {
        self.id = id
        self.name = name
        self.summary = summary
        self.enabled = enabled
        self.css = css
        self.script = script
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? "正文片段"
        summary = try container.decodeIfPresent(String.self, forKey: .summary) ?? ""
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        css = try container.decodeIfPresent(String.self, forKey: .css) ?? ""
        script = try container.decodeIfPresent(String.self, forKey: .script) ?? ""
    }

    var hasScript: Bool { !script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var isBuiltin: Bool { id.hasPrefix("builtin-") }
    var isEffective: Bool {
        enabled && (hasScript || !css.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
}

// MARK: - 高亮库

struct HighlightLibrary: Codable, Equatable, Hashable {
    var enabled: Bool
    var styles: [HighlightStyle]
    var rules: [HighlightRule]
    var snippets: [ReaderBodySnippet]

    init(enabled: Bool, styles: [HighlightStyle], rules: [HighlightRule], snippets: [ReaderBodySnippet] = []) {
        self.enabled = enabled
        self.styles = styles
        self.rules = rules
        self.snippets = snippets
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        styles = try container.decodeIfPresent([HighlightStyle].self, forKey: .styles) ?? []
        rules = try container.decodeIfPresent([HighlightRule].self, forKey: .rules) ?? []
        snippets = try container.decodeIfPresent([ReaderBodySnippet].self, forKey: .snippets) ?? []
    }

    /// 生效中的一条规则及其样式
    struct ActiveRule: Equatable {
        let rule: HighlightRule
        let styleID: String
    }

    /// 实际下发到阅读页的内容：只包含已启用样式所绑定的已启用规则，顺序 = 样式顺序 → 绑定顺序（靠前者在外层）。
    struct Resolved: Equatable {
        var rules: [ActiveRule]
        var styles: [HighlightStyle]
        var snippets: [ReaderBodySnippet]

        static let empty = Resolved(rules: [], styles: [], snippets: [])

        var isEmpty: Bool { rules.isEmpty && snippets.isEmpty }
    }

    func resolved() -> Resolved {
        let snippets = snippets.filter(\.isEffective)
        guard enabled else { return Resolved(rules: [], styles: [], snippets: snippets) }
        let rulesByID = Dictionary(rules.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var activeRules: [ActiveRule] = []
        var seen = Set<String>()
        var activeStyles: [HighlightStyle] = []
        for style in styles where style.enabled {
            var hasRule = false
            for ruleID in style.ruleIDs where !seen.contains(ruleID) {
                guard let rule = rulesByID[ruleID], rule.enabled, !rule.pattern.isEmpty else { continue }
                seen.insert(ruleID)
                activeRules.append(ActiveRule(rule: rule, styleID: style.id))
                hasRule = true
            }
            if hasRule { activeStyles.append(style) }
        }
        return Resolved(rules: activeRules, styles: activeStyles, snippets: snippets)
    }

    func style(boundTo ruleID: String) -> HighlightStyle? {
        styles.first { $0.ruleIDs.contains(ruleID) }
    }

    /// 把规则绑定到某个样式（nil 表示解绑）；规则会从原样式中移除。
    mutating func bind(ruleID: String, to styleID: String?) {
        for index in styles.indices {
            styles[index].ruleIDs.removeAll { $0 == ruleID }
        }
        if let styleID, let index = styles.firstIndex(where: { $0.id == styleID }) {
            styles[index].ruleIDs.append(ruleID)
        }
    }

    /// 写入（新增或替换）一个样式，并保证它绑定的规则不再属于其他样式。
    mutating func upsert(_ style: HighlightStyle) {
        for index in styles.indices where styles[index].id != style.id {
            styles[index].ruleIDs.removeAll { style.ruleIDs.contains($0) }
        }
        if let index = styles.firstIndex(where: { $0.id == style.id }) {
            styles[index] = style
        } else {
            styles.append(style)
        }
    }

    mutating func upsert(_ rule: HighlightRule, styleID: String?) {
        if let index = rules.firstIndex(where: { $0.id == rule.id }) {
            rules[index] = rule
        } else {
            rules.append(rule)
        }
        if style(boundTo: rule.id)?.id != styleID {
            bind(ruleID: rule.id, to: styleID)
        }
    }

    mutating func removeRule(id: String) {
        rules.removeAll { $0.id == id }
        bind(ruleID: id, to: nil)
    }

    mutating func removeStyle(id: String) {
        styles.removeAll { $0.id == id }
    }

    mutating func upsert(_ snippet: ReaderBodySnippet) {
        if let index = snippets.firstIndex(where: { $0.id == snippet.id }) {
            snippets[index] = snippet
        } else {
            snippets.append(snippet)
        }
    }

    mutating func removeSnippet(id: String) {
        snippets.removeAll { $0.id == id }
    }

    /// 补齐缺失的内置样式与规则（不覆盖用户的修改），并清理指向不存在规则的绑定。
    func mergedWithBuiltins() -> HighlightLibrary {
        var merged = self
        let existingRules = Dictionary(merged.rules.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        merged.rules = Self.builtin.rules.map { existingRules[$0.id] ?? $0 } + merged.rules.filter { !$0.isBuiltin }

        // 已下架的内置样式不再保留
        let builtinStyleIDs = Set(Self.builtin.styles.map(\.id))
        merged.styles.removeAll { $0.isBuiltin && !builtinStyleIDs.contains($0.id) }
        let styleIDs = Set(merged.styles.map(\.id))
        for builtin in Self.builtin.styles where !styleIDs.contains(builtin.id) {
            var style = builtin
            // 新补入的内置样式只绑定当前没有归属的规则
            style.ruleIDs = builtin.ruleIDs.filter { id in merged.style(boundTo: id) == nil }
            merged.styles.append(style)
        }
        let existingSnippets = Dictionary(merged.snippets.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        merged.snippets = Self.builtin.snippets.map { existingSnippets[$0.id] ?? $0 } + merged.snippets.filter { !$0.isBuiltin }

        let validRuleIDs = Set(merged.rules.map(\.id))
        for index in merged.styles.indices {
            var seen = Set<String>()
            merged.styles[index].ruleIDs = merged.styles[index].ruleIDs.filter { validRuleIDs.contains($0) && seen.insert($0).inserted }
        }
        return merged
    }

    func builtinRule(id: String) -> HighlightRule? { Self.builtin.rules.first { $0.id == id } }
    func builtinStyle(id: String) -> HighlightStyle? { Self.builtin.styles.first { $0.id == id } }
    func builtinSnippet(id: String) -> ReaderBodySnippet? { Self.builtin.snippets.first { $0.id == id } }
}

// MARK: - 内置

extension HighlightLibrary {
    static let builtin = HighlightLibrary(
        enabled: true,
        styles: HighlightBuiltins.all,
        rules: HighlightBuiltins.rules,
        snippets: HighlightBuiltins.snippets
    )
}

/// 内置四组：对话、心声、提示、书名。
/// 风格克制：只用颜色、字重、细线和浅底色，不变形、不加阴影、不改行盒，任何翻页模式下都不影响分页。
/// 内置规则统一使用命名捕获组 open / text / close，样式据此分别处理标点与正文。
enum HighlightBuiltins {
    static let rules: [HighlightRule] = [
        HighlightRule(
            id: "builtin-dialogue",
            name: "对话",
            pattern: #"(?<open>[“「])(?<text>[^“”「」\n]*)(?<close>[”」])"#,
            sample: "“雨要下到天明了。”"
        ),
        HighlightRule(
            id: "builtin-inner",
            name: "心声",
            pattern: #"(?<open>[‘『])(?<text>[^‘’『』\n]*)(?<close>[’』])"#,
            sample: "‘他终究没有回头。’"
        ),
        HighlightRule(
            id: "builtin-notice",
            name: "提示",
            pattern: #"(?<open>【)(?<text>[^【】\n]*)(?<close>】)"#,
            sample: "【残卷·其三】"
        ),
        HighlightRule(
            id: "builtin-book-title",
            name: "书名",
            pattern: #"(?<open>《)(?<text>[^《》\n]+)(?<close>》)"#,
            sample: "《山海经》"
        ),
    ]

    static let all: [HighlightStyle] = [
        HighlightStyle(
            id: "builtin-ink-blue",
            name: "蓝墨",
            summary: "话语换成深蓝墨色",
            css: """
            color: light-dark(#2E4A6B, #A8C1DC);
            """,
            ruleIDs: ["builtin-dialogue"]
        ),
        HighlightStyle(
            id: "builtin-ink-light",
            name: "淡墨",
            summary: "心里话颜色调淡，和说出口的话区分开",
            css: """
            color: light-dark(#7A7268, #9E978E);
            """,
            ruleIDs: ["builtin-inner"]
        ),
        HighlightStyle(
            id: "builtin-tint",
            name: "浅底",
            summary: "淡黄底色，括号变浅",
            css: """
            padding-inline: .15em;
            background: light-dark(rgb(196 150 60 / .14), rgb(214 176 100 / .16));
            border-radius: .2em;
            box-decoration-break: clone;
            -webkit-box-decoration-break: clone;

            & > [data-g-name="open"],
            & > [data-g-name="close"] {
              color: light-dark(rgb(0 0 0 / .35), rgb(255 255 255 / .35));
            }
            """,
            ruleIDs: ["builtin-notice"]
        ),
        HighlightStyle(
            id: "builtin-underline",
            name: "细线",
            summary: "书名下加一道细线，书名号变浅",
            css: """
            & > [data-g-name="text"] {
              text-decoration: underline;
              text-decoration-thickness: 1px;
              text-decoration-color: light-dark(rgb(0 0 0 / .4), rgb(255 255 255 / .4));
              text-underline-offset: .2em;
            }
            & > [data-g-name="open"],
            & > [data-g-name="close"] {
              color: light-dark(rgb(0 0 0 / .35), rgb(255 255 255 / .35));
            }
            """,
            ruleIDs: ["builtin-book-title"]
        ),
    ]

    /// 正文片段用例。注意：不要用伪元素在章末追加独立成块的内容，翻页时可能产生没有正文的空页。
    static let snippets: [ReaderBodySnippet] = [
        ReaderBodySnippet(
            id: "builtin-first-no-indent",
            name: "章首不缩进",
            summary: "每章第一段顶格，纸书的常见排法",
            css: """
            .chapter-body > .para:first-child {
              text-indent: 0;
            }
            """,
            enabled: false
        ),
        ReaderBodySnippet(
            id: "builtin-initial",
            name: "首字下沉",
            summary: "每章第一个字放大，占两行",
            css: """
            .chapter-body > .para:first-child {
              text-indent: 0;
            }
            .chapter-body > .para:first-child::first-letter {
              float: left;
              font-size: 2.2em;
              line-height: 1;
              margin: .08em .08em 0 0;
            }
            """,
            enabled: false
        ),
        ReaderBodySnippet(
            id: "builtin-scene-center",
            name: "分隔行居中",
            summary: "把 ***、——— 这类分隔行居中并调淡",
            css: """
            .para.qr-scene-break {
              text-align: center;
              text-indent: 0;
              letter-spacing: .4em;
              color: var(--reader-muted);
            }
            """,
            script: #"""
            return {
              paragraph(p) {
                const text = p.textContent.trim();
                if (/^[\s*＊\-—–=~～·•◇◆○●#＃]{3,}$/.test(text)) p.classList.add("qr-scene-break");
              }
            };
            """#,
            enabled: false
        ),
    ]

    /// 预览用的默认正文：覆盖全部内置规则与正文用例
    static let previewText = """
    雨从傍晚一直下到深夜。“雨要下到天明了。”林砚把伞靠在门边，‘他终究没有回头。’
    【残卷·其三】案上摊着一卷《山海经》，墨迹未干。
    ＊＊＊
    """
}

// MARK: - 校验

/// 用 JavaScriptCore 校验语法。iOS 上 JSContext 与 WKWebView 使用同一个引擎，结果与阅读页一致。
enum HighlightRuleValidator {
    static func regexError(pattern: String, flags: String) -> String? {
        guard !pattern.isEmpty else { return "正则为空" }
        return evaluate(
            "new RegExp(__pattern, __flags + 'gd'); null",
            values: ["__pattern": pattern, "__flags": HighlightRule.normalizedFlags(flags)]
        )
    }

    private static var regexErrorCache: [String: String?] = [:]

    static func cachedRegexError(pattern: String, flags: String) -> String? {
        let key = "\(flags)\u{0}\(pattern)"
        if let cached = regexErrorCache[key] { return cached }
        let error = regexError(pattern: pattern, flags: flags)
        if regexErrorCache.count > 256 { regexErrorCache.removeAll() }
        regexErrorCache[key] = error
        return error
    }

    /// 脚本会作为 `function (api) { <script> }` 的函数体执行；这里只编译不执行。
    static func scriptError(_ script: String) -> String? {
        guard !script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return evaluate("new Function('api', __script); null", values: ["__script": script])
    }

    private static var scriptErrorCache: [String: String?] = [:]

    static func cachedScriptError(_ script: String) -> String? {
        if let cached = scriptErrorCache[script] { return cached }
        let error = scriptError(script)
        if scriptErrorCache.count > 64 { scriptErrorCache.removeAll() }
        scriptErrorCache[script] = error
        return error
    }

    private static func evaluate(_ source: String, values: [String: String]) -> String? {
        guard let context = JSContext() else { return "无法创建 JavaScript 环境" }
        var message: String?
        context.exceptionHandler = { _, exception in
            message = exception?.toString()
        }
        for (key, value) in values {
            context.setObject(value, forKeyedSubscript: key as NSString)
        }
        context.evaluateScript(source)
        return message
    }
}
