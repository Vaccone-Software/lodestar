@testable import LodestarRecords
import XCTest

final class CurriculumTests: XCTestCase {
    private let day: TimeInterval = 86400
    private let since = Date(timeIntervalSince1970: 1_700_000_000)

    private func next(after days: Double, used: [String: Date] = [:],
                      records: [Curriculum.Lesson: Curriculum.Record] = [:],
                      walkDone: Bool = true,
                      settled: Set<Curriculum.Lesson> = [.launcher, .editor]) -> Curriculum.Lesson?
    {
        Curriculum.next(now: since.addingTimeInterval(days * day), since: since,
                        verbsLastUsed: used, records: records, walkDone: walkDone, settled: settled)
    }

    func testTheLauncherComesFirstForWhoeverDidNotChooseSwitch() {
        XCTAssertEqual(next(after: 1, settled: [.editor]), .launcher,
                       "the Switch door's core, the day after the walk")
        XCTAssertNil(next(after: 1), "whoever walked through Switch already has it")
    }

    func testWhoeverUsesTheLauncherIsNeverTaughtIt() {
        let used = ["launcher": since.addingTimeInterval(day / 2)]
        XCTAssertNotEqual(next(after: 1, used: used, settled: [.editor]), .launcher)
    }

    func testTheEditorIsOfferedToWhoeverDidNotChooseWrite() {
        let launcherDone: [Curriculum.Lesson: Curriculum.Record] = [
            .launcher: Curriculum.completed(nil, at: since.addingTimeInterval(day)),
            .inside: Curriculum.completed(nil, at: since.addingTimeInterval(2 * day)),
        ]
        XCTAssertEqual(next(after: 3, records: launcherDone, settled: []), .editor)
        XCTAssertEqual(next(after: 4, records: launcherDone, settled: [.editor]), .web,
                       "an editor already on is never offered")
    }

    func testACoachOfferCountsTowardTheSpacing() {
        let now = since.addingTimeInterval(3 * day)
        XCTAssertNil(Curriculum.next(now: now, since: since, verbsLastUsed: [:], records: [:], walkDone: true,
                                     settled: [.editor], lastCoachOffer: now.addingTimeInterval(-day)),
                     "a coach offer yesterday holds the lesson: nothing else in the last two days")
        XCTAssertEqual(Curriculum.next(now: now, since: since, verbsLastUsed: [:], records: [:], walkDone: true,
                                       settled: [.editor], lastCoachOffer: now.addingTimeInterval(-3 * day)),
                       .launcher)
    }

    func testNothingBeforeTheWalkIsDone() {
        XCTAssertNil(next(after: 30, walkDone: false))
    }

    func testNothingBeforeTheRecordBegan() {
        XCTAssertNil(Curriculum.next(now: Date(), since: .distantPast, verbsLastUsed: [:],
                                     records: [:], walkDone: true))
    }

    func testLessonsArriveOnTheirDaysInOrder() {
        XCTAssertNil(next(after: 1), "day one is the walk's")
        XCTAssertEqual(next(after: 2), .inside)
        XCTAssertEqual(next(after: 9), .inside, "the first undone lesson is the one due")
    }

    func testAGestureTheHandFoundIsNeverTaught() {
        let used = ["hints": since.addingTimeInterval(day)]
        XCTAssertEqual(next(after: 4, used: used), .web)
    }

    func testCompletionMovesOn() {
        let records: [Curriculum.Lesson: Curriculum.Record] = [
            .inside: Curriculum.completed(nil, at: since.addingTimeInterval(2 * day)),
        ]
        XCTAssertNil(next(after: 3, records: records), "web is not due until day four")
        XCTAssertEqual(next(after: 4, records: records), .web)
    }

    func testSpacingBetweenOffers() {
        let offered = Curriculum.offered(nil, at: since.addingTimeInterval(4 * day))
        let records: [Curriculum.Lesson: Curriculum.Record] = [
            .inside: Curriculum.completed(nil, at: since.addingTimeInterval(2 * day)),
            .web: offered,
        ]
        XCTAssertNil(next(after: 5, records: records), "one lesson a couple of days apart")
        XCTAssertEqual(next(after: 6, records: records), .draft,
                       "a lesson passed over does not hold the ones behind it")
        var later = records
        later[.draft] = Curriculum.offered(nil, at: since.addingTimeInterval(6 * day))
        XCTAssertEqual(next(after: 9, records: later), .web,
                       "a lesson passed over retries after the retry wait, ahead of the rest")
    }

    func testTwoOffersParkALesson() {
        var web = Curriculum.offered(nil, at: since.addingTimeInterval(4 * day))
        web = Curriculum.offered(web, at: since.addingTimeInterval(9 * day))
        let records: [Curriculum.Lesson: Curriculum.Record] = [
            .inside: Curriculum.completed(nil, at: since.addingTimeInterval(2 * day)),
            .web: web,
        ]
        XCTAssertEqual(next(after: 15, records: records), .draft,
                       "parked for good after two offers; the next lesson is due instead")
    }

    func testEveryLessonEventuallyArrivesForAnUntouchedHand() {
        var records: [Curriculum.Lesson: Curriculum.Record] = [:]
        var seen: [Curriculum.Lesson] = []
        var days = 0.0
        while days < 60 {
            if let lesson = next(after: days, records: records, settled: []) {
                seen.append(lesson)
                records[lesson] = Curriculum.completed(
                    Curriculum.offered(records[lesson], at: since.addingTimeInterval(days * day)),
                    at: since.addingTimeInterval(days * day),
                )
            }
            days += 1
        }
        XCTAssertEqual(seen, Curriculum.order.map(\.lesson))
    }

    func testPositionNamesTheLessonsPlace() {
        XCTAssertEqual(Curriculum.position(of: .launcher).0, 1)
        XCTAssertEqual(Curriculum.position(of: .sheet).0, Curriculum.order.count,
                       "the sheet is last: the map of everything shown before it")
    }
}
