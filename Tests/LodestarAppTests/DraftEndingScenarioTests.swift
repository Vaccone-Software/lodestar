@testable import lodestar
@testable import LodestarDraft
@testable import LodestarLanguage
@testable import LodestarText
import XCTest

final class DraftEndingScenarioTests: XCTestCase {
    private func standard() -> Stage {
        let stage = Stage()
        stage.draft.editingStyle = .standard
        return stage
    }

    func testADoorKeyWhileReturnWaitsNeverStartsTheMicrophone() {
        let stage = Stage()
        stage.targetAnswers = false
        stage.lode(".", shift: true)
        stage.press("h"); stage.press("i")
        stage.press("return")
        XCTAssertTrue(stage.draft.isOpen, "the landing waits on the target")
        stage.lode(".")
        XCTAssertEqual(stage.speech.listens, 0, "a draft that is ending asks for no microphone")
        stage.clock.advance(by: DraftController.targetWaitSeconds + 0.1)
        XCTAssertFalse(stage.draft.isOpen)
        XCTAssertEqual(stage.speech.openSessions, 0, "nothing on screen, nothing listening")
        XCTAssertEqual(stage.pasteboard, ["hi"])
    }

    func testMutingWhileReturnWaitsStillLandsTheFinalsTheStopDrains() {
        let stage = Stage()
        stage.speech.slowToStop = true
        stage.lode(".")
        stage.speech.settle("first part")
        stage.speech.finalsOnStop = [Heard("and the rest")]
        stage.press("return")
        stage.lode(".", shift: true)
        stage.speech.finish()
        XCTAssertFalse(stage.draft.isOpen)
        XCTAssertEqual(stage.pasteboard.count, 1)
        XCTAssertTrue((stage.pasteboard.last ?? "").contains("the rest"),
                      "words said into a committed draft land in it: \(stage.pasteboard)")
    }

    func testAStopThatNeverCompletesLandsAtItsBound() {
        let stage = Stage()
        stage.speech.slowToStop = true
        stage.lode(".")
        stage.speech.settle("send this")
        stage.speech.hear("and this")
        stage.press("return")
        stage.clock.advance(by: DraftController.landBackstopSeconds - 0.1)
        XCTAssertTrue(stage.draft.isOpen, "still waiting for the stop")
        stage.clock.advance(by: 0.2)
        XCTAssertFalse(stage.draft.isOpen, "the stage's wait ran out")
        XCTAssertEqual(stage.pasteboard, ["send this and this."])
        stage.speech.finish()
        XCTAssertEqual(stage.posted.map(\.key), ["v"], "landed once")
    }

    private func ghostBetweenSessions() -> Stage {
        let stage = standard()
        stage.speech.settlesOnStop = false
        stage.lode(".")
        stage.speech.settle("sent so far")
        stage.speech.hear("and these")
        stage.speech.slowToListen = true
        stage.draft.selectInput("Other Microphone")
        XCTAssertEqual(stage.draft.buffer.ghost, "and these")
        return stage
    }

    func testReturnLandsTheGhostEscWouldKeep() {
        let kept = ghostBetweenSessions()
        kept.press("escape")
        let landed = ghostBetweenSessions()
        landed.press("return")
        XCTAssertFalse(landed.draft.isOpen)
        XCTAssertEqual(kept.pasteboard, ["sent so far and these"])
        XCTAssertEqual(landed.pasteboard, ["sent so far and these."], "⏎ lands the words esc would keep, its last sentence ended")
        XCTAssertEqual(landed.speech.openSessions, 0)
    }

    func testAQuitWhileEscWaitsKeepsTheText() {
        let stage = standard()
        stage.speech.slowToStop = true
        stage.lode(".")
        stage.speech.settle("Meet at noon")
        stage.speech.hear("by the door")
        stage.press("escape")
        XCTAssertFalse(stage.draft.isOpen)
        XCTAssertTrue(stage.pasteboard.isEmpty, "esc waits for the stop")
        stage.draft.cancel(reason: "quit")
        XCTAssertEqual(stage.pasteboard, ["Meet at noon by the door"],
                       "the process is going: what esc promised is written now")
        stage.speech.finish()
        stage.clock.advance(by: DraftController.departBackstopSeconds + 0.1)
        XCTAssertEqual(stage.pasteboard.count, 1, "written once")
    }

    func testAQuitWithADraftOpenAgainKeepsBothNewestLast() {
        let stage = standard()
        stage.speech.slowToStop = true
        stage.lode(".")
        stage.speech.settle("Old words")
        stage.press("escape")
        stage.speech.slowToStop = false
        stage.lode(".", shift: true)
        stage.press("n"); stage.press("e"); stage.press("w")
        stage.draft.cancel(reason: "quit")
        XCTAssertEqual(stage.pasteboard, ["Old words", "new"], "the open draft is the newer clip")
    }
}
