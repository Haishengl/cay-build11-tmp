import SwiftUI
import os.signpost

private let readerSignpostLog = OSLog(subsystem: "com.cay.app", category: "ReaderPagination")

// MARK: - Pagination

extension ReaderViewModel {

    @discardableResult
    func updatePaginationBoundsIfNeeded(size: CGSize) -> Bool {
        guard size.width > 0, size.height > 0 else { return false }
        let containerBounds = CGRect(origin: .zero, size: size)
        paginationContainerBounds = containerBounds
        let newBounds: CGRect?
        if ReaderDoublePagePolicy.isEffective(settings: settings, containerSize: containerBounds.size) {
            guard let renderBounds = try? ReaderLayoutCalculator.getScreenBounds() else { return false }
            newBounds = ReaderDoublePagePolicy.logicalPageBounds(
                for: containerBounds,
                renderBounds: renderBounds,
                settings: settings
            )
        } else {
            newBounds = nil
        }

        if paginationScreenBounds == nil, newBounds == nil {
            return false
        }

        if let old = paginationScreenBounds, let newBounds {
            let dw = abs(old.width - newBounds.width)
            let dh = abs(old.height - newBounds.height)
            if dw < 0.5, dh < 0.5 {
                return false
            }
        }

        paginationScreenBounds = newBounds
        return true
    }

    func effectiveDoublePagePaginationBounds() -> CGRect? {
        guard let containerBounds = paginationContainerBounds,
              ReaderDoublePagePolicy.isEffective(
                  settings: settings,
                  containerSize: containerBounds.size
              ) else {
            return nil
        }
        return paginationScreenBounds
    }
    
    func buildPages(
        preservePosition: Bool = false,
        centerChapter: Int? = nil,
        chapterToPaginate: Int? = nil,
        savedPageInChapter: Int? = nil,
        savedChapterProgress: Double? = nil
    ) async {
        let buildSignpostID = OSSignpostID(log: readerSignpostLog)
        os_signpost(.begin, log: readerSignpostLog, name: "buildPages", signpostID: buildSignpostID, "preserve=%d center=%d", preservePosition ? 1 : 0, centerChapter ?? -1)
        pageBuildGeneration &+= 1
        let generation = pageBuildGeneration
        let paginationRevision = settings.paginationRevision
        let chaptersToPaginate = (chapterToPaginate ?? centerChapter).map { [$0] }
            ?? chapterContents.keys.sorted()
        var needsPagination: [(Int, ChapterLoadState, String)] = []
        var updatedChapterPages: [Int: [PageData]] = [:]
        
        for chapterIndex in chaptersToPaginate {
            guard let chapterContent = chapterContents[chapterIndex],
                  chapterIndex < chapters.count else { continue }
            if let existingPages = chapterPages[chapterIndex],
               chapterPages(existingPages, match: chapterContent) {
                continue
            }
            
            let chapterTitle = await resolveDisplayTitleAsync(for: chapterIndex)
            needsPagination.append((chapterIndex, chapterContent, chapterTitle))
        }
        
        do {
            try await withThrowingTaskGroup(of: (Int, [PageData]).self) { group in
                for (chapterIndex, content, chapterTitle) in needsPagination {
                    switch content {
                    case .loading:
                        updatedChapterPages[chapterIndex] = [
                            PageData(
                                chapterIndex: chapterIndex,
                                pageIndex: 0,
                                content: "",
                                chapterTitle: chapterTitle,
                                isFirstPageOfChapter: true,
                                chapterTotalPages: 1,
                                isLoadingPlaceholder: true
                            )
                        ]
                    case .failed(let displayText):
                        updatedChapterPages[chapterIndex] = [
                            PageData(
                                chapterIndex: chapterIndex,
                                pageIndex: 0,
                                content: displayText,
                                chapterTitle: chapterTitle,
                                isFirstPageOfChapter: true,
                                chapterTotalPages: 1,
                                isErrorPlaceholder: true
                            )
                        ]
                    case .loaded(let text, let comments):
                        group.addTask { [self] in
                            try await paginateChapterForBuild(
                                content: text,
                                chapterIndex: chapterIndex,
                                chapterTitle: chapterTitle,
                                comments: comments,
                                paginationRevision: paginationRevision
                            )
                        }
                    }
                }
                for try await (chapterIndex, paginatedPages) in group {
                    updatedChapterPages[chapterIndex] = paginatedPages
                }
            }
        } catch {
            guard generation == pageBuildGeneration, paginationRevision == settings.paginationRevision else { return }
            handlePaginationFailure(error)
            os_signpost(.end, log: readerSignpostLog, name: "buildPages", signpostID: buildSignpostID, "failed")
            return
        }

        // 只提交同一版设置的完整结果，过期任务不能写入章节缓存或可见页面。
        guard !Task.isCancelled,
              generation == pageBuildGeneration,
              paginationRevision == settings.paginationRevision,
              !pendingFullRebuildRequested else {
            os_signpost(.end, log: readerSignpostLog, name: "buildPages", signpostID: buildSignpostID, "superseded")
            return
        }
        for (chapterIndex, paginatedPages) in updatedChapterPages {
            chapterStore.setChapterPages(chapterIndex, pages: paginatedPages)
        }
        if let centerChapter, chapterPages[centerChapter]?.isEmpty != false {
            os_signpost(.end, log: readerSignpostLog, name: "buildPages", signpostID: buildSignpostID, "missing-center")
            return
        }

        // ★ 在所有 await（paginateContent）之后再捕获当前位置，
        //   避免用户在分页期间翻了页、结果被 stale 位置覆盖导致跳页。
        //   ★ 使用 pages[currentPageIndex] 的实际 chapterIndex，而非 currentChapterIndex。
        //   后台朗读时 SwiftUI onChange 不触发，currentChapterIndex 可能滞后于
        //   协调器更新的 currentPageIndex，导致 preservePosition 错映射。
        let oldChapterIndex: Int
        let oldPageInChapter: Int
        if let page = pages[safe: currentPageIndex] {
            oldChapterIndex = page.chapterIndex
            oldPageInChapter = page.pageIndex
        } else {
            oldChapterIndex = currentChapterIndex
            oldPageInChapter = 0
        }
        Logger.debug("buildPages: currentPageIndex=\(currentPageIndex), currentChapterIndex=\(currentChapterIndex), oldChapter=\(oldChapterIndex), oldPageInChapter=\(oldPageInChapter), pages.count=\(pages.count), preserve=\(preservePosition), isSpeaking=\(isAnySpeaking)", module: .reader)
        
        // ★ 被取消的 Task 不应修改共享状态（pages/currentPageIndex/pendingJumpToLastPageChapter），
        //   否则会覆盖新 Task 即将设置的正确值（如回翻应跳到最后一页的标记）。
        guard !Task.isCancelled else {
            Logger.debug("buildPages 被取消，跳过状态更新", module: .reader)
            os_signpost(.end, log: readerSignpostLog, name: "buildPages", signpostID: buildSignpostID, "cancelled")
            return
        }
        
        // 只取当前章节周围的连续区间，避免跳过未加载的章节
        // ★ centerChapter 优先：跳转时以目标章节为中心
        let rangeCenter = centerChapter ?? oldChapterIndex
        let contiguous = pageWindow(around: rangeCenter)
        var newPages: [PageData] = []
        for chapterIndex in contiguous {
            if let pages = chapterPages[chapterIndex] {
                newPages.append(contentsOf: pages)
            }
        }

        let newMeta = ReaderPaginator.buildChapterPageMeta(from: newPages)

        // ★ 先计算目标 index，再一次性更新 pages + currentPageIndex，
        //   避免中间态导致 SwiftUI 渲染到错误页面（闪一下别的章节首页）。
        var targetIndex: Int
        if preservePosition {
            targetIndex = pages[safe: currentPageIndex].flatMap {
                ReaderPaginator.pageIndex(preserving: $0, in: newPages)
            } ?? preservedPageIndex(
                in: newPages,
                meta: newMeta,
                oldChapterIndex: oldChapterIndex,
                oldPageInChapter: oldPageInChapter
            )
        } else {
            // ★ 优先用 centerChapter（跳转目标），否则用 oldChapterIndex
            let targetChapter = centerChapter ?? oldChapterIndex
            if let firstPageOfChapter = newMeta[targetChapter]?.start {
                targetIndex = firstPageOfChapter
            } else {
                targetIndex = 0
            }
        }

        // ★ 回翻占位页加载完成：直接跳到该章节最后一页（在此处一起处理，避免 await 后闪烁）
        var pendingJumpConsumed = false
        if let pendingChapter = pendingJumpToLastPageChapter,
           let meta = newMeta[pendingChapter] {
            pendingJumpToLastPageChapter = nil
            targetIndex = meta.end
            pendingJumpConsumed = true
            Logger.debug("回翻加载完成，跳到章节 \(pendingChapter) 最后一页: \(meta.end)", module: .reader)
        }
        
        // ★ 初始加载恢复章内页码：与 pages/currentPageIndex 原子设置，避免中间态闪到第一页
        if let savedPage = savedPageInChapter, savedPage > 0 {
            let targetChapter = centerChapter ?? oldChapterIndex
            if let exactIndex = newPages.firstIndex(where: {
                $0.chapterIndex == targetChapter && $0.pageIndex == savedPage
            }) {
                targetIndex = exactIndex
                Logger.debug("buildPages 内恢复章内页码: \(savedPage)", module: .reader)
            } else if let meta = newMeta[targetChapter] {
                let clampedPage = min(savedPage, meta.count - 1)
                targetIndex = meta.start + clampedPage
            }
        } else if let savedChapterProgress,
                  savedChapterProgress.isFinite,
                  let targetMeta = newMeta[centerChapter ?? oldChapterIndex] {
            let clampedProgress = min(max(savedChapterProgress, 0), 1)
            let targetPageInChapter = min(
                targetMeta.count - 1,
                max(0, Int((clampedProgress * Double(targetMeta.count)).rounded(.down)))
            )
            targetIndex = targetMeta.start + targetPageInChapter
            Logger.debug(
                "buildPages 用章内比例恢复页码: progress=\(String(format: "%.3f", clampedProgress)) page=\(targetPageInChapter)/\(targetMeta.count)",
                module: .reader
            )
        }

        Logger.debug("[ReaderPagination] build result targetIndex=\(targetIndex) count=\(newPages.count) target=ch\(newPages[safe: targetIndex]?.chapterIndex ?? -1)p\(newPages[safe: targetIndex]?.pageIndex ?? -1)", module: .reader)

        let reason: ChapterStateStore.PageCommitReason = (centerChapter != nil || savedPageInChapter != nil || pendingJumpConsumed) ? .jump : .refresh
        if pendingJumpConsumed {
            armAutoLoadSuppression(for: targetIndex, reason: "buildPages.pendingJump")
        }
        let placeholderSuppressionArmed = armProgrammaticPlaceholderSuppressionIfNeeded(
            targetIndex: targetIndex,
            in: newPages,
            reason: "buildPages"
        )
        let committed = chapterStore.commitPages(
            newPages: newPages,
            targetIndex: targetIndex,
            newMeta: newMeta,
            oldChapterIndex: oldChapterIndex,
            reason: reason
        )
        #if DEBUG
        TTSHighlightDiagnostics.logPaginationCommit(
            source: "remote.buildPages",
            applied: committed,
            revision: chapterStore.renderSnapshotRevision,
            currentPageIndex: committed ? currentPageIndex : targetIndex,
            pages: committed ? pages : newPages,
            publishedAnchor: activeReadAloudAnchor
        )
        #endif
        if !committed {
            if pendingJumpConsumed || placeholderSuppressionArmed {
                clearAutoLoadSuppression(reason: "buildPages.commitSkipped")
            }
            os_signpost(.end, log: readerSignpostLog, name: "buildPages", signpostID: buildSignpostID, "skip-drop")
            return
        }
        if paginationFailure != nil { loadError = nil }
        paginationFailure = nil
        paginationNeedsForegroundRetry = false
        syncChapterLoadingIndicatorWithVisiblePage()
        os_signpost(.end, log: readerSignpostLog, name: "buildPages", signpostID: buildSignpostID, "pages=%d target=%d", pages.count, targetIndex)
    }

    func handlePaginationFailure(_ error: Error, notify: Bool = true) {
        guard !Task.isCancelled, !(error is CancellationError) else { return }
        let message = error.localizedDescription
        if notify, isRenderRebuildPending || settings.needsRepagination {
            paginationFailure = message
        }
        if let error = error as? ReaderPaginationError,
           error == .titleNotMeasured, UIApplication.shared.applicationState != .active {
            paginationNeedsForegroundRetry = true
            return
        }
        Logger.error("[ReaderPagination] failed: \(message)", module: .reader)
        guard notify else { return }
        if pages.allSatisfy({ $0.isLoadingPlaceholder || $0.isErrorPlaceholder }) {
            paginationFailure = message
            loadError = message
        } else {
            AppErrorPresenter.shared.error(message)
        }
    }

    private func paginateChapterForBuild(
        content: String,
        chapterIndex: Int,
        chapterTitle: String,
        comments: [ParagraphComment]?,
        paginationRevision: UInt64
    ) async throws -> (Int, [PageData]) {
        guard !Task.isCancelled, settings.paginationRevision == paginationRevision else {
            throw CancellationError()
        }
        return (chapterIndex, try await paginateContent(content: content, chapterIndex: chapterIndex, chapterTitle: chapterTitle, comments: comments))
    }

    private func chapterPages(_ pages: [PageData], match state: ChapterLoadState) -> Bool {
        switch state {
        case .loading:
            return pages.contains { $0.isLoadingPlaceholder }
        case .failed:
            return pages.contains { $0.isErrorPlaceholder }
        case .loaded:
            return !pages.isEmpty
                && pages.allSatisfy { !$0.isLoadingPlaceholder && !$0.isErrorPlaceholder }
        }
    }
    
    /// 仅合并已分页的章节到总页面列表
    func mergePages(preservePosition: Bool = false, centerChapter: Int? = nil) async {
        // ★ 使用实际页面的 chapterIndex 而非 currentChapterIndex，
        //   后台朗读时 SwiftUI onChange 不触发，currentChapterIndex 可能滞后。
        let oldChapterIndex: Int
        let oldPageInChapter: Int
        if let page = pages[safe: currentPageIndex] {
            oldChapterIndex = page.chapterIndex
            oldPageInChapter = page.pageIndex
        } else {
            oldChapterIndex = currentChapterIndex
            oldPageInChapter = 0
        }
        
        // 只取当前章节周围的连续区间，避免跳过未加载的章节
        // ★ centerChapter 优先：跳转时以目标章节为中心
        let rangeCenter = centerChapter ?? oldChapterIndex
        let contiguous = pageWindow(around: rangeCenter)
        var newPages: [PageData] = []
        for chapterIndex in contiguous {
            if let pages = chapterPages[chapterIndex] {
                newPages.append(contentsOf: pages)
            }
        }
        
        let newMeta = ReaderPaginator.buildChapterPageMeta(from: newPages)

        // ★ mergePages 也需要取消保护，防止被取消的 Task 覆盖新 Task 的状态
        guard !Task.isCancelled else {
            Logger.debug("mergePages 被取消，跳过状态更新", module: .reader)
            return
        }

        var targetIndex: Int
        if preservePosition {
            targetIndex = preservedPageIndex(
                in: newPages,
                meta: newMeta,
                oldChapterIndex: oldChapterIndex,
                oldPageInChapter: oldPageInChapter
            )
        } else {
            if let firstPageOfChapter = newMeta[oldChapterIndex]?.start {
                targetIndex = firstPageOfChapter
            } else {
                targetIndex = 0
            }
        }

        var pendingJumpConsumed = false
        if let pendingChapter = pendingJumpToLastPageChapter,
           let meta = newMeta[pendingChapter] {
            pendingJumpToLastPageChapter = nil
            targetIndex = meta.end
            pendingJumpConsumed = true
        }

        // ★ 防御：与 buildPages 同样的保护，避免把 pages 替换成不含当前章节的版本导致闪白。
        //   若是主动跳转（centerChapter 非 nil 或消费了 pendingJump），跳到新章节是合法行为，跳过防御。
        let reason: ChapterStateStore.PageCommitReason = (centerChapter != nil || pendingJumpConsumed) ? .jump : .refresh
        if pendingJumpConsumed {
            armAutoLoadSuppression(for: targetIndex, reason: "mergePages.pendingJump")
        }
        let placeholderSuppressionArmed = armProgrammaticPlaceholderSuppressionIfNeeded(
            targetIndex: targetIndex,
            in: newPages,
            reason: "mergePages"
        )
        let committed = chapterStore.commitPages(
            newPages: newPages,
            targetIndex: targetIndex,
            newMeta: newMeta,
            oldChapterIndex: oldChapterIndex,
            reason: reason
        )
        #if DEBUG
        TTSHighlightDiagnostics.logPaginationCommit(
            source: "remote.mergePages",
            applied: committed,
            revision: chapterStore.renderSnapshotRevision,
            currentPageIndex: committed ? currentPageIndex : targetIndex,
            pages: committed ? pages : newPages,
            publishedAnchor: activeReadAloudAnchor
        )
        #endif
        if !committed, pendingJumpConsumed || placeholderSuppressionArmed {
            clearAutoLoadSuppression(reason: "mergePages.commitSkipped")
        }
        syncChapterLoadingIndicatorWithVisiblePage()
    }

    @discardableResult
    private func armProgrammaticPlaceholderSuppressionIfNeeded(
        targetIndex: Int,
        in newPages: [PageData],
        reason: String
    ) -> Bool {
        guard let targetPage = newPages[safe: targetIndex],
              targetPage.isLoadingPlaceholder else {
            return false
        }

        armAutoLoadSuppression(for: targetIndex, reason: "\(reason).programmaticPlaceholder")
        return true
    }

    private func preservedPageIndex(
        in newPages: [PageData],
        meta: [Int: (start: Int, end: Int, count: Int)],
        oldChapterIndex: Int,
        oldPageInChapter: Int
    ) -> Int {
        guard !newPages.isEmpty else { return 0 }

        if let exactIndex = newPages.firstIndex(where: {
            $0.chapterIndex == oldChapterIndex && $0.pageIndex == oldPageInChapter
        }) {
            return exactIndex
        }

        if let range = meta[oldChapterIndex] {
            let clampedPageInChapter = min(max(oldPageInChapter, 0), max(range.count - 1, 0))
            return min(range.start + clampedPageInChapter, range.end)
        }

        return min(max(currentPageIndex, 0), newPages.count - 1)
    }
    
    // MARK: - 连续区间辅助

    /// 只发布连续可用的页面，尚未分页的章节在两端各占一页。
    private func pageWindow(around centerIndex: Int) -> ClosedRange<Int> {
        guard !chapters.isEmpty else { return centerIndex...centerIndex }
        let clampedCenter = min(max(centerIndex, 0), chapters.count - 1)
        var start = clampedCenter
        var end = clampedCenter

        while start > 0 && chapterPages[start - 1] != nil { start -= 1 }
        while end < chapters.count - 1 && chapterPages[end + 1] != nil { end += 1 }

        if start > 0, chapterPages[start]?.first?.isLoadingPlaceholder != true {
            start -= 1
            installBoundaryPage(for: start)
        }
        if end < chapters.count - 1, chapterPages[end]?.first?.isLoadingPlaceholder != true {
            end += 1
            installBoundaryPage(for: end)
        }
        return start...end
    }

    private func installBoundaryPage(for chapterIndex: Int) {
        let title = chapters[chapterIndex].name
        switch chapterContents[chapterIndex] {
        case .loaded:
            chapterStore.installLoadingPlaceholder(chapterIndex: chapterIndex, title: title)
        case .failed(let displayText):
            chapterStore.markFailed(chapterIndex: chapterIndex, errorText: displayText, chapterTitle: title)
        default:
            chapterStore.markLoading(chapterIndex: chapterIndex, title: title, installPlaceholderPage: true)
        }
    }

    /// 同一轮事件中的设置变更合并为一次重分页。
    func requestRebuild(resyncSpeech: Bool = false) {
        if settings.pageMode == .verticalScroll {
            noteWebViewSettingsChanged()
            Logger.debug("[ReaderRebuild] WebView vertical settings refresh", module: .reader)
            return
        }

        Logger.debug(
            "[ReaderRebuild] request full resync=\(resyncSpeech ? 1 : 0) pendingTask=\(pendingRebuildTask == nil ? 0 : 1) snapshot=\(debugRenderSnapshot())",
            module: .reader
        )
        isRenderRebuildPending = true
        pendingFullRebuildRequested = true
        if resyncSpeech { pendingRebuildResyncSpeech = true }
        pendingRebuildTask?.cancel()
        pendingRebuildTask = Task { @MainActor [weak self] in
            await Task.yield()
            guard !Task.isCancelled, let self else { return }
            self.pendingRebuildTask = nil
            await self.processPendingRebuildsIfNeeded()
        }
    }

    func rebuildPages(resyncSpeech: Bool = false) async {
        if settings.pageMode == .verticalScroll {
            noteWebViewSettingsChanged()
            return
        }

        isRenderRebuildPending = true
        pendingRebuildTask?.cancel()
        pendingRebuildTask = nil
        pendingFullRebuildRequested = true
        if resyncSpeech { pendingRebuildResyncSpeech = true }
        await processPendingRebuildsIfNeeded()
    }

    func rebuildPagedModeAtCurrentChapterStart() async {
        guard settings.pageMode != .verticalScroll else {
            noteWebViewSettingsChanged()
            return
        }
        guard !chapters.isEmpty else { return }

        // 切换模式时，只跳转到当前章节首页，不使用滚动进度
        let targetChapter = min(max(currentChapterIndex, 0), chapters.count - 1)

        pendingRebuildTask?.cancel()
        pendingRebuildTask = nil
        pendingFullRebuildRequested = false
        pendingRebuildDrainAfterBuild = false
        pendingRebuildResyncSpeech = false
        preloadTask?.cancel()
        isPreloading = false

        currentChapterIndex = targetChapter
        currentPageIndex = 0
        pages = []
        chapterPageMeta = [:]

        isRenderRebuildPending = true
        if chapterContents[targetChapter]?.isLoaded != true,
           chapterContents[targetChapter]?.isError != true {
            await loadChapterContent(targetChapter)
        }
        guard !Task.isCancelled else {
            isRenderRebuildPending = false
            return
        }

        ReaderLayoutCalculator.invalidateCache()
        chapterStore.invalidateAllPages()
        isBuildingPages = true
        await buildPages(centerChapter: targetChapter)
        await finishExternalPageBuildAndDrainPendingRebuilds(reason: "pageMode.switchToPaged")
        isRenderRebuildPending = false
        renderCommitVersion &+= 1
    }

    private func processPendingRebuildsIfNeeded() async {
        guard !isBuildingPages else {
            pendingRebuildDrainAfterBuild = true
            Logger.debug("[ReaderRebuild] skip process while building snapshot=\(debugRenderSnapshot())", module: .reader)
            return
        }
        pendingRebuildDrainAfterBuild = false

        Logger.debug(
            "[ReaderRebuild] process start full=\(pendingFullRebuildRequested ? 1 : 0) resync=\(pendingRebuildResyncSpeech ? 1 : 0) snapshot=\(debugRenderSnapshot())",
            module: .reader
        )

        var shouldResyncSpeech = false
        while pendingFullRebuildRequested {
            pendingRebuildDrainAfterBuild = false
            shouldResyncSpeech = shouldResyncSpeech || (pendingRebuildResyncSpeech && isAnySpeaking)
            pendingFullRebuildRequested = false
            pendingRebuildResyncSpeech = false
            await performFullRebuild()
        }
        pendingRebuildDrainAfterBuild = false
        isRenderRebuildPending = false
        renderCommitVersion &+= 1
        if shouldResyncSpeech {
            readAloudCoordinator.rebuildQueuePreservingLocation(owner: self)
        } else {
            await readAloudCoordinator.paginationDidChange(owner: self)
        }
    }

    func finishExternalPageBuildAndDrainPendingRebuilds(reason: String) async {
        isBuildingPages = false
        guard pendingRebuildDrainAfterBuild || pendingFullRebuildRequested else { return }
        Logger.debug("[ReaderRebuild] drain after external build reason=\(reason) snapshot=\(debugRenderSnapshot())", module: .reader)
        await processPendingRebuildsIfNeeded()
    }

    private func performFullRebuild() async {
        let signpostID = OSSignpostID(log: readerSignpostLog)
        os_signpost(.begin, log: readerSignpostLog, name: "rebuildPages", signpostID: signpostID)
        Logger.debug(
            "[ReaderRebuild] full start snapshot=\(debugRenderSnapshot())",
            module: .reader
        )
        isBuildingPages = true
        // ★ 取消正在运行的预加载任务，避免与 buildPages 同时操作 chapterPages/pages
        preloadTask?.cancel()
        isPreloading = false
        ReaderLayoutCalculator.invalidateCache()
        chapterStore.invalidateAllPages()
        // ★ 不提前清空 chapterPageMeta：buildPages 结束时会原子替换，
        //   在 await 期间保留旧值可防止工具栏进度条短暂闪烁（count 默认为 1 导致 slider 消失）。
        await buildPages(preservePosition: true)
        isBuildingPages = false
        Logger.debug("[ReaderRebuild] full done snapshot=\(debugRenderSnapshot())", module: .reader)
        os_signpost(.end, log: readerSignpostLog, name: "rebuildPages", signpostID: signpostID)
    }

    /// 获取内容区域尺寸（使用实际屏幕尺寸，与渲染保持一致）
    func getContentAreaSize(isFirstPage: Bool, chapterTitle: String = "") throws -> CGSize {
        return try settings.getContentAreaSize(isFirstPage: isFirstPage, chapterTitle: chapterTitle)
    }
    
    /// 获取字体
    func getFont() -> UIFont {
        return settings.uiFont
    }
    
    /// 使用与卷页容器一致的尺寸进行 WebView 分页
    func paginateContent(
        content: String,
        chapterIndex: Int,
        chapterTitle: String,
        comments: [ParagraphComment]? = nil
    ) async throws -> [PageData] {
        try await ReaderLayoutCalculator.waitForWindowMetrics()
        try Task.checkCancellation()
        let chapter = chapters[safe: chapterIndex]
        let resolvedBaseUrl: String? = {
            let fallbackBase = chapter?.baseUrl ?? book.tocUrl ?? book.bookUrl
            guard let rawChUrl = chapter?.url.trimmingCharacters(in: .whitespacesAndNewlines), !rawChUrl.isEmpty else {
                return fallbackBase
            }
            let lower = rawChUrl.lowercased()
            if lower.hasPrefix("http://") || lower.hasPrefix("https://") { return rawChUrl }
            if let base = URL(string: fallbackBase), let abs = URL(string: rawChUrl, relativeTo: base)?.absoluteURL.absoluteString {
                return abs
            }
            return rawChUrl
        }()
        let imageContext = ReaderInlineImageContext(
            sourceUrl: book.bookSourceUrl,
            baseUrl: resolvedBaseUrl,
            defaultStyle: currentBookSource?.content?.imageStyle,
            book: book,
            chapter: chapter
        )
        return try await WebPageCurlPaginator.shared.paginate(
            content: content, chapterIndex: chapterIndex, chapterTitle: chapterTitle,
            settings: settings, screenBounds: effectiveDoublePagePaginationBounds(),
            imageContext: imageContext, comments: comments ?? [],
            isVolume: chapters[safe: chapterIndex]?.isVolume == true
        )
    }
}
