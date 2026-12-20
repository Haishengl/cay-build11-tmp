import Foundation

extension ReaderViewModel {
    func toggleSpeech() {
        guard settings.pageMode != .verticalScroll else {
            ReaderSpeechSupport.showVerticalScrollUnsupportedToast()
            return
        }
        readAloudCoordinator.toggle(owner: self)
    }

    func stopSpeech() {
        readAloudCoordinator.stop(owner: self)
    }

    func commitPageTurn(_ commit: ReaderPageCommit) {
        guard commit.shouldApply(currentIndex: currentPageIndex, pageCount: pages.count) else { return }
        ReadingDurationTracker.shared.recordPageTurn(charCount: commit.characterCount)
        syncSpeechForPageChange(to: commit.index)
    }

    func handleSliderPageChange(_ newIndex: Int) {
        syncSpeechForPageChange(to: newIndex)
    }

    func syncSpeechForPageChange(to newIndex: Int) {
        guard pages.indices.contains(newIndex) else { return }
        currentPageIndex = newIndex
        updateCurrentChapter(from: newIndex)
        readAloudCoordinator.seekToCurrentPage(owner: self)
    }
}

extension ReaderViewModel: ReadAloudSessionOwner {
    var readAloudPages: [PageData] { pages }
    var readAloudCurrentPageIndex: Int { currentPageIndex }
    var readAloudMetadata: ReadAloudMetadata {
        ReadAloudMetadata(
            bookFingerprint: book.contentFingerprint,
            bookName: book.bookname,
            author: book.author,
            chapterName: pages[safe: currentPageIndex]?.chapterTitle ?? "",
            coverURL: book.effectiveCoverUrl,
            sourceUrl: book.bookSourceUrl,
            baseUrl: book.bookUrl
        )
    }

    func readAloudShow(location: ReadAloudLocation) {
        guard let absoluteIndex = pages.firstIndex(where: {
            $0.chapterIndex == location.chapterIndex && $0.pageIndex == location.pageIndex
        }) else { return }
        if absoluteIndex != currentPageIndex {
            let charCount = pages[safe: absoluteIndex]?.charCount ?? 0
            ReadingDurationTracker.shared.recordPageTurn(charCount: charCount)
            currentPageIndex = absoluteIndex
            updateCurrentChapter(from: absoluteIndex)
        }
    }

    func readAloudSaveProgress() {
        saveProgress()
    }

    func readAloudAdvanceChapter() async -> ReadAloudChapterAdvanceResult {
        if TtsSleepTimer.shared.consumeChapterEndIfNeeded() { return .stopped }
        let nextChapter = currentChapterIndex + 1
        guard nextChapter < chapters.count else { return .reachedEnd }
        if await loadChapterForReadAloud(nextChapter) {
            return .advanced
        }
        let chapterName = chapters[safe: nextChapter]?.name ?? "第 \(nextChapter + 1) 章"
        return .failed(message: "下一章加载失败：\(chapterName)")
    }

    func readAloudChangeChapter(by offset: Int) async -> ReadAloudChapterChangeResult {
        let target = currentChapterIndex + offset
        guard target >= 0, target < chapters.count else { return .outOfBounds }
        guard await loadChapterForReadAloud(target) else {
            let chapterName = chapters[safe: target]?.name ?? "第 \(target + 1) 章"
            return .failed(message: "章节加载失败：\(chapterName)")
        }
        return .changed
    }

    func readAloudSessionDidFinish() {
        Logger.info("朗读完成（已到最后一章）", module: .reader)
    }

    private func loadChapterForReadAloud(_ chapterIndex: Int) async -> Bool {
        guard chapterIndex >= 0, chapterIndex < chapters.count else { return false }
        cancelAllTasks()
        isPreloadEnabled = true
        currentChapterIndex = chapterIndex
        pendingJumpToLastPageChapter = nil

        if chapterContents[chapterIndex]?.isLoaded != true {
            if failedChapterIndices.contains(chapterIndex) {
                chapterStore.forgetChapter(chapterIndex)
            }
            await loadChapterContent(chapterIndex)
        }
        guard chapterContents[chapterIndex]?.isLoadedNonEmpty == true else { return false }

        await buildPages(centerChapter: chapterIndex)
        guard let firstPageIndex = chapterPageMeta[chapterIndex]?.start,
              let page = pages[safe: firstPageIndex],
              ReadAloudQueueBuilder.isReadable(page) else { return false }
        armAutoLoadSuppression(for: firstPageIndex, reason: "readAloud.advanceChapter")
        currentPageIndex = firstPageIndex
        preloadAdjacentChapters()
        return true
    }
}
