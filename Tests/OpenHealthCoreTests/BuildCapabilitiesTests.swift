// XCTest provided by MiniXCTest in this target
import Foundation
@testable import OpenHealthCore

final class BuildCapabilitiesTests: XCTestCase {
    func testPersonalDisablesAppManagedICloud() {
        let personal = BuildCapabilities.personal
        XCTAssertTrue(personal.isPersonalTeamBuild)
        XCTAssertFalse(personal.supportsAppManagedICloud)
        XCTAssertTrue(personal.isSelectable(.localFiles))
        XCTAssertTrue(personal.isSelectable(.restAPI))
        XCTAssertFalse(personal.isSelectable(.iCloudDrive))
        XCTAssertFalse(personal.canExecute(.iCloudDrive))
        XCTAssertNotNil(personal.unavailabilityExplanation(for: .iCloudDrive))
        XCTAssertTrue(personal.signingExpiryGuidance.contains("seven days"))
    }

    func testFullPreservesICloud() {
        let full = BuildCapabilities.full
        XCTAssertFalse(full.isPersonalTeamBuild)
        XCTAssertTrue(full.supportsAppManagedICloud)
        XCTAssertTrue(full.canExecute(.iCloudDrive))
        XCTAssertTrue(full.canExecute(.localFiles))
        XCTAssertTrue(full.canExecute(.restAPI))
        XCTAssertNil(full.unavailabilityExplanation(for: .iCloudDrive))
    }

    func testPlannedDestinationsStayUnavailable() {
        XCTAssertFalse(BuildCapabilities.full.isSelectable(.googleDrive))
        XCTAssertFalse(BuildCapabilities.personal.isSelectable(.dropbox))
        XCTAssertNotNil(BuildCapabilities.full.unavailabilityExplanation(for: .mqtt))
    }

    func testCurrentMatchesCompilationCondition() {
        #if OPENHEALTH_PERSONAL
        XCTAssertTrue(BuildCapabilities.current.isPersonalTeamBuild)
        #else
        XCTAssertFalse(BuildCapabilities.current.isPersonalTeamBuild)
        XCTAssertEqual(BuildCapabilities.current, .full)
        #endif
    }
}
