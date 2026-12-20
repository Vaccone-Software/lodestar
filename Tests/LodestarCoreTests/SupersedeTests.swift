@testable import LodestarConfig
@testable import LodestarEngine
@testable import LodestarRecords
import XCTest

final class SupersedeTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_700_000_000)

    private func accepted(old: String, new: String,
                          kind: Recommendation.Kind = .shorten) -> Observations
    {
        var o = Observations()
        o.ledger = [Observations.LedgerEntry(
            id: "\(kind.rawValue):\(old)", kind: kind.rawValue, target: old,
            chain: new, predictedSecondsPerWeek: 100, firstOfferedWeek: 2955,
            lastOfferedWeek: 2955, offers: 1, status: .accepted,
            acceptedWeek: 2955,
        )]
        return o
    }

    private var acceptedAt: Date {
        weekStart(2955)
    }

    private func weekStart(_ week: Int) -> Date {
        Date(timeIntervalSince1970: Double(week) * 604_800)
    }

    func testAnAcceptedSupersedeNamesWhereTheAddressWent() {
        let o = accepted(old: "b x", new: "x")
        XCTAssertEqual(Coach.supersededBy(observations: o, letters: ["b", "x"], now: acceptedAt), "x")
    }

    func testAnAddressThatWasNeverBoundHasNotMoved() {
        let o = accepted(old: "b x", new: "x")
        XCTAssertNil(Coach.supersededBy(observations: o, letters: ["q", "z"], now: acceptedAt))
    }

    func testAnUnansweredOfferIsNotARedirect() {
        var o = accepted(old: "b x", new: "x")
        o.ledger[0].status = .offered
        XCTAssertNil(Coach.supersededBy(observations: o, letters: ["b", "x"], now: acceptedAt))
    }

    func testADeclinedOfferIsNotARedirect() {
        var o = accepted(old: "b x", new: "x")
        o.ledger[0].status = .never
        XCTAssertNil(Coach.supersededBy(observations: o, letters: ["b", "x"], now: acceptedAt))
    }

    func testAPlainBindIsNotARedirect() {
        var o = accepted(old: "b x", new: "x", kind: .bind)
        o.ledger[0].kind = Recommendation.Kind.bind.rawValue
        XCTAssertNil(Coach.supersededBy(observations: o, letters: ["b", "x"], now: acceptedAt))
    }

    func testASameLengthRebindAlsoSupersedes() {
        let o = accepted(old: "v", new: "x", kind: .rebind)
        XCTAssertEqual(Coach.supersededBy(observations: o, letters: ["v"], now: acceptedAt), "x")
        XCTAssertTrue(Recommendation.Kind.rebind.supersedes)
        XCTAssertTrue(Recommendation.Kind.shorten.supersedes)
    }

    func testKindsThatAddOrRemoveDoNotSupersede() {
        for kind: Recommendation.Kind in [.bind, .retire, .breath, .route,
                                          .meetings, .nudge]
        {
            XCTAssertFalse(kind.supersedes, "\(kind) replaces nothing")
        }
    }

    func testTheRedirectRetiresOnceTheNewAddressCurveBends() {
        var o = accepted(old: "b x", new: "x")
        var record = Observations.AddressRecord()
        for _ in 0 ..< Coach.bentCompletions {
            record.trigger.add(0.2)
        }
        o.addresses["x"] = record
        XCTAssertNil(Coach.supersededBy(observations: o, letters: ["b", "x"],
                                        now: acceptedAt))
    }

    func testTheRedirectStandsWhileTheCurveIsStillBending() {
        var o = accepted(old: "b x", new: "x")
        var record = Observations.AddressRecord()
        for _ in 0 ..< (Coach.bentCompletions - 1) {
            record.trigger.add(0.2)
        }
        o.addresses["x"] = record
        XCTAssertEqual(Coach.supersededBy(observations: o, letters: ["b", "x"],
                                          now: acceptedAt), "x")
    }

    func testTheRedirectExpiresOnTheCutoffEvenIfTheCurveNeverBent() {
        let o = accepted(old: "b x", new: "x")
        let justInside = weekStart(2955 + Coach.supersedeCutoffWeeks - 1)
        let past = weekStart(2955 + Coach.supersedeCutoffWeeks)
        XCTAssertEqual(Coach.supersededBy(observations: o, letters: ["b", "x"],
                                          now: justInside), "x")
        XCTAssertNil(Coach.supersededBy(observations: o, letters: ["b", "x"],
                                        now: past))
    }

    func testAnUndatedAcceptIsGovernedByTheCurveAlone() {
        var o = accepted(old: "b x", new: "x")
        o.ledger[0].acceptedWeek = nil
        XCTAssertEqual(Coach.supersededBy(observations: o, letters: ["b", "x"],
                                          now: weekStart(2955 + 200)), "x")
    }

    private func core(graph: [String: GraphResolution],
                      superseded: [String: String] = [:])
        -> (EngineCore, WorldStub)
    {
        let world = WorldStub()
        world.graph = graph
        world.superseded = superseded
        return (EngineCore(), world)
    }

    func testASupersededAddressLeavesTheChainInsteadOfStranding() {
        var (engine, world) = core(graph: ["b": .deeper, "bx": .miss],
                                   superseded: ["bx": "x"])
        _ = engine.keyDown(key: "b", held: true, shift: false, world: world)
        let effects = engine.keyDown(key: "x", held: true, shift: false, world: world)

        XCTAssertEqual(effects, [.hideGuide, .flash("✕ That letter moved\n[lode][b][x] is now [lode][x]")])
        XCTAssertEqual(engine.state, .idle,
                       "a moved address ends the gesture, it does not park you in a mode")
    }

    func testAnOrdinaryMissIsUnchanged() {
        var (engine, world) = core(graph: ["b": .deeper, "bq": .miss])
        _ = engine.keyDown(key: "b", held: true, shift: false, world: world)
        let effects = engine.keyDown(key: "q", held: true, shift: false, world: world)

        XCTAssertEqual(effects, [.showGuide(kind: .graph, letters: ["b"], deleting: false,
                                            note: "✕ No app on b q yet\nStar and equals changes your letters")],
                       "a typo mid-traversal stays put and shows the way out")
        XCTAssertEqual(engine.state, .chain(kind: .graph, letters: ["b"], deleting: false))
    }

    func testAFirstLetterMissRedirectsAsWell() {
        var (engine, world) = core(graph: ["v": .miss], superseded: ["v": "x"])
        let effects = engine.keyDown(key: "v", held: true, shift: false, world: world)

        XCTAssertEqual(effects, [.hideGuide, .flash("✕ That letter moved\n[lode][v] is now [lode][x]")])
        XCTAssertEqual(engine.state, .idle)
    }

    func testSupersedingIntoAPrefixOfTheOldAddressKeepsTheNewOne() throws {
        let root: [String: ConfigValue] = ["graph": .table(["x": .string("Brave")])]
        let pruned = try GraphJsonEditor.deletingPath(["x"], in: root)
        let bound = try GraphJsonEditor.addingPath(["x", "y"], target: "Brave", in: pruned)
        let graph = try XCTUnwrap(bound["graph"]?.table)
        let branch = try XCTUnwrap(graph["x"]?.table)
        XCTAssertEqual(branch["y"]?.string, "Brave")
    }

    func testTheOtherOrderLosesTheNewAddress() {
        let root: [String: ConfigValue] = ["graph": .table(["x": .string("Brave")])]
        var survived = false
        if let bound = try? GraphJsonEditor.addingPath(["x", "y"], target: "Brave", in: root),
           let pruned = try? GraphJsonEditor.deletingPath(["x"], in: bound)
        {
            survived = pruned["graph"]?.table?["x"]?.table?["y"]?.string == "Brave"
        }
        XCTAssertFalse(survived, "add-then-delete must not be what ships")
    }

    func testSupersedingADeepAddressPrunesAnEmptyParent() throws {
        let root: [String: ConfigValue] = [
            "graph": .table(["b": .table(["x": .string("brave:xonar")])]),
        ]
        let pruned = try GraphJsonEditor.deletingPath(["b", "x"], in: root)
        let bound = try GraphJsonEditor.addingPath(["x"], target: "brave:xonar", in: pruned)
        let graph = try XCTUnwrap(bound["graph"]?.table)
        XCTAssertNil(graph["b"], "a parent left with no children is not kept as a stub")
        XCTAssertEqual(graph["x"]?.string, "brave:xonar")
    }

    func testSupersedingLeavesSiblingsAlone() throws {
        let root: [String: ConfigValue] = [
            "graph": .table(["b": .table(["x": .string("brave:xonar"),
                                          "d": .string("brave:default")])]),
        ]
        let pruned = try GraphJsonEditor.deletingPath(["b", "x"], in: root)
        let bound = try GraphJsonEditor.addingPath(["x"], target: "brave:xonar", in: pruned)
        let graph = try XCTUnwrap(bound["graph"]?.table)
        XCTAssertEqual(graph["b"]?.table?["d"]?.string, "brave:default")
        XCTAssertNil(graph["b"]?.table?["x"])
        XCTAssertEqual(graph["x"]?.string, "brave:xonar")
    }

    func testTheChipSaysTheAddressMovesRatherThanIsAdded() {
        let rec = Recommendation(
            kind: .shorten, target: "b x", detail: "earned a letter",
            secondsPerWeek: 169, probability: 0.97, evidence: [],
            display: "Brave (Xonar)",
            edit: .supersede(old: ["b", "x"], new: ["x"], target: "brave:xonar"),
        )
        let chip = Coach.chip(for: rec, observations: Observations())
        XCTAssertEqual(chip.headline, "star x → Brave (Xonar)")
        XCTAssertEqual(chip.sentence, "Brave (Xonar) could be reached with fewer keys",
                       "a shorten says what is gained; the address line says where it lands")
        XCTAssertTrue(chip.footer.contains("moves it"), "got \(chip.footer)")
        XCTAssertFalse(chip.footer.contains("binds it"))
    }

    func testAPlainBindStillSaysBind() {
        let rec = Recommendation(
            kind: .bind, target: "facetime", detail: "searched often",
            secondsPerWeek: 45, probability: 0.95, evidence: [],
            edit: .bindTarget(chain: ["f"], target: "facetime"),
        )
        let chip = Coach.chip(for: rec, observations: Observations())
        XCTAssertTrue(chip.footer.contains("binds it"), "got \(chip.footer)")
    }

    func testTheLedgerKeepsTheNewAddressNotTheOldOne() {
        let rec = Recommendation(
            kind: .shorten, target: "b x", detail: "earned a letter",
            secondsPerWeek: 100, probability: 0.97, evidence: [],
            edit: .supersede(old: ["b", "x"], new: ["x"], target: "brave:xonar"),
        )
        var event = ObservationEvent(t: start, kind: .coach)
        event.action = "offered"
        event.rec = rec.kind.rawValue
        event.app = rec.target
        if case let .supersede(_, new, _)? = rec.edit {
            event.address = Observations.key(new)
        }
        var o = Observations()
        o.apply(event)
        XCTAssertEqual(o.ledger.first?.chain, "x",
                       "the chain is the address being learned, never the one retired")
    }

    private func handMoved(old: String, new: String, at date: Date) -> Observations {
        var o = Observations()
        var event = ObservationEvent(t: date, kind: .epoch)
        event.address = old
        event.change = "moved"
        event.chain = new.split(separator: " ").map(String.init)
        event.epoch = 1
        o.apply(event)
        return o
    }

    func testAHandMoveSaysWhereTheAddressWent() {
        let o = handMoved(old: "b x", new: "x", at: acceptedAt)
        XCTAssertEqual(Coach.supersededBy(observations: o, letters: ["b", "x"], now: acceptedAt),
                       "x", "a hand edit earns the same signpost an accepted chip does")
    }

    func testAHandMoveRedirectExpiresWhenTheNewCurveBends() {
        var o = handMoved(old: "b x", new: "x", at: acceptedAt)
        for i in 0 ..< Coach.bentCompletions {
            var event = ObservationEvent(t: acceptedAt.addingTimeInterval(Double(i)),
                                         kind: .chain)
            event.chain = ["x"]
            event.gaps = [0.3]
            o.apply(event)
        }
        XCTAssertNil(Coach.supersededBy(observations: o, letters: ["b", "x"], now: acceptedAt))
    }

    func testAHandMoveRedirectExpiresAtTheCutoff() {
        let o = handMoved(old: "b x", new: "x", at: acceptedAt)
        XCTAssertNil(Coach.supersededBy(observations: o, letters: ["b", "x"],
                                        now: weekStart(2955 + Coach.supersedeCutoffWeeks)))
    }

    func testTheLedgerOutranksTheTable() {
        var o = accepted(old: "b x", new: "x")
        var event = ObservationEvent(t: acceptedAt, kind: .epoch)
        event.address = "b x"
        event.change = "moved"
        event.chain = ["w"]
        event.epoch = 1
        o.apply(event)
        XCTAssertEqual(Coach.supersededBy(observations: o, letters: ["b", "x"], now: acceptedAt),
                       "x", "the coach's own record of where it sent the address answers first")
    }
}
