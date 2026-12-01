import XCTest
@testable import lodestar
@testable import LodestarCore

/// The chord phrase through the tap: letters under one unbroken hold of
/// lode compose, and nothing else does.
final class LodePhraseScenarioTests: XCTestCase {

    private func summonBrave(_ stage: Stage) {
        _ = stage.press("b")
        _ = stage.press("x")
    }

    /// The baseline: two letters under one hold, the second beside.
    func testTwoLettersUnderOneHoldCompose() {
        let stage = Stage()
        stage.hold()
        _ = stage.press("s")
        summonBrave(stage)
        stage.release()
        XCTAssertEqual(stage.actions.summoned.map(\.beside), [false, true])
        XCTAssertEqual(stage.actions.phrases, [.opens(1), .joins(1)], "one phrase, two letters")
    }

    /// The tap goes off with lode's release in the dark: the hold that
    /// follows is a new one, and its first letter replaces rather than
    /// joining the phrase before the outage.
    func testAPhraseDoesNotSurviveATapOutageThatLostLodesRelease() {
        let stage = Stage()
        stage.hold()
        _ = stage.press("s")
        // macOS switches the tap off; lode comes up while it is off.
        stage.tapDisabled()
        // A new hold, and a letter.
        stage.hold()
        summonBrave(stage)
        stage.release()
        XCTAssertEqual(stage.actions.summoned.count, 2)
        XCTAssertEqual(stage.actions.summoned.last?.beside, false, "a fresh hold's first letter is a plain summon")
    }

    /// The same, when the thumb stayed down through the outage: the hold
    /// cannot be known to be unbroken, so the phrase is over.
    func testAPhraseDoesNotSurviveATapOutageEvenWithLodeStillDown() {
        let stage = Stage()
        stage.hold()
        _ = stage.press("s")
        stage.tapDisabled(lodeStillDown: true)
        summonBrave(stage)
        stage.release()
        XCTAssertEqual(stage.actions.summoned.last?.beside, false)
    }

    /// Lode's release never reached the tap, and the next key, typed into
    /// the draft without lode, is one the grammar never sees. Its flags
    /// still say lode is up, so the phrase is over: the next hold's letter
    /// is a plain summon.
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
}
