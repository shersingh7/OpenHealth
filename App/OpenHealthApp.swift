import SwiftUI
import BackgroundTasks

@main
struct OpenHealthApp: App {
    @StateObject private var container = AppContainer.live()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        // Register background task handler early. Live container attaches itself in AppContainer.live().
        BackgroundTaskRegistration.register()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(container)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                Task {
                    try? await container.automationCoordinator.reconcileBackgroundRequest()
                }
            } else if phase == .active {
                Task {
                    await container.automationCoordinator.executeDueAutomations()
                }
            }
        }
    }
}

/// Captures the due-batch token so a stale expiration cannot cancel a later run.
private final class ExpirationTokenBox: @unchecked Sendable {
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

/// Thin registration bridge — does not construct services.
@MainActor
enum BackgroundTaskRegistration {
    private static weak var container: AppContainer?

    static func attach(container: AppContainer) {
        self.container = container
    }

    static func register() {
        BGTaskScheduler.shared.register(
            forTaskWithIdentifier: AutomationCoordinator.taskIdentifier,
            using: nil
        ) { task in
            Task { @MainActor in
                guard let refresh = task as? BGAppRefreshTask else {
                    task.setTaskCompleted(success: false)
                    return
                }
                handle(refresh)
            }
        }
    }

    private static func handle(_ task: BGAppRefreshTask) {
        guard let container else {
            task.setTaskCompleted(success: false)
            return
        }

        let tokenBox = ExpirationTokenBox()
        let work = Task { @MainActor in
            // Hydrate schedules and run due work even when UI never appears.
            try? await container.automationCoordinator.hydrateMissingScheduleDates()
            let due = await container.automationCoordinator.executeDueAutomations { id in
                tokenBox.set(id)
            }
            try? await container.automationCoordinator.reconcileBackgroundRequest()
            return due
        }

        task.expirationHandler = {
            let tokenID = tokenBox.get()
            Task { @MainActor in
                await container.automationCoordinator.handleExpiration(tokenID: tokenID)
            }
            work.cancel()
        }

        Task {
            let due = await work.value
            // Operational failures (persist/export/cancel) are not reported as pure success.
            let success = !work.isCancelled && due.backgroundSuccess
            task.setTaskCompleted(success: success)
        }
    }
}
