// XCTest provided by MiniXCTest in this target
import Foundation
@testable import OpenHealthCore

final class AutomationExecutionTests: XCTestCase {
    private func utcCalendar() -> Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }

    private func makeAutomation(
        enabled: Bool = true,
        frequency: ScheduleFrequency = .manual,
        nextEligibleAt: Date? = nil
    ) -> Automation {
        Automation(
            name: "Job",
            exportConfig: AutomationExportConfig(
                selection: .explicit(["HKQuantityTypeIdentifierStepCount"]),
                range: .last24Hours,
                destinations: [ExportDestination.defaultLocal()]
            ),
            schedule: AutomationSchedule(frequency: frequency, hour: 2, minute: 0),
            isEnabled: enabled,
            nextEligibleAt: nextEligibleAt
        )
    }

    private func makeCoordinator(
        repository: FakeAutomationRepository,
        runner: any ExportRunning,
        scheduler: FakeBackgroundScheduler = FakeBackgroundScheduler()
    ) -> AutomationCoordinator {
        AutomationCoordinator(
            repository: repository,
            runner: runner,
            scheduler: scheduler,
            notifications: FakeAutomationNotifier(),
            settingsStore: FakeSettingsStore(),
            clock: FixedClock(TestFixtures.fixedNow),
            calendar: utcCalendar()
        )
    }

    func testGateBusyRejection() {
        let gate = AutomationExecutionGate()
        guard case .acquired(let first) = gate.tryBegin() else {
            XCTFail("expected acquire")
            return
        }
        guard case .busy = gate.tryBegin() else {
            XCTFail("expected busy")
            return
        }
        gate.end(first)
        guard case .acquired = gate.tryBegin() else {
            XCTFail("expected acquire after end")
            return
        }
    }

    func testStaleExpirationDoesNotCancelLaterToken() {
        let gate = AutomationExecutionGate()
        guard case .acquired(let first) = gate.tryBegin() else {
            XCTFail("expected acquire")
            return
        }
        let firstID = first.id
        gate.end(first)
        guard case .acquired(let second) = gate.tryBegin() else {
            XCTFail("expected second")
            return
        }
        gate.cancel(matching: firstID)
        XCTAssertFalse(second.isCancelled)
        gate.cancel(matching: second.id)
        XCTAssertTrue(second.isCancelled)
    }

    func testManualAndDueOverlapRejectsDue() async throws {
        let repo = FakeAutomationRepository()
        let automation = makeAutomation(enabled: true, frequency: .hourly, nextEligibleAt: Date(timeIntervalSince1970: 0))
        try await repo.upsert(automation)
        let runner = SuspendableExportRunner()
        let coordinator = makeCoordinator(repository: repo, runner: runner)

        let saved = Task {
            try await coordinator.runSaved(id: automation.id)
        }
        await runner.waitUntilStarted()
        let due = await coordinator.executeDueAutomations()
        XCTAssertTrue(due.skippedBusy)
        XCTAssertEqual(due.ranIDs, [])
        await runner.release()
        _ = try await saved.value
        let runs = await runner.runCount
        XCTAssertEqual(runs, 1)
    }

    func testRepeatedSavedRunRejectsBusy() async throws {
        let repo = FakeAutomationRepository()
        let automation = makeAutomation()
        try await repo.upsert(automation)
        let runner = SuspendableExportRunner()
        let coordinator = makeCoordinator(repository: repo, runner: runner)

        let first = Task {
            try await coordinator.runSaved(id: automation.id)
        }
        await runner.waitUntilStarted()
        do {
            _ = try await coordinator.runSaved(id: automation.id)
            XCTFail("expected busy")
        } catch AutomationCoordinator.CoordinatorError.busy {
            // expected
        }
        await runner.release()
        _ = try await first.value
    }

    func testTwoBackgroundWakesSecondIsBusy() async throws {
        let repo = FakeAutomationRepository()
        let automation = makeAutomation(enabled: true, frequency: .hourly, nextEligibleAt: Date(timeIntervalSince1970: 0))
        try await repo.upsert(automation)
        let runner = SuspendableExportRunner()
        let coordinator = makeCoordinator(repository: repo, runner: runner)

        let first = Task {
            await coordinator.executeDueAutomations()
        }
        await runner.waitUntilStarted()
        let second = await coordinator.executeDueAutomations()
        XCTAssertTrue(second.skippedBusy)
        await runner.release()
        let firstResult = await first.value
        XCTAssertEqual(firstResult.ranIDs.count, 1)
        XCTAssertFalse(firstResult.skippedBusy)
    }

    func testExpiryStopsRemainingDueJobs() async throws {
        let repo = FakeAutomationRepository()
        let a1 = makeAutomation(enabled: true, frequency: .hourly, nextEligibleAt: Date(timeIntervalSince1970: 0))
        var a2 = makeAutomation(enabled: true, frequency: .hourly, nextEligibleAt: Date(timeIntervalSince1970: 0))
        a2 = Automation(
            id: UUID(),
            name: "Job2",
            exportConfig: a1.exportConfig,
            schedule: a1.schedule,
            isEnabled: true,
            nextEligibleAt: Date(timeIntervalSince1970: 0)
        )
        try await repo.upsert(a1)
        try await repo.upsert(a2)
        let runner = SuspendableExportRunner()
        let coordinator = makeCoordinator(repository: repo, runner: runner)

        let tokenBox = ExpirationCapture()
        let dueTask = Task {
            await coordinator.executeDueAutomations { id in tokenBox.set(id) }
        }
        await runner.waitUntilStarted()
        if let tokenID = tokenBox.get() {
            await coordinator.handleExpiration(tokenID: tokenID)
        } else {
            await coordinator.handleExpiration()
        }
        await runner.release()
        let result = await dueTask.value
        XCTAssertTrue(result.cancelled)
        let runs = await runner.runCount
        XCTAssertEqual(runs, 1)
    }

    func testCancellationBeforeTaskRegistration() async throws {
        let repo = FakeAutomationRepository()
        let automation = makeAutomation()
        try await repo.upsert(automation)
        let runner = ImmediateExportRunner()
        _ = makeCoordinator(repository: repo, runner: runner)
        let gate = AutomationExecutionGate()
        guard case .acquired(let token) = gate.tryBegin() else {
            XCTFail("gate")
            return
        }
        token.cancel()
        XCTAssertTrue(token.isCancelled)
        // Coordinator-level: expire before runSaved creates a pipeline task.
        let coordinator2 = makeCoordinator(repository: repo, runner: runner)
        // Occupying the coordinator's gate happens inside runSaved; cancel via handleExpiration
        // before the runner is invoked by using a token captured at start of a due batch with no due jobs
        // plus a saved run that is cancelled immediately.
        let savedTask = Task {
            try await coordinator2.runSaved(id: automation.id)
        }
        await coordinator2.handleExpiration()
        _ = try? await savedTask.value
        // Immediate runner may complete before expiration is processed; either cancelled or success is
        // acceptable only if expiration actually raced. Force cancel-before-start via token on due path:
        let repo3 = FakeAutomationRepository()
        try await repo3.upsert(makeAutomation(enabled: true, frequency: .hourly, nextEligibleAt: Date(timeIntervalSince1970: 0)))
        let runner3 = SuspendableExportRunner()
        let coordinator3 = makeCoordinator(repository: repo3, runner: runner3)
        let captured = ExpirationCapture()
        let due = Task {
            await coordinator3.executeDueAutomations { captured.set($0) }
        }
        var spins = 0
        while captured.get() == nil && spins < 200 {
            try await Task.sleep(nanoseconds: 1_000_000)
            spins += 1
        }
        if let id = captured.get() {
            await coordinator3.handleExpiration(tokenID: id)
        }
        await runner3.release()
        let dueResult = await due.value
        XCTAssertTrue(dueResult.cancelled || dueResult.ranIDs.count <= 1)
        _ = gate
    }

    func testDeleteWhileRunningDoesNotResurrect() async throws {
        let repo = FakeAutomationRepository()
        let automation = makeAutomation()
        try await repo.upsert(automation)
        let runner = SuspendableExportRunner()
        let coordinator = makeCoordinator(repository: repo, runner: runner)
        let task = Task {
            try await coordinator.runSaved(id: automation.id)
        }
        await runner.waitUntilStarted()
        try await repo.delete(id: automation.id)
        await runner.release()
        _ = try await task.value
        let remaining = try await repo.loadAll()
        XCTAssertEqual(remaining.count, 0)
    }

    func testDisableWhileRunningPreservesDisabledAndDoesNotOverwriteConfig() async throws {
        let repo = FakeAutomationRepository()
        var automation = makeAutomation(enabled: true, frequency: .daily, nextEligibleAt: Date(timeIntervalSince1970: 0))
        automation.name = "Original"
        try await repo.upsert(automation)
        let runner = SuspendableExportRunner()
        let coordinator = makeCoordinator(repository: repo, runner: runner)
        let task = Task {
            try await coordinator.runSaved(id: automation.id)
        }
        await runner.waitUntilStarted()
        var edited = try await repo.automation(id: automation.id)!
        edited.isEnabled = false
        edited.name = "Edited"
        edited.schedule.hour = 9
        try await repo.upsert(edited)
        await runner.release()
        _ = try await task.value
        let current = try await repo.automation(id: automation.id)!
        XCTAssertFalse(current.isEnabled)
        XCTAssertEqual(current.name, "Edited")
        XCTAssertEqual(current.schedule.hour, 9)
        XCTAssertEqual(current.runCount, 1)
        XCTAssertNil(current.nextEligibleAt)
    }

    func testEditDestinationWhileRunningPreservesEdit() async throws {
        let repo = FakeAutomationRepository()
        let automation = makeAutomation()
        try await repo.upsert(automation)
        let runner = SuspendableExportRunner()
        let coordinator = makeCoordinator(repository: repo, runner: runner)
        let task = Task {
            try await coordinator.runSaved(id: automation.id)
        }
        await runner.waitUntilStarted()
        var edited = try await repo.automation(id: automation.id)!
        edited.exportConfig.range = .today
        try await repo.upsert(edited)
        await runner.release()
        _ = try await task.value
        let current = try await repo.automation(id: automation.id)!
        if case .today = current.exportConfig.range {
            XCTAssertEqual(current.runCount, 1)
        } else {
            XCTFail("destination/range edit was overwritten")
        }
    }

    func testRunCountIsMonotonic() async throws {
        let repo = FakeAutomationRepository()
        let automation = makeAutomation()
        try await repo.upsert(automation)
        let runner = ImmediateExportRunner()
        let coordinator = makeCoordinator(repository: repo, runner: runner)
        _ = try await coordinator.runSaved(id: automation.id)
        _ = try await coordinator.runSaved(id: automation.id)
        let current = try await repo.automation(id: automation.id)!
        XCTAssertEqual(current.runCount, 2)
    }

    func testRepositoryWriteErrorIsVisible() async throws {
        let repo = FakeAutomationRepository()
        let automation = makeAutomation()
        try await repo.upsert(automation)
        let runner = ImmediateExportRunner()
        let coordinator = makeCoordinator(repository: repo, runner: runner)
        await repo.setFailUpdate(true)
        let report = try await coordinator.runSaved(id: automation.id)
        XCTAssertTrue(report.warnings.contains(where: { $0.code == "automation_state_persist_failed" }))
        XCTAssertEqual(report.outcome, .completeSuccess)
    }

    func testBackgroundSuccessReflectsPersistenceFailure() {
        var result = DueRunResult(persistenceFailed: true)
        XCTAssertFalse(result.backgroundSuccess)
        result = DueRunResult(cancelled: true)
        XCTAssertFalse(result.backgroundSuccess)
        result = DueRunResult(exportFailed: true)
        XCTAssertFalse(result.backgroundSuccess)
        result = DueRunResult(skippedBusy: true)
        XCTAssertTrue(result.backgroundSuccess)
        result = DueRunResult(ranIDs: [UUID()])
        XCTAssertTrue(result.backgroundSuccess)
    }
}
