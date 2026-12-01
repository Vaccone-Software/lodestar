import XCTest
@testable import LodestarCore
@testable import lodestar

final class AppLogSealTests: XCTestCase {
    func testTestsNeverWriteTheLiveLog() {
        XCTAssertFalse(Log.fileEnabled)
    }
}
