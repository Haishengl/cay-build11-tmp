import AVFoundation
import MediaPlayer
import UIKit

struct VolumeButtonPageTurnInterpreter {
    nonisolated static let defaultNoiseThreshold: Float = 0.0005

    var noiseThreshold: Float = Self.defaultNoiseThreshold

    nonisolated init(noiseThreshold: Float = Self.defaultNoiseThreshold) {
        self.noiseThreshold = noiseThreshold
    }

    nonisolated func direction(
        from oldVolume: Float,
        to newVolume: Float,
        isProgrammaticReset: Bool
    ) -> ReaderPageTurnDirection? {
        guard !isProgrammaticReset else { return nil }
        let delta = newVolume - oldVolume
        guard abs(delta) > noiseThreshold else { return nil }
        return delta > 0 ? .previous : .next
    }
}

@MainActor
final class VolumeButtonPageTurnMonitor {
    private enum Constants {
        static let neutralVolume: Float = 0.5
        static let neutralTolerance: Float = 0.02
        static let debounceInterval: TimeInterval = 0.24
        static let resetSuppressionInterval: TimeInterval = 0.16
    }

    private let audioSession: AVAudioSession
    private let interpreter = VolumeButtonPageTurnInterpreter()
    private var volumeObservation: NSKeyValueObservation?
    private var volumeView: MPVolumeView?
    private var volumeSlider: UISlider?
    private var originalVolume: Float?
    private var lastObservedVolume: Float
    private var lastTurnTime: TimeInterval = 0
    private var suppressProgrammaticCallbacksUntil: TimeInterval = 0
    private var didActivateAudioSession = false
    private var detachTask: Task<Void, Never>?
    private var onTurn: ((ReaderPageTurnDirection) -> Void)?

    init(audioSession: AVAudioSession = .sharedInstance()) {
        self.audioSession = audioSession
        self.lastObservedVolume = audioSession.outputVolume
    }

    var isMonitoring: Bool {
        volumeObservation != nil
    }

    func start(onTurn: @escaping (ReaderPageTurnDirection) -> Void) {
        detachTask?.cancel()
        detachTask = nil
        self.onTurn = onTurn

        guard !isMonitoring else {
            resetToNeutralVolumeIfNeeded()
            return
        }

        activateAudioSessionIfNeeded()
        attachHiddenVolumeViewIfNeeded()
        originalVolume = audioSession.outputVolume
        lastObservedVolume = originalVolume ?? audioSession.outputVolume
        resetToNeutralVolumeIfNeeded()

        volumeObservation = audioSession.observe(
            \.outputVolume,
            options: [.old, .new]
        ) { [weak self] _, change in
            Task { @MainActor [weak self] in
                self?.handleVolumeChange(oldValue: change.oldValue, newValue: change.newValue)
            }
        }
    }

    func stop(restoreVolume: Bool = true) {
        volumeObservation?.invalidate()
        volumeObservation = nil
        onTurn = nil
        lastTurnTime = 0

        if restoreVolume, let originalVolume {
            setSystemVolume(originalVolume)
            scheduleDeferredDetach()
        } else {
            detachHiddenVolumeView()
            deactivateAudioSessionIfNeeded()
        }
        originalVolume = nil
    }

    private func handleVolumeChange(oldValue: Float?, newValue: Float?) {
        let oldVolume = oldValue ?? lastObservedVolume
        let newVolume = newValue ?? audioSession.outputVolume
        lastObservedVolume = newVolume

        let now = ProcessInfo.processInfo.systemUptime
        let isProgrammaticReset = now < suppressProgrammaticCallbacksUntil
        guard let direction = interpreter.direction(
            from: oldVolume,
            to: newVolume,
            isProgrammaticReset: isProgrammaticReset
        ) else {
            return
        }

        resetToNeutralVolumeIfNeeded()

        guard now - lastTurnTime >= Constants.debounceInterval else { return }
        lastTurnTime = now
        onTurn?(direction)
    }

    private func resetToNeutralVolumeIfNeeded() {
        let current = audioSession.outputVolume
        guard abs(current - Constants.neutralVolume) > Constants.neutralTolerance else { return }
        setSystemVolume(Constants.neutralVolume)
    }

    private func attachHiddenVolumeViewIfNeeded() {
        if volumeView != nil {
            return
        }

        let view = MPVolumeView(frame: .zero)
        view.alpha = 0.01
        view.isUserInteractionEnabled = false
        volumeView = view

        if let window = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .flatMap(\.windows)
            .first(where: { $0.isKeyWindow }),
           view.superview == nil {
            window.addSubview(view)
        }

        view.layoutIfNeeded()
        volumeSlider = view.subviews.compactMap { $0 as? UISlider }.first

        if volumeSlider == nil {
            Logger.warning("[VolumePageTurn] monitor.attach noVolumeSlider", module: .reader)
        }
    }

    private func detachHiddenVolumeView() {
        detachTask?.cancel()
        detachTask = nil
        volumeView?.removeFromSuperview()
        volumeView = nil
        volumeSlider = nil
    }

    private func setSystemVolume(_ volume: Float) {
        attachHiddenVolumeViewIfNeeded()
        let clamped = min(max(volume, 0), 1)
        suppressProgrammaticCallbacksUntil = ProcessInfo.processInfo.systemUptime + Constants.resetSuppressionInterval
        lastObservedVolume = clamped

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.01) { [weak self] in
            self?.setVolumeSliderValue(clamped)
        }
    }

    private func setVolumeSliderValue(_ volume: Float) {
        guard let slider = resolveVolumeSlider() else { return }
        slider.value = volume
    }

    private func resolveVolumeSlider() -> UISlider? {
        if let volumeSlider {
            return volumeSlider
        }
        guard let volumeView else {
            return nil
        }
        volumeSlider = volumeView.subviews.compactMap { $0 as? UISlider }.first
        return volumeSlider
    }

    private func activateAudioSessionIfNeeded() {
        guard !didActivateAudioSession else { return }
        do {
            try audioSession.setActive(true)
            didActivateAudioSession = true
        } catch {
            Logger.warning(
                "[VolumePageTurn] monitor.audioSession activeFailed error=\(error.localizedDescription)",
                module: .reader
            )
        }
    }

    private func deactivateAudioSessionIfNeeded() {
        guard didActivateAudioSession else { return }
        do {
            try audioSession.setActive(false, options: .notifyOthersOnDeactivation)
            didActivateAudioSession = false
        } catch {
            Logger.warning(
                "[VolumePageTurn] monitor.audioSession deactivateFailed error=\(error.localizedDescription)",
                module: .reader
            )
        }
    }

    private func scheduleDeferredDetach() {
        detachTask?.cancel()
        detachTask = Task { @MainActor [weak self] in
            // MPVolumeView applies volume changes asynchronously; keep it alive briefly after restore.
            try? await Task.sleep(nanoseconds: 180_000_000)
            guard !Task.isCancelled, let self, !self.isMonitoring else { return }
            self.detachHiddenVolumeView()
            self.deactivateAudioSessionIfNeeded()
        }
    }
}
