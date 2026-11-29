import Foundation

public protocol AutomationRepository: Sendable {
    func loadAll() async throws -> [Automation]
    func saveAll(_ automations: [Automation]) async throws
    func upsert(_ automation: Automation) async throws
    func delete(id: UUID) async throws
    func automation(id: UUID) async throws -> Automation?

    /// Atomically load, mutate, and save if the automation still exists.
    /// Returns false when the id is gone (does not insert). Used so a running
    /// export cannot resurrect a deleted job or overwrite a concurrent edit of
    /// configuration fields the caller did not intend to write.
    @discardableResult
    func updateIfPresent(id: UUID, _ body: @Sendable (inout Automation) -> Void) async throws -> Bool
}
