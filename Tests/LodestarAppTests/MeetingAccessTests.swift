import Stoic
import XCTest
@testable import lodestar

/// Whether meetings run, as a specification: what each thing seen owes, over
/// every road to it. No calendar is asked anything.
final class MeetingAccessTests: XCTestCase {
    private typealias Access = MeetingAccess

    private func step(_ state: Access.State, _ event: Access.Event) -> (next: Access.State, effects: [Access.Effect]) {
        switch Access.transition(from: state, on: event) {
        case .to(let next, let effects): return (next, effects)
        case .stay(let effects): return (state, effects)
        case .refuse, .ignore, .invalid:
            XCTFail("\(state) refused \(event)")
            return (state, [])
        }
    }

    /// What a run of things seen owed, in order.
    private func owed(_ events: [Access.Event]) -> [Access.Effect] {
        var state = Access.State()
        return events.flatMap { event -> [Access.Effect] in
            let (next, effects) = step(state, event)
            state = next
            return effects
        }
    }

    func testTheFirstSwitchingOnAsksThenTheGrantStarts() {
        XCTAssertEqual(owed([.undecided]), [.watch, .prime])
        XCTAssertEqual(owed([.undecided, .granted]), [.watch, .prime, .start])
        XCTAssertEqual(owed([.granted]), [.start], "access was had already")
    }

    func testSeeingTheSameAgainStartsStopsAsksAndSaysNothing() {
        for event in Access.Event.allCases {
            let once = owed([event])
            let again = owed([event, event, event]).dropFirst(once.count)
            XCTAssertTrue(again.allSatisfy { $0 == .watch }, "\(event) again owed \(Array(again))")
        }
        XCTAssertEqual(owed([.switchedOff, .switchedOff]), [], "off is where it begins")
    }

    func testTheCardIsShownOncePerSwitchingOn() {
        let primes: ([Access.Event]) -> Int = { self.owed($0).filter { $0 == .prime }.count }
        XCTAssertEqual(primes([.undecided, .undecided, .refused, .undecided, .granted, .undecided]), 1)
        XCTAssertEqual(primes([.undecided, .switchedOff, .undecided]), 2, "asked again")
    }

    func testADenialIsSaidOnceUntilAccessIsHadAgain() {
        let tells: ([Access.Event]) -> Int = { self.owed($0).filter { $0 == .tell }.count }
        XCTAssertEqual(tells([.refused, .refused, .undecided, .refused]), 1)
        XCTAssertEqual(tells([.refused, .switchedOff, .refused]), 1, "switching it off and on is not news")
        XCTAssertEqual(tells([.refused, .granted, .refused]), 2)
    }

    /// Over every road of six things seen: meetings run when they were last
    /// seen switched on and allowed, and stop when switched off or denied.
    func testMeetingsRunExactlyWhileOnAndAllowed() {
        func walk(_ state: Access.State, running: Bool, seen: [Access.Event]) {
            guard seen.count < 6 else { return }
            for event in Access.Event.allCases {
                let (next, effects) = step(state, event)
                var running = running
                for effect in effects {
                    if effect == .start { running = true }
                    if effect == .stop { running = false }
                }
                switch event {
                case .granted: XCTAssertTrue(running, "\(seen + [event])")
                case .switchedOff, .refused: XCTAssertFalse(running, "\(seen + [event])")
                case .undecided: break
                }
                XCTAssertEqual(effects.contains(.watch), event == .undecided || event == .refused, "\(seen + [event])")
                walk(next, running: running, seen: seen + [event])
            }
        }
        walk(Access.State(), running: false, seen: [])
    }

    // MARK: - The graph

    /// Every state a reconcile can reach, and only those: off is never
    /// primed, asking has always primed, a refusal has always been told,
    /// and open has nothing left to tell. Nothing waits on time (no state
    /// has a timeout or is final: the machine is live), nothing is invalid,
    /// and every state can be left.
    func testTheGraphReachesEveryStateItDeclaresAndCanLeaveEach() {
        // graph: MeetingAccess
        let graph = StateGraph.explore(Access.self, from: [Access.State()], events: Access.Event.allCases)
        XCTAssertTrue(graph.isComplete)
        XCTAssertEqual(graph.invalid, [])
        var declared: Set<Access.State> = []
        for phase in [Access.State.Phase.off, .undecided, .refused, .open] {
            for primed in [false, true] {
                for told in [false, true] {
                    switch phase {
                    case .off where primed, .undecided where !primed, .refused where !told, .open where told: continue
                    default: declared.insert(Access.State(phase: phase, primed: primed, told: told))
                    }
                }
            }
        }
        XCTAssertEqual(Set(graph.states), declared)
        XCTAssertEqual(graph.unreachable(of: declared), [])
        XCTAssertEqual(graph.deadEnds, [])
        XCTAssertEqual(graph.undeclaredDeadEnds, [])
        XCTAssertEqual(Set(graph.waitingForever), declared, "a live machine: every state waits for the next thing seen")
        XCTAssertEqual(graph.stuckTimeouts, [])
        XCTAssertEqual(graph.timedCycles, [])
    }

    /// Thousands of things seen, in seeded orders: after every one, meetings
    /// run while open and are stopped while off or refused, the card is
    /// shown at most once per switching on, and a denial is said at most
    /// once until access is had again.
    func testNoWalkRunsMeetingsWithoutAccessOrRepeatsTheCardOrTheDenial() {
        for seed: UInt64 in [1, 2, 3, 4] {
            var random = RandomSource.seeded(seed).generator()
            var state = Access.State()
            var running = false
            var primesSinceOn = 0
            var tellsSinceGrant = 0
            var seen: [Access.Event] = []
            for _ in 0..<3_000 {
                let event = Access.Event.allCases.randomElement(using: &random)!
                seen.append(event)
                if event == .switchedOff { primesSinceOn = 0 }
                if event == .granted { tellsSinceGrant = 0 }
                let (next, effects) = step(state, event)
                for effect in effects {
                    switch effect {
                    case .start: running = true
                    case .stop: running = false
                    case .prime: primesSinceOn += 1
                    case .tell: tellsSinceGrant += 1
                    case .watch: break
                    }
                }
                state = next
                let tail = Array(seen.suffix(8))
                var wrong: String?
                switch state.phase {
                case .open where !running: wrong = "not running"
                case .off where running, .refused where running: wrong = "running"
                default: break
                }
                if primesSinceOn > 1 { wrong = "the card again" }
                if tellsSinceGrant > 1 { wrong = "the denial again" }
                if let wrong { return XCTFail("seed \(seed): \(wrong) after \(tail)") }
            }
        }
    }
}
