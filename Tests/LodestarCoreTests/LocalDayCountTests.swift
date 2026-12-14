@testable import LodestarRecords
import XCTest

final class LocalDayCountTests: XCTestCase {
    private var newYork: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        return calendar
    }

    private func pulse(_ iso: String) -> ObservationEvent {
        var pulse = ObservationEvent(t: ISO8601DateFormatter().date(from: iso)!, kind: .pulse)
        pulse.keys = 100
        pulse.backspaces = 0
        pulse.clicks = 0
        pulse.scrolls = 0
        pulse.activeMinutes = 5
        return pulse
    }

    func testAnEveningAndTheSmallHoursAfterItAreOneDay() throws {
        let events = [pulse("2026-09-28T23:00:00Z"), pulse("2026-09-29T02:30:00Z"), pulse("2026-09-29T06:00:00Z")]
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-09-29T12:00:00Z"))
        let health = try XCTUnwrap(Health.summary(events: events, days: 28, now: now, calendar: newYork))
        XCTAssertEqual(health.days, 1)
    }

    func testFourInTheMorningStartsTheNextDay() throws {
        let events = [pulse("2026-09-28T23:00:00Z"), pulse("2026-09-29T09:00:00Z")]
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-09-29T12:00:00Z"))
        let health = try XCTUnwrap(Health.summary(events: events, days: 28, now: now, calendar: newYork))
        XCTAssertEqual(health.days, 2)
    }
}
