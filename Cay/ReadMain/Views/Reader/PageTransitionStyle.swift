import Foundation

extension ReadingSettings.PageMode {
    var flatTransitionStyle: PageTransitionStyle? {
        switch self {
        case .pageCurl, .verticalScroll: nil
        case .slide: .slide
        case .verticalSlide: .verticalSlide
        case .horizontalScroll: .horizontalScroll
        case .none: PageTransitionStyle.none
        }
    }

    // The flat animated modes share one pager surface.
    var pagedSurfaceIdentity: Self {
        switch self {
        case .slide, .verticalSlide, .horizontalScroll: .slide
        case .pageCurl, .verticalScroll, .none: self
        }
    }
}

nonisolated enum PageTransitionStyle: Equatable, Sendable {
    case slide
    /// 与 slide 相同的叠层滑动，只是沿纵轴：上滑下一页，下拉上一页
    case verticalSlide
    case horizontalScroll
    case none

    var isVertical: Bool {
        self == .verticalSlide
    }

    func layerOrder(for direction: ReaderPageTurnDirection) -> PageTransitionLayerOrder {
        switch self {
        case .slide, .verticalSlide:
            return direction == .next ? .currentAboveDimming : .incomingAboveDimming
        case .horizontalScroll, .none:
            return .incomingAboveCurrent
        }
    }

    func visualState(
        direction: ReaderPageTurnDirection,
        progress: Double
    ) -> PageTransitionVisualState {
        let progress = min(1, max(0, progress))

        switch self {
        case .slide, .verticalSlide:
            let parallaxRatio = 0.15
            let dimmingAlpha = 0.3
            if direction == .next {
                return PageTransitionVisualState(
                    currentOffset: -progress,
                    incomingOffset: -parallaxRatio * (1 - progress),
                    dimmingAlpha: dimmingAlpha * (1 - progress),
                    roundsCurrentPage: true,
                    roundsIncomingPage: false
                )
            }
            return PageTransitionVisualState(
                currentOffset: parallaxRatio * progress,
                incomingOffset: -(1 - progress),
                dimmingAlpha: dimmingAlpha * progress,
                roundsCurrentPage: false,
                roundsIncomingPage: true
            )

        case .horizontalScroll:
            let offset = direction == .next ? -progress : progress
            return PageTransitionVisualState(
                currentOffset: offset,
                incomingOffset: offset + (direction == .next ? 1 : -1),
                dimmingAlpha: 0,
                roundsCurrentPage: false,
                roundsIncomingPage: false
            )

        case .none:
            return .identity
        }
    }
}

nonisolated enum PageTransitionLayerOrder: Equatable, Sendable {
    case currentAboveDimming
    case incomingAboveDimming
    case incomingAboveCurrent
}

nonisolated struct PageTransitionVisualState: Equatable, Sendable {
    let currentOffset: Double
    let incomingOffset: Double
    let dimmingAlpha: Double
    let roundsCurrentPage: Bool
    let roundsIncomingPage: Bool

    static let identity = PageTransitionVisualState(
        currentOffset: 0,
        incomingOffset: 0,
        dimmingAlpha: 0,
        roundsCurrentPage: false,
        roundsIncomingPage: false
    )
}
