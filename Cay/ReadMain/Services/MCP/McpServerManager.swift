import Foundation
import Observation
#if canImport(UIKit)
import UIKit
#endif

struct McpRequestLogEntry: Identifiable, Sendable {
    let id = UUID()
    let timestamp: Date
    let method: String
    let detail: String
    let ok: Bool
    let durationMs: Int
}

/// App-wide singleton managing the embedded BookSource MCP HTTP server.
/// Runs independently of any foreground View and persists enabled/port settings across launches.
@MainActor
@Observable
final class McpServerManager {
    static let shared = McpServerManager()

    private enum DefaultsKey {
        static let enabled = "mcpServerEnabled"
        static let port = "mcpServerPort"
    }

    static let defaultPort: Int = 1122
    private static let maxLogCount = 50

    var isEnabled: Bool {
        didSet { UserDefaults.standard.set(isEnabled, forKey: DefaultsKey.enabled) }
    }

    var port: Int {
        didSet { UserDefaults.standard.set(port, forKey: DefaultsKey.port) }
    }

    private(set) var isRunning = false
    private(set) var listeningPort: UInt16 = 0
    private(set) var lanAddresses: [String] = []
    private(set) var lastError: String?
    private(set) var recentLogs: [McpRequestLogEntry] = []

    @ObservationIgnored private var server: McpHttpServer?
    @ObservationIgnored private var startTask: Task<Void, Never>?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    #if canImport(UIKit)
    @ObservationIgnored private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    #endif

    var endpoints: [String] {
        let p = listeningPort > 0 ? Int(listeningPort) : port
        return lanAddresses.map { "http://\($0):\(p)/mcp" }
    }

    var primaryEndpoint: String {
        let p = listeningPort > 0 ? Int(listeningPort) : port
        if let first = lanAddresses.first {
            return "http://\(first):\(p)/mcp"
        }
        return "http://127.0.0.1:\(p)/mcp"
    }

    private init() {
        self.isEnabled = UserDefaults.standard.bool(forKey: DefaultsKey.enabled)
        let savedPort = UserDefaults.standard.integer(forKey: DefaultsKey.port)
        self.port = (1024...65535).contains(savedPort) ? savedPort : Self.defaultPort
        refreshLanAddresses()
        setupLifecycleObservers()
    }

    func startIfEnabledOnLaunch() {
        guard isEnabled else { return }
        startServer()
    }

    func setEnabled(_ enabled: Bool) {
        isEnabled = enabled
        if enabled {
            startServer()
        } else {
            stopServer()
        }
    }

    func updatePort(_ newPort: Int) {
        guard (1024...65535).contains(newPort) else {
            lastError = "端口范围需在 1024 - 65535 之间"
            return
        }
        port = newPort
        lastError = nil
        if isEnabled {
            stopServer()
            startServer()
        }
    }

    func refreshLanAddresses() {
        lanAddresses = McpHttpServer.localIPv4Addresses()
    }

    func clearLogs() {
        recentLogs.removeAll()
    }

    func startServer() {
        startTask?.cancel()
        server?.stop()
        server = nil
        lastError = nil
        refreshLanAddresses()

        let targetPort = UInt16(clamping: port)
        let handler = BookSourceMcpHandler { [weak self] method, detail, ok, durationMs in
            Task { @MainActor [weak self] in
                self?.appendLog(method: method, detail: detail, ok: ok, durationMs: durationMs)
            }
        }
        let newServer = McpHttpServer(
            port: targetPort,
            handler: { req in await handler.handleHttpRequest(req) },
            onStateFailure: { [weak self] errMsg in
                Task { @MainActor [weak self] in
                    self?.isRunning = false
                    self?.listeningPort = 0
                    self?.lastError = errMsg
                }
            }
        )
        self.server = newServer

        startTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let bound = try await newServer.start()
                guard !Task.isCancelled, self.server === newServer else {
                    newServer.stop()
                    return
                }
                self.listeningPort = bound
                self.isRunning = true
                self.lastError = nil
                self.refreshLanAddresses()
                Logger.info("[MCP] BookSource MCP server listening on 0.0.0.0:\(bound)", module: .general)
            } catch is CancellationError {
                newServer.stop()
            } catch {
                self.isRunning = false
                self.listeningPort = 0
                self.lastError = error.localizedDescription
                Logger.warning("[MCP] Failed to start MCP server: \(error.localizedDescription)", module: .general)
            }
        }
    }

    func stopServer() {
        startTask?.cancel()
        startTask = nil
        server?.stop()
        server = nil
        isRunning = false
        listeningPort = 0
        lastError = nil
        endBackgroundGraceTask()
    }

    private func appendLog(method: String, detail: String, ok: Bool, durationMs: Int) {
        let entry = McpRequestLogEntry(timestamp: Date(), method: method, detail: detail, ok: ok, durationMs: durationMs)
        recentLogs.insert(entry, at: 0)
        if recentLogs.count > Self.maxLogCount {
            recentLogs.removeLast(recentLogs.count - Self.maxLogCount)
        }
    }

    // MARK: - App Lifecycle (Keep Alive Across Tabs & Seamless Auto-Recover)

    private func setupLifecycleObservers() {
        #if canImport(UIKit)
        let bg = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.beginBackgroundGraceTaskIfNeeded()
            }
        }
        let fg = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.endBackgroundGraceTask()
                self?.refreshLanAddresses()
                if self?.isEnabled == true && self?.isRunning == false {
                    self?.startServer()
                }
            }
        }
        observers = [bg, fg]
        #endif
    }

    private func beginBackgroundGraceTaskIfNeeded() {
        #if canImport(UIKit)
        guard isEnabled, isRunning, backgroundTaskID == .invalid else { return }
        backgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "CayMcpServer") { [weak self] in
            Task { @MainActor [weak self] in
                self?.endBackgroundGraceTask()
            }
        }
        #endif
    }

    private func endBackgroundGraceTask() {
        #if canImport(UIKit)
        guard backgroundTaskID != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTaskID)
        backgroundTaskID = .invalid
        #endif
    }
}
