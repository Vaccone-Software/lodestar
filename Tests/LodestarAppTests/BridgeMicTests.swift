import AVFoundation
import CoreAudio
@testable import lodestar
@testable import LodestarDraft
import XCTest

final class BridgeMicTests: XCTestCase {
    private static let builtIn: AudioDeviceID = 1
    private static let headset: AudioDeviceID = 2
    private static let usb: AudioDeviceID = 4

    private func plan(disabled: Bool = false, builtIn: AudioDeviceID? = builtIn, lidClosed: Bool? = false,
                      target: AudioDeviceID? = headset) -> (bridge: AudioDeviceID, target: AudioDeviceID)?
    {
        BridgeMic.plan(disabled: disabled, builtIn: { builtIn }, lidClosed: { lidClosed },
                       target: { target }, isBluetooth: { $0 == Self.headset })
    }

    func testAWakingHeadsetIsBridgedOnTheMacsMicrophone() throws {
        let planned = try XCTUnwrap(plan())
        XCTAssertEqual(planned.bridge, Self.builtIn)
        XCTAssertEqual(planned.target, Self.headset, "the headset stays the input the session names")
    }

    func testOnlyWithTheLidKnownToBeOpen() {
        XCTAssertNil(plan(lidClosed: true), "closed: it would stand in with silence")
        XCTAssertNil(plan(lidClosed: nil), "unknown: not bridged")
    }

    func testOnlyABluetoothTargetIsBridged() {
        XCTAssertNil(plan(target: Self.usb), "a wired input")
        XCTAssertNil(plan(target: Self.builtIn), "the Mac's microphone cannot stand in for itself")
        XCTAssertNil(plan(target: nil), "nothing to read")
        XCTAssertNil(plan(builtIn: nil), "no microphone of the Mac's own")
        XCTAssertNil(plan(disabled: true), "switched off")
    }

    func testAClosedLidAsksNothingFurther() {
        var asked = false
        _ = BridgeMic.plan(disabled: false, builtIn: { Self.builtIn }, lidClosed: { true },
                           target: { asked = true; return Self.headset }, isBluetooth: { _ in true })
        XCTAssertFalse(asked)
    }

    private final class Device: @unchecked Sendable {
        private let lock = NSLock()
        private var _log: [String] = []
        private var opens = 0
        var refuses = false
        var log: [String] {
            lock.withLock { _log }
        }

        private func note(_ line: String) {
            lock.withLock { _log.append(line) }
        }

        lazy var opener: BridgeMic.Opener = { [unowned self] device, _, _ in
            if refuses {
                note("refused \(device)"); return nil
            }
            let n = lock.withLock { () -> Int in self.opens += 1; return self.opens }
            note("open \(n)")
            return BridgeMic.Opened(pause: { self.note("pause \(n)") }, resume: { self.note("resume \(n)") },
                                    stop: { self.note("stop \(n)") })
        }
    }

    private func start(_ bridge: BridgeMic, ticket: Int) -> Bool {
        var opened: Bool?
        bridge.start(device: Self.builtIn, ticket: ticket, sink: { _ in }) { opened = $0 }
        bridge.drain()
        return opened ?? false
    }

    func testALateStopNeverTakesTheNextDraftsBridge() {
        let device = Device()
        let bridge = BridgeMic(opener: device.opener)
        let first = bridge.reserveTicket(), second = bridge.reserveTicket()
        XCTAssertTrue(start(bridge, ticket: first))
        XCTAssertTrue(start(bridge, ticket: second))
        bridge.stop(ticket: first)
        bridge.drain()
        XCTAssertEqual(device.log, ["open 1", "stop 1", "open 2"],
                       "a new start lets go of what was open; the first draft's late stop does nothing")
        bridge.stop(ticket: second)
        bridge.drain()
        XCTAssertEqual(device.log.last, "stop 2", "its own ticket stops it")
    }

    func testAStartThatLandsAfterItsDraftGaveUpIsStoppedByItsTicket() {
        let device = Device()
        let bridge = BridgeMic(opener: device.opener)
        let ticket = bridge.reserveTicket()
        bridge.start(device: Self.builtIn, ticket: ticket, sink: { _ in }) { _ in }
        bridge.stop(ticket: ticket)
        bridge.drain()
        XCTAssertEqual(device.log, ["open 1", "stop 1"])
        bridge.pause()
        bridge.drain()
        XCTAssertEqual(device.log, ["open 1", "stop 1"], "nothing is open to pause")
    }

    func testABridgeThatWouldNotOpenHoldsNothing() {
        let device = Device()
        device.refuses = true
        let bridge = BridgeMic(opener: device.opener)
        let ticket = bridge.reserveTicket()
        XCTAssertFalse(start(bridge, ticket: ticket))
        bridge.stop(ticket: ticket)
        bridge.stop()
        bridge.drain()
        XCTAssertEqual(device.log, ["refused \(Self.builtIn)"])
    }

    func testPauseAndResumeReachTheOpenBridge() {
        let device = Device()
        let bridge = BridgeMic(opener: device.opener)
        XCTAssertTrue(start(bridge, ticket: bridge.reserveTicket()))
        bridge.pause()
        bridge.resume()
        bridge.stop()
        bridge.drain()
        XCTAssertEqual(device.log, ["open 1", "pause 1", "resume 1", "stop 1"])
    }

    func testTicketsAreNeverHandedOutTwice() {
        let bridge = BridgeMic(opener: { _, _, _ in nil })
        let lock = NSLock()
        var tickets: [Int] = []
        DispatchQueue.concurrentPerform(iterations: 500) { _ in
            let ticket = bridge.reserveTicket()
            lock.withLock { tickets.append(ticket) }
        }
        XCTAssertEqual(Set(tickets).count, 500)
    }

    func testABridgesVoiceNeverHidesADeafHeadset() {
        var reachedRecognizer = 0
        let gate = Handover { _ in reachedRecognizer += 1 }
        gate.openBridge()
        var keeper = AudioKeeper()
        let start = Date()
        keeper.started(running: true, at: start)
        var headsetSignalled = false
        for _ in 0 ..< 70 {
            gate.fromBridge(AudioKeeperTests.buffer(live: true))
            let zeros = AudioKeeperTests.buffer(live: false)
            if AudioInput.hasSignal(zeros) {
                headsetSignalled = true
            }
            gate.fromHeadset(zeros)
        }
        XCTAssertEqual(reachedRecognizer, 70, "the bridge's words were heard")
        let verdict = keeper.windowClosed(watching: true, signalled: headsetSignalled, device: Self.headset,
                                          roster: { [Self.builtIn, Self.headset] })
        XCTAssertEqual(verdict, .rebuild(AudioKeeper.Charge(device: Self.headset, windows: 1, writtenOff: false)),
                       "the headset is judged by its own silence")
    }
}
