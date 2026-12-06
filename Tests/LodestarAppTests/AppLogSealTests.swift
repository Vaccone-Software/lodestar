@testable import lodestar
@testable import LodestarCore
import XCTest

final class AppLogSealTests: XCTestCase {
    func testTestsNeverWriteTheLiveLog() {
        XCTAssertFalse(Log.fileEnabled)
    }
}
