import Foundation
@testable import OpenHealthCore

// MARK: - Fake Health Data Source

actor FakeHealthDataSource: HealthDataSource {
    var access: HealthAccessState
    var snapshot: HealthDataSnapshot
    var coverage: DataCoverageSnapshot
    var fetchCallCount = 0
    private(set) var lastQueryOptions: HealthQueryOptions?
    var shouldThrow: Error?
    var fetchDelayNanoseconds: UInt64 = 0
    private var fetchHold: CheckedContinuation<Void, Never>?
    private var fetchStarted: CheckedContinuation<Void, Never>?
    var holdFetchUntilReleased = false

    init(
        access: HealthAccessState = HealthAccessState(
            isHealthDataAvailable: true,
            requestState: .previouslyRequested
        ),
        snapshot: HealthDataSnapshot = HealthDataSnapshot(),
        coverage: DataCoverageSnapshot? = nil
    ) {
        self.access = access
        self.snapshot = snapshot
        self.coverage = coverage ?? DataCoverageSnapshot(
            scannedAt: Date(timeIntervalSince1970: 1_700_000_000),
            detectedMetricIDs: [],
            supportedMetricCount: HealthMetricCatalogCore.allMetrics.count
        )
    }

    nonisolated func supportedMetricIDs() -> Set<String> {
        HealthMetricCatalogCore.supportedQuantityIDs.union(HealthMetricCatalogCore.supportedCategoryIDs)
    }

    func accessState() async -> HealthAccessState { access }

    func requestReadAccess() async throws -> HealthAccessState {
        access = HealthAccessState(
            isHealthDataAvailable: true,
            requestState: .previouslyRequested,
            lastRequestedAt: Date(timeIntervalSince1970: 1_700_000_100)
        )
        return access
    }

    func fetchSnapshot(options: HealthQueryOptions) async throws -> HealthDataSnapshot {
        fetchCallCount += 1
        lastQueryOptions = options
        if let waiter = fetchStarted {
            fetchStarted = nil
            waiter.resume()
        }
        try Task.checkCancellation()
        if fetchDelayNanoseconds > 0 {
            try await Task.sleep(nanoseconds: fetchDelayNanoseconds)
        }
        if holdFetchUntilReleased {
            await withTaskCancellationHandler {
                await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                    if Task.isCancelled {
                        cont.resume()
                    } else {
                        fetchHold = cont
                    }
                }
            } onCancel: {
                Task { await self.releaseFetch() }
            }
        }
        try Task.checkCancellation()
        if let shouldThrow { throw shouldThrow }
        return snapshot
    }

    func waitUntilFetchStarts() async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            if fetchCallCount > 0 {
                cont.resume()
            } else {
                fetchStarted = cont
            }
        }
    }

    func releaseFetch() {
        fetchHold?.resume()
        fetchHold = nil
        holdFetchUntilReleased = false
    }

    func scanCoverage(interval: DateInterval) async throws -> DataCoverageSnapshot {
        coverage
    }

    func setSnapshot(_ snapshot: HealthDataSnapshot) {
        self.snapshot = snapshot
    }
}

// MARK: - Fake Secret Store

actor FakeSecretStore: SecretStore {
    private var storage: [String: String] = [:]

    func save(secret: String, for reference: SecretReference) async throws {
        storage[reference.id] = secret
    }

    func load(reference: SecretReference) async throws -> String {
        guard let value = storage[reference.id] else { throw SecretStoreError.notFound }
        return value
    }

    func delete(reference: SecretReference) async throws {
        storage.removeValue(forKey: reference.id)
    }

    func exists(reference: SecretReference) async -> Bool {
        storage[reference.id] != nil
    }
}

// MARK: - Fake History Repository

actor FakeHistoryRepository: ExportHistoryRepository {
    var entries: [ExportHistoryEntry] = []
    var shouldFailAppend = false

    func loadRecent(limit: Int) async throws -> [ExportHistoryEntry] {
        Array(entries.suffix(limit).reversed())
    }

    func append(_ entry: ExportHistoryEntry) async throws {
        if shouldFailAppend {
            throw CocoaError(.fileWriteUnknown)
        }
        entries.append(entry)
        if entries.count > 200 {
            entries.removeFirst(entries.count - 200)
        }
    }

    func clear() async throws {
        entries.removeAll()
    }

    func count() async throws -> Int { entries.count }

    func setFailAppend(_ value: Bool) {
        shouldFailAppend = value
    }
}

// MARK: - Fake Automation Repository

actor FakeAutomationRepository: AutomationRepository {
    var items: [Automation] = []
    var shouldFailUpdate = false
    var updateCallCount = 0

    func loadAll() async throws -> [Automation] { items }

    func saveAll(_ automations: [Automation]) async throws {
        items = automations
    }

    func upsert(_ automation: Automation) async throws {
        if let idx = items.firstIndex(where: { $0.id == automation.id }) {
            items[idx] = automation
        } else {
            items.append(automation)
        }
    }

    func delete(id: UUID) async throws {
        items.removeAll { $0.id == id }
    }

    func automation(id: UUID) async throws -> Automation? {
        items.first { $0.id == id }
    }

    func updateIfPresent(id: UUID, _ body: @Sendable (inout Automation) -> Void) async throws -> Bool {
        updateCallCount += 1
        if shouldFailUpdate {
            throw CocoaError(.fileWriteUnknown)
        }
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return false }
        var item = items[idx]
        body(&item)
        items[idx] = item
        return true
    }

    func setFailUpdate(_ value: Bool) {
        shouldFailUpdate = value
    }
}

// MARK: - Fake Destination Client

actor FakeDestinationClient: ExportDestinationClient {
    var results: [DestinationDeliveryOutcome] = [
        DestinationDeliveryOutcome(success: true, finalURL: URL(fileURLWithPath: "/tmp/export"), bytesWritten: 100)
    ]
    var callCount = 0
    var lastRequest: DestinationDeliveryRequest?

    func deliver(_ request: DestinationDeliveryRequest) async throws -> DestinationDeliveryOutcome {
        callCount += 1
        lastRequest = request
        if results.isEmpty {
            return DestinationDeliveryOutcome(success: true, finalURL: request.artifactURL, bytesWritten: 1)
        }
        let index = min(callCount - 1, results.count - 1)
        return results[index]
    }

    func setResults(_ results: [DestinationDeliveryOutcome]) {
        self.results = results
        callCount = 0
    }
}

// MARK: - Fake Background Scheduler

final class FakeBackgroundScheduler: BackgroundTaskScheduling, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var submitted: [BackgroundTaskRequest] = []
    private(set) var cancelled: [String] = []
    var throwOnSubmit: Error?

    func submit(_ request: BackgroundTaskRequest) throws {
        lock.lock()
        defer { lock.unlock() }
        if let throwOnSubmit { throw throwOnSubmit }
        submitted.removeAll { $0.identifier == request.identifier }
        submitted.append(request)
    }

    func cancel(identifier: String) {
        lock.lock()
        defer { lock.unlock() }
        cancelled.append(identifier)
        submitted.removeAll { $0.identifier == identifier }
    }

    func cancelAll() {
        lock.lock()
        defer { lock.unlock() }
        submitted.removeAll()
    }

    var pendingCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return submitted.count
    }

    var latest: BackgroundTaskRequest? {
        lock.lock()
        defer { lock.unlock() }
        return submitted.last
    }
}

// MARK: - Fake Settings Store

actor FakeSettingsStore: SettingsStore {
    var settings: AppSettings = .default

    func load() async -> AppSettings { settings }

    func save(_ settings: AppSettings) async throws {
        self.settings = settings
    }
}

// MARK: - Fake export runner / notifications

actor SuspendableExportRunner: ExportRunning {
    var runCount = 0
    var lastRequest: ExportRequest?
    var reports: [ExportReport] = []
    var holdUntilReleased = true
    private var hold: CheckedContinuation<Void, Never>?
    private var started: CheckedContinuation<Void, Never>?

    func run(
        request: ExportRequest,
        destinations: [ExportDestination],
        automationID: UUID?,
        automationName: String?,
        progress: (@Sendable (ExportProgress) -> Void)?
    ) async -> ExportReport {
        runCount += 1
        lastRequest = request
        if let started {
            self.started = nil
            started.resume()
        }
        if holdUntilReleased {
            await withTaskCancellationHandler {
                await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                    if Task.isCancelled {
                        cont.resume()
                    } else {
                        hold = cont
                    }
                }
            } onCancel: {
                Task { await self.release() }
            }
        }
        if Task.isCancelled {
            return ExportReport.cancelled(
                exportID: request.id,
                startedAt: TestFixtures.fixedNow,
                completedAt: TestFixtures.fixedNow
            )
        }
        if !reports.isEmpty {
            let index = min(runCount - 1, reports.count - 1)
            return reports[index]
        }
        return ExportReport(
            exportID: request.id,
            startedAt: TestFixtures.fixedNow,
            completedAt: TestFixtures.fixedNow,
            serializedRecordCount: 1,
            artifactURL: nil,
            destinationResults: [],
            warnings: [],
            outcome: .completeSuccess
        )
    }

    func waitUntilStarted() async {
        if runCount > 0 { return }
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            started = cont
        }
    }

    func release() {
        hold?.resume()
        hold = nil
        holdUntilReleased = false
    }
}

actor ImmediateExportRunner: ExportRunning {
    var runCount = 0
    var outcome: ExportOutcome = .completeSuccess
    var errorDescription: String?

    func run(
        request: ExportRequest,
        destinations: [ExportDestination],
        automationID: UUID?,
        automationName: String?,
        progress: (@Sendable (ExportProgress) -> Void)?
    ) async -> ExportReport {
        runCount += 1
        if Task.isCancelled {
            return ExportReport.cancelled(
                exportID: request.id,
                startedAt: TestFixtures.fixedNow,
                completedAt: TestFixtures.fixedNow
            )
        }
        return ExportReport(
            exportID: request.id,
            startedAt: TestFixtures.fixedNow,
            completedAt: TestFixtures.fixedNow,
            serializedRecordCount: 1,
            artifactURL: nil,
            destinationResults: [],
            warnings: [],
            outcome: outcome,
            errorDescription: errorDescription
        )
    }
}

struct FakeAutomationNotifier: AutomationNotifying, Sendable {
    func notificationAuthorization() async -> AutomationNotificationAuthorization { .denied }
    func postCompletion(automationName: String, success: Bool, recordCount: Int) {}
}

actor HoldableDestinationClient: ExportDestinationClient {
    var callCount = 0
    var holdUntilReleased = true
    private var hold: CheckedContinuation<Void, Never>?
    var outcome = DestinationDeliveryOutcome(success: true, finalURL: URL(fileURLWithPath: "/tmp/export"), bytesWritten: 10)

    func deliver(_ request: DestinationDeliveryRequest) async throws -> DestinationDeliveryOutcome {
        callCount += 1
        if holdUntilReleased {
            await withTaskCancellationHandler {
                await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                    if Task.isCancelled {
                        cont.resume()
                    } else {
                        hold = cont
                    }
                }
            } onCancel: {
                Task { await self.release() }
            }
        }
        try Task.checkCancellation()
        return outcome
    }

    func release() {
        hold?.resume()
        hold = nil
        holdUntilReleased = false
    }
}

// MARK: - Sample Fixtures

final class ExpirationCapture: @unchecked Sendable {
    private let lock = NSLock()
    private var value: UUID?

    func set(_ id: UUID) {
        lock.lock()
        value = id
        lock.unlock()
    }

    func get() -> UUID? {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

enum TestFixtures {
    static let fixedNow = Date(timeIntervalSince1970: 1_704_067_200) // 2024-01-01 00:00:00 UTC

    static func sampleQuantity(id: UUID = UUID()) -> QuantityRecord {
        QuantityRecord(
            id: id,
            metricID: "HKQuantityTypeIdentifierStepCount",
            value: 1234,
            unit: "count",
            startDate: Date(timeIntervalSince1970: 1_704_000_000),
            endDate: Date(timeIntervalSince1970: 1_704_000_600),
            sourceName: "Apple Watch",
            sourceBundleID: "com.apple.health"
        )
    }

    static func sampleCategory() -> CategoryRecord {
        CategoryRecord(
            id: UUID(),
            metricID: "HKCategoryTypeIdentifierSleepAnalysis",
            value: 1,
            valueLabel: "asleep",
            startDate: Date(timeIntervalSince1970: 1_704_000_000),
            endDate: Date(timeIntervalSince1970: 1_704_028_800),
            sourceName: "iPhone"
        )
    }

    static func sampleWorkout(withRoute: Bool) -> WorkoutRecord {
        let points: [RoutePointRecord]? = withRoute ? [
            RoutePointRecord(latitude: 37.77, longitude: -122.42, altitude: 10, timestamp: Date(timeIntervalSince1970: 1_704_000_000)),
            RoutePointRecord(latitude: 37.78, longitude: -122.41, altitude: 12, timestamp: Date(timeIntervalSince1970: 1_704_000_100))
        ] : nil
        return WorkoutRecord(
            id: UUID(),
            activityType: "Running",
            activityTypeRaw: 37,
            startDate: Date(timeIntervalSince1970: 1_704_000_000),
            endDate: Date(timeIntervalSince1970: 1_704_003_600),
            duration: 3600,
            totalEnergyBurnedKilocalories: 400,
            totalDistanceMeters: 5000,
            sourceName: "Apple Watch",
            routePoints: points
        )
    }

    static func sampleDocument() -> ExportDocument {
        ExportDocument(
            exportID: UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!,
            generatedAt: fixedNow,
            appVersion: "1.0-test",
            requestedRange: DateInterval(start: Date(timeIntervalSince1970: 1_704_000_000), end: fixedNow),
            includedMetricIDs: ["HKQuantityTypeIdentifierStepCount"],
            quantityRecords: [sampleQuantity(id: UUID(uuidString: "11111111-1111-1111-1111-111111111111")!)],
            categoryRecords: [sampleCategory()],
            workouts: [sampleWorkout(withRoute: true)],
            electrocardiograms: [],
            activitySummaries: [
                ActivitySummaryRecord(
                    date: Date(timeIntervalSince1970: 1_704_000_000),
                    activeEnergyBurned: 300,
                    activeEnergyBurnedGoal: 500,
                    appleExerciseTime: 30,
                    appleExerciseTimeGoal: 30,
                    appleStandHours: 10,
                    appleStandHoursGoal: 12
                )
            ],
            warnings: []
        )
    }
}
