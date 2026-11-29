import Foundation

/// Lock-protected single-completion / cancellation state for bridging callback
/// APIs (HealthKit queries, tests) onto a throwing Swift continuation.
///
/// Start/stop lifecycle:
/// - Cancellation before `start` prevents execution and does not invoke stop.
/// - Cancellation while `start` is running defers stop until after `start` returns.
/// - Cancellation after `start` has returned invokes stop.
/// Callbacks are never invoked while the lock is held. The continuation is
/// resumed at most once. The stop handler is invoked at most once.
/// Terminal completion and cancel clear lifecycle closures so
/// `state → stop → query → completion → state` cannot retain results.
/// Cancellation settles the continuation even if stop never produces a callback.
public final class CancellableQueryState<Success>: @unchecked Sendable {
    private let lock = NSLock()
    private var settled = false
    private var cancelled = false
    private var didStop = false
    private var startBegan = false
    private var starting = false
    private var continuation: CheckedContinuation<Success, Error>?
    private var pendingResult: Result<Success, Error>?
    private var stopHandler: (() -> Void)?

    public init() {}

    public var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    /// Whether streaming callbacks may still append. False after cancel or completion.
    public func isAcceptingUpdates() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return !settled && !cancelled
    }

    /// Register the continuation and optional HealthKit.stop (or test double).
    /// Returns true if the caller should invoke `start`.
    /// If cancellation or completion already happened, resumes immediately and returns false.
    public func registerContinuation(
        _ continuation: CheckedContinuation<Success, Error>,
        stop: @escaping () -> Void
    ) -> Bool {
        lock.lock()
        if settled {
            let pending = pendingResult
            let alreadyCancelled = cancelled
            lock.unlock()
            if let pending {
                continuation.resume(with: pending)
            } else if alreadyCancelled {
                continuation.resume(throwing: CancellationError())
            } else {
                continuation.resume(throwing: CancellationError())
            }
            return false
        }
        if cancelled {
            settled = true
            clearLifecycleClosuresLocked()
            lock.unlock()
            continuation.resume(throwing: CancellationError())
            return false
        }
        self.continuation = continuation
        self.stopHandler = stop
        lock.unlock()
        return true
    }

    /// Invoke query execution outside the lock.
    ///
    /// No-op when registration already settled, cancellation won before start,
    /// or start already began. If `cancel` arrives while `execute` is running,
    /// stop runs after `execute` returns. Synchronous `complete` / `cancel`
    /// from `execute` is safe (lock is not held).
    public func start(_ execute: () -> Void) {
        lock.lock()
        if settled || cancelled || startBegan || continuation == nil {
            lock.unlock()
            return
        }
        startBegan = true
        starting = true
        lock.unlock()

        execute()

        lock.lock()
        starting = false
        var stopNow: (() -> Void)?
        if cancelled && !didStop {
            didStop = true
            stopNow = stopHandler
        }
        if settled {
            stopHandler = nil
        }
        lock.unlock()
        stopNow?()
    }

    /// Register, then start, with an optional probe between those steps.
    /// Used by both HealthKit executor paths via `CancellableQueryRunner`.
    public func install(
        _ continuation: CheckedContinuation<Success, Error>,
        start: () -> Void,
        stop: @escaping () -> Void,
        hooks: QueryLifecycleHooks = QueryLifecycleHooks()
    ) {
        _ = registerContinuation(continuation, stop: stop)
        hooks.afterRegisterBeforeStart?()
        self.start(start)
    }

    public func complete(_ result: Result<Success, Error>) {
        lock.lock()
        if settled || cancelled {
            lock.unlock()
            return
        }
        settled = true
        let resume = continuation
        continuation = nil
        if resume == nil {
            pendingResult = result
        }
        stopHandler = nil
        lock.unlock()
        resume?.resume(with: result)
    }

    public func cancel() {
        lock.lock()
        cancelled = true
        if settled {
            lock.unlock()
            return
        }
        settled = true
        let resume = continuation
        continuation = nil
        var stopNow: (() -> Void)?
        if starting {
            // Keep stopHandler so start() can invoke it after execute returns.
        } else {
            if startBegan && !didStop {
                didStop = true
                stopNow = stopHandler
            }
            stopHandler = nil
        }
        lock.unlock()
        stopNow?()
        resume?.resume(throwing: CancellationError())
    }

    private func clearLifecycleClosuresLocked() {
        continuation = nil
        stopHandler = nil
    }
}

/// Deterministic probes for the register → start gap. Production callers use the default.
public struct QueryLifecycleHooks {
    /// Invoked after continuation registration and before `start`, outside the lock.
    public var afterRegisterBeforeStart: (() -> Void)?

    public init(afterRegisterBeforeStart: (() -> Void)? = nil) {
        self.afterRegisterBeforeStart = afterRegisterBeforeStart
    }
}

/// Shared cancellation-handler + install wiring used by `HealthKitQueryExecutor.run`
/// (fresh state) and `runStreaming` (caller-owned state). Tests drive both paths
/// with fake start/stop closures.
public enum CancellableQueryRunner {
    public static func run<Success>(
        _ body: (CancellableQueryState<Success>, CheckedContinuation<Success, Error>) -> Void
    ) async throws -> Success {
        try await run(state: CancellableQueryState<Success>(), body)
    }

    public static func run<Success>(
        state: CancellableQueryState<Success>,
        _ body: (CancellableQueryState<Success>, CheckedContinuation<Success, Error>) -> Void
    ) async throws -> Success {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                body(state, continuation)
            }
        } onCancel: {
            state.cancel()
        }
    }
}

public enum CancellationDetection {
    public static func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if let urlError = error as? URLError, urlError.code == .cancelled { return true }
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled { return true }
        return false
    }
}
