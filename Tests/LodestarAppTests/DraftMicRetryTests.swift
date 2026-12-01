import XCTest
@testable import lodestar
import LodestarCore

/// A microphone that would not start, or stopped mid-take, is asked for
/// again by the draft itself. Closing the draft and opening it again was
/// the only way to ask, and the hand had to know to do it.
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

    /// Soon at first, then every few seconds, for as long as the draft is open.
    func testTheAskingBacksOffAndNeverStops() {
        let stage = Stage()
        stage.speech.slowToListen = true
        stage.lode(".")
        var listens = 1
        for wait in DraftController.retrySeconds + Array(repeating: DraftController.retrySeconds.last!, count: 3) {
            stage.speech.fail()
            stage.clock.advance(by: wait - 0.01)
            XCTAssertEqual(stage.speech.listens, listens, "not before \(wait) s")
            stage.clock.advance(by: 0.01)
            listens += 1
            XCTAssertEqual(stage.speech.listens, listens, "asked again after \(wait) s")
            XCTAssertEqual(stage.speech.openSessions, 1)
        }
    }

    /// A take whose microphone stopped keeps every word it had, and the
    /// words after the retry land behind them.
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

    /// `lode .` asks at once, without waiting out the retry.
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

    /// Muted, the draft does not open a microphone on its own; the door does.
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

    /// The wait running out while muted asks nothing and stops nothing:
    /// the failed session stands, and the door's press is the next ask.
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

    /// What asking cannot fix is not asked again: a refused grant, no
    /// recognizer, a model that would not install (asking would start the
    /// download again).
    func testWhatAskingCannotFixIsNotAsked() {
        for state in [SpeechState.denied, .unavailable, .failed(SpeechState.modelNotInstalled)] {
            XCTAssertFalse(state.retries, "\(state)")
        }
        for why in ["the microphone could not start", "the microphone stopped",
                    "the recognizer could not start", AudioInput.lidClosedWhy] {
            XCTAssertTrue(SpeechState.failed(why).retries, why)
        }
        let stage = Stage()
        stage.lode(".")
        stage.speech.fail(SpeechState.modelNotInstalled)
        XCTAssertEqual(note(stage), SpeechState.modelNotInstalled)
        stage.clock.advance(by: 30)
        XCTAssertEqual(stage.speech.listens, 1)
    }

    /// A retry that is itself silent is watched like the first start was.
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

    /// The watchdog runs from the ask: a microphone that comes alive late
    /// in the wait and still never says it is listening is stopped when
    /// the wait the start began runs out, not a whole wait after the sound.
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

    /// The retry runs from the failure: a failed session's first signal or
    /// word does not put the asking off.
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

    /// A second failure while the retry waits is the same failure: one ask,
    /// at the first wait.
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

    /// What a session being let go says is not the draft's mic any more:
    /// its failure schedules nothing and its listening starts nothing, and
    /// the next session starts when its stop is done.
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

    /// A session the watchdog stopped is not brought back by a late word
    /// of its own: the retry it is resting for still comes.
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

    /// ⏎ freezes the mic as it stood: a failure while the last words
    /// drain does not turn the foot into a retry, and nothing is asked for
    /// after the draft has gone.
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

    /// A retried session still starting is left to land: `lode .` while
    /// the line still shows the old failure does not start it over.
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

    /// A session that recovers on its own before the retry comes is kept.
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

    /// Muted while the failed session stops: nothing opens the microphone.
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

    // MARK: - An audio stack that has stopped answering

    /// A wedge is not a start that failed. The timer asked again every few
    /// seconds for about a minute, each ask rebuilding the whole recognizer
    /// against an audio stack that refused it in the same millisecond, until
    /// the app was relaunched. Now the line says what is wrong and the
    /// draft waits for a hand.
    func testAWedgeIsNotAskedForAgainOnATimer() {
        let stage = Stage()
        stage.lode(".")
        stage.speech.wedge()
        XCTAssertEqual(note(stage), "the audio system is not answering, lode . asks again")
        XCTAssertEqual(stage.draft.state["retrying"] as? Bool, false, "nothing is being asked for")
        for wait in DraftController.retrySeconds + Array(repeating: DraftController.retrySeconds.last!, count: 6) {
            stage.clock.advance(by: wait)
            XCTAssertEqual(stage.speech.listens, 1, "not after \(wait) s: the timer does not rebuild against a wedge")
        }
        stage.clock.advance(by: 120)
        XCTAssertEqual(stage.speech.listens, 1)
    }

    /// A retry already waiting when the wedge is said is let go with it.
    func testAWedgeCancelsTheRetryAlreadyWaiting() {
        let stage = Stage()
        stage.lode(".")
        stage.speech.fail()
        stage.speech.wedge()
        stage.clock.advance(by: 60)
        XCTAssertEqual(stage.speech.listens, 1)
    }

    /// A press still asks, at once, and the failed session is stopped first.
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

    /// The wedge clears when a stuck call returns: the next ask listens,
    /// and the failures after it are retried on the timer as before.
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

    /// A wedge stays said while the draft stays wedged: asking again and
    /// finding it still stuck is not a new entry.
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

    /// The session says it: a start that was refused for a wedge is the
    /// wedge's state, any other that landed nothing the ordinary failure.
    func testASessionWithNoStartSaysWedgedOnlyForAWedge() {
        XCTAssertEqual(SpeechStart.unstarted(wedged: true), .wedged)
        XCTAssertEqual(SpeechStart.unstarted(wedged: false), .failed("the microphone could not start"))
    }
}
