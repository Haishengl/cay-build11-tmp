import MediaPlayer
import UIKit

@MainActor
final class ReadAloudNowPlayingController: AppAudioNowPlayingControlling {
    static let shared = ReadAloudNowPlayingController()

    private var metadata: ReadAloudMetadata?
    private var artwork: MPMediaItemArtwork?
    private var artworkTask: Task<Void, Never>?
    private var commandTargets: [(command: MPRemoteCommand, target: Any)] = []
    private var isReceivingRemoteControlEvents = false

    init() {}

    func install(commands: AppAudioRemoteCommands) {
        configureCommands(commands)
    }

    func removeRegisteredCommands() {
        removeCommandTargets()
    }

    func publish(info: [String: Any]) {
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        let rate = info[MPNowPlayingInfoPropertyPlaybackRate] as? Double ?? 0
        MPNowPlayingInfoCenter.default().playbackState = rate > 0 ? .playing : .paused
    }

    func start(metadata: ReadAloudMetadata) {
        self.metadata = metadata
        artwork = nil
        artworkTask?.cancel()
        publish(state: .preparing)
        loadArtworkIfNeeded(for: metadata)
    }

    func update(state: ReadAloudPlaybackState) {
        guard metadata != nil else { return }
        publish(state: state)
    }

    func stop() {
        artworkTask?.cancel()
        artworkTask = nil
        metadata = nil
        artwork = nil
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        MPNowPlayingInfoCenter.default().playbackState = .stopped
        removeCommandTargets()
        if isReceivingRemoteControlEvents {
            UIApplication.shared.endReceivingRemoteControlEvents()
            isReceivingRemoteControlEvents = false
        }
    }

    private func configureCommands(_ handlers: AppAudioRemoteCommands) {
        if !isReceivingRemoteControlEvents {
            UIApplication.shared.beginReceivingRemoteControlEvents()
            isReceivingRemoteControlEvents = true
        }
        let center = MPRemoteCommandCenter.shared()
        let commands = [
            center.playCommand,
            center.pauseCommand,
            center.togglePlayPauseCommand,
            center.stopCommand,
            center.nextTrackCommand,
            center.previousTrackCommand,
            center.skipForwardCommand,
            center.skipBackwardCommand,
            center.seekForwardCommand,
            center.seekBackwardCommand,
            center.changePlaybackPositionCommand,
        ]
        removeCommandTargets()
        commands.forEach { $0.removeTarget(nil) }

        register(center.playCommand) { handlers.onPlay?() }
        register(center.pauseCommand) { handlers.onPause?() }
        register(center.togglePlayPauseCommand) { handlers.onToggle?() }
        register(center.stopCommand) { handlers.onStop?() }
        register(center.nextTrackCommand) { handlers.onNext?() }
        register(center.previousTrackCommand) { handlers.onPrevious?() }
        if let onSkipForward = handlers.onSkipForward {
            center.skipForwardCommand.preferredIntervals = [15]
            register(center.skipForwardCommand) { onSkipForward(15) }
        } else {
            center.skipForwardCommand.isEnabled = false
        }
        if let onSkipBackward = handlers.onSkipBackward {
            center.skipBackwardCommand.preferredIntervals = [15]
            register(center.skipBackwardCommand) { onSkipBackward(15) }
        } else {
            center.skipBackwardCommand.isEnabled = false
        }
        center.seekForwardCommand.isEnabled = false
        center.seekBackwardCommand.isEnabled = false
        if let onSeek = handlers.onSeek {
            center.changePlaybackPositionCommand.isEnabled = true
            let target = center.changePlaybackPositionCommand.addTarget { event in
                guard let event = event as? MPChangePlaybackPositionCommandEvent else {
                    return .commandFailed
                }
                Task { @MainActor in onSeek(event.positionTime) }
                return .success
            }
            commandTargets.append((center.changePlaybackPositionCommand, target))
        } else {
            center.changePlaybackPositionCommand.isEnabled = false
        }
    }

    private func register(
        _ command: MPRemoteCommand,
        action: @escaping @MainActor () -> Void
    ) {
        command.isEnabled = true
        let target = command.addTarget { _ in
            Task { @MainActor in action() }
            return .success
        }
        commandTargets.append((command, target))
    }

    private func removeCommandTargets() {
        for registration in commandTargets {
            registration.command.removeTarget(registration.target)
        }
        commandTargets.removeAll()
    }

    private func publish(state: ReadAloudPlaybackState) {
        guard let metadata else { return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: metadata.chapterName,
            MPMediaItemPropertyArtist: metadata.bookName,
            MPMediaItemPropertyAlbumTitle: "Cay",
            MPMediaItemPropertyMediaType: MPMediaType.audioBook.rawValue,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyPlaybackRate: state.isPlaying ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: 0,
        ]
        if let author = metadata.author, !author.isEmpty {
            info[MPMediaItemPropertyComposer] = author
        }
        if let artwork {
            info[MPMediaItemPropertyArtwork] = artwork
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = state.isPlaying ? .playing : .paused
    }

    private func loadArtworkIfNeeded(for metadata: ReadAloudMetadata) {
        guard let urlString = metadata.coverURL, !urlString.isEmpty,
              let descriptor = ImageRequestDescriptor(
                urlString: urlString,
                sourceUrl: metadata.sourceUrl,
                baseUrl: metadata.baseUrl,
                isCover: true
              ) else { return }
        if let image = ImageCacheService.shared.cachedImageSync(for: descriptor) {
            artwork = Self.makeArtwork(image)
            publish(state: .preparing)
            return
        }
        artworkTask = Task { @MainActor [weak self] in
            guard let image = await ImageCacheService.shared.downloadAndCache(for: descriptor),
                  !Task.isCancelled,
                  self?.metadata?.coverURL == urlString else { return }
            self?.artwork = Self.makeArtwork(image)
            if let currentInfo = MPNowPlayingInfoCenter.default().nowPlayingInfo,
               let artwork = self?.artwork {
                var updated = currentInfo
                updated[MPMediaItemPropertyArtwork] = artwork
                MPNowPlayingInfoCenter.default().nowPlayingInfo = updated
            }
        }
    }

    nonisolated private static func makeArtwork(_ image: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }
}
