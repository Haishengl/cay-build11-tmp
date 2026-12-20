import Foundation

extension ReaderViewModel: WebViewVerticalScrollViewModel {
    var isWebViewVerticalScrollActive: Bool {
        settings.pageMode == .verticalScroll
    }

    var webViewChapterCount: Int {
        chapters.count
    }

    var webViewBookDisplayName: String {
        book.bookname
    }

    private func webViewDisplayTitle(for chapterIndex: Int) -> String {
        cachedOrRawDisplayTitle(for: chapterIndex)
    }

    private var currentSourceHasImageDecode: Bool {
        guard let script = currentBookSource?.content?.imageDecode?.trimmingCharacters(in: .whitespacesAndNewlines) else {
            return false
        }
        return !script.isEmpty
    }

    func webViewChapterTitle(at chapterIndex: Int) -> String {
        webViewDisplayTitle(for: chapterIndex)
    }

    func webViewHasCachedChapter(_ chapterIndex: Int) -> Bool {
        chapterCache.isChapterCached(bookUrl: chapterCacheKey, chapterIndex: chapterIndex)
    }

    func webViewShouldShowBoundaryLoadingIndicator(for chapterIndex: Int) -> Bool {
        guard !isBlockingOperationInProgress else { return false }
        guard chapterContents[chapterIndex]?.isLoaded != true else { return false }
        return !webViewHasCachedChapter(chapterIndex)
    }

    func webViewParagraphComment(chapterIndex: Int, commentIndex: Int) -> ParagraphComment? {
        chapterContents[chapterIndex]?.loadedComments?[safe: commentIndex]
    }

    func handleWebViewParagraphCommentTap(_ comment: ParagraphComment, chapterIndex: Int) {
        handleParagraphCommentTap(comment, chapterIndex: chapterIndex)
    }

    var webViewInitialChapterIndex: Int {
        let candidate = webViewScrollProgress?.chapterIndex
            ?? book.webViewScrollProgress?.chapterIndex
            ?? book.durChapterIndex
            ?? 0
        return clampedChapterIndex(candidate)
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
        guard let progress = webViewScrollProgress ?? book.webViewScrollProgress else {
            return fallbackWebViewScrollProgress()
        }
        guard progress.chapterIndex >= 0, progress.chapterIndex < chapters.count else {
            return fallbackWebViewScrollProgress()
        }
        return progress
    }

    func webViewSettingsPayload() -> WebViewVerticalScrollSettingsPayload {
        WebViewVerticalScrollPayloadFactory.settingsPayload(from: settings)
    }

    func webViewPlaceholderPayload(for chapterIndex: Int) -> WebViewVerticalScrollChapterPayload {
        WebViewVerticalScrollPayloadFactory.chapterPayload(
            chapterIndex: chapterIndex,
            title: webViewDisplayTitle(for: chapterIndex),
            state: chapterContents[chapterIndex],
            settings: settings,
            imageBaseURL: chapters[safe: chapterIndex]?.url,
            imageStyle: currentBookSource?.content?.imageStyle,
            sourceUrl: currentBookSource?.id,
            isVolume: chapters[safe: chapterIndex]?.isVolume == true,
            book: book,
            chapter: chapters[safe: chapterIndex],
            hasImageDecode: currentSourceHasImageDecode
        )
    }

    func webViewChapterPayload(for chapterIndex: Int, forceRefresh: Bool = false) async -> WebViewVerticalScrollChapterPayload {
        guard chapterIndex >= 0, chapterIndex < chapters.count else {
            return WebViewVerticalScrollPayloadFactory.chapterPayload(
                chapterIndex: chapterIndex,
                title: "章节",
                state: .failed(displayText: "章节不存在"),
                settings: settings
            )
        }

        if forceRefresh {
            chapterStore.forgetChapter(chapterIndex)
            chapterStore.loadedChapterIndices.remove(chapterIndex)
        }

        if forceRefresh || chapterContents[chapterIndex]?.isLoaded != true && chapterContents[chapterIndex]?.isError != true {
            await loadChapterContent(chapterIndex, forceRefresh: forceRefresh)
        }

        let title = await resolveDisplayTitleAsync(for: chapterIndex)

        return WebViewVerticalScrollPayloadFactory.chapterPayload(
            chapterIndex: chapterIndex,
            title: title,
            state: chapterContents[chapterIndex],
            settings: settings,
            imageBaseURL: chapters[chapterIndex].url,
            imageStyle: currentBookSource?.content?.imageStyle,
            sourceUrl: currentBookSource?.id,
            isVolume: chapters[chapterIndex].isVolume,
            book: book,
            chapter: chapters[chapterIndex],
            hasImageDecode: currentSourceHasImageDecode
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
                if self.chapterContents[index]?.isLoaded == true || self.failedChapterIndices.contains(index) {
                    continue
                }
                await self.loadChapterContent(index)
            }
        }
        preloadTask = task
    }

    func handleWebViewVisibleChapter(_ chapterIndex: Int) {
        let safeIndex = clampedChapterIndex(chapterIndex)
        guard safeIndex != currentChapterIndex else {
            return
        }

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
        let chapterIndex = clampedChapterIndex(rawProgress.chapterIndex)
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
        let chapter = chapters[chapterIndex]
        let position = progress.textProgress

        book.durChapterIndex = chapterIndex
        book.durChapterTitle = chapter.name
        book.durChapterPos = position
        book.webViewScrollProgress = progress

        bookService.saveReadProgress(
            book: book,
            chapterIndex: chapterIndex,
            chapterTitle: chapter.name,
            position: position,
            totalChapters: chapters.count,
            webViewProgress: progress
        )

        ReadingDurationTracker.shared.saveIncremental()
        ListeningDurationTracker.shared.saveIncremental()
    }

    func webViewJumpToChapter(_ chapterIndex: Int) async {
        guard chapterIndex >= 0, chapterIndex < chapters.count else { return }
        cancelSpeechForVerticalScrollNavigationIfNeeded()
        currentChapterIndex = chapterIndex
        let shouldShowIndicator = chapterContents[chapterIndex]?.isLoaded != true
            && !chapterCache.isChapterCached(bookUrl: chapterCacheKey, chapterIndex: chapterIndex)
        if shouldShowIndicator {
            showChapterLoadingIndicator(
                for: chapterIndex,
                message: "正在加载 『\(chapters[chapterIndex].name)』…"
            )
        }
        defer {
            if shouldShowIndicator {
                clearChapterLoadingIndicator(for: chapterIndex)
            }
        }
        await loadChapterContent(chapterIndex)
        guard !Task.isCancelled, currentChapterIndex == chapterIndex else { return }

        let contentHash = chapterContents[chapterIndex]?.loadedText.map {
            WebViewVerticalScrollPayloadFactory.stableContentHash($0)
        } ?? ""
        webViewScrollProgress = WebViewScrollProgress(
            chapterIndex: chapterIndex,
            paragraphIndex: 0,
            utf16Offset: 0,
            textProgress: 0,
            scrollRatio: 0,
            contentHash: contentHash
        )
        webViewRequestedChapterIndex = chapterIndex
        webViewNavigationVersion &+= 1
        webViewPreloadAdjacentChapters(around: chapterIndex)
        scheduleDebouncedSave()
    }

    func noteWebViewSettingsChanged() {
        settings.needsRepagination = false
        isRenderRebuildPending = false
        pendingFullRebuildRequested = false
        pendingRebuildDrainAfterBuild = false
        webViewSettingsVersion &+= 1
    }

    func fallbackWebViewScrollProgress(chapterIndex: Int? = nil) -> WebViewScrollProgress? {
        let index = clampedChapterIndex(chapterIndex ?? book.durChapterIndex ?? currentChapterIndex)
        guard index >= 0, index < chapters.count else { return nil }
        let text = chapterContents[index]?.loadedText ?? ""
        return WebViewScrollProgress(
            chapterIndex: index,
            paragraphIndex: 0,
            utf16Offset: 0,
            textProgress: clampedLegacyChapterProgress(book.durChapterPos),
            scrollRatio: clampedLegacyChapterProgress(book.durChapterPos),
            contentHash: WebViewVerticalScrollPayloadFactory.stableContentHash(text)
        )
    }

    private func clampedLegacyChapterProgress(_ raw: Double?) -> Double {
        guard let raw, raw.isFinite else { return 0 }
        guard raw >= 0, raw <= 1 else { return 0 }
        return raw
    }

    private func clampedChapterIndex(_ index: Int) -> Int {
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
