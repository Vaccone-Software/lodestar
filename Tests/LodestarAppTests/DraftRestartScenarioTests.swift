import XCTest
@testable import lodestar
import LodestarCore

/// A session being let go for a new one (a new input, a retry) still owes
/// the words it was settling. While its stop drains, nothing may start a
/// session over it or end the draft without them: `lode .` waits for it,
/// `⏎` lands them, `esc` keeps them.
final class DraftRestartScenarioTests: XCTestCase {
    /// A draft whose session is restarting on a new input, its old session's
    /// stop still draining "and the rest".
    private func restarting() -> Stage {
        let stage = Stage()
        stage.speech.slowToStop = true
        stage.lode(".")
        stage.speech.settle("first part")
        stage.speech.finalsOnStop = [Heard("and the rest")]
        stage.draft.selectInput("Other Microphone")
        XCTAssertEqual(stage.speech.listens, 1, "the new session waits for the old one's stop")
        return stage
    }

    func testTheDoorKeyWhileASessionRestartsWaitsForItsStop() {
        let stage = restarting()
        stage.lode(".")
        XCTAssertEqual(stage.speech.listens, 1, "no session is started over one still stopping")
        stage.speech.finish()
        XCTAssertTrue(stage.draft.buffer.text.contains("the rest"), stage.draft.buffer.text)
        XCTAssertEqual(stage.speech.listens, 2, "the next session starts once the stop is done")
    }

    func testReturnWhileASessionRestartsLandsItsLastWords() {
        let stage = restarting()
        stage.press("return")
        XCTAssertTrue(stage.draft.isOpen, "⏎ waits for the words still draining")
        stage.speech.finish()
        XCTAssertFalse(stage.draft.isOpen)
        XCTAssertEqual(stage.pasteboard.count, 1)
        XCTAssertTrue((stage.pasteboard.last ?? "").contains("the rest"), "\(stage.pasteboard)")
        XCTAssertEqual(stage.speech.listens, 1, "nothing listens after the draft has gone")
    }

    func testEscWhileASessionRestartsKeepsItsLastWords() {
        let stage = restarting()
        stage.draft.cancel(reason: "escape")
        XCTAssertFalse(stage.draft.isOpen)
        XCTAssertTrue(stage.pasteboard.isEmpty, "esc waits for the stop, as it does for a listening session")
        stage.speech.finish()
        XCTAssertEqual(stage.pasteboard.count, 1)
        XCTAssertTrue((stage.pasteboard.last ?? "").contains("the rest"), "\(stage.pasteboard)")
        XCTAssertEqual(stage.speech.listens, 1)
    }

    func testAReturnWhoseRestartNeverStopsLandsAtTheBound() {
        let stage = restarting()
        stage.press("return")
        stage.clock.advance(by: DraftController.landBackstopSeconds + 0.1)
        XCTAssertFalse(stage.draft.isOpen, "the stopping stage's wait")
        XCTAssertEqual(stage.pasteboard, ["first part."])
    }

    /// A failure is not listening: the line, the record and the commit
    /// read it so.
    func testAFailedSessionIsNotListening() {
        let stage = Stage()
        stage.lode(".")
        XCTAssertEqual(stage.draft.state["listening"] as? Bool, true)
        stage.speech.fail()
        XCTAssertEqual(stage.draft.state["listening"] as? Bool, false)
        stage.speech.ready()
        XCTAssertEqual(stage.draft.state["listening"] as? Bool, true)
        stage.speech.wedge()
        XCTAssertEqual(stage.draft.state["listening"] as? Bool, false)
    }
}
