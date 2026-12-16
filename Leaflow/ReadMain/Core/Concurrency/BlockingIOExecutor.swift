import Foundation

/// Dedicated Domain 3 Blocking I/O executor, with an OperationQueue fallback on iOS 15–17.
///
/// Runs synchronous blocking I/O (file system operations, ZIP/EPUB/PDF parsing, image disk
/// encode/decode, `NSFileCoordinator`, SQLite WAL checkpoints) on a bounded OS thread pool
/// completely isolated from Swift's fixed-width cooperative thread pool.
///
/// iOS 18+ also keeps async workflow segments on the preferred executor. Earlier
/// systems run async segments on the global executor, preserving structured cancellation;
/// synchronous `run` operations always use the bounded queue and an autorelease pool.
nonisolated final class BlockingIOExecutor: @unchecked Sendable {
    static let shared = BlockingIOExecutor()
    static let queueName = "com.leaflow.blocking-io"

    private let queue: OperationQueue = {
        let q = OperationQueue()
        q.name = BlockingIOExecutor.queueName
        q.qualityOfService = .userInitiated
        q.maxConcurrentOperationCount = 6
        return q
    }()

    private init() {}

    @available(iOS 18.0, *)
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
        _ operation: @escaping @Sendable () -> T
    ) async -> T {
        if #available(iOS 18.0, *) {
            return await withTaskExecutorPreference(shared) {
                await executeSyncOnPreferredExecutor(operation)
            }
        }
        return await withCheckedContinuation { continuation in
            shared.queue.addOperation {
                continuation.resume(returning: autoreleasepool(invoking: operation))
            }
        }
    }

    /// Executes throwing synchronous blocking I/O on the dedicated bounded Blocking I/O executor.
    nonisolated static func run<T: Sendable>(
        _ operation: @escaping @Sendable () throws -> T
    ) async throws -> T {
        if #available(iOS 18.0, *) {
            return try await withTaskExecutorPreference(shared) {
                try await executeThrowingSyncOnPreferredExecutor(operation)
            }
        }
        // OperationQueue callbacks are not Swift tasks. Mirror cancellation in a
        // synchronized flag so queued work can be skipped without losing its continuation.
        let cancelled = LockedState(false)
        let result: T = try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                shared.queue.addOperation {
                    do {
                        if cancelled.value { throw CancellationError() }
                        let result = try autoreleasepool(invoking: operation)
                        continuation.resume(returning: result)
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            cancelled.value = true
        }
        try Task.checkCancellation()
        return result
    }

    /// Executes an async workflow whose nonisolated segments prefer the Blocking I/O executor.
    nonisolated static func runAsync<T: Sendable>(
        _ operation: @Sendable () async -> T
    ) async -> T {
        if #available(iOS 18.0, *) {
            return await withTaskExecutorPreference(shared) {
                await executeAsyncOnPreferredExecutor(operation)
            }
        }
        return await executeAsyncOnPreferredExecutor(operation)
    }

    /// Executes a throwing async workflow whose nonisolated segments prefer the Blocking I/O executor.
    nonisolated static func runAsync<T: Sendable>(
        _ operation: @Sendable () async throws -> T
    ) async throws -> T {
        if #available(iOS 18.0, *) {
            return try await withTaskExecutorPreference(shared) {
                try await executeThrowingAsyncOnPreferredExecutor(operation)
            }
        }
        return try await executeThrowingAsyncOnPreferredExecutor(operation)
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

@available(iOS 18.0, *)
extension BlockingIOExecutor: TaskExecutor {}
