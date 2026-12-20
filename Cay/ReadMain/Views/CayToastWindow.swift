import SwiftUI
import UIKit

@MainActor
final class CayToastWindowController {
    static let shared = CayToastWindowController()

    private var window: UIWindow?
    private var host: UIHostingController<AnyView>?
    private var observesActivation = false

    func install() {
        guard window == nil else { return }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        // 冷启动首帧 onAppear 时 scene 常为 foregroundInactive(raw=1)，
        // 若死等 foregroundActive 就永远装不上，所有 toast 静默丢失。
        // 优先取活跃 scene，没有就取任意一个并用激活通知兜底。
        let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first
        guard let scene else {
            observeActivationIfNeeded()
            return
        }

        let toastWindow = UIWindow(windowScene: scene)
        toastWindow.frame = scene.coordinateSpace.bounds
        toastWindow.windowLevel = UIWindow.Level(rawValue: UIWindow.Level.alert.rawValue - 1)
        toastWindow.backgroundColor = .clear
        toastWindow.isUserInteractionEnabled = false

        let root = AnyView(
            GlobalToastOverlay()
                .environment(AppErrorPresenter.shared)
        )
        let toastHost = UIHostingController(rootView: root)
        toastHost.view.backgroundColor = .clear
        toastHost.view.isUserInteractionEnabled = false

        toastWindow.rootViewController = toastHost
        toastWindow.isHidden = false

        window = toastWindow
        host = toastHost
    }

    /// 极少数情况下 onAppear 时连 scene 都拿不到，注册激活通知在真正前台时补装。
    private func observeActivationIfNeeded() {
        guard !observesActivation else { return }
        observesActivation = true
        NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.install() }
        }
    }
}
