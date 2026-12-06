@testable import LodestarCore
import XCTest

final class FuzzyTests: XCTestCase {
    func testNonMatchIsNil() {
        XCTAssertNil(Fuzzy.score(query: "xyz", candidate: "Slack"))
    }

    func testSubsequenceMatches() {
        XCTAssertNotNil(Fuzzy.score(query: "slk", candidate: "Slack"))
        XCTAssertNotNil(Fuzzy.score(query: "gh", candidate: "Ghostty"))
        XCTAssertNotNil(Fuzzy.score(query: "pm", candidate: "Proton Mail"))
    }

    func testPrefixBeatsScattered() {
        let ranked = Fuzzy.rank(
            query: "s",
            candidates: ["Slack", "Finder", "Visual Studio Code"],
            key: { $0 },
        )
        XCTAssertEqual(ranked.first, "Slack")
        XCTAssertFalse(ranked.contains("Finder"))
    }

    func testWordInitialsRankHighly() throws {
        let score = try XCTUnwrap(Fuzzy.score(query: "pm", candidate: "Proton Mail"))
        let scattered = try XCTUnwrap(Fuzzy.score(query: "pm", candidate: "Pixelmator"))
        XCTAssertGreaterThan(score, scattered)
    }

    func testShorterNameWinsTies() {
        let ranked = Fuzzy.rank(query: "music", candidates: ["Music", "Amazon Music Player"], key: { $0 })
        XCTAssertEqual(ranked.first, "Music")
    }

    func testEmptyQueryMatchesEverything() {
        XCTAssertNotNil(Fuzzy.score(query: "", candidate: "Anything"))
    }

    func testAOneLetterTitleEarnsNothingAgainstALongTarget() {
        XCTAssertEqual(Fuzzy.titleAffinity(of: "a", against: "Asana — Customer Portal"), 0)
        XCTAssertEqual(Fuzzy.titleAffinity(of: "x", against: "Inbox • someone@example.com"), 0)
    }

    func testTheRealWindowOutranksTheOneLetterOne() {
        let target = "Asana — Customer Portal"
        XCTAssertGreaterThan(Fuzzy.titleAffinity(of: "Asana — Customer Portal", against: target),
                             Fuzzy.titleAffinity(of: "a", against: target))
    }

    func testTheTiersAreOrdered() {
        let target = "Inbox • rvaccone@example.com"
        let exact = Fuzzy.titleAffinity(of: target, against: target)
        let contained = Fuzzy.titleAffinity(of: "Inbox • rvaccone@example.com — Outlook", against: target)
        let prefixed = Fuzzy.titleAffinity(of: "Inbox is a place I visit", against: target)
        let unrelated = Fuzzy.titleAffinity(of: "Slack", against: target)
        XCTAssertGreaterThan(exact, contained)
        XCTAssertGreaterThan(contained, prefixed)
        XCTAssertGreaterThan(prefixed, unrelated)
        XCTAssertEqual(unrelated, 0)
    }

    func testContainmentIsSymmetricAboveTheFloorAndSilentBelowIt() {
        XCTAssertGreaterThan(Fuzzy.titleAffinity(of: "Release notes", against: "Release notes — draft"), 0)
        XCTAssertGreaterThan(Fuzzy.titleAffinity(of: "Release notes — draft", against: "Release notes"), 0)
        XCTAssertEqual(Fuzzy.titleAffinity(of: "abc", against: "abcdef"), 0)
    }

    func testAPrefixMustReachTheFloorToo() {
        XCTAssertEqual(Fuzzy.titleAffinity(of: "Zoo", against: "Zoom Meeting"), 0)
        XCTAssertGreaterThan(Fuzzy.titleAffinity(of: "Zoom Meeting 42", against: "Zoom Meeting 91"), 0)
    }

    func testALongerOverlapOutranksAShorterOne() {
        let target = "Customer Portal Release"
        XCTAssertGreaterThan(
            Fuzzy.titleAffinity(of: "Customer Portal Release — 2026", against: target),
            Fuzzy.titleAffinity(of: "Customer Portal Release", against: "Customer Portal Rel"),
        )
    }

    func testAnEmptyTitleNeverMatches() {
        XCTAssertEqual(Fuzzy.titleAffinity(of: "", against: "Anything"), 0)
        XCTAssertEqual(Fuzzy.titleAffinity(of: "Anything", against: ""), 0)
        XCTAssertEqual(Fuzzy.titleAffinity(of: "", against: ""), 0)
    }

    func testExactIsCaseInsensitive() {
        XCTAssertEqual(Fuzzy.titleAffinity(of: "slack — xonar", against: "Slack — Xonar"),
                       Fuzzy.titleAffinity(of: "Slack — Xonar", against: "Slack — Xonar"))
    }

    func testTierOrderingSurvivesAPathologicalTitle() {
        let huge = String(repeating: "x", count: 3000)
        let contained = Fuzzy.titleAffinity(of: huge, against: huge + "!")
        let exact = Fuzzy.titleAffinity(of: "same", against: "same")
        let prefixed = Fuzzy.titleAffinity(of: huge, against: String(repeating: "x", count: 2000) + "zz")
        XCTAssertGreaterThan(exact, contained)
        XCTAssertGreaterThan(contained, prefixed)
        XCTAssertGreaterThan(prefixed, 0)
    }

    func testTheOrderIsTotalAndRepeatable() {
        let target = "Brave Browser"
        let scores = (0 ..< 50).map { _ in Fuzzy.titleAffinity(of: "Brave Browser", against: target) }
        XCTAssertEqual(Set(scores).count, 1)
    }
}
