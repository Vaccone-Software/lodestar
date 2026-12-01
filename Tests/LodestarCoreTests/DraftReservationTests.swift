import Foundation
import Stoic
import XCTest
@testable import LodestarCore

/// The word reservation as a definition: what its graph says, and what no
/// walk through it may do.
final class DraftReservationTests: XCTestCase {
    typealias Reservation = Draft.Reservation
    private typealias Graph = StateGraph<Reservation, Reservation.Event>

    private let t0 = Date(timeIntervalSince1970: 1_767_225_600)

    // MARK: - The graph

    /// Explored over two sessions, with rewrites that shrink the page before
    /// the reservation (bounded: each moves it toward the start), one after
    /// it and one into it. Every state is left by `closed`.
    func testTheGraphIsCompleteAndEveryReservationCanBeLetGo() {
        // graph: Reservation
        let page = Array("xyabc")
        let events: [Reservation.Event] = [
            .cutIn(at: 2, now: t0, session: 1), .cutIn(at: 2, now: t0, session: 2),
            .reserve(range: 2..<5, text: "abc", base: page, session: 1),
            .reserve(range: 2..<5, text: "abc", base: page, session: 2),
            .pastEdit(at: 4, now: t0, session: 1),
            .rewrote(0..<1, with: []), .rewrote(9..<9, with: ["z"]), .rewrote(2..<3, with: ["q"]),
            .landed(session: 1), .landed(session: 2),
            .sessionBegan(1), .sessionBegan(2), .closed,
        ]
        let graph = Graph.explore(from: .none, events: events, transition: Reservation.transition)
        XCTAssertTrue(graph.isComplete)
        XCTAssertEqual(graph.invalid.map(\.event), [])
        XCTAssertEqual(graph.deadEnds, [], "every reservation can be let go")
        let declared: [Reservation] = [
            .none,
            .anchor(at: 2, since: t0, session: 1), .anchor(at: 1, since: t0, session: 1),
            .anchor(at: 0, since: t0, session: 2), .anchor(at: 4, since: t0, session: 1),
            .reserved(range: 2..<5, text: "abc", base: page, session: 1),
            .reserved(range: 1..<4, text: "abc", base: Array("yabc"), session: 1),
            .reserved(range: 0..<3, text: "abc", base: Array("abc"), session: 2),
        ]
        XCTAssertEqual(graph.unreachable(of: declared), [])
        // Nothing but `closed`, a session's own final, or a newer session
        // ever takes a reservation back to none.
        for edge in graph.edges where edge.to == .none && edge.from != .none {
            let session = edge.from.session!
            XCTAssertTrue(edge.event == "closed" || edge.event == "landed(session: \(session))"
                          || edge.event.hasPrefix("sessionBegan"), "\(edge.from) --\(edge.event)-->")
        }
    }

    // MARK: - The three bugs, as rules

    /// Two keys over a volatile: the first held an anchor (nothing drawn),
    /// the second reserved the ghost drawn since. One value: the anchor is gone.
    func testAReservationSupersedesAnAnchor() {
        let anchored = Reservation.none.after(.cutIn(at: 0, now: t0, session: 1))
        let reserved = anchored.after(.reserve(range: 2..<7, text: "hello", base: Array("o hellok"), session: 1))
        XCTAssertNil(reserved.anchor(for: 1, now: t0, count: 8))
        XCTAssertEqual(reserved.after(.landed(session: 1)), .none, "its final spends it, and nothing is left behind")
    }

    func testANewSessionNeverConsumesAnOldReservation() {
        let reserved = Reservation.none.after(.reserve(range: 0..<3, text: "abc", base: Array("abc"), session: 1))
        XCTAssertNil(reserved.reserved(for: 2), "session 2's final is not the one these words await")
        XCTAssertEqual(reserved.after(.landed(session: 2)), reserved)
        XCTAssertEqual(reserved.after(.sessionBegan(2)), .none)
        XCTAssertEqual(reserved.after(.sessionBegan(1)), reserved, "its own session's start is not a newer one")
    }

    func testARewriteBeforeTheReservedWordsMovesThem() {
        let page = Array("Ship the bill. and mor")
        let reserved = Reservation.reserved(range: 15..<22, text: "and mor", base: page, session: 1)
        let moved = reserved.after(.rewrote(0..<14, with: Array("Ship the build.")))
        guard case .reserved(let range, let text, let base, _) = moved else { return XCTFail("\(moved)") }
        XCTAssertEqual(range, 16..<23)
        XCTAssertEqual(text, "and mor")
        XCTAssertEqual(String(base), "Ship the build. and mor", "the pass's rewrite is not the hand's edit")
        XCTAssertEqual(reserved.after(.rewrote(22..<22, with: ["x"])), reserved, "after it, nothing moves")
    }

    func testAnAnchorMovesWithARewriteAndIsForgottenWhenStale() {
        let anchored = Reservation.anchor(at: 10, since: t0, session: 3)
        XCTAssertEqual(anchored.after(.rewrote(0..<4, with: Array("ab"))), .anchor(at: 8, since: t0, session: 3))
        XCTAssertEqual(anchored.after(.rewrote(8..<12, with: Array("ab"))), .anchor(at: 10, since: t0, session: 3),
                       "a place inside the rewritten words is where they now end")
        XCTAssertEqual(anchored.anchor(for: 3, now: t0.addingTimeInterval(Reservation.anchorSeconds), count: 10), 10)
        XCTAssertNil(anchored.anchor(for: 3, now: t0.addingTimeInterval(Reservation.anchorSeconds + 0.1), count: 10))
        XCTAssertNil(anchored.anchor(for: 3, now: t0, count: 9), "past the page's end")
        XCTAssertNil(anchored.anchor(for: 4, now: t0, count: 10), "another session's")
    }

    // MARK: - Walks

    /// Random walks of what a draft does: sessions begin, the hand cuts in,
    /// ghosts are reserved, passes rewrite the page around the reserved
    /// words, finals land (a stale session's too), the draft closes. After
    /// every step: a reservation never outlives its session, its range lies
    /// inside the page and reads its text, and its end is found again where
    /// it stands (only the hand's edits may move it).
    func testAReservationNeverOutlivesItsSessionAndAlwaysCoversItsText() {
        for seed in [1, 7, 42, 1_234, 99_991] as [UInt64] {
            var random = SeededRandom(seed)
            var page: [Character] = Array("one two three")
            var session = 1
            var state = Reservation.none
            let letters = Array("abcdefgh ")
            func word() -> [Character] { (0..<random.below(6)).map { _ in letters[random.below(letters.count)] } }
            for step in 0..<4_000 {
                let now = t0.addingTimeInterval(Double(step))
                let event: Reservation.Event
                switch random.below(9) {
                case 0:
                    session += 1
                    event = .sessionBegan(session)
                case 1:
                    event = .cutIn(at: random.below(page.count + 1), now: now, session: session)
                case 2:
                    let lower = random.below(page.count + 1)
                    let upper = lower + random.below(page.count - lower + 1)
                    event = .reserve(range: lower..<upper, text: String(page[lower..<upper]), base: page, session: session)
                case 3, 4:
                    // A pass, never into the reserved words: before or after them.
                    let span: Range<Int>
                    if case .reserved(let range, _, _, _) = state {
                        if random.below(2) == 0 {
                            let lower = random.below(range.lowerBound + 1)
                            span = lower..<(lower + random.below(range.lowerBound - lower + 1))
                        } else {
                            let lower = range.upperBound + random.below(page.count - range.upperBound + 1)
                            span = lower..<(lower + random.below(page.count - lower + 1))
                        }
                    } else {
                        let lower = random.below(page.count + 1)
                        span = lower..<(lower + random.below(page.count - lower + 1))
                    }
                    let replacement = word()
                    page.replaceSubrange(span, with: replacement)
                    event = .rewrote(span, with: replacement)
                case 5:
                    event = .landed(session: session)
                case 6:
                    event = .landed(session: session - 1)
                case 7:
                    event = .pastEdit(at: random.below(page.count + 1), now: now, session: session)
                default:
                    if random.below(4) == 0 {
                        session += 1
                        event = .closed
                    } else {
                        event = .sessionBegan(session)
                    }
                }
                let before = state
                state = state.after(event)
                if case .landed(let other) = event, other != before.session {
                    XCTAssertEqual(state, before, "seed \(seed) step \(step): another session's final spent it")
                }
                if case .closed = event { state = state.after(.sessionBegan(session)) }
                if let mine = state.session {
                    XCTAssertEqual(mine, session, "seed \(seed) step \(step): \(state) outlived its session")
                }
                switch state {
                case .none: break
                case .anchor(let at, _, _):
                    XCTAssertLessThanOrEqual(at, page.count, "seed \(seed) step \(step)")
                case .reserved(let range, let text, let base, _):
                    XCTAssertLessThanOrEqual(range.upperBound, page.count, "seed \(seed) step \(step)")
                    guard range.upperBound <= page.count else { return }
                    XCTAssertEqual(String(page[range]), text, "seed \(seed) step \(step): the range lost its words")
                    XCTAssertEqual(Draft.Reserved.end(of: range, was: base, now: page), range.upperBound,
                                   "seed \(seed) step \(step): a pass counted as the hand's edit")
                }
            }
        }
    }
}
