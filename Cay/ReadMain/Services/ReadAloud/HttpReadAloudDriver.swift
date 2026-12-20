@preconcurrency import AVFoundation
import Foundation

nonisolated private struct PreparedHttpReadAloudSegment: Sendable {
    let format: ReadAloudAudioFormat
    let slices: [ReadAloudAudioSlice]
}

@MainActor
final class HttpReadAloudDriver: ReadAloudDriver {
    var onEvent: ((ReadAloudDriverEvent) -> Void)?

    private struct ScheduledSlice {
        let segmentIndex: Int
        let anchor: ReadAloudAnchor
        let completesSegment: Bool
    }

    private let source: HttpTts
    private let speechRate: Float
    private let downloadAhead: Int
    private let tailTrimMilliseconds: Int
    private let decoder: HttpTtsAudioDecoding
    private let audioPreparer: HttpTtsAudioPreparing
    private let startupTimeoutNanoseconds: UInt64
    private let makeOutput: @MainActor () -> any HttpTtsAudioOutput

    private var output: (any HttpTtsAudioOutput)?
    private var scheduledSlices: [ScheduledSlice] = []
    private var downloadTask: Task<Void, Never>?
    private var startupWatchdog: Task<Void, Never>?
    private var playbackContinuation: AsyncStream<Void>.Continuation?
    private var generation = 0
    private var lastCompletedSegmentIndex = -1
    private var lastPublishedSegmentIndex = -1
    private var didScheduleAllSegments = false
    private var didPublishCurrentSlice = false
    private var isPaused = false
    private var hasScheduledAudio = false
    private var skippedSegmentCount = 0
    private var settledSegmentIndices: Set<Int> = []

    init(
        source: HttpTts,
        speechRate: Float,
        downloadAhead: Int,
        tailTrimMilliseconds: Int,
        synthesizer: HttpTtsSynthesizing,
        decoder: HttpTtsAudioDecoding = DefaultHttpTtsAudioDecoder(),
        audioCache: HttpTtsAudioCache = .shared,
        startupTimeoutNanoseconds: UInt64 = 30_000_000_000,
        makeOutput: @escaping @MainActor () -> any HttpTtsAudioOutput = { AVHttpTtsAudioOutput() }
    ) {
        self.source = source
        self.speechRate = speechRate
        self.downloadAhead = max(1, downloadAhead)
        self.tailTrimMilliseconds = tailTrimMilliseconds
        self.decoder = decoder
        self.audioPreparer = DefaultHttpTtsAudioPreparer(
            synthesizer: synthesizer,
            decoder: decoder,
            audioCache: audioCache
        )
        self.startupTimeoutNanoseconds = startupTimeoutNanoseconds
        self.makeOutput = makeOutput
    }

    func start(segments: [ReadAloudSegment]) {
        resetPlayback(releaseOutput: true)
        let output = makeOutput()
        self.output = output
        startQueue(segments, output: output, paused: false)
    }

    func seek(segments: [ReadAloudSegment], paused: Bool) {
        resetPlayback(releaseOutput: false)
        let activeOutput = output ?? makeOutput()
        output = activeOutput
        startQueue(segments, output: activeOutput, paused: paused)
    }

    private func startQueue(
        _ segments: [ReadAloudSegment],
        output: any HttpTtsAudioOutput,
        paused: Bool
    ) {
        guard !segments.isEmpty else {
            if !paused { onEvent?(.finished) }
            return
        }

        generation &+= 1
        let sessionGeneration = generation
        didScheduleAllSegments = false
        lastCompletedSegmentIndex = -1
        lastPublishedSegmentIndex = -1
        didPublishCurrentSlice = false
        isPaused = paused
        hasScheduledAudio = false
        skippedSegmentCount = 0
        settledSegmentIndices.removeAll()

        if !paused { scheduleStartupWatchdog(generation: sessionGeneration) }

        downloadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                var consecutiveFailures = 0
                for (index, segment) in segments.enumerated() {
                    try Task.checkCancellation()
                    await waitForPlaybackWindow(index: index, generation: sessionGeneration)
                    try Task.checkCancellation()
                    guard generation == sessionGeneration else { return }

                    let prepared: PreparedHttpReadAloudSegment
                    do {
                        prepared = try await prepare(
                            segment,
                            targetFormat: output.format
                        )
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        guard generation == sessionGeneration, !Task.isCancelled else {
                            throw CancellationError()
                        }
                        consecutiveFailures += 1
                        skippedSegmentCount += 1
                        markSegmentSettled(index)
                        onEvent?(.segmentSkipped(
                            segmentIndex: index,
                            message: error.localizedDescription
                        ))
                        if consecutiveFailures >= 3 {
                            startupWatchdog?.cancel()
                            startupWatchdog = nil
                            onEvent?(.failed(message: "在线朗读连续 3 段失败：\(error.localizedDescription)"))
                            return
                        }
                        continue
                    }
                    guard generation == sessionGeneration else { return }
                    consecutiveFailures = 0

                    let isFirstScheduledAudio = !hasScheduledAudio
                    let needsPreparation = output.format == nil
                    if needsPreparation {
                        try output.prepare(format: prepared.format)
                    }
                    schedule(
                        slices: prepared.slices,
                        segmentIndex: index,
                        generation: sessionGeneration
                    )
                    if isFirstScheduledAudio {
                        hasScheduledAudio = true
                        startupWatchdog?.cancel()
                        startupWatchdog = nil
                    }
                    if isFirstScheduledAudio, !isPaused {
                        try output.play()
                    }
                    publishCurrentSliceIfNeeded()
                }
                guard generation == sessionGeneration else { return }
                didScheduleAllSegments = true
                if scheduledSlices.isEmpty {
                    if !hasScheduledAudio && skippedSegmentCount > 0 {
                        onEvent?(.failed(message: "当前章节的在线朗读音频全部生成失败"))
                    } else {
                        onEvent?(.finished)
                    }
                }
            } catch is CancellationError {
                return
            } catch {
                guard generation == sessionGeneration else { return }
                onEvent?(.failed(message: error.localizedDescription))
            }
        }
    }

    func pause() {
        isPaused = true
        startupWatchdog?.cancel()
        startupWatchdog = nil
        output?.pause()
    }

    func resume() {
        isPaused = false
        if !hasScheduledAudio { scheduleStartupWatchdog(generation: generation) }
        guard let output, output.format != nil, hasScheduledAudio else { return }
        do {
            try output.play()
            publishCurrentSliceIfNeeded()
        } catch {
            onEvent?(.failed(message: error.localizedDescription))
        }
    }

    func stop() {
        resetPlayback(releaseOutput: true)
    }

    private func resetPlayback(releaseOutput: Bool) {
        generation &+= 1
        startupWatchdog?.cancel()
        startupWatchdog = nil
        downloadTask?.cancel()
        downloadTask = nil
        playbackContinuation?.finish()
        playbackContinuation = nil
        output?.stop()
        if releaseOutput { output = nil }
        scheduledSlices.removeAll()
        lastCompletedSegmentIndex = -1
        lastPublishedSegmentIndex = -1
        didScheduleAllSegments = false
        didPublishCurrentSlice = false
        isPaused = false
        hasScheduledAudio = false
        skippedSegmentCount = 0
        settledSegmentIndices.removeAll()
    }

    private func scheduleStartupWatchdog(generation sessionGeneration: Int) {
        startupWatchdog?.cancel()
        let timeout = startupTimeoutNanoseconds
        startupWatchdog = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: timeout)
            } catch {
                return
            }
            guard let self,
                  generation == sessionGeneration,
                  !isPaused,
                  !hasScheduledAudio else { return }
            downloadTask?.cancel()
            onEvent?(.failed(message: "在线朗读首段准备超时（30 秒）"))
        }
    }

    private func schedule(
        slices: [ReadAloudAudioSlice],
        segmentIndex: Int,
        generation sessionGeneration: Int
    ) {
        guard let output else { return }
        for (index, slice) in slices.enumerated() {
            scheduledSlices.append(ScheduledSlice(
                segmentIndex: segmentIndex,
                anchor: slice.anchor,
                completesSegment: index == slices.indices.last
            ))
            output.schedule(slice.buffer) { [weak self] in
                self?.didCompleteSlice(generation: sessionGeneration)
            }
        }
    }

    private func prepare(
        _ segment: ReadAloudSegment,
        targetFormat: ReadAloudAudioFormat?
    ) async throws -> PreparedHttpReadAloudSegment {
        let source = source
        let speechRate = speechRate
        let tailTrimMilliseconds = tailTrimMilliseconds
        let decoder = decoder
        let audioPreparer = audioPreparer
        let segmentTimeout = max(startupTimeoutNanoseconds, 5_000_000_000)

        let workTask = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            let prepared = try await audioPreparer.prepare(
                source: source,
                text: segment.text,
                speechRate: speechRate,
                targetFormat: targetFormat
            )
            try Task.checkCancellation()
            let slices = try decoder.slices(
                of: prepared.decoded,
                anchors: segment.playbackAnchors,
                textUTF16Length: (segment.text as NSString).length,
                tailTrimMilliseconds: tailTrimMilliseconds
            )
            return PreparedHttpReadAloudSegment(
                format: ReadAloudAudioFormat(prepared.decoded.value.format),
                slices: slices
            )
        }
        let timedOut = LockedState(false)
        let watchdog = Task.detached(priority: .utility) {
            try? await Task.sleep(nanoseconds: segmentTimeout)
            guard !Task.isCancelled else { return }
            timedOut.value = true
            workTask.cancel()
        }
        defer { watchdog.cancel() }

        return try await withTaskCancellationHandler(
            operation: {
                do {
                    return try await workTask.value
                } catch is CancellationError {
                    if timedOut.value && !Task.isCancelled {
                        throw URLError(.timedOut)
                    }
                    throw CancellationError()
                } catch {
                    if timedOut.value && !Task.isCancelled {
                        throw URLError(.timedOut)
                    }
                    try Task.checkCancellation()
                    throw error
                }
            },
            onCancel: {
                watchdog.cancel()
                workTask.cancel()
            }
        )
    }

    private func publishCurrentSliceIfNeeded() {
        guard !isPaused, !didPublishCurrentSlice, let current = scheduledSlices.first else { return }
        didPublishCurrentSlice = true
        if current.segmentIndex != lastPublishedSegmentIndex {
            lastPublishedSegmentIndex = current.segmentIndex
            onEvent?(.started(segmentIndex: current.segmentIndex))
        }
        onEvent?(.anchorChanged(segmentIndex: current.segmentIndex, anchor: current.anchor))
    }

    private func didCompleteSlice(generation sessionGeneration: Int) {
        guard generation == sessionGeneration, !scheduledSlices.isEmpty else { return }
        let completed = scheduledSlices.removeFirst()
        if completed.completesSegment {
            markSegmentSettled(completed.segmentIndex)
        }
        didPublishCurrentSlice = false
        playbackContinuation?.yield()

        if scheduledSlices.isEmpty, didScheduleAllSegments {
            onEvent?(.finished)
        } else {
            publishCurrentSliceIfNeeded()
        }
    }

    private func waitForPlaybackWindow(index: Int, generation sessionGeneration: Int) async {
        while generation == sessionGeneration,
              index - lastCompletedSegmentIndex > downloadAhead + 1 {
            var continuation: AsyncStream<Void>.Continuation?
            let stream = AsyncStream<Void> { continuation = $0 }
            playbackContinuation = continuation
            for await _ in stream { break }
            // Only clear if still on the same generation; otherwise a newer `seek()` session owns `playbackContinuation`.
            if generation == sessionGeneration {
                playbackContinuation = nil
            }
        }
    }

    private func markSegmentSettled(_ index: Int) {
        settledSegmentIndices.insert(index)
        while settledSegmentIndices.remove(lastCompletedSegmentIndex + 1) != nil {
            lastCompletedSegmentIndex += 1
        }
        playbackContinuation?.yield()
    }
}
