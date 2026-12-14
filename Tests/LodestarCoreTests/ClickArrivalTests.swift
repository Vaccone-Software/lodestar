@testable import LodestarConfig
import XCTest

final class ClickArrivalTests: XCTestCase {
    private func decide(home: CGDirectDisplayID?, active: CGDirectDisplayID = 1,
                        members: Int) -> ClickArrival
    {
        ClickArrivalRule.decide(browserHome: home, activeDisplay: active,
                                membersOnActiveDisplay: members)
    }

    func testParkedOntoAQuietDisplayPlaces() {
        XCTAssertEqual(decide(home: nil, members: 1), .place)
    }

    func testParkedOntoAnEmptyDisplayPlaces() {
        XCTAssertEqual(decide(home: nil, members: 0), .place)
    }

    func testParkedBesideAnArrangementHolds() {
        XCTAssertEqual(decide(home: nil, members: 2), .chip)
        XCTAssertEqual(decide(home: nil, members: 3), .chip)
    }

    func testAlreadyOnTheActiveDisplayDoesNothing() {
        XCTAssertEqual(decide(home: 1, active: 1, members: 1), .nothing)
        XCTAssertEqual(decide(home: 1, active: 1, members: 2), .nothing)
    }

    func testOnAnotherDisplayPlacesWithoutDisturbing() {
        XCTAssertEqual(decide(home: 2, active: 1, members: 1), .place)
        XCTAssertEqual(decide(home: 2, active: 1, members: 4), .place)
    }

    func testThresholdIsTheRulesOwn() {
        let quiet = ClickArrivalRule.quietMembers
        XCTAssertEqual(decide(home: nil, members: quiet), .place)
        XCTAssertEqual(decide(home: nil, members: quiet + 1), .chip)
    }

    func testNoArrangementIsEverFlattenedByALink() {
        for members in 2 ... 6 {
            XCTAssertNotEqual(decide(home: nil, members: members), .place)
            XCTAssertEqual(decide(home: 1, active: 1, members: members), .nothing)
        }
    }
}
