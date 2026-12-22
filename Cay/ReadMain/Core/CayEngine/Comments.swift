import Foundation







nonisolated struct BookComment: Identifiable, Sendable {
    var id: String
    var user: String?
    var avatar: String?
    var content: String?
    var likes: Int?
    var replyCount: Int?
    
    var images: [String]?
    
    var audio: String?
    
    var audioDuration: Int?
    
    var time: String?
    
    var badge: String?
    
    var location: String?
    
    var isAuthor: Bool?
    
    var replyTo: String?
    
    var replies: [BookComment]?
    
    var paragraph: Int?
    
    var vars: [String: JSONValue] = [:]
}


nonisolated struct CommentCount: Identifiable, Sendable {
    var paragraph: Int
    var count: Int
    var hot: Bool
    
    var key: String?
    var id: Int { paragraph }
}


nonisolated struct AuthorNote: Sendable {
    var text: String
    var time: String?
    var images: [String]?
}


nonisolated struct CommentPage: Sendable {
    var items: [BookComment] = []
    
    var hasMore: Bool?
    
    var cursor: String = ""
    
    var isEnd: Bool?
    
    var total: Int?

    
}



nonisolated enum CommentParser {

    
    static let knownKeys: Set<String> = [
        "id", "user", "avatar", "content", "likes", "replyCount",
        "images", "audio", "audioDuration", "time", "badge", "location",
        "isAuthor", "replyTo", "replies", "paragraph", "key",
    ]

    
    static func comment(from entry: JSONValue, emoji: EmojiSpec?) -> BookComment? {
        guard let obj = entry.objectValue else { return nil }
        
        guard let rawID = obj["id"], case .string(let id) = rawID, !id.isEmpty else { return nil }

        var c = BookComment(id: id)
        c.user = obj["user"]?.stringValue
        c.avatar = obj["avatar"]?.stringValue
        if let text = obj["content"]?.stringValue {
            c.content = applyEmoji(text, emoji: emoji)
        }
        c.likes = int(obj["likes"])
        c.replyCount = int(obj["replyCount"])
        c.images = stringList(obj["images"])
        c.audio = obj["audio"]?.stringValue
        c.audioDuration = int(obj["audioDuration"])
        if let t = obj["time"] {
            c.time = CommentTime.normalize(t)
        }
        c.badge = obj["badge"]?.stringValue
        c.location = obj["location"]?.stringValue
        c.isAuthor = bool(obj["isAuthor"])
        c.replyTo = obj["replyTo"]?.stringValue
        c.paragraph = int(obj["paragraph"])
        if let arr = obj["replies"]?.arrayValue {
            c.replies = arr.compactMap { comment(from: $0, emoji: emoji) }
        }
        for (k, v) in obj where !knownKeys.contains(k) {
            c.vars[k] = v
        }
        return c
    }

    
    static func count(from entry: JSONValue) -> CommentCount? {
        guard let obj = entry.objectValue else { return nil }
        guard let paragraph = int(obj["paragraph"]) else { return nil }
        return CommentCount(paragraph: paragraph,
                            count: int(obj["count"]) ?? 0,
                            hot: bool(obj["hot"]) ?? false,
                            key: obj["key"]?.stringValue)
    }

    
    static func authorNote(from value: JSONValue) -> AuthorNote? {
        guard let obj = value.objectValue else { return nil }
        guard let text = obj["text"]?.stringValue, !text.isEmpty else { return nil }
        var note = AuthorNote(text: text)
        if let t = obj["time"] { note.time = CommentTime.normalize(t) }
        note.images = stringList(obj["images"])
        return note
    }

    
    

    
    private static func int(_ v: JSONValue?) -> Int? {
        guard let v else { return nil }
        switch v {
        case .number(let n): return Int(n)
        case .string(let s): return Int(s.trimmingCharacters(in: .whitespaces))
        default: return nil
        }
    }

    
    private static func bool(_ v: JSONValue?) -> Bool? {
        guard let v else { return nil }
        if case .bool(let b) = v { return b }
        return nil
    }

    
    private static func stringList(_ v: JSONValue?) -> [String]? {
        guard let v else { return nil }
        if let arr = v.arrayValue {
            let list = arr.compactMap { $0.stringValue }.filter { !$0.isEmpty }
            return list.isEmpty ? nil : list
        }
        if let s = v.stringValue, !s.isEmpty { return [s] }
        return nil
    }

    
    
    static func applyEmoji(_ text: String, emoji: EmojiSpec?) -> String {
        guard let emoji, let pattern = emoji.pattern, !pattern.isEmpty else { return text }
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let ns = text as NSString
        let range = NSRange(location: 0, length: ns.length)
        var out = ""
        var last = 0
        regex.enumerateMatches(in: text, options: [], range: range) { m, _, _ in
            guard let m, m.numberOfRanges > 1 else { return }
            let key = ns.substring(with: m.range(at: 1))
            guard !key.isEmpty else { return }
            let replacement: String?
            if let image = emoji.image, !image.isEmpty {
                replacement = image
                    .replacingOccurrences(of: "{{id}}", with: key)
                    .replacingOccurrences(of: "$id", with: key)
                    .replacingOccurrences(of: "${id}", with: key)
            } else if let map = emoji.map, let mapped = map[key] {
                replacement = mapped
            } else {
                replacement = nil
            }
            guard let replacement else { return }
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            out += replacement
            last = m.range.location + m.range.length
        }
        if last == 0 { return text }
        out += ns.substring(from: last)
        return out
    }
}



nonisolated enum CommentTime {

    
    
    
    
    static func normalize(_ value: JSONValue) -> String? {
        switch value {
        case .number(let n):
            return fromTimestamp(n)
        case .string(let s):
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            if t.isEmpty { return nil }
            
            if let n = Double(t), n > 0 { return fromTimestamp(n) }
            return fromString(t)
        default:
            return nil
        }
    }

    private static func fromTimestamp(_ n: Double) -> String? {
        let seconds = n > 10_000_000_000 ? n / 1000 : n     
        let date = Date(timeIntervalSince1970: seconds)
        return formatter(Shanghai.self).string(from: date)
    }

    private static func fromString(_ s: String) -> String? {
        
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = iso.date(from: s) { return formatter(Shanghai.self).string(from: d) }
        iso.formatOptions = [.withInternetDateTime]
        if let d = iso.date(from: s) { return formatter(Shanghai.self).string(from: d) }

        for format in ["yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm", "yyyy-MM-dd", "yyyy/MM/dd HH:mm"] {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = Shanghai
            f.dateFormat = format
            if let d = f.date(from: s) { return formatter(Shanghai.self).string(from: d) }
        }
        return s      
    }

    static let Shanghai = TimeZone(identifier: "Asia/Shanghai") ?? TimeZone(secondsFromGMT: 8 * 3600)!

    private static func formatter(_ tz: TimeZone) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = tz
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }
}
