import Foundation
import Stoic
import XCTest
@testable import LodestarCore

/// The settings window's whereabouts as a definition: where it can be, who
/// can have its keys there, and that no focus outlives the place it named.
final class SettingsNavigationModelTests: XCTestCase {
    typealias Nav = SettingsModel.Navigation
    typealias Event = SettingsModel.NavigationEvent
    typealias Location = SettingsModel.Location
    typealias Focus = SettingsModel.Focus

    private let locations: [Location] = [.overview, .place(0), .place(1),
                                         .page("Keyboards", returnTo: 1), .page("Words", returnTo: nil)]
    private let events: [Event] = [
        .open(place: nil), .open(place: 0), .go(0), .go(1), .overview,
        .openPage("Keyboards", returnTo: 1), .openPage("Words", returnTo: nil), .back, .land(place: 1),
        .search, .ask, .answered, .browse, .focusList(row: 2, entry: 0), .moveList(entry: 1),
        .edit, .arm(action: 3), .editInline(kind: .links, key: "x"),
    ]

    // MARK: - The graph

    func testEveryPlaceAndFocusIsReachedAndNoneIsADeadEnd() {
        // graph: SettingsModel
        let graph = StateGraph<Nav, Event>.explore(from: Nav(), events: events, transition: SettingsModel.transition)
        XCTAssertTrue(graph.isComplete)
        XCTAssertEqual(graph.invalid.count, 0)
        XCTAssertEqual(graph.deadEnds, [])
        let rowFocuses: [Focus] = [.browsing, .list(row: 2, entry: 0), .list(row: 2, entry: 1),
                                   .searching(asking: false), .searching(asking: true), .editing,
                                   .armed(action: 3), .inline(kind: .links, key: "x")]
        var declared = [Nav(location: .overview, focus: .browsing),
                        Nav(location: .overview, focus: .searching(asking: false)),
                        Nav(location: .overview, focus: .searching(asking: true))]
        for location in locations where location != .overview {
            declared += rowFocuses.map { Nav(location: location, focus: $0) }
        }
        XCTAssertEqual(graph.unreachable(of: declared), [])
        XCTAssertEqual(Set(graph.states), Set(declared), "nothing else is reachable: the overview has no rows to focus")
    }

    func testEveryMoveToAnotherPlaceStartsWithTheRowsLetters() {
        let moves: [Event] = [.open(place: 1), .go(0), .overview, .openPage("Words", returnTo: nil), .land(place: 0)]
        let from = Nav(location: .place(1), focus: .list(row: 2, entry: 1))
        for move in moves {
            guard case .to(let next, _) = SettingsModel.transition(from: from, on: move) else {
                return XCTFail("\(move) moves")
            }
            XCTAssertEqual(next.focus, .browsing, "\(move)")
        }
        let page = Nav(location: .page("Keyboards", returnTo: 1), focus: .armed(action: 0))
        guard case .to(let back, _) = SettingsModel.transition(from: page, on: .back) else { return XCTFail("back moves") }
        XCTAssertEqual(back, Nav(location: .place(1)))
    }

    func testAQuestionEndsWithTheSearchItWasAskedIn() {
        let asking = Nav(location: .place(0), focus: .searching(asking: true))
        guard case .to(let left, _) = SettingsModel.transition(from: asking, on: .browse) else { return XCTFail() }
        XCTAssertFalse(left.asking)
        guard case .ignore = SettingsModel.transition(from: left, on: .answered) else {
            return XCTFail("an answer arriving after the search closed changes nothing")
        }
    }

    // MARK: - The invariant

    /// The rows each location shows in the walk, and which are tables. The
    /// walk sends only what the window would: a list on a table of what is
    /// showing, an arm on a row of it.
    private struct Rows {
        let count: Int
        let tables: [Int]
    }

    private func rows(_ location: Location) -> Rows {
        switch location {
        case .overview: return Rows(count: 0, tables: [])
        case .place(0): return Rows(count: 5, tables: [2])
        case .place(1): return Rows(count: 7, tables: [4, 6])
        case .place: return Rows(count: 3, tables: [])
        case .page("Keyboards", _): return Rows(count: 2, tables: [])
        case .page: return Rows(count: 4, tables: [1])
        }
    }

    /// Seeded walks of thousands of steps: after each, a list's focus
    /// names a table of what is showing, an arm names a row of it, and
    /// nothing but the search stands on the overview.
    func testAListAlwaysNamesATableOfWhatIsShowing() {
        for seed in [3, 11, 2026] as [UInt64] {
            var random = seed
            func next(_ bound: Int) -> Int {
                random = random &* 6364136223846793005 &+ 1442695040888963407
                return Int((random >> 33) % UInt64(bound))
            }
            var nav = Nav()
            for step in 0..<5_000 {
                let shown = rows(nav.location)
                let event: Event
                switch next(16) {
                case 0: event = .open(place: next(3) == 0 ? nil : next(3))
                case 1: event = .go(next(3))
                case 2: event = .overview
                case 3: event = .openPage(next(2) == 0 ? "Keyboards" : "Words", returnTo: nav.place)
                case 4: event = .back
                case 5: event = .land(place: next(3))
                case 6: event = .search
                case 7: event = .ask
                case 8: event = .answered
                case 9: event = .browse
                case 10:
                    guard !shown.tables.isEmpty else { continue }
                    event = .focusList(row: shown.tables[next(shown.tables.count)], entry: 0)
                case 11: event = .moveList(entry: next(3))
                case 12: event = .edit
                case 13:
                    guard shown.count > 0 else { continue }
                    event = .arm(action: next(shown.count))
                case 14: event = .editInline(kind: .routes, key: "r")
                default: event = .search
                }
                switch SettingsModel.transition(from: nav, on: event) {
                case .to(let moved, _): nav = moved
                case .stay, .ignore: break
                case .invalid(let reason): return XCTFail("seed \(seed) step \(step): \(event) invalid: \(reason)")
                }
                let now = rows(nav.location)
                switch nav.focus {
                case .list(let row, _):
                    XCTAssertTrue(now.tables.contains(row), "seed \(seed) step \(step) after \(event): list on row \(row) of \(nav.location)")
                case .armed(let action):
                    XCTAssertLessThan(action, now.count, "seed \(seed) step \(step) after \(event): arm on row \(action) of \(nav.location)")
                case .editing, .inline:
                    XCTAssertNotEqual(nav.location, .overview, "seed \(seed) step \(step)")
                case .browsing, .searching:
                    break
                }
            }
        }
    }
}
