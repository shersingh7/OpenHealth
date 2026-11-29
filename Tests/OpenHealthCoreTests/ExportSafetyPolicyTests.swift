// XCTest provided by MiniXCTest in this target
import Foundation
@testable import OpenHealthCore

final class ExportSafetyPolicyTests: XCTestCase {
    func testAtLimitIsAllowed() throws {
        let policy = ExportSafetyPolicy(maxSerializedRecords: 2, maxECGVoltagePoints: 10, maxRoutePoints: 10)
        let snapshot = HealthDataSnapshot(
            quantityRecords: [TestFixtures.sampleQuantity(), TestFixtures.sampleQuantity()]
        )
        try policy.evaluate(snapshot: snapshot)
    }

    func testOverLimitThrowsAndDoesNotTruncate() {
        let policy = ExportSafetyPolicy(maxSerializedRecords: 1, maxECGVoltagePoints: 10, maxRoutePoints: 10)
        let snapshot = HealthDataSnapshot(
            quantityRecords: [TestFixtures.sampleQuantity(), TestFixtures.sampleQuantity()]
        )
        XCTAssertThrowsError(try policy.evaluate(snapshot: snapshot)) { error in
            guard case ExportSafetyError.serializedRecordBudgetExceeded(let count, let limit) = error else {
                XCTFail("wrong error \(error)")
                return
            }
            XCTAssertEqual(count, 2)
            XCTAssertEqual(limit, 1)
        }
    }

    func testAggregateMetricsCountTowardGlobalCap() {
        let policy = ExportSafetyPolicy(maxSerializedRecords: 2, maxECGVoltagePoints: 100, maxRoutePoints: 100)
        let snapshot = HealthDataSnapshot(
            quantityRecords: [TestFixtures.sampleQuantity()],
            categoryRecords: [TestFixtures.sampleCategory()],
            workouts: [TestFixtures.sampleWorkout(withRoute: false)]
        )
        XCTAssertThrowsError(try policy.evaluate(snapshot: snapshot))
    }

    func testHugeRouteExceedsPointBudget() {
        let policy = ExportSafetyPolicy(maxSerializedRecords: 50, maxECGVoltagePoints: 50, maxRoutePoints: 1)
        let workout = TestFixtures.sampleWorkout(withRoute: true)
        XCTAssertEqual(workout.routePoints?.count, 2)
        let snapshot = HealthDataSnapshot(workouts: [workout])
        XCTAssertThrowsError(try policy.evaluate(snapshot: snapshot)) { error in
            guard case ExportSafetyError.routePointBudgetExceeded = error else {
                XCTFail("wrong error \(error)")
                return
            }
        }
    }

    func testHugeECGExceedsPointBudget() {
        let policy = ExportSafetyPolicy(maxSerializedRecords: 50, maxECGVoltagePoints: 1, maxRoutePoints: 50)
        let ecg = ECGRecord(
            id: UUID(),
            startDate: TestFixtures.fixedNow,
            endDate: TestFixtures.fixedNow,
            voltagePoints: [
                ECGVoltagePoint(timeSinceSampleStart: 0, voltage: 0.1),
                ECGVoltagePoint(timeSinceSampleStart: 0.01, voltage: 0.2)
            ]
        )
        XCTAssertThrowsError(try policy.evaluate(snapshot: HealthDataSnapshot(electrocardiograms: [ecg])))
    }

    func testBudgetTrackerOverflowOnConsume() async throws {
        let tracker = ExportBudgetTracker(policy: ExportSafetyPolicy(maxSerializedRecords: 2, maxECGVoltagePoints: 2, maxRoutePoints: 2))
        let limit = await tracker.sampleQueryLimit()
        XCTAssertEqual(limit, 3)
        try await tracker.consumeRecords(2)
        do {
            try await tracker.consumeRecords(1)
            XCTFail("expected overflow")
        } catch is ExportSafetyError {
            // expected
        }
    }

    func testGuidanceDoesNotMutateSelection() {
        let request = ExportRequest(range: .allTime, includeWorkoutRoutes: true, includeECGWaveforms: true)
        let messages = ExportSafetyPolicy.default.guidance(for: request)
        XCTAssertGreaterThan(messages.count, 0)
        if case .allTime = request.range {
            // unchanged
        } else {
            XCTFail("range was mutated")
        }
        XCTAssertTrue(request.includeWorkoutRoutes)
        XCTAssertTrue(request.includeECGWaveforms)
        _ = request
    }
}
