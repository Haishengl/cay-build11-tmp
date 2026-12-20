import Foundation

@MainActor
final class SystemReadAloudDriver: ReadAloudDriver {
    var onEvent: ((ReadAloudDriverEvent) -> Void)?

    private var output: any SystemSpeechOutput
    private let makeOutput: @MainActor () -> any SystemSpeechOutput
    private let preferredVoiceIdentifier: String
    private let rate: Float
    private let pitch: Float
    private let queueAhead: Int
    private let startTimeoutNanoseconds: UInt64

    private var segments: [ReadAloudSegment] = []
    private var requestIndices: [UUID: Int] = [:]
    private var publishedAnchorIndices: [UUID: Int] = [:]
    private var nextQueuedIndex = 0
    private var currentSegmentIndex = 0
    private var activeVoiceIdentifier: String
    private var startWatchdog: Task<Void, Never>?
    private var didReceiveStart = false
    private var didRetryWithFallbackVoice = false
    private var isPaused = false

    init(
        output: (any SystemSpeechOutput)? = nil,
        voiceIdentifier: String,
        rate: Float,
        pitch: Float,
        queueAhead: Int,
        startTimeoutNanoseconds: UInt64 = 5_000_000_000,
        makeOutput: (@MainActor () -> any SystemSpeechOutput)? = nil
    ) {
        let outputFactory: @MainActor () -> any SystemSpeechOutput
        if let makeOutput {
            outputFactory = makeOutput
        } else if let output {
            outputFactory = { output }
        } else {
            outputFactory = { AVSystemSpeechOutput() }
        }
        self.makeOutput = outputFactory
        self.output = output ?? outputFactory()
        self.preferredVoiceIdentifier = voiceIdentifier
        self.activeVoiceIdentifier = voiceIdentifier
        self.rate = rate
        self.pitch = pitch
        self.queueAhead = max(1, queueAhead)
        self.startTimeoutNanoseconds = startTimeoutNanoseconds
        bindOutput()
    }

    func start(segments: [ReadAloudSegment]) {
        replaceQueue(with: segments, paused: false)
    }

    func seek(segments: [ReadAloudSegment], paused: Bool) {
        replaceQueue(with: segments, paused: paused)
    }

    private func replaceQueue(with segments: [ReadAloudSegment], paused: Bool) {
        resetPlayback(rebindOutput: true)
        guard !segments.isEmpty else {
            if !paused { onEvent?(.finished) }
            return
        }
        self.segments = segments
        currentSegmentIndex = 0
        activeVoiceIdentifier = preferredVoiceIdentifier
        didRetryWithFallbackVoice = false
        isPaused = paused
        guard !paused else { return }
        enqueueMore()
        scheduleStartWatchdog()
    }

    func pause() {
        guard !segments.isEmpty, !isPaused else { return }
        isPaused = true
        startWatchdog?.cancel()
        startWatchdog = nil
        output.onEvent = nil
        output.stop()
        requestIndices.removeAll()
        publishedAnchorIndices.removeAll()
        nextQueuedIndex = min(currentSegmentIndex, segments.count)
        bindOutput()
    }

    func resume() {
        guard isPaused, !segments.isEmpty else { return }
        isPaused = false
        didReceiveStart = false
        didRetryWithFallbackVoice = false
        activeVoiceIdentifier = preferredVoiceIdentifier
        enqueueMore()
        scheduleStartWatchdog()
    }

    func stop() {
        resetPlayback(rebindOutput: false)
    }

    private func resetPlayback(rebindOutput: Bool) {
        startWatchdog?.cancel()
        startWatchdog = nil
        output.onEvent = nil
        output.stop()
        segments.removeAll()
        requestIndices.removeAll()
        publishedAnchorIndices.removeAll()
        nextQueuedIndex = 0
        currentSegmentIndex = 0
        didReceiveStart = false
        didRetryWithFallbackVoice = false
        isPaused = false
        if rebindOutput { bindOutput() }
    }

    private func enqueueMore() {
        while requestIndices.count < queueAhead, nextQueuedIndex < segments.count {
            let index = nextQueuedIndex
            let request = SystemSpeechRequest(
                id: UUID(),
                text: segments[index].playbackText,
                voiceIdentifier: activeVoiceIdentifier,
                rate: rate,
                pitch: pitch
            )
            requestIndices[request.id] = index
            nextQueuedIndex += 1
            output.enqueue(request)
        }
    }

    private func handle(_ event: SystemSpeechOutputEvent) {
        switch event {
        case .started(let requestID):
            guard let index = requestIndices[requestID],
                  let segment = segments[safe: index],
                  let anchor = segment.firstPlaybackAnchor else { return }
            currentSegmentIndex = index
            didReceiveStart = true
            startWatchdog?.cancel()
            startWatchdog = nil
            publishedAnchorIndices[requestID] = segment.playbackStartAnchorIndex
            onEvent?(.started(segmentIndex: index))
            onEvent?(.anchorChanged(segmentIndex: index, anchor: anchor))

        case .rangeChanged(let requestID, let range):
            guard let index = requestIndices[requestID],
                  let segment = segments[safe: index] else { return }
            let spokenOffset = segment.playbackStartUTF16Offset + range.location + range.length
            guard let anchorIndex = segment.anchors.lastIndex(where: {
                $0.startUTF16Offset <= spokenOffset
            }), anchorIndex > (publishedAnchorIndices[requestID] ?? -1) else { return }
            publishedAnchorIndices[requestID] = anchorIndex
            onEvent?(.anchorChanged(segmentIndex: index, anchor: segment.anchors[anchorIndex]))

        case .finished(let requestID):
            guard requestIndices.removeValue(forKey: requestID) != nil else { return }
            publishedAnchorIndices.removeValue(forKey: requestID)
            enqueueMore()
            if requestIndices.isEmpty, nextQueuedIndex == segments.count {
                onEvent?(.finished)
            }

        case .cancelled(let requestID):
            guard requestIndices.removeValue(forKey: requestID) != nil else { return }
            publishedAnchorIndices.removeValue(forKey: requestID)
            onEvent?(.failed(message: "系统朗读被取消"))
        }
    }

    private func bindOutput() {
        output.onEvent = { [weak self] event in
            self?.handle(event)
        }
    }

    private func replaceOutput() {
        output.onEvent = nil
        output.stop()
        output = makeOutput()
        bindOutput()
    }

    private func scheduleStartWatchdog() {
        startWatchdog?.cancel()
        didReceiveStart = false
        let timeout = startTimeoutNanoseconds
        startWatchdog = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: timeout)
            } catch {
                return
            }
            guard let self, !didReceiveStart, !isPaused, !segments.isEmpty else { return }
            if !didRetryWithFallbackVoice {
                didRetryWithFallbackVoice = true
                activeVoiceIdentifier = ""
                requestIndices.removeAll()
                publishedAnchorIndices.removeAll()
                nextQueuedIndex = min(currentSegmentIndex, segments.count)
                replaceOutput()
                enqueueMore()
                scheduleStartWatchdog()
            } else {
                onEvent?(.failed(message: "系统语音启动超时"))
            }
        }
    }
}
