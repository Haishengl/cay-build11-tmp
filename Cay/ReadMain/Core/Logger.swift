import Foundation
import os

/// 统一日志管理类
/// 通过日志级别和模块过滤控制输出
nonisolated enum Logger {
    
    /// 日志级别
    enum Level: Int, Comparable, Sendable {
        case debug = 0    // 调试信息（最详细）
        case info = 1     // 一般信息
        case warning = 2  // 警告
        case error = 3    // 错误
        case none = 4     // 关闭日志
        
        static func < (lhs: Level, rhs: Level) -> Bool {
            return lhs.rawValue < rhs.rawValue
        }
        
        var emoji: String {
            switch self {
            case .debug: return "🔍"
            case .info: return "ℹ️"
            case .warning: return "⚠️"
            case .error: return "❌"
            case .none: return ""
            }
        }
    }
    
    /// 日志模块
    enum Module: String, Sendable {
        case analyzeUrl = "URL解析"
        case analyzeRule = "规则解析"
        case network = "网络"
        case bookService = "书架"
        case chapterCache = "章节缓存"
        case sourceParser = "配置"
        case search = "搜索"
        case reader = "阅读器"
        case js = "JS执行"
        case general = "通用"
    }
    
    /// 捕获的日志条目
    struct CapturedLogEntry: Sendable {
        let timestamp: Date
        let level: Level
        let module: Module
        let message: String
    }

    struct CaptureSnapshot: Sendable {
        let enabled: Bool
        let count: Int
        let totalChars: Int

        func extraParts(prefix: String = "logCapture") -> [String] {
            [
                "\(prefix)Enabled=\(enabled ? 1 : 0)",
                "\(prefix)Count=\(count)",
                "\(prefix)Chars=\(totalChars)"
            ]
        }
    }

    private struct Configuration: Sendable {
        var logLevel: Level = .warning
        var enabledModules: Set<Module>?
        var showTimestamp = false
        var showFileLocation = false
        var sourceParserMemoryLogsEnabled = true
    }

    private struct CaptureState: Sendable {
        var isEnabled = false
        var logs: [CapturedLogEntry] = []
        var totalChars = 0
    }

    private static let maxCapturedLogEntries = 300
    private static let maxCapturedLogChars = 256_000

    // MARK: - 线程安全配置（使用锁保护可变状态）

    private static let configuration = LockedState(Configuration())

    // MARK: - 日志捕获（供配置测试"系统日志"页面使用）

    private static let captureState = LockedState(CaptureState())
    
    /// 开启/关闭日志捕获
    nonisolated static func setCaptureEnabled(_ enabled: Bool) {
        captureState.withValue { state in
            state.isEnabled = enabled
            if !enabled {
                state.logs.removeAll(keepingCapacity: false)
                state.totalChars = 0
            }
        }
    }
    
    /// 读取并清除已捕获的日志
    nonisolated static func consumeCapturedLogs() -> [CapturedLogEntry] {
        captureState.withValue { state in
            let logs = state.logs
            state.logs.removeAll(keepingCapacity: false)
            state.totalChars = 0
            return logs
        }
    }

    nonisolated static func captureSnapshot() -> CaptureSnapshot {
        captureState.withValue { state in
            CaptureSnapshot(
                enabled: state.isEnabled,
                count: state.logs.count,
                totalChars: state.totalChars
            )
        }
    }
    
    /// 预缓存的 DateFormatter（避免每条日志重复创建）
    private static let timestampFormatter = LockedState<DateFormatter>({
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter
    }())
    
    /// 当前日志级别（低于此级别的不输出）
    /// nonisolated: 显式声明为非隔离，防止 static var 被推断为 @MainActor
    nonisolated static var logLevel: Level {
        get { configuration.withValue { $0.logLevel } }
        set { configuration.withValue { $0.logLevel = newValue } }
    }
    
    /// 启用的模块（nil 表示全部启用）
    nonisolated static var enabledModules: Set<Module>? {
        get { configuration.withValue { $0.enabledModules } }
        set { configuration.withValue { $0.enabledModules = newValue } }
    }
    
    /// 是否显示时间戳
    nonisolated static var showTimestamp: Bool {
        get { configuration.withValue { $0.showTimestamp } }
        set { configuration.withValue { $0.showTimestamp = newValue } }
    }
    
    /// 是否显示文件位置
    nonisolated static var showFileLocation: Bool {
        get { configuration.withValue { $0.showFileLocation } }
        set { configuration.withValue { $0.showFileLocation = newValue } }
    }

    /// 是否输出 SourceParser 内存调试日志（如 [SourceParserMemDebug] / [MEM-TRACE]）
    nonisolated static var sourceParserMemoryLogsEnabled: Bool {
        get { configuration.withValue { $0.sourceParserMemoryLogsEnabled } }
        set { configuration.withValue { $0.sourceParserMemoryLogsEnabled = newValue } }
    }
    
    // MARK: - 快捷方法
    
    nonisolated static func debug(_ message: String, module: Module = .general, file: String = #file, line: Int = #line) {
        log(message, level: .debug, module: module, file: file, line: line)
    }
    
    nonisolated static func info(_ message: String, module: Module = .general, file: String = #file, line: Int = #line) {
        log(message, level: .info, module: module, file: file, line: line)
    }
    
    nonisolated static func warning(_ message: String, module: Module = .general, file: String = #file, line: Int = #line) {
        log(message, level: .warning, module: module, file: file, line: line)
    }
    
    nonisolated static func error(_ message: String, module: Module = .general, file: String = #file, line: Int = #line) {
        log(message, level: .error, module: module, file: file, line: line)
    }
    
    /// 记录错误对象（自动提取描述信息）
    nonisolated static func error(_ error: Error, context: String = "", module: Module = .general, file: String = #file, line: Int = #line) {
        let desc = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        let message = context.isEmpty ? desc : "\(context): \(desc)"
        log(message, level: .error, module: module, file: file, line: line)
    }
    
    // MARK: - 核心方法
    
    nonisolated private static func log(_ message: String, level: Level, module: Module, file: String, line: Int) {
        // 捕获模式：无视级别过滤，存入缓冲区
        captureState.withValue { state in
            if state.isEnabled {
                state.logs.append(CapturedLogEntry(timestamp: Date(), level: level, module: module, message: message))
                state.totalChars += message.count
                while state.logs.count > maxCapturedLogEntries || state.totalChars > maxCapturedLogChars {
                    guard !state.logs.isEmpty else {
                        state.totalChars = 0
                        break
                    }
                    let removed = state.logs.removeFirst()
                    state.totalChars = max(0, state.totalChars - removed.message.count)
                }
            }
        }
        
        // 原子快照配置，减少锁持有时间
        let (currentLevel, enabled, timestamp, fileLocation, sourceParserMemoryLogsEnabled) = configuration.withValue { state in
            (
                state.logLevel,
                state.enabledModules,
                state.showTimestamp,
                state.showFileLocation,
                state.sourceParserMemoryLogsEnabled
            )
        }

        if !sourceParserMemoryLogsEnabled, isSourceParserMemoryDebugMessage(message) {
            return
        }
        
        // 检查日志级别
        guard level >= currentLevel else { return }
        
        // 检查模块过滤
        if let enabled, !enabled.contains(module) {
            return
        }
        
        var output = "\(level.emoji) [\(module.rawValue)]"
        
        if timestamp {
            let formattedTimestamp = timestampFormatter.withValue { $0.string(from: Date()) }
            output = "[\(formattedTimestamp)] " + output
        }
        
        output += " \(message)"
        
        if fileLocation {
            let fileName = (file as NSString).lastPathComponent
            output += " (\(fileName):\(line))"
        }
        
        print(output)
    }

    nonisolated private static func isSourceParserMemoryDebugMessage(_ message: String) -> Bool {
        message.hasPrefix("[SourceParserMemDebug]") || message.hasPrefix("[MEM-TRACE]")
    }
    
    // MARK: - 配置预设
    
    /// 开发模式：显示所有日志
    nonisolated static func enableDevMode() {
        configuration.withValue { state in
            state.logLevel = .debug
            state.enabledModules = nil
            state.showTimestamp = true
            state.showFileLocation = true
        }
    }
    
    /// 生产模式：只显示警告和错误
    nonisolated static func enableProdMode() {
        configuration.withValue { state in
            state.logLevel = .warning
            state.enabledModules = nil
            state.showTimestamp = false
            state.showFileLocation = false
        }
    }
    
    /// 专注配置解析：只显示关键解析日志（排除 JS 异常噪音）
    nonisolated static func enableSourceParsingMode() {
        configuration.withValue { state in
            state.logLevel = .warning
            state.enabledModules = [.sourceParser, .search, .chapterCache]
            state.showTimestamp = false
            state.showFileLocation = false
        }
    }
    
    /// 静默模式：只显示错误
    nonisolated static func enableQuietMode() {
        configuration.withValue { state in
            state.logLevel = .error
            state.enabledModules = nil
            state.showTimestamp = false
            state.showFileLocation = false
        }
    }
}
