@testable import lodestar
@testable import LodestarNavigator
import Stoic
import XCTest

final class BoundedWatchTests: XCTestCase {
    func testTheAppsCopyIsWatchedForFourHundredMilliseconds() {
        let looks = SelectController.appCopyLooks
        XCTAssertEqual(looks.maximumAttempts, 9)
        XCTAssertEqual(looks.schedule.maximalDelays(limit: 20), Array(repeating: .milliseconds(50), count: 8))
        XCTAssertEqual(looks.maximumTotalDelay, .milliseconds(400))
    }

    func testTheFocusedWindowIsLookedForForFourSeconds() {
        let looks = ScrollController.discoveryLooks
        XCTAssertEqual(looks.maximumAttempts, 16)
        XCTAssertEqual(looks.schedule.maximalDelays(limit: 20),
                       Array(repeating: ScrollController.discoveryInterval, count: 15))
        XCTAssertEqual(ScrollController.discoveryInterval + looks.maximumTotalDelay, .seconds(4))
    }
}
