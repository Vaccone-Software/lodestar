@testable import LodestarClipboard
@testable import LodestarConfig
@testable import LodestarCore
@testable import LodestarEngine
@testable import LodestarRecords
import XCTest

final class HardeningTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_700_000_000)

    func testDuplicateCalendarSpellingsDoNotTrap() {
        let resolved = Meetings.mappedProfile(
            calendar: "work", account: nil,
            mappings: ["Work": "brave:A", "work": "brave:B"],
        )
        XCTAssertNotNil(resolved)
        XCTAssertTrue(["brave:A", "brave:B"].contains(resolved?.profile ?? ""))
    }

    func testDuplicateElementIdsDoNotTrap() {
        var core = SelectCore(elements: [
            SelectCore.Element(id: 0, text: "left pane"),
            SelectCore.Element(id: 0, text: "right pane"),
        ], alphabet: "asdf")
        _ = core.key("p", shift: false)
        XCTAssertEqual(core.query, "p", "a harvest quirk is survivable")
    }

    func testATableKeyCannotSwallowAnExistingLeaf() throws {
        let root = try Json.parse(#"{"graph": {"E": "Excel", "e": {"o": "Outlook"}}}"#)
        var problems: [String] = []
        let node = try GraphNode.build(from: XCTUnwrap(root.value(at: ["graph"])?.table),
                                       path: "", problems: &problems)
        guard case let .leaf(target) = node.resolve(["e"]) else {
            return XCTFail("the first binding holds")
        }
        XCTAssertEqual(target.label, "Excel")
        XCTAssertTrue(problems.contains { $0.contains("bound twice") },
                      "the collision is reported, not swallowed")
    }

    private func chainEvent(_ letters: [String], at date: Date) -> ObservationEvent {
        var event = ObservationEvent(t: date, kind: .chain)
        event.chain = letters
        event.gaps = [0.4]
        return event
    }

    func testObservedWeeksOutlivesThePrunedRing() {
        var o = Observations()
        for week in 0 ..< 20 {
            o.apply(chainEvent(["w"], at: start.addingTimeInterval(Double(week) * 604_800)))
        }
        let now = start.addingTimeInterval(19 * 604_800)
        XCTAssertEqual(o.activeWeeks(address: ["w"]), Observations.weekCap,
                       "the gate saturates with the ring — that is its job")
        XCTAssertEqual(o.observedWeeks(address: ["w"], now: now), 20,
                       "the denominator does not: twenty weeks is twenty weeks")
    }

    func testLegacyRecordsFallBackToActiveWeeks() throws {
        var o = Observations()
        o.apply(chainEvent(["w"], at: start))
        var record = try XCTUnwrap(o.addresses["w"])
        record.firstWeek = nil
        o.addresses["w"] = record
        XCTAssertEqual(o.observedWeeks(address: ["w"], now: start), 1,
                       "no first week on file — the old reading, not a crash")
    }

    func testRouteChipCountsOnlyChosenOpens() {
        var o = Observations()
        func web(_ profile: String, times: Int) {
            for _ in 0 ..< times {
                var event = ObservationEvent(t: start, kind: .web)
                event.host = "github.com"
                event.profile = profile
                event.source = "clicked"
                o.apply(event)
            }
        }
        web("pass", times: 40)
        web("work", times: 9)
        web("personal", times: 1)
        let rec = Recommendation(kind: .route, target: "github.com",
                                 detail: "", secondsPerWeek: 12, probability: 0.9,
                                 evidence: [],
                                 edit: .addRoute(pattern: "github.com", profileKey: "work"))
        let chip = Coach.chip(for: rec, observations: o)
        XCTAssertTrue(chip.evidence.contains("9 of 10"),
                      "the chip prices the same population the advisor did — "
                          + "pass-throughs chose nothing")
    }

    func testRetireWaitsOnTheBindingsAgeNotTheStores() {
        var o = Observations()
        o.apply(chainEvent(["a"], at: start.addingTimeInterval(-26 * 604_800)))
        let now = start
        var added = ObservationEvent(t: now.addingTimeInterval(-2 * 86400), kind: .epoch)
        added.address = "q"
        added.change = "added"
        added.epoch = 1
        let fresh = Advisor.Context(
            observations: o, events: [added],
            leaves: [Advisor.Leaf(chain: ["q"], label: "Linear", value: "Linear")],
            now: now,
        )
        XCTAssertTrue(Advisor.retireCandidates(fresh).isEmpty,
                      "two days old is not four weeks unused")
        let aged = Advisor.Context(
            observations: o, events: [],
            leaves: [Advisor.Leaf(chain: ["q"], label: "Linear", value: "Linear")],
            now: now,
        )
        XCTAssertEqual(Advisor.retireCandidates(aged).count, 1)
    }

    func testSearcherDemandZeroFillsFromFirstSightingToNow() {
        let epoch = Date(timeIntervalSince1970: 2810 * 604_800)
        var events: [ObservationEvent] = []
        for (offset, app) in [(0, "slack"), (5, "slack"), (9, "figma"), (16, "slack")] {
            var event = ObservationEvent(t: epoch.addingTimeInterval(Double(offset) * 86400),
                                         kind: .reach)
            event.app = app
            event.route = "searcher"
            events.append(event)
        }
        let now = epoch.addingTimeInterval(22 * 86400)
        XCTAssertEqual(Demand.weeklySearcherCounts(app: "slack", events: events, now: now),
                       [2, 0, 1, 0], "silence between sightings counts as silence")
        XCTAssertEqual(Demand.weeklySearcherCounts(app: "figma", events: events, now: now),
                       [1, 0, 0], "the series starts at the app's own first week")
    }

    func testMergingKeepsTheHistoryNewestFirst() {
        func clip(_ id: String, at seconds: TimeInterval) -> Clipboard.Clip {
            Clipboard.Clip(id: id, kind: .text,
                           created: start.addingTimeInterval(seconds),
                           sourceBundleID: nil, sourceAppName: nil,
                           preview: id, bytes: 1, pinnedSlot: nil)
        }
        var clips: [Clipboard.Clip] = []
        clips = Clipboard.merging(clips, with: clip("a", at: 0))
        clips = Clipboard.merging(clips, with: clip("b", at: 10))
        clips = Clipboard.merging(clips, with: clip("c", at: 20))
        clips = Clipboard.merging(clips, with: clip("a", at: 30))
        let recents = Clipboard.recents(clips)
        XCTAssertEqual(recents.map(\.id), ["a", "c", "b"])
        XCTAssertEqual(recents.map(\.created), recents.map(\.created).sorted(by: >),
                       "newest-first holds by construction, so no sort is owed")
    }

    func testSnapshotSeesEverythingAppendedBeforeIt() {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("hardening-\(UUID().uuidString)")
        let log = SealedFixture.eventLog(dir.appendingPathComponent("events.jsonl"))
        defer { log.clear() }
        log.append(ObservationEvent(t: start, kind: .verb))
        log.append(ObservationEvent(t: start, kind: .verb))
        XCTAssertEqual(log.snapshot().count, 2,
                       "the io queue is FIFO: appends land before the read")
        log.flushSoon()
        XCTAssertEqual(log.readAll().count, 2,
                       "a scheduled flush is ordered before the next read too")
        log.clear()
        XCTAssertEqual(log.snapshot().count, 0)
    }

    func testSettingsNumericBoundsAgreeWithTheSchema() {
        let rows = SettingsModel.catalog(config: Config(), machine: .init())
            .flatMap(\.rows)
        for (path, unitScale) in [("scroll.speed", 1.0), ("clipboard.max-size-mb", 1.0)] {
            guard let row = rows.first(where: { $0.path == path }),
                  case let .number(_, min, max, _) = row.control,
                  let schema = ConfigSchemaWalk.bounds(at: path.split(separator: ".").map(String.init))
            else { return XCTFail("row or schema missing for \(path)") }
            XCTAssertEqual(Double(min) * unitScale, schema.min, "\(path) min drifted")
            XCTAssertEqual(Double(max) * unitScale, schema.max, "\(path) max drifted")
        }
    }
}
