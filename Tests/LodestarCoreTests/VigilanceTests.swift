@testable import LodestarRecords
import XCTest

final class VigilanceTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_700_000_000)

    private func pulse(bout: Int, index: Int, elapsed: Double,
                       correction: Double = 0.05, pauseShare: Double = 0.1,
                       hold: Double = 0.09) -> ObservationEvent
    {
        var event = ObservationEvent(
            t: start.addingTimeInterval(Double(bout) * 86400 + elapsed), kind: .pulse,
        )
        event.boutIndex = index
        event.boutSeconds = elapsed
        event.activeMinutes = 15
        let keys = 10000
        event.keys = keys
        event.backspaces = Int((Double(keys) * correction).rounded())
        let gaps = 1000
        event.ikTailN = Int((Double(gaps) * pauseShare).rounded())
        event.ikN = gaps - (event.ikTailN ?? 0)
        event.holdN = 500
        event.holdSum = hold * 500
        return event
    }

    func testRecoversAPlantedWithinBoutSlope() throws {
        var events: [ObservationEvent] = []
        for bout in 0 ..< 10 {
            for index in 0 ..< 4 {
                let elapsed = Double(index) * 900
                events.append(pulse(bout: bout, index: index, elapsed: elapsed,
                                    correction: 0.05 + 0.02 * (elapsed / 3600)))
            }
        }
        let report = try XCTUnwrap(Vigilance.report(events: events, days: 365,
                                                    now: start.addingTimeInterval(30 * 86400)))
        XCTAssertEqual(report.bouts, 10)
        let slope = try XCTUnwrap(report.correctionRate.perHour)
        XCTAssertEqual(slope, 0.02, accuracy: 0.002, "two points an hour, as planted")
        XCTAssertTrue(report.correctionRate.isDistinguishable)
    }

    func testABetweenBoutConfoundProducesNoSlope() throws {
        var events: [ObservationEvent] = []
        for bout in 0 ..< 12 {
            let long = bout % 2 == 0
            let windows = long ? 8 : 2
            let rate = long ? 0.10 : 0.05
            for index in 0 ..< windows {
                events.append(pulse(bout: bout, index: index,
                                    elapsed: Double(index) * 900, correction: rate))
            }
        }
        let report = try XCTUnwrap(Vigilance.report(events: events, days: 365,
                                                    now: start.addingTimeInterval(30 * 86400)))
        XCTAssertEqual(report.bouts, 12)
        let slope = try XCTUnwrap(report.correctionRate.perHour)
        XCTAssertEqual(slope, 0, accuracy: 1e-6,
                       "the difference is between bouts, and between bouts is not a decrement")
        XCTAssertFalse(report.correctionRate.isDistinguishable)
        XCTAssertGreaterThan(report.correctionRate.binCounts[0], 0)
    }

    func testASingleWindowBoutCannotVote() throws {
        var events: [ObservationEvent] = []
        for bout in 0 ..< 20 {
            events.append(pulse(bout: bout, index: 0, elapsed: 0,
                                correction: Double(bout) * 0.01))
        }
        let report = try XCTUnwrap(Vigilance.report(events: events, days: 365,
                                                    now: start.addingTimeInterval(30 * 86400)))
        XCTAssertEqual(report.bouts, 20)
        XCTAssertEqual(report.correctionRate.fitted, 0)
        XCTAssertNil(report.correctionRate.perHour,
                     "a bout with one window has no inside to measure")
        XCTAssertFalse(report.correctionRate.isDistinguishable)
    }

    func testNoiseWithoutASlopeIsNotDistinguishable() throws {
        var events: [ObservationEvent] = []
        var seed = 1.0
        for bout in 0 ..< 10 {
            for index in 0 ..< 4 {
                seed = (seed * 7.0).truncatingRemainder(dividingBy: 11.0)
                events.append(pulse(bout: bout, index: index, elapsed: Double(index) * 900,
                                    correction: 0.05 + (seed - 5) * 0.002))
            }
        }
        let report = try XCTUnwrap(Vigilance.report(events: events, days: 365,
                                                    now: start.addingTimeInterval(30 * 86400)))
        XCTAssertFalse(report.correctionRate.isDistinguishable,
                       "wobble is not a finding, and the error has to say so")
    }

    func testPausesAndHoldRideTheSameFit() throws {
        var events: [ObservationEvent] = []
        for bout in 0 ..< 10 {
            for index in 0 ..< 4 {
                let elapsed = Double(index) * 900
                events.append(pulse(bout: bout, index: index, elapsed: elapsed,
                                    pauseShare: 0.10 + 0.04 * (elapsed / 3600),
                                    hold: 0.09 + 0.01 * (elapsed / 3600)))
            }
        }
        let report = try XCTUnwrap(Vigilance.report(events: events, days: 365,
                                                    now: start.addingTimeInterval(30 * 86400)))
        XCTAssertEqual(try XCTUnwrap(report.pauseShare.perHour), 0.04, accuracy: 0.005)
        XCTAssertEqual(try XCTUnwrap(report.holdTime.perHour), 0.01, accuracy: 0.002)
    }

    func testPulsesWithoutABoutPositionAreSkipped() {
        var event = ObservationEvent(t: start, kind: .pulse)
        event.keys = 100
        event.activeMinutes = 15
        XCTAssertNil(Vigilance.report(events: [event], days: 365,
                                      now: start.addingTimeInterval(86400)))
    }

    func testBoutLengthsAreReported() throws {
        var events: [ObservationEvent] = []
        for index in 0 ..< 4 {
            events.append(pulse(bout: 0, index: index, elapsed: Double(index) * 900))
        }
        let report = try XCTUnwrap(Vigilance.report(events: events, days: 365,
                                                    now: start.addingTimeInterval(30 * 86400)))
        XCTAssertEqual(report.bouts, 1)
        XCTAssertEqual(try XCTUnwrap(report.longestBoutMinutes), 60, accuracy: 0.1)
    }
}
