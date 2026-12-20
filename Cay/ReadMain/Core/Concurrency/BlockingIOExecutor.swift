import Foundation

/// Dedicated Domain 3 Blocking I/O executor (SE-0417 `TaskExecutor`).
///
/// Runs synchronous blocking I/O (file system operations, ZIP/EPUB/PDF parsing, image disk
/// encode/decode, `NSFileCoordinator`, SQLite WAL checkpoints) on a bounded OS thread pool
/// completely isolated from Swift's fixed-width cooperative thread pool.
///
/// Uses `withTaskExecutorPreference` + `@concurrent` so callers hop directly onto
/// `com.cay.blocking-io` in a single structured hop while preserving full Swift Task
/// cancellation propagation and wrapping every job quantum in an `autoreleasepool`.
nonisolated final class BlockingIOExecutor: TaskExecutor, @unchecked Sendable {
    static let shared = BlockingIOExecutor()
    static let queueName = "com.cay.blocking-io"

    private let queue: OperationQueue = {
        let q = OperationQueue()
        q.name = BlockingIOExecutor.queueName
        q.qualityOfService = .userInitiated
        q.maxConcurrentOperationCount = 6
        return q
    }()

    private init() {}

    func enqueue(_ job: consuming ExecutorJob) {
        let unownedJob = UnownedJob(job)
        let executor = asUnownedTaskExecutor()
        queue.addOperation {
            autoreleasepool {
                unownedJob.runSynchronously(on: executor)
            }
        }
    }

    /// Executes synchronous blocking I/O on the dedicated bounded Blocking I/O executor.
    nonisolated static func run<T: Sendable>(
        _ operation: @Sendable () -> T
    ) async -> T {
        await withTaskExecutorPreference(shared) {
            await executeSyncOnPreferredExecutor(operation)
        }
    }

    /// Executes throwing synchronous blocking I/O on the dedicated bounded Blocking I/O executor.
    nonisolated static func run<T: Sendable>(
        _ operation: @Sendable () throws -> T
    ) async throws -> T {
        try await withTaskExecutorPreference(shared) {
            try await executeThrowingSyncOnPreferredExecutor(operation)
        }
    }

    /// Executes an async workflow whose nonisolated segments prefer the Blocking I/O executor.
    nonisolated static func runAsync<T: Sendable>(
        _ operation: @Sendable () async -> T
    ) async -> T {
        await withTaskExecutorPreference(shared) {
            await executeAsyncOnPreferredExecutor(operation)
        }
    }

    /// Executes a throwing async workflow whose nonisolated segments prefer the Blocking I/O executor.
    nonisolated static func runAsync<T: Sendable>(
        _ operation: @Sendable () async throws -> T
    ) async throws -> T {
        try await withTaskExecutorPreference(shared) {
            try await executeThrowingAsyncOnPreferredExecutor(operation)
        }
    }

    @concurrent
    private nonisolated static func executeSyncOnPreferredExecutor<T: Sendable>(
        _ operation: @Sendable () -> T
    ) async -> T {
        operation()
    }

    @concurrent
    private nonisolated static func executeThrowingSyncOnPreferredExecutor<T: Sendable>(
        _ operation: @Sendable () throws -> T
    ) async throws -> T {
        try operation()
    }

    @concurrent
    private nonisolated static func executeAsyncOnPreferredExecutor<T: Sendable>(
        _ operation: @Sendable () async -> T
    ) async -> T {
        await operation()
    }

    @concurrent
    private nonisolated static func executeThrowingAsyncOnPreferredExecutor<T: Sendable>(
        _ operation: @Sendable () async throws -> T
    ) async throws -> T {
        try await operation()
    }
}
