@testable import LodestarShell
import Stoic
import StoicTesting
import XCTest

private final class WatchdogRig {
    let wall = TestClock()
    let counted = TestClock()
    let target = DispatchQueue(label: "watchdog-test.main")
    private(set) var held = false

    private let lock = NSLock()
    private var stalled: [TimeInterval] = []
    private var late: [(seconds: TimeInterval, launch: Bool)] = []
    private var sampled: [[MainThreadWatchdog.Sample]] = []
    private var looksWhileHeld: [Bool] = []
    private var logged = 0
    var stalls: [TimeInterval] {
        lock.withLock { stalled }
    }

    var lates: [(seconds: TimeInterval, launch: Bool)] {
        lock.withLock { late }
    }

    var samples: [[MainThreadWatchdog.Sample]] {
        lock.withLock { sampled }
    }

    var looks: [Bool] {
        lock.withLock { looksWhileHeld }
    }

    var logs: Int {
        lock.withLock { logged }
    }

    private var watchdog: MainThreadWatchdog?

    private func pause(_ seconds: TimeInterval) {
        let woke = DispatchSemaphore(value: 0)
        let wall = wall
        Task.detached {
            try? await wall.sleep(for: .milliseconds(Int((seconds * 1000).rounded())))
            woke.signal()
        }
        woke.wait()
    }

    @discardableResult
    func start(interval: TimeInterval = 0.1, ceiling: TimeInterval, launchCeiling: TimeInterval? = nil,
               lateThreshold: TimeInterval = 1, response: MainThreadWatchdog.Response? = nil) async -> MainThreadWatchdog
    {
        let watchdog = MainThreadWatchdog(interval: interval, ceiling: ceiling, launchCeiling: launchCeiling ?? ceiling,
                                          lateThreshold: lateThreshold, clock: counted.erased,
                                          pause: { [unowned self] in pause($0) }, target: target)
        if let response {
            watchdog.response = response
            watchdog.onLogged = { [unowned self] in lock.withLock { logged += 1 } }
        } else {
            watchdog.onStall = { [unowned self] seconds in lock.withLock { stalled.append(seconds) } }
        }
        watchdog.onLate = { [unowned self] seconds, launch, samples in
            lock.withLock { late.append((seconds, launch)); sampled.append(samples) }
        }
        watchdog.sampler = { [unowned self] in
            let held = held
            lock.withLock { looksWhileHeld.append(held) }
            return [0xA11CE]
        }
        self.watchdog = watchdog
        watchdog.start()
        await wall.waitForSleepers(timeout: .seconds(60))
        return watchdog
    }

    func hold() {
        precondition(!held)
        target.suspend()
        held = true
    }

    func release() {
        precondition(held)
        target.resume()
        held = false
        target.sync {}
    }

    func tick(counting: Bool = true) async {
        if !held {
            target.sync {}
        }
        let mark = wall.totalSleeps
        let next = wall.pendingDeadlines[0]
        if counting {
            await counted.advance(by: wall.now.duration(to: next))
        }
        await wall.advanceToNextDeadline()
        await wall.waitForSleepers(newerThan: mark, timeout: .seconds(60))
    }

    func tick(_ count: Int, counting: Bool = true) async {
        for _ in 0 ..< count {
            await tick(counting: counting)
        }
    }

    func finish() async {
        watchdog?.stop()
        if held {
            release()
        }
        await wall.advance(by: .seconds(60))
    }
}

final class MainThreadWatchdogTests: XCTestCase {
    func testAStalledMainThreadIsReportedAtTheCeilingAndNotBefore() async {
        let rig = WatchdogRig()
        rig.hold()
        await rig.start(ceiling: 0.3)
        await rig.tick(5)
        XCTAssertEqual(rig.stalls, [], "0.25 s of silence is inside the ceiling")
        await rig.tick()
        XCTAssertEqual(rig.stalls, [0.3], "0.3 s of it is the ceiling")
        await rig.finish()
    }

    func testAResponsiveMainThreadIsLeftAlone() async {
        let rig = WatchdogRig()
        await rig.start(interval: 0.05, ceiling: 0.3)
        await rig.tick(120)
        XCTAssertEqual(rig.stalls, [])
        XCTAssertEqual(rig.lates.count, 0)
        await rig.finish()
    }

    func testASlowLaunchIsNotAStallButALaterStallIs() async {
        let rig = WatchdogRig()
        rig.hold()
        await rig.start(interval: 0.05, ceiling: 0.3, launchCeiling: 3)
        await rig.tick(20)
        XCTAssertEqual(rig.stalls, [], "a slow launch is left alone")
        rig.release()
        await rig.tick()
        rig.hold()
        await rig.tick()
        await rig.tick(5)
        XCTAssertEqual(rig.stalls, [], "0.25 s into it")
        await rig.tick()
        XCTAssertEqual(rig.stalls, [0.3], "the ordinary ceiling is back")
        await rig.finish()
    }

    func testALateAnswerIsReportedWithItsLength() async {
        let rig = WatchdogRig()
        rig.hold()
        await rig.start(interval: 0.05, ceiling: 10, lateThreshold: 0.2)
        await rig.tick(12)
        rig.release()
        await rig.tick()
        XCTAssertEqual(rig.lates.map(\.seconds), [0.6])
        XCTAssertEqual(rig.lates.map(\.launch), [true], "the launch's own")
        rig.hold()
        await rig.tick()
        await rig.tick(16)
        rig.release()
        await rig.tick()
        XCTAssertEqual(rig.lates.map(\.seconds), [0.6, 0.8], "then one while running, with how long it held")
        XCTAssertEqual(rig.lates.map(\.launch), [true, false], "and only the launch's is the launch's")
        XCTAssertEqual(rig.stalls, [], "late is not frozen")
        await rig.finish()
    }

    func testALateAnswerCarriesWhatMainWasDoing() async {
        let rig = WatchdogRig()
        await rig.start(interval: 0.05, ceiling: 10, lateThreshold: 0.2)
        rig.hold()
        await rig.tick()
        await rig.tick(100)
        rig.release()
        await rig.tick()
        XCTAssertEqual(rig.lates.count, 1)
        let afters = rig.samples.first?.map { ($0.after * 100).rounded() / 100 }
        XCTAssertEqual(afters, [0.2, 1.2, 2.2, 3.2], "late first, then each second, four at most")
        XCTAssertEqual(rig.samples.first?.first?.addresses, [0xA11CE])
        XCTAssertEqual(rig.looks, [true, true, true, true], "every look while main was held")
        await rig.finish()
    }

    func testAnAnswerOnTimeTakesNoSample() async {
        let rig = WatchdogRig()
        await rig.start(interval: 0.05, ceiling: 10, lateThreshold: 0.5)
        rig.hold()
        await rig.tick()
        await rig.tick(8)
        rig.release()
        await rig.tick()
        await rig.tick(20)
        XCTAssertEqual(rig.lates.count, 0)
        XCTAssertEqual(rig.looks, [], "nothing read for an answer that came in time")
        await rig.finish()
    }

    func testAnAnswerUnderTheThresholdSaysNothing() async {
        let rig = WatchdogRig()
        rig.hold()
        await rig.start(interval: 0.05, ceiling: 2, lateThreshold: 0.5)
        await rig.tick(9)
        rig.release()
        await rig.tick()
        XCTAssertEqual(rig.lates.count, 0, "0.45 s is on time")
        rig.hold()
        await rig.tick()
        await rig.tick(10)
        rig.release()
        await rig.tick()
        XCTAssertEqual(rig.lates.map(\.seconds), [0.5], "0.5 s is the threshold")
        await rig.finish()
    }

    private typealias Instant = AnyClock.Instant
    private func at(_ seconds: Double) -> Instant {
        Instant(offset: .seconds(seconds))
    }

    func testTheVerdictFollowsTheClockReadings() {
        let ceiling = Duration.seconds(8), late = Duration.seconds(1)
        func judge(now: Double, answered: Double?) -> MainThreadWatchdog.Verdict {
            MainThreadWatchdog.judge(asked: at(10), now: at(now), answered: answered.map(at),
                                     limit: ceiling, lateThreshold: late)
        }
        XCTAssertEqual(judge(now: 10.05, answered: nil), .waiting)
        XCTAssertEqual(judge(now: 17.9, answered: nil), .waiting)
        XCTAssertEqual(judge(now: 18, answered: nil), .stalled)
        XCTAssertEqual(judge(now: 10.1, answered: 10.02), .answered(late: nil))
        XCTAssertEqual(judge(now: 12, answered: 11.5), .answered(late: .seconds(1.5)))
        XCTAssertEqual(judge(now: 30, answered: 10.2), .answered(late: nil))
    }

    func testWallTimeThatTheClockDidNotCountIsNotAStall() async {
        let rig = WatchdogRig()
        rig.hold()
        await rig.start(interval: 0.02, ceiling: 0.03, lateThreshold: 0.02)
        await rig.tick(5, counting: false)
        rig.release()
        await rig.tick(counting: false)
        XCTAssertEqual(rig.stalls, [])
        XCTAssertEqual(rig.lates.count, 0)
        await rig.finish()
    }

    func testTimeTheClockCountedIsAStall() async {
        let rig = WatchdogRig()
        rig.hold()
        await rig.start(interval: 0.02, ceiling: 8)
        await rig.counted.advance(by: .seconds(9))
        await rig.tick(counting: false)
        XCTAssertEqual(rig.stalls, [8], "a clock that moved past the ceiling is a stall")
        await rig.finish()
    }

    func testSafeModeLogsAStallInsteadOfAborting() async {
        let rig = WatchdogRig()
        XCTAssertEqual(MainThreadWatchdog().response, .abort, "the default is still a crash")
        rig.hold()
        await rig.start(interval: 0.02, ceiling: 8, response: .logOnly)
        await rig.counted.advance(by: .seconds(9))
        await rig.tick(counting: false)
        XCTAssertEqual(rig.logs, 1)
        await rig.finish()
    }

    func testARealStalledMainThreadIsSeenOnTheWatchdogsOwnThread() throws {
        try TimingLane.require()
        let watchdog = MainThreadWatchdog(interval: 0.1, ceiling: 0.3, launchCeiling: 0.3)
        let stalled = expectation(description: "stall reported")
        stalled.assertForOverFulfill = false
        watchdog.onStall = { _ in stalled.fulfill() }
        watchdog.start()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
        // Sleep well past the ceiling: the watchdog's utility-QoS thread is scheduled late when every shard is running.
        Thread.sleep(forTimeInterval: 1.5)
        wait(for: [stalled], timeout: 3)
        watchdog.stop()
    }
}
