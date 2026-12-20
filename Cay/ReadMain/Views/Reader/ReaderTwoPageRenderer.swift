import UIKit

@MainActor
protocol ReaderPageSettlementAnimating {
    func animate(
        duration: TimeInterval,
        animations: @escaping () -> Void,
        completion: @escaping () -> Void
    )
}

@MainActor
struct UIKitReaderPageSettlementAnimator: ReaderPageSettlementAnimating {
    func animate(
        duration: TimeInterval,
        animations: @escaping () -> Void,
        completion: @escaping () -> Void
    ) {
        UIView.animate(
            withDuration: duration,
            delay: 0,
            options: [.curveEaseOut, .allowUserInteraction, .beginFromCurrentState],
            animations: animations
        ) { _ in
            completion()
        }
    }
}

nonisolated struct PageTransitionSettlementTiming: Equatable, Sendable {
    static let nominalDuration = 0.28
    private static let fastestFullTurnDuration = 0.08

    let duration: TimeInterval

    init(
        progress: Double,
        completes: Bool,
        direction: ReaderPageTurnDirection,
        velocity: Double,
        width: Double
    ) {
        let progress = min(1, max(0, progress))
        let targetProgress = completes ? 1.0 : 0.0
        let remainingProgress = abs(targetProgress - progress)
        let nominalProgressPerSecond = 1 / Self.nominalDuration

        let progressVelocity: Double
        if width > 0 {
            progressVelocity = direction == .next
                ? -velocity / width
                : velocity / width
        } else {
            progressVelocity = 0
        }

        let targetSign = targetProgress >= progress ? 1.0 : -1.0
        let velocityTowardTarget = max(0, progressVelocity * targetSign)
        let settlingSpeed = min(nominalProgressPerSecond + velocityTowardTarget, 1 / Self.fastestFullTurnDuration)
        duration = remainingProgress / settlingSpeed
    }
}

@MainActor
final class ReaderTwoPageRenderer {
    private final class PageSlot {
        let container = UIView()
        var viewController: UIViewController?
    }

    private var transitionStyle: PageTransitionStyle
    private let settlementAnimator: any ReaderPageSettlementAnimating
    private let firstSlot = PageSlot()
    private let secondSlot = PageSlot()
    private let dimmingOverlay = UIView()

    private weak var hostViewController: UIViewController?
    private var currentSlot: PageSlot
    private var incomingSlot: PageSlot
    private var animationGeneration = 0

    private var direction: ReaderPageTurnDirection?
    private(set) var progress = 0.0

    var currentViewController: UIViewController? {
        currentSlot.viewController
    }

    var incomingViewController: UIViewController? {
        incomingSlot.viewController
    }

    init(
        transitionStyle: PageTransitionStyle,
        settlementAnimator: any ReaderPageSettlementAnimating =
            UIKitReaderPageSettlementAnimator()
    ) {
        self.transitionStyle = transitionStyle
        self.settlementAnimator = settlementAnimator
        currentSlot = firstSlot
        incomingSlot = secondSlot
    }

    func install(in hostViewController: UIViewController) {
        guard self.hostViewController == nil else { return }
        self.hostViewController = hostViewController

        for slot in [firstSlot, secondSlot] {
            slot.container.frame = hostViewController.view.bounds
            slot.container.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            slot.container.clipsToBounds = true
            hostViewController.view.addSubview(slot.container)
        }

        dimmingOverlay.frame = hostViewController.view.bounds
        dimmingOverlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        dimmingOverlay.backgroundColor = .black
        dimmingOverlay.alpha = 0
        dimmingOverlay.isUserInteractionEnabled = false
        hostViewController.view.addSubview(dimmingOverlay)

        resetVisuals()
    }

    func updateTransitionStyle(_ style: PageTransitionStyle) {
        guard style != transitionStyle else { return }
        invalidateTransition()
        transitionStyle = style
    }

    func setCurrentViewController(_ viewController: UIViewController) {
        invalidateTransition()
        replaceViewController(in: currentSlot, with: viewController)
        currentSlot.container.isHidden = false
        resetVisuals()
    }

    func prepare(
        direction: ReaderPageTurnDirection,
        incomingViewController: UIViewController
    ) {
        stopAnimation()
        self.direction = direction
        progress = 0
        replaceViewController(in: incomingSlot, with: incomingViewController)
        incomingSlot.container.isHidden = false
        applyLayerOrder(transitionStyle.layerOrder(for: direction))
        applyVisualState(
            transitionStyle.visualState(direction: direction, progress: 0)
        )
    }

    func render(progress: Double) {
        guard let direction else { return }
        self.progress = min(1, max(0, progress))
        applyVisualState(
            transitionStyle.visualState(
                direction: direction,
                progress: self.progress
            )
        )
    }

    func animateSettlement(
        completes: Bool,
        velocity: CGFloat,
        maximumDuration: TimeInterval? = nil,
        completion: @escaping () -> Void
    ) {
        guard let direction else {
            completion()
            return
        }

        stopAnimation()
        animationGeneration &+= 1
        let generation = animationGeneration
        let timing = PageTransitionSettlementTiming(
            progress: progress,
            completes: completes,
            direction: direction,
            velocity: Double(velocity),
            width: Double(axisLength)
        )
        let targetProgress = completes ? 1.0 : 0.0

        guard timing.duration > 0 else {
            render(progress: targetProgress)
            completion()
            return
        }

        let duration = min(timing.duration, maximumDuration ?? .infinity)
        settlementAnimator.animate(duration: duration) { [weak self] in
            self?.render(progress: targetProgress)
        } completion: { [weak self] in
            guard let self, self.animationGeneration == generation else { return }
            completion()
        }
    }

    @discardableResult
    func finishSettlement(committed: Bool) -> Bool {
        stopAnimation()

        guard committed, incomingSlot.viewController != nil else {
            removeViewController(from: incomingSlot)
            direction = nil
            progress = 0
            resetVisuals()
            return false
        }

        removeViewController(from: currentSlot)
        swap(&currentSlot, &incomingSlot)
        direction = nil
        progress = 0
        resetVisuals()
        return true
    }

    func invalidateTransition() {
        stopAnimation()
        removeViewController(from: incomingSlot)
        direction = nil
        progress = 0
        resetVisuals()
    }

    func clear() {
        stopAnimation()
        removeViewController(from: currentSlot)
        removeViewController(from: incomingSlot)
        direction = nil
        progress = 0
        resetVisuals()
    }

    private func replaceViewController(
        in slot: PageSlot,
        with viewController: UIViewController
    ) {
        guard let hostViewController else { return }
        if slot.viewController !== viewController {
            removeViewController(from: slot)
        }

        detach(viewController)
        hostViewController.addChild(viewController)
        viewController.view.frame = slot.container.bounds
        viewController.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        slot.container.addSubview(viewController.view)
        viewController.didMove(toParent: hostViewController)
        slot.viewController = viewController
    }

    private func removeViewController(from slot: PageSlot) {
        guard let viewController = slot.viewController else { return }
        detach(viewController)
        slot.viewController = nil
    }

    private func detach(_ viewController: UIViewController) {
        guard viewController.parent != nil else {
            viewController.view.removeFromSuperview()
            return
        }
        viewController.willMove(toParent: nil)
        viewController.view.removeFromSuperview()
        viewController.removeFromParent()
    }

    private func stopAnimation() {
        animationGeneration &+= 1
        firstSlot.container.layer.removeAllAnimations()
        secondSlot.container.layer.removeAllAnimations()
        dimmingOverlay.layer.removeAllAnimations()
    }

    private func resetVisuals() {
        for slot in [firstSlot, secondSlot] {
            slot.container.transform = .identity
            slot.container.layer.cornerRadius = 0
        }
        currentSlot.container.isHidden = currentSlot.viewController == nil
        incomingSlot.container.isHidden = true
        dimmingOverlay.alpha = 0

        guard let hostView = hostViewController?.view else { return }
        hostView.bringSubviewToFront(currentSlot.container)
        hostView.bringSubviewToFront(dimmingOverlay)
    }

    private func applyLayerOrder(_ order: PageTransitionLayerOrder) {
        guard let hostView = hostViewController?.view else { return }
        switch order {
        case .currentAboveDimming:
            hostView.bringSubviewToFront(incomingSlot.container)
            hostView.bringSubviewToFront(dimmingOverlay)
            hostView.bringSubviewToFront(currentSlot.container)
        case .incomingAboveDimming:
            hostView.bringSubviewToFront(currentSlot.container)
            hostView.bringSubviewToFront(dimmingOverlay)
            hostView.bringSubviewToFront(incomingSlot.container)
        case .incomingAboveCurrent:
            hostView.bringSubviewToFront(dimmingOverlay)
            hostView.bringSubviewToFront(currentSlot.container)
            hostView.bringSubviewToFront(incomingSlot.container)
        }
    }

    /// 翻页方向上的页面长度：横向滑动用宽度，上下滑动用高度
    private var axisLength: CGFloat {
        guard let bounds = hostViewController?.view.bounds else { return 0 }
        return transitionStyle.isVertical ? bounds.height : bounds.width
    }

    private func translation(_ offset: Double) -> CGAffineTransform {
        let distance = axisLength * CGFloat(offset)
        return transitionStyle.isVertical
            ? CGAffineTransform(translationX: 0, y: distance)
            : CGAffineTransform(translationX: distance, y: 0)
    }

    private func applyVisualState(_ state: PageTransitionVisualState) {
        currentSlot.container.transform = translation(state.currentOffset)
        incomingSlot.container.transform = translation(state.incomingOffset)
        dimmingOverlay.alpha = CGFloat(state.dimmingAlpha)
        currentSlot.container.layer.cornerRadius = state.roundsCurrentPage
            ? deviceCornerRadius
            : 0
        incomingSlot.container.layer.cornerRadius = state.roundsIncomingPage
            ? deviceCornerRadius
            : 0
    }

    private var deviceCornerRadius: CGFloat {
        guard let view = hostViewController?.view else { return 0 }
        if let windowRadius = view.window?.layer.cornerRadius, windowRadius > 0 {
            return windowRadius
        }
        let topInset = max(view.window?.safeAreaInsets.top ?? 0, view.safeAreaInsets.top)
        guard topInset > 20 else { return 0 }
        if view.traitCollection.userInterfaceIdiom == .pad {
            return min(max(topInset - 3, 18), 28)
        }
        return min(max(topInset - 3, 38), 56)
    }
}
