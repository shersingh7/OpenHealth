import Foundation

/// Foundation-only notification adapter. Avoids importing UserNotifications in Core.
public enum AutomationNotificationAuthorization: Sendable, Equatable {
    case authorized
    case provisional
    case denied
    case notDetermined
    case other
}

public protocol AutomationNotifying: Sendable {
    func notificationAuthorization() async -> AutomationNotificationAuthorization
    func postCompletion(automationName: String, success: Bool, recordCount: Int)
}
