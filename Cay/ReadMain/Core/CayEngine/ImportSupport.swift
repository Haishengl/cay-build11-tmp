import Foundation

import UIKit











nonisolated enum ImportKind {
    case source, theme, font, backup, tts

    var title: String {
        switch self {
        case .source: return "书源"
        case .theme: return "主题包"
        case .font: return "字体"
        case .backup: return "备份"
        case .tts: return "朗读源"
        }
    }
    var expectedExt: String {
        switch self {
        case .source: return ".cay"
        case .theme: return ".ctx"
        case .font: return ".ttf/.otf/.ttc"
        case .backup: return ".caybak"
        case .tts: return ".cav"
        }
    }

    var magicText: String? {
        switch self {
        case .source: return "Cay 加密容器"
        case .theme: return "Cay 加密容器"
        case .backup: return "CAYBAK1"
        case .tts: return "Cay 加密容器"
        case .font: return nil
        }
    }
}

nonisolated enum ImportDiagnostics {
    
    static func sniff(_ data: Data) -> String {
        if data.isEmpty { return "空文件（0 字节）" }
        let head = [UInt8](data.prefix(16))
        let ascii = String(decoding: head.prefix(7), as: UTF8.self)
        switch ascii {
        case "CAYENC1": return "Cay 书源（.cay）"
        case "CAYCTX1": return "Cay 主题包（.ctx）"
        case "CAYCTM1": return "Cay 高亮规则（.ctm）"
        case "CAYTTS1": return "Cay 朗读源（.cav）"
        case "CAYBAK1": return "Cay 加密备份（.caybak）"
        default: break
        }
        if head.starts(with: [0x50, 0x4B]) { return "ZIP 压缩包（需要先解压）" }
        if head.starts(with: [0x00, 0x01, 0x00, 0x00]) || head.starts(with: Array("OTTO".utf8))
            || head.starts(with: Array("ttcf".utf8)) || head.starts(with: Array("true".utf8)) { return "字体文件" }
        if head.starts(with: Array("bplist".utf8)) { return "plist 文件" }
        let firstVisible = data.prefix(64).first { ![0x20, 0x0A, 0x0D, 0x09, 0xEF, 0xBB, 0xBF].contains($0) }
        switch firstVisible {
        case UInt8(ascii: "{"), UInt8(ascii: "["): return "明文 JSON"
        case UInt8(ascii: "<"): return "网页 / XML（可能下载到的是网页而不是文件）"
        default: break
        }
        if data.count >= 64, Self.entropy(data) > 7.5 { return "高熵二进制（加密数据，非明文格式）" }
        return "未知格式（开头字节 " + head.prefix(8).map { String(format: "%02X", $0) }.joined(separator: " ") + "）"
    }

    private static func entropy(_ data: Data) -> Double {
        var counts = [UInt8](repeating: 0, count: 256)
        for byte in data { counts[Int(byte)] += 1 }
        let total = Double(data.count)
        var result = 0.0
        for count in counts where count > 0 {
            let p = Double(count) / total
            result -= p * log2(p)
        }
        return result
    }

    private static func path(_ context: [CodingKey]) -> String {
        let text = context.map { $0.intValue.map { "[\($0)]" } ?? $0.stringValue }
            .joined(separator: ".").replacingOccurrences(of: ".[", with: "[")
        return text.isEmpty ? "（根）" : text
    }

    static func reason(of error: Error) -> String {
        if let e = error as? DecodingError {
            switch e {
            case .keyNotFound(let key, let ctx): return "缺少字段「\(path(ctx.codingPath + [key]))」"
            case .typeMismatch(_, let ctx): return "字段「\(path(ctx.codingPath))」类型不对：\(ctx.debugDescription)"
            case .valueNotFound(_, let ctx): return "字段「\(path(ctx.codingPath))」是空值"
            case .dataCorrupted(let ctx): return "数据损坏（位置 \(path(ctx.codingPath))）：\(ctx.debugDescription)"
            @unknown default: break
            }
        }
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain {
            switch ns.code {
            case 257, 513: return "没有读取权限（请重新从「文件」App 选择该文件）"
            case 260, 4: return "找不到文件（可能还在 iCloud，没下载到本机）"
            default: break
            }
        }
        return (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }

    
    static func describe(kind: ImportKind, url: URL?, data: Data?, error: Error, fileSize: Int64? = nil) -> String {
        var lines = ["\(kind.title)导入失败"]
        if let url {
            var file = "文件：\(url.lastPathComponent)"
            if let size = fileSize ?? data.map({ Int64($0.count) }) { file += "（" + ByteCountFormatter.string(fromByteCount: size, countStyle: .file) + "）" }
            lines.append(file)
        }
        var advice: String?
        if let data {
            let actual = sniff(data)
            lines.append("识别为：\(actual)")
            if kind != .font, let magic = kind.magicText, !actual.contains(magic) {
                if actual.contains("Cay") {
                    advice = "这是另一种 Cay 文件，请到对应的导入入口。"
                } else if actual.contains("JSON") {
                    advice = "需要 Cay 加密格式的 \(kind.expectedExt) 文件。明文 JSON 不接受，请先用 Cay 导出或转换。"
                } else if actual.contains("ZIP") {
                    advice = "请先在「文件」App 里解压，再选里面的 \(kind.expectedExt) 文件。"
                } else if actual.contains("高熵二进制") {
                    advice = "文件已加密但校验不通过，可能被修改过，或不是 Cay 导出的 \(kind.expectedExt) 文件。"
                } else {
                    advice = "需要 Cay 导出的 \(kind.expectedExt) 加密文件。"
                }
            } else if kind == .font, actual.contains("ZIP") {
                advice = "请先在「文件」App 里解压，再选里面的字体文件。"
            }
        }
        lines.append("原因：\(reason(of: error))")
        if let advice { lines.append(advice) }
        if let url, url.lastPathComponent.hasSuffix(".icloud") {
            lines.append("文件还在 iCloud，请先在「文件」App 里点一下下载。")
        }
        return lines.joined(separator: "\n")
    }
}









nonisolated enum LocalInbox {
    enum Kind: String {
        case source, theme, font, backup, tts, highlight, zip

        init?(ext: String) {
            switch ext.lowercased() {
            case "cay": self = .source
            case "ctx": self = .theme
            case "ctm": self = .highlight
            case "ttf", "otf", "ttc", "otc": self = .font
            case "caybak": self = .backup
            case "cav": self = .tts
            case "zip": self = .zip
            default: return nil
            }
        }

        var label: String {
            switch self {
            case .source: return "书源"
            case .theme: return "主题包"
            case .font: return "字体"
            case .backup: return "加密备份"
            case .tts: return "朗读源"
            case .highlight: return "高亮规则"
            case .zip: return "压缩包"
            }
        }
    }

    struct Item: Identifiable {
        let url: URL
        let size: Int64
        let kind: Kind
        var id: String { url.path }
        var name: String { url.lastPathComponent }
    }

    static var documents: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }
    static var dir: URL { documents.appendingPathComponent("导入", isDirectory: true) }

    
    static func ensure() {
        let fm = FileManager.default
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let note = dir.appendingPathComponent("把要导入的文件放在这里.txt")
        if !fm.fileExists(atPath: note.path) {
            let text = "把 .cay 书源、.cav 朗读源、.ctx 主题包、.ctm 高亮规则、.ttf/.otf 字体放进这个文件夹，\n然后在 Cay 里点「从 Cay 文件夹导入」。\n只接受 Cay 导出的文件，明文 JSON 一律不认。\n"
            try? text.write(to: note, atomically: true, encoding: .utf8)
        }
    }

    
    static func scan() -> [Item] {
        let fm = FileManager.default
        var found: [Item] = []
        func add(_ url: URL) {
            guard let kind = Kind(ext: url.pathExtension) else { return }
            let size = (try? fm.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? nil
            found.append(Item(url: url, size: size ?? 0, kind: kind))
        }
        if let walker = fm.enumerator(at: dir, includingPropertiesForKeys: [.isRegularFileKey],
                                      options: [.skipsHiddenFiles]) {
            for case let url as URL in walker {
                if (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true { add(url) }
            }
        }
        if let top = try? fm.contentsOfDirectory(at: documents, includingPropertiesForKeys: [.isRegularFileKey],
                                                 options: [.skipsHiddenFiles]) {
            for url in top where (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true { add(url) }
        }
        return found.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}




import Compression

nonisolated enum MiniZip {
    struct Entry {
        let name: String
        let method: Int
        let compressedSize: Int
        let size: Int
        let localOffset: Int
        var isDirectory: Bool { name.hasSuffix("/") }
        var baseName: String { (name as NSString).lastPathComponent }
    }

    enum ZipError: LocalizedError {
        case notZip
        case unsupported(String)
        case corrupt(String)
        var errorDescription: String? {
            switch self {
            case .notZip: return "这不是有效的 ZIP 压缩包"
            case .unsupported(let why): return "暂不支持这种压缩包：\(why)"
            case .corrupt(let why): return "压缩包已损坏：\(why)"
            }
        }
    }

    private static func u16(_ d: Data, _ o: Int) -> Int {
        Int(d[d.startIndex + o]) | Int(d[d.startIndex + o + 1]) << 8
    }
    private static func u32(_ d: Data, _ o: Int) -> Int {
        u16(d, o) | u16(d, o + 2) << 16
    }

    static func entries(in data: Data) throws -> [Entry] {
        guard data.count >= 22 else { throw ZipError.notZip }
        
        var eocd = -1
        var i = data.count - 22
        let lowest = max(0, data.count - 22 - 65535)
        while i >= lowest {
            if data[data.startIndex + i] == 0x50, data[data.startIndex + i + 1] == 0x4B,
               data[data.startIndex + i + 2] == 0x05, data[data.startIndex + i + 3] == 0x06 { eocd = i; break }
            i -= 1
        }
        guard eocd >= 0 else { throw ZipError.notZip }
        let total = u16(data, eocd + 10)
        let cdOffset = u32(data, eocd + 16)
        if total == 0xFFFF || cdOffset == 0xFFFF_FFFF { throw ZipError.unsupported("ZIP64（超大压缩包）") }

        var result: [Entry] = []
        var p = cdOffset
        for _ in 0..<total {
            guard p + 46 <= data.count, u32(data, p) == 0x0201_4B50 else { throw ZipError.corrupt("目录记录错位") }
            let flags = u16(data, p + 8)
            let method = u16(data, p + 10)
            let comp = u32(data, p + 20)
            let size = u32(data, p + 24)
            let nameLen = u16(data, p + 28)
            let extraLen = u16(data, p + 30)
            let commentLen = u16(data, p + 32)
            let local = u32(data, p + 42)
            guard p + 46 + nameLen <= data.count else { throw ZipError.corrupt("文件名越界") }
            let nameData = data.subdata(in: (data.startIndex + p + 46)..<(data.startIndex + p + 46 + nameLen))
            let name = String(decoding: nameData, as: UTF8.self)
            if flags & 1 != 0 { throw ZipError.unsupported("带密码的压缩包") }
            result.append(Entry(name: name, method: method, compressedSize: comp, size: size, localOffset: local))
            p += 46 + nameLen + extraLen + commentLen
        }
        return result
    }

    static func extract(_ entry: Entry, from data: Data) throws -> Data {
        let o = entry.localOffset
        guard o + 30 <= data.count, u32(data, o) == 0x0403_4B50 else { throw ZipError.corrupt("\(entry.baseName) 的数据头错位") }
        let start = o + 30 + u16(data, o + 26) + u16(data, o + 28)
        guard start + entry.compressedSize <= data.count else { throw ZipError.corrupt("\(entry.baseName) 的数据不完整") }
        let raw = data.subdata(in: (data.startIndex + start)..<(data.startIndex + start + entry.compressedSize))
        switch entry.method {
        case 0:
            return raw
        case 8:
            if entry.size == 0 { return Data() }
            let out = UnsafeMutablePointer<UInt8>.allocate(capacity: entry.size)
            defer { out.deallocate() }
            let written = raw.withUnsafeBytes { buf -> Int in
                guard let base = buf.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_decode_buffer(out, entry.size, base, raw.count, nil, COMPRESSION_ZLIB)
            }
            guard written == entry.size else { throw ZipError.corrupt("\(entry.baseName) 解压后大小对不上") }
            return Data(bytes: out, count: written)
        default:
            throw ZipError.unsupported("压缩方式 \(entry.method)")
        }
    }
}


