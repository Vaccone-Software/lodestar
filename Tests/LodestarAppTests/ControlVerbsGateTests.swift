@testable import lodestar
@testable import LodestarSettings
import XCTest

final class ControlVerbsGateTests: XCTestCase {
    func testOnlyADevelopmentBuildOrOneAskedToDrivesTheDraft() {
        XCTAssertTrue(ControlVerbs.drivesDraft(developmentBuild: true, environment: [:]))
        XCTAssertFalse(ControlVerbs.drivesDraft(developmentBuild: false, environment: [:]))
        XCTAssertFalse(ControlVerbs.drivesDraft(developmentBuild: false, environment: ["LODESTAR_CONTROL_DRAFT": "0"]))
        XCTAssertTrue(ControlVerbs.drivesDraft(developmentBuild: false, environment: ["LODESTAR_CONTROL_DRAFT": "1"]))
    }

    func testEachRecordFlagClearsItsRecordAndBothClearBoth() {
        func cleared(_ logbook: Bool, _ health: Bool) -> [Bool] {
            let answer = recordsCleared(logbookOnly: logbook, healthOnly: health)
            return [answer.logbook, answer.health]
        }
        XCTAssertEqual(cleared(false, false), [true, true])
        XCTAssertEqual(cleared(true, false), [true, false])
        XCTAssertEqual(cleared(false, true), [false, true])
        XCTAssertEqual(cleared(true, true), [true, true], "both named: both")
    }
}
