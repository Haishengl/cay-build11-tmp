import UIKit

nonisolated enum ReaderPerformanceTrace {
    static let enabled: Bool = {
        #if DEBUG
        return ProcessInfo.processInfo.environment["CAY_READER_PERF"] != "0"
        #else
        return false
        #endif
    }()

    private static let outputQueue = DispatchQueue(label: "reader.performance.log", qos: .utility)
    @MainActor static var activePage: PageSample?

    #if DEBUG
    struct PageBuildRecord {
        let page: String
        let reason: String
        let role: String
        let width: CGFloat
    }
    // Synchronous observation lets regression tests detect work inside UIKit callbacks.
    @MainActor static var pageBuildObserver: ((PageBuildRecord) -> Void)?
    #endif

    static func now() -> TimeInterval {
        enabled ? CACurrentMediaTime() : 0
    }

    static func ms(_ seconds: TimeInterval) -> String {
        String(format: "%.2f", seconds * 1000)
    }

    static func log(_ message: @autoclosure () -> String) {
        guard enabled else { return }
        let line = "[ReaderPerf] t=\(ms(now())) \(message())"
        // Console I/O must not run inside the measured layout/animation callback.
        outputQueue.async { Logger.debug(line, module: .reader) }
    }

    static func pageLabel(_ page: PageData?) -> String {
        guard let page else { return "none" }
        return "ch\(page.chapterIndex)p\(page.pageIndex):comments\(page.comments.count)"
    }

    enum SVGCacheEvent: String {
        case memory, disk, miss, canvasReuse, canvasBuild, tagParse
    }

    static func recordSVGCache(_ event: SVGCacheEvent) {
        guard enabled, Thread.isMainThread else { return }
        MainActor.assumeIsolated {
            activePage?.svgCacheCounts[event, default: 0] += 1
        }
    }

    @MainActor static func beginOperation(_ event: String, page: PageData? = nil, detail: @autoclosure () -> String = "") -> OperationSample? {
        guard enabled else { return nil }
        return OperationSample(event: event, page: page, detail: detail())
    }

    @MainActor final class OperationSample {
        private let start = ReaderPerformanceTrace.now()
        private var lastStage = ReaderPerformanceTrace.now()
        private let event: String
        private let label: String
        private let detail: String
        private var stages: [(String, TimeInterval)] = []

        init(event: String, page: PageData?, detail: String) {
            self.event = event
            label = ReaderPerformanceTrace.pageLabel(page)
            self.detail = detail
        }

        func mark(_ stage: String) {
            let time = ReaderPerformanceTrace.now()
            stages.append((stage, time - lastStage))
            lastStage = time
        }

        func finish() {
            let end = ReaderPerformanceTrace.now()
            let timings = stages.map { "\($0.0)Ms=\(ReaderPerformanceTrace.ms($0.1))" }.joined(separator: " ")
            ReaderPerformanceTrace.log("event=\(event) page=\(label) from=\(ReaderPerformanceTrace.ms(start)) to=\(ReaderPerformanceTrace.ms(end)) totalMs=\(ReaderPerformanceTrace.ms(end - start)) \(timings) \(detail)")
        }
    }

    @MainActor static func beginPage(_ page: PageData, reason: String, role: String = "front") -> PageSample? {
        guard enabled else { return nil }
        let sample = PageSample(page: page, reason: reason, role: role, previous: activePage)
        activePage = sample
        return sample
    }

    @MainActor final class PageSample {
        private let start = ReaderPerformanceTrace.now()
        private var lastStage = ReaderPerformanceTrace.now()
        private let label: String
        private let reason: String
        private let role: String
        private let previous: PageSample?
        private var stages: [(String, TimeInterval)] = []
        var svgCacheCounts: [SVGCacheEvent: Int] = [:]

        init(page: PageData, reason: String, role: String, previous: PageSample?) {
            label = ReaderPerformanceTrace.pageLabel(page)
            self.reason = reason
            self.role = role
            self.previous = previous
        }

        func mark(_ stage: String) {
            let time = ReaderPerformanceTrace.now()
            stages.append((stage, time - lastStage))
            lastStage = time
        }

        func finish(width: CGFloat) {
            mark("widgets")
            let end = ReaderPerformanceTrace.now()
            let elapsed = end - start
            ReaderPerformanceTrace.activePage = previous
            #if DEBUG
            ReaderPerformanceTrace.pageBuildObserver?(PageBuildRecord(page: label, reason: reason, role: role, width: width))
            #endif
            let timings = stages.map { "\($0.0)Ms=\(ReaderPerformanceTrace.ms($0.1))" }.joined(separator: " ")
            let cache = [SVGCacheEvent.memory, .disk, .miss, .canvasReuse, .canvasBuild, .tagParse]
                .map { "\($0.rawValue)=\(svgCacheCounts[$0, default: 0])" }.joined(separator: " ")
            ReaderPerformanceTrace.log("event=page.build page=\(label) reason=\(reason) role=\(role) from=\(ReaderPerformanceTrace.ms(start)) to=\(ReaderPerformanceTrace.ms(end)) width=\(Int(width)) totalMs=\(ReaderPerformanceTrace.ms(elapsed)) \(timings) svg={\(cache)}")
        }
    }
}

// Callback gaps indicate main-thread stalls, not GPU-presented frame counts.
nonisolated struct ReaderFrameTimingStats {
    private(set) var callbacks = 0
    private(set) var lateCallbacks = 0
    private(set) var maxGap: TimeInterval = 0
    private(set) var firstCallbackDelay: TimeInterval = 0
    private(set) var minInterval: TimeInterval = .infinity
    private(set) var maxInterval: TimeInterval = 0
    private var previousTime: TimeInterval?
    private var previousInterval: TimeInterval = 0

    var lastCallbackTime: TimeInterval? { previousTime }

    mutating func record(time: TimeInterval, interval: TimeInterval, startedAt: TimeInterval) {
        guard interval > 0, interval.isFinite, time.isFinite else { return }
        callbacks += 1
        minInterval = min(minInterval, interval)
        maxInterval = max(maxInterval, interval)
        if let previousTime {
            let gap = max(0, time - previousTime)
            maxGap = max(maxGap, gap)
            // Allow a normal ProMotion refresh-rate change without declaring a stall.
            if gap > max(previousInterval, interval) * 1.5 { lateCallbacks += 1 }
        } else {
            firstCallbackDelay = max(0, time - startedAt)
        }
        previousTime = time
        previousInterval = interval
    }
}

// Active time includes UIKit/CA work and blocking inside callbacks; it is not CPU time.
nonisolated struct ReaderRunLoopTimingStats {
    struct Sample {
        let active: TimeInterval
        let waiting: TimeInterval
    }

    private var lastTime: TimeInterval
    private var isWaiting = false
    private var active: TimeInterval = 0
    private var waiting: TimeInterval = 0

    init(startedAt: TimeInterval) {
        lastTime = startedAt
    }

    mutating func recordWaiting(at time: TimeInterval) {
        guard accumulate(until: time) else { return }
        isWaiting = true
    }

    mutating func recordActive(at time: TimeInterval) {
        guard accumulate(until: time) else { return }
        isWaiting = false
    }

    mutating func takeSample(at time: TimeInterval) -> Sample {
        guard accumulate(until: time) else { return Sample(active: 0, waiting: 0) }
        let sample = Sample(active: active, waiting: waiting)
        active = 0
        waiting = 0
        return sample
    }

    private mutating func accumulate(until time: TimeInterval) -> Bool {
        guard time.isFinite, time >= lastTime else { return false }
        if isWaiting {
            waiting += time - lastTime
        } else {
            active += time - lastTime
        }
        lastTime = time
        return true
    }
}

@MainActor
final class ReaderTurnPerformanceTrace {
    private static var nextID = 0
    private let id: Int
    private let startedAt: TimeInterval
    private var link: CADisplayLink?
    private var stats = ReaderFrameTimingStats()
    private var runLoopObservers: [CFRunLoopObserver] = []
    private var runLoopTiming: ReaderRunLoopTimingStats
    private var previousDisplayTimestamp: TimeInterval?
    private var firstFrame: FrameSample?
    private var longestGapFrame: FrameSample?

    static func start(mode: String, from: PageData?, to: PageData?, screen: UIScreen?) -> ReaderTurnPerformanceTrace? {
        guard ReaderPerformanceTrace.enabled else { return nil }
        return ReaderTurnPerformanceTrace(mode: mode, from: from, to: to, screen: screen)
    }

    private init(mode: String, from: PageData?, to: PageData?, screen: UIScreen?) {
        Self.nextID += 1
        id = Self.nextID
        let start = ReaderPerformanceTrace.now()
        startedAt = start
        runLoopTiming = ReaderRunLoopTimingStats(startedAt: start)
        // Sample late before sleep and early after wake, including other observers' work as active.
        let phases: [(CFRunLoopActivity, CFIndex)] = [(.beforeWaiting, .max), (.afterWaiting, .min)]
        for (activity, order) in phases {
            let observer: CFRunLoopObserver = CFRunLoopObserverCreateWithHandler(kCFAllocatorDefault, activity.rawValue, true, order) { [weak self] observer, activity in
                MainActor.assumeIsolated {
                    guard let self else {
                        CFRunLoopObserverInvalidate(observer)
                        return
                    }
                    let time = ReaderPerformanceTrace.now()
                    if activity == .beforeWaiting {
                        self.runLoopTiming.recordWaiting(at: time)
                    } else {
                        self.runLoopTiming.recordActive(at: time)
                    }
                }
            }
            runLoopObservers.append(observer)
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        }
        let target = DisplayLinkTarget()
        target.owner = self
        let link = CADisplayLink(target: target, selector: #selector(DisplayLinkTarget.tick(_:)))
        self.link = link
        // Do not request a different refresh rate just to measure it.
        link.add(to: .main, forMode: .common)
        ReaderPerformanceTrace.log("event=turn.begin id=\(id) mode=\(mode) from=\(ReaderPerformanceTrace.pageLabel(from)) to=\(ReaderPerformanceTrace.pageLabel(to)) screenMaxHz=\(screen?.maximumFramesPerSecond ?? 0) lowPower=\(ProcessInfo.processInfo.isLowPowerModeEnabled ? 1 : 0) thermal=\(ProcessInfo.processInfo.thermalState.rawValue)")
    }

    func finish(result: String) {
        guard let link else { return }
        link.invalidate()
        self.link = nil
        for observer in runLoopObservers {
            CFRunLoopObserverInvalidate(observer)
        }
        runLoopObservers.removeAll()
        let end = ReaderPerformanceTrace.now()
        let firstCallback = stats.callbacks > 0 ? ReaderPerformanceTrace.ms(stats.firstCallbackDelay) : "na"
        ReaderPerformanceTrace.log("event=turn.end id=\(id) result=\(result) elapsedMs=\(ReaderPerformanceTrace.ms(end - startedAt)) callbacks=\(stats.callbacks) firstCallbackMs=\(firstCallback) maxCallbackGapMs=\(ReaderPerformanceTrace.ms(stats.maxGap)) lastCallbackToEndMs=\(ReaderPerformanceTrace.ms(end - (stats.lastCallbackTime ?? startedAt))) lateCallbacks=\(stats.lateCallbacks) intervalMinMs=\(ReaderPerformanceTrace.ms(stats.callbacks > 0 ? stats.minInterval : 0)) intervalMaxMs=\(ReaderPerformanceTrace.ms(stats.maxInterval))")
        if let firstFrame { logFrame(firstFrame, kind: "first") }
        if let longestGapFrame { logFrame(longestGapFrame, kind: "maxGap") }
    }

    private func tick(_ link: CADisplayLink) {
        let time = ReaderPerformanceTrace.now()
        let previousTime = stats.lastCallbackTime
        let previousMaxGap = stats.maxGap
        stats.record(time: time, interval: link.targetTimestamp - link.timestamp, startedAt: startedAt)
        let loopSample = runLoopTiming.takeSample(at: time)
        if previousTime == nil || stats.maxGap > previousMaxGap {
            let sample = FrameSample(
                from: previousTime ?? startedAt, to: time,
                displayTimestamp: link.timestamp, targetTimestamp: link.targetTimestamp,
                previousDisplayTimestamp: previousDisplayTimestamp, runLoop: loopSample
            )
            if previousTime == nil {
                firstFrame = sample
            } else {
                longestGapFrame = sample
            }
        }
        previousDisplayTimestamp = link.timestamp
        if time - startedAt > 10 { finish(result: "timeout") }
    }

    private struct FrameSample {
        let from: TimeInterval
        let to: TimeInterval
        let displayTimestamp: TimeInterval
        let targetTimestamp: TimeInterval
        let previousDisplayTimestamp: TimeInterval?
        let runLoop: ReaderRunLoopTimingStats.Sample
    }

    private func logFrame(_ sample: FrameSample, kind: String) {
        let displayGap = sample.previousDisplayTimestamp.map { ReaderPerformanceTrace.ms(sample.displayTimestamp - $0) } ?? "na"
        ReaderPerformanceTrace.log("event=turn.frame id=\(id) kind=\(kind) from=\(ReaderPerformanceTrace.ms(sample.from)) to=\(ReaderPerformanceTrace.ms(sample.to)) gapMs=\(ReaderPerformanceTrace.ms(sample.to - sample.from)) displayTimestamp=\(ReaderPerformanceTrace.ms(sample.displayTimestamp)) targetTimestamp=\(ReaderPerformanceTrace.ms(sample.targetTimestamp)) displayGapMs=\(displayGap) callbackLagMs=\(ReaderPerformanceTrace.ms(sample.to - sample.displayTimestamp)) targetLeadMs=\(ReaderPerformanceTrace.ms(sample.targetTimestamp - sample.to)) runLoopActiveMs=\(ReaderPerformanceTrace.ms(sample.runLoop.active)) runLoopWaitMs=\(ReaderPerformanceTrace.ms(sample.runLoop.waiting))")
    }

    private final class DisplayLinkTarget: NSObject {
        weak var owner: ReaderTurnPerformanceTrace?

        @objc func tick(_ link: CADisplayLink) {
            guard let owner else {
                link.invalidate()
                return
            }
            owner.tick(link)
        }
    }
}
