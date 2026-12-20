import Foundation
import Observation

@MainActor
@Observable
final class SourceCheckViewModel {
    private static let configStorageKey = CayStoragePaths.sourceCheckConfigKey

    enum ItemStatus: Sendable {
        case pending
        case running(String)
        case passed(CaySourceCheckResult)
        case failed(CaySourceCheckResult)
        case error(String)

        var isFinished: Bool {
            switch self {
            case .passed, .failed, .error: return true
            case .pending, .running: return false
            }
        }

        var isValid: Bool {
            if case .passed = self { return true }
            return false
        }

        var isInvalid: Bool {
            switch self {
            case .failed, .error: return true
            default: return false
            }
        }

        var invalidGroups: [String] {
            if case .failed(let res) = self { return res.invalidGroups }
            return []
        }

        var respondTime: Int64? {
            switch self {
            case .passed(let res), .failed(let res): return res.respondTime
            default: return nil
            }
        }

        var statusText: String {
            switch self {
            case .pending: return "等待校验"
            case .running(let msg): return msg
            case .passed(let res): return res.finalMessage
            case .failed(let res): return res.finalMessage
            case .error(let msg): return msg
            }
        }
    }

    struct CheckItem: Identifiable {
        let id: String
        var source: BookSource
        var status: ItemStatus
    }

    enum ResultFilter: Hashable {
        case all
        case passed
        case invalid
        case invalidGroup(String)
    }

    var config: CaySourceCheckConfig {
        didSet { persistConfig() }
    }

    var items: [CheckItem]
    var filter: ResultFilter = .all {
        didSet {
            guard filter != oldValue else { return }
            refreshFilterProjection()
        }
    }
    var isRunning = false
    var isPaused = false

    /// 增量 O(1) 维护的统计指标与缓存筛选投影，消除 SwiftUI 重绘时的 O(N) 重复扫描
    private(set) var totalCount: Int = 0
    private(set) var completedCount: Int = 0
    private(set) var runningCount: Int = 0
    private(set) var passedCount: Int = 0
    private(set) var invalidCount: Int = 0
    private(set) var invalidGroupCounts: [(name: String, count: Int)] = []
    private(set) var filteredItems: [CheckItem] = []
    private(set) var targetInvalidUrlsForCurrentFilter: Set<String> = []

    @ObservationIgnored private var runTask: Task<Void, Never>?
    @ObservationIgnored private var activeSessionId: String?
    @ObservationIgnored private var activeControl: CaySourceChecker.CheckControl?
    @ObservationIgnored private var runGeneration: UInt64 = 0
    @ObservationIgnored private var pendingQuietFlush: [String: CaySourceCheckResult] = [:]
    @ObservationIgnored private var uncommittedSessionResults: [String: CaySourceCheckResult] = [:]
    @ObservationIgnored private var lastQuietFlushDate = Date.distantPast
    @ObservationIgnored private var indexByUrl: [String: Int] = [:]
    @ObservationIgnored private var invalidGroupCountMap: [String: Int] = [:]
    @ObservationIgnored private var invalidUrlSet: Set<String> = []
    @ObservationIgnored private var invalidUrlsByGroup: [String: Set<String>] = [:]
    @ObservationIgnored private var batchCoalescer: MainActorCoalescer<CoalescedCheckFrame>?

    private struct CoalescedCheckFrame: Sendable {
        let generation: UInt64
        let autoDisable: Bool
        var isFinal: Bool
        var progressByUrl: [String: String]
        var resultsByUrl: [String: CaySourceCheckResult]
    }

    init(sources: [BookSource]) {
        var loadedConfig = Self.loadConfig()
        loadedConfig.concurrentCount = min(max(loadedConfig.concurrentCount, 1), 16)
        self.config = loadedConfig
        self.items = sources.map { CheckItem(id: $0.id, source: $0, status: .pending) }
        self.totalCount = items.count
        rebuildIndex()
        rebuildIncrementalMetricsAndFilter()
        self.batchCoalescer = MainActorCoalescer<CoalescedCheckFrame>(
            minInterval: .milliseconds(120),
            merge: { prev, next in
                guard prev.generation == next.generation else { return next }
                var mergedProgress = prev.progressByUrl
                for (url, msg) in next.progressByUrl {
                    mergedProgress[url] = msg
                }
                var mergedResults = prev.resultsByUrl
                for (url, res) in next.resultsByUrl {
                    mergedResults[url] = res
                    mergedProgress.removeValue(forKey: url)
                }
                return CoalescedCheckFrame(
                    generation: next.generation,
                    autoDisable: next.autoDisable,
                    isFinal: prev.isFinal || next.isFinal,
                    progressByUrl: mergedProgress,
                    resultsByUrl: mergedResults
                )
            },
            apply: { [weak self] frame in
                self?.applyCoalescedFrame(frame)
            }
        )
    }

    var maxAllowedConcurrency: Int {
        16
    }

    // MARK: - 1:1 委托上游 CheckSourceService.kt Flow.onEachParallel 批量校验

    func startCheck(targetUrls: Set<String>? = nil) {
        stopCheck()

        var targets: [BookSource] = []
        for idx in items.indices {
            if let targetUrls, !targetUrls.contains(items[idx].id) { continue }
            if let fresh = SourceService.shared.getSource(byUrl: items[idx].id) {
                items[idx].source = fresh
            }
            transitionStatus(at: idx, to: .pending)
            targets.append(items[idx].source)
        }
        rebuildInvalidGroupCounts()
        refreshFilterProjection()
        guard !targets.isEmpty else { return }

        runGeneration &+= 1
        let myGeneration = runGeneration
        let sessionId = "check-\(UUID().uuidString)"
        activeSessionId = sessionId
        isRunning = true
        isPaused = false
        lastQuietFlushDate = Date()
        batchCoalescer?.reset()
        let runConfig = config
        let immutableTargets = targets
        let threadCount = min(max(runConfig.concurrentCount, 1), maxAllowedConcurrency)
        let coalescer = batchCoalescer
        let control = CaySourceChecker.CheckControl()
        activeControl = control

        let onEvent: @Sendable (CaySourceCheckBatchEvent) -> Void = { event in
            var progress: [String: String] = event.progress ?? [:]
            if progress.isEmpty, let url = event.sourceUrl, let msg = event.message, !msg.isEmpty, event.asCheckResult == nil {
                progress[url] = msg
            }
            var results: [String: CaySourceCheckResult] = [:]
            for (url, res) in event.allResults {
                results[url] = res
                progress.removeValue(forKey: url)
            }
            let isFinal = event.isFinal ?? false
            guard !progress.isEmpty || !results.isEmpty || isFinal else { return }
            let frame = CoalescedCheckFrame(
                generation: myGeneration,
                autoDisable: runConfig.autoDisableInvalid,
                isFinal: isFinal,
                progressByUrl: progress,
                resultsByUrl: results
            )
            coalescer?.submit(frame, immediate: isFinal)
        }

        runTask = Task(priority: .userInitiated) { [weak self] in
            do {
                let summary = await CaySourceChecker.checkBatch(
                    sessionId: sessionId,
                    sources: immutableTargets,
                    config: runConfig,
                    threadCount: threadCount,
                    control: control,
                    onEvent: { event in
                        onEvent(CaySourceCheckBatchEvent(cayEvent: event))
                    }
                )
                _ = summary
            } catch is CancellationError {
                // Handled by stopCheck()
            } catch {
                await MainActor.run { [weak self] in
                    guard let self, self.runGeneration == myGeneration else { return }
                    Logger.warning("[批量校验] 会话异常: \(error.localizedDescription)", module: .sourceParser)
                    JSToastBridge.post("书源校验失败：\(error.localizedDescription)", isLong: true)
                }
            }
            await MainActor.run { [weak self] in
                guard let self, self.runGeneration == myGeneration else { return }
                self.batchCoalescer?.flushNowOnMainActor()
                self.commitSessionResultsToSourceService()
                self.isRunning = false
                self.isPaused = false
                self.activeSessionId = nil
                self.activeControl = nil
                self.runTask = nil
                if self.invalidCount > 0 {
                    JSToastBridge.post("书源校验完成：\(self.passedCount) 个通过，\(self.invalidCount) 个失效", isLong: true)
                }
            }
        }
    }

    func togglePause() {
        guard isRunning else { return }
        isPaused.toggle()
        activeControl?.setPaused(isPaused)
        if isPaused {
            batchCoalescer?.flushNowOnMainActor()
            commitSessionResultsToSourceService()
        }
    }

    func stopCheck() {
        runGeneration &+= 1
        batchCoalescer?.reset()
        activeControl?.stop()
        activeControl = nil
        activeSessionId = nil
        runTask?.cancel()
        runTask = nil
        isRunning = false
        isPaused = false
        commitSessionResultsToSourceService()
    }

    func retestSingle(_ source: BookSource) {
        startCheck(targetUrls: [source.id])
    }

    func retestInvalid() {
        let urls = targetInvalidUrlsForCurrentFilter
        guard !urls.isEmpty else { return }
        startCheck(targetUrls: urls)
    }

    @discardableResult
    func disableFilteredInvalidSources() -> Int {
        commitSessionResultsToSourceService()
        let urls = targetInvalidUrlsForCurrentFilter
        guard !urls.isEmpty else { return 0 }
        let count = SourceService.shared.batchToggleSources(urls: urls, enable: false)
        for url in urls {
            if let idx = indexByUrl[url] {
                items[idx].source.enabled = false
            }
        }
        refreshFilterProjection()
        return count
    }

    func deleteFilteredInvalidSources() async -> Int {
        commitSessionResultsToSourceService()
        let urls = targetInvalidUrlsForCurrentFilter
        guard !urls.isEmpty else { return 0 }
        let count = await SourceService.shared.batchDeleteSources(urls: urls)
        items.removeAll { urls.contains($0.id) }
        totalCount = items.count
        rebuildIndex()
        rebuildIncrementalMetricsAndFilter()
        if case .invalidGroup(let g) = filter,
           !invalidGroupCounts.contains(where: { $0.name == g }) {
            filter = .all
        }
        return count
    }

    // MARK: - 增量合帧事件应用与静默/事务写回

    /// 供单元测试直接验证增量统计、筛选投影与运行中零 `.sourcesDidChange` 广播契约。
    func applyBatchEventForTesting(_ event: CaySourceCheckBatchEvent, autoDisable: Bool = false) {
        var progress = event.progress ?? [:]
        if progress.isEmpty, let url = event.sourceUrl, let msg = event.message, !msg.isEmpty, event.asCheckResult == nil {
            progress[url] = msg
        }
        var results: [String: CaySourceCheckResult] = [:]
        for (url, res) in event.allResults {
            results[url] = res
            progress.removeValue(forKey: url)
        }
        let frame = CoalescedCheckFrame(
            generation: runGeneration,
            autoDisable: autoDisable,
            isFinal: event.isFinal ?? false,
            progressByUrl: progress,
            resultsByUrl: results
        )
        applyCoalescedFrame(frame)
    }

    private func applyCoalescedFrame(_ frame: CoalescedCheckFrame) {
        guard frame.generation == runGeneration else { return }
        var groupMapDirty = false
        var anyItemChanged = false

        for (url, msg) in frame.progressByUrl {
            guard frame.resultsByUrl[url] == nil,
                  let idx = indexByUrl[url],
                  !items[idx].status.isFinished else { continue }
            if transitionStatus(at: idx, to: .running(msg)) {
                groupMapDirty = true
            }
            anyItemChanged = true
        }

        for (url, result) in frame.resultsByUrl {
            if let idx = indexByUrl[url] {
                items[idx].source.group = result.bookSourceGroup
                items[idx].source.comment = result.bookSourceComment
                items[idx].source.respondTime = result.respondTime
                if frame.autoDisable && !result.valid {
                    items[idx].source.enabled = false
                }
                let nextStatus: ItemStatus = result.valid ? .passed(result) : .failed(result)
                if transitionStatus(at: idx, to: nextStatus) {
                    groupMapDirty = true
                }
                anyItemChanged = true
            }
            pendingQuietFlush[url] = result
            uncommittedSessionResults[url] = result
        }

        if groupMapDirty {
            rebuildInvalidGroupCounts()
        }
        if anyItemChanged {
            refreshFilterProjection()
        }
        flushQuietlyIfNeeded(autoDisable: frame.autoDisable)
    }

    /// 增量更新单个条目的状态与计数；若失效分组映射有变化则返回 `true`。
    @discardableResult
    private func transitionStatus(at idx: Int, to newStatus: ItemStatus) -> Bool {
        let id = items[idx].id
        let oldStatus = items[idx].status
        var groupsChanged = false

        switch oldStatus {
        case .pending:
            break
        case .running:
            runningCount = max(0, runningCount - 1)
        case .passed:
            completedCount = max(0, completedCount - 1)
            passedCount = max(0, passedCount - 1)
        case .failed(let oldRes):
            completedCount = max(0, completedCount - 1)
            invalidCount = max(0, invalidCount - 1)
            invalidUrlSet.remove(id)
            for g in oldRes.invalidGroups {
                let next = (invalidGroupCountMap[g] ?? 1) - 1
                if next <= 0 {
                    invalidGroupCountMap.removeValue(forKey: g)
                } else {
                    invalidGroupCountMap[g] = next
                }
                invalidUrlsByGroup[g]?.remove(id)
                if invalidUrlsByGroup[g]?.isEmpty == true {
                    invalidUrlsByGroup.removeValue(forKey: g)
                }
                groupsChanged = true
            }
        case .error:
            completedCount = max(0, completedCount - 1)
            invalidCount = max(0, invalidCount - 1)
            invalidUrlSet.remove(id)
        }

        items[idx].status = newStatus

        switch newStatus {
        case .pending:
            break
        case .running:
            runningCount += 1
        case .passed:
            completedCount += 1
            passedCount += 1
        case .failed(let newRes):
            completedCount += 1
            invalidCount += 1
            invalidUrlSet.insert(id)
            for g in newRes.invalidGroups {
                invalidGroupCountMap[g, default: 0] += 1
                invalidUrlsByGroup[g, default: []].insert(id)
                groupsChanged = true
            }
        case .error:
            completedCount += 1
            invalidCount += 1
            invalidUrlSet.insert(id)
        }

        return groupsChanged
    }

    private func rebuildInvalidGroupCounts() {
        invalidGroupCounts = invalidGroupCountMap.sorted { lhs, rhs in
            if lhs.value != rhs.value { return lhs.value > rhs.value }
            return lhs.key < rhs.key
        }.map { (name: $0.key, count: $0.value) }
    }

    private func refreshFilterProjection() {
        switch filter {
        case .all:
            filteredItems = items
            targetInvalidUrlsForCurrentFilter = invalidUrlSet
        case .passed:
            filteredItems = items.filter { $0.status.isValid }
            targetInvalidUrlsForCurrentFilter = invalidUrlSet
        case .invalid:
            filteredItems = items.filter { $0.status.isInvalid }
            targetInvalidUrlsForCurrentFilter = invalidUrlSet
        case .invalidGroup(let group):
            let groupUrls = invalidUrlsByGroup[group] ?? []
            filteredItems = items.filter { groupUrls.contains($0.id) }
            targetInvalidUrlsForCurrentFilter = groupUrls
        }
    }

    private func rebuildIncrementalMetricsAndFilter() {
        completedCount = 0
        runningCount = 0
        passedCount = 0
        invalidCount = 0
        invalidGroupCountMap.removeAll(keepingCapacity: true)
        invalidUrlSet.removeAll(keepingCapacity: true)
        invalidUrlsByGroup.removeAll(keepingCapacity: true)
        for item in items {
            switch item.status {
            case .pending:
                break
            case .running:
                runningCount += 1
            case .passed:
                completedCount += 1
                passedCount += 1
            case .failed(let res):
                completedCount += 1
                invalidCount += 1
                invalidUrlSet.insert(item.id)
                for g in res.invalidGroups {
                    invalidGroupCountMap[g, default: 0] += 1
                    invalidUrlsByGroup[g, default: []].insert(item.id)
                }
            case .error:
                completedCount += 1
                invalidCount += 1
                invalidUrlSet.insert(item.id)
            }
        }
        rebuildInvalidGroupCounts()
        refreshFilterProjection()
    }

    /// 校验运行期：每 30 条或 3 秒静默刷入 SQLite，不修改 `SourceService.bookSources` 也不广播 `.sourcesDidChange`。
    private func flushQuietlyIfNeeded(autoDisable: Bool) {
        guard !pendingQuietFlush.isEmpty else { return }
        let shouldFlush = pendingQuietFlush.count >= 30
            || Date().timeIntervalSince(lastQuietFlushDate) >= 3.0
        guard shouldFlush else { return }

        let batch = pendingQuietFlush
        pendingQuietFlush.removeAll(keepingCapacity: true)
        lastQuietFlushDate = Date()
        SourceService.shared.persistCheckResultsQuietly(batch, disableInvalid: autoDisable)
    }

    /// 暂停/停止/完成/退出时：一次性将本轮累积结果提交到 `SourceService` 并广播单次 `.sourcesDidChange`。
    func commitSessionResultsToSourceService() {
        pendingQuietFlush.removeAll(keepingCapacity: true)
        guard !uncommittedSessionResults.isEmpty else { return }
        let batch = uncommittedSessionResults
        uncommittedSessionResults.removeAll(keepingCapacity: true)
        SourceService.shared.applyCheckResults(batch, disableInvalid: config.autoDisableInvalid)
    }

    private func rebuildIndex() {
        indexByUrl = Dictionary(uniqueKeysWithValues: items.enumerated().map { ($0.element.id, $0.offset) })
    }

    private static func loadConfig() -> CaySourceCheckConfig {
        guard let data = UserDefaults.standard.data(forKey: configStorageKey),
              let decoded = try? JSONDecoder().decode(CaySourceCheckConfig.self, from: data) else {
            return CaySourceCheckConfig()
        }
        return decoded
    }

    private func persistConfig() {
        if let data = try? JSONEncoder().encode(config) {
            UserDefaults.standard.set(data, forKey: Self.configStorageKey)
        }
    }
}
