import Foundation
import Stoic
import XCTest
@testable import LodestarCore

/// The draft's lifecycle as a definition: what its graph says, and what no
/// walk through it may do.
final class DraftLifecycleTests: XCTestCase {
    typealias Life = Draft.Lifecycle
    private typealias Graph = StateGraph<Life.State, Life.Event>

    private func events(_ draft: Int) -> [Life.Event] {
        [.opened(.speak, draft: draft), .opened(.edit, draft: draft), .opened(.clip, draft: draft),
         .commit(draft: draft), .end(draft: draft),
         .stopped(draft: draft), .earsHeard(draft: draft), .intentAnswered(draft: draft),
         .probed(nil, draft: draft), .probed(.noFocus, draft: draft), .landNow(draft: draft), .closed,
         .restart(session: 5, evenMuted: false), .restart(session: 5, evenMuted: true), .restarted(session: 5),
         .restarted(session: 4)]
    }

    // MARK: - The graph

    func testEveryStateIsReachedAndEveryWaitHasAnEnd() {
        let all = events(0) + [.commit(draft: 1), .end(draft: 1), .stopped(draft: 1),
                               .earsHeard(draft: 1), .landNow(draft: 1), .probed(nil, draft: 1)]
        let graph = Graph.explore(from: .closed, events: all, transition: Life.transition)
        XCTAssertTrue(graph.isComplete)
        XCTAssertEqual(graph.invalid.map(\.event), [])
        XCTAssertEqual(graph.deadEnds, [])
        let doors: [Draft.Door] = [.speak, .edit, .clip]
        let mics: [Life.Mic] = [.idle, .restarting(session: 5, evenMuted: false), .restarting(session: 5, evenMuted: true)]
        let declared: [Life.State] = [.closed] + doors.flatMap { door in mics.map { .open(door, draft: 0, mic: $0) } }
            + Life.Stage.allCases.map { .landing($0, draft: 0) }
        XCTAssertEqual(graph.unreachable(of: declared), [])
        XCTAssertEqual(Set(graph.states), Set(declared), "nothing beyond the declared states")
        // Every stage but the last waits a stated time, and its own timeout moves it on.
        for stage in Life.Stage.allCases where stage != .closing {
            let state = Life.State.landing(stage, draft: 0)
            let timed = graph.edges.filter { $0.to == state && $0.timeout != nil }
            XCTAssertFalse(timed.isEmpty, "\(stage) is entered with a wait")
            let byTimeout = graph.edges.filter { $0.from == state && $0.event == "\(Life.Event.timedOut(stage, draft: 0))" }
            XCTAssertEqual(byTimeout.count, 1, "\(stage)'s wait moves it on")
            XCTAssertNotEqual(byTimeout.first?.to, state)
        }
        // The last stage waits for nothing but the panel closing, at once.
        XCTAssertEqual(graph.edges.filter { $0.from == .landing(.closing, draft: 0) }.map(\.to), [.closed])
        // A restart waits for its stop a stated time, and ⏎ or esc meanwhile
        // land the draft rather than wait behind it.
        for door in doors {
            let restarting = Life.State.open(door, draft: 0, mic: .restarting(session: 5, evenMuted: false))
            XCTAssertTrue(graph.edges.contains { $0.to == restarting && $0.timeout != nil }, "\(door)")
            XCTAssertTrue(graph.edges.contains { $0.from == restarting && $0.event == "restarted(session: 5)"
                && $0.to == .open(door, draft: 0, mic: .idle) })
            XCTAssertFalse(graph.edges.contains { $0.from == restarting && $0.event == "restarted(session: 4)" },
                           "another session's stop is not this one's")
            XCTAssertTrue(graph.edges.contains { $0.from == restarting && $0.to == .landing(.stopping, draft: 0) })
            XCTAssertTrue(graph.edges.contains { $0.from == restarting && $0.to == .landing(.closing, draft: 0) })
        }
        // Answers for another draft never move a landing.
        for edge in graph.edges where edge.event.contains("draft: 1") {
            XCTFail("\(edge.from) --\(edge.event)--> \(edge.to)")
        }
    }

    func testTheWaitsAreTheOnesTheDraftAlwaysHad() {
        XCTAssertEqual(Life.seconds(of: .stopping), 2.0)
        XCTAssertEqual(Life.seconds(of: .ears), 1.0)
        XCTAssertEqual(Life.seconds(of: .intent), 0.6)
        XCTAssertEqual(Life.seconds(of: .probing), 0.5)
        XCTAssertNil(Life.seconds(of: .closing))
        guard case .to(_, let timeout) = Life.transition(from: .open(.speak, draft: 0, mic: .idle),
                                                         on: .restart(session: 1, evenMuted: false)) else {
            return XCTFail("a restart moves the mic")
        }
        XCTAssertEqual(timeout?.after, .seconds(2), "a restart waits for its stop as long as ⏎ does")
        XCTAssertEqual(timeout?.event, .restarted(session: 1))
    }

    // MARK: - Walks

    /// Random walks of keys, callbacks and timers, each callback sometimes
    /// for the draft before, each armed wait sometimes running out. After
    /// every step: a landing is always this draft's, a draft lands at most
    /// once, and while landing or restarting a wait is always armed until the
    /// last stage.
    func testADraftLandsOnceAndNeverWaitsWithoutABound() {
        for seed in [3, 17, 256, 8_191, 65_537] as [UInt64] {
            var random = SeededRandom(seed)
            var state = Life.State.closed
            var armed: Life.Event?
            var draft = 0
            var landings: [Int: Int] = [:]
            for step in 0..<5_000 {
                let event: Life.Event
                if let due = armed, random.below(4) == 0 {
                    event = due
                } else {
                    let pool = events(draft) + events(max(0, draft - 1)).filter {
                        if case .opened = $0 { return false }
                        if case .closed = $0 { return false }
                        return true
                    }
                    event = pool[random.below(pool.count)]
                }
                switch Life.transition(from: state, on: event) {
                case .to(let next, let timeout):
                    armed = timeout?.event
                    if case .landing(.closing, let mine) = next, state != next { landings[mine, default: 0] += 1 }
                    if next == .closed, state != .closed { draft += 1 }
                    state = next
                case .stay, .ignore:
                    break
                case .invalid(let reason):
                    XCTFail("seed \(seed) step \(step): \(reason)")
                }
                if case .open(_, let mine, _) = state { XCTAssertEqual(mine, draft) }
                if case .landing(let stage, let mine) = state {
                    XCTAssertEqual(mine, draft, "seed \(seed) step \(step): a landing for another draft")
                    XCTAssertEqual(armed == nil, stage == .closing, "seed \(seed) step \(step): \(stage) waits unbounded")
                } else if case .open(_, _, .restarting) = state {
                    XCTAssertNotNil(armed, "seed \(seed) step \(step): a restart waits unbounded")
                } else {
                    armed = nil
                }
                XCTAssertLessThanOrEqual(landings[draft, default: 0], 1, "seed \(seed) step \(step): landed twice")
            }
        }
    }
}
