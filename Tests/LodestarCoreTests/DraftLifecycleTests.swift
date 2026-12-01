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
        // graph: Lifecycle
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
        XCTAssertEqual(timeout?.after, Life.duration(Life.stopSeconds), "a restart waits for its stop as long as ⏎ does")
        XCTAssertEqual(timeout?.event, .restarted(session: 1))
    }

    // MARK: - Walks

    /// What a timeout or a callback could deliver: every kind of answer and
    /// every stage's timeout, stamped for this draft, the one before or the
    /// one after.
    private func anyEvent(_ random: inout SeededRandom, draft: Int) -> Life.Event {
        let stamp = draft - 1 + random.below(3)
        let stage = Life.Stage.allCases[random.below(Life.Stage.allCases.count)]
        switch random.below(14) {
        case 0: return .opened([.speak, .edit, .clip][random.below(3)], draft: draft)
        case 1, 2: return .commit(draft: stamp)
        case 3: return .end(draft: stamp)
        case 4: return .stopped(draft: stamp)
        case 5: return .earsHeard(draft: stamp)
        case 6: return .intentAnswered(draft: stamp)
        case 7: return .probed(random.below(2) == 0 ? nil : .unknown, draft: stamp)
        case 8: return .landNow(draft: stamp)
        case 9, 10: return .timedOut(stage, draft: stamp)
        case 11: return .restart(session: 5 + random.below(2), evenMuted: random.below(2) == 0)
        case 12: return .restarted(session: 5 + random.below(2))
        default: return .closed
        }
    }

    /// The draft an event is stamped for, if any.
    private func stamp(of event: Life.Event) -> Int? {
        switch event {
        case .opened(_, let draft), .commit(let draft), .end(let draft), .stopped(let draft), .earsHeard(let draft),
             .intentAnswered(let draft), .probed(_, let draft), .landNow(let draft), .timedOut(_, let draft):
            return draft
        case .restart, .restarted, .closed:
            return nil
        }
    }

    /// The stages an answer or a timeout is for.
    private func stages(of event: Life.Event) -> Set<Life.Stage> {
        switch event {
        case .stopped: [.stopping]
        case .earsHeard: [.ears]
        case .intentAnswered: [.intent]
        case .probed: [.probing]
        case .landNow: [.stopping, .ears, .intent]
        case .timedOut(let stage, _): [stage]
        default: []
        }
    }

    /// Random walks of keys, callbacks and timers, the callbacks and timers
    /// stamped for the wrong draft or meant for another stage as often as
    /// not, each armed wait sometimes running out. After every step:
    /// - an answer or a timeout for another draft or another stage never
    ///   moves a landing, and nothing but `closed` moves the last stage;
    /// - a draft lands at most once, and its number never goes backwards;
    /// - with no event but its own waits running out, a landing reaches its
    ///   last stage within the sum of the stages' bounds, and a restart
    ///   ends within the stop's bound.
    func testADraftLandsOnceAndNeverWaitsWithoutABound() {
        let budget = Life.duration(Life.stopSeconds + Life.earSeconds + Life.intentSeconds + Life.probeSeconds)
        for seed in [3, 17, 256, 8_191, 65_537] as [UInt64] {
            var random = SeededRandom(seed)
            var state = Life.State.closed
            var armed: StateTimeout<Life.Event>?
            var draft = 0
            var highest = 0
            var landings: [Int: Int] = [:]
            for step in 0..<6_000 {
                let event: Life.Event
                if let due = armed, random.below(3) == 0 { event = due.event } else { event = anyEvent(&random, draft: draft) }
                let before = state
                switch Life.transition(from: state, on: event) {
                case .to(let next, let timeout):
                    armed = timeout
                    state = next
                case .stay, .ignore:
                    break
                case .invalid(let reason):
                    XCTFail("seed \(seed) step \(step): \(reason)")
                }
                let at = "seed \(seed) step \(step): \(before) --\(event)-->"
                if case .open(_, let mine, _) = before, let stamped = stamp(of: event), stamped != mine {
                    XCTAssertEqual(state, before, "\(at) another draft's ending moved an open draft")
                }
                if case .landing(let stage, let mine) = before, event != .closed {
                    if let stamped = stamp(of: event), stamped != mine {
                        XCTAssertEqual(state, before, "\(at) another draft's answer moved a landing")
                    }
                    if !stages(of: event).contains(stage) {
                        XCTAssertEqual(state, before, "\(at) an answer for another stage moved a landing")
                    }
                }
                if case .landing(.closing, let mine) = state, before != state { landings[mine, default: 0] += 1 }
                if state == .closed, before != .closed { draft += 1 }
                switch state {
                case .open(_, let mine, _), .landing(_, let mine):
                    XCTAssertGreaterThanOrEqual(mine, highest, "\(at) a draft number went backwards")
                    XCTAssertEqual(mine, draft, at)
                    highest = mine
                case .closed:
                    armed = nil
                }
                XCTAssertLessThanOrEqual(landings[draft, default: 0], 1, "\(at) landed twice")

                // Left alone, the waits alone carry the landing to its end.
                var alone = state
                var waits = armed
                var spent = Duration.zero
                while let wait = waits, case .to(let next, let timeout) = Life.transition(from: alone, on: wait.event) {
                    spent += wait.after
                    alone = next
                    waits = timeout
                }
                switch alone {
                case .landing(let stage, _):
                    XCTAssertEqual(stage, .closing, "\(at) a landing waits for ever at \(stage)")
                    XCTAssertLessThanOrEqual(spent, budget, at)
                case .open(_, _, let mic):
                    XCTAssertEqual(mic, .idle, "\(at) a restart waits for ever")
                    XCTAssertLessThanOrEqual(spent, Life.duration(Life.stopSeconds), at)
                case .closed:
                    break
                }
            }
        }
    }
}
