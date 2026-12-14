import AVFoundation
@testable import lodestar
@testable import LodestarCore
@testable import LodestarDraft
import Stoic
import StoicTesting
import Testing
import XCTest

final class SpeechStartLoopTests: XCTestCase {
    private struct Glitch: LocalizedError {
        var errorDescription: String? {
            "engine glitch"
        }
    }

    private final class Run: @unchecked Sendable {
        private let lock = NSLock()
        private var _steps: [String] = []
        private var _within: [TimeInterval] = []
        private var _said: [SpeechState] = []
        var stopped = false
        var script: [Error?] = []
        var steps: [String] {
            lock.withLock { _steps }
        }

        var within: [TimeInterval] {
            lock.withLock { _within }
        }

        var said: [SpeechState] {
            lock.withLock { _said }
        }

        func note(_ step: String) {
            lock.withLock { _steps.append(step) }
        }

        func count(_ step: String) -> Int {
            steps.filter { $0 == step }.count
        }

        static let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!

        func start(_ seconds: TimeInterval) throws -> SpeechStart.Started {
            lock.withLock { _steps.append("start"); _within.append(seconds) }
            let next = lock.withLock { script.isEmpty ? nil : script.removeFirst() }
            if let error = next ?? nil {
                throw error
            }
            return (Self.format, "Stage Headset")
        }

        func say(_ state: SpeechState) {
            lock.withLock { _said.append(state) }
        }
    }

    private final class Lines: @unchecked Sendable {
        private let lock = NSLock()
        private var _all: [String] = []
        var all: [String] {
            lock.withLock { _all }
        }

        func add(_ line: String) {
            lock.withLock { _all.append(line) }
        }
    }

    private let lines = Lines()

    override func setUp() {
        super.setUp()
        Log.listener = { [lines] in lines.add($0) }
    }

    override func tearDown() {
        Log.listener = nil
        super.tearDown()
    }

    private func speech(_ lines: [String]) -> [String] {
        lines.filter { $0.contains(" draft speech=") }
    }

    private func loop(_ run: Run, began: ContinuousClock.Instant = .now) async -> SpeechStart.Outcome {
        await SpeechStart.startLoop(
            began: began,
            start: { try run.start($0) },
            bridgeAgain: { run.note("bridgeAgain") },
            stopped: { run.stopped },
            stopOwnBridge: { run.note("stopOwnBridge") },
            say: { run.say($0) },
        )
    }

    private func loopThroughTheSettle(_ run: Run, began: ContinuousClock.Instant = .now) async -> SpeechStart.Outcome {
        let clock = TestClock()
        return await withTestAmbient(clock: clock) {
            let waiting = Task { await self.loop(run, began: began) }
            await clock.waitForSleepers()
            await clock.advance(by: .seconds(SpeechStart.settleSeconds))
            return await waiting.value
        }
    }

    private func assertStarted(_ outcome: SpeechStart.Outcome, file: StaticString = #filePath, line: UInt = #line) {
        guard case let .started(started) = outcome else { return XCTFail("\(outcome)", file: file, line: line) }
        XCTAssertEqual(started.name, "Stage Headset", file: file, line: line)
    }

    private func assertUnstarted(_ outcome: SpeechStart.Outcome, wedged: Bool,
                                 file: StaticString = #filePath, line: UInt = #line)
    {
        guard case let .unstarted(refused) = outcome else { return XCTFail("\(outcome)", file: file, line: line) }
        XCTAssertEqual(refused, wedged, file: file, line: line)
    }

    private func assertEnded(_ outcome: SpeechStart.Outcome, file: StaticString = #filePath, line: UInt = #line) {
        guard case .ended = outcome else { return XCTFail("\(outcome)", file: file, line: line) }
    }

    func testAStartThatLandsIsOneAttemptWithTheWholeBudget() async {
        let run = Run()
        await assertStarted(loop(run))
        XCTAssertEqual(run.steps, ["start"], "no re-arm, no pause, no bridge stopped")
        XCTAssertEqual(run.within.count, 1)
        XCTAssertEqual(run.within[0], SpeechStart.startBudget, accuracy: 0.5)
        XCTAssertEqual(run.said, [], "listening is said by the caller, not the loop")
        XCTAssertEqual(speech(lines.all), [], "a start that lands logs nothing here")
    }

    func testACancelledStartEndsTheSessionSilently() async {
        let run = Run()
        run.script = [CancellationError()]
        await assertEnded(loop(run))
        XCTAssertEqual(run.steps, ["start", "stopOwnBridge"])
        XCTAssertEqual(run.said, [])
        XCTAssertEqual(speech(lines.all), [])
    }

    func testASupersededStartEndsTheSessionSilently() async {
        let run = Run()
        run.script = [AudioInput.Superseded()]
        await assertEnded(loop(run))
        XCTAssertEqual(run.steps, ["start", "stopOwnBridge"])
        XCTAssertEqual(run.said, [])
        XCTAssertEqual(speech(lines.all), [])
    }

    func testAnInputThatIsOffSaysWhyAndIsNotTriedAgain() async {
        let run = Run()
        run.script = [AudioInput.InputOff(why: "no microphone is connected")]
        await assertEnded(loop(run))
        XCTAssertEqual(run.steps, ["start", "stopOwnBridge"])
        XCTAssertEqual(run.said, [.failed("no microphone is connected")])
        XCTAssertEqual(speech(lines.all), [], "the caller's say() logs the state, not the loop")
    }

    func testAWedgeEndsTheLoopAndIsReported() async {
        let run = Run()
        run.script = [SpeechStart.Wedged(label: "speech.start")]
        await assertUnstarted(loop(run), wedged: true)
        XCTAssertEqual(run.steps, ["start"], "no second attempt, no re-arm, the bridge is left as it stands")
        XCTAssertEqual(run.said, [])
        let said = speech(lines.all)
        XCTAssertEqual(said.count, 1, "\(said)")
        XCTAssertTrue(said[0].contains("ERR  draft speech=\"audio start is wedged\" label=speech.start attempt=1"), "\(said)")
    }

    func testAStartStillOutOnTheQueueEndsTheLoopWithoutAnotherAttempt() async {
        let run = Run()
        run.script = [SpeechStart.TimedOut()]
        await assertUnstarted(loop(run), wedged: false)
        XCTAssertEqual(run.steps, ["start"], "no second attempt, no re-arm, and the start is not stopped here")
        XCTAssertEqual(run.said, [])
        let said = speech(lines.all)
        XCTAssertEqual(said.count, 1, "\(said)")
        XCTAssertTrue(said[0].contains("INFO draft speech=\"audio start timed out\" attempt=1 seconds=0"), "\(said)")
    }

    func testAnyOtherFailureIsTriedAgainAfterTheBridgeIsArmed() async {
        let run = Run()
        run.script = [Glitch()]
        let began = ContinuousClock.now
        await assertStarted(loop(run, began: began))
        XCTAssertEqual(run.steps, ["start", "bridgeAgain", "start"])
        XCTAssertGreaterThanOrEqual(began.secondsElapsed, SpeechStart.settleSeconds - 0.05,
                                    "the settle was waited out between them")
        XCTAssertEqual(run.within.count, 2)
        XCTAssertEqual(run.within[1], SpeechStart.startBudget - SpeechStart.settleSeconds, accuracy: 0.5,
                       "what is left of the budget, not a fresh one")
        XCTAssertLessThan(run.within[1], run.within[0])
        XCTAssertEqual(run.said, [])
        let said = speech(lines.all)
        XCTAssertEqual(said.count, 1, "\(said)")
        XCTAssertTrue(said[0].contains("INFO draft speech=\"audio start failed\" attempt=1 error=Glitch()"), "\(said)")
    }

    func testTheSettleIsWaitedOnStoicsClock() async {
        let clock = TestClock()
        let run = Run()
        run.script = [Glitch()]
        await withTestAmbient(clock: clock) {
            let waiting = Task { await self.loop(run) }
            await clock.waitForSleepers()
            XCTAssertEqual(run.steps, ["start", "bridgeAgain"], "armed, and settling")
            await clock.advance(by: .seconds(SpeechStart.settleSeconds - 0.01))
            XCTAssertEqual(run.count("start"), 1, "the radio has not had its settle yet")
            XCTAssertEqual(clock.sleeperCount, 1)
            await clock.advance(by: .seconds(0.01))
            await self.assertStarted(waiting.value)
            XCTAssertEqual(run.steps, ["start", "bridgeAgain", "start"])
            XCTAssertEqual(clock.sleeperCount, 0, "nothing is left waiting")
        }
    }

    func testTwoFailuresAreTheEndAndAreNotAWedge() async {
        let run = Run()
        run.script = [Glitch(), Glitch()]
        await assertUnstarted(loopThroughTheSettle(run), wedged: false)
        XCTAssertEqual(run.steps, ["start", "bridgeAgain", "start"])
        XCTAssertEqual(run.said, [])
        let said = speech(lines.all)
        XCTAssertEqual(said.count, 2, "\(said)")
        XCTAssertTrue(said[0].contains("attempt=1"), "\(said)")
        XCTAssertTrue(said[1].contains("attempt=2"), "\(said)")
    }

    func testALaterAttemptSaysWhichAttemptItWas() async {
        let run = Run()
        run.script = [Glitch(), SpeechStart.TimedOut()]
        await assertUnstarted(loopThroughTheSettle(run), wedged: false)
        XCTAssertEqual(run.steps, ["start", "bridgeAgain", "start"])
        let said = speech(lines.all)
        XCTAssertEqual(said.count, 2, "\(said)")
        XCTAssertTrue(said[1].contains("audio start timed out") && said[1].contains("attempt=2"), "\(said)")
    }

    func testAWedgeOnTheSecondAttemptIsAWedge() async {
        let run = Run()
        run.script = [Glitch(), SpeechStart.Wedged(label: "speech.start")]
        await assertUnstarted(loopThroughTheSettle(run), wedged: true)
        XCTAssertEqual(run.steps, ["start", "bridgeAgain", "start"])
    }

    func testACancelOnTheSecondAttemptEndsTheSessionSilently() async {
        let run = Run()
        run.script = [Glitch(), CancellationError()]
        await assertEnded(loopThroughTheSettle(run))
        XCTAssertEqual(run.steps, ["start", "bridgeAgain", "start", "stopOwnBridge"])
        XCTAssertEqual(run.said, [])
    }

    func testASessionStoppedDuringTheSettleIsNotStartedAgain() async {
        let run = Run()
        run.script = [Glitch()]
        let clock = TestClock()
        let outcome = await withTestAmbient(clock: clock) {
            let waiting = Task {
                await SpeechStart.startLoop(
                    began: ContinuousClock.now,
                    start: { try run.start($0) },
                    bridgeAgain: { run.note("bridgeAgain"); run.stopped = true },
                    stopped: { run.stopped },
                    stopOwnBridge: { run.note("stopOwnBridge") },
                    say: { run.say($0) },
                )
            }
            await clock.waitForSleepers()
            await clock.advance(by: .seconds(SpeechStart.settleSeconds))
            return await waiting.value
        }
        assertEnded(outcome)
        XCTAssertEqual(run.steps, ["start", "bridgeAgain", "stopOwnBridge"], "no second start")
        XCTAssertEqual(run.said, [])
    }

    func testASecondAttemptTheBudgetCannotPayIsNotBegun() async {
        let run = Run()
        run.script = [Glitch()]
        let began = ContinuousClock.now - .seconds(SpeechStart.startBudget - 0.9)
        await assertUnstarted(loop(run, began: began), wedged: false)
        XCTAssertEqual(run.steps, ["start", "bridgeAgain"], "the second attempt is not begun")
        XCTAssertEqual(run.within.count, 1)
        XCTAssertEqual(run.within[0], 0.9, accuracy: 0.2)
    }

    func testASpentBudgetBeginsNothing() async {
        let run = Run()
        await assertUnstarted(loop(run, began: ContinuousClock.now - .seconds(SpeechStart.startBudget)), wedged: false)
        XCTAssertEqual(run.steps, [])
        XCTAssertEqual(run.said, [])
        XCTAssertEqual(speech(lines.all), [])
    }

    func testTheLeastAStartIsGivenStillBegins() async {
        let run = Run()
        let began = ContinuousClock.now - .seconds(SpeechStart.startBudget - SpeechStart.minimumStart - 0.2)
        await assertStarted(loop(run, began: began))
        XCTAssertEqual(run.steps, ["start"])
        XCTAssertGreaterThan(run.within[0], SpeechStart.minimumStart)
    }
}
