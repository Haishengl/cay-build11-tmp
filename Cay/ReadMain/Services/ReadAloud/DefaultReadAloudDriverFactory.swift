import Foundation

@MainActor
final class DefaultReadAloudDriverFactory: ReadAloudDriverFactory {
    private let preferences: ReadAloudPreferences
    private let sources: HttpTtsSourceRepository
    private let synthesizer: HttpTtsSynthesizing

    init(
        preferences: ReadAloudPreferences = .shared,
        sources: HttpTtsSourceRepository = .shared,
        synthesizer: HttpTtsSynthesizing = HttpTtsSynthesizer()
    ) {
        self.preferences = preferences
        self.sources = sources
        self.synthesizer = synthesizer
        preferences.migrateLegacySourceSelection(using: sources.sources)
    }

    func makeDriver(for selection: ReadAloudEngineSelection) throws -> any ReadAloudDriver {
        switch selection {
        case .system(let voiceIdentifier):
            return SystemReadAloudDriver(
                voiceIdentifier: voiceIdentifier,
                rate: preferences.systemRate,
                pitch: preferences.systemPitch,
                queueAhead: preferences.systemQueueAhead
            )
        case .http(let sourceID):
            guard let source = sources.source(id: sourceID) else {
                preferences.removeHTTPSelection()
                throw ReadAloudDriverFactoryError.sourceNotFound(sourceID)
            }
            return HttpReadAloudDriver(
                source: source,
                speechRate: preferences.httpRate,
                downloadAhead: preferences.httpDownloadAhead,
                tailTrimMilliseconds: preferences.httpTailTrimMilliseconds,
                synthesizer: synthesizer
            )
        }
    }
}
