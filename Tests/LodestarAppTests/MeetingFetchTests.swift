import EventKit
@testable import lodestar
import XCTest

final class MeetingFetchTests: XCTestCase {
    func testACancelledOrAllDayEventIsNotAMeetingToJoin() {
        XCTAssertTrue(MeetingController.isHeld(allDay: false, status: .confirmed))
        XCTAssertTrue(MeetingController.isHeld(allDay: false, status: .none), "most calendars say nothing")
        XCTAssertTrue(MeetingController.isHeld(allDay: false, status: .tentative))
        XCTAssertFalse(MeetingController.isHeld(allDay: false, status: .canceled))
        XCTAssertFalse(MeetingController.isHeld(allDay: true, status: .confirmed))
    }
}
