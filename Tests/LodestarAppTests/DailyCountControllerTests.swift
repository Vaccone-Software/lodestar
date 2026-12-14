import Foundation
@testable import lodestar
@testable import LodestarConfig
@testable import LodestarCore
@testable import LodestarShell
import Stoic
import StoicHTTP
import XCTest

@MainActor
final class DailyCountControllerTests: XCTestCase {
    private final class Hands {
        var now: Date
        var queued: [(due: Date, work: DispatchWorkItem)] = []

        init(_ now: Date) {
            self.now = now
        }

        var clock: Clock {
            Clock(now: { [unowned self] in now }, after: { [unowned self] delay, work in
                queued.append((now.addingTimeInterval(delay), work))
            })
        }

        func advance(to moment: Date) {
            while let next = queued.enumerated().filter({ $0.element.due <= moment })
                .min(by: { $0.element.due < $1.element.due })
            {
                queued.remove(at: next.offset)
                now = max(now, next.element.due)
                if !next.element.work.isCancelled {
                    next.element.work.perform()
                }
            }
            now = moment
        }

        func advance(by seconds: TimeInterval) {
            advance(to: now.addingTimeInterval(seconds))
        }
    }

    private let noon = Date(timeIntervalSince1970: 1_794_495_600)
    private var hands: Hands!
    private var transport: ScriptedTransport!
    private var record = DailyCount.Record()
    private var lastKey = Date.distantPast

    override func setUp() {
        super.setUp()
        hands = Hands(noon)
        transport = ScriptedTransport()
        record = DailyCount.Record()
        lastKey = .distantPast
    }

    private func controller(eligible: Bool = true) -> DailyCountController {
        let controller = DailyCountController(eligible: eligible, clock: hands.clock,
                                              client: DailyCount.client(transport: transport), random: .seeded(3))
        controller.channel = { .preview }
        controller.lastHumanKeyAt = { [unowned self] in lastKey }
        controller.stateKnown = { true }
        controller.read = { [unowned self] in record }
        controller.write = { [unowned self] in record = $0 }
        controller.evidence = { [unowned self] in [noon.addingTimeInterval(-10 * 86400)] }
        current = controller
        return controller
    }

    private var sent: [HTTPRequest] {
        transport.requests
    }

    private var current: DailyCountController?

    private func settle() async {
        await current?.inFlight?.value
    }

    func testACopyThatMayNotCountNeverSpeaks() async {
        let controller = controller(eligible: false)
        controller.start()
        controller.used(byHand: true)
        hands.advance(by: 86400)
        await settle()
        XCTAssertEqual(record, DailyCount.Record())
        XCTAssertEqual(sent.count, 0)
    }

    func testAUseWithoutAHandIsNotAUse() {
        let controller = controller()
        controller.used(byHand: false)
        controller.used()
        XCTAssertNil(record.pending)
        lastKey = hands.now.addingTimeInterval(-60)
        controller.used()
        XCTAssertNotNil(record.pending)
    }

    func testTheFirstUseWaitsAndTheDayIsSentOnce() async throws {
        transport.on(.post(DailyCount.path, body: [], contentType: "application/json"), respond: [.status(204)])
        let controller = controller()
        controller.start()
        controller.used(byHand: true)
        XCTAssertEqual(record.installedAt, noon.addingTimeInterval(-10 * 86400), "the oldest evidence")
        let pending = try XCTUnwrap(record.pending, "the first use queues the day, with nothing to dismiss first")
        XCTAssertEqual(pending.day, "2026-11-12")
        XCTAssertLessThanOrEqual(pending.due.timeIntervalSince(noon), DailyCount.maximumDelay)
        XCTAssertEqual(sent.count, 0, "not before its moment")

        hands.advance(to: pending.due)
        await settle()
        XCTAssertEqual(sent.count, 1)
        let body = try XCTUnwrap(sent.first?.body)
        XCTAssertEqual(String(decoding: body, as: UTF8.self),
                       #"{"age":"7-29","channel":"preview","version":"\#(Lodestar.version)"}"#)
        XCTAssertEqual(record.lastSentDay, "2026-11-12")
        XCTAssertNil(record.pending)

        controller.used(byHand: true)
        hands.advance(by: 3 * 3600)
        await settle()
        XCTAssertEqual(sent.count, 1)

        hands.advance(to: Date(timeIntervalSince1970: 1_794_528_000 + 3600))
        controller.used(byHand: true)
        hands.advance(by: DailyCount.maximumDelay)
        await settle()
        XCTAssertEqual(sent.count, 2)
        XCTAssertEqual(record.lastSentDay, "2026-11-13")
    }

    func testAFailedSendIsTriedThreeMoreTimesAndThenLetGo() async throws {
        transport.on(.post(DailyCount.path, body: [], contentType: "application/json"), respond: [.status(503)])
        let controller = controller()
        controller.used(byHand: true)
        let pending = try XCTUnwrap(record.pending)
        hands.advance(to: pending.due)
        await settle()
        for _ in 0 ..< 3 {
            hands.advance(by: 1800)
            await settle()
        }
        hands.advance(by: 3 * 3600)
        await settle()
        XCTAssertEqual(sent.count, 4)
        XCTAssertNil(record.lastSentDay)
    }

    func testARefusalSettlesTheDay() async throws {
        transport.on(.post(DailyCount.path, body: [], contentType: "application/json"), respond: [.status(400)])
        let controller = controller()
        controller.used(byHand: true)
        try hands.advance(to: XCTUnwrap(record.pending).due)
        await settle()
        hands.advance(by: 3 * 3600)
        await settle()
        XCTAssertEqual(sent.count, 1, "a 400 is not tried again")
        XCTAssertNil(record.pending)
        XCTAssertNil(record.lastSentDay, "refused is not counted")
    }

    func testTurningItOffForgetsTheWaitingDay() async {
        transport.on(.post(DailyCount.path, body: [], contentType: "application/json"), respond: [.status(204)])
        let controller = controller()
        controller.used(byHand: true)
        XCTAssertNotNil(record.pending)
        controller.enabled = false
        XCTAssertNil(record.pending)
        controller.used(byHand: true)
        hands.advance(by: 86400)
        await settle()
        XCTAssertEqual(sent.count, 0)
    }

    func testALaunchTakesUpTodaysWaitingDayAndDropsYesterdays() async {
        transport.on(.post(DailyCount.path, body: [], contentType: "application/json"), respond: [.status(204)])
        record = DailyCount.Record(installedAt: noon,
                                   pending: DailyCount.Pending(day: "2026-11-12", due: noon.addingTimeInterval(-600)))
        let controller = controller()
        controller.start()
        hands.advance(by: DailyCountController.settle - 1)
        await settle()
        XCTAssertEqual(sent.count, 0, "a minute for the network after a launch")
        hands.advance(by: 1)
        await settle()
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(record.lastSentDay, "2026-11-12")

        record = DailyCount.Record(installedAt: noon,
                                   pending: DailyCount.Pending(day: "2026-11-11", due: noon.addingTimeInterval(-86400)))
        let next = self.controller()
        next.start()
        hands.advance(by: 3600)
        await settle()
        XCTAssertEqual(sent.count, 1, "yesterday's day goes uncounted")
        XCTAssertNil(record.pending)
    }
}
