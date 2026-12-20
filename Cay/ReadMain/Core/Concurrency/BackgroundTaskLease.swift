import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// Idempotent, Sendable RAII lease wrapping `UIApplication.beginBackgroundTask` so background
/// SQLite checkpoints and auto-backups never trigger iOS `0xdead10cc` or expiration termination.
///
/// Honors UIKit's strict contract: `endBackgroundTask(_:)` is called **synchronously** inside
/// the expiration handler before the handler returns.
nonisolated final class BackgroundTaskLease: Sendable {
    #if canImport(UIKit)
    private let taskId: LockedState<UIBackgroundTaskIdentifier>

    private init(holder: LockedState<UIBackgroundTaskIdentifier>) {
        self.taskId = holder
    }

    /// Must be called synchronously on `@MainActor` (e.g. inside `didEnterBackgroundNotification`)
    /// so iOS grants background execution time before the notification handler returns.
    @MainActor
    static func begin(name: String, onExpire: (@Sendable () -> Void)? = nil) -> BackgroundTaskLease {
        let holder = LockedState<UIBackgroundTaskIdentifier>(.invalid)
        let id = UIApplication.shared.beginBackgroundTask(withName: name) {
            onExpire?()
            let expiredId = holder.withValue { current -> UIBackgroundTaskIdentifier in
                let old = current
                current = .invalid
                return old
            }
            if expiredId != .invalid {
                if Thread.isMainThread {
                    MainActor.assumeIsolated {
                        UIApplication.shared.endBackgroundTask(expiredId)
                    }
                } else {
                    Task { @MainActor in
                        UIApplication.shared.endBackgroundTask(expiredId)
                    }
                }
            }
        }
        holder.value = id
        return BackgroundTaskLease(holder: holder)
    }

    func end() {
        let id = taskId.withValue { current -> UIBackgroundTaskIdentifier in
            let old = current
            current = .invalid
            return old
        }
        guard id != .invalid else { return }
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                UIApplication.shared.endBackgroundTask(id)
            }
        } else {
            Task { @MainActor in
                UIApplication.shared.endBackgroundTask(id)
            }
        }
    }

    deinit {
        end()
    }
    #else
    private init() {}

    @MainActor
    static func begin(name _: String, onExpire _: (@Sendable () -> Void)? = nil) -> BackgroundTaskLease {
        BackgroundTaskLease()
    }

    func end() {}
    #endif
}
