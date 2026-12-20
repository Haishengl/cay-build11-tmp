import Foundation
import SwiftUI
import UIKit
import AVFoundation
import MediaPlayer
import Network
import LocalAuthentication
import UniformTypeIdentifiers



nonisolated enum RuntimeConfig {
    
    nonisolated(unsafe) static var timeout: Double = 20
    
    nonisolated(unsafe) static var wifiOnly: Bool = false
    
    
    nonisolated(unsafe) static var maxResponseBytes: Int = 32 * 1024 * 1024

    nonisolated(unsafe) static var userAgent: String = ""

    nonisolated(unsafe) static var readAloudPreload: Int = 3
}



nonisolated final class NetworkMonitor: @unchecked Sendable {
    nonisolated(unsafe) static let shared = NetworkMonitor()

    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "cay.network.monitor")
    private(set) var isWiFi = true
    private(set) var isOnline = true

    private init() {
        monitor.pathUpdateHandler = { [weak self] path in
            self?.isWiFi = path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet)
            self?.isOnline = path.status == .satisfied
        }
        monitor.start(queue: queue)
    }

    
    var allowed: Bool {
        guard RuntimeConfig.wifiOnly else { return true }
        return isWiFi
    }
}





nonisolated enum Haptics {
    nonisolated(unsafe) static var enabled = false

    static func impact(_ style: UIImpactFeedbackGenerator.FeedbackStyle = .light) {
        guard enabled else { return }
        let generator = UIImpactFeedbackGenerator(style: style)
        generator.prepare()
        generator.impactOccurred(intensity: 0.7)
    }

    static func selection() {
        guard enabled else { return }
        UISelectionFeedbackGenerator().selectionChanged()
    }

    static func success() {
        guard enabled else { return }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }
}





nonisolated final class VolumeKeyMonitor: @unchecked Sendable {
    private var observer: NSObjectProtocol?
    private let session = AVAudioSession.sharedInstance()
    private var lastVolume: Float = 0.5
    private var resetting = false
    private var volumeView: MPVolumeView?

    var onPrevious: (() -> Void)?
    var onNext: (() -> Void)?

    func start() {
        guard observer == nil else { return }
        try? session.setActive(true)
        lastVolume = session.outputVolume

        observer = NotificationCenter.default.addObserver(
            forName: NSNotification.Name("AVSystemController_SystemVolumeDidChangeNotification"),
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let self else { return }
            guard let reason = note.userInfo?["AVSystemController_AudioVolumeChangeReasonNotificationParameter"] as? String,
                  reason == "ExplicitVolumeChange" else { return }
            let volume = (note.userInfo?["AVSystemController_AudioVolumeNotificationParameter"] as? Float)
                ?? self.session.outputVolume
            guard !self.resetting else { return }
            if volume > self.lastVolume + 0.001 {
                self.onPrevious?()
            } else if volume < self.lastVolume - 0.001 {
                self.onNext?()
            }
            self.lastVolume = volume
            self.resetVolume()
        }
    }

    func stop() {
        
        
        onPrevious = nil
        onNext = nil
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        volumeView?.removeFromSuperview()
        volumeView = nil
    }

    
    private func resetVolume() {
        guard let window = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first?.keyWindow ?? UIApplication.shared.windows.first else { return }
        if volumeView == nil {
            let view = MPVolumeView(frame: CGRect(x: -2000, y: -2000, width: 1, height: 1))
            view.alpha = 0.01
            window.addSubview(view)
            volumeView = view
        }
        guard let slider = volumeView?.subviews.compactMap({ $0 as? UISlider }).first else { return }
        resetting = true
        slider.value = 0.5
        lastVolume = 0.5
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            self?.resetting = false
        }
    }
}



@MainActor
enum IdleTimer {
    static func setDisabled(_ disabled: Bool) {
        UIApplication.shared.isIdleTimerDisabled = disabled
    }
}


