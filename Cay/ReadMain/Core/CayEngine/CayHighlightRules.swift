import Foundation











nonisolated struct CayHighlightRule: Codable, Identifiable, Equatable {
    static let idPrefix = "cau."
    static let fileTag = "highlight-rules/1"
    static let maxPatternLength = 500

    
    var id: String
    var name: String
    
    var pattern: String
    
    var flags: String = ""
    
    var styleId: String
    
    var acrossParagraphs: Bool = false
    var enabled: Bool = true
    var note: String? = nil

    init(id: String, name: String, pattern: String, flags: String = "", styleId: String,
         acrossParagraphs: Bool = false, enabled: Bool = true, note: String? = nil) {
        self.id = id; self.name = name; self.pattern = pattern; self.flags = flags
        self.styleId = styleId; self.acrossParagraphs = acrossParagraphs
        self.enabled = enabled; self.note = note
    }

    
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        pattern = try c.decode(String.self, forKey: .pattern)
        styleId = try c.decode(String.self, forKey: .styleId)
        flags = try c.decodeIfPresent(String.self, forKey: .flags) ?? ""
        acrossParagraphs = try c.decodeIfPresent(Bool.self, forKey: .acrossParagraphs) ?? false
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        note = try c.decodeIfPresent(String.self, forKey: .note)
    }

    static func makeId() -> String {
        idPrefix + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(10).lowercased()
    }

    var regexOptions: NSRegularExpression.Options {
        var o: NSRegularExpression.Options = []
        if flags.contains("i") { o.insert(.caseInsensitive) }
        if flags.contains("m") { o.insert(.anchorsMatchLines) }
        if flags.contains("s") { o.insert(.dotMatchesLineSeparators) }
        return o
    }

    
    func validationError() -> String? {
        guard id.hasPrefix(Self.idPrefix), id.count > Self.idPrefix.count else {
            return "规则 id 必须以 \(Self.idPrefix) 开头"
        }
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return "名称不能为空" }
        guard !pattern.isEmpty else { return "正则不能为空" }
        guard pattern.count <= Self.maxPatternLength else { return "正则超过 \(Self.maxPatternLength) 个字符" }
        guard !styleId.isEmpty else { return "没有选择样式" }
        if let bad = flags.first(where: { !"ims".contains($0) }) { return "不支持的标志「\(bad)」，只认 i / m / s" }
        do {
            let re = try NSRegularExpression(pattern: pattern, options: regexOptions)
            
            if re.firstMatch(in: "", options: [], range: NSRange(location: 0, length: 0)) != nil {
                return "这条正则能匹配空文本，会命中每个位置，请改得更具体"
            }
        } catch {
            return "正则无效：\(error.localizedDescription)"
        }
        return nil
    }
}


nonisolated struct CayHighlightHit: Equatable {
    var ruleId: String
    var styleId: String
    var paragraph: Int
    var location: Int
    var length: Int
}


nonisolated struct CayHighlightMatchResult {
    var hits: [CayHighlightHit] = []
    
    var tripped: [String: String] = [:]
}

nonisolated enum CayHighlightMatcher {
    
    static let ruleBudget: TimeInterval = 0.15
    
    static let maxHitsPerRule = 3000

    static func match(rules: [CayHighlightRule],
                      paragraphs: [String],
                      cache: (CayHighlightRule) -> NSRegularExpression?) -> CayHighlightMatchResult {
        var result = CayHighlightMatchResult()
        guard !paragraphs.isEmpty else { return result }

        
        var joined: NSString?
        var starts: [Int] = []
        func ensureJoined() -> NSString {
            if let joined { return joined }
            var text = ""
            var offset = 0
            for p in paragraphs {
                starts.append(offset)
                text += p + "\n"
                offset += (p as NSString).length + 1
            }
            let ns = text as NSString
            joined = ns
            return ns
        }

        for rule in rules where rule.enabled {
            guard let re = cache(rule) else {
                result.tripped[rule.id] = "正则无法编译"
                continue
            }
            let begin = Date()
            var count = 0
            var timedOut = false

            if rule.acrossParagraphs {
                let whole = ensureJoined()
                re.enumerateMatches(in: whole as String, options: [],
                                    range: NSRange(location: 0, length: whole.length)) { m, _, stop in
                    if Date().timeIntervalSince(begin) > ruleBudget { timedOut = true; stop.pointee = true; return }
                    guard let r = m?.range, r.length > 0 else { return }
                    count += 1
                    if count > maxHitsPerRule { stop.pointee = true; return }
                    for piece in CayHighlightMatcher.split(range: r, starts: starts, paragraphs: paragraphs) {
                        result.hits.append(CayHighlightHit(ruleId: rule.id, styleId: rule.styleId,
                                                           paragraph: piece.0, location: piece.1, length: piece.2))
                    }
                }
            } else {
                for (index, text) in paragraphs.enumerated() {
                    let ns = text as NSString
                    guard ns.length > 0 else { continue }
                    re.enumerateMatches(in: text, options: [],
                                        range: NSRange(location: 0, length: ns.length)) { m, _, stop in
                        if Date().timeIntervalSince(begin) > ruleBudget { timedOut = true; stop.pointee = true; return }
                        guard let r = m?.range, r.length > 0 else { return }
                        count += 1
                        if count > maxHitsPerRule { stop.pointee = true; return }
                        result.hits.append(CayHighlightHit(ruleId: rule.id, styleId: rule.styleId,
                                                           paragraph: index, location: r.location, length: r.length))
                    }
                    if timedOut || count > maxHitsPerRule { break }
                }
            }
            if timedOut {
                result.tripped[rule.id] = "单章匹配超过 \(Int(ruleBudget * 1000)) 毫秒，已停用"
            }
        }
        return result
    }

    
    private static func split(range r: NSRange, starts: [Int], paragraphs: [String]) -> [(Int, Int, Int)] {
        var pieces: [(Int, Int, Int)] = []
        let end = NSMaxRange(r)
        
        var lo = 0, hi = starts.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if starts[mid] <= r.location { lo = mid } else { hi = mid - 1 }
        }
        var index = lo
        while index < paragraphs.count {
            let paraStart = starts[index]
            let paraLen = (paragraphs[index] as NSString).length
            let paraEnd = paraStart + paraLen          
            if paraStart >= end { break }
            let from = max(r.location, paraStart)
            let to = min(end, paraEnd)
            if to > from { pieces.append((index, from - paraStart, to - from)) }
            index += 1
        }
        return pieces
    }
}


nonisolated final class CayHighlightRuleStore {
    nonisolated(unsafe) static let shared = CayHighlightRuleStore()

    private let lock = NSLock()
    private let fileURL: URL
    private var all: [CayHighlightRule] = []
    private var setName: String = "高亮规则"
    private var compiled: [String: NSRegularExpression] = [:]
    private var compiledKey: [String: String] = [:]
    private var tripped: [String: String] = [:]

    private struct FileBody: Codable {
        var cay: String
        var name: String? = nil
        var rules: [CayHighlightRule]
    }

    init(fileURL: URL = AppPaths.root.appendingPathComponent("cau-highlight-rules.json")) {
        self.fileURL = fileURL
        load()
    }

    

    private func load() {
        lock.lock(); defer { lock.unlock() }
        guard let data = try? Data(contentsOf: fileURL) else { all = []; return }
        guard let body = try? JSONDecoder().decode(FileBody.self, from: data), body.cay == CayHighlightRule.fileTag else {
            
            let bak = URL(fileURLWithPath: fileURL.path + ".invalid.bak")
            if !FileManager.default.fileExists(atPath: bak.path) { try? data.write(to: bak) }
            CayLog.warn("ctm", "规则文件无法解析，已备份为 \(bak.lastPathComponent)，本次按空规则处理")
            all = []
            return
        }
        setName = body.name ?? "高亮规则"
        all = body.rules.filter { $0.validationError() == nil }
        if all.count != body.rules.count {
            CayLog.warn("ctm", "有 \(body.rules.count - all.count) 条规则不合格，已忽略")
        }
    }

    private func persistLocked() {
        let body = FileBody(cay: CayHighlightRule.fileTag, name: setName, rules: all)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? enc.encode(body) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    

    func rules() -> [CayHighlightRule] { lock.lock(); defer { lock.unlock() }; return all }

    func ruleSetName() -> String { lock.lock(); defer { lock.unlock() }; return setName }

    
    func activeRules() -> [CayHighlightRule] {
        lock.lock(); defer { lock.unlock() }
        return all.filter { $0.enabled && tripped[$0.id] == nil }
    }

    func trippedReasons() -> [String: String] { lock.lock(); defer { lock.unlock() }; return tripped }

    
    func regex(for rule: CayHighlightRule) -> NSRegularExpression? {
        lock.lock(); defer { lock.unlock() }
        let key = rule.pattern + "\u{1}" + rule.flags
        if let re = compiled[rule.id], compiledKey[rule.id] == key { return re }
        guard let re = try? NSRegularExpression(pattern: rule.pattern, options: rule.regexOptions) else { return nil }
        compiled[rule.id] = re
        compiledKey[rule.id] = key
        return re
    }

    
    func markTripped(_ reasons: [String: String]) {
        guard !reasons.isEmpty else { return }
        lock.lock()
        for (id, reason) in reasons { tripped[id] = reason }
        lock.unlock()
        for (id, reason) in reasons { CayLog.warn("ctm", "规则 \(id)：\(reason)") }
    }

    

    
    func upsert(_ rule: CayHighlightRule) throws {
        if let reason = rule.validationError() { throw CayHighlightError.invalid(reason) }
        lock.lock(); defer { lock.unlock() }
        if let i = all.firstIndex(where: { $0.id == rule.id }) { all[i] = rule } else { all.append(rule) }
        tripped[rule.id] = nil
        persistLocked()
    }

    func setEnabled(id: String, _ on: Bool) {
        lock.lock(); defer { lock.unlock() }
        guard let i = all.firstIndex(where: { $0.id == id }) else { return }
        all[i].enabled = on
        tripped[id] = nil
        persistLocked()
    }

    func remove(id: String) {
        lock.lock(); defer { lock.unlock() }
        all.removeAll { $0.id == id }
        tripped[id] = nil
        persistLocked()
    }

    func move(from: IndexSet, to: Int) {
        lock.lock(); defer { lock.unlock() }
        var arr = all
        let moving = from.sorted().map { arr[$0] }
        for i in from.sorted(by: >) { arr.remove(at: i) }
        let shift = from.filter { $0 < to }.count
        arr.insert(contentsOf: moving, at: max(0, min(arr.count, to - shift)))
        all = arr
        persistLocked()
    }

    
    @discardableResult
    func replaceAll(_ incoming: [CayHighlightRule]) -> Int {
        let valid = incoming.filter { $0.validationError() == nil }
        if valid.count != incoming.count {
            CayLog.warn("ctm", "恢复备份：丢弃 \(incoming.count - valid.count) 条不合格规则")
        }
        lock.lock(); defer { lock.unlock() }
        all = valid
        tripped = [:]
        persistLocked()
        return valid.count
    }

    func removeAll() {
        lock.lock(); defer { lock.unlock() }
        all = []; tripped = [:]
        persistLocked()
    }

    
    

    func exportData() throws -> Data {
        lock.lock(); defer { lock.unlock() }
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try enc.encode(FileBody(cay: CayHighlightRule.fileTag, name: setName, rules: all))
    }

    
    
    @discardableResult
    func importData(_ data: Data, knownStyleIds: Set<String>) throws -> Int {
        guard let body = try? JSONDecoder().decode(FileBody.self, from: data) else {
            throw CayHighlightError.invalid("不是 Cay 高亮规则文件（缺少 cay / rules 字段）")
        }
        guard body.cay == CayHighlightRule.fileTag else {
            throw CayHighlightError.invalid("不支持的规则版本「\(body.cay)」")
        }
        guard !body.rules.isEmpty else { throw CayHighlightError.invalid("文件里没有规则") }
        var problems: [String] = []
        for (i, r) in body.rules.enumerated() {
            if let reason = r.validationError() { problems.append("第 \(i + 1) 条「\(r.name)」：\(reason)") }
            else if !knownStyleIds.contains(r.styleId) { problems.append("第 \(i + 1) 条「\(r.name)」：样式 \(r.styleId) 不存在") }
        }
        guard problems.isEmpty else {
            throw CayHighlightError.invalid("有 \(problems.count) 条不合格，整份已拒收：\n" + problems.joined(separator: "\n"))
        }
        lock.lock(); defer { lock.unlock() }
        if let importedName = body.name, !importedName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            setName = importedName.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        for r in body.rules {
            if let i = all.firstIndex(where: { $0.id == r.id }) { all[i] = r } else { all.append(r) }
            tripped[r.id] = nil
        }
        persistLocked()
        return body.rules.count
    }

    

    static func presets() -> [CayHighlightRule] {
        [
            CayHighlightRule(id: "cau.preset.dialog", name: "对话",
                             pattern: "“[^”\\n]{1,200}”", styleId: "hl-blue-ink",
                             note: "给「“……”」整句对话加蓝字"),
            CayHighlightRule(id: "cau.preset.thought", name: "心声",
                             pattern: "‘[^’\\n]{1,200}’", styleId: "hl-pale-ink",
                             note: "单引号里的心理活动用淡墨"),
            CayHighlightRule(id: "cau.preset.bracket", name: "提示",
                             pattern: "【[^】\\n]{1,80}】", styleId: "hl-pale-base",
                             note: "方括号里的提示用浅底"),
            CayHighlightRule(id: "cau.preset.number", name: "书名",
                             pattern: "《[^》\\n]{1,80}》", styleId: "hl-thin-line",
                             note: "书名号里的书名加细线")
        ]
    }
}

nonisolated enum CayHighlightError: LocalizedError {
    case invalid(String)
    var errorDescription: String? {
        switch self { case .invalid(let s): return s }
    }
}
