import Foundation

// MARK: - Cay 调试捕获
//
// 记录最近一次规则请求的响应，供引擎内部排查使用。
// 纯 Swift 引擎不依赖主线程，因此这里用锁保护的可变存储，
// 而不是 SwiftUI 的 ObservableObject。

nonisolated final class CayDebugCapture: @unchecked Sendable {
    nonisolated(unsafe) static let shared = CayDebugCapture()

    private let lock = NSLock()
    private var _url: String = ""
    private var _status: Int = 0
    private var _body: String = ""
    private var _at: Date?
    private var _count: Int = 0
    private var _jsLogs: [String] = []

    private init() {}

    var url: String { lock.lock(); defer { lock.unlock() }; return _url }
    var status: Int { lock.lock(); defer { lock.unlock() }; return _status }
    var body: String { lock.lock(); defer { lock.unlock() }; return _body }
    var at: Date? { lock.lock(); defer { lock.unlock() }; return _at }
    var count: Int { lock.lock(); defer { lock.unlock() }; return _count }

    func record(url: String, status: Int, body: String) {
        lock.lock()
        _url = url
        _status = status
        _body = body
        _at = Date()
        _count += 1
        lock.unlock()
    }

    func recordJSLog(_ line: String) {
        lock.lock()
        _jsLogs.append(line)
        lock.unlock()
    }

    func consumeJSLogs() -> [String] {
        lock.lock()
        let logs = _jsLogs
        _jsLogs.removeAll()
        lock.unlock()
        return logs
    }

    func consumeRawResponse() -> String? {
        lock.lock()
        let body = _body
        lock.unlock()
        return body.isEmpty ? nil : body
    }

    func beginCapture() {
        lock.lock()
        _url = ""
        _status = 0
        _body = ""
        _at = nil
        _count = 0
        _jsLogs.removeAll()
        lock.unlock()
    }

    func clear() {
        beginCapture()
    }
}
