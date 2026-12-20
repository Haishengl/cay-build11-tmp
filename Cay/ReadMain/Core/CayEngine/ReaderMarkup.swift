import Foundation
















nonisolated enum ReaderCardSpec {
    
    static let lightTextHex = "#222222"
    static let cardTintLightHex = "#0000000F"   
    static let cardTintDarkHex  = "#FFFFFF0F"   
    static let cardLineLightHex = "#0000000F"
    static let cardLineDarkHex  = "#FFFFFF0F"
    static let mutedLightAlpha = 0.52
    static let mutedDarkAlpha  = 0.58
    static let faintLightAlpha = 0.32
    static let faintDarkAlpha  = 0.36

    
    static let hotCardRadius: Double = 999
    static let hotCardPaddingV: Double = 10
    static let hotCardPaddingH: Double = 16
    static let hotBadgeHex = "#E64646"
    static let hotBadgeTextHex = "#FFFFFF"
    static let hotBadgeFontSize: Double = 11
    static let hotBadgeRadius: Double = 999
    static let hotTextRatio: Double = 0.65
    static let hotTextAlpha: Double = 0.86

    
    static let chapterCardRadius: Double = 24
    static let chapterHeaderPaddingV: Double = 12
    static let chapterHeaderPaddingH: Double = 16
    static let chapterTitleRatio: Double = 0.65
    static let chapterCountRatio: Double = 0.58
    static let chapterDividerWidth: Double = 0.5
    static let chapterBodyRatio: Double = 0.62
    static let chapterLikeFontSize: Double = 10

    
    static let authorCardRadius: Double = 24
    static let authorBadgeTintHex = "#007AFF1F"  
    static let authorBadgeTextHex = "#007AFF"
    static let authorBadgeRadius: Double = 999
    static let authorBodyRatio: Double = 0.66
    static let authorLineClamp = 4

    
    static let bubbleMarginX: Double = 2
    static let bubbleCountFontSize: Double = 10
    static let bubbleCountColorHex = "#666666"
}




nonisolated struct MarkupIssue: Equatable {
    var index: Int
    var name: String
    var reason: String
}

nonisolated struct MarkupLoadResult {
    var document = MarkupDocument()
    var failures: [MarkupIssue] = []
    var warnings: [MarkupIssue] = []
}





nonisolated struct HighlightPaint: Codable, Equatable {
    var foregroundHex: String? = nil
    var backgroundHex: String? = nil
    var underline: Bool = false
    var strikeThrough: Bool = false
    var opacity: Double = 1

    
    var isVisible: Bool {
        foregroundHex != nil || backgroundHex != nil || underline || strikeThrough
    }
}


nonisolated struct CayHighlightStyle: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var light: HighlightPaint
    var dark: HighlightPaint
}



nonisolated struct CayCommentBubbleStyle: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    
    var svg: String? = nil
    
    var width: Double = 28
    var height: Double = 20
    
    var yOffset: Double = 0
    
    var countX: Double = 0
    var countY: Double = 0
    
    var countFontSize: Double = ReaderCardSpec.bubbleCountFontSize
    
    var countColorHex: String = ReaderCardSpec.bubbleCountColorHex
    
    var marginX: Double = ReaderCardSpec.bubbleMarginX
}


nonisolated struct HighlightRange: Codable, Identifiable, Equatable {
    var id: String
    var bookId: String
    var chapterId: String
    
    var paragraphIndex: Int
    var startUTF16: Int
    var lengthUTF16: Int
    var styleId: String
    var note: String? = nil
    var createdAt: Double = 0

    
    func nsRange(paragraphUTF16Length: Int) throws -> NSRange {
        guard paragraphIndex >= 0 else {
            throw MarkupError.invalid("段号不能为负：\(paragraphIndex)")
        }
        guard startUTF16 >= 0, lengthUTF16 > 0 else {
            throw MarkupError.invalid("区间非法：start=\(startUTF16) length=\(lengthUTF16)")
        }
        let end = startUTF16 + lengthUTF16
        guard end <= paragraphUTF16Length else {
            throw MarkupError.invalid("区间越界：\(startUTF16)..<\(end) 超出段落长度 \(paragraphUTF16Length)")
        }
        return NSRange(location: startUTF16, length: lengthUTF16)
    }
}

nonisolated struct MarkupDocument: Codable, Equatable {
    var version: Int = ReaderMarkupParser.currentVersion
    var styles: [CayHighlightStyle] = []
    var bubbleStyles: [CayCommentBubbleStyle] = []
    var ranges: [HighlightRange] = []
}

nonisolated enum MarkupError: Error, LocalizedError {
    case invalid(String)
    var errorDescription: String? {
        switch self { case .invalid(let s): return s }
    }
}



nonisolated enum ReaderMarkupParser {

    static let currentVersion = 1
    static let maxSvgLength = 200_000
    static let knownRangeKeys: Set<String> = [
        "id", "bookId", "chapterId", "paragraphIndex", "startUTF16",
        "lengthUTF16", "styleId", "note", "createdAt"
    ]
    static let knownStyleKeys: Set<String> = ["id", "name", "light", "dark"]
    static let knownPaintKeys: Set<String> = [
        "foregroundHex", "backgroundHex", "underline", "strikeThrough", "opacity"
    ]
    static let knownBubbleKeys: Set<String> = [
        "id", "name", "svg", "width", "height", "yOffset",
        "countX", "countY", "countFontSize", "countColorHex", "marginX"
    ]

    
    static func parseDocument(_ data: Data) -> MarkupLoadResult {
        var result = MarkupLoadResult()
        var payload = data
        if payload.count > 3, payload[0] == 0xEF, payload[1] == 0xBB, payload[2] == 0xBF {
            payload = payload.subdata(in: 3..<payload.count)
        }
        guard !payload.isEmpty else {
            result.failures.append(MarkupIssue(index: 1, name: "(整份文件)", reason: "文件是空的"))
            return result
        }
        guard let any = try? JSONSerialization.jsonObject(with: payload, options: [.fragmentsAllowed]) else {
            result.failures.append(MarkupIssue(index: 1, name: "(整份文件)", reason: "不是合法 JSON"))
            return result
        }
        let root = JSONValue.from(any)
        guard let obj = root.objectValue else {
            result.failures.append(MarkupIssue(index: 1, name: "(整份文件)", reason: "根节点必须是对象"))
            return result
        }

        
        guard let version = strictInt(obj["version"]), version == currentVersion else {
            let got = obj["version"]?.text ?? "缺失"
            result.failures.append(MarkupIssue(index: 1, name: "(整份文件)",
                                              reason: "version 必须等于 \(currentVersion)，实际是「\(got)」"))
            return result
        }
        result.document.version = version

        parseStyles(obj["styles"], into: &result)
        parseBubbleStyles(obj["bubbleStyles"], into: &result)
        parseRanges(obj["ranges"], into: &result)

        
        let styleIds = Set(result.document.styles.map { $0.id })
        for (i, r) in result.document.ranges.enumerated() where !styleIds.contains(r.styleId) {
            result.warnings.append(MarkupIssue(index: i + 1, name: r.id,
                                               reason: "引用的样式 \(r.styleId) 不存在，这条区间不会被着色，请重新指定样式"))
        }
        return result
    }

    
    static func parseRange(_ value: JSONValue) throws -> HighlightRange {
        var probe = MarkupLoadResult()
        parseRanges(.array([value]), into: &probe)
        if let f = probe.failures.first { throw MarkupError.invalid(f.reason) }
        guard let r = probe.document.ranges.first else {
            throw MarkupError.invalid("没有解析出区间")
        }
        return r
    }

    

    private static func parseStyles(_ value: JSONValue?, into result: inout MarkupLoadResult) {
        guard let value else { return }                     
        guard let arr = value.arrayValue else {
            result.failures.append(MarkupIssue(index: 1, name: "styles", reason: "styles 必须是数组"))
            return
        }
        var seen = Set<String>()
        for (i, item) in arr.enumerated() {
            let label = "样式 #\(i + 1)"
            guard let obj = item.objectValue else {
                fail(&result, i + 1, label, "必须是对象")
                continue
            }
            guard let id = strictNonEmptyString(obj["id"], field: "id", label: label, index: i + 1, result: &result) else { continue }
            guard let name = strictNonEmptyString(obj["name"], field: "name", label: label, index: i + 1, result: &result) else { continue }
            if seen.contains(id) {
                fail(&result, i + 1, label, "id 重复：\(id)")
                continue
            }
            guard let lightObj = obj["light"]?.objectValue, let darkObj = obj["dark"]?.objectValue else {
                fail(&result, i + 1, label, "light / dark 都必须是对象")
                continue
            }
            let light = parsePaint(lightObj, label: "\(label).light", index: i + 1, result: &result)
            let dark = parsePaint(darkObj, label: "\(label).dark", index: i + 1, result: &result)
            guard let light, let dark, light.isVisible, dark.isVisible else {
                fail(&result, i + 1, label, "浅色和深色都必须至少指定一种可见效果")
                continue
            }
            warnUnknown(obj, known: knownStyleKeys, label: label, index: i + 1, result: &result)
            seen.insert(id)
            result.document.styles.append(CayHighlightStyle(id: id, name: name, light: light, dark: dark))
        }
    }

    private static func parsePaint(_ obj: [String: JSONValue], label: String,
                                   index: Int, result: inout MarkupLoadResult) -> HighlightPaint? {
        var paint = HighlightPaint()
        if let raw = obj["foregroundHex"] {
            guard let hex = validHex(raw) else { fail(&result, index, label, "foregroundHex 颜色格式不对"); return nil }
            paint.foregroundHex = hex
        }
        if let raw = obj["backgroundHex"] {
            guard let hex = validHex(raw) else { fail(&result, index, label, "backgroundHex 颜色格式不对"); return nil }
            paint.backgroundHex = hex
        }
        if let raw = obj["underline"] {
            guard let b = strictBool(raw) else { fail(&result, index, label, "underline 必须是真布尔"); return nil }
            paint.underline = b
        }
        if let raw = obj["strikeThrough"] {
            guard let b = strictBool(raw) else { fail(&result, index, label, "strikeThrough 必须是真布尔"); return nil }
            paint.strikeThrough = b
        }
        if let raw = obj["opacity"] {
            guard let n = strictDouble(raw), (0...1).contains(n) else {
                fail(&result, index, label, "opacity 必须是 0...1 的数字"); return nil
            }
            paint.opacity = n
        }
        warnUnknown(obj, known: knownPaintKeys, label: label, index: index, result: &result)
        return paint
    }

    private static func parseBubbleStyles(_ value: JSONValue?, into result: inout MarkupLoadResult) {
        guard let value else { return }
        guard let arr = value.arrayValue else {
            result.failures.append(MarkupIssue(index: 1, name: "bubbleStyles", reason: "bubbleStyles 必须是数组"))
            return
        }
        var seen = Set<String>()
        for (i, item) in arr.enumerated() {
            let label = "气泡样式 #\(i + 1)"
            guard let obj = item.objectValue else { fail(&result, i + 1, label, "必须是对象"); continue }
            guard let id = strictNonEmptyString(obj["id"], field: "id", label: label, index: i + 1, result: &result) else { continue }
            guard let name = strictNonEmptyString(obj["name"], field: "name", label: label, index: i + 1, result: &result) else { continue }
            if seen.contains(id) { fail(&result, i + 1, label, "id 重复：\(id)"); continue }

            var style = CayCommentBubbleStyle(id: id, name: name)
            if let raw = obj["svg"] {
                guard case .string(let svg) = raw, !svg.isEmpty else {
                    fail(&result, i + 1, label, "svg 必须是非空字符串"); continue
                }
                guard svg.count <= maxSvgLength else {
                    fail(&result, i + 1, label, "svg 超过 \(maxSvgLength) 字符上限"); continue
                }
                guard svg.contains("<svg"), svg.contains("</svg>") else {
                    fail(&result, i + 1, label, "svg 缺少 <svg> 或 </svg> 标签"); continue
                }
                style.svg = svg
            }
            if let raw = obj["countColorHex"] {
                guard let hex = validHex(raw) else {
                    fail(&result, i + 1, label, "countColorHex 颜色格式不对"); continue
                }
                style.countColorHex = hex
            }
            let numericFields: [(String, WritableKeyPath<CayCommentBubbleStyle, Double>, ClosedRange<Double>)] = [
                ("width", \.width, 1...500),
                ("height", \.height, 1...500),
                ("yOffset", \.yOffset, -500...500),
                ("countX", \.countX, -500...500),
                ("countY", \.countY, -500...500),
                ("countFontSize", \.countFontSize, 6...72),
                ("marginX", \.marginX, 0...50)
            ]
            var ok = true
            for (field, keyPath, range) in numericFields {
                guard let raw = obj[field] else { continue }
                guard let n = strictDouble(raw), range.contains(n) else {
                    fail(&result, i + 1, label, "\(field) 必须是 \(range.lowerBound)...\(range.upperBound) 的数字")
                    ok = false
                    break
                }
                style[keyPath: keyPath] = n
            }
            guard ok else { continue }
            warnUnknown(obj, known: knownBubbleKeys, label: label, index: i + 1, result: &result)
            seen.insert(id)
            result.document.bubbleStyles.append(style)
        }
    }

    private static func parseRanges(_ value: JSONValue?, into result: inout MarkupLoadResult) {
        guard let value else { return }
        guard let arr = value.arrayValue else {
            result.failures.append(MarkupIssue(index: 1, name: "ranges", reason: "ranges 必须是数组"))
            return
        }
        var seen = Set<String>()
        for (i, item) in arr.enumerated() {
            let label = "区间 #\(i + 1)"
            guard let obj = item.objectValue else { fail(&result, i + 1, label, "必须是对象"); continue }
            guard let id = strictNonEmptyString(obj["id"], field: "id", label: label, index: i + 1, result: &result) else { continue }
            guard let bookId = strictNonEmptyString(obj["bookId"], field: "bookId", label: label, index: i + 1, result: &result) else { continue }
            guard let chapterId = strictNonEmptyString(obj["chapterId"], field: "chapterId", label: label, index: i + 1, result: &result) else { continue }
            guard let styleId = strictNonEmptyString(obj["styleId"], field: "styleId", label: label, index: i + 1, result: &result) else { continue }
            if seen.contains(id) { fail(&result, i + 1, label, "id 重复：\(id)"); continue }

            
            
            
            guard let paragraphIndex = strictInt(obj["paragraphIndex"]), paragraphIndex >= 0 else {
                fail(&result, i + 1, label, "paragraphIndex 必须是 >= 0 的整数（0 是合法段号）"); continue
            }
            guard let start = strictInt(obj["startUTF16"]), start >= 0 else {
                fail(&result, i + 1, label, "startUTF16 必须是 >= 0 的整数"); continue
            }
            guard let length = strictInt(obj["lengthUTF16"]), length > 0 else {
                fail(&result, i + 1, label, "lengthUTF16 必须是 > 0 的整数"); continue
            }
            let (end, overflow) = start.addingReportingOverflow(length)
            guard !overflow, end <= Int.max else {
                fail(&result, i + 1, label, "区间终点溢出"); continue
            }
            var note: String? = nil
            if let raw = obj["note"] {
                guard case .string(let s) = raw else { fail(&result, i + 1, label, "note 必须是字符串"); continue }
                note = s
            }
            var createdAt = 0.0
            if let raw = obj["createdAt"] {
                guard let n = strictDouble(raw), n > 0 else {
                    fail(&result, i + 1, label, "createdAt 必须是 > 0 的时间戳"); continue
                }
                createdAt = n
            }
            warnUnknown(obj, known: knownRangeKeys, label: label, index: i + 1, result: &result)
            seen.insert(id)
            result.document.ranges.append(HighlightRange(id: id, bookId: bookId, chapterId: chapterId,
                                                         paragraphIndex: paragraphIndex, startUTF16: start,
                                                         lengthUTF16: length, styleId: styleId,
                                                         note: note, createdAt: createdAt))
        }
    }

    

    
    static func strictInt(_ v: JSONValue?) -> Int? {
        guard let v, case .number(let n) = v, n == n.rounded(),
              n >= -Double(Int.max), n <= Double(Int.max) else { return nil }
        return Int(n)
    }

    static func strictDouble(_ v: JSONValue?) -> Double? {
        guard let v, case .number(let n) = v, n.isFinite else { return nil }
        return n
    }

    
    static func strictBool(_ v: JSONValue) -> Bool? {
        if case .bool(let b) = v { return b }
        return nil
    }

    static func validHex(_ v: JSONValue) -> String? {
        guard case .string(let s) = v else { return nil }
        let hex = String(s.dropFirst(s.hasPrefix("#") ? 1 : 0))
        let allowed = CharacterSet(charactersIn: "0123456789abcdefABCDEF")
        guard hex.count == 6 || hex.count == 8,
              hex.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return nil }
        return "#" + hex.uppercased()
    }

    private static func strictNonEmptyString(_ v: JSONValue?, field: String, label: String,
                                             index: Int, result: inout MarkupLoadResult) -> String? {
        guard let v, case .string(let s) = v, !s.isEmpty else {
            fail(&result, index, label, "\(field) 必须是非空字符串")
            return nil
        }
        return s
    }

    private static func warnUnknown(_ obj: [String: JSONValue], known: Set<String>, label: String,
                                    index: Int, result: inout MarkupLoadResult) {
        let extra = obj.keys.filter { !known.contains($0) }.sorted()
        if !extra.isEmpty {
            result.warnings.append(MarkupIssue(index: index, name: label,
                                               reason: "忽略未定义字段：\(extra.joined(separator: ", "))"))
        }
    }

    private static func fail(_ result: inout MarkupLoadResult, _ index: Int, _ name: String, _ reason: String) {
        result.failures.append(MarkupIssue(index: index, name: name, reason: reason))
    }
}





nonisolated final class ReaderMarkupStore {
    nonisolated(unsafe) static let shared = ReaderMarkupStore()

    private let fileURL: URL
    private let backupURL: URL
    private let lock = NSLock()
    private(set) var document: MarkupDocument
    private(set) var failures: [MarkupIssue] = []
    private(set) var warnings: [MarkupIssue] = []
    var logHandler: ((String) -> Void)?

    init(fileURL: URL = AppPaths.root.appendingPathComponent("markup.json")) {
        self.fileURL = fileURL
        self.backupURL = URL(fileURLWithPath: fileURL.path + ".invalid.bak", isDirectory: false)
        self.document = MarkupDocument()
        load()
    }

    private func log(_ line: String) {
        logHandler?(line)
        CayLog.info("markup", line)
    }

    func load() {
        lock.lock(); defer { lock.unlock() }
        guard let data = try? Data(contentsOf: fileURL) else {
            
            document = Self.defaults()
            failures = []
            warnings = []
            persistLocked()
            return
        }
        let result = ReaderMarkupParser.parseDocument(data)
        document = result.document
        failures = result.failures
        warnings = result.warnings
        for w in warnings { log("警告 第 \(w.index) 条「\(w.name)」：\(w.reason)") }
        for f in failures { log("失败 第 \(f.index) 条「\(f.name)」：\(f.reason)") }
        if !failures.isEmpty { backupLocked(data) }
    }

    
    func save() {
        lock.lock(); defer { lock.unlock() }
        if !failures.isEmpty {
            if let data = try? Data(contentsOf: fileURL) { backupLocked(data) }
            log("有 \(failures.count) 条读不出来，已中止保存：原始文件未被覆盖")
            return
        }
        persistLocked()
    }

    private func persistLocked() {
        guard let data = try? JSONEncoder().encode(document) else {
            log("编码失败，没有写盘")
            return
        }
        try? data.write(to: fileURL, options: .atomic)
    }

    private func backupLocked(_ data: Data) {
        guard !FileManager.default.fileExists(atPath: backupURL.path) else { return }
        try? data.write(to: backupURL)
        log("原始文件已备份到 \(backupURL.lastPathComponent)")
    }

    

    
    func exportDocument() -> MarkupDocument { lock.lock(); defer { lock.unlock() }; return document }

    
    func replaceDocument(_ doc: MarkupDocument) {
        lock.lock(); defer { lock.unlock() }
        var next = doc
        if next.styles.isEmpty { next.styles = Self.defaults().styles }
        let known = Set(next.styles.map { $0.id })
        next.ranges = next.ranges.filter { known.contains($0.styleId) }
        document = next
        failures = []
        persistLocked()
    }

    

    func styles() -> [CayHighlightStyle] { lock.lock(); defer { lock.unlock() }; return document.styles }
    func bubbleStyles() -> [CayCommentBubbleStyle] { lock.lock(); defer { lock.unlock() }; return document.bubbleStyles }
    func style(id: String) -> CayHighlightStyle? { styles().first { $0.id == id } }

    func ranges(bookId: String, chapterId: String) -> [HighlightRange] {
        lock.lock(); defer { lock.unlock() }
        return document.ranges.filter { $0.bookId == bookId && $0.chapterId == chapterId }
    }

    
    func add(range: HighlightRange) throws {
        let encoded = try JSONEncoder().encode(range)
        let value = JSONValue.from(try JSONSerialization.jsonObject(with: encoded, options: [.fragmentsAllowed]))
        _ = try ReaderMarkupParser.parseRange(value)
        lock.lock(); defer { lock.unlock() }
        guard !document.ranges.contains(where: { $0.id == range.id }) else {
            throw MarkupError.invalid("区间 id 重复：\(range.id)")
        }
        guard document.styles.contains(where: { $0.id == range.styleId }) else {
            throw MarkupError.invalid("样式 \(range.styleId) 不存在")
        }
        document.ranges.append(range)
        if failures.isEmpty { persistLocked() }
    }

    func remove(id: String) {
        lock.lock(); defer { lock.unlock() }
        document.ranges.removeAll { $0.id == id }
        if failures.isEmpty { persistLocked() }
    }

    func clear(bookId: String, chapterId: String? = nil) {
        lock.lock(); defer { lock.unlock() }
        document.ranges.removeAll { $0.bookId == bookId && (chapterId == nil || $0.chapterId == chapterId) }
        if failures.isEmpty { persistLocked() }
    }

    

    
    func exportStylePack() throws -> Data {
        lock.lock(); defer { lock.unlock() }
        let pack = MarkupDocument(version: ReaderMarkupParser.currentVersion,
                                  styles: document.styles, bubbleStyles: document.bubbleStyles, ranges: [])
        return try JSONEncoder().encode(pack)
    }

    
    func importStylePack(_ data: Data) throws {
        let result = ReaderMarkupParser.parseDocument(data)
        guard result.failures.isEmpty else {
            let detail = result.failures.map { "第 \($0.index) 条「\($0.name)」：\($0.reason)" }.joined(separator: "\n")
            throw MarkupError.invalid("样式包有 \(result.failures.count) 条不合格，整包已拒收：\n\(detail)")
        }
        guard !result.document.styles.isEmpty || !result.document.bubbleStyles.isEmpty else {
            throw MarkupError.invalid("样式包里没有任何样式")
        }
        lock.lock(); defer { lock.unlock() }
        document.styles = result.document.styles
        document.bubbleStyles = result.document.bubbleStyles
        if failures.isEmpty { persistLocked() }
    }

    

    static func defaults() -> MarkupDocument {
        let blueInk = CayHighlightStyle(id: "hl-blue-ink", name: "蓝墨",
                                     light: HighlightPaint(foregroundHex: "#2F5FA8"),
                                     dark: HighlightPaint(foregroundHex: "#8FB6E8"))
        let paleInk = CayHighlightStyle(id: "hl-pale-ink", name: "淡墨",
                                     light: HighlightPaint(foregroundHex: "#8A8A8E"),
                                     dark: HighlightPaint(foregroundHex: "#A9A9AE"))
        let paleBase = CayHighlightStyle(id: "hl-pale-base", name: "浅底",
                                      light: HighlightPaint(backgroundHex: "#EDE4CE"),
                                      dark: HighlightPaint(backgroundHex: "#3F3A2C"))
        let thinLine = CayHighlightStyle(id: "hl-thin-line", name: "细线",
                                      light: HighlightPaint(underline: true),
                                      dark: HighlightPaint(underline: true))
        let bubble = CayCommentBubbleStyle(id: "bubble-default", name: "参考 App默认气泡",
                                        width: 28, height: 20,
                                        countFontSize: ReaderCardSpec.bubbleCountFontSize,
                                        countColorHex: ReaderCardSpec.bubbleCountColorHex,
                                        marginX: ReaderCardSpec.bubbleMarginX)
        return MarkupDocument(version: ReaderMarkupParser.currentVersion,
                              styles: [blueInk, paleInk, paleBase, thinLine],
                              bubbleStyles: [bubble], ranges: [])
    }
}







nonisolated struct ReaderMarkupContext: Equatable {
    
    var highlights: [HighlightRange] = []
    
    var styles: [CayHighlightStyle] = []
    
    var bubble: CayCommentBubbleStyle? = nil
    
    var commentCounts: [Int: Int] = [:]
    
    var autoRules: [CayHighlightRule] = []

    static let empty = ReaderMarkupContext()

    var isEmpty: Bool { highlights.isEmpty && commentCounts.isEmpty && autoRules.isEmpty }

    func style(for id: String) -> CayHighlightStyle? { styles.first { $0.id == id } }

    
    
    static func from(store: ReaderMarkupStore, bookId: String, chapterId: String,
                     commentCounts: [Int: Int] = [:],
                     autoRules: [CayHighlightRule] = CayHighlightRuleStore.shared.activeRules()) -> ReaderMarkupContext {
        ReaderMarkupContext(
            highlights: store.ranges(bookId: bookId, chapterId: chapterId),
            styles: store.styles(),
            bubble: store.bubbleStyles().first,
            commentCounts: commentCounts,
            autoRules: autoRules
        )
    }
}
