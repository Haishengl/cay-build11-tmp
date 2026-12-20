import Foundation

nonisolated enum ReaderStableTextCoordinate {
    private static let excludedUTF16CodeUnits: Set<unichar> = [0x200B]

    static func text(from text: String) -> String {
        text.replacingOccurrences(of: "\u{200B}", with: "")
    }

    static func length(of text: String) -> Int {
        let source = text as NSString
        return stableOffset(in: source, at: source.length)
    }

    static func stableRange(
        forPageRange range: NSRange,
        in text: String,
        pageRangeInChapter: NSRange?
    ) -> NSRange? {
        guard let pageRangeInChapter,
              range.location != NSNotFound,
              range.location >= 0 else { return nil }
        let source = text as NSString
        guard NSMaxRange(range) <= source.length else { return nil }
        let start = stableOffset(in: source, at: range.location)
        let end = stableOffset(in: source, at: NSMaxRange(range))
        guard end > start else { return nil }
        return NSRange(
            location: pageRangeInChapter.location + start,
            length: end - start
        )
    }

    static func pageRange(
        forStableRange range: NSRange,
        in text: String,
        pageRangeInChapter: NSRange?
    ) -> NSRange? {
        guard let pageRangeInChapter,
              let intersection = intersection(range, pageRangeInChapter) else { return nil }
        let source = text as NSString
        let stableStart = intersection.location - pageRangeInChapter.location
        let stableEnd = stableStart + intersection.length
        let localStart = localOffset(in: source, stableOffset: stableStart, skipsExcludedCodeUnits: true)
        let localEnd = localOffset(in: source, stableOffset: stableEnd, skipsExcludedCodeUnits: false)
        guard localEnd > localStart else { return nil }
        return NSRange(location: localStart, length: localEnd - localStart)
    }

    private static func stableOffset(in source: NSString, at localOffset: Int) -> Int {
        guard localOffset > 0 else { return 0 }
        var result = 0
        for index in 0..<min(localOffset, source.length) {
            if !excludedUTF16CodeUnits.contains(source.character(at: index)) {
                result += 1
            }
        }
        return result
    }

    private static func localOffset(
        in source: NSString,
        stableOffset target: Int,
        skipsExcludedCodeUnits: Bool
    ) -> Int {
        guard target > 0 else {
            if !skipsExcludedCodeUnits { return 0 }
            var offset = 0
            while offset < source.length,
                  excludedUTF16CodeUnits.contains(source.character(at: offset)) {
                offset += 1
            }
            return offset
        }

        var stableOffset = 0
        var localOffset = 0
        while localOffset < source.length, stableOffset < target {
            if !excludedUTF16CodeUnits.contains(source.character(at: localOffset)) {
                stableOffset += 1
            }
            localOffset += 1
        }
        if skipsExcludedCodeUnits {
            while localOffset < source.length,
                  excludedUTF16CodeUnits.contains(source.character(at: localOffset)) {
                localOffset += 1
            }
        }
        return localOffset
    }

    private static func intersection(_ lhs: NSRange, _ rhs: NSRange) -> NSRange? {
        guard lhs.location != NSNotFound, rhs.location != NSNotFound,
              lhs.length > 0, rhs.length > 0 else { return nil }
        let start = max(lhs.location, rhs.location)
        let end = min(NSMaxRange(lhs), NSMaxRange(rhs))
        guard start < end else { return nil }
        return NSRange(location: start, length: end - start)
    }
}
