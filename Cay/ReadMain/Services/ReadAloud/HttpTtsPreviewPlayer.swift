import Foundation
import Observation

@MainActor
@Observable
final class HttpTtsPreviewPlayer {
    static let shared = HttpTtsPreviewPlayer()

    private let synthesizer: HttpTtsSynthesizing
    private let audioPlayback: any AppAudioPlaybackCoordinating
    private let errorPresenter: any ReadAloudErrorPresenting
    private let makeDriver: @MainActor (HttpTts, HttpTtsSynthesizing) -> any ReadAloudDriver
    private let client = AppAudioPlaybackClient.httpTtsPreview(UUID())

    private var driver: (any ReadAloudDriver)?
    private var audioLease: AppAudioPlaybackLease?
    private var startTask: Task<Void, Never>?
    private var generation = 0
    private(set) var isPlaying = false

    init(
        synthesizer: HttpTtsSynthesizing = HttpTtsSynthesizer(),
        audioPlayback: any AppAudioPlaybackCoordinating = AppAudioPlaybackCoordinator.shared,
        errorPresenter: any ReadAloudErrorPresenting = DefaultReadAloudErrorPresenter(),
        makeDriver: @escaping @MainActor (HttpTts, HttpTtsSynthesizing) -> any ReadAloudDriver = {
            source, synthesizer in
            HttpReadAloudDriver(
                source: source,
                speechRate: 1,
                downloadAhead: 1,
                tailTrimMilliseconds: 0,
                synthesizer: synthesizer
            )
        }
    ) {
        self.synthesizer = synthesizer
        self.audioPlayback = audioPlayback
        self.errorPresenter = errorPresenter
        self.makeDriver = makeDriver
    }

    func play(source: HttpTts, text: String = "这是一段测试文本，用于验证在线朗读源是否正常工作。") {
        stop()
        let spokenText = ReadAloudTextSanitizer.clean(text)
        guard !spokenText.isEmpty else {
            errorPresenter.show(message: "试听文本为空")
            return
        }

        generation &+= 1
        let startGeneration = generation
        startTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let lease = try await audioPlayback.acquire(
                    client: client,
                    onPreempt: { [weak self] in self?.stop() },
                    onInterruption: { [weak self] interruption in self?.handle(interruption) },
                    remoteCommands: AppAudioRemoteCommands()
                )
                guard generation == startGeneration, !Task.isCancelled else {
                    audioPlayback.release(lease)
                    return
                }
                audioLease = lease
                startDriver(source: source, spokenText: spokenText, generation: startGeneration)
            } catch is CancellationError {
                return
            } catch {
                guard generation == startGeneration else { return }
                errorPresenter.show(message: error.localizedDescription)
            }
        }
    }

    func stop() {
        generation &+= 1
        startTask?.cancel()
        startTask = nil
        driver?.onEvent = nil
        driver?.stop()
        driver = nil
        isPlaying = false
        if let audioLease {
            self.audioLease = nil
            audioPlayback.release(audioLease)
        }
    }

    private func startDriver(source: HttpTts, spokenText: String, generation startGeneration: Int) {
        let driver = makeDriver(source, synthesizer)
        self.driver = driver
        var didStartPlayback = false
        driver.onEvent = { [weak self, weak driver] event in
            guard let self,
                  let driver,
                  self.driver === driver,
                  generation == startGeneration else { return }
            switch event {
            case .started, .anchorChanged:
                if !didStartPlayback {
                    didStartPlayback = true
                    self.errorPresenter.show(message: "试听已开始播放")
                }
                isPlaying = true
            case .finished:
                if !didStartPlayback {
                    self.errorPresenter.show(message: "试听失败：朗读源未返回可播放的音频")
                }
                stop()
            case .segmentSkipped(_, let message), .failed(let message):
                stop()
                errorPresenter.show(message: message)
            }
        }

        let length = (spokenText as NSString).length
        let anchor = ReadAloudAnchor(
            location: ReadAloudLocation(chapterIndex: 0, pageIndex: 0),
            rangeInPage: NSRange(location: 0, length: length),
            startUTF16Offset: 0,
            isChapterTitle: false
        )
        driver.start(segments: [ReadAloudSegment(text: spokenText, anchors: [anchor])])
    }

    private func handle(_ interruption: ReadAloudAudioInterruption) {
        if case .began = interruption { stop() }
    }
}
