import Foundation
@testable import LodestarRecords
import Stoic
import XCTest

final class CoachLedgerStatusTests: XCTestCase {
    typealias Entry = Observations.LedgerEntry
    private let start = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private func event(_ action: String, _ target: String = "b x", at offset: TimeInterval = 0) -> ObservationEvent {
        var event = ObservationEvent(t: start.addingTimeInterval(offset), kind: .coach)
        event.action = action
        event.rec = "shorten"
        event.app = target
        event.seconds = 171
        return event
    }

    func testAPassingOverWithNoOfferOnTheLedgerMakesNoOffer() {
        var o = Observations()
        o.apply(event("ignored"))
        XCTAssertFalse(o.ledger.contains { $0.status == .offered && $0.offers == 0 })
        XCTAssertTrue(o.ledger.isEmpty, "nothing was on offer to pass over")
    }

    func testAnAnswerWithNoOfferOnTheLedgerIsStillRemembered() {
        var o = Observations()
        o.apply(event("never"))
        o.apply(event("accepted", "c y"))
        XCTAssertEqual(o.ledger.first { $0.target == "b x" }?.status, .never)
        XCTAssertEqual(o.ledger.first { $0.target == "c y" }?.status, .accepted)
    }

    func testTheGraphReachesEveryStatusAndLeavesEach() {
        // graph: LedgerEntry
        let graph = StateGraph<Entry.Status?, Entry.Answer>.explore(
            from: nil, events: Entry.Answer.allCases, transition: Entry.transition,
        )
        XCTAssertTrue(graph.isComplete)
        XCTAssertEqual(graph.invalid.count, 0)
        XCTAssertEqual(graph.unreachable(of: [nil] + Entry.Status.known.map(\.self)), [])
        XCTAssertEqual(graph.deadEnds, [], "a fresh offer reopens any answer, and any answer closes an offer")
        XCTAssertFalse(graph.edges.contains { $0.to == .offered && $0.event != "offered" },
                       "only an offer puts an entry on offer")
    }

    func testNoWalkLeavesAnEntryOnOfferThatWasNeverOffered() {
        let actions = ["offered", "ignored", "accepted", "never", "unknown"]
        let targets = ["a", "b", "c"]
        for seed in [1, 7, 42] as [UInt64] {
            var state = seed
            func next(_ bound: Int) -> Int {
                state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                return Int((state >> 33) % UInt64(bound))
            }
            var o = Observations()
            for step in 0 ..< 3000 {
                let action = actions[next(actions.count)]
                o.apply(event(action, targets[next(targets.count)], at: TimeInterval(step * 60)))
                for entry in o.ledger where entry.status == .offered {
                    XCTAssertGreaterThan(entry.offers, 0, "seed \(seed) step \(step): \(entry.id) on offer, never offered")
                }
            }
        }
    }

    func testTheStatusIsSavedAsTheWordItAlwaysWas() throws {
        let entry = Entry(id: "shorten:b x", kind: "shorten", target: "b x", predictedSecondsPerWeek: 171,
                          firstOfferedWeek: 1, lastOfferedWeek: 1, offers: 1, status: .never)
        let json = try XCTUnwrap(String(data: JSONEncoder().encode(entry), encoding: .utf8))
        XCTAssertTrue(json.contains(#""status":"never""#), json)
        for word in ["offered", "accepted", "never"] {
            let old = json.replacingOccurrences(of: #""status":"never""#, with: #""status":"\#(word)""#)
            let read = try JSONDecoder().decode(Entry.self, from: Data(old.utf8))
            XCTAssertEqual(read.status.word, word)
        }
    }

    private static let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Compatibility/observations/0.59.0/ledger.json")

    func testTheLedgerTheStringEraWroteStillLoads() throws {
        let data = try Data(contentsOf: Self.fixture)
        let read = try JSONDecoder().decode(Observations.self, from: data)
        XCTAssertEqual(read.version, Observations.currentVersion)
        XCTAssertEqual(read.ledger.map(\.status), [.offered, .accepted, .never])
        XCTAssertEqual(read.ledger.first?.ignores, 1)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        XCTAssertEqual(try String(data: encoder.encode(read), encoding: .utf8),
                       String(data: data, encoding: .utf8), "written back byte for byte")
    }

    func testAStatusThisBuildDoesNotKnowLosesNothing() throws {
        let text = try String(contentsOf: Self.fixture, encoding: .utf8)
            .replacingOccurrences(of: #""status" : "never""#, with: #""status" : "parked""#)
        let read = try JSONDecoder().decode(Observations.self, from: Data(text.utf8))
        XCTAssertEqual(read.ledger.count, 3, "every entry loads")
        XCTAssertEqual(read.ledger.last?.status, .other("parked"))
        XCTAssertEqual(read.addresses, try JSONDecoder().decode(Observations.self, from: Data(contentsOf: Self.fixture)).addresses)
        let written = try XCTUnwrap(String(data: JSONEncoder().encode(read.ledger.last), encoding: .utf8))
        XCTAssertTrue(written.contains(#""status":"parked""#), "the word is kept")
        guard case .to(.some(.offered), _) = Entry.transition(from: .other("parked"), on: .offered),
              case .stay = Entry.transition(from: .other("parked"), on: .ignored),
              case .to(.some(.never), _) = Entry.transition(from: .other("parked"), on: .never)
        else {
            return XCTFail("an unknown status moves as any status does")
        }
    }
}
