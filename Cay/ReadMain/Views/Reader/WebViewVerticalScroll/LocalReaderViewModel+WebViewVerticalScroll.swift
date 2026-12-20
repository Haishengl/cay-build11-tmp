import Foundation

extension LocalReaderViewModel: WebViewVerticalScrollViewModel {
    var isWebViewVerticalScrollActive: Bool {
        settings.pageMode == .verticalScroll
    }

    var webViewChapterCount: Int {
        chapters.count
    }

    var webViewBookDisplayName: String {
        book.title
    }

    var webViewInitialChapterIndex: Int {
        let candidate = webViewScrollProgress?.chapterIndex
            ?? book.lastReadChapter
            ?? currentChapterIndex
        return clampedWebViewChapterIndex(candidate)
    }

    var webViewSettingsSignature: Int {
        var hasher = Hasher()
        hasher.combine(settings.fontFamily)
        hasher.combine(settings.fontSize)
        hasher.combine(settings.fontWeight)
        hasher.combine(settings.lineSpacing)
        hasher.combine(settings.paragraphSpacing)
        hasher.combine(settings.textIndent)
        hasher.combine(settings.letterSpacing)
        hasher.combine(settings.leftPageMargin)
        hasher.combine(settings.rightPageMargin)
        hasher.combine(settings.topInsetExtra)
        hasher.combine(settings.bottomInsetExtra)
        hasher.combine(settings.textAlignment.rawValue)
        hasher.combine(settings.textColor.toHex())
        hasher.combine(settings.backgroundColor.toHex())
        hasher.combine(settings.backgroundImage)
        hasher.combine(settings.readerBackgroundImageEnabled)
        hasher.combine(settings.verticalScrollFullScreen)
        hasher.combine(settings.contentCustomizationVersion)
        let titleConfig = settings.activeChapterTitleConfig
        hasher.combine(titleConfig.isEnabled)
        hasher.combine(titleConfig.isHTMLMode)
        hasher.combine(titleConfig.renderHash(fontFamily: settings.fontFamily))
        hasher.combine(titleConfig.topSpacing)
        hasher.combine(titleConfig.bottomSpacing)
        hasher.combine(titleConfig.fontSize)
        hasher.combine(titleConfig.fontWeight)
        hasher.combine(titleConfig.alignment)
        hasher.combine(titleConfig.showFullTitle)
        hasher.combine(titleConfig.maxLines)
        return hasher.finalize()
    }

    var webViewInitialScrollProgress: WebViewScrollProgress? {
        if let progress = webViewScrollProgress,
           progress.chapterIndex >= 0,
           progress.chapterIndex < chapters.count {
            return progress
        }
        return fallbackWebViewScrollProgress()
    }

    func webViewSettingsPayload() -> WebViewVerticalScrollSettingsPayload {
        WebViewVerticalScrollPayloadFactory.settingsPayload(from: settings)
    }

    func webViewChapterTitle(at chapterIndex: Int) -> String {
        chapters[safe: chapterIndex]?.title ?? "章节"
    }

    func webViewHasCachedChapter(_ chapterIndex: Int) -> Bool {
        chapterContents[chapterIndex] != nil
    }

    func webViewShouldShowBoundaryLoadingIndicator(for chapterIndex: Int) -> Bool {
        chapterContents[chapterIndex] == nil
    }

    func webViewChapterPayload(
        for chapterIndex: Int,
        forceRefresh: Bool = false
    ) async -> WebViewVerticalScrollChapterPayload {
        guard chapterIndex >= 0, chapterIndex < chapters.count else {
            return WebViewVerticalScrollPayloadFactory.chapterPayload(
                chapterIndex: chapterIndex,
                title: "章节",
                state: .failed(displayText: "章节不存在"),
                settings: settings
            )
        }

        if forceRefresh {
            chapterContents.removeValue(forKey: chapterIndex)
            chapterPages.removeValue(forKey: chapterIndex)
        }

        if chapterContents[chapterIndex] == nil {
            await loadChapterContent(chapterIndex)
        }

        let state: ChapterLoadState
        if let text = chapterContents[chapterIndex] {
            state = .loaded(text: text, comments: nil)
        } else {
            state = .failed(displayText: "无法读取章节内容")
        }

        let title = chapters[chapterIndex].title

        return WebViewVerticalScrollPayloadFactory.chapterPayload(
            chapterIndex: chapterIndex,
            title: title,
            state: state,
            settings: settings
        )
    }

    func webViewPreloadAdjacentChapters(around chapterIndex: Int) {
        guard settings.pageMode == .verticalScroll else { return }
        preloadTask?.cancel()
        let indices = webViewNeighborIndices(around: chapterIndex)
        guard !indices.isEmpty else { return }

        var task: Task<Void, Never>?
        task = Task(priority: .utility) { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.preloadTask == task {
                    self.preloadTask = nil
                }
            }
            for index in indices {
                guard !Task.isCancelled else { return }
                if self.chapterContents[index] != nil { continue }
                await self.loadChapterContent(index)
            }
        }
        preloadTask = task
    }

    func handleWebViewVisibleChapter(_ chapterIndex: Int) {
        let safeIndex = clampedWebViewChapterIndex(chapterIndex)
        guard safeIndex != currentChapterIndex else { return }
        currentChapterIndex = safeIndex
        ReadingDurationTracker.shared.recordChapterChange()
        webViewPreloadAdjacentChapters(around: safeIndex)
    }

    func handleWebViewScrollProgress(_ progress: WebViewScrollProgress) {
        guard progress.chapterIndex >= 0, progress.chapterIndex < chapters.count else { return }

        let normalized = WebViewScrollProgress(
            chapterIndex: progress.chapterIndex,
            paragraphIndex: max(0, progress.paragraphIndex),
            utf16Offset: max(0, progress.utf16Offset),
            textProgress: progress.textProgress,
            scrollRatio: progress.scrollRatio,
            contentHash: progress.contentHash,
            updatedAt: Date()
        )
        webViewScrollProgress = normalized
        handleWebViewVisibleChapter(normalized.chapterIndex)
        scheduleDebouncedSave()
    }

    func saveWebViewScrollProgressNow() {
        debouncedSaveTask?.cancel()
        debouncedSaveTask = nil

        let rawProgress = webViewScrollProgress ?? fallbackWebViewScrollProgress(chapterIndex: currentChapterIndex)
        guard let rawProgress else { return }
        let chapterIndex = clampedWebViewChapterIndex(rawProgress.chapterIndex)
        guard chapterIndex >= 0, chapterIndex < chapters.count else { return }

        let progress = WebViewScrollProgress(
            chapterIndex: chapterIndex,
            paragraphIndex: rawProgress.paragraphIndex,
            utf16Offset: rawProgress.utf16Offset,
            textProgress: rawProgress.textProgress,
            scrollRatio: rawProgress.scrollRatio,
            contentHash: rawProgress.contentHash,
            updatedAt: rawProgress.updatedAt
        )

        book.lastReadChapter = chapterIndex
        book.lastReadPosition = progress.textProgress
        book.lastReadChapterTitle = chapters[chapterIndex].title
        localBookService.saveReadingProgress(
            book: book,
            chapterIndex: chapterIndex,
            position: progress.textProgress
        )

        ReadingDurationTracker.shared.saveIncremental()
        ListeningDurationTracker.shared.saveIncremental()
    }

    func webViewJumpToChapter(_ chapterIndex: Int) async {
        guard chapterIndex >= 0, chapterIndex < chapters.count else { return }
        cancelSpeechForVerticalScrollNavigationIfNeeded()
        currentChapterIndex = chapterIndex

        let shouldShowIndicator = chapterContents[chapterIndex] == nil
        if shouldShowIndicator {
            showChapterLoadingIndicator(
                for: chapterIndex,
                message: "正在加载 『\(chapters[chapterIndex].title)』…"
            )
        }
        defer {
            if shouldShowIndicator {
                clearChapterLoadingIndicator(for: chapterIndex)
            }
        }

        await loadChapterContent(chapterIndex)
        guard !Task.isCancelled, currentChapterIndex == chapterIndex else { return }

        let text = chapterContents[chapterIndex] ?? ""
        webViewScrollProgress = WebViewScrollProgress(
            chapterIndex: chapterIndex,
            paragraphIndex: 0,
            utf16Offset: 0,
            textProgress: 0,
            scrollRatio: 0,
            contentHash: WebViewVerticalScrollPayloadFactory.stableContentHash(text)
        )
        webViewRequestedChapterIndex = chapterIndex
        webViewNavigationVersion &+= 1
        webViewPreloadAdjacentChapters(around: chapterIndex)
        scheduleDebouncedSave()
    }

    func rebuildPagedModeAtCurrentChapterStart() async {
        guard settings.pageMode != .verticalScroll else {
            noteWebViewSettingsChanged()
            return
        }
        guard !chapters.isEmpty else { return }

        let progressChapter = webViewScrollProgress?.chapterIndex ?? currentChapterIndex
        let targetChapter = clampedWebViewChapterIndex(progressChapter)

        preloadTask?.cancel()
        preloadTask = nil
        boundaryLoadTask?.cancel()
        boundaryLoadTask = nil
        isRenderRebuildPending = true
        defer {
            isRenderRebuildPending = false
        }

        currentChapterIndex = targetChapter
        currentPageIndex = 0
        pages = []
        chapterPageMeta = [:]
        chapterPages.removeAll()
        settings.needsRepagination = false

        if chapterContents[targetChapter] == nil {
            await loadChapterContent(targetChapter)
        }
        ReaderLayoutCalculator.invalidateCache()
        await buildPages()
    }

    func noteWebViewSettingsChanged() {
        settings.needsRepagination = false
        isRenderRebuildPending = false
        webViewSettingsVersion &+= 1
    }

    func showChapterLoadingIndicator(for chapterIndex: Int, message: String) {
        loadingIndicatorChapterIndex = chapterIndex
        loadingIndicatorMessage = message
    }

    func clearChapterLoadingIndicator(for chapterIndex: Int? = nil) {
        if let chapterIndex, loadingIndicatorChapterIndex != chapterIndex {
            return
        }
        loadingIndicatorChapterIndex = nil
        loadingIndicatorMessage = nil
    }

    func webViewParagraphComment(chapterIndex: Int, commentIndex: Int) -> ParagraphComment? {
        nil
    }

    func handleWebViewParagraphCommentTap(_ comment: ParagraphComment, chapterIndex: Int) {}

    func fallbackWebViewScrollProgress(chapterIndex: Int? = nil) -> WebViewScrollProgress? {
        let index = clampedWebViewChapterIndex(chapterIndex ?? book.lastReadChapter ?? currentChapterIndex)
        guard index >= 0, index < chapters.count else { return nil }
        let text = chapterContents[index] ?? ""
        return WebViewScrollProgress(
            chapterIndex: index,
            paragraphIndex: 0,
            utf16Offset: 0,
            textProgress: clampedLegacyChapterProgress(book.lastReadPosition),
            scrollRatio: clampedLegacyChapterProgress(book.lastReadPosition),
            contentHash: WebViewVerticalScrollPayloadFactory.stableContentHash(text)
        )
    }

    private func clampedLegacyChapterProgress(_ raw: Double?) -> Double {
        guard let raw, raw.isFinite else { return 0 }
        guard raw > 0, raw < 1 else { return 0 }
        return raw
    }

    private func clampedWebViewChapterIndex(_ index: Int) -> Int {
        guard !chapters.isEmpty else { return max(0, index) }
        return min(max(index, 0), chapters.count - 1)
    }

    private func webViewNeighborIndices(around chapterIndex: Int) -> [Int] {
        guard !chapters.isEmpty else { return [] }
        let lower = max(0, chapterIndex - 2)
        let upper = min(chapters.count - 1, chapterIndex + 2)
        return (lower...upper).filter { $0 != chapterIndex }
    }

    private func cancelSpeechForVerticalScrollNavigationIfNeeded() {
        guard isAnySpeaking || isAnyPaused else { return }
        stopSpeech()
    }
}
