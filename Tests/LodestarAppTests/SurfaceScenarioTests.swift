@testable import lodestar
@testable import LodestarConfig
@testable import LodestarCore
@testable import LodestarNavigator
@testable import LodestarRecords
@testable import LodestarShell
import XCTest

final class SurfaceScenarioTests: XCTestCase {
    func testACompletedChainTakesTheGlassAndTheCoachKnows() {
        let stage = Stage()
        stage.raiseChip()

        stage.lode("s")

        XCTAssertEqual(stage.actions.summoned.map(\.target), [.app("Slack")])
        XCTAssertEqual(stage.hud.owner, .none)
        XCTAssertFalse(stage.coach.chipVisible)
        stage.clock.advance(by: Coach.seenSeconds + 1)
        XCTAssertNil(stage.ledger, "an erased chip was never read, so nothing is spent")
    }

    func testAFreeLetterAsksForItsAppOverTheChipAndTheChipYields() {
        let stage = Stage()
        stage.raiseChip()

        stage.lode("q")

        XCTAssertEqual(stage.searcher.asked?.letters, ["q"])
        XCTAssertFalse(stage.coach.chipVisible)
        XCTAssertEqual(stage.hud.owner, .none)
        XCTAssertTrue(stage.actions.summoned.isEmpty)
    }

    func testAFlashGoesOverTheChipAndTheChipYields() {
        let stage = Stage()
        stage.raiseChip()

        stage.hud.flash("✕ That did not work")

        XCTAssertEqual(stage.hud.owner, .flash)
        XCTAssertFalse(stage.coach.chipVisible)
        stage.clock.advance(by: 4.1)
        XCTAssertEqual(stage.hud.owner, .none, "a flash fades on its own")
        XCTAssertTrue(stage.actions.summoned.isEmpty)
    }

    func testAFlashWithNoClaimBeforeItStillDisplacesTheChip() {
        let stage = Stage()
        stage.actions.focused = nil
        stage.raiseChip()

        stage.lode("0")

        XCTAssertEqual(stage.hud.owner, .flash)
        XCTAssertFalse(stage.coach.chipVisible)
    }

    func testAChainGuideDisplacesTheChipAndEscapeClearsIt() {
        let stage = Stage()
        stage.raiseChip()

        stage.hold()
        stage.press("b")
        XCTAssertEqual(stage.hud.owner, .guide)
        XCTAssertFalse(stage.coach.chipVisible)
        XCTAssertEqual(stage.engine.stateDescription, "chain(graph, 'b')")

        stage.press("escape")
        stage.release()
        XCTAssertEqual(stage.hud.owner, .none)
        XCTAssertEqual(stage.engine.stateDescription, "idle")
    }

    func testAChainEndingLeavesAFlashThatArrivedDuringIt() {
        let stage = Stage()
        stage.hold()
        stage.press("b")
        XCTAssertEqual(stage.hud.owner, .guide)
        stage.hud.flash("✓ Copied")
        stage.press("escape")
        stage.release()
        XCTAssertEqual(stage.engine.stateDescription, "idle")
        XCTAssertEqual(stage.hud.owner, .flash, "the chain hides its own guide, not a flash it does not own")
    }

    func testThePeekTakesTheGlassAndReleaseGivesItBack() {
        let stage = Stage()
        stage.raiseChip()

        stage.hold()
        stage.clock.advance(by: 0.5)
        XCTAssertTrue(stage.engine.isPeeking)
        XCTAssertEqual(stage.hud.owner, .guide)
        XCTAssertFalse(stage.coach.chipVisible)

        stage.release()
        XCTAssertFalse(stage.engine.isPeeking)
        XCTAssertEqual(stage.hud.owner, .none)
    }

    func testABarOrAModeSaysOnceThatItTakesTheKeys() {
        let stage = Stage()
        var opened = 0
        stage.engine.onTakingKeys = { opened += 1 }

        stage.lode("space")
        stage.engine.publishQuiet()
        stage.engine.publishQuiet()
        XCTAssertEqual(opened, 1)

        stage.lode("space")
        stage.engine.publishQuiet()
        XCTAssertEqual(opened, 1)

        stage.lode("`")
        stage.engine.publishQuiet()
        XCTAssertTrue(stage.engine.pill.isVisible)
        XCTAssertEqual(opened, 2)
    }

    func testOpeningABarDisplacesTheChip() {
        let stage = Stage()
        stage.raiseChip()

        stage.lode("space")

        XCTAssertTrue(stage.searcher.isVisible)
        XCTAssertFalse(stage.coach.chipVisible)
        XCTAssertFalse(stage.engine.isQuiet)

        stage.lode("space")
        XCTAssertFalse(stage.searcher.isVisible)
        XCTAssertTrue(stage.engine.isQuiet)
    }

    func testWindowWorkLeavesTheChipStanding() {
        let stage = Stage()
        stage.raiseChip()

        stage.lode("2")

        XCTAssertEqual(stage.actions.indexJumps, [2])
        XCTAssertEqual(stage.hud.owner, .coach)
        XCTAssertTrue(stage.coach.chipVisible)
        stage.clock.advance(by: Coach.seenSeconds)
        XCTAssertEqual(stage.ledger?.offers, 1)
    }

    func testTheChipRedrawnIsNotATakeover() {
        let stage = Stage()
        stage.raiseChip()

        stage.coach.presentParked()

        XCTAssertEqual(stage.hud.owner, .coach)
        XCTAssertTrue(stage.coach.chipVisible)
        stage.clock.advance(by: Coach.seenSeconds)
        XCTAssertEqual(stage.ledger?.offers, 1)
    }

    func testAReadChipIsBilledOnceAndAnUnansweredOneStoodFull() {
        let stage = Stage()
        stage.raiseChip()

        stage.clock.advance(by: Coach.seenSeconds)
        XCTAssertEqual(stage.ledger?.offers, 1)
        XCTAssertEqual(stage.ledger?.lastShowingStood, false)

        stage.clock.advance(by: Coach.chipSeconds)
        XCTAssertFalse(stage.coach.chipVisible)
        XCTAssertEqual(stage.hud.owner, .none)
        XCTAssertEqual(stage.ledger?.offers, 1, "expiry is not a second offer")
        XCTAssertEqual(stage.ledger?.lastShowingStood, true)
        XCTAssertEqual(stage.ledger?.status, .offered, "ignoring is not an answer")
        XCTAssertNotNil(stage.coach.standing, "the suggestion stays on offer")
    }

    func testABoundaryMidChainWaitsForQuiet() {
        let stage = Stage()
        stage.stand()

        stage.hold()
        stage.press("b")
        stage.boundary()
        stage.clock.advance(by: Coach.settleSeconds + 1)
        XCTAssertEqual(stage.hud.owner, .guide)
        XCTAssertFalse(stage.coach.chipVisible)

        stage.press("escape")
        stage.release()
        stage.boundary()
        stage.clock.advance(by: Coach.settleSeconds + 0.1)
        XCTAssertEqual(stage.hud.owner, .coach)
        XCTAssertTrue(stage.coach.chipVisible)
    }

    func testASecondBoundaryRestartsTheSettle() {
        let stage = Stage()
        stage.stand()

        stage.boundary()
        stage.clock.advance(by: 3)
        stage.boundary()
        stage.clock.advance(by: 3)
        XCTAssertFalse(stage.coach.chipVisible, "only three seconds since the last boundary")
        stage.clock.advance(by: Coach.settleSeconds - 3 + 0.1)
        XCTAssertTrue(stage.coach.chipVisible)
        XCTAssertEqual(stage.hud.owner, .coach)
    }

    func testLodeDeleteAnswersAStandingChipAndSwallowsTheKey() {
        let stage = Stage()
        stage.raiseChip()

        let swallowed = stage.lode("delete")

        XCTAssertTrue(swallowed)
        XCTAssertEqual(stage.ledger?.status, .never)
        XCTAssertFalse(stage.coach.chipVisible)
        XCTAssertNil(stage.coach.standing)
        XCTAssertEqual(stage.hud.owner, .flash, "the small flash is the receipt")
    }

    func testLodeDeleteFromAPeekIsSwallowedWhenPuttingThePeekAwayRetiresTheChip() {
        let stage = Stage()
        stage.hold()
        stage.clock.advance(by: 2)
        XCTAssertTrue(stage.engine.isPeeking)
        stage.engine.coachDelete = { [unowned stage] in stage.engine.isPeeking }
        XCTAssertTrue(stage.press("delete"), "the chip is asked before the peek goes, or the app in front gets ⌘⌫")
        XCTAssertFalse(stage.engine.isPeeking, "the peek was put away")
        stage.release()
    }

    func testLodeDeleteWithNothingStandingPassesThrough() {
        let stage = Stage()

        let swallowed = stage.lode("delete")

        XCTAssertFalse(swallowed)
        XCTAssertEqual(stage.hud.owner, .none)
    }

    func testADoubleTapAssentsAndWritesOneLine() {
        let stage = Stage()
        stage.raiseChip()

        stage.doubleTapLode()

        XCTAssertEqual(stage.edits, [.bindTarget(chain: ["n"], target: "Notes")])
        XCTAssertEqual(stage.ledger?.status, .accepted)
        XCTAssertFalse(stage.coach.chipVisible)
        XCTAssertEqual(stage.hud.owner, .none)
        XCTAssertNil(stage.coach.standing)
    }

    func testAPostedDoubleTapAgreesToNothing() {
        let stage = Stage()
        stage.raiseChip()

        stage.doubleTapLode(posted: true)

        XCTAssertTrue(stage.edits.isEmpty)
        XCTAssertTrue(stage.coach.chipVisible)
        XCTAssertEqual(stage.hud.owner, .coach)
    }

    func testAPostedNavigationDoesNotSpeak() {
        let stage = Stage()
        stage.stand()

        stage.lode("s", posted: true)
        stage.clock.advance(by: Coach.settleSeconds + 1)
        XCTAssertEqual(stage.actions.summoned.count, 1, "the summon itself still happens")
        XCTAssertFalse(stage.coach.chipVisible)
        XCTAssertEqual(stage.hud.owner, .none)

        stage.lode("s")
        stage.clock.advance(by: Coach.settleSeconds + 0.1)
        XCTAssertTrue(stage.coach.chipVisible)
        XCTAssertEqual(stage.hud.owner, .coach)
    }

    func testAVoiceAboveTheCoachTakesTheGesture() {
        var assents = 0
        var dismissals = 0
        let voice = Voice(assent: { assents += 1; return true },
                          dismiss: { dismissals += 1; return true })
        let stage = Stage(voices: [voice])
        stage.raiseChip()

        stage.doubleTapLode()
        XCTAssertEqual(assents, 1)
        XCTAssertTrue(stage.edits.isEmpty)
        XCTAssertNotNil(stage.coach.standing)

        XCTAssertTrue(stage.lode("delete"), "a taken dismissal is still swallowed")
        XCTAssertEqual(dismissals, 1)
        XCTAssertNotEqual(stage.ledger?.status, .never)
        XCTAssertNotNil(stage.coach.standing)
    }

    func testATapThenDeleteDismissesAsTheHoldDoes() {
        var dismissals = 0
        let voice = Voice(assent: { false }, dismiss: { dismissals += 1; return true })
        let stage = Stage(voices: [voice])

        stage.tapLode()
        stage.clock.advance(by: 0.2)

        XCTAssertTrue(stage.press("delete"), "the tapped lode arms ⌫ as the hold would")
        XCTAssertEqual(dismissals, 1)
        XCTAssertFalse(stage.press("delete"), "the arm is spent, so the next ⌫ is typing")
        XCTAssertEqual(dismissals, 1)
    }

    func testATapThenDeleteWithNothingStandingPassesThrough() {
        let stage = Stage()

        stage.tapLode()
        stage.clock.advance(by: 0.2)

        XCTAssertFalse(stage.press("delete"))
        XCTAssertEqual(stage.hud.owner, .none)
    }

    func testAVoiceThatDeclinesIsPassedOver() {
        let voice = Voice(assent: { false }, dismiss: { false })
        let stage = Stage(voices: [voice])
        stage.raiseChip()

        stage.doubleTapLode()

        XCTAssertEqual(stage.edits.count, 1)
        XCTAssertEqual(stage.ledger?.status, .accepted)
    }
}
