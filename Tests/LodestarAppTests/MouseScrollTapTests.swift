import CoreGraphics
@testable import lodestar
@testable import LodestarCore
import XCTest

final class MouseScrollTapTests: XCTestCase {
    private let ms: UInt64 = 1_000_000
    private let now: UInt64 = 50_000_000_000
    private let protoarc = "9639:64160:ab12cd34"
    private let lift = "1133:16466:00ff00ff"

    private func wheel(dy: Int32 = 2, pid: Int64 = 0, phase: Int64 = 0, momentum: Int64 = 0,
                       at stamp: UInt64? = nil) throws -> CGEvent
    {
        let event = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .line,
                                          wheelCount: 1, wheel1: dy, wheel2: 0, wheel3: 0))
        event.setIntegerValueField(.eventSourceUnixProcessID, value: pid)
        event.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
        event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
        event.timestamp = stamp ?? now
        return event
    }

    private func dy(_ event: CGEvent) -> Int64 {
        event.getIntegerValueField(.scrollWheelEventDeltaAxis1)
    }

    private func tap(devices: Set<String> = [], pids: Set<Int64> = [], noticed: @escaping () -> Void = {}) -> MouseScrollTap {
        let tap = MouseScrollTap(noticed: noticed)
        tap.set(devices: devices, pids: pids)
        return tap
    }

    private func turned(_ tap: MouseScrollTap, _ event: CGEvent) -> Bool {
        let before = dy(event)
        _ = tap.handle(.scrollWheel, event)
        return dy(event) == -before
    }

    func testATestRunNeverMakesARealTap() {
        let tap = tap(devices: [protoarc])
        tap.run(.turn)
        XCTAssertFalse(tap.isRunning)
        tap.run(.listen)
        XCTAssertFalse(tap.isRunning)
        tap.run(.off)
        XCTAssertFalse(tap.isRunning)
    }

    func testATickedMiceWheelIsTurnedAndNothingElseIs() throws {
        let tap = tap(devices: [protoarc])
        tap.hear(device: protoarc, stamp: now - ms)
        XCTAssertTrue(try turned(tap, wheel()))

        let unticked = self.tap(devices: [lift])
        unticked.hear(device: protoarc, stamp: now - ms)
        XCTAssertFalse(try turned(unticked, wheel()), "a mouse not ticked")

        let none = self.tap()
        none.hear(device: protoarc, stamp: now - ms)
        XCTAssertFalse(try turned(none, wheel()), "nothing ticked turns nothing")
    }

    func testAPhasedScrollIsLeftAlone() throws {
        let tap = tap(devices: [protoarc], pids: [911])
        tap.hear(device: protoarc, stamp: now - ms)
        XCTAssertFalse(try turned(tap, wheel(phase: 2)))
        XCTAssertFalse(try turned(tap, wheel(momentum: 1)))
        XCTAssertFalse(try turned(tap, wheel(pid: 911, phase: 4)))
    }

    func testLodestarsOwnScrollIsLeftAlone() throws {
        let own = Int64(getpid())
        let tap = tap(devices: [protoarc], pids: [own])
        tap.hear(device: protoarc, stamp: now - ms)
        XCTAssertFalse(try turned(tap, wheel(pid: own)))
    }

    func testTwoMiceInTheWindowAreNeverTurned() throws {
        let tap = tap(devices: [protoarc, lift])
        tap.hear(device: protoarc, stamp: now - 2 * ms)
        tap.hear(device: lift, stamp: now - ms)
        XCTAssertFalse(try turned(tap, wheel()))
    }

    func testAReportOutsideTheWindowVouchesForNothing() throws {
        let tap = tap(devices: [protoarc])
        tap.hear(device: protoarc, stamp: now - 80 * ms)
        XCTAssertFalse(try turned(tap, wheel()), "too old")
        let late = self.tap(devices: [protoarc])
        late.hear(device: protoarc, stamp: now + 20 * ms)
        XCTAssertFalse(try turned(late, wheel()), "too new")
    }

    func testAnUnattributedScrollIsLeftAlone() throws {
        let tap = tap(devices: [protoarc], pids: [911])
        XCTAssertFalse(try turned(tap, wheel()))
    }

    func testAScrollAPostedByATickedAppIsTurned() throws {
        let tap = tap(pids: [911])
        XCTAssertTrue(try turned(tap, wheel(pid: 911)))
        XCTAssertFalse(try turned(tap, wheel(pid: 912)), "an app not ticked")
    }

    func testAnEventWithNoStampIsNotGuessedAt() throws {
        let tap = tap(devices: [protoarc])
        tap.hear(device: protoarc, stamp: now)
        let event = try wheel(at: 0)
        XCTAssertFalse(turned(tap, event))
    }

    func testAPostingAppIsNoticedOnceAndBounded() throws {
        var told = 0
        let tap = tap(noticed: { told += 1 })
        for _ in 0 ..< 5 {
            _ = try tap.handle(.scrollWheel, wheel(pid: 911))
        }
        XCTAssertEqual(told, 1, "once, not once a scroll")
        XCTAssertEqual(tap.takeNoticed().pids, [911])
        XCTAssertEqual(tap.takeNoticed().pids, [], "taken")
        _ = try tap.handle(.scrollWheel, wheel(pid: 911))
        XCTAssertEqual(told, 1, "and not again after it was taken: the burst is one piece of news")
        for pid in 1000 ..< 1100 {
            _ = try tap.handle(.scrollWheel, wheel(pid: Int64(pid)))
        }
        XCTAssertEqual(tap.takeNoticed().pids.count, 16 - 1, "bounded, the first still held")
        XCTAssertEqual(told, 16)
    }

    func testAMouseIsNoticedOnlyOnceAScrollIsAttributedToIt() throws {
        var told = 0
        let tap = tap(noticed: { told += 1 })
        tap.hear(device: protoarc, stamp: now - ms)
        XCTAssertEqual(told, 0, "a report alone says nothing")
        XCTAssertEqual(tap.takeNoticed().devices, [])
        for _ in 0 ..< 3 {
            _ = try tap.handle(.scrollWheel, wheel())
        }
        XCTAssertEqual(told, 1, "once, not once a scroll")
        XCTAssertEqual(tap.takeNoticed().devices, [protoarc])
        XCTAssertEqual(tap.takeNoticed().devices, [], "taken")
    }

    func testAnActivityStampFollowsEachScrollAndRearmMakesTheNextNews() throws {
        var told = 0
        let tap = tap(noticed: { told += 1 })
        tap.hear(device: protoarc, stamp: now - ms)
        _ = try tap.handle(.scrollWheel, wheel())
        tap.hear(device: protoarc, stamp: now + 99 * ms)
        _ = try tap.handle(.scrollWheel, wheel(at: now + 100 * ms))
        XCTAssertEqual(tap.activity().devices, [protoarc: now + 100 * ms])
        tap.rearm(devices: [protoarc])
        XCTAssertEqual(tap.activity().devices, [:])
        tap.hear(device: protoarc, stamp: now + 899 * ms)
        _ = try tap.handle(.scrollWheel, wheel(at: now + 900 * ms))
        XCTAssertEqual(told, 2)
        tap.rearm()
        XCTAssertEqual(tap.activity().devices, [:], "none named is every one")
    }

    func testTheListsAreMadeAtTheirFullSize() throws {
        let file = DesignDriftTests.appSources.appendingPathComponent("MouseScrollTap.swift")
        let code = try DesignDriftTests.code(String(contentsOf: file, encoding: .utf8))
        XCTAssertTrue(code.contains("posted.reserveCapacity(Self.noticedLimit)"))
        XCTAssertTrue(code.contains("attributed.reserveCapacity(Self.noticedLimit)"))
    }

    func testOnlyAnAttributedDeviceScrollNoticesAMouse() throws {
        let tap = tap()
        tap.hear(device: protoarc, stamp: now - ms)
        _ = try tap.handle(.scrollWheel, wheel(pid: 911))
        _ = try tap.handle(.scrollWheel, wheel(phase: 2))
        _ = try tap.handle(.scrollWheel, wheel(at: now + 500 * ms))
        XCTAssertEqual(tap.takeNoticed().devices, [])
    }

    func testADisabledTapIsAnsweredWithoutHoldingTheEvent() throws {
        let tap = tap()
        let event = try wheel()
        XCTAssertNotNil(tap.handle(.tapDisabledByTimeout, event))
        XCTAssertNotNil(tap.handle(.tapDisabledByUserInput, event))
        XCTAssertNotNil(tap.handle(.keyDown, event), "other events pass")
        XCTAssertEqual(dy(event), 2)
    }

    func testTheCallbacksFileNeverAsksLaunchServicesOrLogsOrWaits() throws {
        let file = DesignDriftTests.appSources.appendingPathComponent("MouseScrollTap.swift")
        let code = try DesignDriftTests.code(String(contentsOf: file, encoding: .utf8))
        for forbidden in ["NSRunningApplication", "NSWorkspace", "Log.", "DispatchQueue", ".sync", "runningApplications",
                          "bundleIdentifier", "localizedName", "Thread.sleep", "usleep", "semaphore.wait"]
        {
            XCTAssertFalse(code.contains(forbidden), "MouseScrollTap.swift uses \(forbidden); the callback must not")
        }
    }
}
