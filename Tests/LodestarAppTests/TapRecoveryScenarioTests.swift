@testable import lodestar
@testable import LodestarCore
import XCTest

final class TapRecoveryScenarioTests: XCTestCase {
    private func chainInFlight(_ stage: Stage) {
        stage.hold()
        stage.press("'")
        guard case .chain = stage.engine.grammarState else {
            return XCTFail("a chain is under way: \(stage.engine.grammarState)")
        }
    }

    func testATapOutageMidChainLeavesTheKeyboardFree() {
        let stage = Stage()
        chainInFlight(stage)
        stage.tapDisabled()
        XCTAssertEqual(stage.engine.grammarState, .idle, "what was in flight is forgotten")
        XCTAssertFalse(stage.press("a"), "the next letter reaches the app")
        XCTAssertFalse(stage.press("s"))
    }

    func testAnInterruptionByInputRecoversTheSameWay() {
        let stage = Stage()
        chainInFlight(stage)
        stage.tapDisabled(byTimeout: false)
        XCTAssertEqual(stage.engine.grammarState, .idle)
        XCTAssertFalse(stage.press("a"))
    }

    func testALensLetsTheKeysGoAfterAnOutage() {
        let stage = Stage()
        stage.lode("`")
        XCTAssertEqual(stage.engine.grammarState, .scroll)
        stage.tapDisabled()
        XCTAssertEqual(stage.engine.grammarState, .idle)
        XCTAssertFalse(stage.engine.pill.isVisible, "the lens's pill goes with it")
        XCTAssertFalse(stage.press("j"), "j is a letter again")
    }

    func testLodeHeldThroughAnOutageStartsAFreshGesture() {
        let stage = Stage()
        chainInFlight(stage)
        stage.tapDisabled(lodeStillDown: true)
        XCTAssertEqual(stage.engine.grammarState, .idle)
        stage.press("space")
        stage.pump(until: { stage.searcher.isVisible })
        stage.release()
        stage.press("escape")
        XCTAssertFalse(stage.press("a"), "and after it, letters are letters")
    }

    func testAGestureWorksAgainAfterAnOutage() {
        let stage = Stage()
        stage.hold()
        stage.tapDisabled()
        stage.lode("space")
        stage.pump(until: { stage.searcher.isVisible })
        stage.press("escape")
    }

    func testPressesInFlightAreStrandedNotTimed() {
        let stage = Stage()
        var stranded: [KeyPress] = []
        stage.engine.onHumanPress = {
            press in if press.hold == nil {
                stranded.append(press)
            }
        }
        var resets = 0
        stage.engine.onTapReset = { resets += 1 }
        XCTAssertFalse(stage.keyDown("j"))
        stage.clock.advance(by: 30)
        stage.tapDisabled()
        XCTAssertEqual(resets, 1, "the outage is counted")
        XCTAssertEqual(stranded.count, 1, "the press whose release was lost leaves with no hold")
        var timed: [KeyPress] = []
        stage.engine.onHumanPress = { timed.append($0) }
        stage.keyUp("j")
        XCTAssertFalse(timed.contains { ($0.hold ?? 0) > 1 }, "no hold measured across the outage")
    }
}
