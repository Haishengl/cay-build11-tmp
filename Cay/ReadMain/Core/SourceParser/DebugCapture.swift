import Foundation

// MARK: - Parse Diagnostic Types

/// 解析步骤分类
nonisolated enum ParseStep: String, Sendable {
    case httpRequest    = "HTTP请求"
    case ruleExecution  = "规则执行"
    case jsExecution    = "JS执行"
    case webViewRequest = "WebView请求"
    case contentDecode  = "内容解码"
    case loginCheck     = "登录检查"
}

/// 解析步骤结果
nonisolated enum ParseStepResult: Sendable {
    /// 成功，附带产出数量（如匹配条数、字符数）
    case success(count: Int)
    /// 无结果（规则未匹配、空响应等）
    case empty
    /// 出错，附带错误描述
    case error(String)
}

/// 单步解析诊断记录
nonisolated struct ParseDiagnostic: Sendable {
    let step: ParseStep
    let rule: String?
    let result: ParseStepResult
    let duration: TimeInterval
    let timestamp: Date
    
    init(step: ParseStep, rule: String? = nil, result: ParseStepResult, duration: TimeInterval) {
        self.step = step
        self.rule = rule
        self.result = result
        self.duration = duration
        self.timestamp = Date()
    }

    var estimatedCharacterCount: Int {
        let ruleChars = rule?.count ?? 0
        let resultChars: Int
        switch result {
        case let .success(count):
            resultChars = String(count).count + 8
        case .empty:
            resultChars = 5
        case let .error(message):
            resultChars = message.count + 6
        }
        return step.rawValue.count + ruleChars + resultChars + 24
    }
}

// MARK: - Debug Capture

/// 调试模式下的原始响应/正文/JS日志捕获器
/// 从 LocalSourceParser 中提取，职责单一：捕获、存储、消费调试数据
nonisolated final class DebugCapture: Sendable {
    private struct State: Sendable {
        var enabled = false
        var lastRawResponse: String?
        var lastRawContent: String?
        var jsConsoleLogs: [String] = []
        var jsConsoleLogChars = 0
        var diagnostics: [ParseDiagnostic] = []
        var diagnosticChars = 0
    }

    private let maxJsConsoleLogs = 200
    private let maxJsConsoleLogChars = 128_000
    private let maxDiagnostics = 300
    private let maxDiagnosticChars = 128_000

    struct Snapshot: Sendable {
        let enabled: Bool
        let rawResponseChars: Int
        let rawContentChars: Int
        let jsLogCount: Int
        let jsLogChars: Int
        let diagnosticCount: Int
        let diagnosticChars: Int

        func extraParts(prefix: String = "capture") -> [String] {
            [
                "\(prefix)Enabled=\(enabled ? 1 : 0)",
                "\(prefix)ResponseChars=\(rawResponseChars)",
                "\(prefix)ContentChars=\(rawContentChars)",
                "\(prefix)JsLogs=\(jsLogCount)",
                "\(prefix)JsChars=\(jsLogChars)",
                "\(prefix)Diagnostics=\(diagnosticCount)",
                "\(prefix)DiagnosticChars=\(diagnosticChars)"
            ]
        }
    }
    
    static let shared = DebugCapture()
    private init() {}
    
    private let state = LockedState(State())
    
    /// 开启/关闭原始响应捕获（同时同步至 JVM 引擎 `debugRecording` 开关）
    func setEnabled(_ enabled: Bool) {
        state.withValue { state in
            state.enabled = enabled
            if !enabled {
                state.lastRawResponse = nil
                state.lastRawContent = nil
                state.jsConsoleLogs.removeAll(keepingCapacity: false)
                state.jsConsoleLogChars = 0
                state.diagnostics.removeAll(keepingCapacity: false)
                state.diagnosticChars = 0
            }
        }
        CayWebBookClient.setDebugRecordingEnabled(enabled)
    }
    
    var isEnabled: Bool {
        state.withValue { $0.enabled }
    }

    func snapshot() -> Snapshot {
        state.withValue { state in
            Snapshot(
                enabled: state.enabled,
                rawResponseChars: state.lastRawResponse?.count ?? 0,
                rawContentChars: state.lastRawContent?.count ?? 0,
                jsLogCount: state.jsConsoleLogs.count,
                jsLogChars: state.jsConsoleLogChars,
                diagnosticCount: state.diagnostics.count,
                diagnosticChars: state.diagnosticChars
            )
        }
    }
    
    /// 存储原始响应（HTTP 响应体）
    func storeResponse(_ response: String) {
        state.withValue { state in
            if state.enabled {
                state.lastRawResponse = response
            }
        }
    }
    
    /// 存储未渲染正文（规则提取后、格式化前的原始内容）
    func storeRawContent(_ content: String) {
        state.withValue { state in
            if state.enabled {
                state.lastRawContent = content
            }
        }
    }
    
    /// 追加一条 JS 控制台日志
    func appendJsLog(_ message: String) {
        state.withValue { state in
            if state.enabled {
                state.jsConsoleLogs.append(message)
                state.jsConsoleLogChars += message.count
                while state.jsConsoleLogs.count > maxJsConsoleLogs || state.jsConsoleLogChars > maxJsConsoleLogChars {
                    guard !state.jsConsoleLogs.isEmpty else {
                        state.jsConsoleLogChars = 0
                        break
                    }
                    let removed = state.jsConsoleLogs.removeFirst()
                    state.jsConsoleLogChars = max(0, state.jsConsoleLogChars - removed.count)
                }
            }
        }
    }
    
    /// 读取并清除上一次捕获的原始响应
    func consumeLastRawResponse() -> String? {
        state.withValue { state in
            let value = state.lastRawResponse
            state.lastRawResponse = nil
            return value
        }
    }
    
    /// 读取并清除上一次捕获的未渲染正文
    func consumeLastRawContent() -> String? {
        state.withValue { state in
            let value = state.lastRawContent
            state.lastRawContent = nil
            return value
        }
    }
    
    /// 读取并清除已捕获的 JS 控制台日志
    func consumeJsConsoleLogs() -> [String] {
        state.withValue { state in
            let value = state.jsConsoleLogs
            state.jsConsoleLogs.removeAll(keepingCapacity: false)
            state.jsConsoleLogChars = 0
            return value
        }
    }
    
    // MARK: - Diagnostics
    
    /// 记录一条解析诊断（仅 debug 模式下记录）
    func recordDiagnostic(_ diagnostic: ParseDiagnostic) {
        state.withValue { state in
            if state.enabled {
                state.diagnostics.append(diagnostic)
                state.diagnosticChars += diagnostic.estimatedCharacterCount
                while state.diagnostics.count > maxDiagnostics || state.diagnosticChars > maxDiagnosticChars {
                    guard !state.diagnostics.isEmpty else {
                        state.diagnosticChars = 0
                        break
                    }
                    let removed = state.diagnostics.removeFirst()
                    state.diagnosticChars = max(0, state.diagnosticChars - removed.estimatedCharacterCount)
                }
            }
        }
    }
    
    /// 读取并清除诊断记录
    func consumeDiagnostics() -> [ParseDiagnostic] {
        state.withValue { state in
            let value = state.diagnostics
            state.diagnostics.removeAll(keepingCapacity: false)
            state.diagnosticChars = 0
            return value
        }
    }
}
