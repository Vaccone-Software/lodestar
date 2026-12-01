import Stoic
import StoicTesting
import XCTest
@testable import lodestar

/// The ears' residency as a specification: every state it can reach, and
/// what each event owes there. Nothing is loaded and nothing waits.
final class EarResidencyTests: XCTestCase {
    private typealias Ears = EarResidency

    /// A step's state and what it owes; nil when the event means nothing.
    private func step(_ state: Ears.State, _ event: Ears.Event) -> (next: Ears.State, effects: [Ears.Effect])? {
        switch Ears.transition(from: state, on: event) {
        case .to(let next, let effects): return (next, effects)
        case .stay(let effects): return (state, effects)
        case .refuse, .ignore: return nil
        case .invalid(let why):
            XCTFail("\(state) on \(event): \(why)")
            return nil
        }
    }

    /// The events that can happen in `state`: a load ends only if one is on
    /// its way, and a phrase only if one is heard (at most two at once).
    private func possible(in state: Ears.State) -> [Ears.Event] {
        var events: [Ears.Event] = [.opened, .closed, .arrived, .warning, .critical]
        if state.phrases < 2 { events += [.phraseBegan(cold: true), .phraseBegan(cold: false)] }
        if state.phrases > 0 { events.append(.phraseEnded) }
        if state.loading != nil { events += [.loadEnded(loaded: true), .loadEnded(loaded: false)] }
        return events
    }

    /// Every step from every state reachable from the first.
    private func everyStep(_ check: (Ears.State, Ears.Event, Ears.State, [Ears.Effect]) -> Void) {
        var seen: Set<Ears.State> = [Ears.State()]
        var queue = [Ears.State()]
        while let state = queue.popLast() {
            for event in possible(in: state) {
                guard let (next, effects) = step(state, event) else { continue }
                check(state, event, next, effects)
                if seen.insert(next).inserted { queue.append(next) }
            }
        }
        XCTAssertGreaterThan(seen.count, 20, "the walk reached only \(seen.count) states")
    }

    private func loads(_ effects: [Ears.Effect]) -> Bool {
        effects.contains(.load(.draft)) || effects.contains(.load(.phrase))
    }

    private func unloads(_ effects: [Ears.Effect]) -> Bool {
        effects.contains(.unloadEars) || effects.contains(.unloadBehind) || effects.contains(.unloadLive)
    }

    func testALoadIsNeverAskedForWhileOneIsOnItsWay() {
        everyStep { state, event, next, effects in
            guard loads(effects) else { return }
            XCTAssertNil(state.loading, "\(state) on \(event)")
            XCTAssertNotNil(next.loading, "\(state) on \(event): asked for and not on its way")
        }
    }

    func testNothingIsUnloadedUnderALoad() {
        everyStep { state, event, next, effects in
            guard unloads(effects) else { return }
            XCTAssertNil(next.loading, "\(state) on \(event)")
        }
    }

    /// Not mid-sentence: whatever macOS says and whatever ends, an open
    /// draft keeps what it hears with.
    func testAnOpenDraftLosesNothing() {
        everyStep { state, event, next, effects in
            guard next.draft else { return }
            XCTAssertFalse(unloads(effects) || effects.contains(.releaseModel), "\(state) on \(event)")
            XCTAssertFalse(effects.contains(.restEars) || effects.contains(.restModel), "\(state) on \(event)")
        }
    }

    func testAnOpeningDraftStopsBothSpansAndAClosingOneStartsThem() {
        everyStep { state, event, _, effects in
            if event == .opened {
                XCTAssertTrue(effects.contains(.keepEars) && effects.contains(.keepModel), "\(state)")
            }
            if event == .closed {
                XCTAssertTrue(effects.contains(.restModel), "\(state)")
                XCTAssertNotEqual(effects.contains(.restEars), state.pressed, "\(state)")
            }
        }
    }

    /// The language model is asked for after the ears, loaded or failed, and
    /// never in the same step that asks for them.
    func testTheLanguageModelFollowsTheEars() {
        everyStep { state, event, _, effects in
            guard effects.contains(.loadModel) else { return }
            XCTAssertFalse(loads(effects), "\(state) on \(event)")
            switch event {
            case .loadEnded: break
            default: XCTFail("\(state) on \(event) asked for the model")
            }
        }
    }

    /// A warning takes the language model and the ear behind, never the
    /// quick ear or the live recognizer.
    func testAWarningNeverTakesTheQuickEar() {
        everyStep { state, event, _, effects in
            guard event == .warning else { return }
            XCTAssertFalse(effects.contains(.unloadEars) || effects.contains(.unloadLive), "\(state)")
        }
    }

    /// A phrase outside the draft counts down the ears alone.
    func testAPhraseNeverTouchesTheModelsSpan() {
        everyStep { state, event, _, effects in
            switch event {
            case .phraseBegan, .phraseEnded:
                XCTAssertFalse(effects.contains(.keepModel) || effects.contains(.restModel), "\(state) on \(event)")
            default: break
            }
        }
    }

    func testWhatCannotHappenIsReported() {
        for event: Ears.Event in [.phraseEnded, .loadEnded(loaded: true)] {
            guard case .invalid = Ears.transition(from: Ears.State(), on: event) else {
                return XCTFail("\(event) was taken with nothing begun")
            }
        }
    }

    // MARK: - Walks

    /// What `EarHost` holds after doing what each step owes: the ears in
    /// memory, whether their idle span counts, and the memory signals not
    /// yet answered.
    private struct Host {
        var earsIn = false
        var counting = false
        /// Critical said, and the ears not yet let go.
        var owedEars = false
        /// A warning or critical said, and the ear behind or the language
        /// model not yet let go.
        var owedBehind = false
        var owedModel = false

        mutating func heard(_ event: Ears.Event) {
            switch event {
            case .loadEnded(loaded: true): earsIn = true
            case .critical: owedEars = true; owedBehind = true; owedModel = true
            case .warning: owedBehind = true; owedModel = true
            default: break
            }
        }

        mutating func did(_ effect: Ears.Effect) {
            switch effect {
            case .keepEars: counting = false
            case .restEars: counting = true
            case .unloadEars: earsIn = false; owedEars = false; owedBehind = false
            case .unloadBehind: owedBehind = false
            case .releaseModel: owedModel = false
            case .load, .loadModel, .prepareLive, .keepModel, .restModel, .unloadLive: break
            }
        }

        /// The ears' thirty minutes ran out: they go.
        mutating func spanRanOut() {
            counting = false
            earsIn = false
        }
    }

    /// What must hold after every step: the ears are never kept with no
    /// idle span once nothing uses them, memory pressure is answered as
    /// soon as nothing uses what it asked for, and the language model is
    /// asked for only for a draft that is open.
    private func wrong(_ state: Ears.State, _ host: Host, _ effects: [Ears.Effect]) -> String? {
        let idle = !state.draft && state.phrases == 0 && state.loading == nil
        if idle, host.earsIn, !host.counting { return "the ears are kept with no idle span" }
        if idle, host.owedEars { return "critical memory left the ears in" }
        if idle, host.owedBehind { return "a memory signal left the ear behind in" }
        if !state.draft, state.loading == nil, host.owedModel { return "a memory signal left the language model in" }
        if effects.contains(.loadModel), !state.draft { return "the language model was asked for with no draft open" }
        let unloads = effects.contains(.unloadEars) || effects.contains(.unloadBehind) || effects.contains(.unloadLive)
        if unloads, state.draft || state.phrases > 0 { return "an ear was let go while a draft or a phrase heard with it" }
        return nil
    }

    /// Seeded random walks of every event that can happen, the ears' span
    /// running out among them (only with nothing loading: its thirty
    /// minutes are longer than any load).
    func testNoWalkKeepsTheEarsUnwatchedOrLeavesAMemorySignalUnanswered() {
        for seed: UInt64 in [1, 2, 3] {
            var random = RandomSource.seeded(seed).generator()
            for _ in 0..<100 {
                var state = Ears.State()
                var host = Host()
                var seen: [String] = []
                for _ in 0..<50 {
                    var choices = possible(in: state).map(Optional.some)
                    if host.counting, state.loading == nil { choices.append(nil) }
                    guard let choice = choices.randomElement(using: &random) else { break }
                    guard let event = choice else {
                        seen.append("span ran out")
                        host.spanRanOut()
                        continue
                    }
                    seen.append("\(event)")
                    guard let (next, effects) = step(state, event) else { continue }
                    host.heard(event)
                    effects.forEach { host.did($0) }
                    state = next
                    if let wrong = wrong(state, host, effects) {
                        return XCTFail("seed \(seed): \(wrong) after \(seen.joined(separator: ", "))")
                    }
                }
            }
        }
    }

    /// A phrase outside the draft loads the ear behind, and a warning comes
    /// while it loads: the ear the phrase waited for is not let go before
    /// the phrase is heard with it, and goes once the phrase ends.
    func testAWarningDuringAPhrasesLoadWaitsForThePhrase() {
        var state = Ears.State()
        var host = Host()
        for event: Ears.Event in [.phraseBegan(cold: true), .warning, .loadEnded(loaded: true), .phraseEnded] {
            guard let (next, effects) = step(state, event) else { return XCTFail("\(event) was not taken") }
            host.heard(event)
            effects.forEach { host.did($0) }
            state = next
            XCTAssertNil(wrong(state, host, effects), "after \(event)")
        }
        XCTAssertFalse(host.owedBehind || host.owedModel, "answered once the phrase ended")
    }

    /// The walk the audit traced, by hand.
    func testCriticalWhileTheDraftsEarsLoadIsAnsweredWhenTheLoadEnds() {
        var state = Ears.State()
        var host = Host()
        for event: Ears.Event in [.opened, .critical, .closed, .loadEnded(loaded: true)] {
            guard let (next, effects) = step(state, event) else { return XCTFail("\(event) was not taken") }
            host.heard(event)
            effects.forEach { host.did($0) }
            state = next
            XCTAssertNil(wrong(state, host, effects), "after \(event)")
        }
        XCTAssertFalse(host.earsIn, "critical: the ears go once the load is over")
    }

    // MARK: - The graph

    private static let events: [Ears.Event] = [
        .opened, .closed, .arrived, .phraseBegan(cold: true), .phraseBegan(cold: false), .phraseEnded,
        .loadEnded(loaded: true), .loadEnded(loaded: false), .warning, .critical,
    ]

    /// The definition as a transition function, with phrases heard at once
    /// bounded at two so the graph is finite: no step treats a third phrase
    /// unlike a second.
    private static func bounded(_ state: Ears.State, _ event: Ears.Event) -> Transition<Ears.State, Ears.Event> {
        if case .phraseBegan = event, state.phrases >= 2 { return .ignore }
        switch Ears.transition(from: state, on: event) {
        case .to(let next, _): return .to(next)
        case .stay: return .stay
        case .refuse, .ignore: return .ignore
        case .invalid(let why): return .invalid(why)
        }
    }

    /// Every state is reached and can be left, and the only pairs the
    /// definition calls impossible are an end with nothing begun: a phrase
    /// that never began, a load that never started.
    func testTheGraphIsCompleteAndOnlyAnEndWithNothingBegunIsInvalid() {
        // graph: EarResidency
        let graph = StateGraph.explore(from: Ears.State(), events: Self.events, transition: Self.bounded)
        XCTAssertTrue(graph.isComplete)
        XCTAssertEqual(graph.deadEnds, [])
        XCTAssertEqual(graph.undeclaredDeadEnds, [])
        var expected: Set<String> = []
        for state in graph.states {
            if state.phrases == 0 { expected.insert("\(state) \(Ears.Event.phraseEnded)") }
            if state.loading == nil {
                expected.insert("\(state) \(Ears.Event.loadEnded(loaded: true))")
                expected.insert("\(state) \(Ears.Event.loadEnded(loaded: false))")
            }
        }
        XCTAssertEqual(Set(graph.invalid.map { "\($0.state) \($0.event)" }), expected)
        XCTAssertEqual(Set(graph.states), Self.declared, "the states the definition can be in")
        XCTAssertEqual(graph.unreachable(of: Self.declared), [])
    }

    /// The states the residency can be in: a memory signal is held only
    /// while a draft, a phrase or a load holds the ears, and a critical
    /// signal held is a warning held too.
    private static var declared: Set<Ears.State> {
        var states: Set<Ears.State> = []
        for draft in [false, true] {
            for phrases in 0...2 {
                for loading in [nil, Ears.Load.draft, .phrase] {
                    for pressed in [false, true] {
                        for modelPressed in [false, true] {
                            let state = Ears.State(draft: draft, phrases: phrases, loading: loading,
                                                   pressed: pressed, modelPressed: modelPressed)
                            if pressed, !modelPressed { continue }
                            if pressed || modelPressed, !state.busy { continue }
                            states.insert(state)
                        }
                    }
                }
            }
        }
        return states
    }

    func testTheIdleSpansGraphCountsLetsGoOnceAndIsLeftByUse() {
        // graph: IdleSpan
        let events: [IdleSpan.Event] = [.keep, .count(.seconds(300)), .count(.seconds(1800)), .elapsed]
        let graph = StateGraph.explore(IdleSpan.self, from: [.kept], events: events)
        XCTAssertTrue(graph.isComplete)
        XCTAssertEqual(graph.invalid, [])
        XCTAssertEqual(Set(graph.states), [.kept, .counting(.seconds(300)), .counting(.seconds(1800)), .over])
        XCTAssertEqual(Set(graph.waitingForever), [.kept, .over], "in use, or let go: nothing counts down")
        XCTAssertEqual(graph.undeclaredDeadEnds, [])
        XCTAssertEqual(graph.stuckTimeouts, [], "running out always moves a count to over")
        XCTAssertEqual(graph.timedCycles, [])
        for edge in graph.edges {
            XCTAssertEqual(edge.effects.isEmpty, edge.to != .over, "\(edge)")
        }
    }

    /// Seeded walks of every event, a stale running out included: a span
    /// lets go only from a count, once per count, and never after a use
    /// until it is counted again.
    func testNoWalkLetsGoTwiceOrAfterAUse() {
        let events: [IdleSpan.Event] = [.keep, .count(.seconds(300)), .count(.seconds(1800)), .elapsed]
        for seed: UInt64 in [1, 2, 3] {
            var random = RandomSource.seeded(seed).generator()
            var state = IdleSpan.State.kept
            var counted = false
            for index in 0..<3_000 {
                let event = events.randomElement(using: &random)!
                let from = state
                let effects: [IdleSpan.Effect]
                switch IdleSpan.transition(from: state, on: event) {
                case .to(let next, let owed): state = next; effects = owed
                case .stay(let owed): effects = owed
                case .ignore, .refuse: effects = []
                case .invalid(let why): return XCTFail("seed \(seed) step \(index): \(from) on \(event): \(why)")
                }
                if !effects.isEmpty {
                    guard counted, case .counting = from else {
                        return XCTFail("seed \(seed) step \(index): let go from \(from) on \(event) uncounted")
                    }
                    counted = false
                }
                switch event {
                case .count: counted = true
                case .keep: counted = false
                case .elapsed: break
                }
            }
        }
    }

    // MARK: - The idle span

    private func span(_ clock: TestClock) -> (StateMachine<IdleSpan.State, IdleSpan.Event>, Letting) {
        let letting = Letting()
        let machine = StateMachine(IdleSpan.self, initial: .kept, clock: clock.erased) { _ in letting.note() }
        return (machine, letting)
    }

    func testASpanLetsGoOnceWhenItRunsOut() async {
        let clock = TestClock()
        let (span, letting) = span(clock)
        span.send(.count(.seconds(300)))
        await clock.waitForSleepers(count: 1)
        await clock.advance(by: .seconds(299))
        XCTAssertEqual(letting.count, 0)
        await clock.advance(by: .seconds(1))
        await eventually("it ran out") { letting.count == 1 }
        XCTAssertEqual(span.state, .over)
        XCTAssertEqual(clock.sleeperCount, 0, "nothing more to wait for")
    }

    func testASpanIsCountedAgainFromEachStartAndStoppedByUse() async {
        let clock = TestClock()
        let (span, letting) = span(clock)
        span.send(.count(.seconds(300)))
        await clock.waitForSleepers(count: 1)
        await clock.advance(by: .seconds(200))
        var mark = clock.totalSleeps
        span.send(.count(.seconds(300)))
        await clock.waitForSleepers(newerThan: mark)
        await clock.advance(by: .seconds(200))
        XCTAssertEqual(span.state, .counting(.seconds(300)), "counted again")
        span.send(.keep)
        await clock.advance(by: .seconds(3_600))
        XCTAssertEqual(letting.count, 0, "in use")
        mark = clock.totalSleeps
        span.send(.count(.seconds(300)))
        await clock.waitForSleepers(newerThan: mark)
        await clock.advance(by: .seconds(300))
        await eventually("it ran out") { letting.count == 1 }
    }

    private final class Letting: @unchecked Sendable {
        private let lock = NSLock()
        private var _count = 0
        var count: Int { lock.withLock { _count } }
        func note() { lock.withLock { _count += 1 } }
    }

    private func eventually(_ what: String, file: StaticString = #filePath, line: UInt = #line,
                            _ condition: () -> Bool) async {
        let until = Date().addingTimeInterval(EditorRig.patience)
        while !condition(), Date() < until { try? await Task.sleep(for: .milliseconds(2)) }
        XCTAssertTrue(condition(), what, file: file, line: line)
    }
}
