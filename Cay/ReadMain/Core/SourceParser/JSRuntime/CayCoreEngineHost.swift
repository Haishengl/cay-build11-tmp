import Foundation

/// TaskId-scoped cooperative cancellation registry bridging Swift `Task` cancellation to blocking
/// platform primitives (URLSession / WKWebView / UI verification prompts) across Swift, GCD, JNI,
/// and Kotlin coroutine worker threads.
///
/// Design invariants:
/// - Cancellation is anchored EXCLUSIVELY to `taskId` (never to reusable OS/GCD threads),
///   eliminating cross-task thread poisoning when GCD recycles worker threads.
/// - Each handler is registered once under its `taskId` (zero double-invocation).
/// - `cancelledTaskIds` only tracks active tasks and is pruned on task completion (zero leaks).
nonisolated enum CayIOCancellation {
    private struct Entry {
        let token: UUID
        let handler: @Sendable () -> Void
    }

    private struct RegistryState {
        var threadTaskIds: [ObjectIdentifier: String] = [:]
        var taskHandlers: [String: [Entry]] = [:]
        var activeTaskRefCounts: [String: Int] = [:]
        var cancelledTaskIds: Set<String> = []
    }

    private static let state = LockedState(RegistryState())

    /// Marks a `taskId` as active (reference-counted so inherited reentrant calls share the root taskId safely).
    static func registerActiveTask(_ taskId: String) {
        state.withValue { s in
            s.activeTaskRefCounts[taskId, default: 0] += 1
        }
    }

    /// Releases one active reference for `taskId`, pruning cancellation state once the last holder exits.
    static func finishActiveTask(_ taskId: String) {
        state.withValue { s in
            let next = (s.activeTaskRefCounts[taskId] ?? 1) - 1
            if next <= 0 {
                s.activeTaskRefCounts.removeValue(forKey: taskId)
                s.cancelledTaskIds.remove(taskId)
                s.taskHandlers.removeValue(forKey: taskId)
            } else {
                s.activeTaskRefCounts[taskId] = next
            }
        }
    }

    static func beginRunOnCurrentThread(taskId: String) {
        let id = ObjectIdentifier(Thread.current)
        state.withValue { s in
            if s.activeTaskRefCounts[taskId] == nil {
                s.activeTaskRefCounts[taskId] = 1
            }
            s.threadTaskIds[id] = taskId
        }
    }

    static func endRunOnCurrentThread(taskId: String? = nil) {
        let id = ObjectIdentifier(Thread.current)
        state.withValue { s in
            let tid = taskId ?? s.threadTaskIds[id]
            s.threadTaskIds.removeValue(forKey: id)
            if let tid {
                let next = (s.activeTaskRefCounts[tid] ?? 1) - 1
                if next <= 0 {
                    s.activeTaskRefCounts.removeValue(forKey: tid)
                    s.taskHandlers.removeValue(forKey: tid)
                    s.cancelledTaskIds.remove(tid)
                } else {
                    s.activeTaskRefCounts[tid] = next
                }
            }
        }
    }

    static func isTaskCancelled(_ taskId: String) -> Bool {
        state.withValue { $0.cancelledTaskIds.contains(taskId) }
    }

    /// Binds `taskId` onto the current OS thread (e.g. a JVM `Dispatchers.IO` thread invoking a
    /// blocking JNI callback) for the dynamic scope of `body`.
    static func withTaskId<T>(_ taskId: String?, _ body: () throws -> T) rethrows -> T {
        guard let taskId, !taskId.isEmpty else { return try body() }
        let id = ObjectIdentifier(Thread.current)
        let prev = state.withValue { s -> String? in
            let old = s.threadTaskIds[id]
            s.threadTaskIds[id] = taskId
            return old
        }
        defer {
            state.withValue { s in
                if let prev {
                    s.threadTaskIds[id] = prev
                } else {
                    s.threadTaskIds.removeValue(forKey: id)
                }
            }
        }
        return try body()
    }

    static var currentTaskId: String? {
        let id = ObjectIdentifier(Thread.current)
        return state.withValue { $0.threadTaskIds[id] }
    }

    static var isCurrentThreadCancelled: Bool {
        if Thread.current.isCancelled { return true }
        let id = ObjectIdentifier(Thread.current)
        return state.withValue { s in
            guard let tid = s.threadTaskIds[id] else { return false }
            return s.cancelledTaskIds.contains(tid)
        }
    }

    static func registerCurrentThread(_ cancelHandler: @escaping @Sendable () -> Void) -> (String?, UUID)? {
        let id = ObjectIdentifier(Thread.current)
        let token = UUID()
        let result = state.withValue { s -> (cancelled: Bool, taskId: String?) in
            let tid = s.threadTaskIds[id]
            if Thread.current.isCancelled || (tid.map { s.cancelledTaskIds.contains($0) } == true) {
                return (true, tid)
            }
            if let tid {
                let entry = Entry(token: token, handler: cancelHandler)
                s.taskHandlers[tid, default: []].append(entry)
            }
            return (false, tid)
        }
        if result.cancelled {
            cancelHandler()
            return nil
        }
        return (result.taskId, token)
    }

    static func unregister(_ registration: (String?, UUID)?) {
        guard let (tid, token) = registration, let tid else { return }
        state.withValue { s in
            if var tstack = s.taskHandlers[tid] {
                tstack.removeAll { $0.token == token }
                if tstack.isEmpty {
                    s.taskHandlers.removeValue(forKey: tid)
                } else {
                    s.taskHandlers[tid] = tstack
                }
            }
        }
    }

    /// Cancels all handlers registered for `taskId`. Safe to call from any thread at any point.
    static func trigger(taskId: String) {
        let handlers = state.withValue { s -> [@Sendable () -> Void] in
            if (s.activeTaskRefCounts[taskId] ?? 0) > 0 {
                s.cancelledTaskIds.insert(taskId)
            }
            return s.taskHandlers.removeValue(forKey: taskId)?.reversed().map(\.handler) ?? []
        }
        for handler in handlers {
            handler()
        }
    }

    /// Diagnostic accessor for unit tests to verify zero `cancelledTaskIds` leaks.
    static var activeCancelledTaskCountForTesting: Int {
        state.withValue { $0.cancelledTaskIds.count }
    }
}

/// Bounded 4-lane Swift structured-concurrency runner bridging Swift `Task` cancellation to JVM
/// coroutine `CayEngine.cancelTask(taskId)` with strict OS-thread isolation:
/// - `run` (interactive): fixed 4 OS threads (`.userInitiated`) — never starved by batch or media.
/// - `runBatch` (batch): fixed 2 OS threads (`.utility`) + per-lane single-flight cancel/quiesce.
/// - `runMedia` (media): fixed 2 OS threads (`.utility`), throttled to 1 permit during active batch.
/// - `runReentrant` (reentrant): fixed 4 OS threads (`.userInitiated`) for nested `<webjs>` prompts.
nonisolated enum CayIO {
    enum BatchLane: String, Hashable, Sendable {
        case search
        case sourceCheck
    }

    private actor BatchLaneCoordinator {
        private struct Waiter {
            let id: UUID
            let continuation: CheckedContinuation<Void, Never>
        }

        private struct Entry {
            let token: UUID
            let taskId: String
            var finished = false
            var waiters: [Waiter] = []
        }

        private var entries: [BatchLane: Entry] = [:]

        func begin(lane: BatchLane, token: UUID, taskId: String, quiesceTimeoutNs: UInt64 = 300_000_000) async {
            if let prev = entries[lane], !prev.finished {
                CayIOCancellation.trigger(taskId: prev.taskId)
                CayCoreEngineRuntime.cancelTaskAsync(prev.taskId)
                await waitForExit(lane: lane, targetToken: prev.token, timeoutNs: quiesceTimeoutNs)
            }
            entries[lane] = Entry(token: token, taskId: taskId)
        }

        func finish(lane: BatchLane, token: UUID) {
            guard var entry = entries[lane], entry.token == token else { return }
            entry.finished = true
            let waiters = entry.waiters
            entry.waiters.removeAll()
            entries.removeValue(forKey: lane)
            for w in waiters { w.continuation.resume() }
        }

        private func waitForExit(lane: BatchLane, targetToken: UUID, timeoutNs: UInt64) async {
            guard let cur = entries[lane], cur.token == targetToken, !cur.finished else { return }
            await withTaskGroup(of: Void.self) { group in
                group.addTask {
                    await self.awaitTokenExit(lane: lane, targetToken: targetToken)
                }
                group.addTask {
                    try? await Task.sleep(nanoseconds: timeoutNs)
                }
                _ = await group.next()
                group.cancelAll()
            }
        }

        private func awaitTokenExit(lane: BatchLane, targetToken: UUID) async {
            guard let cur = entries[lane], cur.token == targetToken, !cur.finished else { return }
            let waiterId = UUID()
            await withTaskCancellationHandler {
                await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                    guard var entry = entries[lane], entry.token == targetToken, !entry.finished else {
                        cont.resume()
                        return
                    }
                    entry.waiters.append(Waiter(id: waiterId, continuation: cont))
                    entries[lane] = entry
                }
            } onCancel: {
                Task { await self.cancelWaiter(lane: lane, targetToken: targetToken, waiterId: waiterId) }
            }
        }

        private func cancelWaiter(lane: BatchLane, targetToken: UUID, waiterId: UUID) {
            guard var entry = entries[lane], entry.token == targetToken else { return }
            if let idx = entry.waiters.firstIndex(where: { $0.id == waiterId }) {
                let waiter = entry.waiters.remove(at: idx)
                entries[lane] = entry
                waiter.continuation.resume()
            }
        }
    }

    static let interactiveMaxThreads = 4
    static let batchMaxThreads = 2
    static let mediaMaxThreads = 2
    static let reentrantMaxThreads = 4

    /// Logical batch coroutine concurrency setting (1...16); NEVER resizes Swift OS thread pools.
    private static let concurrencyLimit = LockedState<Int>(8)
    private static let activeBatchCounter = LockedState<Int>(0)
    private static let batchCoordinator = BatchLaneCoordinator()

    private static let interactivePermitGate = AsyncPermitGate(maxConcurrent: interactiveMaxThreads)
    private static let batchPermitGate = AsyncPermitGate(maxConcurrent: batchMaxThreads)
    private static let mediaPermitGate = AsyncPermitGate(maxConcurrent: mediaMaxThreads)

    /// Fixed-budget interactive lane for reader / TOC / book info / login (max 4 OS threads).
    private static let interactiveOperationQueue: OperationQueue = {
        let q = OperationQueue()
        q.name = "com.cay.engine.interactive"
        q.qualityOfService = .userInitiated
        q.maxConcurrentOperationCount = interactiveMaxThreads
        return q
    }()

    /// Fixed-budget batch lane for multi-source search / changeSource / changeCover / sourceCheck (max 2 OS threads).
    private static let batchOperationQueue: OperationQueue = {
        let q = OperationQueue()
        q.name = "com.cay.engine.batch"
        q.qualityOfService = .utility
        q.maxConcurrentOperationCount = batchMaxThreads
        return q
    }()

    /// Fixed-budget media lane for cover / manga / inline image fetches (max 2 OS threads, 1 during active batch).
    private static let mediaOperationQueue: OperationQueue = {
        let q = OperationQueue()
        q.name = "com.cay.engine.media"
        q.qualityOfService = .utility
        q.maxConcurrentOperationCount = mediaMaxThreads
        return q
    }()

    /// Bounded reentrant lane dedicated to `<webjs>` `window.prompt` & nested regex callbacks (max 4 OS threads).
    private static let reentrantOperationQueue: OperationQueue = {
        let q = OperationQueue()
        q.name = "com.cay.engine.reentrant"
        q.qualityOfService = .userInitiated
        q.maxConcurrentOperationCount = reentrantMaxThreads
        return q
    }()

    /// Bounded fire-and-forget lane for shelf callbacks & WebJs session teardown.
    private static let dispatchOperationQueue: OperationQueue = {
        let q = OperationQueue()
        q.name = "com.cay.engine.dispatch"
        q.qualityOfService = .utility
        q.maxConcurrentOperationCount = 2
        return q
    }()

    /// Records the user's logical batch concurrency preference (clamped to 1...16) without
    /// resizing fixed-budget Swift OS thread pools.
    static func setThreadCount(_ count: Int) {
        let clamped = max(1, min(16, count))
        concurrencyLimit.value = clamped
    }

    static var threadCount: Int {
        concurrencyLimit.value
    }

    static var activeBatchCount: Int {
        activeBatchCounter.value
    }

    private static func incrementActiveBatchCount() {
        let nowActive = activeBatchCounter.withValue { count -> Int in
            count += 1
            return count
        }
        if nowActive == 1 {
            Task { await mediaPermitGate.updateMaxConcurrent(1) }
        }
    }

    private static func decrementActiveBatchCount() {
        let nowActive = activeBatchCounter.withValue { count -> Int in
            count = max(0, count - 1)
            return count
        }
        if nowActive == 0 {
            Task { await mediaPermitGate.updateMaxConcurrent(mediaMaxThreads) }
        }
    }

    /// Interactive lane execution (max 4 OS threads, `.userInitiated`). Never starved by batch or media.
    static func run<T: Sendable>(
        timeout: TimeInterval? = nil,
        _ operation: @escaping @Sendable () throws -> T
    ) async throws -> T {
        await CayCoreEngineRuntime.ensureBooted()
        try await interactivePermitGate.acquire()
        return try await runTracked(
            on: interactiveOperationQueue,
            onExit: { Task { await interactivePermitGate.release() } },
            timeout: timeout,
            operation
        )
    }

    /// Batch lane execution (max 2 OS threads, `.utility`) with per-lane single-flight:
    /// automatically cancels any prior active operation on the same `BatchLane` and awaits
    /// a bounded quiesce (~300ms) before starting.
    static func runBatch<T: Sendable>(
        lane: BatchLane,
        timeout: TimeInterval? = nil,
        _ operation: @escaping @Sendable () throws -> T
    ) async throws -> T {
        await CayCoreEngineRuntime.ensureBooted()
        let token = UUID()
        let taskId = UUID().uuidString
        await batchCoordinator.begin(lane: lane, token: token, taskId: taskId)
        do {
            try await batchPermitGate.acquire()
        } catch {
            await batchCoordinator.finish(lane: lane, token: token)
            throw error
        }
        incrementActiveBatchCount()
        return try await runTracked(
            on: batchOperationQueue,
            explicitTaskId: taskId,
            onExit: {
                decrementActiveBatchCount()
                Task {
                    await batchPermitGate.release()
                    await batchCoordinator.finish(lane: lane, token: token)
                }
            },
            timeout: timeout,
            operation
        )
    }

    /// Media lane execution (max 2 OS threads, throttled to 1 permit while any batch lane is active).
    static func runMedia<T: Sendable>(
        timeout: TimeInterval? = nil,
        _ operation: @escaping @Sendable () throws -> T
    ) async throws -> T {
        await CayCoreEngineRuntime.ensureBooted()
        try await mediaPermitGate.acquire()
        return try await runTracked(
            on: mediaOperationQueue,
            onExit: { Task { await mediaPermitGate.release() } },
            timeout: timeout,
            operation
        )
    }

    /// Inner-lane reentrant execution bypassing outer gates on a separate bounded queue.
    /// Pass `parentTaskId` from `<webjs>` hosts so nested `WebViewGate` calls inherit the root task
    /// identity (activating `reentrantGate` & depth limits) and propagate outer cancellation end-to-end.
    static func runReentrant<T: Sendable>(
        parentTaskId: String? = nil,
        timeout: TimeInterval? = nil,
        _ operation: @escaping @Sendable () throws -> T
    ) async throws -> T {
        await CayCoreEngineRuntime.ensureBooted()
        return try await runTracked(
            on: reentrantOperationQueue,
            onExit: nil,
            inheritedTaskId: parentTaskId,
            timeout: timeout,
            operation
        )
    }

    private static func runTracked<T: Sendable>(
        on queue: OperationQueue,
        explicitTaskId: String? = nil,
        onExit: (@Sendable () -> Void)?,
        inheritedTaskId: String? = nil,
        timeout: TimeInterval?,
        _ operation: @escaping @Sendable () throws -> T
    ) async throws -> T {
        let isInherited = (inheritedTaskId?.isEmpty == false)
        let taskId = isInherited ? inheritedTaskId! : (explicitTaskId ?? UUID().uuidString)
        let exitFired = LockedState(false)
        let fireExitOnce: @Sendable () -> Void = {
            guard let onExit else { return }
            let shouldFire = exitFired.withValue { fired -> Bool in
                guard !fired else { return false }
                fired = true
                return true
            }
            if shouldFire { onExit() }
        }
        if isInherited && CayIOCancellation.isTaskCancelled(taskId) {
            fireExitOnce()
            throw CancellationError()
        }
        CayIOCancellation.registerActiveTask(taskId)
        let state = UncheckedLockedState<(
            continuation: CheckedContinuation<T, Error>?,
            timeoutTask: Task<Void, Never>?,
            workerStarted: Bool,
            finished: Bool
        )>((nil, nil, false, false))

        let cancelWithError: @Sendable (Error) -> Void = { error in
            let (cont, tTask, workerStarted) = state.withValue { s -> (CheckedContinuation<T, Error>?, Task<Void, Never>?, Bool) in
                guard !s.finished else { return (nil, nil, s.workerStarted) }
                s.finished = true
                let c = s.continuation
                let t = s.timeoutTask
                s.continuation = nil
                s.timeoutTask = nil
                return (c, t, s.workerStarted)
            }
            tTask?.cancel()
            if !isInherited {
                CayIOCancellation.trigger(taskId: taskId)
                CayCoreEngineRuntime.cancelTaskAsync(taskId)
            }
            if !workerStarted {
                CayIOCancellation.finishActiveTask(taskId)
            }
            cont?.resume(throwing: error)
        }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let shouldSubmit = state.withValue { s -> Bool in
                    if s.finished { return false }
                    s.continuation = continuation
                    return true
                }
                guard shouldSubmit else {
                    CayIOCancellation.finishActiveTask(taskId)
                    fireExitOnce()
                    continuation.resume(throwing: CancellationError())
                    return
                }
                if let timeout, timeout > 0 {
                    let tTask = Task.detached {
                        var remaining = timeout
                        let step: TimeInterval = 0.5
                        while remaining > 0 {
                            let chunk = min(step, remaining)
                            do {
                                try await Task.sleep(nanoseconds: UInt64(chunk * 1_000_000_000))
                            } catch {
                                return
                            }
                            if !SourceVerificationCoordinator.shared.isInteractiveVerificationActive {
                                remaining -= chunk
                            }
                        }
                        cancelWithError(URLError(.timedOut))
                    }
                    let alreadyFinished = state.withValue { s -> Bool in
                        if s.finished { return true }
                        s.timeoutTask = tTask
                        return false
                    }
                    if alreadyFinished { tTask.cancel() }
                }
                queue.addOperation {
                    defer { fireExitOnce() }
                    let alreadyCancelled = state.withValue { s -> Bool in
                        if s.finished { return true }
                        s.workerStarted = true
                        return false
                    }
                    guard !alreadyCancelled else {
                        CayIOCancellation.finishActiveTask(taskId)
                        return
                    }

                    CayIOCancellation.beginRunOnCurrentThread(taskId: taskId)
                    let result = Result { try operation() }
                    CayIOCancellation.endRunOnCurrentThread(taskId: taskId)

                    let (cont, tTask) = state.withValue { s -> (CheckedContinuation<T, Error>?, Task<Void, Never>?) in
                        guard !s.finished else { return (nil, nil) }
                        s.finished = true
                        let c = s.continuation
                        let t = s.timeoutTask
                        s.continuation = nil
                        s.timeoutTask = nil
                        return (c, t)
                    }
                    tTask?.cancel()
                    cont?.resume(with: result)
                }
            }
        } onCancel: {
            cancelWithError(CancellationError())
        }
    }

    /// Bounded background fire-and-forget dispatch. Never blocks the calling thread (including `@MainActor`).
    static func dispatch(_ operation: @escaping @Sendable () -> Void) {
        dispatchOperationQueue.addOperation {
            CayCoreEngineRuntime.initializeIfOffMainThread()
            autoreleasepool {
                operation()
            }
        }
    }

    @discardableResult
    static func wait(
        timeout: TimeInterval,
        onCancel: (@Sendable () -> Void)? = nil,
        start: (_ signal: @escaping @Sendable () -> Void) -> Void
    ) -> DispatchTimeoutResult {
        if CayIOCancellation.isCurrentThreadCancelled {
            onCancel?()
            return .timedOut
        }
        let semaphore = DispatchSemaphore(value: 0)
        let signalled = LockedState(false)
        let signalOnce: @Sendable () -> Void = {
            if signalled.withValue({ f in guard !f else { return false }; f = true; return true }) {
                semaphore.signal()
            }
        }
        let cancelOnceFlag = LockedState(false)
        let fireCancelOnce: @Sendable () -> Void = {
            if cancelOnceFlag.withValue({ f in guard !f else { return false }; f = true; return true }) {
                onCancel?()
                signalOnce()
            }
        }
        let reg = CayIOCancellation.registerCurrentThread(fireCancelOnce)
        guard reg != nil else { return .timedOut }
        defer { CayIOCancellation.unregister(reg) }
        if CayIOCancellation.isCurrentThreadCancelled {
            fireCancelOnce()
            return .timedOut
        }
        start(signalOnce)
        return semaphore.wait(timeout: .now() + timeout)
    }
}

/// Minimal bootstrap & control-plane coordinator for the embedded Cay engine.
///
/// 说明：原实现引导的是 OpenJDK Mobile + cay-core JVM 引擎。
/// 现实现为纯 Swift 的 Cay 引擎（CayEngineHost），规则能力与命名规范全部使用 cay 短名。
/// 对外方法签名保持不变，宿主层与 UI 层无需改动。
nonisolated enum CayCoreEngineRuntime {
    private final class BundleToken: NSObject {}

    static var dataDirectoryURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("CayEngineState", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static let _defaultPlatformHost = CayPlatformIOHost(
        source: BookSource(id: "", name: ""),
        forceRefresh: false
    )

    private static let bootstrapLock = NSLock()
    private static let isBootedFlag = LockedState(false)
    private static let inflightBootstrap = LockedState<Task<Void, Never>?>(nil)
    private static let controlQueue = DispatchQueue(label: "com.cay.engine.control", qos: .userInitiated)

    private static func performBootstrapIfNeeded() {
        bootstrapLock.lock()
        defer { bootstrapLock.unlock() }
        if isBootedFlag.value { return }

        // Cay 引擎为纯 Swift 实现，冷启动即就绪；仅同步一次运行时配置。
        let dirPath = dataDirectoryURL.path
        let defaultHost = _defaultPlatformHost
        do {
            try CayEngine.initialize(withDataDir: dirPath)
            CayEngine.registerDefaultHost(defaultHost)
            isBootedFlag.value = true
            if let cfg = CayPlatformIOHost.buildRuntimeConfigJson() {
                CayEngine.updateRuntimeConfig(cfg)
            }
            PlatformNetworkMonitor.shared.startIfNeeded()
        } catch {
            Logger.error("[CayEngine] 引擎启动失败（将在下次调用重试）: \(error.localizedDescription)")
        }
    }

    /// Non-blocking async JVM bootstrap safe to await from `@MainActor` or any background Task.
    static func ensureBooted() async {
        if isBootedFlag.value { return }
        let task: Task<Void, Never> = inflightBootstrap.withValue { existing in
            if let existing { return existing }
            let created = Task.detached(priority: .userInitiated) {
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    controlQueue.async {
                        performBootstrapIfNeeded()
                        continuation.resume()
                    }
                }
                inflightBootstrap.value = nil
            }
            existing = created
            return created
        }
        await task.value
    }

    /// Synchronous bootstrap for background worker threads ONLY.
    /// If accidentally called on Main Thread, kicks off async bootstrap without blocking UI.
    static func initialize() {
        initializeIfOffMainThread()
    }

    fileprivate static func initializeIfOffMainThread() {
        if isBootedFlag.value { return }
        if Thread.isMainThread {
            #if DEBUG
            Logger.warning("[CayEngine] initialize() called on MainThread; scheduling async bootstrap instead of blocking")
            #endif
            controlQueue.async {
                performBootstrapIfNeeded()
            }
            return
        }
        performBootstrapIfNeeded()
    }

    static func cancelTaskAsync(_ taskId: String) {
        guard isBootedFlag.value, !taskId.isEmpty else { return }
        controlQueue.async {
            CayEngine.cancelTask(taskId)
        }
    }

    static func pushRuntimeConfigIfBooted() {
        guard isBootedFlag.value, let cfg = CayPlatformIOHost.buildRuntimeConfigJson() else { return }
        controlQueue.async {
            CayEngine.updateRuntimeConfig(cfg)
        }
    }

    static func pushControlIfBooted(_ control: [String: Any]) {
        guard isBootedFlag.value,
              let data = try? JSONSerialization.data(withJSONObject: control),
              let json = String(data: data, encoding: .utf8) else { return }
        controlQueue.async {
            CayEngine.updateRuntimeConfig(json)
        }
    }

    /// Dispatches a fast non-blocking control action (e.g. pause/resume/close search or check session)
    /// onto `controlQueue` so it neither blocks `@MainActor` nor consumes a `CayIO` worker slot.
    static func invokeControlActionIfBooted(_ action: String, payload: [String: Any]) {
        guard isBootedFlag.value,
              let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8) else { return }
        let host = _defaultPlatformHost
        controlQueue.async {
            _ = try? CayEngine.invoke(action, payloadJson: json, host: host, taskId: nil)
        }
    }

    /// Dispatches JVM memory trimming onto `controlQueue` so `@MainActor` never attaches to Zero VM.
    static func trimMemory() {
        guard isBootedFlag.value else { return }
        controlQueue.async {
            CayEngine.trimMemory()
        }
    }
}
