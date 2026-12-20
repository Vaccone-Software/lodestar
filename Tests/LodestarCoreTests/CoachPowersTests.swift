@testable import LodestarRecords
import XCTest

final class CoachPowersTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_700_000_000)

    private func wrongKey(_ prefix: [String], pressed: String, at t: Date)
        -> ObservationEvent
    {
        var event = ObservationEvent(t: t, kind: .wrongKey)
        event.chain = prefix
        event.pressed = pressed
        return event
    }

    private func completed(_ chain: [String], at t: Date) -> ObservationEvent {
        var event = ObservationEvent(t: t, kind: .chain)
        event.chain = chain
        event.gaps = [0.3]
        return event
    }

    private func reach(_ app: String, at t: Date) -> ObservationEvent {
        var event = ObservationEvent(t: t, kind: .reach)
        event.app = app
        event.route = "searcher"
        return event
    }

    func testProfileLeavesCoverTheirBrowserApp() {
        let leaves = [Advisor.Leaf(chain: ["b", "x"], label: "Brave (Xonar)",
                                   value: "brave:Xonar")]
        let names = Advisor.addressedNames(leaves)
        XCTAssertTrue(names.contains("brave (xonar)"))
        XCTAssertTrue(names.contains("brave browser"),
                      "the launcher reaches the app name, so the app name is addressed")
    }

    func testChainFreeSeesEveryCollision() {
        let leaves = [Advisor.Leaf(chain: ["b", "g"], label: "A", value: "A"),
                      Advisor.Leaf(chain: ["x"], label: "B", value: "B")]
        XCTAssertFalse(Advisor.chainFree(["b", "g"], leaves: leaves), "equal")
        XCTAssertFalse(Advisor.chainFree(["b"], leaves: leaves), "stands over a leaf")
        XCTAssertFalse(Advisor.chainFree(["x", "y"], leaves: leaves), "sits under a leaf")
        XCTAssertTrue(Advisor.chainFree(["g"], leaves: leaves))
        XCTAssertTrue(Advisor.chainFree(["b", "g"], leaves: leaves, ignoring: ["b", "g"]),
                      "the leaf a supersede removes does not collide")
    }

    private func rebindContext(recoveringTo follower: (Date) -> ObservationEvent,
                               leaves: [Advisor.Leaf]) -> Advisor.Context
    {
        var o = Observations()
        var events: [ObservationEvent] = []
        for i in 0 ..< 6 {
            let t = start.addingTimeInterval(Double(i) * 100)
            let wrong = wrongKey([], pressed: "g", at: t)
            o.apply(wrong)
            events.append(wrong)
            events.append(follower(t.addingTimeInterval(2)))
        }
        return Advisor.Context(observations: o, events: events, leaves: leaves,
                               meetingsEnabled: false, now: start.addingTimeInterval(7 * 86400))
    }

    func testErrorsBecomeASupersedeProposal() {
        let leaves = [Advisor.Leaf(chain: ["b", "g"], label: "Ghostty", value: "Ghostty")]
        let context = rebindContext(recoveringTo: { self.completed(["b", "g"], at: $0) },
                                    leaves: leaves)
        let candidate = Advisor.rebindCandidates(context).first
        XCTAssertEqual(candidate?.rec.edit,
                       .supersede(old: ["b", "g"], new: ["g"], target: "Ghostty"))
        XCTAssertEqual(candidate?.rec.display, "Ghostty")
        XCTAssertTrue(candidate?.rec.detail.contains("star g") ?? false)
    }

    func testLauncherRecoveriesProposeABind() {
        let context = rebindContext(recoveringTo: { self.reach("ghostty", at: $0) },
                                    leaves: [])
        let candidate = Advisor.rebindCandidates(context).first
        XCTAssertEqual(candidate?.rec.edit,
                       .bindTarget(chain: ["g"], target: "ghostty"))
    }

    func testScatteredRecoveriesStayReportOnly() {
        var o = Observations()
        var events: [ObservationEvent] = []
        for i in 0 ..< 6 {
            let t = start.addingTimeInterval(Double(i) * 100)
            let wrong = wrongKey([], pressed: "g", at: t)
            o.apply(wrong)
            events.append(wrong)
            events.append(completed([["b", "g"], ["x"], ["y"]][i % 3], at: t.addingTimeInterval(2)))
        }
        let context = Advisor.Context(
            observations: o, events: events,
            leaves: [Advisor.Leaf(chain: ["b", "g"], label: "Ghostty", value: "Ghostty")],
            meetingsEnabled: false, now: start.addingTimeInterval(7 * 86400),
        )
        XCTAssertNil(Advisor.rebindCandidates(context).first?.rec.edit,
                     "an edit needs a destination the recoveries agree on")
    }

    func testAnOccupiedAddressStaysReportOnly() {
        let leaves = [Advisor.Leaf(chain: ["b", "g"], label: "Ghostty", value: "Ghostty"),
                      Advisor.Leaf(chain: ["g"], label: "Gmail", value: "Gmail")]
        let context = rebindContext(recoveringTo: { self.completed(["b", "g"], at: $0) },
                                    leaves: leaves)
        XCTAssertNil(Advisor.rebindCandidates(context).first?.rec.edit)
    }

    private func breathContext(paths: [String]) -> Advisor.Context {
        var o = Observations()
        o.transitions = ["ghostty": ["brave browser": 30],
                         "brave browser": ["ghostty": 25]]
        o.compositions = ["brave browser": ["ghostty": 10]]
        return Advisor.Context(observations: o, events: [], leaves: [],
                               meetingsEnabled: false, breathPaths: paths, now: start)
    }

    func testABreathIsOfferedOnlyForAnArrangementTheHandTrulyRepeats() {
        var context = breathContext(paths: [])
        context.observations.compositions = ["brave browser": ["ghostty": 6]]
        XCTAssertEqual(Advisor.breathCandidates(context).first?.offerable, false,
                       "three arrangements a week is the pair used in turn, not a layout")
    }

    func testOnlyOneBreathIsOfferableAtATime() {
        var o = Observations()
        o.transitions = ["ghostty": ["brave browser": 30, "slack": 30],
                         "brave browser": ["ghostty": 25], "slack": ["ghostty": 25]]
        o.compositions = ["brave browser": ["ghostty": 12], "ghostty": ["slack": 12]]
        let context = Advisor.Context(observations: o, events: [], leaves: [],
                                      meetingsEnabled: false, now: start)
        XCTAssertEqual(Advisor.breathCandidates(context).filter(\.offerable).count, 1)
    }

    func testASavedBreathHoldingBothAppsAnswersTheFinding() {
        var context = breathContext(paths: ["q"])
        context.breaths = [Advisor.Breath(path: "q",
                                          apps: ["Brave Browser", "Slack", "Ghostty"])]
        let candidate = Advisor.breathCandidates(context).first
        XCTAssertNotNil(candidate, "the finding stays in the family")
        XCTAssertEqual(candidate?.offerable, false)
        XCTAssertNil(candidate?.rec.edit)
        XCTAssertTrue(candidate?.rec.detail.contains("already holds them") ?? false)
        XCTAssertNil(Advisor.recommend(context).first { $0.kind == .breath })
    }

    func testABreathHoldingOnlyOneOfThePairStillOffers() {
        var context = breathContext(paths: ["q"])
        context.breaths = [Advisor.Breath(path: "q", apps: ["Ghostty", "Slack"])]
        XCTAssertEqual(Advisor.breathCandidates(context).first?.offerable, true)
    }

    func testBreathTargetNamesThePairInOneOrder() {
        var forward = Observations()
        forward.transitions = ["ghostty": ["brave browser": 30], "brave browser": ["ghostty": 25]]
        var backward = Observations()
        backward.transitions = ["ghostty": ["brave browser": 25], "brave browser": ["ghostty": 30]]
        let a = Advisor.breathCandidates(Advisor.Context(observations: forward, events: [], leaves: [],
                                                         meetingsEnabled: false, now: start)).first?.rec
        let b = Advisor.breathCandidates(Advisor.Context(observations: backward, events: [], leaves: [],
                                                         meetingsEnabled: false, now: start)).first?.rec
        XCTAssertEqual(a?.target, "brave browser + ghostty")
        XCTAssertEqual(a?.target, b?.target)
        XCTAssertEqual(a?.display, b?.display)
    }

    func testBreathOfferComposesAtAFreeLetter() {
        let candidate = Advisor.breathCandidates(breathContext(paths: [])).first
        XCTAssertEqual(candidate?.offerable, true)
        guard case let .composeBreath(apps, path)? = candidate?.rec.edit else {
            return XCTFail("a breath offer carries its compose")
        }
        XCTAssertEqual(Set(apps), Set(["ghostty", "brave browser"]))
        XCTAssertEqual(path, "b", "the mnemonic letter comes first, B included now")
    }

    func testBreathLetterAvoidsTakenPaths() {
        let candidate = Advisor.breathCandidates(breathContext(paths: ["b"])).first
        guard case let .composeBreath(_, path)? = candidate?.rec.edit else {
            return XCTFail("still offerable at another letter")
        }
        XCTAssertEqual(path, "g")
        let both = Advisor.breathCandidates(breathContext(paths: ["b", "g"])).first
        guard case let .composeBreath(_, next)? = both?.rec.edit else { return XCTFail() }
        XCTAssertEqual(next, "a")
    }

    func testBreathChipNamesTheAddressAndTheCompose() {
        guard let rec = Advisor.breathCandidates(breathContext(paths: [])).first?.rec else {
            return XCTFail()
        }
        let chip = Coach.chip(for: rec, observations: Observations())
        XCTAssertTrue(chip.headline.contains("star ' b"), chip.headline)
        XCTAssertTrue(chip.footer.contains("saves them side by side"), chip.footer)
    }

    private func strongBreathContext() -> Advisor.Context {
        var o = Observations()
        o.transitions = ["ghostty": ["brave browser": 30], "brave browser": ["ghostty": 25],
                         "slack": ["mail": 200], "mail": ["slack": 200]]
        o.compositions = ["brave browser": ["ghostty": 10]]
        return Advisor.Context(observations: o, events: [], leaves: [], meetingsEnabled: false, now: start)
    }

    func testBreathRecordSaysHowManyTimesMoreThanChance() throws {
        let rec = try XCTUnwrap(Advisor.breathCandidates(strongBreathContext())
            .first { $0.rec.target == "brave browser + ghostty" }?.rec)
        let chip = Coach.chip(for: rec, observations: Observations())
        let first = try XCTUnwrap(chip.evidence.components(separatedBy: " · ").first)
        XCTAssertTrue(first.contains(" travel together "), first)
        XCTAssertNotNil(first.range(of: #"together \d+×, \d+ times more than chance$"#, options: .regularExpression),
                        "the count, then the multiplier in plain English: \(first)")
        XCTAssertFalse(first.localizedCaseInsensitiveContains("lift"), first)
    }

    func testBreathRecordWithALiftUnderTwoIsTheCountAlone() throws {
        var o = Observations()
        o.transitions = ["a": ["b": 30, "c": 30], "b": ["a": 30, "c": 30], "c": ["a": 30, "b": 30]]
        o.compositions = ["a": ["b": 10]]
        let context = Advisor.Context(observations: o, events: [], leaves: [], meetingsEnabled: false, now: start)
        let rec = try XCTUnwrap(Advisor.breathCandidates(context).first?.rec)
        let pair = try XCTUnwrap(Transitions.strongPairs(o.transitions).first)
        XCTAssertLessThan(pair.lift, 2, "the fixture is a lift under 2")
        let chip = Coach.chip(for: rec, observations: Observations())
        let first = try XCTUnwrap(chip.evidence.components(separatedBy: " · ").first)
        XCTAssertNotNil(first.range(of: #"^.* travel together \d+×$"#, options: .regularExpression), first)
        XCTAssertFalse(rec.evidence.contains { $0.contains("lift") || $0.contains("chance") }, "\(rec.evidence)")
    }

    func testTheMultiplierIsTheLiftRoundedToAWholeNumber() {
        func said(_ lift: Double) -> String? {
            Transitions.Pair(from: "a", to: "b", count: 10, lift: lift).moreThanChance
        }
        XCTAssertEqual(said(12.3), "12 times more than chance")
        XCTAssertEqual(said(2.6), "3 times more than chance", "rounded, not cut")
        XCTAssertEqual(said(2.4), "2 times more than chance")
        XCTAssertEqual(said(2.0), "2 times more than chance", "2 is the first to be said")
        XCTAssertNil(said(1.99))
        XCTAssertNil(said(1.0))
    }

    func testRebindChipSaysMove() {
        let rec = Recommendation(
            kind: .rebind, target: "b g", detail: "detail", secondsPerWeek: 30,
            probability: 0.9, evidence: [], display: "Ghostty",
            edit: .supersede(old: ["b", "g"], new: ["g"], target: "Ghostty"),
        )
        let chip = Coach.chip(for: rec, observations: Observations())
        XCTAssertEqual(chip.headline, "star g → Ghostty")
        XCTAssertTrue(chip.footer.contains("moves it"),
                      "consent language: the old address stops working")
        XCTAssertEqual(Coach.cue(for: rec), .app("ghostty"))
    }

    func testReportOnlyRebindStillPointsAtTheReport() {
        let rec = Recommendation(kind: .rebind, target: "b g", detail: "detail",
                                 secondsPerWeek: 30, probability: 0.9, evidence: [])
        let chip = Coach.chip(for: rec, observations: Observations())
        XCTAssertTrue(chip.footer.contains("see lodestar observations"))
        XCTAssertNil(Coach.cue(for: rec))
    }

    private func coachEvent(action: String, kind: String, target: String,
                            address: String?, at t: Date) -> ObservationEvent
    {
        var event = ObservationEvent(t: t, kind: .coach)
        event.action = action
        event.rec = kind
        event.app = target
        event.address = address
        event.seconds = 60
        return event
    }

    func testKindWeightRewardsBentAcceptsAndPunishesNevers() {
        var o = Observations()
        o.apply(coachEvent(action: "offered", kind: "shorten", target: "b g",
                           address: "g", at: start))
        o.apply(coachEvent(action: "accepted", kind: "shorten", target: "b g",
                           address: "g", at: start.addingTimeInterval(60)))
        for i in 0 ..< Coach.bentCompletions {
            var event = ObservationEvent(
                t: start.addingTimeInterval(Double(i + 2) * 60), kind: .chain,
            )
            event.chain = ["g"]
            event.gaps = [0.3]
            o.apply(event)
        }
        o.apply(coachEvent(action: "offered", kind: "bind", target: "slack",
                           address: "s", at: start))
        o.apply(coachEvent(action: "never", kind: "bind", target: "slack",
                           address: "s", at: start.addingTimeInterval(60)))
        let now = start.addingTimeInterval(30 * 86400)
        let shorten = Coach.kindWeight(observations: o, kind: .shorten, now: now)
        let bind = Coach.kindWeight(observations: o, kind: .bind, now: now)
        let untried = Coach.kindWeight(observations: o, kind: .route, now: now)
        XCTAssertGreaterThan(shorten, untried)
        XCTAssertLessThan(bind, untried)
    }

    func testAYoungAcceptIsNeitherWinNorLoss() {
        var o = Observations()
        o.apply(coachEvent(action: "offered", kind: "shorten", target: "b g",
                           address: "g", at: start))
        o.apply(coachEvent(action: "accepted", kind: "shorten", target: "b g",
                           address: "g", at: start.addingTimeInterval(60)))
        let now = start.addingTimeInterval(7 * 86400)
        let weight = Coach.kindWeight(observations: o, kind: .shorten, now: now)
        XCTAssertEqual(weight, Coach.kindWeight(observations: o, kind: .route, now: now),
                       "an accept still inside its learning window scores nothing yet")
    }

    func testStandingOfferPrefersTheKindThatWorks() {
        var o = Observations()
        for target in ["a.com", "b.com"] {
            o.apply(coachEvent(action: "offered", kind: "route", target: target,
                               address: nil, at: start))
            o.apply(coachEvent(action: "never", kind: "route", target: target,
                               address: nil, at: start.addingTimeInterval(60)))
        }
        let now = start.addingTimeInterval(120 * 86400)
        let route = Recommendation(
            kind: .route, target: "c.com", detail: "d", secondsPerWeek: 60,
            probability: 0.95, evidence: [],
            edit: .addRoute(pattern: "c.com", profileKey: "brave:Work"),
        )
        let bind = Recommendation(
            kind: .bind, target: "slack", detail: "d", secondsPerWeek: 60,
            probability: 0.95, evidence: [],
            edit: .bindTarget(chain: ["s"], target: "Slack"),
        )
        let offer = Coach.standingOffer(observations: o,
                                        recommendations: [route, bind], now: now)
        XCTAssertEqual(offer?.kind, .bind,
                       "equal value, but route has twice said no — history breaks the tie")
    }
}
