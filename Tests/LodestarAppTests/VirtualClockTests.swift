@testable import LodestarShell
import XCTest

final class VirtualClockTests: XCTestCase {
    func testAClockWhoseOwnerIsGoneStandsStillAndSchedulesNothing() throws {
        let start = Date(timeIntervalSince1970: 1_794_225_600)
        var owner: VirtualClock? = VirtualClock(start: start)
        let clock = try XCTUnwrap(owner?.clock)
        owner = nil
        XCTAssertEqual(clock.now(), start)
        var ran = false
        clock.after(1, DispatchWorkItem { ran = true })
        XCTAssertFalse(ran)
    }
}
