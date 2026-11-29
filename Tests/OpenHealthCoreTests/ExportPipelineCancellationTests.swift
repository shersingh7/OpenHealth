// XCTest provided by MiniXCTest in this target
import Foundation
@testable import OpenHealthCore

final class ExportPipelineCancellationTests: XCTestCase {
    private func utcCalendar() -> Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }

    func testCancelBeforeFetch() async throws {
        let health = FakeHealthDataSource(snapshot: HealthDataSnapshot(quantityRecords: [TestFixtures.sampleQuantity()]))
        await health.setHold(true)
        let dest = FakeDestinationClient()
        let history = FakeHistoryRepository()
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
            name: "CancelBefore",
            selection: .explicit(["HKQuantityTypeIdentifierStepCount"]),
            range: .last24Hours,
            format: .json,
            destinationIDs: [local.id]
        )
        let task = Task {
            await pipeline.run(context: .init(request: request, destinations: [local], temporaryDirectory: tmp))
        }
        task.cancel()
        let report = await task.value
        defer { try? FileManager.default.removeItem(at: tmp) }
        XCTAssertEqual(report.outcome, .cancelled)
        let destCalls = await dest.callCount
        XCTAssertEqual(destCalls, 0)
        let historyCount = try await history.count()
        XCTAssertEqual(historyCount, 1)
    }

    func testCancelDuringFetch() async throws {
        let health = FakeHealthDataSource(snapshot: HealthDataSnapshot(quantityRecords: [TestFixtures.sampleQuantity()]))
        await health.setHold(true)
        let dest = FakeDestinationClient()
        let history = FakeHistoryRepository()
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
            name: "CancelFetch",
            selection: .explicit(["HKQuantityTypeIdentifierStepCount"]),
            range: .last24Hours,
            format: .json,
            destinationIDs: [local.id]
        )
        let task = Task {
            await pipeline.run(context: .init(request: request, destinations: [local], temporaryDirectory: tmp))
        }
        await health.waitUntilFetchStarts()
        task.cancel()
        let report = await task.value
        defer { try? FileManager.default.removeItem(at: tmp) }
        XCTAssertEqual(report.outcome, .cancelled)
        let destCalls = await dest.callCount
        XCTAssertEqual(destCalls, 0)
        let historyCount = try await history.count()
        XCTAssertEqual(historyCount, 1)
    }

    func testCancelBetweenDestinationsPreservesFirstSuccess() async throws {
        let health = FakeHealthDataSource(snapshot: HealthDataSnapshot(quantityRecords: [TestFixtures.sampleQuantity()]))
        let first = FakeDestinationClient()
        let second = HoldableDestinationClient()
        await second.setHold(true)
        let history = FakeHistoryRepository()
        let d1 = ExportDestination(kind: .localFiles, name: "Local", config: .localFiles(folderPath: nil))
        let d2 = ExportDestination(kind: .restAPI, name: "REST", config: .restAPI(
            endpoint: "https://example.invalid/upload",
            method: .POST,
            authMode: .none,
            secretRef: nil,
            apiKeyHeaderName: nil,
            customHeaders: [:]
        ))
        let pipeline = ExportPipelineCoordinator(
            healthDataSource: health,
            secretStore: FakeSecretStore(),
            historyRepository: history,
            clock: FixedClock(TestFixtures.fixedNow),
            calendar: utcCalendar(),
            destinationClients: [
                .localFiles: first,
                .restAPI: second
            ]
        )
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let request = ExportRequest(
            name: "CancelMid",
            selection: .explicit(["HKQuantityTypeIdentifierStepCount"]),
            range: .last24Hours,
            format: .json,
            destinationIDs: [d1.id, d2.id]
        )
        let task = Task {
            await pipeline.run(context: .init(request: request, destinations: [d1, d2], temporaryDirectory: tmp))
        }
        // Wait until the second destination has started (first already completed).
        var spins = 0
        while await second.callCount == 0 && spins < 200 {
            try await Task.sleep(nanoseconds: 5_000_000)
            spins += 1
        }
        task.cancel()
        let report = await task.value
        defer { try? FileManager.default.removeItem(at: tmp) }
        XCTAssertEqual(report.outcome, .cancelled)
        XCTAssertEqual(report.destinationResults.filter(\.success).count, 1)
        XCTAssertEqual(report.destinationResults[0].destinationName, "Local")
        XCTAssertTrue(report.destinationResults[0].success)
        XCTAssertNotNil(report.artifactURL)
        let secondCalls = await second.callCount
        XCTAssertEqual(secondCalls, 1)
        let historyCount = try await history.count()
        XCTAssertEqual(historyCount, 1)
    }

    func testPersonalBuildDoesNotFetchForUnsupportedICloudOnly() async throws {
        let health = FakeHealthDataSource(snapshot: HealthDataSnapshot(quantityRecords: [TestFixtures.sampleQuantity()]))
        let dest = FakeDestinationClient()
        let history = FakeHistoryRepository()
        let iCloud = ExportDestination(kind: .iCloudDrive, name: "iCloud", config: .iCloudDrive(folderPath: nil))
        let pipeline = ExportPipelineCoordinator(
            healthDataSource: health,
            secretStore: FakeSecretStore(),
            historyRepository: history,
            clock: FixedClock(TestFixtures.fixedNow),
            calendar: utcCalendar(),
            destinationClients: [.iCloudDrive: dest],
            capabilities: .personal
        )
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let request = ExportRequest(
            name: "iCloudOnly",
            selection: .explicit(["HKQuantityTypeIdentifierStepCount"]),
            range: .last24Hours,
            format: .json,
            destinationIDs: [iCloud.id]
        )
        let report = await pipeline.run(context: .init(request: request, destinations: [iCloud], temporaryDirectory: tmp))
        defer { try? FileManager.default.removeItem(at: tmp) }
        XCTAssertEqual(report.outcome, .failure)
        XCTAssertTrue(report.errorDescription?.contains("iCloud") == true)
        let fetches = await health.fetchCallCount
        XCTAssertEqual(fetches, 0)
        let destCalls = await dest.callCount
        XCTAssertEqual(destCalls, 0)
        XCTAssertEqual(report.destinationResults.count, 1)
        XCTAssertFalse(report.destinationResults[0].success)
    }

    func testPersonalBuildDoesNotFallbackICloudToLocal() async throws {
        let health = FakeHealthDataSource(snapshot: HealthDataSnapshot(quantityRecords: [TestFixtures.sampleQuantity()]))
        let localClient = FakeDestinationClient()
        let iCloudClient = FakeDestinationClient()
        let iCloud = ExportDestination(kind: .iCloudDrive, name: "iCloud", config: .iCloudDrive(folderPath: nil))
        let local = ExportDestination.defaultLocal()
        let pipeline = ExportPipelineCoordinator(
            healthDataSource: health,
            secretStore: FakeSecretStore(),
            historyRepository: FakeHistoryRepository(),
            clock: FixedClock(TestFixtures.fixedNow),
            calendar: utcCalendar(),
            destinationClients: [
                .localFiles: localClient,
                .iCloudDrive: iCloudClient
            ],
            capabilities: .personal
        )
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let request = ExportRequest(
            name: "Mixed",
            selection: .explicit(["HKQuantityTypeIdentifierStepCount"]),
            range: .last24Hours,
            format: .json,
            destinationIDs: [iCloud.id, local.id]
        )
        let report = await pipeline.run(context: .init(request: request, destinations: [iCloud, local], temporaryDirectory: tmp))
        defer { try? FileManager.default.removeItem(at: tmp) }
        XCTAssertEqual(report.outcome, .partialSuccess)
        XCTAssertEqual(report.destinationResults.count, 2)
        let iCloudResult = report.destinationResults.first { $0.destinationName == "iCloud" }
        XCTAssertEqual(iCloudResult?.success, false)
        XCTAssertTrue(iCloudResult?.errorDescription?.contains("Personal Team") == true || iCloudResult?.errorDescription?.contains("iCloud") == true)
        let localCalls = await localClient.callCount
        XCTAssertEqual(localCalls, 1)
        let iCloudCalls = await iCloudClient.callCount
        XCTAssertEqual(iCloudCalls, 0)
    }

    func testRejectedExportDoesNotCallDestination() async throws {
        var records: [QuantityRecord] = []
        for _ in 0..<5 {
            records.append(TestFixtures.sampleQuantity())
        }
        let health = FakeHealthDataSource(snapshot: HealthDataSnapshot(quantityRecords: records))
        let dest = FakeDestinationClient()
        let policy = ExportSafetyPolicy(maxSerializedRecords: 2, maxECGVoltagePoints: 10, maxRoutePoints: 10)
        let local = ExportDestination.defaultLocal()
        let pipeline = ExportPipelineCoordinator(
            healthDataSource: health,
            secretStore: FakeSecretStore(),
            historyRepository: FakeHistoryRepository(),
            clock: FixedClock(TestFixtures.fixedNow),
            calendar: utcCalendar(),
            destinationClients: [.localFiles: dest],
            safetyPolicy: policy
        )
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let request = ExportRequest(
            name: "OverBudget",
            selection: .explicit(["HKQuantityTypeIdentifierStepCount"]),
            range: .last24Hours,
            format: .json,
            destinationIDs: [local.id]
        )
        let report = await pipeline.run(context: .init(request: request, destinations: [local], temporaryDirectory: tmp))
        defer { try? FileManager.default.removeItem(at: tmp) }
        XCTAssertEqual(report.outcome, .failure)
        XCTAssertTrue(report.errorDescription?.contains("budget") == true)
        let destCalls = await dest.callCount
        XCTAssertEqual(destCalls, 0)
    }
}

extension FakeHealthDataSource {
    func setHold(_ value: Bool) {
        holdFetchUntilReleased = value
    }
}

extension HoldableDestinationClient {
    func setHold(_ value: Bool) {
        holdUntilReleased = value
    }
}
