import Foundation

actor AsyncPermitGate {
    /// Ownership travels with the result of an acquisition. If a timeout wins
    /// before the caller receives it, dropping the losing result returns the slot.
    nonisolated final class Permit: Sendable {
        private let gate: AsyncPermitGate
        private let released = LockedState(false)

        fileprivate init(gate: AsyncPermitGate) { self.gate = gate }

        private func takeForRelease() -> Bool {
            released.withValue { released in
                guard !released else { return false }
                released = true
                return true
            }
        }

        func release() async {
            if takeForRelease() { await gate.release() }
        }

        deinit {
            if takeForRelease() {
                let gate = gate
                Task { await gate.release() }
            }
        }
    }

    struct Snapshot: Sendable {
        let activeCount: Int
        let waitingCount: Int
        let maxConcurrent: Int
    }

    private struct Waiter {
        let id: UUID
        let continuation: CheckedContinuation<Bool, Never>
    }

    private var activeCount = 0
    private var maxConcurrent: Int
    private var waiters: [Waiter] = []
    private var pendingWaiterIDs: Set<UUID> = []
    private var cancelledWaiterIDs: Set<UUID> = []

    init(maxConcurrent: Int) {
        self.maxConcurrent = max(1, maxConcurrent)
    }

    nonisolated func withPermit<T>(_ operation: () async throws -> T) async throws -> T {
        let permit = try await acquirePermit()
        do {
            let result = try await operation()
            await permit.release()
            return result
        } catch {
            await permit.release()
            throw error
        }
    }

    func acquirePermit() async throws -> Permit {
        try await acquire()
        return Permit(gate: self)
    }

    func acquire() async throws {
        if Task.isCancelled {
            throw CancellationError()
        }

        let gate = self
        let waiterID = UUID()
        pendingWaiterIDs.insert(waiterID)
        if Task.isCancelled {
            pendingWaiterIDs.remove(waiterID)
            throw CancellationError()
        }

        let granted = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled || cancelledWaiterIDs.remove(waiterID) != nil {
                    pendingWaiterIDs.remove(waiterID)
                    continuation.resume(returning: false)
                    return
                }
                if activeCount < maxConcurrent {
                    activeCount += 1
                    pendingWaiterIDs.remove(waiterID)
                    continuation.resume(returning: true)
                    return
                }
                waiters.append(Waiter(id: waiterID, continuation: continuation))
            }
        } onCancel: { [gate, waiterID] in
            Task {
                await gate.cancelWaiter(id: waiterID)
            }
        }

        pendingWaiterIDs.remove(waiterID)
        cancelledWaiterIDs.remove(waiterID)

        if !granted {
            throw CancellationError()
        }
        if Task.isCancelled {
            release()
            throw CancellationError()
        }
    }

    func release() {
        if activeCount > 0 {
            activeCount -= 1
        }
        resumeWaitersIfNeeded()
    }

    func updateMaxConcurrent(_ newMaxConcurrent: Int) {
        maxConcurrent = max(1, newMaxConcurrent)
        resumeWaitersIfNeeded()
    }

    func snapshot() -> Snapshot {
        Snapshot(
            activeCount: activeCount,
            waitingCount: waiters.count,
            maxConcurrent: maxConcurrent
        )
    }

    private func cancelWaiter(id: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else {
            if pendingWaiterIDs.contains(id) {
                cancelledWaiterIDs.insert(id)
            }
            return
        }
        let waiter = waiters.remove(at: index)
        pendingWaiterIDs.remove(id)
        waiter.continuation.resume(returning: false)
    }

    private func resumeWaitersIfNeeded() {
        var waitersToResume: [Waiter] = []
        while activeCount < maxConcurrent, !waiters.isEmpty {
            activeCount += 1
            let waiter = waiters.removeFirst()
            pendingWaiterIDs.remove(waiter.id)
            waitersToResume.append(waiter)
        }
        for waiter in waitersToResume {
            waiter.continuation.resume(returning: true)
        }
    }
}
