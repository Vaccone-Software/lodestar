import Foundation
@testable import LodestarLanguage
@testable import LodestarText
import Stoic
import XCTest

final class DraftLifecycleTests: XCTestCase {
    typealias Life = Draft.Lifecycle
    typealias Mic = Life.Mic
    typealias Take = Life.Take
    private typealias Graph = StateGraph<Life.State, Life.Event>

    private func events(_ draft: Int) -> [Life.Event] {
        [.opened(.speak, draft: draft), .opened(.edit, draft: draft), .opened(.clip, draft: draft),
         .commit(draft: draft), .end(draft: draft),
         .stopped(draft: draft), .earsHeard(draft: draft), .intentAnswered(draft: draft),
         .probed(nil, draft: draft), .probed(.noFocus, draft: draft), .landNow(draft: draft), .closed]
    }

    private func micEvents(_ sessions: [Int]) -> [Life.Event] {
        sessions.flatMap { session -> [Life.Event] in
            [.asked(session: session), .alive(session: session), .delivered(session: session),
             .unanswered(session: session), .unheard(session: session), .retryDue(session: session),
             .restart(session: session, evenMuted: false), .restart(session: session, evenMuted: true),
             .restarted(session: session)]
                + Life.Said.allCases.map { .said($0, session: session) }
        }
    }

    private func mic(of state: Life.State) -> Mic? {
        switch state {
        case let .open(_, _, mic), let .landing(_, _, mic): mic
        case .closed: nil
        }
    }

    private func wait(of state: Life.State) -> StateTimeout<Life.Event>? {
        switch state {
        case .closed: nil
        case let .open(_, _, mic): Life.wait(of: mic)
        case let .landing(stage, draft, _):
            Life.seconds(of: stage).map { StateTimeout(after: Life.duration($0), send: .timedOut(stage, draft: draft)) }
        }
    }

    private var micBound: Duration {
        Life.duration(Life.listenSeconds + Life.retrySeconds.max()!)
    }

    private var landingBound: Duration {
        Life.duration(Life.stopSeconds + Life.earSeconds + Life.intentSeconds + Life.probeSeconds)
    }

    private func alone(from state: Life.State) -> (rest: Life.State, spent: Duration)? {
        var state = state
        var spent = Duration.zero
        for _ in 0 ..< 16 {
            guard let wait = wait(of: state) else { return (state, spent) }
            guard case let .to(next, _) = Life.transition(from: state, on: wait.event) else { return nil }
            spent += wait.after
            state = next
        }
        return nil
    }

    private func ignored(_ transition: Transition<Life.State, Life.Event>) -> Bool {
        if case .ignore = transition {
            return true
        }
        return false
    }

    private func isFailure(_ event: Life.Event) -> Bool {
        if case let .said(said, _) = event {
            return said == .failed || said == .wedged || said == .refused
        }
        return false
    }

    func testEveryStateIsReachedAndEveryWaitHasAnEnd() {
        // graph: Lifecycle
        let all = events(0) + [.commit(draft: 1), .end(draft: 1), .stopped(draft: 1),
                               .earsHeard(draft: 1), .landNow(draft: 1), .probed(nil, draft: 1)]
            + micEvents([5, 6])
        let graph = Graph.explore(from: .closed, events: all, maximumStates: 400_000, transition: Life.transition)
        XCTAssertTrue(graph.isComplete)
        XCTAssertEqual(graph.invalid.map(\.event), [])
        XCTAssertEqual(graph.deadEnds, [])

        let doors: [Draft.Door] = [.speak, .edit, .clip]
        let fresh = Take(session: 5)
        let spoken = Take(session: 5, heard: true, owes: true, listened: true)
        let mics: [Mic] = [
            .off(last: nil, attempt: 0), .off(last: spoken, attempt: 0), .off(last: fresh, attempt: 1),
            .asking(fresh, attempt: 0), .asking(fresh, attempt: 2), .asking(Take(session: 5, heard: true, owes: true), attempt: 0),
            .stalled(fresh, attempt: 0), .stalled(spoken, attempt: 1),
            .listening(Take(session: 5, owes: true, listened: true)), .listening(spoken),
            .listening(Take(session: 5, owes: true, listened: true, silent: true)),
            .failed(Take(session: 5, owes: true, listened: true, silent: true), attempt: 1),
            .failed(fresh, attempt: 1), .failed(spoken, attempt: 1), .failed(fresh, attempt: Life.retrySeconds.count),
            .wedged(fresh, attempt: 0), .wedged(spoken, attempt: 2),
            .resting(fresh, attempt: 1),
            .restarting(spoken, evenMuted: false, attempt: 0), .restarting(fresh, evenMuted: true, attempt: 3),
        ]
        let declared: [Life.State] = [.closed] + doors.flatMap { door in mics.map { .open(door, draft: 0, mic: $0) } }
            + Life.Stage.allCases.flatMap { stage in mics.map { .landing(stage, draft: 0, mic: $0) } }
        XCTAssertEqual(graph.unreachable(of: declared), [])

        for state in graph.states {
            guard let mic = mic(of: state) else { continue }
            XCTAssertTrue((0 ... Life.retrySeconds.count).contains(mic.attempt), "\(state)")
            switch mic {
            case let .failed(_, attempt), let .resting(_, attempt): XCTAssertGreaterThan(attempt, 0, "\(state)")
            case let .listening(take): XCTAssertTrue(take.listened && take.owes, "\(state)")
            default: break
            }
            if let take = mic.take, take.heard || take.listened {
                XCTAssertTrue(take.owes, "\(state)")
            }
            if let take = mic.take, take.silent {
                XCTAssertTrue(take.listened && !take.heard, "\(state)")
            }
        }

        for edge in graph.edges {
            XCTAssertEqual(edge.timeout, wait(of: edge.to)?.after, "\(edge.from) --\(edge.event)--> \(edge.to)")
        }
        for state in graph.states {
            for event in all {
                guard case let .to(next, _) = Life.transition(from: state, on: event) else { continue }
                let at = "\(state) --\(event)--> \(next)"
                guard Life.keepsWait(from: state, to: next, on: event) else {
                    if case let .open(_, _, was) = state, case let .open(_, _, now) = next,
                       Life.wait(of: was) != nil, Life.wait(of: now) != nil
                    {
                        switch event {
                        case .alive, .delivered: XCTFail("\(at) puts its wait off")
                        default: break
                        }
                    }
                    continue
                }
                XCTAssertEqual(wait(of: state)?.event, wait(of: next)?.event, at)
                XCTAssertEqual(wait(of: state)?.after, wait(of: next)?.after, at)
            }
        }
        for state in graph.states {
            guard let wait = wait(of: state) else { continue }
            guard case let .to(next, _) = Life.transition(from: state, on: wait.event) else {
                XCTFail("\(state): its wait \(wait.event) does not move it"); continue
            }
            XCTAssertNotEqual(next, state, "\(state)")
        }
        for state in graph.states {
            guard let (rest, spent) = alone(from: state) else { XCTFail("\(state): its waits never end"); continue }
            switch rest {
            case let .landing(stage, _, _):
                XCTAssertEqual(stage, .closing, "\(state)")
                XCTAssertLessThanOrEqual(spent, landingBound, "\(state)")
            case let .open(_, _, mic):
                XCTAssertNil(Life.wait(of: mic), "\(state)")
                XCTAssertLessThanOrEqual(spent, micBound, "\(state)")
            case .closed:
                break
            }
        }

        for state in graph.states {
            for event in all {
                guard case let .to(next, _) = Life.transition(from: state, on: event) else { continue }
                let at = "\(state) --\(event)--> \(next)"
                if case .commit(1) = event {
                    XCTFail(at)
                }
                if case .end(1) = event {
                    XCTFail(at)
                }
                if case .stopped(1) = event {
                    XCTFail(at)
                }
                if case .landNow(1) = event {
                    XCTFail(at)
                }
                if case .landing(.closing, _, _) = state {
                    XCTAssertEqual(next, .closed, "the last stage waits for nothing but the panel")
                }
                if case let .landing(_, _, before) = state, case let .landing(_, _, after) = next {
                    XCTAssertEqual(before, after, at)
                }
                guard case let .open(_, _, before) = state, case let .open(_, _, after) = next,
                      let sent = Life.sessionOf(event) else { continue }
                if case .asked = event {
                    XCTAssertFalse(before.started, at)
                    if case .restarting = before {
                        XCTFail(at)
                    }
                } else {
                    XCTAssertEqual(sent, before.take?.session, at)
                }
                if isFailure(event), case .listening = after {
                    XCTFail(at)
                }
            }
        }

        for door in doors {
            let mic = Mic.restarting(spoken, evenMuted: false, attempt: 0)
            let restarting = Life.State.open(door, draft: 0, mic: mic)
            XCTAssertTrue(graph.edges.contains { $0.to == restarting && $0.timeout == Life.duration(Life.stopSeconds) })
            XCTAssertTrue(graph.edges.contains { $0.from == restarting && $0.event == "restarted(session: 5)"
                    && $0.to == .open(door, draft: 0, mic: .off(last: spoken, attempt: 0))
            })
            XCTAssertFalse(graph.edges.contains { $0.from == restarting && $0.event == "restarted(session: 6)" })
            XCTAssertTrue(graph.edges.contains { $0.from == restarting && $0.to == .landing(.stopping, draft: 0, mic: mic) })
            XCTAssertTrue(graph.edges.contains { $0.from == restarting && $0.to == .landing(.closing, draft: 0, mic: mic) })
        }
    }

    func testTheWaitsAreTheOnesTheDraftAlwaysHad() {
        XCTAssertEqual(Life.seconds(of: .stopping), 2.0)
        XCTAssertEqual(Life.seconds(of: .ears), 1.0)
        XCTAssertEqual(Life.seconds(of: .intent), 0.6)
        XCTAssertEqual(Life.seconds(of: .probing), 0.5)
        XCTAssertNil(Life.seconds(of: .closing))
        XCTAssertEqual(Life.listenSeconds, 13)
        XCTAssertEqual(Life.silenceSeconds, 3)
        let listening = Take(session: 1, owes: true, listened: true)
        XCTAssertEqual(Life.wait(of: .listening(listening))?.after, .seconds(3))
        XCTAssertEqual(Life.wait(of: .listening(listening))?.event, .unheard(session: 1))
        XCTAssertEqual(Life.retrySeconds, [1, 2, 4, 5])
        let take = Take(session: 1)
        guard case let .to(_, timeout) = Life.transition(from: .open(.speak, draft: 0, mic: .asking(take, attempt: 0)),
                                                         on: .restart(session: 1, evenMuted: false))
        else {
            return XCTFail("a restart moves the mic")
        }
        XCTAssertEqual(timeout?.after, Life.duration(Life.stopSeconds), "a restart waits for its stop as long as ⏎ does")
        XCTAssertEqual(timeout?.event, .restarted(session: 1))
        XCTAssertEqual(Life.wait(of: .asking(take, attempt: 3))?.after, Life.duration(Life.listenSeconds))
        XCTAssertEqual(Life.wait(of: .asking(take, attempt: 3))?.event, .unanswered(session: 1))
    }

    func testTheRetryScheduleIsTheOneTheDraftAlwaysHad() {
        var state = Life.State.open(.speak, draft: 0, mic: .off(last: nil, attempt: 0))
        var session = 0
        func send(_ event: Life.Event) -> StateTimeout<Life.Event>? {
            guard case let .to(next, timeout) = Life.transition(from: state, on: event) else {
                XCTFail("\(state) ignored \(event)"); return nil
            }
            state = next
            return timeout
        }
        func failOnce() -> Duration? {
            session += 1
            _ = send(.asked(session: session))
            guard let wait = send(.said(.failed, session: session)) else { return nil }
            XCTAssertEqual(wait.event, .retryDue(session: session))
            _ = send(wait.event)
            _ = send(.restart(session: session, evenMuted: false))
            _ = send(.restarted(session: session))
            return wait.after
        }
        XCTAssertEqual((0 ..< 7).compactMap { _ in failOnce() }, [1, 2, 4, 5, 5, 5, 5].map { Duration.seconds($0) })
        session += 1
        _ = send(.asked(session: session))
        _ = send(.said(.listening, session: session))
        XCTAssertEqual(send(.said(.failed, session: session))?.after, .seconds(1), "listening starts the schedule over")
        session += 1
        state = .open(.speak, draft: 0, mic: .off(last: nil, attempt: 2))
        _ = send(.asked(session: session))
        XCTAssertEqual(send(.unanswered(session: session))?.after, .seconds(4))
    }

    func testMarksOnATakeKeepTheWaitRunning() {
        let asking = Life.State.open(.speak, draft: 0, mic: .asking(Take(session: 1), attempt: 0))
        let failed = Life.State.open(.speak, draft: 0, mic: .failed(Take(session: 1), attempt: 1))
        for state in [asking, failed] {
            for event in [Life.Event.alive(session: 1), .delivered(session: 1)] {
                guard case let .to(next, _) = Life.transition(from: state, on: event) else {
                    XCTFail("\(state) --\(event)--> marks the take"); continue
                }
                XCTAssertTrue(Life.keepsWait(from: state, to: next, on: event), "\(state) --\(event)-->")
            }
        }
        let listening = Life.State.open(.speak, draft: 0, mic: .listening(Take(session: 1, owes: true, listened: true)))
        guard case let .to(again, timeout) = Life.transition(from: listening, on: .said(.listening, session: 1)) else {
            return XCTFail("a new input listening starts the silence wait over")
        }
        XCTAssertEqual(again, listening)
        XCTAssertEqual(timeout?.after, Life.duration(Life.silenceSeconds))
        XCTAssertFalse(Life.keepsWait(from: listening, to: again, on: .said(.listening, session: 1)))
    }

    func testASecondFailureLeavesTheRetryAsItWas() {
        let failed = Life.State.open(.speak, draft: 0, mic: .failed(Take(session: 1), attempt: 1))
        XCTAssertTrue(ignored(Life.transition(from: failed, on: .said(.failed, session: 1))))
    }

    func testASessionLetGoIsNotListenedTo() {
        let take = Take(session: 1, heard: false, owes: true, listened: true)
        let mics: [Mic] = [.restarting(take, evenMuted: false, attempt: 0), .restarting(take, evenMuted: true, attempt: 2),
                           .resting(Take(session: 1), attempt: 1), .off(last: take, attempt: 1)]
        for mic in mics {
            let state = Life.State.open(.speak, draft: 0, mic: mic)
            for event in Life.Said.allCases.map({ Life.Event.said($0, session: 1) })
                + [.alive(session: 1), .delivered(session: 1), .unanswered(session: 1), .unheard(session: 1)]
            {
                XCTAssertTrue(ignored(Life.transition(from: state, on: event)), "\(mic) --\(event)-->")
            }
        }
    }

    private func anyEvent(_ random: inout SeededRandom, draft: Int, session: Int) -> Life.Event {
        let stamp = draft - 1 + random.below(3)
        let near = random.below(2) == 0 ? session : session - 1 + 2 * random.below(2)
        let stage = Life.Stage.allCases[random.below(Life.Stage.allCases.count)]
        switch random.below(40) {
        case 0: return .opened([.speak, .edit, .clip][random.below(3)], draft: draft)
        case 1: return .commit(draft: stamp)
        case 2: return .end(draft: stamp)
        case 3: return .stopped(draft: stamp)
        case 4: return .earsHeard(draft: stamp)
        case 5: return .intentAnswered(draft: stamp)
        case 6: return .probed(random.below(2) == 0 ? nil : .unknown, draft: stamp)
        case 7: return .landNow(draft: stamp)
        case 8: return .timedOut(stage, draft: stamp)
        case 9: return .closed
        case 10, 11: return .restart(session: near, evenMuted: random.below(2) == 0)
        case 12, 13: return .restarted(session: near)
        case 14, 15, 16: return .asked(session: session + 1)
        case 17, 18, 19, 20, 21, 22:
            return .said(Life.Said.allCases[random.below(Life.Said.allCases.count)], session: near)
        case 23, 24: return .alive(session: near)
        case 25, 26: return .delivered(session: near)
        case 27: return .unanswered(session: near)
        case 28: return .unheard(session: near)
        case 29, 30: return .retryDue(session: near)
        default: return .said(random.below(2) == 0 ? .listening : .failed, session: near)
        }
    }

    private func stamp(of event: Life.Event) -> Int? {
        switch event {
        case let .opened(_, draft), let .commit(draft), let .end(draft), let .stopped(draft), let .earsHeard(draft),
             let .intentAnswered(draft), let .probed(_, draft), let .landNow(draft), let .timedOut(_, draft):
            draft
        default:
            nil
        }
    }

    private func stages(of event: Life.Event) -> Set<Life.Stage> {
        switch event {
        case .stopped: [.stopping]
        case .earsHeard: [.ears]
        case .intentAnswered: [.intent]
        case .probed: [.probing]
        case .landNow: [.stopping, .ears, .intent]
        case let .timedOut(stage, _): [stage]
        default: []
        }
    }

    func testADraftLandsOnceAndNeverWaitsWithoutABound() {
        for seed in [3, 17, 256, 8191, 65537] as [UInt64] {
            var random = SeededRandom(seed)
            var state = Life.State.closed
            var armed: StateTimeout<Life.Event>?
            var draft = 0
            var session = 0
            var highest = 0
            var landings: [Int: Int] = [:]
            var failures = 0
            for step in 0 ..< 8000 {
                let event: Life.Event = if case .landing(.closing, _, _) = state {
                    .closed
                } else if let due = armed, random.below(3) == 0 {
                    due.event
                } else {
                    anyEvent(&random, draft: draft, session: session)
                }
                let before = state
                switch Life.transition(from: state, on: event) {
                case let .to(next, timeout):
                    XCTAssertEqual(timeout?.after, wait(of: next)?.after, "seed \(seed) step \(step)")
                    if !Life.keepsWait(from: state, to: next, on: event) {
                        armed = timeout
                    }
                    state = next
                case .stay, .ignore:
                    break
                case let .invalid(reason):
                    XCTFail("seed \(seed) step \(step): \(reason)")
                }
                let at = "seed \(seed) step \(step): \(before) --\(event)-->"
                if case let .asked(asked) = event, state != before {
                    session = asked
                }
                if case let .open(_, mine, was) = before, event != .closed {
                    if let stamped = stamp(of: event), stamped != mine {
                        XCTAssertEqual(state, before, "\(at) another draft's ending moved an open draft")
                    }
                    if case let .open(_, _, now) = state {
                        if let sent = Life.sessionOf(event), sent != was.take?.session, event != .asked(session: sent) {
                            XCTAssertEqual(now, was, "\(at) another session's event moved the mic")
                        }
                        if isFailure(event), Life.sessionOf(event) == was.take?.session, was.started {
                            failures += 1
                            if case .listening = now {
                                XCTFail("\(at) a session that failed is listening")
                            }
                        }
                        if case let .alive(sent) = event, sent == was.take?.session, was.started {
                            XCTAssertEqual(now.take?.silent, false, "\(at) a session that heard a signal is said silent")
                        }
                        if let old = was.take, let new = now.take, old.session == new.session {
                            XCTAssertFalse(old.heard && !new.heard, at)
                            XCTAssertFalse(old.owes && !new.owes, at)
                            XCTAssertFalse(old.listened && !new.listened, at)
                        }
                    }
                }
                if case let .landing(stage, mine, was) = before, event != .closed {
                    if let stamped = stamp(of: event), stamped != mine {
                        XCTAssertEqual(state, before, "\(at) another draft's answer moved a landing")
                    }
                    if !stages(of: event).contains(stage) {
                        XCTAssertEqual(state, before, "\(at) an answer for another stage moved a landing")
                    }
                    XCTAssertEqual(mic(of: state), was, "\(at) a landing's mic moved")
                }
                if case let .landing(.closing, mine, _) = state, before != state {
                    landings[mine, default: 0] += 1
                }
                if state == .closed, before != .closed {
                    draft += 1
                }
                switch state {
                case let .open(_, mine, _), let .landing(_, mine, _):
                    XCTAssertGreaterThanOrEqual(mine, highest, "\(at) a draft number went backwards")
                    XCTAssertEqual(mine, draft, at)
                    highest = mine
                case .closed:
                    armed = nil
                }
                XCTAssertLessThanOrEqual(landings[draft, default: 0], 1, "\(at) landed twice")

                var alone = state
                var waits = armed
                var spent = Duration.zero
                while let wait = waits, case let .to(next, timeout) = Life.transition(from: alone, on: wait.event) {
                    spent += wait.after
                    alone = next
                    waits = timeout
                }
                switch alone {
                case let .landing(stage, _, _):
                    XCTAssertEqual(stage, .closing, "\(at) a landing waits for ever at \(stage)")
                    XCTAssertLessThanOrEqual(spent, landingBound, at)
                case let .open(_, _, mic):
                    switch mic {
                    case .asking, .failed, .resting, .restarting: XCTFail("\(at) the mic waits for ever: \(mic)")
                    default: break
                    }
                    XCTAssertLessThanOrEqual(spent, micBound, at)
                case .closed:
                    break
                }
            }
            XCTAssertGreaterThan(failures, 50, "seed \(seed): the walk reached the failures it checks")
        }
    }
}
