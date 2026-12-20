@testable import lodestar
@testable import LodestarConfig
@testable import LodestarSettings
import XCTest

final class WalkResumeTests: XCTestCase {
    func testAWalkResumedPastItsDoorsStepsIsMarkedComplete() {
        let controller = WalkController()
        var completed = 0
        var steps: [Int] = []
        controller.markCompleted = { completed += 1 }
        controller.persistStep = { steps.append($0) }

        controller.adopt(Walk(door: .keep, resumeAt: 1))
        XCTAssertEqual(completed, 0, "a step still to take")
        controller.adopt(Walk(door: .write, resumeAt: 2))
        XCTAssertEqual(completed, 1, "the engine it would have offered is gone: the walk is complete, and marked so")
        XCTAssertEqual(steps, [1, 2])
        XCTAssertFalse(controller.cardVisible)
    }

    func testNotNowClosesThePermissionAndSaysItWasDeclined() {
        let controller = WalkController()
        var declined = 0, granted = 0
        controller.declined = { declined += 1 }
        controller.askPermission { granted += 1 }
        XCTAssertTrue(controller.isUp)
        controller.leavePermission()
        XCTAssertFalse(controller.isUp)
        XCTAssertEqual(declined, 1)
        XCTAssertEqual(granted, 0)
    }
}
