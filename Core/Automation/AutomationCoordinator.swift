import Foundation

/// Single coordinator for manual, saved, and background automation paths.
/// Maintains exactly one pending BG request for the earliest enabled job.
///
/// Run ownership: **busy rejection** via `AutomationExecutionGate`. Saved, draft,
/// and due-batch public entry points acquire the gate. The due loop calls
/// `executeOwned` so it cannot deadlock by re-entering a public gated run.
public actor AutomationCoordinator {
    public static let taskIdentifier = "com.shersingh7.openhealth.refresh"

    private let repository: any AutomationRepository
    private let runner: any ExportRunning
    private let scheduler: any BackgroundTaskScheduling
    private let notifications: any AutomationNotifying
    private let settingsStore: any SettingsStore
    private let clock: any Clock
    private let calendar: Calendar
    private let gate: AutomationExecutionGate

    /// Real export task — cancelled on BG expiration (not a void wrapper).
    private var activeExportTask: Task<ExportReport, Never>?
    private var activeTokenID: UUID?

    public init(
        repository: any AutomationRepository,
        runner: any ExportRunning,
        scheduler: any BackgroundTaskScheduling,
        notifications: any AutomationNotifying,
        settingsStore: any SettingsStore,
        clock: any Clock = SystemClock(),
        calendar: Calendar = .current,
        gate: AutomationExecutionGate = AutomationExecutionGate()
    ) {
        self.repository = repository
        self.runner = runner
        self.scheduler = scheduler
        self.notifications = notifications
        self.settingsStore = settingsStore
        self.clock = clock
        self.calendar = calendar
        self.gate = gate
    }

    public var currentRunTokenID: UUID? { gate.currentTokenID }

    // MARK: - CRUD + reconcile

    public func loadAutomations() async throws -> [Automation] {
        try await repository.loadAll()
    }

    /// Persist an automation. When `secretStore` is provided, secrets referenced
    /// only by destinations that were removed from this automation (and unused
    /// elsewhere) are deleted after the durable upsert succeeds.
    public func save(_ automation: Automation, secretStore: (any SecretStore)? = nil) async throws {
        var item = automation
        item.lastModified = clock.now()
        if item.isEnabled, item.schedule.frequency != .manual {
            item.nextEligibleAt = try ScheduleCalculator.nextEligibleDate(
                for: item.schedule,
                after: clock.now(),
                calendar: calendar
            )
        } else if !item.isEnabled || item.schedule.frequency == .manual {
            item.nextEligibleAt = nil
        }

        let previous = try await repository.automation(id: item.id)
        try await repository.upsert(item)

        var postSaveWarnings: [String] = []
        if let secretStore, let previous {
            do {
                try await pruneUnreferencedSecrets(
                    previous: previous,
                    secretStore: secretStore
                )
            } catch {
                postSaveWarnings.append("Automation saved, but one or more removed Keychain credentials could not be cleaned up.")
            }
        }

        do {
            try await reconcileBackgroundRequest()
        } catch {
            postSaveWarnings.append("Automation saved, but its background refresh request could not be updated.")
        }

        if !postSaveWarnings.isEmpty {
            throw CoordinatorError.savedWithWarnings(postSaveWarnings)
        }
    }

    /// Delete Keychain refs that belonged to `previous` but are no longer
    /// referenced by any automation after the latest upsert.
    private func pruneUnreferencedSecrets(
        previous: Automation,
        secretStore: any SecretStore
    ) async throws {
        let all = try await repository.loadAll()
        let remainingRefs = Set(all.flatMap { auto in
            auto.exportConfig.destinations.flatMap { $0.config.secretReferences.map(\.id) }
        })
        var cleanupFailed = false
        for dest in previous.exportConfig.destinations {
            for ref in dest.config.secretReferences where !remainingRefs.contains(ref.id) {
                do {
                    try await secretStore.delete(reference: ref)
                } catch {
                    cleanupFailed = true
                }
            }
        }
        if cleanupFailed {
            throw CoordinatorError.secretCleanupFailed
        }
    }

    public func delete(id: UUID, secretStore: any SecretStore) async throws {
        var refsToDelete: [SecretReference] = []
        if let existing = try await repository.automation(id: id) {
            let all = try await repository.loadAll().filter { $0.id != id }
            let remainingRefs = Set(all.flatMap { auto in
                auto.exportConfig.destinations.flatMap { $0.config.secretReferences.map(\.id) }
            })
            for dest in existing.exportConfig.destinations {
                for ref in dest.config.secretReferences where !remainingRefs.contains(ref.id) {
                    refsToDelete.append(ref)
                }
            }
        }
        try await repository.delete(id: id)

        var cleanupFailed = false
        for ref in refsToDelete {
            do {
                try await secretStore.delete(reference: ref)
            } catch {
                cleanupFailed = true
            }
        }
        try await reconcileBackgroundRequest()
        if cleanupFailed {
            throw CoordinatorError.secretCleanupFailed
        }
    }

    public func setEnabled(id: UUID, enabled: Bool) async throws {
        guard var item = try await repository.automation(id: id) else { return }
        item.isEnabled = enabled
        item.lastModified = clock.now()
        if enabled, item.schedule.frequency != .manual {
            item.nextEligibleAt = try ScheduleCalculator.nextEligibleDate(
                for: item.schedule,
                after: clock.now(),
                calendar: calendar
            )
            item.executionStatus = .pending
        } else {
            item.nextEligibleAt = nil
        }
        try await repository.upsert(item)
        try await reconcileBackgroundRequest()
    }

    // MARK: - Execution

    /// Run a saved automation by id. Rejected with `.busy` if another run owns the gate.
    public func runSaved(id: UUID) async throws -> ExportReport {
        switch gate.tryBegin() {
        case .busy:
            throw CoordinatorError.busy
        case .acquired(let token):
            defer { finish(token) }
            guard var automation = try await repository.automation(id: id) else {
                throw CoordinatorError.notFound
            }
            return await executeOwned(automation: &automation, persist: true, token: token, runner: runner)
        }
    }

    /// Run a draft configuration without requiring persistence (Test/Run Draft Now).
    /// `runner` may be a pipeline bound to staged secrets; defaults to the injected runner.
    public func runDraft(
        name: String,
        config: AutomationExportConfig,
        runner: (any ExportRunning)? = nil
    ) async throws -> ExportReport {
        switch gate.tryBegin() {
        case .busy:
            throw CoordinatorError.busy
        case .acquired(let token):
            defer { finish(token) }
            let exportRunner = runner ?? self.runner
            if token.isCancelled {
                return cancelledDraftReport(name: name)
            }
            let request = config.asExportRequest(name: name)
            return await runPipeline(
                runner: exportRunner,
                request: request,
                destinations: config.destinations,
                automationID: nil,
                automationName: name,
                token: token
            )
        }
    }

    @discardableResult
    public func executeDueAutomations(onToken: (@Sendable (UUID) -> Void)? = nil) async -> DueRunResult {
        switch gate.tryBegin() {
        case .busy:
            return DueRunResult(skippedBusy: true)
        case .acquired(let token):
            onToken?(token.id)
            defer { finish(token) }
            var result = await executeDueOwned(token: token)
            result.tokenID = token.id
            return result
        }
    }

    /// Called when BG task expires — cancel the owned run and stop the due batch.
    /// When `tokenID` is provided, a stale expiration cannot cancel a later run.
    public func handleExpiration(tokenID: UUID? = nil) {
        if let tokenID {
            gate.cancel(matching: tokenID)
            if activeTokenID == tokenID {
                activeExportTask?.cancel()
            }
        } else {
            gate.cancelCurrent()
            activeExportTask?.cancel()
        }
    }

    // MARK: - Background reconciliation

    public func hydrateMissingScheduleDates() async throws {
        let now = clock.now()
        let all = try await repository.loadAll()
        let (hydrated, changed) = try ScheduleHydration.hydrateMissingDates(
            all,
            now: now,
            calendar: calendar
        )
        guard !changed.isEmpty else { return }
        try await repository.saveAll(hydrated)
    }

    public func reconcileBackgroundRequest() async throws {
        try await hydrateMissingScheduleDates()

        let enabled = try await repository.loadAll().filter {
            $0.isEnabled && $0.schedule.frequency != .manual
        }
        guard !enabled.isEmpty else {
            scheduler.cancel(identifier: Self.taskIdentifier)
            return
        }

        guard let earliest = ScheduleHydration.earliestEligibleDate(in: enabled) else {
            scheduler.cancel(identifier: Self.taskIdentifier)
            return
        }

        scheduler.cancel(identifier: Self.taskIdentifier)
        do {
            try scheduler.submit(
                BackgroundTaskRequest(identifier: Self.taskIdentifier, earliestBeginDate: earliest)
            )
            await recordSchedulingError(nil)
        } catch {
            await recordSchedulingError(error.localizedDescription)
            throw error
        }
    }

    public func nextEligibleSummary() async -> (name: String, date: Date)? {
        let all = (try? await repository.loadAll()) ?? []
        let candidates = all.compactMap { auto -> (String, Date)? in
            guard auto.isEnabled, let date = auto.nextEligibleAt else { return nil }
            return (auto.name, date)
        }
        return candidates.min(by: { $0.1 < $1.1 })
    }

    // MARK: - Private owned execution

    private func executeDueOwned(token: AutomationRunToken) async -> DueRunResult {
        var result = DueRunResult()
        let now = clock.now()
        do {
            try await hydrateMissingScheduleDates()
            let all = try await repository.loadAll()
            let due = all.filter { automation in
                guard automation.isEnabled else { return false }
                guard let next = automation.nextEligibleAt else { return false }
                return next <= now
            }
            for var automation in due {
                if token.isCancelled {
                    result.cancelled = true
                    break
                }
                let report = await executeOwned(
                    automation: &automation,
                    persist: true,
                    token: token,
                    runner: runner
                )
                result.ranIDs.append(automation.id)
                if report.outcome == .cancelled {
                    result.cancelled = true
                }
                if report.outcome == .failure {
                    result.exportFailed = true
                }
                if report.warnings.contains(where: { $0.code == "automation_state_persist_failed" }) {
                    result.persistenceFailed = true
                }
                if token.isCancelled {
                    result.cancelled = true
                    break
                }
            }
            try await reconcileBackgroundRequest()
        } catch {
            result.persistenceFailed = true
            await recordSchedulingError(error.localizedDescription)
        }
        return result
    }

    private func executeOwned(
        automation: inout Automation,
        persist: Bool,
        token: AutomationRunToken,
        runner: any ExportRunning
    ) async -> ExportReport {
        if token.isCancelled {
            return cancelledSavedReport(automation: automation)
        }

        if persist {
            _ = await markRunning(id: automation.id)
        }

        let request = automation.exportConfig.asExportRequest(name: automation.name)
        let destinations = automation.exportConfig.destinations
        let automationID = automation.id
        let automationName = automation.name

        let report = await runPipeline(
            runner: runner,
            request: request,
            destinations: destinations,
            automationID: automationID,
            automationName: automationName,
            token: token
        )

        let persistFailure = await applyRuntimeOutcome(id: automationID, report: report, persist: persist)
        var finalReport = report
        if let persistFailure {
            finalReport = finalReport.addingWarning(ExportWarning(
                code: "automation_state_persist_failed",
                message: persistFailure
            ))
            if finalReport.errorDescription == nil {
                finalReport = finalReport.replacingErrorDescription(persistFailure)
            }
        }

        if let current = try? await repository.automation(id: automationID) {
            automation = current
            if current.notifyOnCompletion {
                let settings = await settingsStore.load()
                if settings.preferNotifications {
                    let status = await notifications.notificationAuthorization()
                    if status == .authorized || status == .provisional {
                        notifications.postCompletion(
                            automationName: current.name,
                            success: report.outcome == .completeSuccess || report.outcome == .partialSuccess,
                            recordCount: report.serializedRecordCount
                        )
                    }
                }
            }
        }

        return finalReport
    }

    private func runPipeline(
        runner: any ExportRunning,
        request: ExportRequest,
        destinations: [ExportDestination],
        automationID: UUID?,
        automationName: String?,
        token: AutomationRunToken
    ) async -> ExportReport {
        if token.isCancelled {
            return ExportReport.cancelled(
                exportID: request.id,
                startedAt: clock.now(),
                completedAt: clock.now()
            )
        }

        let task = Task {
            await runner.run(
                request: request,
                destinations: destinations,
                automationID: automationID,
                automationName: automationName,
                progress: nil
            )
        }
        activeExportTask = task
        activeTokenID = token.id
        if token.isCancelled {
            task.cancel()
        }
        let report = await task.value
        if activeTokenID == token.id {
            activeExportTask = nil
            activeTokenID = nil
        }
        return report
    }

    private func markRunning(id: UUID) async -> String? {
        do {
            let now = clock.now()
            _ = try await repository.updateIfPresent(id: id) { item in
                item.executionStatus = .running
                item.lastModified = now
            }
            return nil
        } catch {
            return "Could not record running state: \(error.localizedDescription)"
        }
    }

    /// Reload current configuration and write only operational fields.
    /// Deleted automations are not reinserted. Edited schedule/destination/enabled
    /// values are preserved; nextEligibleAt is computed from the current schedule.
    private func applyRuntimeOutcome(id: UUID, report: ExportReport, persist: Bool) async -> String? {
        guard persist else { return nil }
        let now = clock.now()
        let cal = calendar
        let successError = Self.persistenceAwareError(report: report, defaultMessage: nil)
        let cancelledError = Self.persistenceAwareError(report: report, defaultMessage: "Cancelled or expired")
        let failureError = Self.persistenceAwareError(
            report: report,
            defaultMessage: report.errorDescription ?? "Export failed"
        )
        do {
            let found = try await repository.updateIfPresent(id: id) { item in
                item.lastRun = now
                item.runCount += 1
                item.lastModified = now

                switch report.outcome {
                case .completeSuccess, .partialSuccess:
                    item.retryCount = 0
                    item.executionStatus = .completed
                    item.lastError = successError
                    if item.isEnabled, item.schedule.frequency != .manual {
                        item.nextEligibleAt = try? ScheduleCalculator.nextEligibleDate(
                            for: item.schedule,
                            after: now,
                            calendar: cal
                        )
                    } else {
                        item.nextEligibleAt = nil
                    }
                case .cancelled:
                    item.executionStatus = .cancelled
                    item.lastError = cancelledError
                    if item.isEnabled, item.schedule.frequency != .manual {
                        if item.nextEligibleAt == nil || item.nextEligibleAt! <= now {
                            item.nextEligibleAt = ScheduleCalculator.retryDate(retryCount: 1, after: now)
                        }
                    }
                case .failure:
                    item.retryCount += 1
                    item.lastError = failureError
                    if !item.isEnabled || item.schedule.frequency == .manual {
                        item.executionStatus = .failed
                        item.nextEligibleAt = nil
                    } else if item.retryCount >= item.maxRetries {
                        item.executionStatus = .failed
                        item.nextEligibleAt = try? ScheduleCalculator.nextEligibleDate(
                            for: item.schedule,
                            after: now,
                            calendar: cal
                        )
                    } else {
                        item.executionStatus = .pending
                        item.nextEligibleAt = ScheduleCalculator.retryDate(
                            retryCount: item.retryCount,
                            after: now
                        )
                    }
                }
            }
            if !found {
                return nil
            }
            return nil
        } catch {
            return "Export finished, but automation run state could not be saved."
        }
    }

    private static func persistenceAwareError(report: ExportReport, defaultMessage: String?) -> String? {
        if report.warnings.contains(where: { $0.code == "history_append_failed" }) {
            let base = defaultMessage ?? report.errorDescription
            let extra = "Operational history could not be saved."
            if let base, !base.isEmpty {
                return "\(base) \(extra)"
            }
            return extra
        }
        return defaultMessage ?? report.errorDescription
    }

    private func finish(_ token: AutomationRunToken) {
        if activeTokenID == token.id {
            activeExportTask = nil
            activeTokenID = nil
        }
        gate.end(token)
    }

    private func cancelledSavedReport(automation: Automation) -> ExportReport {
        ExportReport.cancelled(
            exportID: automation.exportConfig.asExportRequest(name: automation.name).id,
            startedAt: clock.now(),
            completedAt: clock.now()
        )
    }

    private func cancelledDraftReport(name: String) -> ExportReport {
        ExportReport.cancelled(
            exportID: UUID(),
            startedAt: clock.now(),
            completedAt: clock.now()
        )
    }

    private func recordSchedulingError(_ message: String?) async {
        var settings = await settingsStore.load()
        settings.lastSchedulingError = message
        try? await settingsStore.save(settings)
    }

    public enum CoordinatorError: LocalizedError, Equatable {
        case notFound
        case secretCleanupFailed
        case savedWithWarnings([String])
        case busy

        public var errorDescription: String? {
            switch self {
            case .notFound:
                return "Automation not found."
            case .secretCleanupFailed:
                return "Automation was deleted, but one or more Keychain credentials could not be removed."
            case .savedWithWarnings(let warnings):
                return warnings.joined(separator: " ")
            case .busy:
                return "Another export is already running. Wait for it to finish or cancel it."
            }
        }
    }
}

public struct DueRunResult: Sendable, Equatable {
    public var ranIDs: [UUID]
    public var cancelled: Bool
    public var persistenceFailed: Bool
    public var exportFailed: Bool
    public var skippedBusy: Bool
    public var tokenID: UUID?

    public init(
        ranIDs: [UUID] = [],
        cancelled: Bool = false,
        persistenceFailed: Bool = false,
        exportFailed: Bool = false,
        skippedBusy: Bool = false,
        tokenID: UUID? = nil
    ) {
        self.ranIDs = ranIDs
        self.cancelled = cancelled
        self.persistenceFailed = persistenceFailed
        self.exportFailed = exportFailed
        self.skippedBusy = skippedBusy
        self.tokenID = tokenID
    }

    /// Background `setTaskCompleted` should reflect known operational failure, not merely cancellation of the wrapper task.
    public var backgroundSuccess: Bool {
        if skippedBusy { return true }
        if cancelled { return false }
        if persistenceFailed { return false }
        if exportFailed { return false }
        return true
    }
}
