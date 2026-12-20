import Foundation

// MARK: - 段评模型
struct BookReview: Identifiable, Sendable {
    let id = UUID()
    let avatar: String?
    let content: String
    let postTime: String?
    let quote: String?
}

/// A source-provided image and its deferred Android click action.
nonisolated struct ParagraphComment: Sendable, Codable, Equatable {
    let imageSource: String
    var clickActionScript: String? = nil
    let imageTag: String
    // Retain parsed metadata with the chapter, independently of the evictable image/tag caches.
    let parsedImageTags: [ReaderInlineImageSupport.ParsedTag]

    init(imageSource: String, clickActionScript: String? = nil, imageTag: String) {
        self.imageSource = imageSource
        self.clickActionScript = clickActionScript
        self.imageTag = imageTag
        self.parsedImageTags = ReaderInlineImageSupport.parsedTags(in: imageTag)
    }

    private enum CodingKeys: String, CodingKey {
        case imageSource, clickActionScript, imageTag
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            imageSource: try values.decode(String.self, forKey: .imageSource),
            clickActionScript: try values.decodeIfPresent(String.self, forKey: .clickActionScript),
            imageTag: try values.decode(String.self, forKey: .imageTag)
        )
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.imageSource == rhs.imageSource
            && lhs.clickActionScript == rhs.clickActionScript
            && lhs.imageTag == rhs.imageTag
    }
}
