import AppKit
@testable import lodestar
import XCTest

final class FrontmostAppTests: XCTestCase {
    func testAnActivationSetsTheAppInFront() {
        let tracker = FrontmostApp.shared
        let me = NSRunningApplication.current
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didActivateApplicationNotification, object: nil,
                                                   userInfo: [NSWorkspace.applicationUserInfoKey: me])
        XCTAssertEqual(tracker.current?.pid, me.processIdentifier)
        XCTAssertEqual(tracker.current?.bundleID, me.bundleIdentifier)
        XCTAssertEqual(tracker.current?.name, me.localizedName)
    }

    func testThePollsOnMainNeverAskLaunchServices() throws {
        for name in ["EditorController", "ClipboardController"] {
            let file = DesignDriftTests.appSources.appendingPathComponent("\(name).swift")
            let code = try DesignDriftTests.code(String(contentsOf: file, encoding: .utf8))
            for asking in ["frontmostApplication", "NSRunningApplication(", "runningApplications"] {
                XCTAssertFalse(code.contains(asking), "\(name) asks LaunchServices (\(asking)); read FrontmostApp.shared")
            }
        }
    }
}
