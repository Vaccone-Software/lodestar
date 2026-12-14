@testable import lodestar
@testable import LodestarDraft
@testable import LodestarNavigator
@testable import LodestarRecords
@testable import LodestarWindows
import XCTest

final class LodePhraseScenarioTests: XCTestCase {
    private func summonBrave(_ stage: Stage) {
        _ = stage.press("b")
        _ = stage.press("x")
    }

    func testTwoLettersUnderOneHoldCompose() {
        let stage = Stage()
        stage.hold()
        _ = stage.press("s")
        summonBrave(stage)
        stage.release()
        XCTAssertEqual(stage.actions.summoned.map(\.beside), [false, true])
        XCTAssertEqual(stage.actions.phrases, [.opens(1), .joins(1)], "one phrase, two letters")
    }

    func testAPhraseDoesNotSurviveATapOutageThatLostLodesRelease() {
        let stage = Stage()
        stage.hold()
        _ = stage.press("s")
        stage.tapDisabled()
        stage.hold()
        summonBrave(stage)
        stage.release()
        XCTAssertEqual(stage.actions.summoned.count, 2)
        XCTAssertEqual(stage.actions.summoned.last?.beside, false, "a fresh hold's first letter is a plain summon")
    }

    func testAPhraseDoesNotSurviveATapOutageEvenWithLodeStillDown() {
        let stage = Stage()
        stage.hold()
        _ = stage.press("s")
        stage.tapDisabled(lodeStillDown: true)
        summonBrave(stage)
        stage.release()
        XCTAssertEqual(stage.actions.summoned.last?.beside, false)
    }

    func testAKeyWithoutLodeEndsThePhraseEvenWhenTheGrammarNeverSeesIt() {
        let stage = Stage()
        stage.lode(".")
        XCTAssertTrue(stage.draft.isOpen)
        stage.hold()
        _ = stage.press("s")
        stage.releaseUnheard()
        _ = stage.press("a")
        stage.hold()
        summonBrave(stage)
        stage.release()
        XCTAssertEqual(stage.actions.summoned.count, 2)
        XCTAssertEqual(stage.actions.summoned.last?.beside, false)
    }

    func testShiftAfterAnOutageWithLodeStillDownKeepsTheHoldsClock() {
        let stage = Stage()
        stage.hold()
        stage.clock.advance(by: 1.0)
        stage.tapDisabled(lodeStillDown: true)
        stage.clock.advance(by: 0.5)
        stage.shift(true)
        stage.shift(false)
        stage.clock.advance(by: 0.5)
        _ = stage.press("s")
        stage.release()
        stage.observations.flush()
        let chain = stage.observations.log.recent(days: 30, now: stage.clock.now.addingTimeInterval(1))
            .last { $0.kind == .chain }
        let gap = try? XCTUnwrap(chain?.gaps?.first)
        XCTAssertEqual(gap ?? 0, 2.0, accuracy: 0.01, "timed from lode going down, not from the shift")
    }

    private func lastGap(_ stage: Stage) -> Double? {
        stage.observations.flush()
        return stage.observations.log.recent(days: 30, now: stage.clock.now.addingTimeInterval(1))
            .last { $0.kind == .chain }?.gaps?.first
    }

    func testLodePressedAgainAfterAnOutageRestartsTheChainClock() {
        for keycode: CGKeyCode in [54, 55, 63, 0, 0x6F] {
            let stage = Stage()
            stage.hold()
            stage.clock.advance(by: 1.0)
            stage.tapDisabled()
            stage.clock.advance(by: 0.5)
            stage.hold(keycode: keycode)
            stage.clock.advance(by: 0.4)
            _ = stage.press("s")
            stage.release()
            XCTAssertEqual(lastGap(stage) ?? 0, 0.4, accuracy: 0.01, "keycode \(keycode): timed from the second press")
        }
    }

    func testLodePressedAfterAnOutageIsAFreshHold() {
        let stage = Stage()
        stage.hold()
        stage.tapDisabled()
        stage.hold()
        stage.clock.advance(by: 0.6)
        XCTAssertTrue(stage.engine.isPeeking, "a new hold peeks as ever")
        stage.release()
        XCTAssertFalse(stage.engine.isPeeking)
    }

    func testLodeLetGoAndPressedAgainAfterAnOutagePeeks() {
        let stage = Stage()
        stage.hold()
        stage.tapDisabled(lodeStillDown: true)
        stage.release()
        stage.hold()
        stage.clock.advance(by: 0.6)
        XCTAssertTrue(stage.engine.isPeeking)
        stage.release()
    }
}
