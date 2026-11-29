import Foundation

/// Exclusive run-ownership token. An expired background task holds a token id
/// so a stale expiration cannot cancel a later unrelated run.
public struct AutomationRunToken: Sendable, Equatable {
    public let id: UUID
    private let flag: CancellationFlag

    public init(id: UUID = UUID()) {
        self.id = id
        self.flag = CancellationFlag()
    }

    public var isCancelled: Bool { flag.value }

    public func cancel() {
        flag.set()
    }

    public static func == (lhs: AutomationRunToken, rhs: AutomationRunToken) -> Bool {
        lhs.id == rhs.id
    }
}

/// Lock-protected boolean shared by a token. Not actor-isolated so expiration
/// can cancel from a non-async path without hopping.
final class CancellationFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var _value = false

    var value: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _value
    }

    func set() {
        lock.lock()
        _value = true
        lock.unlock()
    }
}

/// Product choice: **busy rejection**.
///
/// A second public run (saved, draft, or due batch) is rejected while a run is
/// owned. The due loop uses an internal owned-execution method so it cannot
/// deadlock by re-entering the public gate. Competing callers never replace
/// `activeExportTask`.
public final class AutomationExecutionGate: @unchecked Sendable {
    public enum Acquisition: Equatable {
        case acquired(AutomationRunToken)
        case busy
    }

    private let lock = NSLock()
    private var current: AutomationRunToken?

    public init() {}

    public func tryBegin() -> Acquisition {
        lock.lock()
        defer { lock.unlock() }
        if current != nil {
            return .busy
        }
        let token = AutomationRunToken()
        current = token
        return .acquired(token)
    }

    public func end(_ token: AutomationRunToken) {
        lock.lock()
        defer { lock.unlock() }
        if current?.id == token.id {
            current = nil
        }
    }

    public func cancelCurrent() {
        lock.lock()
        let token = current
        lock.unlock()
        token?.cancel()
    }

    /// No-op when `id` does not match the currently owned run.
    public func cancel(matching id: UUID) {
        lock.lock()
        let token = current
        lock.unlock()
        guard token?.id == id else { return }
        token?.cancel()
    }

    public var currentTokenID: UUID? {
        lock.lock()
        defer { lock.unlock() }
        return current?.id
    }

    public var isOccupied: Bool {
        currentTokenID != nil
    }
}
