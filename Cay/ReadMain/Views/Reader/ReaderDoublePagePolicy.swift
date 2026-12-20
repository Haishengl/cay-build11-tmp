import UIKit

enum ReaderDoublePagePolicy {
    static let minimumContainerWidth: CGFloat = 700
    static let defaultGap: CGFloat = 0

    static func isSupportedDevice(
        userInterfaceIdiom: UIUserInterfaceIdiom = UIDevice.current.userInterfaceIdiom,
        horizontalSizeClass: UIUserInterfaceSizeClass? = nil
    ) -> Bool {
        guard userInterfaceIdiom != .phone else { return false }
        return userInterfaceIdiom == .pad || horizontalSizeClass == .regular
    }

    static func isEffective(
        mode: ReadingSettings.DoublePageMode,
        pageMode: ReadingSettings.PageMode,
        containerSize: CGSize,
        userInterfaceIdiom: UIUserInterfaceIdiom = UIDevice.current.userInterfaceIdiom,
        horizontalSizeClass: UIUserInterfaceSizeClass? = nil
    ) -> Bool {
        guard mode == .automatic else { return false }
        guard pageMode != .verticalScroll else { return false }
        guard containerSize.width >= minimumContainerWidth,
              containerSize.width > containerSize.height else {
            return false
        }

        return isSupportedDevice(
            userInterfaceIdiom: userInterfaceIdiom,
            horizontalSizeClass: horizontalSizeClass
        )
    }

    static func isEffective(
        settings: ReadingSettings,
        containerSize: CGSize,
        userInterfaceIdiom: UIUserInterfaceIdiom = UIDevice.current.userInterfaceIdiom,
        horizontalSizeClass: UIUserInterfaceSizeClass? = nil
    ) -> Bool {
        isEffective(
            mode: settings.doublePageMode,
            pageMode: settings.pageMode,
            containerSize: containerSize,
            userInterfaceIdiom: userInterfaceIdiom,
            horizontalSizeClass: horizontalSizeClass
        )
    }

    static func logicalPageBounds(
        for containerBounds: CGRect,
        mode: ReadingSettings.DoublePageMode,
        pageMode: ReadingSettings.PageMode,
        userInterfaceIdiom: UIUserInterfaceIdiom = UIDevice.current.userInterfaceIdiom,
        horizontalSizeClass: UIUserInterfaceSizeClass? = nil,
        gap: CGFloat = defaultGap
    ) -> CGRect {
        guard isEffective(
            mode: mode,
            pageMode: pageMode,
            containerSize: containerBounds.size,
            userInterfaceIdiom: userInterfaceIdiom,
            horizontalSizeClass: horizontalSizeClass
        ) else {
            return containerBounds
        }

        let pageWidth = max(1, floor((containerBounds.width - gap) / 2))
        return CGRect(
            origin: containerBounds.origin,
            size: CGSize(width: pageWidth, height: containerBounds.height)
        )
    }

    static func logicalPageBounds(
        for containerBounds: CGRect,
        settings: ReadingSettings,
        userInterfaceIdiom: UIUserInterfaceIdiom = UIDevice.current.userInterfaceIdiom,
        horizontalSizeClass: UIUserInterfaceSizeClass? = nil,
        gap: CGFloat = defaultGap
    ) -> CGRect {
        logicalPageBounds(
            for: containerBounds,
            mode: settings.doublePageMode,
            pageMode: settings.pageMode,
            userInterfaceIdiom: userInterfaceIdiom,
            horizontalSizeClass: horizontalSizeClass,
            gap: gap
        )
    }

    static func logicalPageBounds(
        for containerBounds: CGRect,
        renderBounds: CGRect,
        mode: ReadingSettings.DoublePageMode,
        pageMode: ReadingSettings.PageMode,
        userInterfaceIdiom: UIUserInterfaceIdiom = UIDevice.current.userInterfaceIdiom,
        horizontalSizeClass: UIUserInterfaceSizeClass? = nil,
        gap: CGFloat = defaultGap
    ) -> CGRect? {
        guard isEffective(
            mode: mode,
            pageMode: pageMode,
            containerSize: containerBounds.size,
            userInterfaceIdiom: userInterfaceIdiom,
            horizontalSizeClass: horizontalSizeClass
        ) else {
            return nil
        }

        let renderSize = renderSizeMatchingContainerOrientation(
            renderBounds.size,
            containerSize: containerBounds.size
        )
        let pageWidth = max(1, floor((renderSize.width - gap) / 2))
        let height = renderSize.height > 0 ? renderSize.height : containerBounds.height
        return CGRect(
            origin: containerBounds.origin,
            size: CGSize(width: pageWidth, height: height)
        )
    }

    static func logicalPageBounds(
        for containerBounds: CGRect,
        renderBounds: CGRect,
        settings: ReadingSettings,
        userInterfaceIdiom: UIUserInterfaceIdiom = UIDevice.current.userInterfaceIdiom,
        horizontalSizeClass: UIUserInterfaceSizeClass? = nil,
        gap: CGFloat = defaultGap
    ) -> CGRect? {
        logicalPageBounds(
            for: containerBounds,
            renderBounds: renderBounds,
            mode: settings.doublePageMode,
            pageMode: settings.pageMode,
            userInterfaceIdiom: userInterfaceIdiom,
            horizontalSizeClass: horizontalSizeClass,
            gap: gap
        )
    }

    static func renderSizeMatchingContainerOrientation(
        _ renderSize: CGSize,
        containerSize: CGSize
    ) -> CGSize {
        guard renderSize.width > 0, renderSize.height > 0 else {
            return containerSize
        }

        let renderIsLandscape = renderSize.width > renderSize.height
        let containerIsLandscape = containerSize.width > containerSize.height
        if renderIsLandscape != containerIsLandscape {
            return CGSize(width: renderSize.height, height: renderSize.width)
        }
        return renderSize
    }

    static func spreadStartIndex(for index: Int, pageCount: Int) -> Int {
        guard pageCount > 0 else { return 0 }
        let safeIndex = min(max(0, index), pageCount - 1)
        return safeIndex - safeIndex % 2
    }

    static func visiblePageIndices(for index: Int, pageCount: Int) -> [Int] {
        guard pageCount > 0 else { return [] }
        let start = spreadStartIndex(for: index, pageCount: pageCount)
        if start + 1 < pageCount {
            return [start, start + 1]
        }
        return [start]
    }

    static func targetIndex(
        currentIndex: Int,
        pageCount: Int,
        direction: ReaderPageTurnDirection
    ) -> Int? {
        guard pageCount > 0 else { return nil }
        let start = spreadStartIndex(for: currentIndex, pageCount: pageCount)
        switch direction {
        case .previous:
            let target = start - 2
            return target >= 0 ? target : nil
        case .next:
            let target = start + 2
            return target < pageCount ? target : nil
        }
    }
}
