@testable import LodestarCore
import XCTest

final class LogSealTests: XCTestCase {
    func testTestsNeverWriteTheLiveLog() {
        XCTAssertFalse(Log.fileEnabled)
    }
}
