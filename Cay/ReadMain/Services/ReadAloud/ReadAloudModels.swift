import Foundation

nonisolated struct ReadAloudLocation: Hashable, Sendable {
    let chapterIndex: Int
    let pageIndex: Int
}

nonisolated struct ReadAloudAnchor: Equatable, Sendable {
    let location: ReadAloudLocation
    let rangeInPage: NSRange
    let rangeInChapter: NSRange?
    let startUTF16Offset: Int
    let isChapterTitle: Bool

    init(
        location: ReadAloudLocation,
        rangeInPage: NSRange,
        rangeInChapter: NSRange? = nil,
        startUTF16Offset: Int,
        isChapterTitle: Bool
    ) {
        self.location = location
        self.rangeInPage = rangeInPage
        self.rangeInChapter = rangeInChapter
        self.startUTF16Offset = startUTF16Offset
        self.isChapterTitle = isChapterTitle
    }
}

nonisolated struct ReadAloudSegment: Equatable, Sendable {
    var text: String
    var anchors: [ReadAloudAnchor]
    var playbackStartAnchorIndex: Int = 0

    var firstAnchor: ReadAloudAnchor? { anchors.first }
    var lastAnchor: ReadAloudAnchor? { anchors.last }
    var playbackAnchors: [ReadAloudAnchor] {
        guard anchors.indices.contains(playbackStartAnchorIndex) else { return [] }
        return Array(anchors[playbackStartAnchorIndex...])
    }
    var firstPlaybackAnchor: ReadAloudAnchor? { playbackAnchors.first }
    var playbackStartUTF16Offset: Int { firstPlaybackAnchor?.startUTF16Offset ?? 0 }
    var playbackText: String {
        let source = text as NSString
        let offset = min(source.length, max(0, playbackStartUTF16Offset))
        return source.substring(from: offset)
    }
}

nonisolated enum ReadAloudEngineSelection: Equatable, Sendable {
    case system(voiceIdentifier: String)
    case http(sourceID: Int64)
}

nonisolated enum ReadAloudPlaybackState: Equatable, Sendable {
    case idle
    case preparing
    case playing
    case paused
    case failed(message: String)

    var isActive: Bool {
        switch self {
        case .preparing, .playing, .paused:
            true
        case .idle, .failed:
            false
        }
    }

    var isPlaying: Bool { self == .playing }
    var isPaused: Bool { self == .paused }
}

nonisolated struct ReadAloudMetadata: Equatable, Sendable {
    let bookFingerprint: String
    let bookName: String
    let author: String?
    let chapterName: String
    let coverURL: String?
    let sourceUrl: String?
    let baseUrl: String?

    init(
        bookFingerprint: String,
        bookName: String,
        author: String?,
        chapterName: String,
        coverURL: String?,
        sourceUrl: String? = nil,
        baseUrl: String? = nil
    ) {
        self.bookFingerprint = bookFingerprint
        self.bookName = bookName
        self.author = author
        self.chapterName = chapterName
        self.coverURL = coverURL
        self.sourceUrl = sourceUrl
        self.baseUrl = baseUrl
    }
}

nonisolated enum ReadAloudDriverEvent: Equatable, Sendable {
    case started(segmentIndex: Int)
    case anchorChanged(segmentIndex: Int, anchor: ReadAloudAnchor)
    case segmentSkipped(segmentIndex: Int, message: String)
    case finished
    case failed(message: String)
}

nonisolated enum ReadAloudAudioInterruption: Equatable, Sendable {
    case began
    case ended(shouldResume: Bool)
}

nonisolated enum ReadAloudChapterAdvanceResult: Equatable, Sendable {
    case advanced
    case reachedEnd
    case stopped
    case failed(message: String)
}

nonisolated enum ReadAloudChapterChangeResult: Equatable, Sendable {
    case changed
    case outOfBounds
    case failed(message: String)
}

nonisolated struct ReadAloudAudioSessionLease: Hashable, Sendable {
    let id: UUID

    init(id: UUID = UUID()) {
        self.id = id
    }
}
