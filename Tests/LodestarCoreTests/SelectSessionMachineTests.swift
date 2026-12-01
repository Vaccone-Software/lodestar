import Stoic
import XCTest
@testable import LodestarCore

/// Select's session as a machine: what the graph says of it, and what no
/// walk through it may do with the work its visits start.
final class SelectSessionMachineTests: XCTestCase {
    typealias Session = SelectSession

    func testEveryStateIsReachedAndLeftAndOnlyStrayWorkWordsAreInvalid() {
        // graph: SelectSession
        let graph = StateGraph<Session.State, Session.Event>.explore(
            from: .closed, events: Session.Event.allCases, transition: Session.transition)
        XCTAssertTrue(graph.isComplete)
        XCTAssertEqual(graph.unreachable(of: Session.State.allCases), [])
        XCTAssertEqual(graph.deadEnds, [], "every session can close, and a closed one can open")
        let lookedElsewhere = Session.State.allCases.filter { $0 != .relooking }.map { "\($0) looked" }
        let nothingElsewhere = Session.State.allCases.filter { $0 != .rescanning }.map { "\($0) nothing to read" }
        XCTAssertEqual(Set(graph.invalid.map { "\($0.state) \($0.event)" }), Set(lookedElsewhere + nothingElsewhere),
                       "a look and a beat with nothing to read are sent only by their own visit's work, and a stale one is dropped before it")
        for state in Session.State.allCases {
            if case .to(let next, _) = Session.transition(from: state, on: .close) {
                XCTAssertEqual(next, .closed)
            } else {
                XCTAssertEqual(state, .closed, "only a closed session stays where a close finds it")
            }
            for opening in [Session.Event.read, .letter] {
                guard case .to = Session.transition(from: state, on: opening) else {
                    return XCTFail("\(opening) in \(state) must be a new visit, or the last session's work goes on")
                }
            }
        }
        XCTAssertFalse(graph.edges.contains { $0.to == .rescanning && $0.from != .reading && $0.from != .standing },
                       "only a fired session rescans, and a fire inside the beat does not start it again")
        guard case .stay = Session.transition(from: .rescanning, on: .fired) else {
            return XCTFail("a fire inside the beat must keep the first fire's beat")
        }
    }

    /// Stoic's rule for state work, modelled: every `.to` is a new visit,
    /// and what a visit's work finds is delivered only while that visit
    /// stands. The controller clears its session on every opening and every
    /// close. Thousands of events and late answers in random order, fixed
    /// seeds: after each, whatever the sensors' work adopted belongs to the
    /// session standing, never to one that ended or was rescanned over.
    func testAReadingIsOnlyAdoptedByTheSessionThatStartedIt() {
        struct Found { let visit: Int; let session: Int }
        for seed in [1, 7, 42, 1_234] as [UInt64] {
            var random = seed
            func next(_ bound: Int) -> Int {
                random = random &* 6364136223846793005 &+ 1442695040888963407
                return Int((random >> 33) % UInt64(bound))
            }
            var state = Session.State.closed
            var visit = 0
            var session = 0
            var pending: [Found] = []
            var adopted: Int?
            for step in 0..<5_000 {
                if !pending.isEmpty, next(3) == 0 {
                    // A late answer: the machine hands it to its work only
                    // if the visit that asked still stands.
                    let found = pending.remove(at: next(pending.count))
                    if found.visit == visit { adopted = found.session }
                } else {
                    let event = Session.Event.allCases[next(Session.Event.allCases.count)]
                    let opensOrCloses = event == .read || event == .letter || event == .close
                    if opensOrCloses {
                        session += 1
                        adopted = nil
                    }
                    if case .to(let to, _) = Session.transition(from: state, on: event) {
                        state = to
                        visit += 1
                        // The sensors start with every reading visit.
                        if state == .reading { pending.append(Found(visit: visit, session: session)) }
                    }
                    if event == .close {
                        XCTAssertEqual(state, .closed, "seed \(seed) step \(step): a close leaves no session")
                    }
                }
                if let adopted {
                    XCTAssertEqual(adopted, session, "seed \(seed) step \(step): a reading landed in a session it was not started for")
                }
                if state == .closed {
                    XCTAssertNil(adopted, "seed \(seed) step \(step): a closed session holds no reading")
                }
            }
        }
    }
    /// The same rule, on the real machine: a Stoic `StateMachine` running
    /// this transition, with work in every state that has work in the app,
    /// each piece keeping its visit's sender. Random moves from outside, and
    /// at random a word from a sender whose visit has ended: that word
    /// never moves the session, and the standing visit's own word does.
    func testASenderKeptFromAnEndedVisitNeverMovesTheSession() async throws {
        typealias Machine = StateMachine<Session.State, Session.Event>
        final class Kept: @unchecked Sendable {
            private let lock = NSLock()
            private var senders: [Machine.Sender] = []
            var count: Int { lock.withLock { senders.count } }
            func keep(_ sender: Machine.Sender) { lock.withLock { senders.append(sender) } }
            subscript(index: Int) -> Machine.Sender { lock.withLock { senders[index] } }
        }
        let worked: Set<Session.State> = [.reading, .rescanning, .relooking]
        let outside: [Session.Event] = [.read, .letter, .fired, .close]
        for seed in [1, 7, 42] as [UInt64] {
            var random = seed
            func next(_ bound: Int) -> Int {
                random = random &* 6364136223846793005 &+ 1442695040888963407
                return Int((random >> 33) % UInt64(bound))
            }
            let machine = Machine(initial: .closed, label: "test.select", historyLimit: 1_000_000) {
                Session.transition(from: $0, on: $1)
            }
            let kept = Kept()
            for state in worked {
                machine.whileIn(state, label: "\(state)") { sender in
                    kept.keep(sender)
                    for await _ in AsyncStream<Never>(bufferingPolicy: .bufferingNewest(0), { _ in }) {}
                }
            }
            /// After a move into a state with work, wait for that visit's
            /// work to keep its sender: it is then the newest kept.
            func settle(_ moves: Int, _ before: Int) async throws {
                guard machine.history.count > moves, worked.contains(machine.state) else { return }
                let deadline = ContinuousClock.now + .seconds(10)
                while kept.count == before {
                    guard ContinuousClock.now < deadline else { return XCTFail("seed \(seed): the visit's work never began") }
                    try await Task.sleep(for: .milliseconds(1))
                }
            }
            // The standing visit's sender, when it has work: the newest kept.
            // Every one kept before it belongs to a visit that has ended.
            var current: Int?
            for step in 0..<1_500 {
                let moves = machine.history.count
                let before = kept.count
                let ended = current ?? before
                if ended > 0, next(3) == 0 {
                    let state = machine.state
                    kept[next(ended)].send(outside[next(outside.count)])
                    XCTAssertEqual(machine.history.count, moves, "seed \(seed) step \(step): an ended visit's sender moved the session")
                    XCTAssertEqual(machine.state, state)
                    continue
                }
                if let current, next(4) == 0 {
                    let own: Session.Event = switch machine.state {
                    case .relooking: .looked
                    case .rescanning: .nothingToRead
                    default: .close
                    }
                    kept[current].send(own)
                    XCTAssertEqual(machine.history.count, moves + 1, "seed \(seed) step \(step): the standing visit's own word was dropped")
                } else {
                    machine.send(outside[next(outside.count)])
                }
                try await settle(moves, before)
                if machine.history.count > moves {
                    current = worked.contains(machine.state) ? kept.count - 1 : nil
                }
            }
            await machine.shutdown()
        }
    }
}
