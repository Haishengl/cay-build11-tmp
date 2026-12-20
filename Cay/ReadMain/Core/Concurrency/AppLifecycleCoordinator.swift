import Foundation

/// Deterministic app-lifecycle coordinator ensuring ordered background transition steps:
/// 1. Synchronously flush active UI/Reader progress into service memory & SQLite write queues.
/// 2. Drain & checkpoint SQLite WAL databases on `BlockingIOExecutor`.
/// 3. Trigger scheduled auto-backup only after latest progress is safely persisted.
@MainActor
final class AppLifecycleCoordinator {
    static let shared = AppLifecycleCoordinator()

    private struct HookEntry {
        let id: UUID
        let action: @MainActor () -> Void
    }

    private var beforeBackgroundHooks: [HookEntry] = []

    private init() {}

    @discardableResult
    func registerBeforeBackgroundHook(_ action: @escaping @MainActor () -> Void) -> UUID {
        let id = UUID()
        beforeBackgroundHooks.append(HookEntry(id: id, action: action))
        return id
    }

    func unregisterBeforeBackgroundHook(_ id: UUID) {
        beforeBackgroundHooks.removeAll { $0.id == id }
    }

    func runBeforeBackgroundHooks() {
        let snapshot = beforeBackgroundHooks
        for entry in snapshot {
            entry.action()
        }
    }
}
