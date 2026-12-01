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

    // MARK: - The hold across an outage

    /// The thumb stays on lode through an outage and shift comes down: that
    /// is the same hold going on, not a fresh lode, so the chain's clock
    /// keeps the moment lode went down, and the recall gap is measured from
    /// there rather than from the shift.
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

    /// The recall gap of the last completed chain.
    private func lastGap(_ stage: Stage) -> Double? {
        stage.observations.flush()
        return stage.observations.log.recent(days: 30, now: stage.clock.now.addingTimeInterval(1))
            .last { $0.kind == .chain }?.gaps?.first
    }

    /// Lode let go in the dark and pressed again after an outage, under any
    /// key code it arrives with (right ⌘, left ⌘, fn, or a shim's own): a
    /// new hold, and the chain's clock starts at this press.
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

    /// Lode itself pressed after an outage is a fresh hold: the peek rises.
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

    /// Lode held through the outage, then let go and pressed again: the
    /// press is a fresh hold.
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
