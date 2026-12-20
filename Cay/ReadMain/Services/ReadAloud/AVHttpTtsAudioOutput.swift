@preconcurrency import AVFoundation
import Foundation

@MainActor
final class AVHttpTtsAudioOutput: HttpTtsAudioOutput {
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private nonisolated let playbackEvents: ReadAloudEventChannel<@MainActor @Sendable () -> Void>
    private var playbackEventTask: Task<Void, Never>?
    private(set) var format: ReadAloudAudioFormat?

    init() {
        let playbackEvents = ReadAloudEventChannel<@MainActor @Sendable () -> Void>()
        self.playbackEvents = playbackEvents
        engine.attach(player)
        playbackEventTask = Task { @MainActor [stream = playbackEvents.stream] in
            for await completion in stream {
                completion()
            }
        }
    }

    deinit {
        playbackEvents.finish()
        playbackEventTask?.cancel()
    }

    func prepare(format: ReadAloudAudioFormat) throws {
        guard self.format == nil else { return }
        self.format = format
        engine.connect(player, to: engine.mainMixerNode, format: format.value)
    }

    func schedule(
        _ buffer: ReadAloudAudioBuffer,
        completion: @escaping @MainActor @Sendable () -> Void
    ) {
        let playbackEvents = playbackEvents
        player.scheduleBuffer(buffer.value, completionCallbackType: .dataPlayedBack) { _ in
            playbackEvents.send(completion)
        }
    }

    func play() throws {
        if !engine.isRunning {
            try engine.start()
        }
        player.play()
    }

    func pause() {
        player.pause()
        engine.pause()
    }

    func stop() {
        player.stop()
        engine.stop()
    }
}
