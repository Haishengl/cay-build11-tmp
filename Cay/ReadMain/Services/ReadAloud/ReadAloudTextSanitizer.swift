import Foundation

nonisolated enum ReadAloudTextSanitizer {
    private static let imageTagRegex = try! NSRegularExpression(
        pattern: #"<img\b[^>]*>"#,
        options: [.caseInsensitive]
    )
    private static let allowedPunctuation = Set("，。！？；：、…—,.!?;:".unicodeScalars)
    private static let ignoredFormatScalars = Set("\u{00AD}\u{200B}\u{200C}\u{200D}\u{200E}\u{200F}\u{2060}\u{FEFF}".unicodeScalars)

    static func clean(_ text: String, trimmingWhitespace: Bool = true) -> String {
        let source = text as NSString
        let textWithoutImages = imageTagRegex.stringByReplacingMatches(
            in: text,
            range: NSRange(location: 0, length: source.length),
            withTemplate: ""
        )
        var result = String.UnicodeScalarView()

        for character in textWithoutImages {
            guard !character.unicodeScalars.contains(where: { $0.properties.isEmojiPresentation }) else {
                continue
            }
            for scalar in character.unicodeScalars {
                guard shouldKeep(scalar) else { continue }
                result.append(scalar)
            }
        }

        let cleaned = String(result)
        return trimmingWhitespace ? cleaned.trimmingCharacters(in: .whitespacesAndNewlines) : cleaned
    }

    private static func shouldKeep(_ scalar: UnicodeScalar) -> Bool {
        if ignoredFormatScalars.contains(scalar) {
            return false
        }
        if allowedPunctuation.contains(scalar) || CharacterSet.whitespacesAndNewlines.contains(scalar) {
            return true
        }
        return !CharacterSet.controlCharacters.contains(scalar)
            && !CharacterSet.illegalCharacters.contains(scalar)
            && !CharacterSet.symbols.contains(scalar)
            && !CharacterSet.punctuationCharacters.contains(scalar)
    }
}
