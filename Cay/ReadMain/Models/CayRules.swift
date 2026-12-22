import Foundation

// MARK: - Cay 规则模型（公共）
//
// 全工程共用的 Cay 规则数据结构。命名规范：cay 短名。
// 书源文件格式：`.cay`（文件头魔数 CAYENC1）。
//
// 规则表达式语法：
//   @css:<选择器>@<方法>   CSS 选择器提取
//   @json:<JSONPath>       JSON 路径提取
//   @regex:<正则>          正则提取
//   @js:<代码>             JavaScript 求值
//   `||`                   回退（取第一个非空）
//   `&&`                   合并
//   `{{模板}}`             模板插值（baseUrl / key / page / book.url / chapter.id …）
//
// 规则对象形式（可选后处理链，顺序固定）：
//   { "rule": "...", "replace": [["正则","替换"]], "join": "...", "js": "...", "prefix": "...", "suffix": "..." }

nonisolated enum CayRule: Codable {
    case text(String)
    case object(CayRuleObject)

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let s = try? c.decode(String.self) { self = .text(s); return }
        if let o = try? c.decode(CayRuleObject.self) { self = .object(o); return }
        self = .text("")
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .text(let s): try c.encode(s)
        case .object(let o): try c.encode(o)
        }
    }

    var raw: String {
        switch self {
        case .text(let s): return s
        case .object(let o): return o.rule ?? ""
        }
    }

    var object: CayRuleObject? {
        if case .object(let o) = self { return o }
        return nil
    }
}

nonisolated struct CayRuleObject: Codable {
    var rule: String?
    var replace: [[String]]?
    var join: String?
    var js: String?
    var prefix: String?
    var suffix: String?

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rule = try? c.decodeIfPresent(String.self, forKey: .rule)
        join = try? c.decodeIfPresent(String.self, forKey: .join)
        js = try? c.decodeIfPresent(String.self, forKey: .js)
        prefix = try? c.decodeIfPresent(String.self, forKey: .prefix)
        suffix = try? c.decodeIfPresent(String.self, forKey: .suffix)
        
        if let pairs = try? c.decodeIfPresent([[String]].self, forKey: .replace) {
            replace = pairs
        } else if let flat = try? c.decodeIfPresent([String].self, forKey: .replace), flat.count >= 2 {
            replace = [flat]
        } else {
            replace = nil
        }
    }
}

nonisolated struct CayRequestSpec: Codable {
    var url: String
    var method: String?
    var headers: [String: String]?
    var body: String?
    var charset: String?
    
    
    var timeout: Double?
}

nonisolated enum CayRequestValue: Codable {
    case text(String)
    case spec(CayRequestSpec)

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let s = try? c.decode(String.self) { self = .text(s); return }
        self = .spec(try c.decode(CayRequestSpec.self))
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .text(let s): try c.encode(s)
        case .spec(let s): try c.encode(s)
        }
    }

    var urlString: String {
        switch self {
        case .text(let s): return s
        case .spec(let s): return s.url
        }
    }

    var spec: CayRequestSpec {
        switch self {
        case .text(let s): return CayRequestSpec(url: s)
        case .spec(let s): return s
        }
    }
}

nonisolated struct CayOperation: Codable {
    var call: String?
    var request: CayRequestValue?
    var parse: String?
    var list: CayRule?
    var fields: [String: CayRule]?
    var meta: [String: CayRule]?
    var error: CayRule?

    // MARK: cay 扩展字段

    /// 校验关键词（搜索源自检用）。
    var checkKeyWord: String?
    /// 事件监听 JS。
    var eventListener: String?
    /// 章节标题格式化 JS。
    var formatJs: String?
    /// 下一页地址规则。
    var nextUrl: String?
}


nonisolated struct CayContentOperation: Codable {
    var call: String?
    var request: CayRequestValue?
    var parse: String?
    var error: CayRule?
    var text: CayRule?
    var title: CayRule?
    var authorNote: CayRule?
    var format: String?
    var paragraphBase: Int?
    var skipEmpty: Bool?
    var replace: [[String]]?

    // MARK: cay 扩展字段

    /// 图片解密 JS。
    var imageDecode: String?
    /// 事件监听回调 JS。
    var callBackJs: String?
    /// 付费内容购买操作。
    var payAction: String?
    /// 图片样式（DEFAULT / FULL）。
    var imageStyle: String?
    /// 正文多页下一页规则（模板或 @json:/@css:/@regex: 规则；为空则单页）。
    var nextUrl: String?

    /// 空操作（编辑页新建规则时用）。
    ///
    /// 注意：本类型实现了 `init(from:)`，成员初始化器不再合成，
    /// 因此这里显式提供无参初始化。
    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        call = try? c.decodeIfPresent(String.self, forKey: .call)
        request = try? c.decodeIfPresent(CayRequestValue.self, forKey: .request)
        parse = try? c.decodeIfPresent(String.self, forKey: .parse)
        error = try? c.decodeIfPresent(CayRule.self, forKey: .error)
        text = try? c.decodeIfPresent(CayRule.self, forKey: .text)
        title = try? c.decodeIfPresent(CayRule.self, forKey: .title)
        authorNote = try? c.decodeIfPresent(CayRule.self, forKey: .authorNote)
        format = try? c.decodeIfPresent(String.self, forKey: .format)
        paragraphBase = try? c.decodeIfPresent(Int.self, forKey: .paragraphBase)
        skipEmpty = try? c.decodeIfPresent(Bool.self, forKey: .skipEmpty)
        nextUrl = try? c.decodeIfPresent(String.self, forKey: .nextUrl)
        if let pairs = try? c.decodeIfPresent([[String]].self, forKey: .replace) {
            replace = pairs
        } else if let flat = try? c.decodeIfPresent([String].self, forKey: .replace), flat.count >= 2 {
            replace = [flat]
        } else {
            replace = nil
        }
    }
}

nonisolated enum CayMediaType: String, Codable, CaseIterable, @unchecked Sendable {
    case text, video, comic, audio

    init?(bookSourceType value: Int) {
        switch value {
        case 0: self = .text
        case 1: self = .video
        case 2: self = .comic
        case 3: self = .audio
        default: return nil
        }
    }

    var bookSourceType: Int {
        switch self {
        case .text: return 0
        case .video: return 1
        case .comic: return 2
        case .audio: return 3
        }
    }

    var title: String {
        switch self {
        case .text: return "文本"
        case .video: return "视频"
        case .comic: return "漫画"
        case .audio: return "音频"
        }
    }
}
// MARK: - Cay 操作字段访问
//
// Cay 规则的字段写在 operation 的 `fields` 字典里（字段名 → 规则）。
// 这里提供按 Cay 字段名的便捷访问，UI 与引擎共用同一套命名。

nonisolated extension CayOperation {

    /// 取字段规则（原始表达式）。
    func field(_ key: String) -> CayRule? { fields?[key] }

    /// 请求 URL 文本（`request`）。
    var requestURL: String? { request?.urlString }

    /// 请求方法。
    var requestMethod: String { request?.spec.method ?? "GET" }
}

nonisolated extension CayContentOperation {

    /// 取字段规则（原始表达式）。
    func field(_ key: String) -> CayRule? { text }

    /// 请求 URL 文本（`request`）。
    var requestURL: String? { request?.urlString }
}

// MARK: - Cay 请求头访问
//
// Cay 书源的请求头是 `[String: String]` 字典；UI 的表单控件需要字符串形式，
// 这里提供 JSON 编码后的字符串访问与可写回接口。

nonisolated extension BookSource {
    /// 请求头的 JSON 字符串形式（UI 表单用）。
    var headersJSON: String? {
        get {
            guard let headers, !headers.isEmpty else { return nil }
            guard let data = try? JSONSerialization.data(withJSONObject: headers, options: [.sortedKeys]),
                  let str = String(data: data, encoding: .utf8) else { return nil }
            return str
        }
        set {
            guard let newValue, !newValue.isEmpty else { headers = nil; return }
            guard let data = newValue.data(using: .utf8),
                  let dict = (try? JSONSerialization.jsonObject(with: data)) as? [String: String] else { return }
            headers = dict
        }
    }
}

// MARK: - Cay 字段读写（operation.fields 的便捷视图）
//
// Cay 的规则字段写在 operation 的 `fields` 字典里，键名就是 Cay 规范里的字段名：
//   name / author / url / cover / intro / kind / lastChapter / wordCount /
//   title / id / isVolume / isVip / status / tocUrl / updateTime / checkKeyWord
//
// 下面提供同名可读写属性，UI 与引擎都用这一套命名。

nonisolated extension CayOperation {

    /// 读取字段原始表达式。
    private func raw(_ key: String) -> String? {
        guard let r = fields?[key] else { return nil }
        let s = r.raw
        return s.isEmpty ? nil : s
    }

    /// 写入字段（空串视为删除）。
    private mutating func set(_ key: String, _ value: String?) {
        var f = fields ?? [:]
        if let value, !value.isEmpty {
            f[key] = .text(value)
        } else {
            f.removeValue(forKey: key)
        }
        fields = f.isEmpty ? nil : f
    }

    /// 列表定位规则文本。
    var listText: String? {
        get { guard let l = list else { return nil }; let s = l.raw; return s.isEmpty ? nil : s }
        set { list = (newValue?.isEmpty == false) ? .text(newValue!) : nil }
    }

    var name: String? { get { raw("name") } set { set("name", newValue) } }
    var author: String? { get { raw("author") } set { set("author", newValue) } }
    var url: String? { get { raw("url") } set { set("url", newValue) } }
    var cover: String? { get { raw("cover") } set { set("cover", newValue) } }
    var intro: String? { get { raw("intro") } set { set("intro", newValue) } }
    var kind: String? { get { raw("kind") } set { set("kind", newValue) } }
    var status: String? { get { raw("status") } set { set("status", newValue) } }
    var lastChapter: String? { get { raw("lastChapter") } set { set("lastChapter", newValue) } }
    var wordCount: String? { get { raw("wordCount") } set { set("wordCount", newValue) } }
    var title: String? { get { raw("title") } set { set("title", newValue) } }
    var id: String? { get { raw("id") } set { set("id", newValue) } }
    var isVolume: String? { get { raw("isVolume") } set { set("isVolume", newValue) } }
    var isVip: String? { get { raw("isVip") } set { set("isVip", newValue) } }
    var tocUrl: String? { get { raw("tocUrl") } set { set("tocUrl", newValue) } }
    var updateTime: String? { get { raw("updateTime") } set { set("updateTime", newValue) } }
    /// 段评页面 URL（段评入口用）。
    var reviewUrl: String? { get { raw("reviewUrl") } set { set("reviewUrl", newValue) } }
}

nonisolated extension CayContentOperation {

    /// 正文规则文本。
    var contentText: String? {
        get { guard let t = text else { return nil }; let s = t.raw; return s.isEmpty ? nil : s }
        set { text = (newValue?.isEmpty == false) ? .text(newValue!) : nil }
    }

    /// 章节标题规则文本。
    var contentTitle: String? {
        get { guard let t = title else { return nil }; let s = t.raw; return s.isEmpty ? nil : s }
        set { title = (newValue?.isEmpty == false) ? .text(newValue!) : nil }
    }
}

// MARK: - Cay 字段统一读写
//
// 书源编辑页按 Cay 字段名读写规则：部分字段是 operation 的独立属性
// （request / list / parse 等），其余是 `fields` 字典的键。
// 这里提供统一入口，UI 只需给字段名。

nonisolated extension CayOperation {

    /// 读取字段（先查独立属性，再查 fields 字典）。
    func fieldText(_ key: String) -> String? {
        switch key {
        case "list": return listText
        case "parse": return parse
        case "formatJs": return formatJs
        case "eventListener": return eventListener
        case "nextUrl": return nextUrl
        case "checkKeyWord": return checkKeyWord
        default: return raw(key)
        }
    }

    /// 写入字段（空串视为删除）。
    mutating func setField(_ key: String, _ value: String?) {
        let text = (value?.isEmpty == false) ? value : nil
        switch key {
        case "list": listText = text; return
        case "parse": parse = text; return
        case "formatJs": formatJs = text; return
        case "eventListener": eventListener = text; return
        case "nextUrl": nextUrl = text; return
        case "checkKeyWord": checkKeyWord = text; return
        default: set(key, text); return
        }
    }

    /// 写入字段并返回新值（不修改自身，便于在 Binding 闭包里使用）。
    func applyingField(_ key: String, _ value: String?) -> CayOperation {
        var copy = self
        copy.setField(key, value)
        return copy
    }
}

nonisolated extension CayContentOperation {

    /// 读取字段（text / title / parse / format / image* 等）。
    func fieldText(_ key: String) -> String? {
        switch key {
        case "content": return contentText
        case "title": return contentTitle
        case "parse": return parse
        case "format": return format
        case "imageStyle": return imageStyle
        case "imageDecode": return imageDecode
        case "payAction": return payAction
        case "callBackJs": return callBackJs
        case "authorNote": return authorNote?.raw
        default: return nil
        }
    }

    /// 写入字段并返回新值（不修改自身，便于在 Binding 闭包里使用）。
    func applyingField(_ key: String, _ value: String?) -> CayContentOperation {
        var copy = self
        copy.setField(key, value)
        return copy
    }

    /// 写入字段（空串视为删除）。
    mutating func setField(_ key: String, _ value: String?) {
        let text = (value?.isEmpty == false) ? value : nil
        switch key {
        case "content": contentText = text; return
        case "title": contentTitle = text; return
        case "parse": parse = text; return
        case "format": format = text; return
        case "authorNote": authorNote = (text?.isEmpty == false) ? .text(text!) : nil; return
        case "paragraphBase":
            if let t = text, let n = Int(t) { paragraphBase = n } else if text == nil { paragraphBase = nil }
            return
        case "skipEmpty":
            if let t = text { skipEmpty = Bool(t.lowercased()) ?? (t == "1") } else { skipEmpty = nil }
            return
        case "imageStyle": imageStyle = text; return
        case "imageDecode": imageDecode = text; return
        case "payAction": payAction = text; return
        case "callBackJs": callBackJs = text; return
        default: return
        }
    }
}

// MARK: - 书源变量存取
//
// 书源级变量（source variable）由状态存储统一管理。

nonisolated extension BookSource {

    /// 读取书源变量。
    static func sourceVariable(forUrl url: String) -> String? {
        guard !url.isEmpty else { return nil }
        return CayStateStore.shared.getSourceVariable(sourceKey: url)
    }

    /// 写入书源变量（空串视为删除）。
    static func setSourceVariable(_ value: String?, forUrl url: String) {
        guard !url.isEmpty else { return }
        let cleaned = (value?.isEmpty == false) ? value : nil
        CayStateStore.shared.putSourceVariable(sourceKey: url, value: cleaned)
    }
}
