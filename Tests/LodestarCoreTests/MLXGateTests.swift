@testable import LodestarLanguage
import Stoic
import StoicTesting
import XCTest

final class MLXGateTests: XCTestCase {
    private final class Log: @unchecked Sendable {
        private let lock = NSLock()
        private var lines: [String] = []
        private var inside = 0
        private(set) var mostInside = 0
        func enter(_ name: String) {
            lock.withLock {
                lines.append("in \(name)")
                inside += 1
                mostInside = max(mostInside, inside)
            }
        }

        func leave(_ name: String) {
            lock.withLock {
                lines.append("out \(name)")
                inside -= 1
            }
        }

        var all: [String] {
            lock.withLock { lines }
        }
    }

    func testOneHolderAtATimeAndFirstComeFirstServed() async throws {
        let gate = MLXGate()
        let log = Log()
        let first = await gate.acquire()
        XCTAssertNotNil(first)
        var runs: [Task<Void, Never>] = []
        for name in ["a", "b", "c"] {
            runs.append(Task {
                _ = await gate.run {
                    log.enter(name)
                    await Task.yield()
                    log.leave(name)
                }
            })
            while gate.waiting < runs.count {
                await Task.yield()
            }
        }
        XCTAssertTrue(log.all.isEmpty, "nobody runs while the first holds it")
        try gate.release(XCTUnwrap(first))
        for run in runs {
            await run.value
        }
        XCTAssertEqual(log.all, ["in a", "out a", "in b", "out b", "in c", "out c"])
        XCTAssertEqual(log.mostInside, 1)
        XCTAssertFalse(gate.isHeld)
    }

    func testAWaiterWhoseTaskIsCancelledLeavesWithoutRunning() async throws {
        let gate = MLXGate()
        let awaitedHeld = await gate.acquire()
        let held = try XCTUnwrap(awaitedHeld)
        let ran = Log()
        let gone = Task { () -> Bool in
            await gate.run { ran.enter("gone") } != nil
        }
        let after = Task { () -> Bool in
            await gate.run { ran.enter("after") } != nil
        }
        while gate.waiting < 2 {
            await Task.yield()
        }
        gone.cancel()
        let ranGone = await gone.value
        XCTAssertFalse(ranGone, "a cancelled waiter is turned away")
        XCTAssertEqual(gate.waiting, 1, "it left the queue")
        gate.release(held)
        let ranAfter = await after.value
        XCTAssertTrue(ranAfter, "the one behind it still gets the lane")
        XCTAssertEqual(ran.all, ["in after"])
        XCTAssertFalse(gate.isHeld)
    }

    func testATaskCancelledBeforeItAsksNeverTakesTheLane() async {
        let gate = MLXGate()
        let task = Task { () -> MLXGate.Permit? in
            while !Task.isCancelled {
                await Task.yield()
            }
            return await gate.acquire()
        }
        task.cancel()
        let permit = await task.value
        XCTAssertNil(permit, "cancelled already: turned away even with the lane free")
        XCTAssertFalse(gate.isHeld)
    }

    func testAWaitThatRunsOutReturnsNilAndTheNextWaiterIsUnharmed() async {
        let clock = TestClock()
        await withTestAmbient(clock: clock) {
            let gate = MLXGate()
            let held = await gate.acquire()!
            let impatient = Task { await gate.acquire(within: .seconds(3)) }
            let patient = Task { await gate.acquire() }
            while gate.waiting < 2 {
                await Task.yield()
            }
            await clock.waitForSleepers()
            await clock.advance(by: .seconds(4))
            let early = await impatient.value
            XCTAssertNil(early, "three seconds in the queue, then nil")
            XCTAssertEqual(gate.waiting, 1)
            gate.release(held)
            let later = await patient.value
            XCTAssertNotNil(later)
            if let later {
                gate.release(later)
            }
            XCTAssertFalse(gate.isHeld)
            XCTAssertEqual(clock.sleeperCount, 0, "a wait that was answered leaves no timer")
        }
    }

    func testAnAnsweredWaitCancelsItsTimer() async {
        let clock = TestClock()
        await withTestAmbient(clock: clock) {
            let gate = MLXGate()
            let permit = await gate.acquire(within: .seconds(3))
            XCTAssertNotNil(permit)
            for _ in 0 ..< 50 {
                await Task.yield()
            }
            XCTAssertEqual(clock.sleeperCount, 0)
            gate.release(permit!)
        }
    }

    func testAHolderTakenBackFromCannotFreeTheLaneFromItsSuccessor() async throws {
        let gate = MLXGate()
        let awaitedStuck = await gate.acquire()
        let stuck = try XCTUnwrap(awaitedStuck)
        let next = Task { await gate.acquire() }
        while gate.waiting < 1 {
            await Task.yield()
        }
        gate.release(stuck)
        let awaitedSuccessor = await next.value
        let successor = try XCTUnwrap(awaitedSuccessor)
        gate.release(stuck)
        XCTAssertTrue(gate.isHeld, "the late release did nothing")
        gate.release(successor)
        XCTAssertFalse(gate.isHeld)
    }

    func testABlockingThreadWaitsItsTurnBehindAnAsyncHolder() async throws {
        let gate = MLXGate()
        let awaitedHeld = await gate.acquire()
        let held = try XCTUnwrap(awaitedHeld)
        let log = Log()
        let thread = Task.detached {
            try gate.runBlocking {
                log.enter("thread")
                log.leave("thread")
            }
        }
        while gate.waiting < 1 {
            await Task.yield()
        }
        XCTAssertTrue(log.all.isEmpty)
        gate.release(held)
        try await thread.value
        XCTAssertEqual(log.all, ["in thread", "out thread"])
        XCTAssertFalse(gate.isHeld)
    }

    func testABlockingThreadGivesUpAtItsLimitAndTheHolderKeepsTheLane() async throws {
        let gate = MLXGate()
        let awaitedHeld = await gate.acquire()
        let held = try XCTUnwrap(awaitedHeld)
        let log = Log()
        let answered = expectation(description: "the thread gave up")
        DispatchQueue.global().async {
            do {
                try gate.runBlocking(within: .milliseconds(20)) { log.enter("thread") }
            } catch {
                log.enter("gave up")
            }
            answered.fulfill()
        }
        await fulfillment(of: [answered], timeout: 10)
        XCTAssertEqual(log.all, ["in gave up"], "a lane that never comes free is an error, not a thread parked for ever")
        XCTAssertEqual(gate.waiting, 0)
        XCTAssertTrue(gate.isHeld)
        gate.release(held)
        XCTAssertFalse(gate.isHeld)
    }

    func testWorkLeftForLaterOutlivesTheDeadlineOfTheCallThatLeftIt() async throws {
        let clock = TestClock()
        try await withTestAmbient(clock: clock) {
            let gate = MLXGate()
            let awaitedHeld = await gate.acquire()
            let held = try XCTUnwrap(awaitedHeld)
            let cleared = expectation(description: "the work ran")
            try await withTimeout(.seconds(5)) { gate.runLater { cleared.fulfill() } }
            while gate.waiting < 1 {
                await Task.yield()
            }
            await clock.advance(by: .seconds(60))
            XCTAssertEqual(gate.waiting, 1, "the call's five seconds did not end the wait")
            gate.release(held)
            await fulfillment(of: [cleared], timeout: 10)
        }
    }

    func testALaneTakenBackGoesToTheNextWaiterAndTheLateReleaseDoesNothing() async throws {
        let gate = MLXGate()
        let awaitedLost = await gate.acquire()
        let lost = try XCTUnwrap(awaitedLost)
        let next = Task { await gate.acquire() }
        while gate.waiting < 1 {
            await Task.yield()
        }
        gate.takeBack(lost, because: "it stopped answering")
        let awaitedSuccessor = await next.value
        let successor = try XCTUnwrap(awaitedSuccessor)
        gate.release(lost)
        XCTAssertTrue(gate.isHeld, "the late release did nothing")
        gate.release(successor)
        XCTAssertFalse(gate.isHeld)
    }
}
