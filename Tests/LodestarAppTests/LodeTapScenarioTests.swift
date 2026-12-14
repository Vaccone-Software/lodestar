@testable import lodestar
@testable import LodestarConfig
@testable import LodestarCore
@testable import LodestarNavigator
@testable import LodestarRecords
@testable import LodestarShell
import XCTest

final class LodeTapScenarioTests: XCTestCase {
    private var stage: Stage!

    override func setUp() {
        super.setUp()
        stage = Stage()
    }

    override func tearDown() {
        stage = nil
        super.tearDown()
    }

    private func setTap(_ on: Bool) {
        var config = stage.engine.config
        config.lodeTap = on
        stage.engine.config = config
    }

    func testATapThenALetterIsTheGestureTheHoldWouldBe() {
        stage.tapLode()
        stage.clock.advance(by: 0.2)
        let swallowed = stage.press("s")
        XCTAssertTrue(swallowed, "the letter was the instrument's")
        XCTAssertEqual(stage.actions.summoned.map(\.target), [.app("Slack")])
        XCTAssertTrue(stage.engine.isQuiet, "a plain summon: the phrase ended with the key")
    }

    func testTheArmSpendsItselfOnOneKey() {
        stage.tapLode()
        stage.clock.advance(by: 0.1)
        stage.press("s")
        stage.clock.advance(by: 0.1)
        XCTAssertFalse(stage.press("s"), "the second s is typing")
        XCTAssertEqual(stage.actions.summoned.count, 1)
    }

    func testATapFollowedByNothingExpiresSilently() {
        stage.tapLode()
        stage.clock.advance(by: HotkeyEngine.armSeconds + 0.1)
        XCTAssertFalse(stage.press("s"), "typed, not summoned")
        XCTAssertTrue(stage.actions.summoned.isEmpty)
    }

    func testATapPutsNothingOnTheGlass() {
        stage.tapLode()
        for _ in 0 ..< 4 {
            stage.clock.advance(by: 0.2)
            XCTAssertFalse(stage.engine.pill.isVisible, "nothing appears while the arm stands")
        }
        XCTAssertTrue(stage.press("s"), "and the gesture still lands")
        XCTAssertFalse(stage.engine.pill.isVisible)
        XCTAssertEqual(stage.actions.summoned.map(\.target), [.app("Slack")])
    }

    func testEscapeDisarmsAndIsSwallowed() {
        stage.tapLode()
        stage.clock.advance(by: 0.1)
        XCTAssertTrue(stage.press("escape"), "aimed at the instrument")
        XCTAssertFalse(stage.press("s"), "typed")
        XCTAssertTrue(stage.actions.summoned.isEmpty)
    }

    func testADoubleTapIsAssentAndNeverLeavesAnArm() {
        stage.raiseChip()
        stage.doubleTapLode()
        XCTAssertEqual(stage.edits, [.bindTarget(chain: ["n"], target: "Notes")])
        stage.clock.advance(by: 0.1)
        XCTAssertFalse(stage.press("s"), "no arm survives the second tap")
        XCTAssertTrue(stage.actions.summoned.isEmpty)
    }

    func testAHoldStillPeeksAndStillGestures() {
        stage.hold()
        stage.clock.advance(by: 0.5)
        XCTAssertEqual(stage.hud.owner, .guide, "the map appears under a hold as ever")
        XCTAssertTrue(stage.press("s"))
        stage.release()
        XCTAssertEqual(stage.actions.summoned.map(\.target), [.app("Slack")])
        XCTAssertFalse(stage.presses.last?.armed ?? true, "a held gesture is not an armed one")
    }

    func testTheSwitchOffMakesATapMeanNothingAgain() {
        setTap(false)
        stage.tapLode()
        stage.clock.advance(by: 0.1)
        XCTAssertFalse(stage.press("s"), "typed")
        XCTAssertTrue(stage.actions.summoned.isEmpty)
    }

    func testAPostedTapArmsNothing() {
        stage.tapLode(posted: true)
        stage.clock.advance(by: 0.1)
        XCTAssertFalse(stage.press("s"), "an agent's tap is not a hand's")
        XCTAssertTrue(stage.actions.summoned.isEmpty)
    }

    func testTheRawRecordMarksTheArmedPress() throws {
        stage.tapLode()
        stage.clock.advance(by: 0.1)
        stage.press("s")
        let armed = try XCTUnwrap(stage.presses.last)
        XCTAssertTrue(armed.armed)
        XCTAssertTrue(armed.gesture, "swallowed, and still a hand's press")
        XCTAssertEqual(armed.kind, .letter)
        stage.press("a")
        XCTAssertFalse(try XCTUnwrap(stage.presses.last?.armed), "ordinary typing is not marked")
    }

    func testAHoldMainOnlyHearsLateIsStillAHold() {
        stage.happened(2.0) { stage.hold() }
        stage.happened(0.0) { stage.release() }
        XCTAssertFalse(stage.press("s"), "two seconds of lode is a hold, however late main reads it")
        XCTAssertTrue(stage.actions.summoned.isEmpty)
    }

    func testAnArmIsMeasuredFromTheKeysOwnTime() {
        stage.happened(3.0) { stage.hold() }
        stage.happened(2.9) { stage.release() }
        var swallowed = true
        stage.happened(1.0) { swallowed = stage.press("s") }
        XCTAssertFalse(swallowed, "the letter came almost two seconds after the tap")
        XCTAssertTrue(stage.actions.summoned.isEmpty)
    }

    func testTwoTapsFarApartAreNotADoubleTapWhenReadTogether() {
        stage.raiseChip()
        stage.happened(3.0) { stage.hold() }
        stage.happened(2.9) { stage.release() }
        stage.happened(0.2) { stage.hold() }
        stage.happened(0.1) { stage.release() }
        XCTAssertEqual(stage.edits, [], "taps nearly three seconds apart are not one double tap")
    }
}
