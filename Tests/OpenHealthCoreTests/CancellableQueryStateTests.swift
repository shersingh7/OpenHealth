// XCTest provided by MiniXCTest in this target
import Foundation
@testable import OpenHealthCore

final class CancellableQueryStateTests: XCTestCase {
    func testCancelBeforeStartResumesOnceAndDoesNotStop() async throws {
        let state = CancellableQueryState<Int>()
        var stopCount = 0
        var executeCount = 0
        state.cancel()
        do {
            let _: Int = try await withCheckedThrowingContinuation { continuation in
                let shouldExecute = state.registerContinuation(continuation, stop: { stopCount += 1 })
                XCTAssertFalse(shouldExecute)
                state.start { executeCount += 1 }
            }
            XCTFail("expected CancellationError")
        } catch is CancellationError {
            // expected
        }
        XCTAssertEqual(stopCount, 0)
        XCTAssertEqual(executeCount, 0)
        state.complete(.success(1))
        XCTAssertEqual(stopCount, 0)
    }

    func testCallbackBeforeCancelWins() async throws {
        let state = CancellableQueryState<Int>()
        let value: Int = try await withCheckedThrowingContinuation { continuation in
            let shouldExecute = state.registerContinuation(continuation, stop: {})
            XCTAssertTrue(shouldExecute)
            state.complete(.success(42))
            state.cancel()
        }
        XCTAssertEqual(value, 42)
    }

    func testCancelBeforeCallbackSettlesAndStopsOnce() async throws {
        let state = CancellableQueryState<Int>()
        var stopCount = 0
        let enteredStart = Barrier()
        let finishStart = Barrier()
        let task = Task {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Int, Error>) in
                let shouldExecute = state.registerContinuation(continuation, stop: { stopCount += 1 })
                XCTAssertTrue(shouldExecute)
                state.start {
                    enteredStart.signal()
                    finishStart.wait()
                }
            }
        }
        enteredStart.wait()
        state.cancel()
        state.cancel()
        state.complete(.success(9))
        finishStart.signal()
        do {
            _ = try await task.value
            XCTFail("expected CancellationError")
        } catch is CancellationError {
            XCTAssertEqual(stopCount, 1)
        }
    }

    func testRepeatedCompletionResumesOnce() async throws {
        let state = CancellableQueryState<Int>()
        let value: Int = try await withCheckedThrowingContinuation { continuation in
            _ = state.registerContinuation(continuation, stop: {})
            state.complete(.success(1))
            state.complete(.success(2))
            state.complete(.failure(CocoaError(.fileReadUnknown)))
        }
        XCTAssertEqual(value, 1)
    }

    func testCallbackAfterStopIsIgnored() async throws {
        let state = CancellableQueryState<Int>()
        var stopCount = 0
        do {
            _ = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Int, Error>) in
                _ = state.registerContinuation(continuation, stop: { stopCount += 1 })
                state.start {}
                state.cancel()
            }
            XCTFail("expected CancellationError")
        } catch is CancellationError {
            state.complete(.success(5))
            XCTAssertEqual(stopCount, 1)
        }
    }

    func testCompleteBeforeRegisterResumesPending() async throws {
        let state = CancellableQueryState<Int>()
        state.complete(.success(7))
        let value: Int = try await withCheckedThrowingContinuation { continuation in
            let shouldExecute = state.registerContinuation(continuation, stop: {})
            XCTAssertFalse(shouldExecute)
            state.start { XCTFail("must not start after pending completion") }
        }
        XCTAssertEqual(value, 7)
    }

    func testIsAcceptingUpdatesFalseAfterCancel() {
        let state = CancellableQueryState<Int>()
        XCTAssertTrue(state.isAcceptingUpdates())
        state.cancel()
        XCTAssertFalse(state.isAcceptingUpdates())
        XCTAssertTrue(state.isCancelled)
    }

    func testCancelBetweenRegisterAndStartDoesNotExecuteOrStop() async throws {
        let state = CancellableQueryState<Int>()
        var stopCount = 0
        var executeCount = 0
        do {
            _ = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Int, Error>) in
                let shouldExecute = state.registerContinuation(continuation, stop: { stopCount += 1 })
                XCTAssertTrue(shouldExecute)
                state.cancel()
                state.start { executeCount += 1 }
            }
            XCTFail("expected CancellationError")
        } catch is CancellationError {
            XCTAssertEqual(executeCount, 0)
            XCTAssertEqual(stopCount, 0)
        }
    }

    func testCancelDuringStartStopsAfterStartCompletes() async throws {
        let state = CancellableQueryState<Int>()
        var stopCount = 0
        var executeCount = 0
        var sawStopDuringStart = false
        let enteredStart = Barrier()
        let finishStart = Barrier()
        let task = Task {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Int, Error>) in
                state.install(continuation, start: {
                    executeCount += 1
                    enteredStart.signal()
                    finishStart.wait()
                    sawStopDuringStart = stopCount > 0
                }, stop: {
                    stopCount += 1
                })
            }
        }
        enteredStart.wait()
        state.cancel()
        finishStart.signal()
        do {
            _ = try await task.value
            XCTFail("expected CancellationError")
        } catch is CancellationError {
            XCTAssertEqual(executeCount, 1)
            XCTAssertEqual(stopCount, 1)
            XCTAssertFalse(sawStopDuringStart)
        }
    }

    func testSynchronousCompletionDuringStartResumesAndDoesNotStop() async throws {
        let state = CancellableQueryState<Int>()
        var stopCount = 0
        var executeCount = 0
        let value: Int = try await withCheckedThrowingContinuation { continuation in
            state.install(continuation, start: {
                executeCount += 1
                state.complete(.success(11))
            }, stop: {
                stopCount += 1
            })
        }
        XCTAssertEqual(value, 11)
        XCTAssertEqual(executeCount, 1)
        XCTAssertEqual(stopCount, 0)
        state.cancel()
        XCTAssertEqual(stopCount, 0)
    }

    func testSynchronousCompletionIgnoresReentrantCancelDuringStart() async throws {
        let state = CancellableQueryState<Int>()
        var stopCount = 0
        let value: Int = try await withCheckedThrowingContinuation { continuation in
            state.install(continuation, start: {
                state.complete(.success(3))
                state.cancel()
            }, stop: {
                stopCount += 1
            })
        }
        XCTAssertEqual(value, 3)
        XCTAssertEqual(stopCount, 0)
    }

    func testReentrantCompleteFromStopIsIgnored() async throws {
        let state = CancellableQueryState<Int>()
        var stopCount = 0
        var completeDuringStop = false
        do {
            _ = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Int, Error>) in
                state.install(continuation, start: {}, stop: {
                    stopCount += 1
                    state.complete(.success(99))
                    completeDuringStop = true
                })
                state.cancel()
            }
            XCTFail("expected CancellationError")
        } catch is CancellationError {
            XCTAssertEqual(stopCount, 1)
            XCTAssertTrue(completeDuringStop)
        }
    }

    func testWeakTokenReleasedAfterSuccess() async throws {
        let state = CancellableQueryState<Int>()
        weak var token: LifetimeToken?
        let value: Int = try await withCheckedThrowingContinuation { continuation in
            let t = LifetimeToken()
            token = t
            state.install(continuation, start: {
                state.complete(.success(1))
            }, stop: {
                t.nop()
            })
        }
        XCTAssertEqual(value, 1)
        XCTAssertNil(token)
        XCTAssertFalse(state.isCancelled)
    }

    func testWeakTokenReleasedAfterFailure() async throws {
        let state = CancellableQueryState<Int>()
        weak var token: LifetimeToken?
        do {
            _ = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Int, Error>) in
                let t = LifetimeToken()
                token = t
                state.install(continuation, start: {
                    state.complete(.failure(CocoaError(.fileReadUnknown)))
                }, stop: {
                    t.nop()
                })
            }
            XCTFail("expected failure")
        } catch {
            XCTAssertNil(token)
            XCTAssertFalse(state.isCancelled)
        }
    }

    func testWeakTokenReleasedAfterCancel() async throws {
        let state = CancellableQueryState<Int>()
        weak var token: LifetimeToken?
        do {
            _ = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Int, Error>) in
                let t = LifetimeToken()
                token = t
                state.install(continuation, start: {}, stop: {
                    t.nop()
                })
                state.cancel()
            }
            XCTFail("expected CancellationError")
        } catch is CancellationError {
            XCTAssertNil(token)
            XCTAssertTrue(state.isCancelled)
        }
    }

    func testRunnerRunPathCancelBetweenRegisterAndStart() async throws {
        var executeCount = 0
        var stopCount = 0
        do {
            let _: Int = try await CancellableQueryRunner.run { state, continuation in
                state.install(
                    continuation,
                    start: { executeCount += 1 },
                    stop: { stopCount += 1 },
                    hooks: QueryLifecycleHooks(afterRegisterBeforeStart: {
                        state.cancel()
                    })
                )
            }
            XCTFail("expected CancellationError")
        } catch is CancellationError {
            XCTAssertEqual(executeCount, 0)
            XCTAssertEqual(stopCount, 0)
        }
    }

    func testRunnerRunPathCancelBetweenRegisterAndStartViaTask() async throws {
        let state = CancellableQueryState<Int>()
        var executeCount = 0
        var stopCount = 0
        let registered = Barrier()
        let allowStart = Barrier()
        let task = Task {
            try await CancellableQueryRunner.run(state: state) { state, continuation in
                state.install(
                    continuation,
                    start: { executeCount += 1 },
                    stop: { stopCount += 1 },
                    hooks: QueryLifecycleHooks(afterRegisterBeforeStart: {
                        registered.signal()
                        allowStart.wait()
                    })
                )
            }
        }
        registered.wait()
        defer { allowStart.signal() }
        task.cancel()
        waitUntilCancelled(state)
        allowStart.signal()
        do {
            _ = try await task.value
            XCTFail("expected CancellationError")
        } catch is CancellationError {
            XCTAssertEqual(executeCount, 0)
            XCTAssertEqual(stopCount, 0)
        }
    }

    func testRunnerStreamingPathCancelDuringStart() async throws {
        let state = CancellableQueryState<Int>()
        var executeCount = 0
        var stopCount = 0
        var sawStopDuringStart = false
        let enteredStart = Barrier()
        let finishStart = Barrier()
        let task = Task {
            try await CancellableQueryRunner.run(state: state) { state, continuation in
                state.install(continuation, start: {
                    executeCount += 1
                    enteredStart.signal()
                    finishStart.wait()
                    sawStopDuringStart = stopCount > 0
                }, stop: {
                    stopCount += 1
                })
            }
        }
        enteredStart.wait()
        state.cancel()
        finishStart.signal()
        do {
            _ = try await task.value
            XCTFail("expected CancellationError")
        } catch is CancellationError {
            XCTAssertEqual(executeCount, 1)
            XCTAssertEqual(stopCount, 1)
            XCTAssertFalse(sawStopDuringStart)
        }
    }

    func testRunnerRunPathSynchronousCompletionReleasesStopHandler() async throws {
        let state = CancellableQueryState<Int>()
        weak var token: LifetimeToken?
        let value: Int = try await CancellableQueryRunner.run(state: state) { state, continuation in
            let t = LifetimeToken()
            token = t
            state.install(continuation, start: {
                state.complete(.success(8))
            }, stop: {
                t.nop()
            })
        }
        XCTAssertEqual(value, 8)
        XCTAssertNil(token)
        state.cancel()
        XCTAssertNil(token)
    }

    func testRunnerStreamingPathSynchronousCompletion() async throws {
        let state = CancellableQueryState<[Int]>()
        var stopCount = 0
        let value: [Int] = try await CancellableQueryRunner.run(state: state) { state, continuation in
            state.install(continuation, start: {
                state.complete(.success([1, 2]))
            }, stop: {
                stopCount += 1
            })
        }
        XCTAssertEqual(value, [1, 2])
        XCTAssertEqual(stopCount, 0)
        XCTAssertFalse(state.isAcceptingUpdates())
    }

    func testRunnerRunPathFailureReleasesStopHandler() async throws {
        weak var token: LifetimeToken?
        do {
            let _: Int = try await CancellableQueryRunner.run { state, continuation in
                let t = LifetimeToken()
                token = t
                state.install(continuation, start: {
                    state.complete(.failure(CocoaError(.fileReadCorruptFile)))
                }, stop: {
                    t.nop()
                })
            }
            XCTFail("expected failure")
        } catch {
            XCTAssertTrue(error is CocoaError)
            XCTAssertNil(token)
        }
    }
}

private final class LifetimeToken {
    func nop() {}
}

private final class Barrier {
    private let sem = DispatchSemaphore(value: 0)

    func signal() {
        sem.signal()
    }

    func wait(file: StaticString = #filePath, line: UInt = #line) {
        if sem.wait(timeout: .now() + 5) == .timedOut {
            XCTFail("barrier timed out", file: file, line: line)
        }
    }
}

private func waitUntilCancelled<T>(
    _ state: CancellableQueryState<T>,
    file: StaticString = #filePath,
    line: UInt = #line
) {
    let deadline = Date().addingTimeInterval(5)
    while !state.isCancelled && Date() < deadline {
        Thread.sleep(forTimeInterval: 0.001)
    }
    if !state.isCancelled {
        XCTFail("timed out waiting for cancellation", file: file, line: line)
    }
}
