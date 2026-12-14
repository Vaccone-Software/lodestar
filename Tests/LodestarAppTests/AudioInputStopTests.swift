import AVFoundation
@testable import lodestar
@testable import LodestarDraft
import XCTest

final class AudioInputStopTests: XCTestCase {
    private final class Engine: @unchecked Sendable {
        private let lock = NSLock()
        private var _events: [String] = []
        private var _running = false
        private var starts = 0
        private var _stopsRun = 0
        let slowStart = DispatchSemaphore(value: 0)
        var events: [String] {
            lock.withLock { _events }
        }

        var running: Bool {
            lock.withLock { _running }
        }

        var stopsRun: Int {
            lock.withLock { _stopsRun }
        }

        func start() -> (format: AVAudioFormat, name: String?) {
            let number = lock.withLock { () -> Int in starts += 1; return starts }
            if number == 1 {
                slowStart.wait()
            }
            lock.withLock {
                _running = true
                _events.append("start \(number)")
            }
            return (AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!, "script")
        }

        func stopped() {
            lock.withLock {
                _stopsRun += 1
                guard _running else { return }
                _running = false
                _events.append("stop")
            }
        }
    }

    private func input(_ engine: Engine) -> AudioInput {
        let input = AudioInput()
        input.stand = AudioInput.Stand(start: { _ in engine.start() }, stopped: { engine.stopped() })
        return input
    }

    private func start(_ input: AudioInput, ticket: Int,
                       completion: @escaping (Result<(format: AVAudioFormat, name: String?), Error>) -> Void = { _ in })
    {
        input.start(device: nil, ticket: ticket, sink: { _ in }, completion: completion)
    }

    func testAStopFromADraftThatWasReplacedDoesNotStopTheNextDraftsEngine() {
        let engine = Engine()
        let input = input(engine)
        let a = input.reserveTicket()
        let aReturned = DispatchSemaphore(value: 0)
        start(input, ticket: a) { _ in aReturned.signal() }
        input.stop()
        input.stop()
        let b = input.reserveTicket()
        let bStarted = DispatchSemaphore(value: 0)
        start(input, ticket: b) { _ in bStarted.signal() }
        engine.slowStart.signal()
        XCTAssertEqual(aReturned.wait(timeout: .now() + 5), .success)
        input.stop(ticket: a)
        XCTAssertEqual(bStarted.wait(timeout: .now() + 5), .success)
        input.drain()
        XCTAssertTrue(engine.running,
                      "draft B's engine runs: \(engine.events), and a stop that was A's cannot touch it")
    }

    func testAnIgnoredStopLeavesTheCurrentSessionInFlightAndChargesNothing() {
        let engine = Engine()
        let input = input(engine)
        let a = input.reserveTicket()
        start(input, ticket: a)
        input.stop()
        input.stop()
        let b = input.reserveTicket()
        let bStarted = DispatchSemaphore(value: 0)
        start(input, ticket: b) { _ in bStarted.signal() }
        engine.slowStart.signal()
        XCTAssertEqual(bStarted.wait(timeout: .now() + 5), .success)
        input.drain()
        XCTAssertTrue(input.sessionInFlight, "B is in flight")
        let stops = engine.stopsRun
        input.stop(ticket: a)
        input.drain()
        XCTAssertEqual(engine.stopsRun, stops, "an ignored stop never reaches stopNow, where the keeper is charged")
        XCTAssertTrue(input.sessionInFlight, "and B stays in flight, which is what its silence watch looks for")
        XCTAssertTrue(engine.running)
    }

    func testAnOlderSessionsSecondStartAfterANewerOneTouchesNothing() {
        let engine = Engine()
        let input = input(engine)
        let a = input.reserveTicket()
        start(input, ticket: a)
        input.stop()
        input.stop()
        let b = input.reserveTicket()
        let bStarted = DispatchSemaphore(value: 0)
        start(input, ticket: b) { _ in bStarted.signal() }
        let retry = DispatchSemaphore(value: 0)
        var refused: Error?
        start(input, ticket: a) { result in
            if case let .failure(error) = result {
                refused = error
            }
            retry.signal()
        }
        engine.slowStart.signal()
        XCTAssertEqual(bStarted.wait(timeout: .now() + 5), .success)
        XCTAssertEqual(retry.wait(timeout: .now() + 5), .success)
        input.drain()
        XCTAssertTrue(refused is AudioInput.Superseded, "refused: \(String(describing: refused))")
        XCTAssertTrue(engine.running, "B's engine runs: \(engine.events)")
        XCTAssertEqual(engine.events.filter { $0.hasPrefix("start") }, ["start 1", "start 2"], "no third start")
        XCTAssertTrue(input.sessionInFlight)
    }

    func testASessionsOwnSecondStartRuns() {
        let engine = Engine()
        let input = input(engine)
        let a = input.reserveTicket()
        let first = DispatchSemaphore(value: 0)
        start(input, ticket: a) { _ in first.signal() }
        engine.slowStart.signal()
        XCTAssertEqual(first.wait(timeout: .now() + 5), .success)
        let second = DispatchSemaphore(value: 0)
        var result: Result<(format: AVAudioFormat, name: String?), Error>?
        start(input, ticket: a) { result = $0; second.signal() }
        XCTAssertEqual(second.wait(timeout: .now() + 5), .success)
        guard case .success? = result else { return XCTFail("the retry ran: \(String(describing: result))") }
        XCTAssertTrue(engine.running)
    }

    func testAStopFromTheCurrentDraftStopsItsEngine() {
        let engine = Engine()
        let input = input(engine)
        let a = input.reserveTicket()
        let started = DispatchSemaphore(value: 0)
        start(input, ticket: a) { _ in started.signal() }
        engine.slowStart.signal()
        XCTAssertEqual(started.wait(timeout: .now() + 5), .success)
        input.stop(ticket: a)
        input.drain()
        XCTAssertFalse(engine.running)
        XCTAssertEqual(engine.events, ["start 1", "stop"])
    }

    func testTheSessionsUnscopedStopStopsWhateverRuns() {
        let engine = Engine()
        let input = input(engine)
        let started = DispatchSemaphore(value: 0)
        start(input, ticket: input.reserveTicket()) { _ in started.signal() }
        engine.slowStart.signal()
        XCTAssertEqual(started.wait(timeout: .now() + 5), .success)
        input.stop()
        input.drain()
        XCTAssertFalse(engine.running)
    }

    func testAPauseIsToldToTheKeeperAndAResumeLiftsIt() {
        let engine = Engine()
        let input = input(engine)
        let started = DispatchSemaphore(value: 0)
        start(input, ticket: input.reserveTicket()) { _ in started.signal() }
        engine.slowStart.signal()
        XCTAssertEqual(started.wait(timeout: .now() + 5), .success)
        input.pause()
        input.drain()
        XCTAssertTrue(input.keeperForTests.isPaused, "a paused input is not charged for its silence")
        input.resume()
        input.drain()
        XCTAssertFalse(input.keeperForTests.isPaused)
    }

    func testAStaleStopDoesNotSupersedeTheCurrentSessionsWaits() {
        let engine = Engine()
        let input = input(engine)
        let a = input.reserveTicket()
        let b = input.reserveTicket()
        start(input, ticket: b)
        engine.slowStart.signal()
        input.drain()
        let before = input.tickForTests
        input.stop(ticket: a)
        XCTAssertEqual(input.tickForTests, before)
        input.stop(ticket: b)
        XCTAssertNotEqual(input.tickForTests, before)
    }
}
