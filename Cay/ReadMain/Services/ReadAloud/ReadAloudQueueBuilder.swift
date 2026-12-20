import Foundation

nonisolated struct ReadAloudQueueSnapshot: Equatable, Sendable {
    let chapterIndex: Int
    let segments: [ReadAloudSegment]

    func segments(startingAt location: ReadAloudLocation) -> [ReadAloudSegment] {
        guard location.chapterIndex == chapterIndex else { return [] }

        for (segmentIndex, segment) in segments.enumerated() {
            if let anchorIndex = segment.anchors.firstIndex(where: { $0.location == location }) {
                var result = Array(segments[segmentIndex...])
                result[0].playbackStartAnchorIndex = anchorIndex
                return result
            }
            if let firstLocation = segment.firstAnchor?.location,
               firstLocation.chapterIndex == chapterIndex,
               firstLocation.pageIndex > location.pageIndex {
                return Array(segments[segmentIndex...])
            }
        }
        return []
    }
}

nonisolated enum ReadAloudQueueBuilder {
    static func buildOffMain(from pages: [PageData]) async -> [ReadAloudSegment] {
        let task = Task.detached(priority: .userInitiated) {
            build(from: pages)
        }
        return await withTaskCancellationHandler(
            operation: { await task.value },
            onCancel: { task.cancel() }
        )
    }

    static func build(from pages: [PageData], includeChapterTitles: Bool = true) -> [ReadAloudSegment] {
        var segments: [ReadAloudSegment] = []
        var previousPage: PageData?
        var previousWebParagraph: NSRange?

        for page in pages {
            if Task.isCancelled { return [] }
            guard isReadable(page) else {
                previousPage = nil
                previousWebParagraph = nil
                continue
            }
            if previousPage?.webDocument != page.webDocument {
                previousWebParagraph = nil
            }
            let location = ReadAloudLocation(
                chapterIndex: page.chapterIndex,
                pageIndex: page.pageIndex
            )

            if includeChapterTitles,
               page.isFirstPageOfChapter,
               let title = normalizedTitle(page.chapterTitle) {
                segments.append(
                    ReadAloudSegment(
                        text: title,
                        anchors: [
                            ReadAloudAnchor(
                                location: location,
                                rangeInPage: NSRange(location: NSNotFound, length: 0),
                                rangeInChapter: NSRange(location: 0, length: 0),
                                startUTF16Offset: 0,
                                isChapterTitle: true
                            )
                        ]
                    )
                )
            }

            let fragments = page.webDocument.map { webParagraphFragments(in: page, document: $0) }
                ?? paragraphFragments(in: page.content)
            let continuesPreviousPage = previousPage?.chapterIndex == page.chapterIndex
                && previousPage?.continuesParagraphOnNextPage == true
                && !page.isFirstPageOfChapter

            for (fragmentIndex, fragment) in fragments.enumerated() {
                let anchor = ReadAloudAnchor(
                    location: location,
                    rangeInPage: fragment.range,
                    rangeInChapter: page.rangeInChapter(for: fragment.range),
                    startUTF16Offset: 0,
                    isChapterTitle: false
                )

                let continuesParagraph: Bool
                if let paragraph = fragment.webParagraph {
                    continuesParagraph = previousWebParagraph == paragraph
                    previousWebParagraph = paragraph
                } else {
                    continuesParagraph = fragmentIndex == 0 && continuesPreviousPage
                }

                if continuesParagraph, !segments.isEmpty {
                    let previousLength = utf16Length(segments[segments.count - 1].text)
                    segments[segments.count - 1].text += fragment.text
                    segments[segments.count - 1].anchors.append(
                        ReadAloudAnchor(
                            location: anchor.location,
                            rangeInPage: anchor.rangeInPage,
                            rangeInChapter: anchor.rangeInChapter,
                            startUTF16Offset: previousLength,
                            isChapterTitle: false
                        )
                    )
                } else {
                    segments.append(ReadAloudSegment(text: fragment.text, anchors: [anchor]))
                }
            }

            previousPage = page
        }

        return segments
    }

    static func isReadable(_ page: PageData) -> Bool {
        guard !page.isLoadingPlaceholder, !page.isErrorPlaceholder else { return false }
        if page.isFirstPageOfChapter, page.content.isEmpty, page.webDocument?.payload.chapterTitle?.html != nil {
            return normalizedTitle(page.chapterTitle) != nil
        }
        let text = page.content.trimmingCharacters(in: .whitespacesAndNewlines)
        return !text.isEmpty && text != "暂无内容"
    }

    private struct ParagraphFragment {
        let text: String
        let range: NSRange
        let webParagraph: NSRange?
    }

    private static func webParagraphFragments(in page: PageData, document: WebPageCurlDocument) -> [ParagraphFragment] {
        let source = page.content as NSString
        let rawPageRange = NSRange(location: page.webRawStart, length: source.length)
        let first = document.firstParagraphEnding(after: rawPageRange.location)
        var fragments: [ParagraphFragment] = []
        for paragraph in document.paragraphRanges[first...] {
            guard paragraph.location < NSMaxRange(rawPageRange) else { break }
            let intersection = NSIntersectionRange(paragraph, rawPageRange)
            guard intersection.length > 0 else { continue }
            appendFragment(
                source,
                range: NSRange(location: intersection.location - page.webRawStart, length: intersection.length),
                webParagraph: paragraph,
                to: &fragments
            )
        }
        return fragments
    }

    private static func paragraphFragments(in text: String) -> [ParagraphFragment] {
        let source = text as NSString
        guard source.length > 0 else { return [] }

        var fragments: [ParagraphFragment] = []
        var paragraphStart = 0
        var cursor = 0

        while cursor <= source.length {
            let lineEnd = nextLineEnd(in: source, from: cursor)
            let lineRange = NSRange(location: cursor, length: lineEnd - cursor)
            let line = source.substring(with: lineRange)

            if line.first == "　", cursor > paragraphStart {
                appendFragment(
                    source,
                    range: NSRange(location: paragraphStart, length: cursor - paragraphStart - 1),
                    to: &fragments
                )
                paragraphStart = cursor
            }

            guard lineEnd < source.length else { break }
            cursor = lineEnd + 1
        }

        if paragraphStart < source.length {
            appendFragment(
                source,
                range: NSRange(location: paragraphStart, length: source.length - paragraphStart),
                to: &fragments
            )
        }

        return fragments
    }

    private static func nextLineEnd(in source: NSString, from start: Int) -> Int {
        guard start < source.length else { return source.length }
        let searchRange = NSRange(location: start, length: source.length - start)
        let newlineRange = source.range(of: "\n", options: [], range: searchRange)
        return newlineRange.location == NSNotFound ? source.length : newlineRange.location
    }

    private static func appendFragment(
        _ source: NSString,
        range: NSRange,
        webParagraph: NSRange? = nil,
        to fragments: inout [ParagraphFragment]
    ) {
        guard range.length > 0 else { return }
        let raw = source.substring(with: range)
        let spokenText: String
        if webParagraph != nil {
            spokenText = ReadAloudTextSanitizer.clean(raw, trimmingWhitespace: false)
            guard !spokenText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        } else {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            spokenText = ReadAloudTextSanitizer.clean(String(trimmed.drop(while: { $0 == "　" })))
            guard !spokenText.isEmpty else { return }
        }
        fragments.append(ParagraphFragment(text: spokenText, range: range, webParagraph: webParagraph))
    }

    private static func normalizedTitle(_ title: String) -> String? {
        let normalized = ReadAloudTextSanitizer.clean(title)
        return normalized.isEmpty ? nil : normalized
    }

    private static func utf16Length(_ text: String) -> Int {
        (text as NSString).length
    }
}
