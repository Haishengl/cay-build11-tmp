import Foundation

/// Ordered FIFO async serial queue with cancellation-aware `drain()` support.
///
/// Guarantees that enqueued async operations execute strictly in submission order without
/// interleaving across `await` suspension points.
nonisolated final class AsyncSerialQueue: Sendable {
    private let tail = LockedState<Task<Void, Never>?>(nil)

    init() {}

    /// Enqueues a nonisolated operation onto the FIFO chain.
    @discardableResult
    func enqueue(
        priority: TaskPriority? = nil,
        _ operation: @escaping @Sendable () async -> Void
    ) -> Task<Void, Never> {
        tail.withValue { previous in
            let predecessor = previous
            let next = Task.detached(priority: priority) {
                if let predecessor {
                    _ = await predecessor.value
                }
                await operation()
            }
            previous = next
            return next
        }
    }

    /// Enqueues a `@MainActor` operation onto the FIFO chain, preserving submission order
    /// across suspension points (e.g. `WKHTTPCookieStore` clear -> sync sequences) and
    /// honoring the requested task priority.
    @discardableResult
    func enqueueMainActor(
        priority: TaskPriority? = nil,
        _ operation: @escaping @MainActor () async -> Void
    ) -> Task<Void, Never> {
        tail.withValue { previous in
            let predecessor = previous
            let next = Task(priority: priority) { @MainActor in
                if let predecessor {
                    _ = await predecessor.value
                }
                await operation()
            }
            previous = next
            return next
        }
    }

    private struct DrainState {
        var finished = false
        var continuation: CheckedContinuation<Void, Never>?
    }

    /// Suspends until all operations enqueued prior to this call have completed,
    /// or returns early if the waiting task is cancelled (without cancelling queued operations).
    func drain() async {
        guard let snapshot = tail.value else { return }
        if Task.isCancelled { return }

        let state = UncheckedLockedState(DrainState())
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let shouldResumeNow = state.withValue { s -> Bool in
                    if s.finished || Task.isCancelled {
                        return true
                    }
                    s.continuation = continuation
                    return false
                }
                if shouldResumeNow {
                    continuation.resume()
                    return
                }
                Task.detached(priority: .utility) {
                    _ = await snapshot.value
                    let pending = state.withValue { s -> CheckedContinuation<Void, Never>? in
                        s.finished = true
                        let cont = s.continuation
                        s.continuation = nil
                        return cont
                    }
                    pending?.resume()
                }
            }
        } onCancel: {
            let pending = state.withValue { s -> CheckedContinuation<Void, Never>? in
                let cont = s.continuation
                s.continuation = nil
                return cont
            }
            pending?.resume()
        }
    }

    /// Suspends until all prior operations complete, throwing `CancellationError` if the caller is cancelled.
    func drainOrThrow() async throws {
        try Task.checkCancellation()
        await drain()
        try Task.checkCancellation()
    }
}
