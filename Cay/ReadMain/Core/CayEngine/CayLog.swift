import Foundation
import SwiftUI
import Combine



nonisolated enum LogLevel: String, Codable, CaseIterable, Identifiable {
    case debug = "DEBUG"
    case info = "INFO"
    case warn = "WARN"
    case error = "ERROR"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .debug: return "调试"
        case .info: return "信息"
        case .warn: return "警告"
        case .error: return "错误"
        }
    }

    @MainActor
    var color: Color {
        switch self {
        case .debug: return Color(uiColor: ColorCache.color("#8E9098"))
        case .info: return Color(uiColor: ColorCache.color("#3E8E7E"))
        case .warn: return Color(uiColor: ColorCache.color("#C08A3E"))
        case .error: return Color(uiColor: ColorCache.color("#C0524B"))
        }
    }

    var priority: Int {
        switch self {
        case .debug: return 0
        case .info: return 1
        case .warn: return 2
        case .error: return 3
        }
    }
}

nonisolated struct LogEntry: Identifiable, Equatable {
    let id = UUID()
    
    let date: Date
    let level: LogLevel
    let tag: String
    let message: String

    var timeText: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter.string(from: date)
    }

    
    
    
    var line: String {
        "[\(Self.stamp(date))] [\(level.rawValue)] [\(tag)] \(message)"
    }

    static let stampFormat = "yyyy-MM-dd HH:mm:ss.SSS"

    static func stamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = stampFormat
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter.string(from: date)
    }
}





nonisolated final class CayLog: ObservableObject, @unchecked Sendable {
    nonisolated(unsafe) static let shared = CayLog()

    
    private(set) var entries: [LogEntry] = []

    private(set) var totalCount: Int = 0
    private(set) var errorCount: Int = 0

    private var didLoadOnMain = false
    private var pendingEntries: [LogEntry] = []
    private var pendingTotal: Int = 0
    private var pendingErrors: Int = 0

    private let ioQueue = DispatchQueue(label: "io.github.qimooo.cay.log", qos: .utility)
    private let maxMemory = 600
    private let maxFileBytes: UInt64 = 2 * 1024 * 1024

    
    static let defaultRetentionDays = 7
    
    private var retentionDays: Int = CayLog.defaultRetentionDays

    private(set) var fileURL: URL

    private init() {
        let url = AppPaths.root.appendingPathComponent("cay.log")
        fileURL = url
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil)
        }
        loadRecent()
        ioQueue.async { [weak self] in
            self?.purgeFile(days: Self.defaultRetentionDays)
        }
    }

    func ensureLoadedOnMain() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.ensureLoadedOnMain() }
            return
        }
        guard !didLoadOnMain else { return }
        didLoadOnMain = true
        loadRecentOnMain()
    }

    
    private func loadRecent() {
        guard let text = try? String(contentsOf: fileURL, encoding: .utf8) else { return }
        let tail = text.split(separator: "\n").suffix(400)
        for raw in tail {
            if let entry = Self.parse(String(raw)) { pendingEntries.append(entry) }
        }
        pendingTotal = pendingEntries.count
        pendingErrors = pendingEntries.filter { $0.level == .error }.count
    }

    func loadRecentOnMain() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.loadRecentOnMain() }
            return
        }
        for entry in pendingEntries { entries.append(entry) }
        totalCount += pendingTotal
        errorCount += pendingErrors
        pendingEntries.removeAll()
        pendingTotal = 0
        pendingErrors = 0
        purgeMemory(cutoff: Self.cutoffDate(days: retentionDays))
    }

    private static func parse(_ line: String) -> LogEntry? {
        
        
        guard line.hasPrefix("[") else { return nil }
        let parts = line.split(separator: "]", maxSplits: 3, omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        let stampText = String(parts[0].dropFirst()).trimmingCharacters(in: .whitespaces)
        let levelText = String(parts[1]).trimmingCharacters(in: CharacterSet(charactersIn: " ["))
        let tag = String(parts[2]).trimmingCharacters(in: CharacterSet(charactersIn: " ["))
        var message = String(parts[3])
        if message.hasPrefix(" ") { message.removeFirst() }
        guard let level = LogLevel(rawValue: levelText) else { return nil }

        let full = DateFormatter()
        full.dateFormat = LogEntry.stampFormat
        full.locale = Locale(identifier: "en_US_POSIX")
        let timeOnly = DateFormatter()
        timeOnly.dateFormat = "HH:mm:ss.SSS"

        let date: Date
        if let d = full.date(from: stampText) {
            date = d
        } else if let t = timeOnly.date(from: stampText) {
            
            
            let calendar = Calendar.current
            let comps = calendar.dateComponents([.hour, .minute, .second], from: t)
            date = calendar.date(bySettingHour: comps.hour ?? 0,
                                 minute: comps.minute ?? 0,
                                 second: comps.second ?? 0,
                                 of: Date()) ?? Date()
        } else {
            date = Date()
        }
        return LogEntry(date: date, level: level, tag: tag, message: message)
    }

    

    nonisolated static func debug(_ tag: String, _ message: String) {
        log(.debug, tag, message)
    }

    nonisolated static func info(_ tag: String, _ message: String) {
        log(.info, tag, message)
    }

    nonisolated static func warn(_ tag: String, _ message: String) {
        log(.warn, tag, message)
    }

    nonisolated static func error(_ tag: String, _ message: String) {
        log(.error, tag, message)
    }

    
    
    private nonisolated static let redactPatterns: [(NSRegularExpression, String)] = {
        let make = { (pattern: String) -> (NSRegularExpression, String) in
            (try! NSRegularExpression(pattern: pattern, options: .caseInsensitive), "***")
        }
        return [
            make(#""password"\s*:\s*"[^"]*""#),
            make(#""cookie"\s*:\s*"[^"]*""#),
            make(#"token=[^\s&"'<>]+"#),
            make(#"authorization\s*[:=]\s*[^\s&"'<>]+"#),
            make(#" Cookie:\s*[^\s&"'<>]+"#)
        ]
    }()

    private nonisolated static func redact(_ message: String) -> String {
        var out = message
        for (regex, replacement) in redactPatterns {
            out = regex.stringByReplacingMatches(
                in: out, range: NSRange(out.startIndex..., in: out), withTemplate: replacement)
        }
        return out
    }

    nonisolated static func log(_ level: LogLevel, _ tag: String, _ message: String) {
        let entry = LogEntry(date: Date(), level: level, tag: tag, message: Self.redact(message))
        let shared = CayLog.shared
        shared.ioQueue.async { shared.writeToFile(entry) }
        DispatchQueue.main.async {
            shared.appendInMemory(entry)
        }
    }

    private func appendInMemory(_ entry: LogEntry) {
        entries.append(entry)
        totalCount += 1
        if entry.level == .error { errorCount += 1 }
        if entries.count > maxMemory {
            entries.removeFirst(entries.count - maxMemory)
        }
        
        purgeMemory(cutoff: Self.cutoffDate(days: retentionDays))
    }

    private func writeToFile(_ entry: LogEntry) {
        guard let data = (entry.line + "\n").data(using: .utf8) else { return }
        if let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
           let size = attrs[.size] as? UInt64, size > maxFileBytes {
            rotate()
        }
        if let handle = try? FileHandle(forWritingTo: fileURL) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        }
    }

    private func rotate() {
        let old = fileURL.deletingPathExtension().appendingPathExtension("log.1")
        try? FileManager.default.removeItem(at: old)
        try? FileManager.default.moveItem(at: fileURL, to: old)
        FileManager.default.createFile(atPath: fileURL.path, contents: nil)
    }

    

    
    private static func cutoffDate(days: Int, now: Date = Date()) -> Date {
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: now)
        return calendar.date(byAdding: .day, value: -(max(1, days) - 1), to: start) ?? start
    }

    
    
    func setRetentionDays(_ days: Int) {
        let clamped = max(1, days)
        let changed = clamped != retentionDays
        retentionDays = clamped
        purgeMemory(cutoff: Self.cutoffDate(days: clamped))
        
        if changed {
            ioQueue.async { [weak self] in
                self?.purgeFile(days: clamped)
            }
        }
    }

    
    private func purgeMemory(cutoff: Date) {
        let expired = entries.prefix { $0.date < cutoff }
        let removed = expired.count
        guard removed > 0 else { return }
        let removedErrors = expired.filter { $0.level == .error }.count
        entries.removeFirst(removed)
        totalCount = max(0, totalCount - removed)
        errorCount = max(0, errorCount - removedErrors)
    }

    
    
    
    
    private func purgeFile(days: Int) {
        let cutoff = Self.cutoffDate(days: days)
        guard let text = try? String(contentsOf: fileURL, encoding: .utf8), !text.isEmpty else { return }
        let kept = text.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { raw in
                guard let entry = Self.parse(String(raw)) else { return true }  
                return entry.date >= cutoff
            }
            .map(String.init)
            .joined(separator: "\n")
        try? Data(kept.utf8).write(to: fileURL, options: .atomic)
    }

    

    func fileText() -> String {
        (try? String(contentsOf: fileURL, encoding: .utf8)) ?? ""
    }

    func fileSizeText() -> String {
        let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path)
        let size = (attrs?[.size] as? UInt64) ?? 0
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useKB, .useMB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: Int64(size))
    }

    func clear() {
        entries.removeAll()
        totalCount = 0
        errorCount = 0
        ioQueue.async { [weak self] in
            guard let self else { return }
            FileManager.default.createFile(atPath: self.fileURL.path, contents: nil)
        }
    }

    
    

    
    static func snippet(_ text: String, limit: Int = 240) -> String {
        let flat = text
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
        var collapsed = ""
        var lastWasSpace = false
        for character in flat {
            if character == " " {
                if !lastWasSpace { collapsed.append(character) }
                lastWasSpace = true
            } else {
                collapsed.append(character)
                lastWasSpace = false
            }
        }
        if collapsed.count <= limit { return collapsed }
        return String(collapsed.prefix(limit)) + "…(共 \(text.count) 字符)"
    }
}
