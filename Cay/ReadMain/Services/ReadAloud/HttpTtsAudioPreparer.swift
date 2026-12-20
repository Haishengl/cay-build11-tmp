import Foundation

nonisolated struct PreparedHttpTtsAudio: Sendable {
    let decoded: ReadAloudAudioBuffer
}

nonisolated protocol HttpTtsAudioPreparing: Sendable {
    func prepare(
        source: HttpTts,
        text: String,
        speechRate: Float,
        targetFormat: ReadAloudAudioFormat?
    ) async throws -> PreparedHttpTtsAudio
}

nonisolated struct DefaultHttpTtsAudioPreparer: HttpTtsAudioPreparing {
    private let synthesizer: HttpTtsSynthesizing
    private let decoder: HttpTtsAudioDecoding
    private let audioCache: HttpTtsAudioCache

    init(
        synthesizer: HttpTtsSynthesizing,
        decoder: HttpTtsAudioDecoding = DefaultHttpTtsAudioDecoder(),
        audioCache: HttpTtsAudioCache = .shared
    ) {
        self.synthesizer = synthesizer
        self.decoder = decoder
        self.audioCache = audioCache
    }

    func prepare(
        source: HttpTts,
        text: String,
        speechRate: Float,
        targetFormat: ReadAloudAudioFormat?
    ) async throws -> PreparedHttpTtsAudio {
        if let cachedData = audioCache.data(source: source, text: text, speechRate: speechRate) {
            do {
                let decoded = try await decoder.decode(cachedData, targetFormat: targetFormat)
                return PreparedHttpTtsAudio(decoded: decoded)
            } catch {
                audioCache.remove(source: source, text: text, speechRate: speechRate)
            }
        }

        let downloaded = try await synthesizer.audioData(
            source: source,
            text: text,
            speechRate: speechRate
        )
        try Task.checkCancellation()
        let decoded = try await decoder.decode(downloaded, targetFormat: targetFormat)
        audioCache.insert(downloaded, source: source, text: text, speechRate: speechRate)
        return PreparedHttpTtsAudio(decoded: decoded)
    }
}
