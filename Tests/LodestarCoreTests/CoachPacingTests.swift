@testable import LodestarRecords
import XCTest

final class CoachPacingTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_700_000_000)

    private func shortenRec(_ target: String, seconds: Double,
                            probability: Double = 0.97) -> Recommendation
    {
        Recommendation(kind: .shorten, target: target,
                       detail: "\(target) has earned a shorter address",
                       secondsPerWeek: seconds, probability: probability,
                       evidence: [],
                       edit: .bindTarget(chain: ["x"], target: "brave (xonar)"))
    }

    private func observations(_ entries: [Observations.LedgerEntry]) -> Observations {
        var o = Observations()
        o.ledger = entries
        return o
    }

    func testATrivialSuggestionIsNeverOffered() {
        let rec = shortenRec("e p", seconds: 6, probability: 1.0)
        XCTAssertNil(Coach.standingOffer(observations: observations([]),
                                         recommendations: [rec], now: start))
    }

    func testTheFloorAppliesLongAfterTheDebut() {
        let spent = Observations.LedgerEntry(
            id: "shorten:v z", kind: "shorten", target: "v z",
            predictedSecondsPerWeek: 40, firstOfferedWeek: 2950,
            lastOfferedWeek: 2950, offers: 3, status: .offered,
        )
        let rec = shortenRec("e p", seconds: 6)
        XCTAssertNil(Coach.standingOffer(observations: observations([spent]),
                                         recommendations: [rec], now: start))
    }

    func testAWorthwhileSuggestionStillStands() {
        let rec = shortenRec("b x", seconds: 171)
        XCTAssertEqual(Coach.standingOffer(observations: observations([]),
                                           recommendations: [rec], now: start)?.target,
                       "b x")
    }

    func testTheDebutStillWantsMoreThanTheFloor() {
        let rec = shortenRec("v z", seconds: 20)
        XCTAssertGreaterThan(rec.secondsPerWeek, Coach.offerFloorSecondsPerWeek)
        XCTAssertLessThan(rec.secondsPerWeek, Coach.debutFloorSecondsPerWeek)
        XCTAssertNil(Coach.standingOffer(observations: observations([]),
                                         recommendations: [rec], now: start))
    }

    func testARetirementIsNotJudgedByTheSecondsFloor() {
        let retire = Recommendation(
            kind: .retire, target: "q w",
            detail: "star Q W has never been typed",
            secondsPerWeek: 0, probability: 0.95, evidence: [],
            edit: .removeChain(chain: ["q", "w"]),
        )
        let spent = Observations.LedgerEntry(
            id: "shorten:v z", kind: "shorten", target: "v z",
            predictedSecondsPerWeek: 40, firstOfferedWeek: 2950,
            lastOfferedWeek: 2950, offers: 3, status: .offered,
        )
        XCTAssertEqual(Coach.standingOffer(observations: observations([spent]),
                                           recommendations: [retire], now: start)?.kind,
                       .retire)
    }

    func testTheFloorSitsBelowTheDebutBar() {
        XCTAssertLessThan(Coach.offerFloorSecondsPerWeek, Coach.debutFloorSecondsPerWeek)
    }

    func testAChipThatStoodItsWholeLifeGetsTheLongLeash() {
        XCTAssertEqual(Coach.retryDays(channelOffers: 4, thisOffers: 2, stoodFull: true),
                       Coach.ignoredRetryDays)
    }

    func testAChipTakenEarlyKeepsTheShortLeash() {
        XCTAssertEqual(Coach.retryDays(channelOffers: 4, thisOffers: 2, stoodFull: false),
                       Coach.retryCooldownDays)
    }

    func testAFullStandingOverridesTheDebutShortcut() {
        XCTAssertEqual(Coach.retryDays(channelOffers: 1, thisOffers: 1, stoodFull: true),
                       Coach.ignoredRetryDays)
        XCTAssertEqual(Coach.retryDays(channelOffers: 1, thisOffers: 1, stoodFull: false),
                       Coach.debutRetryDays)
    }

    func testBeingIgnoredBuysMoreQuietThanBeingMissed() {
        XCTAssertGreaterThan(Coach.ignoredRetryDays, Coach.retryCooldownDays)
        XCTAssertGreaterThan(Coach.ignoredRetryDays, Coach.debutRetryDays)
    }

    func testTheMomentGateHoldsAnIgnoredSuggestionLonger() {
        let twoAndAHalfDays: TimeInterval = 2.5 * 86400
        let stood = Coach.Moment(sinceThisOffered: twoAndAHalfDays,
                                 channelOffers: 4, thisOffers: 2, thisStoodFull: true)
        XCTAssertEqual(Coach.hold(stood), .retryCooldown)

        let missed = Coach.Moment(sinceThisOffered: twoAndAHalfDays,
                                  channelOffers: 4, thisOffers: 2, thisStoodFull: false)
        XCTAssertEqual(Coach.hold(missed), .speak)
    }

    func testAFullStandingIsRecordedWithoutAnsweringTheOffer() {
        var o = Observations()
        let rec = shortenRec("b x", seconds: 171)
        var offered = ObservationEvent(t: start, kind: .coach)
        offered.action = "offered"
        offered.rec = rec.kind.rawValue
        offered.app = rec.target
        offered.seconds = rec.secondsPerWeek
        o.apply(offered)

        var ignored = ObservationEvent(t: start.addingTimeInterval(60), kind: .coach)
        ignored.action = "ignored"
        ignored.rec = rec.kind.rawValue
        ignored.app = rec.target
        o.apply(ignored)

        let entry = o.ledger.first { $0.id == "shorten:b x" }
        XCTAssertEqual(entry?.lastShowingStood, true)
        XCTAssertEqual(entry?.ignores, 1)
        XCTAssertEqual(entry?.status, .offered)
        XCTAssertEqual(entry?.offers, 1)
        XCTAssertNil(entry?.lastAnsweredAt)
    }

    func testANewShowingClearsTheFlag() {
        var o = Observations()
        for (offset, action) in [(0.0, "offered"), (60.0, "ignored"), (86400.0, "offered")] {
            var event = ObservationEvent(t: start.addingTimeInterval(offset), kind: .coach)
            event.action = action
            event.rec = "shorten"
            event.app = "b x"
            event.seconds = 171
            o.apply(event)
        }
        let entry = o.ledger.first { $0.id == "shorten:b x" }
        XCTAssertEqual(entry?.lastShowingStood, false)
        XCTAssertEqual(entry?.ignores, 1, "the count is history and survives")
        XCTAssertEqual(entry?.offers, 2)
    }

    func testAProvenKindWaitsOutShorterQuiets() {
        var moment = Coach.Moment(sinceAnswered: 2 * 86400)
        XCTAssertEqual(Coach.hold(moment), .answerQuiet, "book rate: three days of quiet")
        moment.pacingScale = 0.5
        XCTAssertEqual(Coach.hold(moment), .speak,
                       "a proven kind is through in a day and a half")
    }

    func testALosingKindWaitsLonger() {
        var moment = Coach.Moment(sinceAnswered: 3.5 * 86400)
        XCTAssertEqual(Coach.hold(moment), .speak)
        moment.pacingScale = 1.5
        XCTAssertEqual(Coach.hold(moment), .answerQuiet,
                       "the coach's response to no is to get quieter, not louder")
    }

    func testPacingScaleReadsTheLedger() {
        XCTAssertEqual(Coach.pacingScale(observations: observations([]),
                                         kind: .shorten, now: start), 1.0, accuracy: 0.001)
        let never = Observations.LedgerEntry(
            id: "shorten:b x", kind: "shorten", target: "b x",
            predictedSecondsPerWeek: 40, firstOfferedWeek: 0,
            lastOfferedWeek: 0, offers: 1, status: .never, neverWeek: 0,
        )
        XCTAssertGreaterThan(Coach.pacingScale(observations: observations([never]),
                                               kind: .shorten, now: start), 1.0)
        var o = observations([Observations.LedgerEntry(
            id: "shorten:b x", kind: "shorten", target: "b x", chain: "x",
            predictedSecondsPerWeek: 40, firstOfferedWeek: 0,
            lastOfferedWeek: 0, offers: 1, status: .accepted,
            acceptedWeek: Observations.week(start),
        )])
        for i in 0 ..< Coach.bentCompletions {
            var event = ObservationEvent(t: start.addingTimeInterval(Double(i)),
                                         kind: .chain)
            event.chain = ["x"]
            event.gaps = [0.3]
            o.apply(event)
        }
        XCTAssertLessThan(Coach.pacingScale(observations: o, kind: .shorten, now: start),
                          1.0)
    }

    func testShowingWaitScalesWithTheKindsRecord() {
        var o = observations([Observations.LedgerEntry(
            id: "shorten:b x", kind: "shorten", target: "b x", chain: "x",
            predictedSecondsPerWeek: 40, firstOfferedWeek: 0,
            lastOfferedWeek: 0, offers: 1, status: .accepted,
            acceptedWeek: Observations.week(start),
            lastAnsweredAt: start.addingTimeInterval(-1 * 86400),
        )])
        for i in 0 ..< Coach.bentCompletions {
            var event = ObservationEvent(t: start.addingTimeInterval(Double(i)),
                                         kind: .chain)
            event.chain = ["x"]
            event.gaps = [0.3]
            o.apply(event)
        }
        let proven = Coach.showingWait(observations: o,
                                       rec: shortenRec("e p", seconds: 171), now: start)
        let untried = Coach.showingWait(
            observations: o,
            rec: Recommendation(kind: .route, target: "github.com", detail: "",
                                secondsPerWeek: 40, probability: 0.95, evidence: [],
                                edit: .addRoute(pattern: "github.com", profileKey: "work")),
            now: start,
        )
        XCTAssertLessThan(proven, untried,
                          "the kind with a bent curve behind it waits out less of the quiet")
    }

    private func answered(_ id: String, kind: String, status: Observations.LedgerEntry.Status, at: Date) -> Observations.LedgerEntry {
        var entry = Observations.LedgerEntry(
            id: id, kind: kind, target: String(id.split(separator: ":").last ?? ""),
            predictedSecondsPerWeek: 40, firstOfferedWeek: Observations.week(at),
            lastOfferedWeek: Observations.week(at), offers: 1, status: status,
            acceptedWeek: status == .accepted ? Observations.week(at) : nil,
            neverWeek: status == .never ? Observations.week(at) : nil,
        )
        entry.lastAnsweredAt = at
        return entry
    }

    func testEachAcceptInARowHalvesTheQuiets() {
        let day = 86400.0
        let two = observations([
            answered("breath:a + b", kind: "breath", status: .accepted, at: start.addingTimeInterval(-3 * day)),
            answered("breath:c + d", kind: "breath", status: .accepted, at: start.addingTimeInterval(-1 * day)),
        ])
        XCTAssertEqual(Coach.acceptStreak(observations: two), 2)
        XCTAssertEqual(Coach.pacingScale(observations: two, kind: .shorten, now: start),
                       0.25, accuracy: 0.001, "two accepts: a quarter of the book rate")
        let three = observations([
            answered("breath:a + b", kind: "breath", status: .accepted, at: start.addingTimeInterval(-3 * day)),
            answered("breath:c + d", kind: "breath", status: .accepted, at: start.addingTimeInterval(-2 * day)),
            answered("breath:e + f", kind: "breath", status: .accepted, at: start.addingTimeInterval(-1 * day)),
            answered("breath:g + h", kind: "breath", status: .accepted, at: start.addingTimeInterval(-0.5 * day)),
        ])
        XCTAssertEqual(Coach.pacingScale(observations: three, kind: .shorten, now: start),
                       0.125, accuracy: 0.001, "an eighth is the floor, however long the run")
    }

    func testOneNoPutsTheBookRateBack() {
        let day = 86400.0
        let o = observations([
            answered("breath:a + b", kind: "breath", status: .accepted, at: start.addingTimeInterval(-3 * day)),
            answered("breath:c + d", kind: "breath", status: .accepted, at: start.addingTimeInterval(-2 * day)),
            answered("shorten:b x", kind: "shorten", status: .never, at: start.addingTimeInterval(-1 * day)),
        ])
        XCTAssertEqual(Coach.acceptStreak(observations: o), 0, "the newest answer was a no")
        XCTAssertEqual(Coach.pacingScale(observations: o, kind: .breath, now: start),
                       2.0 - Coach.kindWeight(observations: o, kind: .breath, now: start),
                       accuracy: 0.001)
        XCTAssertEqual(Coach.streakScale(observations: o), 1.0)
    }

    func testUndatedAnswersDoNotCountInTheRun() {
        let undated = Observations.LedgerEntry(
            id: "breath:a + b", kind: "breath", target: "a + b",
            predictedSecondsPerWeek: 40, firstOfferedWeek: 0, lastOfferedWeek: 0,
            offers: 1, status: .accepted, acceptedWeek: 0,
        )
        XCTAssertEqual(Coach.acceptStreak(observations: observations([undated])), 0)
    }

    func testAnAcceptedBreathNobodyRecallsIsALoss() {
        let day = 86400.0
        var o = observations([
            answered("breath:brave browser + ghostty", kind: "breath", status: .accepted,
                     at: start.addingTimeInterval(-30 * day)),
        ])
        o.ledger[0].chain = "g"
        XCTAssertEqual(Coach.kindWeight(observations: o, kind: .breath, now: start),
                       0.5 + 1.0 / 3.0, accuracy: 0.001, "four weeks unrecalled: a loss")
        var recall = ObservationEvent(t: start.addingTimeInterval(-20 * day), kind: .reach)
        recall.route = Observations.Route.breath.rawValue
        recall.chain = ["x"]
        recall.apps = ["ghostty", "brave browser", "slack"]
        for _ in 0 ..< Coach.bentBreathRecalls {
            o.apply(recall)
        }
        XCTAssertEqual(Coach.kindWeight(observations: o, kind: .breath, now: start),
                       0.5 + 2.0 / 3.0, accuracy: 0.001,
                       "recalled at any letter, in a layout that grew: taken")
    }

    func testAFreshBreathHoldsTheLearningSlot() {
        var o = observations([
            answered("breath:brave browser + ghostty", kind: "breath", status: .accepted,
                     at: start.addingTimeInterval(-86400)),
        ])
        o.ledger[0].chain = "g"
        XCTAssertTrue(Coach.slotBusy(observations: o, now: start),
                      "one habit at a time: the next breath waits for this one to be used or stall")
    }
}
