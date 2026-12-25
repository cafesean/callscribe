@testable import CallScribe
import XCTest

final class LoginItemTests: XCTestCase {
    func testRegistersAgainAfterRenameFromCallScribe() {
        // First launch of HyprVox.app: no recorded path yet, Start at Login on.
        XCTAssertTrue(LoginItem.needsRegisterAgain(
            enabled: true, recordedPath: nil, currentPath: "/Applications/HyprVox.app", recordedPathExists: false))
        // Recorded for the old bundle, which install.sh moved to the Trash.
        XCTAssertTrue(LoginItem.needsRegisterAgain(
            enabled: true, recordedPath: "/Applications/CallScribe.app", currentPath: "/Applications/HyprVox.app",
            recordedPathExists: false))
    }

    func testLeavesItAloneOtherwise() {
        XCTAssertFalse(LoginItem.needsRegisterAgain(
            enabled: false, recordedPath: nil, currentPath: "/Applications/HyprVox.app", recordedPathExists: false))
        XCTAssertFalse(LoginItem.needsRegisterAgain(
            enabled: true, recordedPath: "/Applications/HyprVox.app", currentPath: "/Applications/HyprVox.app",
            recordedPathExists: true))
        // Another copy still on disk (a dev build in dist/): do not steal its login item.
        XCTAssertFalse(LoginItem.needsRegisterAgain(
            enabled: true, recordedPath: "/Applications/HyprVox.app", currentPath: "/tmp/dist/HyprVox.app",
            recordedPathExists: true))
    }
}
