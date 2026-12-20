import Foundation

nonisolated enum TTSHighlightDiagnostics {
    private static let prefix = "[TTSHighlightTrace]"

    static func logDriverAnchor(
        event: Int,
        generation: Int,
        segmentIndex: Int,
        engine: ReadAloudEngineSelection?,
        raw: ReadAloudAnchor,
        resolved: ReadAloudAnchor?,
        pages: [PageData]
    ) {
        #if DEBUG
        let message = [
            "\(prefix) event=driver.anchor",
            "seq=\(event)",
            "generation=\(generation)",
            "segment=\(segmentIndex)",
            "engine=\(engineLabel(engine))",
            "raw={\(anchorSummary(raw, pages: pages))}",
            "resolved={\(anchorSummary(resolved, pages: pages))}",
            "window=[\(pageWindow(pages, anchor: resolved ?? raw))]"
        ].joined(separator: " ")
        if resolved == nil {
            Logger.warning(message, module: .reader)
        } else {
            Logger.debug(message, module: .reader)
        }
        #endif
    }

    static func logPaginationRefresh(
        stage: String,
        revision: Int,
        generation: Int,
        currentPageIndex: Int,
        raw: ReadAloudAnchor?,
        before: ReadAloudAnchor?,
        after: ReadAloudAnchor?,
        pages: [PageData],
        extra: String = ""
    ) {
        #if DEBUG
        let message = [
            "\(prefix) event=pagination.refresh.\(stage)",
            "revision=\(revision)",
            "generation=\(generation)",
            "currentAbs=\(currentPageIndex)",
            "raw={\(anchorSummary(raw, pages: pages))}",
            "before={\(anchorSummary(before, pages: pages))}",
            "after={\(anchorSummary(after, pages: pages))}",
            "window=[\(pageWindow(pages, anchor: after ?? raw))]",
            extra.isEmpty ? nil : extra
        ].compactMap { $0 }.joined(separator: " ")
        if raw != nil, after == nil {
            Logger.warning(message, module: .reader)
        } else {
            Logger.debug(message, module: .reader)
        }
        #endif
    }

    static func logPaginationCommit(
        source: String,
        applied: Bool,
        revision: UInt64,
        currentPageIndex: Int,
        pages: [PageData],
        publishedAnchor: ReadAloudAnchor?
    ) {
        #if DEBUG
        guard let publishedAnchor else { return }
        let expected = ReadAloudAnchorResolver.resolve(publishedAnchor, in: pages)
        let needsRefresh = expected != publishedAnchor
        let message = [
            "\(prefix) event=pagination.commit",
            "source=\(source)",
            "applied=\(applied ? 1 : 0)",
            "revision=\(revision)",
            "currentAbs=\(currentPageIndex)",
            "pages=\(pages.count)",
            "needsAnchorRefresh=\(needsRefresh ? 1 : 0)",
            "published={\(anchorSummary(publishedAnchor, pages: pages))}",
            "expected={\(anchorSummary(expected, pages: pages))}",
            "window=[\(pageWindow(pages, anchor: expected ?? publishedAnchor))]"
        ].joined(separator: " ")
        if applied, expected == nil {
            Logger.warning(message, module: .reader)
        } else {
            Logger.debug(message, module: .reader)
        }
        #endif
    }

    static func logHighlightDispatch(
        highlight: ReaderSpeechHighlight,
        viewController: AnyObject,
        suppliedPageIndex: Int?,
        page: PageData?
    ) {
        #if DEBUG
        guard highlight.pageIndex != nil else { return }
        Logger.debug(
            [
                "\(prefix) event=renderer.dispatch",
                "vc=\(String(describing: type(of: viewController)))",
                "vcID=\(ObjectIdentifier(viewController))",
                "suppliedAbs=\(suppliedPageIndex.map(String.init) ?? "nil")",
                "targetAbs=\(highlight.pageIndex.map(String.init) ?? "nil")",
                "applies=\(suppliedPageIndex.map(highlight.applies(to:)) == true ? 1 : 0)",
                "range=\(rangeLabel(highlight.range))",
                "title=\(highlight.highlightsChapterTitle ? 1 : 0)",
                "page={\(pageSummary(page))}"
            ].joined(separator: " "),
            module: .reader
        )
        #endif
    }

    static func logHighlightResolution(
        anchor: ReadAloudAnchor,
        resolved: ReadAloudAnchor?,
        absolutePageIndex: Int?,
        pages: [PageData]
    ) {
        #if DEBUG
        let message = [
            "\(prefix) event=highlight.resolve",
            "anchor={\(anchorSummary(anchor, pages: pages))}",
            "resolved={\(anchorSummary(resolved, pages: pages))}",
            "targetAbs=\(absolutePageIndex.map(String.init) ?? "nil")",
            "window=[\(pageWindow(pages, anchor: resolved ?? anchor))]"
        ].joined(separator: " ")
        if resolved == nil || absolutePageIndex == nil {
            Logger.warning(message, module: .reader)
        } else if resolved != anchor {
            Logger.debug(message, module: .reader)
        }
        #endif
    }

    static func logContentHighlightRequest(
        page: PageData?,
        viewController: AnyObject,
        range: NSRange,
        highlightChapterTitle: Bool,
        textStorageText: String
    ) {
        #if DEBUG
        Logger.debug(
            [
                "\(prefix) event=content.request",
                "vcID=\(ObjectIdentifier(viewController))",
                "page={\(pageSummary(page))}",
                "contentRange=\(rangeLabel(range))",
                "title=\(highlightChapterTitle ? 1 : 0)",
                "contentSlice=\(textPreview(page?.content, range: range))",
                "storage=\(textSummary(textStorageText))"
            ].joined(separator: " "),
            module: .reader
        )
        #endif
    }

    static func logContentHighlightApplied(
        page: PageData?,
        viewController: AnyObject,
        contentRange: NSRange,
        renderedRange: NSRange,
        renderedText: String
    ) {
        #if DEBUG
        Logger.debug(
            [
                "\(prefix) event=content.applied",
                "vcID=\(ObjectIdentifier(viewController))",
                "page={\(pageSummary(page))}",
                "contentRange=\(rangeLabel(contentRange))",
                "renderedRange=\(rangeLabel(renderedRange))",
                "contentSlice=\(textPreview(page?.content, range: contentRange))",
                "renderedSlice=\(textPreview(renderedText, range: renderedRange))"
            ].joined(separator: " "),
            module: .reader
        )
        #endif
    }

    static func logContentHighlightFailure(
        reason: String,
        page: PageData?,
        viewController: AnyObject,
        contentRange: NSRange,
        textStorageText: String,
        extra: String = ""
    ) {
        #if DEBUG
        Logger.warning(
            [
                "\(prefix) event=content.mappingFailed",
                "reason=\(reason)",
                "vcID=\(ObjectIdentifier(viewController))",
                "page={\(pageSummary(page))}",
                "contentRange=\(rangeLabel(contentRange))",
                "contentSlice=\(textPreview(page?.content, range: contentRange))",
                "storage=\(textSummary(textStorageText))",
                extra.isEmpty ? nil : extra
            ].compactMap { $0 }.joined(separator: " "),
            module: .reader
        )
        #endif
    }

    static func logContentLifecycle(
        stage: String,
        page: PageData?,
        previousPage: PageData? = nil,
        viewController: AnyObject,
        highlightRange: NSRange,
        highlightsChapterTitle: Bool,
        textStorageText: String,
        extra: String = ""
    ) {
        #if DEBUG
        guard highlightRange.location != NSNotFound || highlightsChapterTitle else { return }
        Logger.debug(
            [
                "\(prefix) event=content.lifecycle.\(stage)",
                "vcID=\(ObjectIdentifier(viewController))",
                "previousPage={\(pageSummary(previousPage))}",
                "page={\(pageSummary(page))}",
                "highlightRange=\(rangeLabel(highlightRange))",
                "title=\(highlightsChapterTitle ? 1 : 0)",
                "storage=\(textSummary(textStorageText))",
                extra.isEmpty ? nil : extra
            ].compactMap { $0 }.joined(separator: " "),
            module: .reader
        )
        #endif
    }

    static func logContentHighlightReplay(
        stage: String,
        scheduledPage: PageData?,
        livePage: PageData?,
        viewController: AnyObject,
        scheduledRange: NSRange,
        liveRange: NSRange
    ) {
        #if DEBUG
        let pageChanged: Bool
        switch (scheduledPage, livePage) {
        case let (scheduled?, live?):
            pageChanged = !scheduled.hasSameRenderableState(as: live)
        case (nil, nil):
            pageChanged = false
        default:
            pageChanged = true
        }
        let rangeChanged = !NSEqualRanges(scheduledRange, liveRange)
        let message = [
            "\(prefix) event=content.highlightReplay.\(stage)",
            "vcID=\(ObjectIdentifier(viewController))",
            "pageChanged=\(pageChanged ? 1 : 0)",
            "rangeChanged=\(rangeChanged ? 1 : 0)",
            "scheduledPage={\(pageSummary(scheduledPage))}",
            "livePage={\(pageSummary(livePage))}",
            "scheduledRange=\(rangeLabel(scheduledRange))",
            "liveRange=\(rangeLabel(liveRange))"
        ].joined(separator: " ")
        if stage == "executed", pageChanged || rangeChanged {
            Logger.warning(message, module: .reader)
        } else {
            Logger.debug(message, module: .reader)
        }
        #endif
    }

    static func anchorSummary(_ anchor: ReadAloudAnchor?, pages: [PageData]) -> String {
        #if DEBUG
        guard let anchor else { return "nil" }
        let page = pages.first {
            $0.chapterIndex == anchor.location.chapterIndex
                && $0.pageIndex == anchor.location.pageIndex
        }
        return [
            "ch\(anchor.location.chapterIndex)p\(anchor.location.pageIndex)",
            "pageRange=\(rangeLabel(anchor.rangeInPage))",
            "chapterRange=\(rangeLabel(anchor.rangeInChapter))",
            "offset=\(anchor.startUTF16Offset)",
            "title=\(anchor.isChapterTitle ? 1 : 0)",
            "page={\(pageSummary(page))}",
            "slice=\(textPreview(page?.content, range: anchor.rangeInPage))"
        ].joined(separator: " ")
        #else
        return ""
        #endif
    }

    private static func pageWindow(_ pages: [PageData], anchor: ReadAloudAnchor?) -> String {
        guard let anchor else { return "nil" }
        let chapterPages = pages.enumerated().filter { $0.element.chapterIndex == anchor.location.chapterIndex }
        guard let center = chapterPages.firstIndex(where: { $0.element.pageIndex == anchor.location.pageIndex }) else {
            return chapterPages.prefix(5).map { "\($0.offset):\(pageSummary($0.element))" }.joined(separator: " | ")
        }
        let lower = max(0, center - 2)
        let upper = min(chapterPages.count - 1, center + 2)
        return (lower...upper).map { index in
            let item = chapterPages[index]
            let marker = index == center ? "*" : ""
            return "\(marker)\(item.offset):\(pageSummary(item.element))"
        }.joined(separator: " | ")
    }

    private static func pageSummary(_ page: PageData?) -> String {
        guard let page else { return "nil" }
        return [
            "ch\(page.chapterIndex)p\(page.pageIndex)",
            "chapterRange=\(rangeLabel(page.contentRangeInChapter))",
            textSummary(page.content),
            "comments=\(page.comments.count)",
            "first=\(page.isFirstPageOfChapter ? 1 : 0)",
            "cont=\(page.continuesParagraphOnNextPage ? 1 : 0)"
        ].joined(separator: " ")
    }

    private static func textSummary(_ text: String) -> String {
        "utf16=\((text as NSString).length) hash=\(textFingerprint(text))"
    }

    private static func textPreview(_ text: String?, range: NSRange, limit: Int = 48) -> String {
        guard let text,
              range.location != NSNotFound,
              range.location >= 0,
              range.length >= 0 else { return "-" }
        let source = text as NSString
        guard range.location <= source.length else { return "<out-of-bounds>" }
        let length = min(range.length, source.length - range.location)
        let preview = source.substring(with: NSRange(location: range.location, length: length))
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
        let clipped = preview.count <= limit ? preview : String(preview.prefix(limit)) + "..."
        return "\"\(clipped)\""
    }

    private static func rangeLabel(_ range: NSRange?) -> String {
        guard let range else { return "nil" }
        guard range.location != NSNotFound else { return "notFound" }
        return "\(range.location)..<\(NSMaxRange(range))"
    }

    private static func textFingerprint(_ text: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for value in text.utf16 {
            hash ^= UInt64(value)
            hash &*= 0x100000001b3
        }
        return String(hash, radix: 16)
    }

    private static func engineLabel(_ engine: ReadAloudEngineSelection?) -> String {
        switch engine {
        case .system:
            return "system"
        case .http(let sourceID):
            return "http:\(sourceID)"
        case nil:
            return "nil"
        }
    }
}
