@testable import lodestar
@testable import LodestarDraft
@testable import LodestarLanguage
@testable import LodestarText
import XCTest

final class DraftMicRetryTests: XCTestCase {
    private func note(_ stage: Stage) -> String {
        DraftPanel.note(for: DraftView(buffer: stage.draft.buffer, mode: stage.draft.mode,
                                       speech: stage.draft.speechState, micOn: true,
                                       retrying: stage.draft.state["retrying"] as? Bool ?? false,
                                       destination: nil, replacing: false))
    }

    func testAFailedStartIsAskedForAgainWithNoHand() {
        let stage = Stage()
        stage.lode(".")
        stage.speech.fail()
        XCTAssertEqual(note(stage), "the microphone could not start, trying again")
        XCTAssertEqual(stage.speech.listens, 1, "not on the spot: the failure is said first")

        stage.clock.advance(by: DraftController.retrySeconds[0])
        XCTAssertEqual(stage.speech.listens, 2, "asked again")
        XCTAssertEqual(stage.speech.openSessions, 1, "the failed session was stopped before the next began")
        XCTAssertEqual(stage.draft.state["listening"] as? Bool, true)
        XCTAssertEqual(stage.draft.state["retrying"] as? Bool, false, "listening ends the asking")
    }

    func testTheAskingBacksOffAndNeverStops() throws {
        let stage = Stage()
        stage.speech.slowToListen = true
        stage.lode(".")
        var listens = 1
        for wait in try DraftController.retrySeconds + Array(repeating: XCTUnwrap(DraftController.retrySeconds.last), count: 3) {
            stage.speech.fail()
            stage.clock.advance(by: wait - 0.01)
            XCTAssertEqual(stage.speech.listens, listens, "not before \(wait) s")
            stage.clock.advance(by: 0.01)
            listens += 1
            XCTAssertEqual(stage.speech.listens, listens, "asked again after \(wait) s")
            XCTAssertEqual(stage.speech.openSessions, 1)
        }
    }

    func testAMicrophoneLostMidTakeKeepsTheWords() {
        let stage = Stage()
        stage.lode(".")
        stage.speech.settle("before the radio")
        stage.speech.hear("still settling")
        stage.speech.fail("the microphone stopped")
        XCTAssertEqual(note(stage), "the microphone stopped, trying again")
        stage.clock.advance(by: DraftController.retrySeconds[0])
        XCTAssertEqual(stage.speech.listens, 2)
        stage.speech.settle("and after")
        let text = stage.draft.buffer.text
        XCTAssertTrue(text.contains("before the radio"), text)
        XCTAssertTrue(text.contains("still settling"), "the words in flight landed as this draft's: \(text)")
        XCTAssertTrue(text.contains("and after"), text)
    }

    func testTheDoorAsksAtOnce() {
        let stage = Stage()
        stage.lode(".")
        stage.speech.fail()
        stage.lode(".")
        XCTAssertEqual(stage.speech.listens, 2)
        stage.clock.advance(by: 30)
        XCTAssertEqual(stage.speech.listens, 2, "the scheduled retry was the door's, and is spent")
        XCTAssertEqual(stage.speech.openSessions, 1)
    }

    func testAMutedDraftWaitsForTheDoor() {
        let stage = Stage()
        stage.lode(".")
        stage.speech.fail()
        stage.lode(".", shift: true)
        XCTAssertEqual(stage.draft.state["retrying"] as? Bool, false, "nothing is being asked for")
        stage.clock.advance(by: 30)
        XCTAssertEqual(stage.speech.listens, 1)
        stage.lode(".")
        XCTAssertEqual(stage.speech.listens, 2)
    }

    func testAWaitThatRunsOutMutedLeavesTheSessionStanding() {
        let stage = Stage()
        stage.lode(".")
        stage.speech.fail()
        stage.lode(".", shift: true)
        stage.clock.advance(by: DraftController.retrySeconds[0])
        XCTAssertEqual(stage.speech.stops, 0, "nothing is let go while muted")
        XCTAssertEqual(stage.speech.listens, 1)
        stage.lode(".")
        XCTAssertEqual(stage.speech.stops, 1, "the door lets the failed session go")
        XCTAssertEqual(stage.speech.listens, 2, "and asks")
    }

    func testClosingTheDraftEndsTheAsking() {
        let stage = Stage()
        stage.lode(".")
        stage.speech.fail()
        _ = stage.press("escape")
        _ = stage.press("escape")
        XCTAssertFalse(stage.draft.isOpen)
        stage.clock.advance(by: 30)
        XCTAssertEqual(stage.speech.listens, 1)
        XCTAssertEqual(stage.speech.openSessions, 0)
    }

    func testWhatAskingCannotFixIsNotAsked() {
        for state in [SpeechState.denied, .unavailable, .failed(SpeechState.modelNotInstalled)] {
            XCTAssertFalse(state.retries, "\(state)")
        }
        for why in ["the microphone could not start", "the microphone stopped",
                    "the recognizer could not start", AudioInput.lidClosedWhy]
        {
            XCTAssertTrue(SpeechState.failed(why).retries, why)
        }
        let stage = Stage()
        stage.lode(".")
        stage.speech.fail(SpeechState.modelNotInstalled)
        XCTAssertEqual(note(stage), SpeechState.modelNotInstalled)
        stage.clock.advance(by: 30)
        XCTAssertEqual(stage.speech.listens, 1)
    }

    func testARetryThatNeverSpeaksIsCaughtByTheWatchdog() {
        let stage = Stage()
        stage.lode(".")
        stage.speech.slowToListen = true
        stage.speech.fail()
        stage.clock.advance(by: DraftController.retrySeconds[0])
        XCTAssertEqual(stage.speech.listens, 2)
        stage.clock.advance(by: DraftController.listenWatchdogSeconds)
        XCTAssertEqual(stage.speech.stops, 2, "the silent retry was stopped")
        stage.clock.advance(by: DraftController.retrySeconds[1])
        XCTAssertEqual(stage.speech.listens, 3, "and asked again")
    }

    func testSoundLateInTheWatchdogsWaitDoesNotPutItOff() {
        let stage = Stage()
        stage.speech.slowToListen = true
        stage.lode(".")
        stage.clock.advance(by: DraftController.listenWatchdogSeconds - 1)
        stage.speech.alive()
        stage.speech.hear("a word")
        XCTAssertEqual(stage.speech.stops, 0)
        stage.clock.advance(by: 1)
        XCTAssertEqual(stage.speech.stops, 1, "stopped at the watchdog's own bound")
        XCTAssertEqual(stage.draft.speechState, .failed("the microphone did not start"))
    }

    func testSoundAfterAFailureDoesNotPutTheRetryOff() {
        let stage = Stage()
        stage.speech.slowToListen = true
        stage.lode(".")
        stage.speech.fail()
        stage.clock.advance(by: DraftController.retrySeconds[0] - 0.1)
        stage.speech.alive()
        stage.speech.hear("a word")
        XCTAssertEqual(stage.speech.listens, 1)
        stage.clock.advance(by: 0.1)
        XCTAssertEqual(stage.speech.listens, 2, "asked again at the schedule's first wait")
    }

    func testASecondFailureWhileTheRetryWaitsChangesNothing() {
        let stage = Stage()
        stage.speech.slowToListen = true
        stage.lode(".")
        stage.speech.fail()
        stage.clock.advance(by: 0.5)
        stage.speech.fail("the microphone stopped")
        stage.clock.advance(by: DraftController.retrySeconds[0] - 0.5)
        XCTAssertEqual(stage.speech.listens, 2, "asked at the first failure's wait")
        stage.speech.fail()
        stage.clock.advance(by: DraftController.retrySeconds[1])
        XCTAssertEqual(stage.speech.listens, 3, "the next wait is the schedule's second, not its third")
    }

    func testReportsFromASessionBeingLetGoAreIgnored() {
        let stage = Stage()
        stage.lode(".")
        stage.speech.settle("first part")
        stage.speech.slowToStop = true
        stage.draft.selectInput("Other Microphone")
        stage.speech.fail()
        XCTAssertEqual(stage.draft.state["retrying"] as? Bool, false)
        stage.speech.ready()
        stage.speech.alive()
        XCTAssertEqual(stage.draft.state["listening"] as? Bool, false)
        stage.clock.advance(by: 0.5)
        XCTAssertEqual(stage.speech.listens, 1, "nothing starts over the stop")
        stage.speech.finish()
        XCTAssertEqual(stage.speech.listens, 2, "the next session starts once the stop is done")
        XCTAssertEqual(stage.speech.openSessions, 1)
        XCTAssertEqual(stage.draft.state["listening"] as? Bool, true)
        stage.clock.advance(by: 30)
        XCTAssertEqual(stage.speech.listens, 2, "no stray retry")
    }

    func testALateAnswerFromASessionTheWatchdogStoppedIsIgnored() {
        let stage = Stage()
        stage.speech.slowToListen = true
        stage.lode(".")
        stage.clock.advance(by: DraftController.listenWatchdogSeconds)
        XCTAssertEqual(stage.speech.stops, 1)
        let retrying = stage.draft.state["retrying"] as? Bool
        stage.speech.ready()
        XCTAssertEqual(stage.draft.state["listening"] as? Bool, false, "a stopped session is not listening")
        stage.speech.alive()
        stage.speech.fail()
        XCTAssertEqual(stage.draft.state["retrying"] as? Bool, retrying)
        stage.clock.advance(by: DraftController.retrySeconds[0])
        XCTAssertEqual(stage.speech.listens, 2, "the rest's retry came at its wait")
        XCTAssertEqual(stage.speech.stops, 1, "straight to the next session: the stopped one is not stopped again")
        stage.clock.advance(by: DraftController.retrySeconds[1])
        XCTAssertEqual(stage.speech.listens, 2, "and only it")
    }

    func testAFailureDuringTheDrainKeepsTheLandingFoot() {
        let stage = Stage()
        stage.speech.slowToStop = true
        stage.lode(".")
        stage.speech.settle("first part")
        stage.speech.finalsOnStop = [Heard("and the rest")]
        stage.press("return")
        stage.speech.fail("the microphone stopped")
        XCTAssertEqual(stage.draft.state["retrying"] as? Bool, false)
        XCTAssertEqual(stage.draft.state["listening"] as? Bool, true, "as it stood at ⏎")
        stage.clock.advance(by: DraftController.retrySeconds[0])
        XCTAssertEqual(stage.speech.listens, 1)
        stage.speech.finish()
        XCTAssertFalse(stage.draft.isOpen)
        XCTAssertTrue((stage.pasteboard.last ?? "").contains("and the rest"), "\(stage.pasteboard)")
        stage.clock.advance(by: 30)
        XCTAssertEqual(stage.speech.listens, 1)
    }

    func testTheDoorLeavesARetryThatIsStillStarting() {
        let stage = Stage()
        stage.lode(".")
        stage.speech.slowToListen = true
        stage.speech.fail()
        stage.clock.advance(by: DraftController.retrySeconds[0])
        XCTAssertEqual(stage.speech.listens, 2)
        stage.lode(".")
        XCTAssertEqual(stage.speech.listens, 2, "a slow radio must be allowed to finish")
        stage.speech.ready()
        XCTAssertEqual(stage.draft.state["listening"] as? Bool, true)
    }

    func testListeningCancelsTheRetry() {
        let stage = Stage()
        stage.speech.slowToListen = true
        stage.lode(".")
        stage.speech.fail("the microphone stopped")
        stage.speech.ready()
        stage.clock.advance(by: 30)
        XCTAssertEqual(stage.speech.listens, 1, "the working session was not torn down")
        XCTAssertEqual(stage.speech.openSessions, 1)
    }

    func testMutedDuringTheStopOpensNothing() {
        let stage = Stage()
        stage.lode(".")
        stage.speech.fail()
        stage.speech.slowToStop = true
        stage.clock.advance(by: DraftController.retrySeconds[0])
        stage.lode(".", shift: true)
        stage.speech.finish()
        XCTAssertEqual(stage.speech.listens, 1)
        stage.lode(".")
        XCTAssertEqual(stage.speech.listens, 2, "the door asks")
    }

    func testAWedgeIsNotAskedForAgainOnATimer() throws {
        let stage = Stage()
        stage.lode(".")
        stage.speech.wedge()
        XCTAssertEqual(note(stage), "the audio system is not answering, star and period asks again")
        XCTAssertEqual(stage.draft.state["retrying"] as? Bool, false, "nothing is being asked for")
        for wait in try DraftController.retrySeconds + Array(repeating: XCTUnwrap(DraftController.retrySeconds.last), count: 6) {
            stage.clock.advance(by: wait)
            XCTAssertEqual(stage.speech.listens, 1, "not after \(wait) s: the timer does not rebuild against a wedge")
        }
        stage.clock.advance(by: 120)
        XCTAssertEqual(stage.speech.listens, 1)
    }

    func testAWedgeCancelsTheRetryAlreadyWaiting() {
        let stage = Stage()
        stage.lode(".")
        stage.speech.fail()
        stage.speech.wedge()
        stage.clock.advance(by: 60)
        XCTAssertEqual(stage.speech.listens, 1)
    }

    func testThePressAsksAgainWhileWedged() {
        let stage = Stage()
        stage.lode(".")
        stage.speech.wedge()
        stage.clock.advance(by: 30)
        stage.speech.slowToListen = true
        stage.lode(".")
        XCTAssertEqual(stage.speech.listens, 2, "the door asks")
        XCTAssertEqual(stage.speech.openSessions, 1, "the wedged session was stopped before the next began")
    }

    func testWhenTheWedgeClearsTheNextAskProceedsAndRetriesAreBack() {
        let stage = Stage()
        stage.lode(".")
        stage.speech.wedge()
        stage.speech.slowToListen = true
        stage.lode(".")
        stage.speech.ready()
        XCTAssertEqual(stage.draft.state["listening"] as? Bool, true)
        XCTAssertEqual(note(stage), "")
        stage.speech.fail()
        XCTAssertEqual(note(stage), "the microphone could not start, trying again")
        stage.clock.advance(by: DraftController.retrySeconds[0])
        XCTAssertEqual(stage.speech.listens, 3, "an ordinary failure is asked for again on the timer")
    }

    func testAStillWedgedAskIsStillWedged() {
        let stage = Stage()
        stage.lode(".")
        stage.speech.wedge()
        stage.speech.slowToListen = true
        stage.lode(".")
        stage.speech.wedge()
        XCTAssertEqual(stage.draft.speechState, .wedged)
        stage.clock.advance(by: 60)
        XCTAssertEqual(stage.speech.listens, 2)
    }

    func testAWedgeIsNotAFailureTheTimerRetriesAndAPressStillAsks() {
        XCTAssertFalse(SpeechState.wedged.retries)
        XCTAssertTrue(SpeechState.wedged.asksAgain)
        XCTAssertTrue(SpeechState.failed("the microphone could not start").asksAgain)
        for state in [SpeechState.denied, .unavailable, .failed(SpeechState.modelNotInstalled)] {
            XCTAssertFalse(state.asksAgain, "\(state)")
        }
    }

    func testASessionWithNoStartSaysWedgedOnlyForAWedge() {
        XCTAssertEqual(SpeechStart.unstarted(wedged: true), .wedged)
        XCTAssertEqual(SpeechStart.unstarted(wedged: false), .failed("the microphone could not start"))
    }
}
