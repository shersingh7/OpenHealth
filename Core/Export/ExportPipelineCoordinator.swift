import Foundation

/// Pure pipeline orchestration used by Infrastructure and tested with fakes.
public actor ExportPipelineCoordinator {
    private let healthDataSource: any HealthDataSource
    private let secretStore: any SecretStore
    private let historyRepository: any ExportHistoryRepository
    private let clock: any Clock
    private let calendar: Calendar
    private let appVersion: String
    private let destinationClients: [ExportDestinationKind: any ExportDestinationClient]
    private let allowLoopbackHTTP: Bool
    private let capabilities: BuildCapabilities
    private let safetyPolicy: ExportSafetyPolicy

    public init(
        healthDataSource: any HealthDataSource,
        secretStore: any SecretStore,
        historyRepository: any ExportHistoryRepository,
        clock: any Clock,
        calendar: Calendar = Calendar(identifier: .gregorian),
        appVersion: String = "1.0",
        destinationClients: [ExportDestinationKind: any ExportDestinationClient],
        allowLoopbackHTTP: Bool = false,
        capabilities: BuildCapabilities = .full,
        safetyPolicy: ExportSafetyPolicy = .default
    ) {
        self.healthDataSource = healthDataSource
        self.secretStore = secretStore
        self.historyRepository = historyRepository
        self.clock = clock
        self.calendar = calendar
        self.appVersion = appVersion
        self.destinationClients = destinationClients
        self.allowLoopbackHTTP = allowLoopbackHTTP
        self.capabilities = capabilities
        self.safetyPolicy = safetyPolicy
    }

    public struct RunContext: Sendable {
        public let request: ExportRequest
        public let destinations: [ExportDestination]
        public let automationID: UUID?
        public let automationName: String?
        public let temporaryDirectory: URL

        public init(
            request: ExportRequest,
            destinations: [ExportDestination],
            automationID: UUID? = nil,
            automationName: String? = nil,
            temporaryDirectory: URL
        ) {
            self.request = request
            self.destinations = destinations
            self.automationID = automationID
            self.automationName = automationName
            self.temporaryDirectory = temporaryDirectory
        }
    }

    public func run(
        context: RunContext,
        progress: (@Sendable (ExportProgress) -> Void)? = nil
    ) async -> ExportReport {
        let report = await execute(context, startedAt: clock.now(), progress: progress)
        // One exit to history for every attempt, including validation errors and cancellation.
        return await finalize(context: context, report: report)
    }

    private typealias Progress = @Sendable (ExportProgress) -> Void

    private struct Artifact {
        let url: URL
        let recordCount: Int
        let warnings: [ExportWarning]
    }

    private enum Preparation {
        case ready(Artifact)
        case stopped(ExportReport)
    }

    private func execute(_ context: RunContext, startedAt: Date, progress: Progress?) async -> ExportReport {
        let request = context.request
        progress?(ExportProgress(phase: .validating, fractionCompleted: 0.02))
        let inputs = ExportRequestValidator.checkedInputs(request, destinations: context.destinations,
                                                          now: startedAt, calendar: calendar)
        guard inputs.errors.isEmpty, let interval = inputs.interval else {
            return failureReport(exportID: request.id, startedAt: startedAt,
                                 message: inputs.errors.map(\.localizedDescription).joined(separator: " "), warnings: [])
        }
        let executable = inputs.enabled.filter { capabilities.canExecute($0.kind) }
        let unsupported = inputs.enabled.filter { !capabilities.canExecute($0.kind) }.map { dest in
            DestinationDeliveryResult(destinationID: dest.id, destinationName: dest.name,
                destinationType: dest.kind.displayName, success: false,
                errorDescription: capabilities.unavailabilityExplanation(for: dest.kind) ?? "Destination is not available in this build.")
        }
        guard !executable.isEmpty else {
            return ExportReport(exportID: request.id, startedAt: startedAt, completedAt: clock.now(),
                serializedRecordCount: 0, artifactURL: nil, destinationResults: unsupported, warnings: [],
                outcome: .failure, errorDescription: unsupported.compactMap(\.errorDescription).joined(separator: " "))
        }

        switch await prepare(context, interval: interval, startedAt: startedAt, progress: progress) {
        case .stopped(let report): return report
        case .ready(let artifact):
            return await deliver(artifact, request: request, startedAt: startedAt,
                                 executable: executable, unsupported: unsupported, progress: progress)
        }
    }

    /// Only this stage holds a snapshot. Delivery can suspend on a slow destination
    /// without retaining the health records, ECG voltages, or precise route points.
    private func prepare(_ context: RunContext, interval: DateInterval, startedAt: Date, progress: Progress?) async -> Preparation {
        let request = context.request
        let plan = ExportReadPlan(request)
        var warnings: [ExportWarning] = []
        do {
            try Task.checkCancellation()
            progress?(ExportProgress(phase: .reading(current: 0, total: max(plan.metricIDs.count, 1), label: "Health data"), fractionCompleted: 0.1))
            let snapshot = try await healthDataSource.fetchSnapshot(options: plan.options(interval: interval, safetyPolicy: safetyPolicy))
            warnings = snapshot.warnings
            try Task.checkCancellation()
            try safetyPolicy.evaluate(snapshot: snapshot)
            let filename = FilenameGenerator.generate(prefix: PathValidator.sanitizeFilenameComponent(request.name),
                format: request.format, now: clock.now(), collisionSuffix: String(request.id.uuidString.prefix(8)))
            let url = context.temporaryDirectory.appendingPathComponent(filename)
            progress?(ExportProgress(phase: .encoding(format: request.format), fractionCompleted: 0.55))
            try Task.checkCancellation()
            try FileManager.default.createDirectory(at: context.temporaryDirectory, withIntermediateDirectories: true)
            let count: Int
            switch request.format {
            case .gpx:
                count = try GPXExportEncoder.writeTracks(workouts: snapshot.workouts, to: url)
            case .csv, .json:
                let document = ExportDocument(exportID: request.id, generatedAt: clock.now(), appVersion: appVersion,
                    requestedRange: interval, includedMetricIDs: plan.metricIDs.sorted(),
                    quantityRecords: snapshot.quantityRecords, categoryRecords: snapshot.categoryRecords,
                    workouts: snapshot.workouts, electrocardiograms: snapshot.electrocardiograms,
                    activitySummaries: snapshot.activitySummaries, warnings: warnings)
                if request.format == .csv { try CSVExportEncoder.encode(document, to: url) }
                else { try JSONExportEncoder.encode(document, to: url) }
                count = document.totalRecords
            }
            return .ready(Artifact(url: url, recordCount: count, warnings: warnings))
        } catch {
            // Only the writer owns its partial file. Never delete a prior completed export here.
            if CancellationDetection.isCancellation(error) || Task.isCancelled {
                return .stopped(.cancelled(exportID: request.id, startedAt: startedAt, completedAt: clock.now(), warnings: warnings))
            }
            return .stopped(failureReport(exportID: request.id, startedAt: startedAt, message: error.localizedDescription, warnings: warnings))
        }
    }

    private func deliver(_ artifact: Artifact, request: ExportRequest, startedAt: Date,
                         executable: [ExportDestination], unsupported: [DestinationDeliveryResult], progress: Progress?) async -> ExportReport {
        let exportID = request.id
        if Task.isCancelled {
            return .cancelled(exportID: exportID, startedAt: startedAt, completedAt: clock.now(),
                              serializedRecordCount: artifact.recordCount, artifactURL: artifact.url, warnings: artifact.warnings)
        }
        var deliveryResults = unsupported
        let totalDest = executable.count
        var cancelledDuringDelivery = false
        for (index, destination) in executable.enumerated() {
            if Task.isCancelled {
                cancelledDuringDelivery = true
                break
            }
            progress?(ExportProgress(
                phase: .delivering(current: index + 1, total: totalDest, name: destination.name),
                fractionCompleted: 0.6 + 0.35 * Double(index + 1) / Double(totalDest)
            ))

            if Task.isCancelled {
                cancelledDuringDelivery = true
                break
            }
            guard let client = destinationClients[destination.kind] else {
                deliveryResults.append(DestinationDeliveryResult(
                    destinationID: destination.id,
                    destinationName: destination.name,
                    destinationType: destination.kind.displayName,
                    success: false,
                    errorDescription: "No client for destination type."
                ))
                continue
            }

            do {
                let outcome = try await client.deliver(
                    DestinationDeliveryRequest(
                        artifactURL: artifact.url,
                        filename: artifact.url.lastPathComponent,
                        mimeType: request.format.mimeType,
                        destination: destination
                    )
                )
                deliveryResults.append(DestinationDeliveryResult(
                    destinationID: destination.id,
                    destinationName: destination.name,
                    destinationType: destination.kind.displayName,
                    success: outcome.success,
                    artifactURLString: outcome.finalURL?.path,
                    bytesWritten: outcome.bytesWritten,
                    errorDescription: outcome.errorDescription
                ))
            } catch {
                if CancellationDetection.isCancellation(error) || Task.isCancelled {
                    cancelledDuringDelivery = true
                    break
                }
                deliveryResults.append(DestinationDeliveryResult(
                    destinationID: destination.id,
                    destinationName: destination.name,
                    destinationType: destination.kind.displayName,
                    success: false,
                    errorDescription: error.localizedDescription
                ))
            }

            if Task.isCancelled {
                cancelledDuringDelivery = true
                break
            }
        }

        let successes = deliveryResults.lazy.filter(\.success).count
        let failures = deliveryResults.count - successes
        let outcome: ExportOutcome
        if cancelledDuringDelivery || Task.isCancelled {
            outcome = .cancelled
        } else if successes == deliveryResults.count && !deliveryResults.isEmpty {
            outcome = .completeSuccess
        } else if successes > 0 {
            outcome = .partialSuccess
        } else {
            outcome = .failure
        }

        progress?(ExportProgress(
            phase: outcome == .cancelled ? .cancelled : .completed,
            fractionCompleted: outcome == .cancelled ? 0 : 1.0
        ))

        let completedAt = clock.now()
        let errorDescription: String?
        if outcome == .cancelled {
            errorDescription = "Export cancelled."
        } else if failures > 0 && successes == 0 {
            errorDescription = "All destinations failed."
        } else {
            errorDescription = nil
        }

        return ExportReport(
            exportID: exportID,
            startedAt: startedAt,
            completedAt: completedAt,
            serializedRecordCount: artifact.recordCount,
            artifactURL: artifact.url,
            destinationResults: deliveryResults,
            warnings: artifact.warnings,
            outcome: outcome,
            errorDescription: errorDescription
        )
    }

    /// Exactly one history entry per attempted run. Append failure becomes a
    /// user-visible warning and never recasts a delivered file as a failed export.
    private func finalize(context: RunContext, report: ExportReport) async -> ExportReport {
        let history = ExportHistoryEntry(
            exportID: report.exportID,
            startedAt: report.startedAt,
            completedAt: report.completedAt,
            format: context.request.format,
            rangeDescription: context.request.range.displayName,
            serializedRecordCount: report.serializedRecordCount,
            outcome: report.outcome,
            destinationSummaries: report.destinationResults.map {
                "\($0.destinationName): \($0.success ? "ok" : "failed")"
            },
            warningCount: report.warnings.count,
            automationID: context.automationID,
            automationName: context.automationName,
            errorDescription: report.errorDescription
        )
        do {
            try await historyRepository.append(history)
            return report
        } catch {
            return report.addingWarning(ExportWarning(
                code: "history_append_failed",
                message: "Export finished, but the operational history record could not be saved."
            ))
        }
    }

    private func failureReport(
        exportID: UUID,
        startedAt: Date,
        message: String,
        warnings: [ExportWarning]
    ) -> ExportReport {
        ExportReport(
            exportID: exportID,
            startedAt: startedAt,
            completedAt: clock.now(),
            serializedRecordCount: 0,
            artifactURL: nil,
            destinationResults: [],
            warnings: warnings,
            outcome: .failure,
            errorDescription: message
        )
    }
}
