import Foundation

nonisolated enum SlidePageTurnGestureUpdate: Equatable, Sendable {
    case none
    case began(direction: ReaderPageTurnDirection, progress: Double)
    case changed(direction: ReaderPageTurnDirection, progress: Double)
}

nonisolated enum SlidePageTurnGestureSettlement: Equatable, Sendable {
    case none
    case cancel(direction: ReaderPageTurnDirection)
    case complete(direction: ReaderPageTurnDirection)
}

nonisolated struct SlidePageTurnGestureDriver: Sendable {
    nonisolated struct Configuration: Equatable, Sendable {
        var activationWidthRatio = 0.06
        var minimumActivationDistance = 18.0
        var maximumActivationDistance = 32.0
        var completionProgress = 0.3
        var flickVelocityThreshold = 500.0
        var flickMinimumDistance = 8.0

        static let `default` = Configuration()
    }

    private nonisolated enum Phase: Equatable, Sendable {
        case idle
        case recognizing
        case dragging(ReaderPageTurnDirection)
    }

    private var phase: Phase = .idle
    private let configuration: Configuration

    init(configuration: Configuration = .default) {
        self.configuration = configuration
    }

    mutating func begin() -> Bool {
        guard case .idle = phase else { return false }
        phase = .recognizing
        return true
    }

    mutating func update(
        translation: Double,
        width: Double
    ) -> SlidePageTurnGestureUpdate {
        guard width > 0 else { return .none }

        switch phase {
        case .recognizing:
            guard abs(translation) >= activationDistance(for: width),
                  let direction = direction(for: translation) else {
                return .none
            }
            phase = .dragging(direction)
            return .began(
                direction: direction,
                progress: progress(
                    direction: direction,
                    translation: translation,
                    width: width
                )
            )

        case let .dragging(direction):
            return .changed(
                direction: direction,
                progress: progress(
                    direction: direction,
                    translation: translation,
                    width: width
                )
            )

        case .idle:
            return .none
        }
    }

    mutating func end(
        translation: Double,
        velocity: Double,
        width: Double
    ) -> SlidePageTurnGestureSettlement {
        guard width > 0 else { return cancel() }

        switch phase {
        case .recognizing:
            phase = .idle
            guard let direction = pendingDirection(
                translation: translation,
                velocity: velocity,
                width: width
            ) else {
                return .none
            }
            return .complete(direction: direction)

        case let .dragging(direction):
            phase = .idle
            let completes = progress(
                direction: direction,
                translation: translation,
                width: width
            ) > configuration.completionProgress
                || isCompletingFlick(direction: direction, velocity: velocity)
            return completes
                ? .complete(direction: direction)
                : .cancel(direction: direction)

        case .idle:
            return .none
        }
    }

    mutating func cancel() -> SlidePageTurnGestureSettlement {
        defer { phase = .idle }
        guard case let .dragging(direction) = phase else { return .none }
        return .cancel(direction: direction)
    }

    private func pendingDirection(
        translation: Double,
        velocity: Double,
        width: Double
    ) -> ReaderPageTurnDirection? {
        if abs(velocity) > configuration.flickVelocityThreshold,
           abs(translation) > configuration.flickMinimumDistance {
            return direction(for: velocity)
        }
        guard abs(translation) >= activationDistance(for: width) else { return nil }
        return direction(for: translation)
    }

    private func direction(for value: Double) -> ReaderPageTurnDirection? {
        if value < 0 { return .next }
        if value > 0 { return .previous }
        return nil
    }

    private func activationDistance(for width: Double) -> Double {
        min(
            max(width * configuration.activationWidthRatio, configuration.minimumActivationDistance),
            configuration.maximumActivationDistance
        )
    }

    private func progress(
        direction: ReaderPageTurnDirection,
        translation: Double,
        width: Double
    ) -> Double {
        let directionalDistance = direction == .next ? -translation : translation
        return min(1, max(0, directionalDistance / width))
    }

    private func isCompletingFlick(
        direction: ReaderPageTurnDirection,
        velocity: Double
    ) -> Bool {
        guard abs(velocity) > configuration.flickVelocityThreshold else { return false }
        return direction == .next ? velocity < 0 : velocity > 0
    }
}
