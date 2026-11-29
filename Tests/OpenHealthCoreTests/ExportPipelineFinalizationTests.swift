// XCTest provided by MiniXCTest in this target
import Foundation
@testable import OpenHealthCore

final class ExportPipelineFinalizationTests: XCTestCase {
    private func utcCalendar() -> Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }

    func testValidationFailureWritesExactlyOneHistoryEntry() async throws {
        let health = FakeHealthDataSource()
        let history = FakeHistoryRepository()
        let pipeline = ExportPipelineCoordinator(
            healthDataSource: health,
            secretStore: FakeSecretStore(),
            historyRepository: history,
            clock: FixedClock(TestFixtures.fixedNow),
            calendar: utcCalendar(),
            destinationClients: [:]
        )
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let request = ExportRequest(
            name: "Bad",
            selection: .explicit([]),
            range: .today,
            format: .json,
            destinationIDs: []
        )
        let report = await pipeline.run(context: .init(request: request, destinations: [], temporaryDirectory: tmp))
        XCTAssertEqual(report.outcome, .failure)
        let count = try await history.count()
        XCTAssertEqual(count, 1)
        let fetchCount = await health.fetchCallCount
        XCTAssertEqual(fetchCount, 0)
    }

    func testHistoryAppendFailureDoesNotRecastSuccess() async throws {
        let health = FakeHealthDataSource(snapshot: HealthDataSnapshot(
            quantityRecords: [TestFixtures.sampleQuantity()]
        ))
        let history = FakeHistoryRepository()
        await history.setFailAppend(true)
        let dest = FakeDestinationClient()
        let local = ExportDestination.defaultLocal()
        let pipeline = ExportPipelineCoordinator(
            healthDataSource: health,
            secretStore: FakeSecretStore(),
            historyRepository: history,
            clock: FixedClock(TestFixtures.fixedNow),
            calendar: utcCalendar(),
            destinationClients: [.localFiles: dest]
        )
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let request = ExportRequest(
            name: "PersistFail",
            selection: .explicit(["HKQuantityTypeIdentifierStepCount"]),
            range: .last24Hours,
            format: .json,
            destinationIDs: [local.id]
        )
        let report = await pipeline.run(context: .init(request: request, destinations: [local], temporaryDirectory: tmp))
        defer { try? FileManager.default.removeItem(at: tmp) }
        XCTAssertEqual(report.outcome, .completeSuccess)
        XCTAssertTrue(report.warnings.contains(where: { $0.code == "history_append_failed" }))
        XCTAssertTrue(report.destinationResults[0].success)
    }
}
