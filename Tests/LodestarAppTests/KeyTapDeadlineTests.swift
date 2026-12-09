import CoreGraphics
@testable import lodestar
@testable import LodestarCore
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
    }

    private func key(_ code: CGKeyCode) -> CGEvent {
        CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true)!
    }

    func testAnAnswerInTimeIsTheTapsAnswer() {
        let rig = Rig()
        XCTAssertNotNil(rig.listener.heard(.keyDown, key(0)))
        rig.keeps = true
        XCTAssertNil(rig.listener.heard(.keyDown, key(1)))
        XCTAssertEqual(rig.heard, [0, 1])
        XCTAssertTrue(rig.posted.isEmpty)
    }

    func testAStalledMainKeepsTheKeyAndTheEngineHearsItOnce() {
        let rig = Rig()
        rig.stallMain()
        let started = Date()
        XCTAssertNil(rig.listener.heard(.keyDown, key(0)), "the tap lets go of the key rather than wait")
        XCTAssertLessThan(Date().timeIntervalSince(started), 0.5)
        rig.drain()
        XCTAssertEqual(rig.heard, [0])
        XCTAssertEqual(rig.posted.count, 1, "the key the engine passes reaches the app late")
        let replay = rig.posted[0]
        XCTAssertEqual(replay.getIntegerValueField(.eventSourceUserData), KeyGate.replayMark)
        XCTAssertEqual(replay.getIntegerValueField(.keyboardEventKeycode), 0)
        XCTAssertNotNil(rig.listener.heard(.keyDown, replay), "the replay passes the tap")
        rig.main.sync {}
        XCTAssertEqual(rig.heard, [0], "and the engine does not hear it again")
    }

    func testAKeyTheEngineKeepsIsNotReplayed() {
        let rig = Rig()
        rig.keeps = true
        rig.stallMain()
        XCTAssertNil(rig.listener.heard(.keyDown, key(0)))
        rig.drain()
        XCTAssertEqual(rig.heard, [0])
        XCTAssertTrue(rig.posted.isEmpty)
    }

    func testKeysBehindALateAnswerKeepTheirOrder() {
        let rig = Rig()
        rig.stallMain()
        XCTAssertNil(rig.listener.heard(.keyDown, key(0)))
        XCTAssertNil(rig.listener.heard(.keyDown, key(1)), "a key behind a late one waits its turn")
        rig.drain()
        XCTAssertEqual(rig.heard, [0, 1])
        XCTAssertEqual(rig.posted.map { $0.getIntegerValueField(.keyboardEventKeycode) }, [0, 1])
        XCTAssertNotNil(rig.listener.heard(.keyDown, key(2)), "once caught up the tap asks in time again")
        XCTAssertEqual(rig.heard, [0, 1, 2])
    }
}
