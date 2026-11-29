import Foundation

/// Injectable capability policy for a given build variant.
///
/// This is compile-time / composition-root policy, not runtime Apple-account detection.
/// Personal Team builds cannot provision iCloud containers; HealthKit remains available.
public struct BuildCapabilities: Sendable, Equatable {
    public let isPersonalTeamBuild: Bool
    public let supportsAppManagedICloud: Bool
    public let selectableDestinationKinds: [ExportDestinationKind]
    public let signingExpiryGuidance: String

    public init(
        isPersonalTeamBuild: Bool,
        supportsAppManagedICloud: Bool,
        selectableDestinationKinds: [ExportDestinationKind],
        signingExpiryGuidance: String
    ) {
        self.isPersonalTeamBuild = isPersonalTeamBuild
        self.supportsAppManagedICloud = supportsAppManagedICloud
        self.selectableDestinationKinds = selectableDestinationKinds
        self.signingExpiryGuidance = signingExpiryGuidance
    }

    /// Paid-team / container-capable build. Existing iCloud behavior is preserved.
    public static let full = BuildCapabilities(
        isPersonalTeamBuild: false,
        supportsAppManagedICloud: true,
        selectableDestinationKinds: ExportDestinationKind.implemented,
        signingExpiryGuidance: "Use your Apple Developer team in Xcode Signing & Capabilities. Paid-team provisioning duration follows your membership."
    )

    /// Free Personal Team build: HealthKit + Local Files + REST. No app-managed iCloud container.
    public static let personal = BuildCapabilities(
        isPersonalTeamBuild: true,
        supportsAppManagedICloud: false,
        selectableDestinationKinds: [.localFiles, .restAPI],
        signingExpiryGuidance: "Personal Team provisioning profiles expire approximately seven days after issuance. Re-run from Xcode to renew. Avoid deleting the app as a routine renewal step; deletion can destroy local data."
    )

    /// Resolved from the active compilation condition. Not a guess about the signed-in account.
    public static var current: BuildCapabilities {
        #if OPENHEALTH_PERSONAL
        return .personal
        #else
        return .full
        #endif
    }

    public var displayName: String {
        isPersonalTeamBuild ? "Personal Team" : "Full"
    }

    public func isSelectable(_ kind: ExportDestinationKind) -> Bool {
        kind.isImplemented && selectableDestinationKinds.contains(kind)
    }

    public func canExecute(_ kind: ExportDestinationKind) -> Bool {
        isSelectable(kind)
    }

    public func unavailabilityExplanation(for kind: ExportDestinationKind) -> String? {
        if kind == .iCloudDrive && !supportsAppManagedICloud {
            return "Automatic app-managed iCloud Drive is unavailable in the Personal Team build because free Apple Developer accounts cannot provision iCloud containers. Use Local Files, Share → Save to Files (you can choose iCloud Drive manually in the Files app), or REST. Existing iCloud destinations are left intact and are not silently converted to Local Files."
        }
        if !kind.isImplemented {
            return "\(kind.displayName) is not implemented yet."
        }
        if !selectableDestinationKinds.contains(kind) {
            return "\(kind.displayName) is not available in this build."
        }
        return nil
    }
}

public enum DestinationCapabilityError: Error, Equatable, LocalizedError {
    case unsupported(kind: ExportDestinationKind, explanation: String)

    public var errorDescription: String? {
        switch self {
        case .unsupported(_, let explanation):
            return explanation
        }
    }
}
