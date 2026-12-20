import Foundation

enum ReaderPageDebug {
    nonisolated private static let prefix = "[ReaderBlankTrace]"
    private static let displayOutputQueue = DispatchQueue(label: "reader.display.log", qos: .utility)

    nonisolated static func visibleTextLength(in text: String) -> Int {
        text.unicodeScalars.reduce(0) { count, scalar in
            if CharacterSet.whitespacesAndNewlines.contains(scalar)
                || scalar.value == 0x200B
                || scalar.value == 0xFFFC
                || scalar.value == 0xFEFF {
                return count
            }
            return count + 1
        }
    }

    nonisolated static func isBlankRenderable(_ page: PageData) -> Bool {
        visibleTextLength(in: page.content) == 0 && page.comments.isEmpty
    }

    nonisolated static func isSuspiciousBlank(_ page: PageData) -> Bool {
        isBlankRenderable(page) && !page.isLoadingPlaceholder && !page.isErrorPlaceholder
    }

    nonisolated static func pageSummary(_ page: PageData?) -> String {
        guard let page else { return "nil" }
        let visibleLength = visibleTextLength(in: page.content)
        return [
            "ch\(page.chapterIndex)p\(page.pageIndex)/\(page.chapterTotalPages)",
            "layout=\(page.layoutId)",
            "chars=\(page.content.count)",
            "visible=\(visibleLength)",
            "charCount=\(page.charCount)",
            "comments=\(page.comments.count)",
            "first=\(page.isFirstPageOfChapter ? 1 : 0)",
            "cont=\(page.continuesParagraphOnNextPage ? 1 : 0)",
            "L\(page.isLoadingPlaceholder ? 1 : 0)",
            "E\(page.isErrorPlaceholder ? 1 : 0)"
        ].joined(separator: " ")
    }

    nonisolated static func pagePreview(_ page: PageData?, maxLength: Int = 80) -> String {
        guard let page else { return "-" }
        let normalized = page.content
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
        guard !normalized.isEmpty else { return "<empty>" }
        if normalized.count <= maxLength { return normalized }
        return String(normalized.prefix(maxLength)) + "..."
    }

    nonisolated static func pagesSummary(_ pages: [PageData]) -> String {
        let suspicious = pages.filter(isSuspiciousBlank).count
        let loading = pages.filter(\.isLoadingPlaceholder).count
        let errors = pages.filter(\.isErrorPlaceholder).count
        return [
            "count=\(pages.count)",
            "blank=\(suspicious)",
            "loading=\(loading)",
            "error=\(errors)",
            "first=\(pageSummary(pages.first))",
            "last=\(pageSummary(pages.last))"
        ].joined(separator: " ")
    }

    nonisolated static func windowSummary(_ pages: [PageData], around index: Int, radius: Int = 2, indexOffset: Int = 0) -> String {
        guard !pages.isEmpty else { return "[]" }
        let safeIndex = min(max(0, index), pages.count - 1)
        let lower = max(0, safeIndex - radius)
        let upper = min(pages.count - 1, safeIndex + radius)
        return (lower...upper).map { idx in
            let page = pages[idx]
            let marker = idx == safeIndex ? "*" : ""
            return "\(marker)\(idx + indexOffset):ch\(page.chapterIndex)p\(page.pageIndex)[v\(visibleTextLength(in: page.content)) c\(page.content.count) L\(page.isLoadingPlaceholder ? 1 : 0) E\(page.isErrorPlaceholder ? 1 : 0)]"
        }.joined(separator: " | ")
    }

    static func logPageSet(event: String, pages: [PageData], targetIndex: Int? = nil, extra: @autoclosure () -> String = "") {
        #if DEBUG
        let blankLocations = pages.enumerated()
            .filter { isSuspiciousBlank($0.element) }
            .prefix(8)
            .map { "\($0.offset):ch\($0.element.chapterIndex)p\($0.element.pageIndex)" }
            .joined(separator: ",")
        let target = targetIndex.flatMap { idx -> PageData? in
            pages.indices.contains(idx) ? pages[idx] : nil
        }
        let extraText = extra()
        let message = [
            "\(prefix) event=\(event)",
            pagesSummary(pages),
            targetIndex.map { "target=\($0)" } ?? nil,
            target.map { "targetPage=\(pageSummary($0))" },
            blankLocations.isEmpty ? nil : "blankAt=\(blankLocations)",
            extraText.isEmpty ? nil : extraText
        ].compactMap { $0 }.joined(separator: " ")

        if !blankLocations.isEmpty {
            Logger.warning(message, module: .reader)
        } else {
            Logger.debug(message, module: .reader)
        }
        #endif
    }

    static func logDisplay(event: String, index: Int, pages: [PageData], enqueueOutput: Bool = false, extra: @autoclosure () -> String = "") {
        #if DEBUG
        let page = pages.indices.contains(index) ? pages[index] : nil
        let extraText = extra()
        let count = pages.count
        let safeIndex = min(max(0, index), max(0, count - 1))
        let lower = max(0, safeIndex - 2)
        let upper = min(count - 1, safeIndex + 2)
        // Capture at most five immutable pages, not the reader's entire chapter window.
        let window = count == 0 ? [] : Array(pages[lower...upper])
        if enqueueOutput {
            displayOutputQueue.async {
                writeDisplay(event: event, index: index, count: count, page: page,
                             window: window, lower: lower, extra: extraText)
            }
        } else {
            writeDisplay(event: event, index: index, count: count, page: page,
                         window: window, lower: lower, extra: extraText)
        }
        #endif
    }

    nonisolated private static func writeDisplay(event: String, index: Int, count: Int, page: PageData?, window: [PageData], lower: Int, extra: String) {
        #if DEBUG
        let message = [
            "\(prefix) event=\(event)",
            "index=\(index)",
            "count=\(count)",
            "page=\(pageSummary(page))",
            "window=\(windowSummary(window, around: index - lower, indexOffset: lower))",
            page.map { "preview=\"\(pagePreview($0))\"" },
            extra.isEmpty ? nil : extra
        ].compactMap { $0 }.joined(separator: " ")

        let warning = page.map(isSuspiciousBlank) ?? false
        if warning {
            Logger.warning(message, module: .reader)
        } else {
            Logger.debug(message, module: .reader)
        }
        #endif
    }

    static func logPage(event: String, page: PageData?, extra: @autoclosure () -> String = "") {
        #if DEBUG
        let extraText = extra()
        let message = [
            "\(prefix) event=\(event)",
            "page=\(pageSummary(page))",
            page.map { "preview=\"\(pagePreview($0))\"" },
            extraText.isEmpty ? nil : extraText
        ].compactMap { $0 }.joined(separator: " ")

        if let page, isSuspiciousBlank(page) {
            Logger.warning(message, module: .reader)
        } else {
            Logger.debug(message, module: .reader)
        }
        #endif
    }
}
