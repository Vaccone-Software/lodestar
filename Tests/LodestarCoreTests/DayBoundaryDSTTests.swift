@testable import LodestarRecords
import XCTest

final class DayBoundaryDSTTests: XCTestCase {
    private var newYork: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        return calendar
    }

    private func moment(_ iso: String) -> Date {
        ISO8601DateFormatter().date(from: iso)!
    }

    func testTheHourBeforeFourOnTheFallBackDayIsTheDayBefore() {
        XCTAssertEqual(DayFile.day(of: moment("2026-11-01T08:30:00Z"), calendar: newYork), "2026-10-31")
        XCTAssertEqual(DayFile.day(of: moment("2026-11-01T09:30:00Z"), calendar: newYork), "2026-11-01")
    }

    func testTheHourAfterFourOnTheSpringForwardDayIsThatDay() {
        XCTAssertEqual(DayFile.day(of: moment("2027-03-14T08:30:00Z"), calendar: newYork), "2027-03-14")
        XCTAssertEqual(DayFile.day(of: moment("2027-03-14T07:30:00Z"), calendar: newYork), "2027-03-13")
    }

    func testEveryMomentLiesInsideItsOwnDay() throws {
        let start = moment("2026-10-31T00:00:00Z")
        for step in 0 ..< (24 * 4 * 3) {
            let date = start.addingTimeInterval(Double(step) * 900)
            let day = DayFile.day(of: date, calendar: newYork)
            let dayStart = try XCTUnwrap(DayFile.dayStart(of: day, calendar: newYork))
            XCTAssertGreaterThanOrEqual(date, dayStart, "\(date) filed under \(day)")
            XCTAssertLessThan(date.timeIntervalSince(dayStart), 25 * 3600, "\(date) filed under \(day)")
        }
    }
}
