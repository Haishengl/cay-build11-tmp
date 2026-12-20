import Foundation

nonisolated enum AppAudioPlaybackClient: Hashable, Sendable {
    case readAloud
    case httpTtsPreview(UUID)
    case audioBook(UUID)

    var isPreview: Bool {
        if case .httpTtsPreview = self { return true }
        return false
    }
}

nonisolated struct AppAudioPlaybackLease: Hashable, Sendable {
    let id: UUID
    let client: AppAudioPlaybackClient

    init(id: UUID = UUID(), client: AppAudioPlaybackClient) {
        self.id = id
        self.client = client
    }
}

@MainActor
struct AppAudioRemoteCommands {
    var onPlay: (() -> Void)?
    var onPause: (() -> Void)?
    var onToggle: (() -> Void)?
    var onStop: (() -> Void)?
    var onNext: (() -> Void)?
    var onPrevious: (() -> Void)?
    var onSeek: ((TimeInterval) -> Void)?
    var onSkipForward: ((TimeInterval) -> Void)?
    var onSkipBackward: ((TimeInterval) -> Void)?
}

@MainActor
protocol AppAudioPlaybackCoordinating: AnyObject {
    func acquire(
        client: AppAudioPlaybackClient,
        onPreempt: @escaping () -> Void,
        onInterruption: @escaping (ReadAloudAudioInterruption) -> Void,
        remoteCommands: AppAudioRemoteCommands
    ) async throws -> AppAudioPlaybackLease
    func suspend(_ lease: AppAudioPlaybackLease)
    func resume(_ lease: AppAudioPlaybackLease) async throws
    func release(_ lease: AppAudioPlaybackLease)
    func startNowPlaying(metadata: ReadAloudMetadata, for lease: AppAudioPlaybackLease)
    func updateNowPlaying(state: ReadAloudPlaybackState, for lease: AppAudioPlaybackLease)
    func publishNowPlaying(_ info: [String: Any], for lease: AppAudioPlaybackLease)
    func clearNowPlaying(for lease: AppAudioPlaybackLease)
    func reconfigureMixing() async throws
}

@MainActor
protocol AppAudioNowPlayingControlling: AnyObject {
    func install(commands: AppAudioRemoteCommands)
    func removeRegisteredCommands()
    func start(metadata: ReadAloudMetadata)
    func update(state: ReadAloudPlaybackState)
    func publish(info: [String: Any])
    func stop()
}

@MainActor
final class AppAudioPlaybackCoordinator: AppAudioPlaybackCoordinating {
    static let shared = AppAudioPlaybackCoordinator()

    private enum SessionState {
        case suspended
        case activating(token: UUID, backendLease: ReadAloudAudioSessionLease)
        case active(backendLease: ReadAloudAudioSessionLease)

        var backendLease: ReadAloudAudioSessionLease? {
            switch self {
            case .suspended: nil
            case .activating(_, let lease), .active(let lease): lease
            }
        }
    }

    private struct Holder {
        let lease: AppAudioPlaybackLease
        var onPreempt: () -> Void
        var onInterruption: (ReadAloudAudioInterruption) -> Void
        var remoteCommands: AppAudioRemoteCommands
        var state: SessionState
    }

    private let audioSession: any ReadAloudAudioSessionControlling
    private let nowPlaying: any AppAudioNowPlayingControlling
    private var holder: Holder?
    private var acquisitionGeneration = 0

    init(
        audioSession: any ReadAloudAudioSessionControlling = ReadAloudAudioSessionController.shared,
        nowPlaying: any AppAudioNowPlayingControlling = ReadAloudNowPlayingController.shared
    ) {
        self.audioSession = audioSession
        self.nowPlaying = nowPlaying
        audioSession.onInterruption = { [weak self] interruption in
            self?.holder?.onInterruption(interruption)
        }
    }

    func acquire(
        client: AppAudioPlaybackClient,
        onPreempt: @escaping () -> Void,
        onInterruption: @escaping (ReadAloudAudioInterruption) -> Void,
        remoteCommands: AppAudioRemoteCommands = AppAudioRemoteCommands()
    ) async throws -> AppAudioPlaybackLease {
        if let current = holder, client.isPreview, !current.lease.client.isPreview {
            throw AppAudioPlaybackError.formalPlaybackActive
        }

        acquisitionGeneration &+= 1
        let requestGeneration = acquisitionGeneration

        if var current = holder, current.lease.client == client {
            current.onPreempt = onPreempt
            current.onInterruption = onInterruption
            current.remoteCommands = remoteCommands
            holder = current
            if case .active = current.state {
                installRemoteCommands(for: client, commands: remoteCommands)
                return current.lease
            }
            return try await activate(current.lease, requestGeneration: requestGeneration)
        }

        if let current = holder {
            holder = nil
            nowPlaying.stop()
            current.onPreempt()
            if let backendLease = current.state.backendLease {
                await audioSession.deactivate(for: backendLease)
            }
            guard acquisitionGeneration == requestGeneration else {
                throw AppAudioPlaybackError.staleLease
            }
        }

        let lease = AppAudioPlaybackLease(client: client)
        holder = Holder(
            lease: lease,
            onPreempt: onPreempt,
            onInterruption: onInterruption,
            remoteCommands: remoteCommands,
            state: .suspended
        )
        do {
            return try await activate(lease, requestGeneration: requestGeneration)
        } catch {
            if holder?.lease == lease {
                holder = nil
                nowPlaying.stop()
            }
            throw error
        }
    }

    func suspend(_ lease: AppAudioPlaybackLease) {
        guard holder?.lease == lease else { return }
        let backendLease = holder?.state.backendLease
        holder?.state = .suspended
        if let backendLease {
            Task { await audioSession.deactivate(for: backendLease) }
        }
        logSession("suspend", lease: lease)
    }

    func resume(_ lease: AppAudioPlaybackLease) async throws {
        guard holder?.lease == lease else { throw AppAudioPlaybackError.staleLease }
        acquisitionGeneration &+= 1
        _ = try await activate(lease, requestGeneration: acquisitionGeneration, action: "resume")
    }

    func release(_ lease: AppAudioPlaybackLease) {
        guard holder?.lease == lease else { return }
        let backendLease = holder?.state.backendLease
        holder = nil
        acquisitionGeneration &+= 1
        nowPlaying.stop()
        if let backendLease {
            Task { await audioSession.deactivate(for: backendLease) }
        }
        logSession("release", lease: lease)
    }

    func startNowPlaying(metadata: ReadAloudMetadata, for lease: AppAudioPlaybackLease) {
        guard holder?.lease == lease else { return }
        nowPlaying.start(metadata: metadata)
    }

    func updateNowPlaying(state: ReadAloudPlaybackState, for lease: AppAudioPlaybackLease) {
        guard holder?.lease == lease else { return }
        nowPlaying.update(state: state)
    }

    func publishNowPlaying(_ info: [String: Any], for lease: AppAudioPlaybackLease) {
        guard holder?.lease == lease else { return }
        nowPlaying.publish(info: info)
    }

    func clearNowPlaying(for lease: AppAudioPlaybackLease) {
        guard holder?.lease == lease else { return }
        nowPlaying.stop()
    }

    func reconfigureMixing() async throws {
        guard let current = holder,
              case .active(let backendLease) = current.state else { return }
        do {
            try await audioSession.activate(for: backendLease)
        } catch {
            if holder?.lease == current.lease {
                holder?.state = .suspended
            }
            throw error
        }
        guard holder?.lease == current.lease,
              case .active(let activeLease) = holder?.state,
              activeLease == backendLease else {
            await audioSession.deactivate(for: backendLease)
            return
        }
        logSession("reconfigure", lease: current.lease)
    }

    private func activate(
        _ lease: AppAudioPlaybackLease,
        requestGeneration: Int,
        action: String = "acquire"
    ) async throws -> AppAudioPlaybackLease {
        guard holder?.lease == lease else { throw AppAudioPlaybackError.staleLease }
        if case .active = holder?.state { return lease }

        if case .activating(_, let previousBackendLease) = holder?.state {
            Task { await audioSession.deactivate(for: previousBackendLease) }
        }

        let backendLease = ReadAloudAudioSessionLease()
        let token = UUID()
        holder?.state = .activating(token: token, backendLease: backendLease)

        do {
            try await audioSession.activate(for: backendLease)
        } catch {
            if holder?.lease == lease,
               case .activating(let currentToken, _) = holder?.state,
               currentToken == token {
                holder?.state = .suspended
            }
            throw error
        }

        guard acquisitionGeneration == requestGeneration,
              let current = holder,
              current.lease == lease,
              case .activating(let currentToken, let currentBackendLease) = current.state,
              currentToken == token,
              currentBackendLease == backendLease else {
            await audioSession.deactivate(for: backendLease)
            throw AppAudioPlaybackError.staleLease
        }

        holder?.state = .active(backendLease: backendLease)
        installRemoteCommands(for: lease.client, commands: holder?.remoteCommands ?? AppAudioRemoteCommands())
        logSession(action, lease: lease)
        return lease
    }

    private func installRemoteCommands(
        for client: AppAudioPlaybackClient,
        commands: AppAudioRemoteCommands
    ) {
        if client.isPreview {
            nowPlaying.removeRegisteredCommands()
        } else {
            nowPlaying.install(commands: commands)
        }
    }

    private func logSession(_ action: String, lease: AppAudioPlaybackLease) {
        Logger.info(
            "[AudioFocus] \(action) client=\(String(describing: lease.client)) lease=\(lease.id.uuidString)",
            module: .reader
        )
    }
}

nonisolated enum AppAudioPlaybackError: LocalizedError {
    case formalPlaybackActive
    case staleLease

    var errorDescription: String? {
        switch self {
        case .formalPlaybackActive:
            "请先停止当前播放再试听"
        case .staleLease:
            "音频播放会话已失效"
        }
    }
}
