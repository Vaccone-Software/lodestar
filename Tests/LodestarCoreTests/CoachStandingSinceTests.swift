import XCTest
@testable import LodestarCore

final class CoachStandingSinceTests: XCTestCase {
    private var file: URL!

    override func setUp() {
        super.setUp()
        file = FileManager.default.temporaryDirectory
            .appendingPathComponent("lodestar-standing-\(UUID().uuidString).json")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: file)
        try? FileManager.default.removeItem(at: file.appendingPathExtension("bak"))
        super.tearDown()
    }

    func testTheStampIsTakenOnceAndNeverMoves() {
        let store = SealedFixture.stateStore(file)
        let first = Date(timeIntervalSince1970: 1_700_000_000)
        let stamped = store.coachStandingSince("shorten:b x", now: first)
        XCTAssertEqual(stamped, first)

        let later = first.addingTimeInterval(3 * 86_400)
        XCTAssertEqual(store.coachStandingSince("shorten:b x", now: later), first)
    }

    func testTheStampSurvivesARestart() {
        let first = Date(timeIntervalSince1970: 1_700_000_000)
        let store = SealedFixture.stateStore(file)
        _ = store.coachStandingSince("shorten:b x", now: first)
        store.save()

        let restarted = SealedFixture.stateStore(file)
        restarted.load()
        let afterRelaunch = first.addingTimeInterval(2 * 86_400)
        let recovered = restarted.coachStandingSince("shorten:b x", now: afterRelaunch)
        XCTAssertEqual(recovered.timeIntervalSince1970, first.timeIntervalSince1970,
                       accuracy: 1)
        XCTAssertGreaterThanOrEqual(afterRelaunch.timeIntervalSince(recovered), 2 * 86_400)
    }

    func testEachSuggestionKeepsItsOwnStamp() {
        let store = SealedFixture.stateStore(file)
        let first = Date(timeIntervalSince1970: 1_700_000_000)
        let second = first.addingTimeInterval(86_400)
        XCTAssertEqual(store.coachStandingSince("shorten:b x", now: first), first)
        XCTAssertEqual(store.coachStandingSince("shorten:v z", now: second), second)
        XCTAssertEqual(store.coachStandingSince("shorten:b x", now: second), first)
    }

    func testTheMapStaysBounded() {
        let store = SealedFixture.stateStore(file)
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let total = StateStore.coachStandingCap + 20
        for i in 0..<total {
            _ = store.coachStandingSince("shorten:\(i)",
                                         now: start.addingTimeInterval(Double(i) * 60))
        }
        let map = store.state.coachStandingSince ?? [:]
        XCTAssertLessThanOrEqual(map.count, StateStore.coachStandingCap)
        XCTAssertNotNil(map["shorten:\(total - 1)"])
        XCTAssertNil(map["shorten:0"])
    }
}
