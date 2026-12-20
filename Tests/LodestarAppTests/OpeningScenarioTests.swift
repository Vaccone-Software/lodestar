import AppKit
@testable import lodestar
@testable import LodestarConfig
@testable import LodestarCore
@testable import LodestarEngine
@testable import LodestarNavigator
@testable import LodestarRecords
@testable import LodestarShell
import XCTest

final class OpeningScenarioTests: XCTestCase {
    private var shown: Set<String> = []

    private func stage() -> Stage {
        let stage = Stage()
        shown = []
        stage.engine.openingDue = { [unowned self] in !shown.contains($0.rawValue) }
        stage.engine.openingShown = { [unowned self] in shown.insert($0.rawValue) }
        return stage
    }

    private func finish(_ stage: Stage) {
        while let run = stage.engine.openings.run, run.index < run.scenes.count - 1 {
            stage.engine.openings.take(.advance)
        }
        XCTAssertTrue(stage.press("return"), "the last key is the opening's")
        XCTAssertFalse(stage.engine.openingUp)
    }

    func testTheFirstScrollShowsItsOpeningAndThenScrolls() {
        let stage = stage()
        stage.lode("`")
        XCTAssertEqual(stage.engine.openings.run?.opening, .scroll)
        XCTAssertEqual(stage.engine.grammarState, .idle, "nothing scrolls yet")
        XCTAssertFalse(stage.engine.isQuiet, "the keys are the opening's")
        finish(stage)
        stage.pump(until: { stage.engine.grammarState == .scroll })
        XCTAssertEqual(stage.engine.grammarState, .scroll)
        XCTAssertTrue(stage.engine.pill.isVisible)
        stage.press("escape")
        stage.lode("`")
        XCTAssertFalse(stage.engine.openingUp, "once, and never again")
        XCTAssertEqual(stage.engine.grammarState, .scroll)
    }

    func testStarQuestionMarkOnTheLastSceneOpensTheDoorWithItsKeys() {
        let stage = stage()
        stage.lode("`")
        while let run = stage.engine.openings.run, run.index < run.scenes.count - 1 {
            stage.engine.openings.take(.advance)
        }
        stage.hold()
        stage.press("/", shift: true)
        stage.release()
        XCTAssertFalse(stage.engine.openingUp)
        stage.pump(until: { stage.engine.grammarState == .scroll })
        XCTAssertEqual(stage.engine.grammarState, .scroll)
        XCTAssertTrue(stage.engine.doorPanel.isVisible)
        stage.press("escape")
        XCTAssertFalse(stage.engine.doorPanel.isVisible)
    }

    func testEscapeSkipsTheOpeningAndOpensTheDoor() {
        let stage = stage()
        stage.lode("`")
        XCTAssertTrue(stage.press("escape"))
        XCTAssertFalse(stage.engine.openingUp)
        stage.pump(until: { stage.engine.grammarState == .scroll })
        XCTAssertEqual(stage.engine.grammarState, .scroll)
        XCTAssertFalse(stage.engine.doorPanel.isVisible, "the keys were not asked for")
        stage.press("escape")
        XCTAssertEqual(stage.engine.grammarState, .idle, "the door's own escape ends it")
        XCTAssertFalse(stage.press("j"), "the keys are the app's again")
    }

    func testEscapeSkipsTheFirstKeepAndShowsTheCards() {
        let stage = stage()
        stage.seedClip("one")
        stage.press("v", shift: true, command: true)
        stage.press("escape")
        stage.pump(until: { stage.engine.grammarState == .paste(searching: false) })
        XCTAssertEqual(stage.engine.grammarState, .paste(searching: false))
        stage.press("escape")
    }

    func testAnEscapeHeldTooLongDoesNotCloseTheDoorItOpened() {
        let stage = stage()
        stage.lode("`")
        stage.keyDown("escape")
        stage.pump(until: { stage.engine.grammarState == .scroll })
        XCTAssertTrue(stage.pressRepeat("escape"))
        XCTAssertEqual(stage.engine.grammarState, .scroll)
        stage.keyUp("escape")
        stage.press("escape")
        XCTAssertEqual(stage.engine.grammarState, .idle)
    }

    func testEscapeOnAReplayOpensNothing() {
        let stage = stage()
        stage.engine.play(.scroll)
        stage.press("escape")
        XCTAssertFalse(stage.engine.openingUp)
        stage.settle(turns: 3)
        XCTAssertEqual(stage.engine.grammarState, .idle)
        XCTAssertFalse(stage.press("j"), "the keys are the app's again")
    }

    func testEveryKeyIsTheOpeningsWhileItIsUp() {
        let stage = stage()
        stage.lode("`")
        XCTAssertTrue(stage.press("q"))
        XCTAssertTrue(stage.press("w", command: true), "no shortcut reaches the app behind it")
        XCTAssertTrue(stage.wheel.isEmpty)
        stage.press("escape")
    }

    func testTheFirstKeepShowsItsOpeningAndThenTheCards() {
        let stage = stage()
        stage.seedClip("one")
        stage.press("v", shift: true, command: true)
        XCTAssertEqual(stage.engine.openings.run?.opening, .keep)
        finish(stage)
        stage.pump(until: { stage.engine.grammarState == .paste(searching: false) })
        XCTAssertEqual(stage.engine.grammarState, .paste(searching: false))
        stage.press("escape")
    }

    func testKeysPostedByAnAppNeverMeetAnOpening() {
        let stage = stage()
        stage.hold(posted: true)
        stage.press("`", posted: true)
        stage.release(posted: true)
        XCTAssertFalse(stage.engine.openingUp)
        stage.press("escape")
    }

    func testAnOpeningThatIsNotDueNeverShows() {
        let stage = stage()
        stage.engine.openingDue = { _ in false }
        stage.lode("`")
        XCTAssertFalse(stage.engine.openingUp)
        stage.press("escape")
    }

    func testStarQuestionMarkStillShowsEveryKeyOutsideADoor() {
        let stage = stage()
        stage.hold()
        stage.press("/", shift: true)
        stage.release()
        XCTAssertFalse(stage.engine.openingUp, "the question mark is not Select")
        XCTAssertTrue(stage.engine.cheatVisible)
        stage.press("escape")
    }

    func testHoldingStarShowsTheMapAndLettingGoTakesItDown() {
        let stage = stage()
        stage.hold()
        stage.clock.advance(by: 1)
        XCTAssertTrue(stage.engine.isPeeking)
        XCTAssertEqual(stage.hud.owner, .guide)
        stage.release()
        XCTAssertEqual(stage.hud.owner, SurfaceOwner.none)
    }

    func testTheMapLeavesOutWhatIsTurnedOff() {
        let names = StarMap.names(disabled: ["`", ";"], editor: false)
        XCTAssertNil(names["`"])
        XCTAssertNil(names[";"])
        XCTAssertNil(names["tab"])
        XCTAssertEqual(names["/"], "Select")
    }
}
