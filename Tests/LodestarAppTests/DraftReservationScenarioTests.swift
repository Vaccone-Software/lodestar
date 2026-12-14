@testable import lodestar
@testable import LodestarDraft
@testable import LodestarLanguage
@testable import LodestarText
import XCTest

final class DraftReservationScenarioTests: XCTestCase {
    private func timed(_ text: String, _ start: Double, _ end: Double) -> Heard {
        Heard(text, words: [Heard.Word(text, start: start, end: end)])
    }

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

    func testAnEarRewriteBeforeReservedWordsMovesThem() {
        let ear = FakeEar(answer: "Then rerun the build.")
        ear.holdFirst()
        let stage = Stage()
        stage.draft.ear = ear
        stage.speech.held.append([Float](repeating: 0.01, count: 16000 * 6), rate: 16000)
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

    func testAnOldReservationDoesNotStopTheNewSessionsGhost() {
        let stage = reservedThenRestarted()
        stage.speech.hear("new words")
        XCTAssertEqual(stage.draft.buffer.ghost, "new words")
    }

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
