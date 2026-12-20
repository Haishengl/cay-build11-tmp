import Foundation

// MARK: - Cay 引擎兼容层（替代 JVM 的 CayCoreEngine）
//
// 原实现通过 `CayCoreEngine.xcframework`（OpenJDK + cay-core 165 文件）执行规则。
// 现实现为纯 Swift 的 Cay 引擎，规则能力与命名规范全部使用 cay 短名。
//
// 本文件提供与原 JVM 模块**同名同签名**的兼容入口，使得 Cay 的宿主层
// （CayCoreEngineHost / CayWebBookClient / CayPlatformIOHost）无需改动。
//
// 命名规范：对外 API 名沿用宿主层既有拼写（Cay 规则/JS API 内部一律 cay 短名）。

// MARK: - 引擎入口（替代 CayEngine）

nonisolated enum CayEngine {

    /// JVM 的 initialize(withDataDir:)：Cay 引擎的数据目录由宿主沙盒管理。
    static func initialize(withDataDir dirPath: String) throws {}

    /// JVM 的 registerDefaultHost：Cay 引擎直接持有宿主能力，无需注册。
    static func registerDefaultHost(_ host: Any) {}

    /// JVM 的 updateRuntimeConfig：Cay 运行时配置同步。
    static func updateRuntimeConfig(_ config: [String: Any]) {
        CayRuntimeConfig.shared.update(config)
    }

    /// JVM 的 updateRuntimeConfig(json)：Cay 运行时配置同步。
    static func updateRuntimeConfig(_ json: String) {
        guard let data = json.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
        CayRuntimeConfig.shared.update(obj)
    }

    /// JVM 的 cancelTask：Cay 侧协作式取消。
    static func cancelTask(_ taskId: String) {
        CayTaskRegistry.shared.cancel(taskId)
    }

    /// 执行一个引擎动作（Cay 引擎）。
    static func invoke(_ action: String, payloadJson: String?, host: CayPlatformHost?, taskId: String?) throws -> String {
        try CayEngineHost.invoke(action, payloadJson: payloadJson, host: host)
    }

    /// 执行一个引擎动作并返回二进制数据（Cay 引擎）。
    static func invokeBinary(_ action: String, payloadJson: String?, inputData: Data?, host: CayPlatformHost?, taskId: String?) throws -> Data {
        try CayEngineHost.invokeBinary(action, payloadJson: payloadJson, inputData: inputData, host: host)
    }

    /// JVM 的 trimMemory()：Cay 侧清理引擎缓存。
    static func trimMemory() {
        CayCacheBridge.trim()
    }
}

// MARK: - Cay 任务注册表（替代 JVM 协程取消）

/// 记录正在运行的 Cay 任务，支持协作式取消。
nonisolated final class CayTaskRegistry: @unchecked Sendable {
    static let shared = CayTaskRegistry()

    private let lock = NSLock()
    private var cancelled: Set<String> = []

    func cancel(_ taskId: String) {
        lock.lock()
        cancelled.insert(taskId)
        lock.unlock()
    }

    func isCancelled(_ taskId: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled.contains(taskId)
    }

    func finish(_ taskId: String) {
        lock.lock()
        cancelled.remove(taskId)
        lock.unlock()
    }
}

// MARK: - Cay 运行时配置（替代 JVM RuntimeConfig 通道）

nonisolated final class CayRuntimeConfig: @unchecked Sendable {
    static let shared = CayRuntimeConfig()

    private let lock = NSLock()
    private var config: [String: Any] = [:]
    private var controlHandlers: [String: ([String: Any]) -> Void] = [:]

    func update(_ cfg: [String: Any]) {
        lock.lock()
        config.merge(cfg) { _, new in new }
        lock.unlock()
    }

    func push() {
        lock.lock()
        let snapshot = config
        lock.unlock()
        CayLog.debug("cay", "运行时配置同步：\(snapshot.keys.sorted())")
    }

    func push(control: [String: Any]) {
        lock.lock()
        let handlers = controlHandlers
        lock.unlock()
        if let evict = control["evictCookieDomain"] as? String {
            CayCookieBridge.evict(domain: evict)
        }
        if control["evictAllCookieMemory"] as? Bool == true {
            CayCookieBridge.evictAll()
        }
        if let key = control["evictCacheKey"] as? String {
            CayCacheBridge.evict(key: key)
        }
        _ = handlers
    }

    func invokeControl(action: String, payload: [String: Any]) {
        lock.lock()
        let handler = controlHandlers[action]
        lock.unlock()
        handler?(payload)
    }

    func trimMemory() {
        CayCacheBridge.trim()
    }
}

// MARK: - Cay 缓存与 Cookie 桥

nonisolated enum CayCacheBridge {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [String: Any] = [:]

    static func evict(key: String) {
        lock.lock()
        cache.removeValue(forKey: key)
        lock.unlock()
    }

    static func trim() {
        lock.lock()
        cache.removeAll()
        lock.unlock()
    }
}

nonisolated enum CayCookieBridge {
    static func evict(domain: String) {
        CayLog.debug("cay", "清理 Cookie 域：\(domain)")
    }

    static func evictAll() {
        CayLog.debug("cay", "清理全部 Cookie 缓存")
    }
}

// MARK: - 宿主协议（原由 CayCoreEngine.xcframework 导出）
//
// Cay 的 `CayPlatformIOHost` 原本实现的是 JVM 模块导出的 `CayPlatformHost` 协议。
// 换成纯 Swift 的 Cay 引擎后不再需要那个 xcframework，这里用同样的签名补回协议声明，
// 宿主层代码（CayPlatformIOHost / CayWebBookClient）无需改动。

/// 引擎与宿主之间的能力接口（WebView、Cookie、UI 提示、平台查询、领域事件）。
nonisolated protocol CayPlatformHost: AnyObject {
    /// 在 WebView 中加载请求。
    func webViewLoad(withRequestJson requestJson: String) throws -> CayPlatformResponse
    /// 弹出宿主 UI 提示（验证码 / 网页 / toast / 确认框）。
    func presentUiPrompt(withKind kind: String, metaJson: String?, binaryData: Data?) -> CayPlatformResponse?
    /// 读写 Cookie。
    func webCookies(withOp op: String, payloadJson: String?) -> String?
    /// 平台数据查询（书源 / 书籍 / 章节 / 朗读源 / 替换规则…）。
    func platformQuery(withOp op: String, payloadJson: String?) -> String?
    /// 领域事件通知（搜索会话、换源、进度等）。
    func onDomainEvent(withTopic topic: String, payloadJson: String?)
}

/// 宿主响应（原由 CayCoreEngine.xcframework 导出）。
nonisolated struct CayPlatformResponse {
    var url: String
    var body: String
    var bodyData: Data?
    var statusCode: Int
    var headers: [String: String]
    var multiHeaders: [[String: String]]?
    var isRedirect: Bool
    var cookieHeader: String?

    init(
        url: String,
        body: String,
        bodyData: Data?,
        statusCode: Int,
        headers: [String: String],
        multiHeaders: [[String: String]]?,
        isRedirect: Bool,
        cookieHeader: String?
    ) {
        self.url = url
        self.body = body
        self.bodyData = bodyData
        self.statusCode = statusCode
        self.headers = headers
        self.multiHeaders = multiHeaders
        self.isRedirect = isRedirect
        self.cookieHeader = cookieHeader
    }
}
