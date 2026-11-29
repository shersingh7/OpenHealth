import Foundation
import HealthKit

/// Bridges `CancellableQueryState` to `HKHealthStore.execute` / `stop`.
/// Both paths use `CancellableQueryRunner` so cancellation before start
/// cannot execute, and cancellation during start stops after execute returns.
enum HealthKitQueryExecutor {
    static func run<Success>(
        store: HKHealthStore,
        makeQuery: (@escaping (Result<Success, Error>) -> Void) -> HKQuery
    ) async throws -> Success {
        try await CancellableQueryRunner.run { state, continuation in
            let query = makeQuery { result in
                state.complete(result)
            }
            state.install(continuation, start: {
                store.execute(query)
            }, stop: {
                store.stop(query)
            })
        }
    }

    static func runStreaming<Success>(
        store: HKHealthStore,
        state: CancellableQueryState<Success>,
        makeQuery: (CancellableQueryState<Success>) -> HKQuery
    ) async throws -> Success {
        try await CancellableQueryRunner.run(state: state) { state, continuation in
            let query = makeQuery(state)
            state.install(continuation, start: {
                store.execute(query)
            }, stop: {
                store.stop(query)
            })
        }
    }
}
