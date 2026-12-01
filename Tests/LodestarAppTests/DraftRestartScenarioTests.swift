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

    /// A restart whose stop never completes does not leave the draft deaf:
    /// at the stop's bound the next session starts, and the old session's
    /// finals, if they come after all, are its own and are dropped.
    func testARestartWhoseStopNeverCompletesStartsTheNextSessionAtTheBound() {
        let stage = restarting()
        stage.clock.advance(by: Draft.Lifecycle.stopSeconds - 0.1)
        XCTAssertEqual(stage.speech.listens, 1, "still waiting for the stop")
        stage.clock.advance(by: 0.2)
        XCTAssertEqual(stage.speech.listens, 2, "the next session starts at the bound")
        XCTAssertEqual(stage.speech.lastInput, "Other Microphone")
        stage.speech.finish()
        XCTAssertFalse(stage.draft.buffer.text.contains("the rest"), stage.draft.buffer.text)
        stage.speech.settle("new words")
        XCTAssertTrue(stage.draft.buffer.text.contains("new words"), stage.draft.buffer.text)
    }

    // MARK: - Which sessions ⏎ and esc wait for

    /// A session that never said it was listening (a headset still waking)
    /// owes no words: ⏎ lands what was typed at once.
    func testReturnBeforeTheMicIsUpLandsAtOnce() {
        let stage = Stage()
        stage.speech.slowToListen = true
        stage.speech.slowToStop = true
        stage.lode(".")
        stage.press("h"); stage.press("i")
        stage.press("return")
        XCTAssertFalse(stage.draft.isOpen, "nothing was heard, nothing to wait for")
        XCTAssertEqual(stage.pasteboard, ["hi"])
    }

    func testEscBeforeTheMicIsUpKeepsTheTextAtOnce() {
        let stage = Stage()
        stage.speech.slowToListen = true
        stage.speech.slowToStop = true
        stage.lode(".")
        stage.press("h"); stage.press("i")
        stage.draft.cancel(reason: "escape")
        XCTAssertEqual(stage.pasteboard, ["hi"], "written now, not after a stop that owes nothing")
    }

    /// A session that listened and then failed may still owe its last
    /// words: ⏎ waits for its stop, though it no longer reads as listening.
    func testReturnAfterAListeningSessionFailedWaitsForItsWords() {
        let stage = Stage()
        stage.speech.slowToStop = true
        stage.lode(".")
        stage.speech.settle("first part")
        stage.speech.finalsOnStop = [Heard("and the rest")]
        stage.speech.fail()
        stage.press("return")
        XCTAssertTrue(stage.draft.isOpen, "waiting for the failed session's stop")
        stage.speech.finish()
        XCTAssertFalse(stage.draft.isOpen)
        XCTAssertTrue((stage.pasteboard.last ?? "").contains("the rest"), "\(stage.pasteboard)")
    }

    func testEscAfterAListeningSessionFailedKeepsItsWords() {
        let stage = Stage()
        stage.speech.slowToStop = true
        stage.lode(".")
        stage.speech.settle("first part")
        stage.speech.finalsOnStop = [Heard("and the rest")]
        stage.speech.fail()
        stage.draft.cancel(reason: "escape")
        XCTAssertTrue(stage.pasteboard.isEmpty, "esc waits for the stop")
        stage.speech.finish()
        XCTAssertTrue((stage.pasteboard.last ?? "").contains("the rest"), "\(stage.pasteboard)")
    }

    /// Muted, the drained words would be discarded: ⏎ does not wait for a
    /// restart's stop it has no use for.
    func testReturnWhileMutedDuringARestartLandsAtOnce() {
        let stage = Stage()
        stage.speech.slowToStop = true
        stage.lode(".")
        stage.speech.settle("first part")
        stage.lode(".", shift: true)
        stage.draft.selectInput("Other Microphone")
        stage.press("return")
        XCTAssertFalse(stage.draft.isOpen)
        XCTAssertEqual(stage.pasteboard, ["first part."])
    }

    // MARK: - Words before the session says it is listening

    /// A headset whose start ran out its budget after the engine came alive
    /// is said listening only then, and its words arrive before: a session
    /// that has delivered a word owes the rest of them, said listening or not.
    func testReturnAfterWordsBeforeListeningWaitsForTheFinal() {
        let stage = Stage()
        stage.speech.slowToListen = true
        stage.speech.slowToStop = true
        stage.lode(".")
        stage.speech.hear("hello there")
        stage.speech.settlesOnStop = false
        stage.speech.finalsOnStop = [Heard("hello there friend")]
        stage.press("return")
        XCTAssertTrue(stage.draft.isOpen, "the session that delivered words is waited for")
        stage.speech.finish()
        XCTAssertFalse(stage.draft.isOpen)
        XCTAssertEqual(stage.pasteboard.count, 1)
        XCTAssertTrue((stage.pasteboard.last ?? "").contains("hello there friend"), "\(stage.pasteboard)")
    }

    func testEscAfterWordsBeforeListeningKeepsTheFinal() {
        let stage = Stage()
        stage.speech.slowToListen = true
        stage.speech.slowToStop = true
        stage.lode(".")
        stage.speech.hear("hello there")
        stage.speech.settlesOnStop = false
        stage.speech.finalsOnStop = [Heard("hello there friend")]
        stage.draft.cancel(reason: "escape")
        XCTAssertTrue(stage.pasteboard.isEmpty, "esc waits for the stop")
        stage.speech.finish()
        XCTAssertTrue((stage.pasteboard.last ?? "").contains("hello there friend"), "\(stage.pasteboard)")
    }

    /// A microphone that came alive before the session said listening may
    /// be mid-word: its stop is waited for too.
    func testReturnAfterTheMicCameAliveBeforeListeningWaitsForTheFinal() {
        let stage = Stage()
        stage.speech.slowToListen = true
        stage.speech.slowToStop = true
        stage.lode(".")
        stage.speech.alive()
        stage.speech.finalsOnStop = [Heard("said just now")]
        stage.press("return")
        XCTAssertTrue(stage.draft.isOpen)
        stage.speech.finish()
        XCTAssertEqual(stage.pasteboard.count, 1)
        XCTAssertTrue((stage.pasteboard.last ?? "").contains("said just now"), "\(stage.pasteboard)")
    }

    /// The wait is for the session standing now, not any session that
    /// listened: the one before has been stopped and drained.
    func testReturnWaitsOnlyForTheSessionStandingNow() {
        let stage = Stage()
        stage.lode(".")
        stage.speech.settle("first part")
        stage.speech.slowToListen = true
        stage.draft.selectInput("Other Microphone")
        XCTAssertEqual(stage.speech.listens, 2, "the new session has begun and not yet listened")
        stage.speech.slowToStop = true
        stage.press("h"); stage.press("i")
        stage.press("return")
        XCTAssertFalse(stage.draft.isOpen, "the new session owes nothing: ⏎ lands at once")
        XCTAssertEqual(stage.pasteboard.count, 1)
        let landed = stage.pasteboard.last ?? ""
        XCTAssertTrue(landed.contains("first part") && landed.hasSuffix("hi"), landed)
    }

    func testEscWaitsOnlyForTheSessionStandingNow() {
        let stage = Stage()
        stage.lode(".")
        stage.speech.settle("first part")
        stage.speech.slowToListen = true
        stage.draft.selectInput("Other Microphone")
        stage.speech.slowToStop = true
        stage.draft.cancel(reason: "escape")
        XCTAssertEqual(stage.pasteboard.count, 1, "written now")
        XCTAssertTrue((stage.pasteboard.last ?? "").contains("first part"), "\(stage.pasteboard)")
    }

    // MARK: - The record

    /// How long the hand waited for the microphone, once per session: the
    /// second `.listening` of a bridge handing over to a headset is not a
    /// second wait, and a session that delivered words first still counts
    /// from when it said it was listening.
    func testTheListenWaitIsRecordedOncePerSession() {
        let stage = Stage()
        stage.speech.slowToListen = true
        stage.lode(".")
        stage.clock.advance(by: 1.5)
        stage.speech.hear("early")
        stage.speech.ready()
        stage.speech.ready()
        stage.observations.flush()
        let waits = stage.observations.log.readAll().filter { $0.kind == .latency && $0.verb == "draft-listen" }
        XCTAssertEqual(waits.count, 1)
        XCTAssertEqual(waits.first?.seconds ?? 0, 1.5, accuracy: 0.01)
        stage.clock.advance(by: 1)
        stage.draft.selectInput("Other Microphone")
        stage.speech.ready()
        stage.observations.flush()
        let after = stage.observations.log.readAll().filter { $0.kind == .latency && $0.verb == "draft-listen" }
        XCTAssertEqual(after.count, 2, "a new session is a new wait")
        XCTAssertEqual(after.last?.seconds ?? 0, 2.5, accuracy: 0.01)
    }
}
