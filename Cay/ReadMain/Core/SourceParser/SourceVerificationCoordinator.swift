import Foundation

/// 交互式浏览器验证结果（对齐 Cay `WebViewModel.saveVerificationResult` 返回的 `StrResponse`）
nonisolated struct VerificationBrowserResult: Sendable, Equatable {
    let url: String
    let body: String
    let cookieHeader: String

    init(url: String, body: String, cookieHeader: String = "") {
        self.url = url
        self.body = body
        self.cookieHeader = cookieHeader
    }
}

/// 图形验证码输入请求（对齐 Cay `VerificationCodeDialog` / `SourceVerificationHelp.getVerificationCode`）
nonisolated final class SourceVerificationCodeRequest: Sendable, Identifiable {
    private struct State {
        var code = ""
        var completed = false
        var signal: (@Sendable () -> Void)?
    }

    let id = UUID()
    let imageUrl: String
    let imageData: Data?
    let source: BookSource?
    let sourceName: String
    let sourceKey: String
    let baseUrl: String?
    private let state = LockedState(State())

    nonisolated init(
        imageUrl: String,
        imageData: Data?,
        source: BookSource?,
        baseUrl: String? = nil
    ) {
        self.imageUrl = imageUrl
        self.imageData = imageData
        self.source = source
        self.sourceName = source?.name ?? "验证码"
        self.sourceKey = source?.id ?? ""
        self.baseUrl = baseUrl
    }

    func waitForCompletion(timeout: TimeInterval) -> String {
        _ = CayIO.wait(
            timeout: timeout,
            onCancel: { [weak self] in
                self?.complete(code: "")
            }
        ) { signal in
            let shouldSignalImmediately = state.withValue { state in
                if state.completed { return true }
                state.signal = signal
                return false
            }
            if shouldSignalImmediately {
                signal()
            }
        }
        return state.withValue { state in
            state.signal = nil
            return state.code
        }
    }

    func complete(code: String) {
        let signal = state.withValue { state -> (@Sendable () -> Void)? in
            guard !state.completed else { return nil }
            state.code = code
            state.completed = true
            let signal = state.signal
            state.signal = nil
            return signal
        }
        signal?()
    }
}

/// 全局验证弹窗宿主协议（由 UI 层 `GlobalSourceVerificationPresenter` 实现）
nonisolated protocol SourceVerificationUIPresenter: AnyObject, Sendable {
    @MainActor var isAvailable: Bool { get }
    @MainActor func presentBrowser(_ request: JSBrowserRequest) -> Bool
    @MainActor func presentVerificationCode(_ request: SourceVerificationCodeRequest) -> Bool
    @MainActor func dismissRequest(id: UUID)
}

/// 书源验证弹窗协调器（对齐 Cay `SourceVerificationHelp.kt`）
///
/// 职责：
/// 1. 使用串行锁保证同一时刻只弹出一个验证窗口（浏览器验证或图形验证码），并发请求排队等待；
/// 2. 对 `.login` / `.explore` / `.reader` 等带上下文的请求优先允许局部页面认领；
///    未认领或 `.automatic`（搜索 / 详情 / 目录 / 正文 / 源测试）统一交由全局顶层 `UIViewController` 弹出；
/// 3. 封装 `refetchAfterSuccess` 复检逻辑（对齐 Cay `WebViewModel.saveVerificationResult`）；
/// 4. 提供测试注入钩子（`testBrowserVerificationHandler` / `testVerificationCodeHandler`），避免单元测试依赖 UI Scene。
nonisolated final class SourceVerificationCoordinator: @unchecked Sendable {
    static let shared = SourceVerificationCoordinator()

    static let defaultTimeout: TimeInterval = 300

    /// 可取消串行验证闸门（替代不可取消 NSLock，确保取消的任务不会在锁上永久僵死）
    private let verificationGate = DispatchSemaphore(value: 1)
    private let activeVerificationCount = LockedState<Int>(0)
    private let presenterStore = LockedState<(any SourceVerificationUIPresenter)?>(nil)
    private let testBrowserHandlerStore = LockedState<(@Sendable (JSBrowserRequest) -> VerificationBrowserResult?)?>(nil)
    private let testCodeHandlerStore = LockedState<(@Sendable (SourceVerificationCodeRequest) -> String?)?>(nil)
    private let sideEffectQueue = DispatchQueue(label: "com.cay.verification.sideEffect")

    private init() {}

    /// Acquires the serial verification slot while periodically polling `CayIOCancellation.isCurrentThreadCancelled`.
    private func acquireVerificationSlot(timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(max(timeout, 1))
        while Date() < deadline {
            if CayIOCancellation.isCurrentThreadCancelled { return false }
            if verificationGate.wait(timeout: .now() + 0.1) == .success {
                if CayIOCancellation.isCurrentThreadCancelled {
                    verificationGate.signal()
                    return false
                }
                return true
            }
        }
        return false
    }

    private func releaseVerificationSlot() {
        verificationGate.signal()
    }

    /// 供外层 parsingTimeout 暂停倒计时，避免 15s 超时强杀正在交互中的验证浏览器/图形验证码弹窗。
    var isInteractiveVerificationActive: Bool {
        activeVerificationCount.value > 0
    }

    var testBrowserVerificationHandler: (@Sendable (JSBrowserRequest) -> VerificationBrowserResult?)? {
        get { testBrowserHandlerStore.value }
        set { testBrowserHandlerStore.value = newValue }
    }

    var testVerificationCodeHandler: (@Sendable (SourceVerificationCodeRequest) -> String?)? {
        get { testCodeHandlerStore.value }
        set { testCodeHandlerStore.value = newValue }
    }

    func registerPresenter(_ presenter: (any SourceVerificationUIPresenter)?) {
        presenterStore.value = presenter
    }

    /// 同步阻塞式浏览器验证入口（供 `cay.startBrowserAwait` 调用）
    /// 返回 `nil` 表示当前环境无可用 UI 弹窗宿主（如无头单元测试），调用方回退到无头 `SyncWebViewBridge`。
    func presentBrowserAwait(
        _ request: JSBrowserRequest,
        timeout: TimeInterval = SourceVerificationCoordinator.defaultTimeout
    ) -> VerificationBrowserResult? {
        if let testHandler = testBrowserHandlerStore.value {
            guard acquireVerificationSlot(timeout: timeout) else { return nil }
            defer { releaseVerificationSlot() }
            return testHandler(request)
        }

        guard !Thread.isMainThread else {
            Logger.warning("[SourceVerification] 在主线程调用 startBrowserAwait，跳过阻塞弹窗", module: .sourceParser)
            return nil
        }

        guard acquireVerificationSlot(timeout: timeout) else { return nil }
        activeVerificationCount.withValue { $0 += 1 }
        defer {
            activeVerificationCount.withValue { $0 = max(0, $0 - 1) }
            releaseVerificationSlot()
        }

        // 1. 先向当前视图异步广播通知（禁止主线程同步阻塞，避免 AB-BA 死锁），让局部页面确定性认领
        if request.presentationContext != .automatic {
            let claimedLocally = CayIO.waitValue(timeout: 3.0, default: false) { finish in
                Task { @MainActor in
                    NotificationCenter.default.post(
                        name: Notification.Name("JSBridgeStartBrowser"),
                        object: nil,
                        userInfo: ["request": request]
                    )
                    finish(request.handled)
                }
            }
            if claimedLocally || request.handled {
                return request.waitForBrowserResult(timeout: timeout)
            }
        }

        // 2. `.automatic` 或局部未认领请求：交由全局顶层 UIViewController 弹出验证浏览器
        guard let presenter = presenterStore.value else {
            return nil
        }

        let cancelledBeforePresent = LockedState(false)
        let accepted = CayIO.waitValue(timeout: 3.0, default: false) { finish in
            Task { @MainActor in
                guard !cancelledBeforePresent.value, presenter.isAvailable else {
                    finish(false)
                    return
                }
                finish(presenter.presentBrowser(request))
            }
        }
        if !accepted {
            cancelledBeforePresent.value = true
            Task { @MainActor in presenter.dismissRequest(id: request.id) }
            return nil
        }

        let result = request.waitForBrowserResult(timeout: timeout)
        if CayIOCancellation.isCurrentThreadCancelled {
            Task { @MainActor in presenter.dismissRequest(id: request.id) }
        }
        return result
    }

    /// 非阻塞浏览器弹出（供 `cay.startBrowser` 调用，经 verificationGate 串行避免与并发验证弹窗互相冲撞；
    /// 不增加 `activeVerificationCount`，避免 fire-and-forget 弹窗冻结全 App 无关请求的超时计时）
    func presentBrowserSideEffect(_ request: JSBrowserRequest) {
        sideEffectQueue.async { [weak self] in
            guard let self else { return }
            guard self.acquireVerificationSlot(timeout: Self.defaultTimeout) else { return }
            defer {
                self.releaseVerificationSlot()
            }

            let presenter = self.presenterStore.value
            let accepted = CayIO.waitValue(timeout: 3.0, default: false) { finish in
                Task { @MainActor in
                    NotificationCenter.default.post(
                        name: Notification.Name("JSBridgeStartBrowser"),
                        object: nil,
                        userInfo: ["request": request]
                    )
                    if request.handled {
                        finish(true)
                        return
                    }
                    guard let presenter, presenter.isAvailable else {
                        finish(false)
                        return
                    }
                    finish(presenter.presentBrowser(request))
                }
            }
            if accepted {
                _ = request.waitForBrowserResult(timeout: Self.defaultTimeout)
            }
        }
    }

    /// 图形验证码输入入口（JVM 侧已通过 OkHttp 预下载图片字节，Swift 仅负责弹窗显示与采集输入）
    func requestVerificationCode(
        imageUrl: String,
        preloadedImageData: Data? = nil,
        source: BookSource? = nil,
        baseUrl: String? = nil,
        timeout: TimeInterval = SourceVerificationCoordinator.defaultTimeout
    ) -> String {
        let trimmed = imageUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || (preloadedImageData?.isEmpty == false) else { return "" }

        let resolvedURL = trimmed
        let imageData: Data? = preloadedImageData ?? (trimmed.lowercased().hasPrefix("data:") ? Self.decodeDataUriBytes(trimmed) : nil)
        let request = SourceVerificationCodeRequest(
            imageUrl: resolvedURL,
            imageData: imageData,
            source: source,
            baseUrl: baseUrl
        )

        if let testHandler = testCodeHandlerStore.value {
            guard acquireVerificationSlot(timeout: timeout) else { return "" }
            defer { releaseVerificationSlot() }
            return testHandler(request) ?? ""
        }

        guard !Thread.isMainThread else {
            Logger.warning("[SourceVerification] 在主线程调用 getVerificationCode，跳过阻塞弹窗", module: .sourceParser)
            return ""
        }

        guard acquireVerificationSlot(timeout: timeout) else { return "" }
        activeVerificationCount.withValue { $0 += 1 }
        defer {
            activeVerificationCount.withValue { $0 = max(0, $0 - 1) }
            releaseVerificationSlot()
        }

        guard let presenter = presenterStore.value else {
            return ""
        }

        let cancelledBeforePresent = LockedState(false)
        let accepted = CayIO.waitValue(timeout: 3.0, default: false) { finish in
            Task { @MainActor in
                guard !cancelledBeforePresent.value, presenter.isAvailable else {
                    finish(false)
                    return
                }
                finish(presenter.presentVerificationCode(request))
            }
        }

        if !accepted {
            cancelledBeforePresent.value = true
            Task { @MainActor in presenter.dismissRequest(id: request.id) }
            return ""
        }

        let code = request.waitForCompletion(timeout: timeout)
        if CayIOCancellation.isCurrentThreadCancelled {
            Task { @MainActor in presenter.dismissRequest(id: request.id) }
        }
        return code
    }

    /// 供验证码弹窗"点击刷新"使用：统一走 Cay 引擎二进制抓取（自带 Header / Cookie / 重定向 / 限流）
    static func fetchVerificationImageData(
        rawUrl: String,
        resolvedUrl: String,
        source: BookSource?,
        baseUrl: String?
    ) async -> Data? {
        let trimmed = rawUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.lowercased().hasPrefix("data:") {
            return decodeDataUriBytes(trimmed)
        }
        let effectiveSource = source ?? BookSource(id: baseUrl ?? "", name: "")
        guard let data = try? await CayFetchService.fetchResourceBinary(
            source: effectiveSource,
            ruleUrl: trimmed,
            baseUrl: baseUrl ?? effectiveSource.id,
            shouldDecodeImage: false,
            isCover: false,
            rejectTextContentType: true
        ), !data.isEmpty else {
            return nil
        }
        return data
    }

    private static func decodeDataUriBytes(_ uri: String) -> Data? {
        DataURLDecoder.decode(uri)?.data
    }
}

private nonisolated extension CayIO {
    static func waitValue<T: Sendable>(
        timeout: TimeInterval,
        default defaultValue: T,
        _ start: (@escaping @Sendable (T) -> Void) -> Void
    ) -> T {
        let box = LockedState<T>(defaultValue)
        _ = wait(timeout: timeout) { signal in
            start { value in
                box.value = value
                signal()
            }
        }
        return box.value
    }
}
