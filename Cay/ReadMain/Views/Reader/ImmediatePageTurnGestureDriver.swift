import Foundation

nonisolated struct ImmediatePageTurnGestureDriver: Sendable {
    nonisolated struct Configuration: Equatable, Sendable {
        var activationWidthRatio = 0.06
        var minimumActivationDistance = 18.0
        var maximumActivationDistance = 32.0
        var flickVelocityThreshold = 500.0
        var flickMinimumDistance = 8.0

        static let `default` = Configuration()
    }

    private var isTracking = false
    private let configuration: Configuration

    init(configuration: Configuration = .default) {
        self.configuration = configuration
    }

    mutating func begin() -> Bool {
        guard !isTracking else { return false }
        isTracking = true
        return true
    }

    mutating func end(
        translation: Double,
        velocity: Double,
        width: Double
    ) -> ReaderPageTurnDirection? {
        guard isTracking, width > 0 else {
            cancel()
            return nil
        }
        isTracking = false

        if abs(velocity) > configuration.flickVelocityThreshold,
           abs(translation) > configuration.flickMinimumDistance {
            return direction(for: velocity)
        }
        guard abs(translation) >= activationDistance(for: width) else { return nil }
        return direction(for: translation)
    }

    mutating func cancel() {
        isTracking = false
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
}
