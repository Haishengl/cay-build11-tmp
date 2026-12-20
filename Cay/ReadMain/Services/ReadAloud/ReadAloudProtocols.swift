import Foundation

@MainActor
protocol ReadAloudDriver: AnyObject {
    var onEvent: ((ReadAloudDriverEvent) -> Void)? { get set }

    func start(segments: [ReadAloudSegment])
    func seek(segments: [ReadAloudSegment], paused: Bool)
    func pause()
    func resume()
    func stop()
}

@MainActor
protocol ReadAloudDriverFactory {
    func makeDriver(for selection: ReadAloudEngineSelection) throws -> any ReadAloudDriver
}

@MainActor
protocol ReadAloudAudioSessionControlling: AnyObject {
    var onInterruption: ((ReadAloudAudioInterruption) -> Void)? { get set }

    func activate(for lease: ReadAloudAudioSessionLease) async throws
    func deactivate(for lease: ReadAloudAudioSessionLease) async
}

@MainActor
protocol ReadAloudActivityTracking {
    func start(metadata: ReadAloudMetadata)
    func pause()
    func resume()
    func end()
}

@MainActor
protocol ReadAloudErrorPresenting {
    func show(message: String)
}

@MainActor
protocol ReadAloudSessionOwner: AnyObject {
    var readAloudPages: [PageData] { get }
    var readAloudCurrentPageIndex: Int { get }
    var readAloudMetadata: ReadAloudMetadata { get }

    func readAloudShow(location: ReadAloudLocation)
    func readAloudSaveProgress()
    func readAloudAdvanceChapter() async -> ReadAloudChapterAdvanceResult
    func readAloudChangeChapter(by offset: Int) async -> ReadAloudChapterChangeResult
    func readAloudSessionDidFinish()
}

enum ReadAloudDriverFactoryError: LocalizedError {
    case sourceNotFound(Int64)

    var errorDescription: String? {
        switch self {
        case .sourceNotFound:
            "所选在线朗读源已不存在"
        }
    }
}
