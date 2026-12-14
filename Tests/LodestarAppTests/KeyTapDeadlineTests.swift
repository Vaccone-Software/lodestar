import CoreGraphics
@testable import lodestar
@testable import LodestarEngine
@testable import LodestarNavigator
import XCTest

final class KeyTapDeadlineTests: XCTestCase {
    private final class Rig: @unchecked Sendable {
        let main = DispatchQueue(label: "test.keytap.main")
        let stall = DispatchSemaphore(value: 0)
        let lock = NSLock()
        var heard: [Int64] = []
        var posted: [CGEvent] = []
        var keeps = false
        lazy var listener = KeyTapListener(
            quiet: KeyQuiet(),
            handle: { [unowned self] _, event in
                let keeps = lock.withLock {
                    heard.append(event.getIntegerValueField(.keyboardEventKeycode))
                    return self.keeps
                }
                return keeps ? nil : Unmanaged.passUnretained(event)
            },
            main: main, deadline: .milliseconds(50),
            post: { [unowned self] event in lock.withLock { posted.append(event) } },
        )

        func stallMain() {
            main.async { [stall] in stall.wait() }
        }

        func drain() {
            stall.signal()
            main.sync {}
        }

        private var made: [CGEvent] = []

        func key(_ code: CGKeyCode) -> CGEvent {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true)!
            made.append(event)
            return event
        }

        func passes(_ event: CGEvent) -> Bool {
            listener.heard(.keyDown, event) != nil
        }
    }

    func testAnAnswerInTimeIsTheTapsAnswer() {
        let rig = Rig()
        XCTAssertTrue(rig.passes(rig.key(0)))
        rig.keeps = true
        XCTAssertFalse(rig.passes(rig.key(1)))
        XCTAssertEqual(rig.heard, [0, 1])
        XCTAssertTrue(rig.posted.isEmpty)
    }

    func testAStalledMainKeepsTheKeyAndTheEngineHearsItOnce() {
        let rig = Rig()
        rig.stallMain()
        let started = Date()
        XCTAssertFalse(rig.passes(rig.key(0)), "the tap lets go of the key rather than wait")
        XCTAssertLessThan(Date().timeIntervalSince(started), 0.5)
        rig.drain()
        XCTAssertEqual(rig.heard, [0])
        XCTAssertEqual(rig.posted.count, 1, "the key the engine passes reaches the app late")
        let replay = rig.posted[0]
        XCTAssertEqual(replay.getIntegerValueField(.eventSourceUserData), KeyGate.replayMark)
        XCTAssertEqual(replay.getIntegerValueField(.keyboardEventKeycode), 0)
        XCTAssertTrue(rig.passes(replay), "the replay passes the tap")
        rig.main.sync {}
        XCTAssertEqual(rig.heard, [0], "and the engine does not hear it again")
    }

    func testAKeyTheEngineKeepsIsNotReplayed() {
        let rig = Rig()
        rig.keeps = true
        rig.stallMain()
        XCTAssertFalse(rig.passes(rig.key(0)))
        rig.drain()
        XCTAssertEqual(rig.heard, [0])
        XCTAssertTrue(rig.posted.isEmpty)
    }

    func testKeysBehindALateAnswerKeepTheirOrder() {
        let rig = Rig()
        rig.stallMain()
        XCTAssertFalse(rig.passes(rig.key(0)))
        XCTAssertFalse(rig.passes(rig.key(1)), "a key behind a late one waits its turn")
        rig.drain()
        XCTAssertEqual(rig.heard, [0, 1])
        XCTAssertEqual(rig.posted.map { $0.getIntegerValueField(.keyboardEventKeycode) }, [0, 1])
        XCTAssertTrue(rig.passes(rig.key(2)), "once caught up the tap asks in time again")
        XCTAssertEqual(rig.heard, [0, 1, 2])
    }
}

final class TapWatchTests: XCTestCase {
    private func port() -> CFMachPort {
        CFMachPortCreate(kCFAllocatorDefault, { _, _, _, _ in }, nil, nil)!
    }

    func testMainHearsOnlyNewsAboutTheTap() {
        var alive = true
        let watch = TapWatch(probe: { _ in alive })
        let tap = port()
        watch.watch(tap)
        let now = Date(timeIntervalSince1970: 100)
        XCTAssertEqual(watch.tick(now: { now })?.1, true, "the first reading is news")
        XCTAssertNil(watch.tick(now: { now }), "a tap still alive is not")
        XCTAssertEqual(watch.seenAlive, now, "but the sighting is kept for an outage's start")
        alive = false
        XCTAssertEqual(watch.tick(now: { now })?.1, false)
        XCTAssertEqual(watch.tick(now: { now })?.1, false, "a dead tap is told every turn so it is revived or rebuilt")
        alive = true
        XCTAssertEqual(watch.tick(now: { now })?.1, true, "and coming back is news")
    }

    func testNoTapIsToldEveryTurn() {
        let watch = TapWatch(probe: { _ in
            XCTFail("nothing to ask")
            return false
        })
        XCTAssertNotNil(watch.tick(now: Date.init))
        XCTAssertNotNil(watch.tick(now: Date.init))
        XCTAssertNil(watch.tick(now: Date.init)?.0)
    }
}
