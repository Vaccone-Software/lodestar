import XCTest
@testable import lodestar
import LodestarCore

/// The place the hand's cut-in keeps for words still in flight
/// (`Draft.Reservation`), through the real draft: it is spent by its own
/// session's final, never by a later session's, and a pass's rewrite of the
/// words before it moves it along.
final class DraftReservationScenarioTests: XCTestCase {
    private func timed(_ text: String, _ start: Double, _ end: Double) -> Heard {
        Heard(text, words: [Heard.Word(text, start: start, end: end)])
    }

    /// Two keys over a volatile: the first came while nothing was drawn and
    /// held the place, the second settled the ghost drawn since. The final
    /// for those words spends the reservation, and the next utterance lands
    /// at the cursor, after them, not at the first key's stale place.
    func testTheNextUtteranceLandsAfterTheFirstWhenTwoKeysCameOverAVolatile() {
        let stage = Stage()
        stage.lode(".")
        stage.speech.level(0.6)
        stage.press("o")
        stage.speech.hear("hello there")
        stage.press("k")
        stage.speech.settle("hello there")
        stage.speech.settle("second thing")
        let text = stage.draft.buffer.text
        guard let first = text.range(of: "hello there"), let second = text.range(of: "second thing") else {
            return XCTFail("both utterances land: \(text)")
        }
        XCTAssertLessThan(first.lowerBound, second.lowerBound, "said second, lands second: \(text)")
    }

    /// Words reserved in one session whose final never came: a session
    /// started again (a new input) has its own words, and its first final
    /// lands beside the reserved ones rather than over them.
    func testANewSessionsFirstFinalDoesNotOverwriteReservedWords() {
        let stage = Stage()
        stage.speech.settlesOnStop = false
        stage.lode(".")
        stage.speech.settle("keep")
        stage.speech.hear("these words")
        stage.press("x")
        XCTAssertTrue(stage.draft.buffer.text.contains("these words"))
        stage.draft.selectInput("Other Microphone")
        XCTAssertEqual(stage.speech.listens, 2)
        stage.speech.settle("brand new")
        let text = stage.draft.buffer.text
        XCTAssertTrue(text.contains("these words"), "the reserved words stand: \(text)")
        XCTAssertTrue(text.contains("brand new"), "and the new session's words land: \(text)")
    }

    /// The ear rewrites the phrase before reserved words after they were
    /// reserved: the reservation moves with the change in length, and the
    /// final for the reserved words still replaces them in place.
    func testAnEarRewriteBeforeReservedWordsMovesThem() {
        let ear = FakeEar(answer: "Then rerun the build.")
        ear.holdFirst()
        let stage = Stage()
        stage.draft.ear = ear
        stage.speech.held.append([Float](repeating: 0.01, count: 16_000 * 6), rate: 16_000)
        stage.lode(".")
        stage.speech.settle(timed("Then rerun the bill.", 0, 2))
        stage.speech.hear("and the tes")
        stage.press("x")
        ear.release()
        stage.pump(until: { stage.draft.buffer.text.contains("build") })
        stage.speech.settle("and the tests")
        let text = stage.draft.buffer.text
        XCTAssertTrue(text.contains("and the tests"), "the final replaced the reserved words: \(text)")
        XCTAssertFalse(text.contains("tes x") || text.contains("tesx"), "no half word is left: \(text)")
    }

    /// A ghost the session before left standing (its stop settled nothing)
    /// has no final coming: a key settles it as text, and the new
    /// session's first final lands beside it, not over it.
    func testAGhostAnEarlierSessionLeftIsNotReservedForTheNextOne() {
        let stage = Stage()
        stage.speech.settlesOnStop = false
        stage.lode(".")
        stage.speech.hear("and these")
        stage.draft.selectInput("Other Microphone")
        XCTAssertEqual(stage.draft.buffer.ghost, "and these")
        stage.press("x")
        stage.speech.settle("fresh words")
        let text = stage.draft.buffer.text
        XCTAssertTrue(text.contains("and these"), "the old ghost stands as text: \(text)")
        XCTAssertTrue(text.contains("fresh words"), "\(text)")
    }

    /// Words reserved in a session whose final never came, and the session
    /// started again: the stale reservation must not hold the new session
    /// back. Its words draw a ghost as any session's do.
    func testAnOldReservationDoesNotStopTheNewSessionsGhost() {
        let stage = reservedThenRestarted()
        stage.speech.hear("new words")
        XCTAssertEqual(stage.draft.buffer.ghost, "new words")
    }

    /// And a key over the new session's voice holds its place, as in any session.
    func testAnOldReservationDoesNotStopTheNewSessionsAnchor() {
        let stage = reservedThenRestarted()
        stage.speech.level(0.6)
        stage.press("y")
        stage.speech.settle("spoken first")
        let text = stage.draft.buffer.text
        guard let spoken = text.range(of: "spoken first"), let typed = text.range(of: "y", options: .backwards) else {
            return XCTFail(text)
        }
        XCTAssertLessThan(spoken.lowerBound, typed.lowerBound, "said before the key, lands before it: \(text)")
    }

    private func reservedThenRestarted() -> Stage {
        let stage = Stage()
        stage.speech.settlesOnStop = false
        stage.lode(".")
        stage.speech.hear("these words")
        stage.press("x")
        stage.draft.selectInput("Other Microphone")
        XCTAssertEqual(stage.speech.listens, 2)
        return stage
    }
}
