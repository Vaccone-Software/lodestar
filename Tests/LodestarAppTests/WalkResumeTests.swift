import XCTest
@testable import lodestar
@testable import LodestarCore

/// The walk controller begun at a saved place: what the walk owes there is
/// done, not only computed. Nothing is drawn: `adopt` puts no window up.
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
}
