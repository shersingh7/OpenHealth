import Foundation

/// Foundation-only export runner used by AutomationCoordinator.
/// Infrastructure `ExportPipeline` and test fakes both conform.
public protocol ExportRunning: Sendable {
    func run(
        request: ExportRequest,
        destinations: [ExportDestination],
        automationID: UUID?,
        automationName: String?,
        progress: (@Sendable (ExportProgress) -> Void)?
    ) async -> ExportReport
}
