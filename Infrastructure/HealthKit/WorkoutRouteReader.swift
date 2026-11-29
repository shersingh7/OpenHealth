import Foundation
import HealthKit
import CoreLocation

/// Executes HKWorkoutRouteQuery correctly: accumulates all batches until done,
/// resumes continuation once, honors cancellation, and fails (does not truncate)
/// when the route-point budget is exceeded.
actor WorkoutRouteReader {
    private let healthStore: HKHealthStore

    init(healthStore: HKHealthStore) {
        self.healthStore = healthStore
    }

    func fetchRoutePoints(for workout: HKWorkout, budget: ExportBudgetTracker) async throws -> [RoutePointRecord] {
        try Task.checkCancellation()

        let routeType = HKSeriesType.workoutRoute()
        let predicate = HKQuery.predicateForObjects(from: workout)
        let sampleLimit = await budget.sampleQueryLimit()

        let routes: [HKWorkoutRoute] = try await HealthKitQueryExecutor.run(store: healthStore) { completion in
            HKSampleQuery(
                sampleType: routeType,
                predicate: predicate,
                limit: sampleLimit,
                sortDescriptors: [NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)]
            ) { _, samples, error in
                if let error {
                    completion(.failure(error))
                    return
                }
                completion(.success((samples as? [HKWorkoutRoute]) ?? []))
            }
        }

        try Task.checkCancellation()
        guard !routes.isEmpty else { return [] }

        var allLocations: [CLLocation] = []
        for route in routes {
            try Task.checkCancellation()
            let locations = try await fetchLocations(for: route, budget: budget)
            try await budget.consumeRoutePoints(locations.count)
            allLocations.append(contentsOf: locations)
        }
        return HealthKitRecordMapper.routePoints(from: allLocations)
    }

    private func fetchLocations(for route: HKWorkoutRoute, budget: ExportBudgetTracker) async throws -> [CLLocation] {
        let allowance = await budget.remainingRoutePointAllowance()
        let state = CancellableQueryState<[CLLocation]>()
        let accumulator = RouteLocationAccumulator(maxPoints: allowance, state: state)

        return try await HealthKitQueryExecutor.runStreaming(store: healthStore, state: state) { state in
            HKWorkoutRouteQuery(route: route) { _, locationsOrNil, done, error in
                guard state.isAcceptingUpdates() else { return }
                if let error {
                    state.complete(.failure(error))
                    return
                }
                do {
                    if let finished = try accumulator.consume(
                        locations: locationsOrNil ?? [],
                        done: done
                    ) {
                        state.complete(.success(finished))
                    }
                } catch {
                    state.complete(.failure(error))
                }
            }
        }
    }
}

/// Serializes state shared by potentially concurrent HealthKit route callbacks.
private final class RouteLocationAccumulator: @unchecked Sendable {
    private let lock = NSLock()
    private var locations: [CLLocation] = []
    private var finished = false
    private let maxPoints: Int
    private let state: CancellableQueryState<[CLLocation]>

    init(maxPoints: Int, state: CancellableQueryState<[CLLocation]>) {
        self.maxPoints = maxPoints
        self.state = state
    }

    func consume(locations newLocations: [CLLocation], done: Bool) throws -> [CLLocation]? {
        lock.lock()
        defer { lock.unlock() }
        guard !finished else { return nil }
        if !state.isAcceptingUpdates() {
            finished = true
            return nil
        }
        if locations.count + newLocations.count > maxPoints {
            finished = true
            throw ExportSafetyError.routePointBudgetExceeded(
                count: locations.count + newLocations.count,
                limit: maxPoints
            )
        }
        locations.append(contentsOf: newLocations)
        guard done else { return nil }
        finished = true
        return locations
    }
}
