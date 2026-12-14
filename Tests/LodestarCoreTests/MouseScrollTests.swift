import CoreGraphics
@testable import LodestarConfig
import XCTest

final class MouseScrollTests: XCTestCase {
    private let own: Int64 = 4242
    private let now: UInt64 = 10_000_000_000
    private let ms: UInt64 = 1_000_000
    private let protoarc = "9639:64160:ab12cd34"
    private let logitech = "1133:16466:00ff00ff"

    private func attribution(phase: Int64 = 0, momentum: Int64 = 0, pid: Int64 = 0, at stamp: UInt64? = nil,
                             _ reports: MouseScroll.Reports) -> MouseScroll.Attribution
    {
        MouseScroll.attribution(scrollPhase: phase, momentumPhase: momentum, postingPID: pid, ownPID: own,
                                stamp: stamp ?? now, reports: reports)
    }

    private func reports(_ heard: [(String, UInt64)]) -> MouseScroll.Reports {
        var reports = MouseScroll.Reports()
        for (device, stamp) in heard {
            reports.add(device: device, stamp: stamp)
        }
        return reports
    }

    func testOneDeviceInTheWindowIsTheSource() {
        let heard = reports([(protoarc, now - ms)])
        XCTAssertEqual(attribution(heard), .device(protoarc))
        XCTAssertTrue(MouseScroll.turns(.device(protoarc), devices: [protoarc], pids: []))
        XCTAssertFalse(MouseScroll.turns(.device(protoarc), devices: [logitech], pids: []), "ticked is another mouse")
        XCTAssertFalse(MouseScroll.turns(.device(protoarc), devices: [], pids: []), "nothing ticked turns nothing")
    }

    func testTheWindowIsFiftyMillisecondsBeforeToFiveAfter() {
        XCTAssertEqual(attribution(reports([(protoarc, now - 50 * ms)])), .device(protoarc))
        XCTAssertEqual(attribution(reports([(protoarc, now + 5 * ms)])), .device(protoarc))
        XCTAssertEqual(attribution(reports([(protoarc, now - 50 * ms - 1)])), .unknown)
        XCTAssertEqual(attribution(reports([(protoarc, now + 5 * ms + 1)])), .unknown)
        XCTAssertEqual(attribution(MouseScroll.Reports()), .unknown, "no report at all")
    }

    func testTwoDevicesInTheWindowAreNeverTurned() {
        let both = reports([(protoarc, now - 2 * ms), (logitech, now - ms)])
        XCTAssertEqual(attribution(both), .ambiguous)
        XCTAssertFalse(MouseScroll.turns(.ambiguous, devices: [protoarc, logitech], pids: []))
        XCTAssertEqual(attribution(reports([(protoarc, now - 9 * ms), (protoarc, now - ms)])), .device(protoarc))
        XCTAssertEqual(attribution(reports([(protoarc, now - 80 * ms), (logitech, now - ms)])), .device(logitech),
                       "a report out of the window is not a second device")
    }

    func testAPhasedScrollIsNeverTurned() {
        let heard = reports([(protoarc, now - ms)])
        XCTAssertEqual(attribution(phase: 2, heard), .touch)
        XCTAssertEqual(attribution(momentum: 1, heard), .touch)
        XCTAssertEqual(attribution(phase: 2, pid: 911, heard), .touch)
        XCTAssertFalse(MouseScroll.turns(.touch, devices: [protoarc], pids: [911]))
    }

    func testLodestarsOwnScrollIsNeverTurned() {
        let heard = reports([(protoarc, now - ms)])
        XCTAssertEqual(attribution(pid: own, heard), .own)
        XCTAssertFalse(MouseScroll.turns(.own, devices: [protoarc], pids: [own]), "not even if the pid were ticked")
    }

    func testAScrollAnotherAppPostedIsThatApps() {
        XCTAssertEqual(attribution(pid: 911, MouseScroll.Reports()), .posted(pid: 911))
        XCTAssertTrue(MouseScroll.turns(.posted(pid: 911), devices: [], pids: [911]))
        XCTAssertFalse(MouseScroll.turns(.posted(pid: 911), devices: [protoarc], pids: [912]), "an app not ticked")
        XCTAssertFalse(MouseScroll.turns(.posted(pid: 911), devices: [protoarc], pids: []))
    }

    func testAPosterOutranksAReportInTheWindow() {
        let heard = reports([(protoarc, now - ms)])
        XCTAssertEqual(attribution(pid: 911, heard), .posted(pid: 911))
        XCTAssertFalse(MouseScroll.turns(attribution(pid: 911, heard), devices: [protoarc], pids: []),
                       "the mouse's switch does not turn the utility's scroll")
        XCTAssertEqual(attribution(pid: 911, reports([(protoarc, now - ms), (logitech, now - ms)])), .posted(pid: 911))
    }

    func testAScrollNothingVouchesForIsNeverTurned() {
        XCTAssertEqual(attribution(MouseScroll.Reports()), .unknown)
        XCTAssertFalse(MouseScroll.turns(.unknown, devices: [protoarc], pids: [911]))
    }

    func testOnlyTheVerticalWheelIsAWheelReport() {
        XCTAssertTrue(MouseScroll.isVerticalWheel(page: 0x01, usage: 0x38))
        XCTAssertFalse(MouseScroll.isVerticalWheel(page: 0x0C, usage: 0x238), "AC Pan")
        XCTAssertFalse(MouseScroll.isVerticalWheel(page: 0x01, usage: 0x30), "pointer X")
        XCTAssertFalse(MouseScroll.isVerticalWheel(page: 0x0C, usage: 0x38))
    }

    func testTheRingKeepsTheNewestReports() {
        var ring = MouseScroll.Reports()
        ring.add(device: logitech, stamp: now - ms)
        for index in 0 ..< MouseScroll.Reports.capacity {
            ring.add(device: protoarc, stamp: now - 20 * ms + UInt64(index))
        }
        XCTAssertEqual(attribution(ring), .device(protoarc), "the first report was overwritten")
    }

    private func wheel(line: Int32 = 3, horizontal: Int32 = 5) throws -> CGEvent {
        try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 2,
                              wheel1: line, wheel2: horizontal, wheel3: 0))
    }

    func testReverseVerticalTurnsEveryVerticalFieldAndNoHorizontalOne() throws {
        let event = try wheel()
        event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: 2.5)
        event.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: 7)
        let line = event.getIntegerValueField(.scrollWheelEventDeltaAxis1)
        XCTAssertEqual(line, 3)
        let sideways = event.getIntegerValueField(.scrollWheelEventDeltaAxis2)
        let sidewaysPoints = event.getIntegerValueField(.scrollWheelEventPointDeltaAxis2)
        MouseScroll.reverseVertical(event)
        XCTAssertEqual(event.getIntegerValueField(.scrollWheelEventDeltaAxis1), -line)
        XCTAssertEqual(event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1), -2.5, accuracy: 0.001)
        XCTAssertEqual(event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1), -7)
        XCTAssertEqual(event.getIntegerValueField(.scrollWheelEventDeltaAxis2), sideways, "a sideways scroll is left as it came")
        XCTAssertEqual(event.getIntegerValueField(.scrollWheelEventPointDeltaAxis2), sidewaysPoints)
    }

    func testReversingTwiceIsTheIdentity() throws {
        let event = try wheel(line: -4, horizontal: 0)
        event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: -3.25)
        event.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: -9)
        MouseScroll.reverseVertical(event)
        MouseScroll.reverseVertical(event)
        XCTAssertEqual(event.getIntegerValueField(.scrollWheelEventDeltaAxis1), -4)
        XCTAssertEqual(event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1), -3.25, accuracy: 0.001)
        XCTAssertEqual(event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1), -9)
    }

    func testABurstIsTwoChangesHoweverLongItRuns() throws {
        var burst = WheelBurst()
        var drawn = 0
        var last: [String: UInt64] = [:]
        for index in 0 ..< 50 {
            let at = now + UInt64(index) * 20 * ms
            last[protoarc] = at
            if burst.began(protoarc) {
                drawn += 1
            }
            if !burst.settle(lastScroll: last, now: at + 10 * ms).isEmpty {
                drawn += 1
            }
        }
        XCTAssertEqual(burst.lit, [protoarc])
        XCTAssertEqual(drawn, 1)
        XCTAssertEqual(try burst.settle(lastScroll: last, now: XCTUnwrap(last[protoarc]) + WheelBurst.quiet), [protoarc])
        XCTAssertEqual(burst.lit, [])
        XCTAssertEqual(drawn + 1, 2)
    }

    func testASourceStaysLitUntilItHasBeenQuietForSixTenthsOfASecond() {
        var burst = WheelBurst()
        XCTAssertTrue(burst.began(protoarc))
        XCTAssertFalse(burst.began(protoarc), "already lit: nothing to draw")
        XCTAssertEqual(burst.settle(lastScroll: [protoarc: now], now: now + 599 * ms), [])
        XCTAssertEqual(burst.settle(lastScroll: [protoarc: now], now: now + 600 * ms), [protoarc])
        XCTAssertTrue(burst.began(protoarc), "the next burst lights it again")
    }

    func testEachSourceHasItsOwnBurst() {
        var burst = WheelBurst()
        XCTAssertTrue(burst.began(protoarc))
        XCTAssertTrue(burst.began("app:com.example.mousetool"))
        let ended = burst.settle(lastScroll: [protoarc: now, "app:com.example.mousetool": now + 500 * ms], now: now + 700 * ms)
        XCTAssertEqual(ended, [protoarc])
        XCTAssertEqual(burst.lit, ["app:com.example.mousetool"])
    }

    func testAnUnknownSourceIsUnlitAndResetPutsTheLightsOut() {
        var burst = WheelBurst()
        _ = burst.began(protoarc)
        XCTAssertEqual(burst.settle(lastScroll: [:], now: now), [protoarc])
        _ = burst.began(protoarc)
        XCTAssertTrue(burst.reset())
        XCTAssertEqual(burst.lit, [])
        XCTAssertFalse(burst.reset(), "nothing was lit")
    }

    func testASourceIsAMouseByItsRosterIdOrAnAppByItsBundleId() {
        XCTAssertTrue(WheelSource.isValid("9639:64160:ab12cd34"))
        XCTAssertTrue(WheelSource.isValid("0:0:00000000"))
        XCTAssertTrue(WheelSource.isValid("app:com.logi.cp-dev-mgr"))
        XCTAssertEqual(WheelSource.bundleID(of: "app:com.logi.cp-dev-mgr"), "com.logi.cp-dev-mgr")
        XCTAssertEqual(WheelSource.app(bundleID: "com.logi.cp-dev-mgr"), "app:com.logi.cp-dev-mgr")
        XCTAssertNil(WheelSource.bundleID(of: "9639:64160:ab12cd34"))
        for bad in ["", "app:", "ProtoArc EM11 NL", "9639:64160", "9639:64160:xyz", "a:1:ab12cd34", "1:2:ab12cd3",
                    "1:2:ab12cd34:ff", ":2:ab12cd34"]
        {
            XCTAssertFalse(WheelSource.isValid(bad), bad)
        }
    }

    func testNothingRunsUntilSomethingIsTickedOrThePageIsOpen() {
        func plan(_ ticked: Bool, _ page: Bool, im: Bool = true, ax: Bool = true) -> WheelPlan {
            WheelPlan(ticked: ticked, discovering: page, inputMonitoring: im, accessibility: ax)
        }
        XCTAssertEqual(plan(false, false), WheelPlan(listens: false, tap: .off))
        XCTAssertEqual(plan(false, true), WheelPlan(listens: true, tap: .listen), "finding mice turns nothing")
        XCTAssertEqual(plan(true, false), WheelPlan(listens: true, tap: .turn))
        XCTAssertEqual(plan(true, true), WheelPlan(listens: true, tap: .turn))
        XCTAssertEqual(plan(true, false, ax: false), WheelPlan(listens: true, tap: .off), "no tap without Accessibility")
        XCTAssertEqual(plan(true, true, ax: false), WheelPlan(listens: true, tap: .listen))
    }

    func testWithoutInputMonitoringNothingRuns() {
        for ticked in [false, true] {
            for page in [false, true] {
                XCTAssertEqual(WheelPlan(ticked: ticked, discovering: page, inputMonitoring: false, accessibility: true),
                               WheelPlan(listens: false, tap: .off))
            }
        }
    }
}
