@testable import LodestarConfig
@testable import LodestarCore
import XCTest

final class ClickRouterTests: XCTestCase {
    private let personal = BrowserProfile(browser: .brave, display: "Personal")
    private let work = BrowserProfile(browser: .chrome, display: "Work")

    private func context(routes: [String: String] = ["x.com": "personal", "acme": "work"],
                         enabled: Bool = true,
                         links: [Config.WebLink] = [],
                         defaultBrowser: DefaultBrowser = .unset,
                         mostRecent: BrowserProfile? = nil) -> WebContext
    {
        WebContext(links: links, routes: routes,
                   profiles: ["personal": personal, "work": work],
                   defaultBrowser: defaultBrowser, mostRecent: mostRecent, handlesClicks: enabled)
    }

    func testARuleDiverts() {
        XCTAssertEqual(ClickRouter.route("https://x.com/friend/status/1", in: context()),
                       .profile(personal, pattern: "x.com"))
        XCTAssertEqual(ClickRouter.route("https://app.acme.dev/board", in: context()),
                       .profile(work, pattern: "acme"))
    }

    func testNoRuleMeansNothingHappens() {
        XCTAssertEqual(ClickRouter.route("https://stripe.com/docs", in: context()), .passThrough)
        XCTAssertEqual(ClickRouter.route("https://example.com", in: context(routes: [:])),
                       .passThrough)
    }

    func testAnUnroutedLinkNeverGuesses() {
        let lastUsed = context(routes: [:], defaultBrowser: .browser(.chrome, profileKey: nil),
                               mostRecent: personal)
        XCTAssertEqual(ClickRouter.route("https://stripe.com", in: lastUsed), .passThrough)
        let unset = context(routes: [:], mostRecent: personal)
        XCTAssertEqual(ClickRouter.route("https://stripe.com", in: unset), .passThrough)
    }

    func testAChosenDefaultProfileTakesWhatNoRuleMatches() {
        let chosen = context(defaultBrowser: .browser(.chrome, profileKey: "work"))
        XCTAssertEqual(ClickRouter.route("https://stripe.com", in: chosen), .defaultProfile(work))
        XCTAssertEqual(ClickRouter.route("https://x.com/a", in: chosen), .profile(personal, pattern: "x.com"))
        let standingDown = context(enabled: false, defaultBrowser: .browser(.chrome, profileKey: "work"))
        XCTAssertEqual(ClickRouter.route("https://stripe.com", in: standingDown), .passThrough)
        let gone = context(defaultBrowser: .browser(.chrome, profileKey: "deleted"))
        XCTAssertEqual(ClickRouter.route("https://stripe.com", in: gone), .passThrough,
                       "a default profile the browser no longer has strands nothing")
    }

    func testNamedLinksDoNotParticipate() {
        let withLink = context(routes: [:],
                               links: [Config.WebLink(name: "yt", url: "youtube.com",
                                                      profileKey: "work")])
        XCTAssertEqual(ClickRouter.route("https://youtube.com/watch?v=1", in: withLink),
                       .passThrough)
    }

    func testStandingDownPassesEverythingThrough() {
        XCTAssertEqual(ClickRouter.route("https://x.com/anything", in: context(enabled: false)),
                       .passThrough)
    }

    func testOnlyTheWebIsOurs() {
        for url in ["file:///Users/vac/notes.txt", "mailto:someone@example.com",
                    "zoommtg://zoom.us/join?confno=1", "javascript:alert(1)",
                    "data:text/html,<h1>x.com</h1>", "x.com/no-scheme"]
        {
            XCTAssertEqual(ClickRouter.route(url, in: context()), .passThrough, url)
        }
        XCTAssertEqual(ClickRouter.route("HTTPS://X.COM/a", in: context()),
                       .profile(personal, pattern: "x.com"))
    }

    func testARuleNamingAMissingProfileStrandsNothing() {
        let stale = context(routes: ["x.com": "deleted-profile"])
        XCTAssertEqual(ClickRouter.route("https://x.com/a", in: stale), .passThrough)
    }

    func testLongestPatternWinsAsItDoesEverywhereElse() {
        let overlapping = context(routes: ["youtube": "work", "music.youtube": "personal"])
        XCTAssertEqual(ClickRouter.route("https://youtube.com/feed", in: overlapping),
                       .profile(work, pattern: "youtube"))
        XCTAssertEqual(ClickRouter.route("https://music.youtube.com/playlist", in: overlapping),
                       .profile(personal, pattern: "music.youtube"))
    }

    func testTheURLIsNeverRewritten() {
        let awkward = "https://x.com/search?q=a%20b&t=1#frag/../%2E%2E"
        guard case let .profile(_, pattern) = ClickRouter.route(awkward, in: context()) else {
            return XCTFail("expected a route")
        }
        XCTAssertEqual(pattern, "x.com")
    }

    func testTheSelfCheckPassesForABuildThatRoutes() {
        XCTAssertTrue(ClickRouter.selfCheck())
    }

    func testTheDecisionIsFreeAtAnyPlausibleScale() {
        let routes = Dictionary(uniqueKeysWithValues: (0 ..< 19).map { ("pattern\($0).example", "work") })
            .merging(["x.com": "personal"]) { a, _ in a }
        let context = context(routes: routes)
        let urls = (0 ..< 10000).map { "https://sub\($0).x.com/path/\($0)?q=\($0)" }
        var diverted = 0
        let (_, elapsed) = ThreadClock.measure {
            for url in urls where ClickRouter.route(url, in: context) != .passThrough {
                diverted += 1
            }
        }
        let each = elapsed / 10000
        XCTAssertEqual(diverted, 10000)
        XCTAssertLessThan(each, 200.0e-6,
                          "\(String(format: "%.1f", each * 1_000_000))µs per decision")
        print("click routing over 20 rules: "
            + "\(String(format: "%.1f", each * 1_000_000))µs per decision")
    }

    func testTheHandOffRefusesLodestarItself() {
        XCTAssertNil(ClickRouter.handoffBrowser(Lodestar.bundleID))
    }

    func testTheHandOffRefusesNothingRecorded() {
        XCTAssertNil(ClickRouter.handoffBrowser(""))
    }

    func testTheHandOffKeepsARealBrowser() {
        XCTAssertEqual(ClickRouter.handoffBrowser("com.brave.Browser"), "com.brave.Browser")
        XCTAssertEqual(ClickRouter.handoffBrowser("com.apple.Safari"), "com.apple.Safari")
    }

    func testTheSelfCheckCoversTheRefusal() {
        XCTAssertTrue(ClickRouter.selfCheck())
    }
}

final class ClickLoopGuardTests: XCTestCase {
    private let link = "https://claude.ai/chat"

    func testOrdinaryClickingIsNeverRefused() {
        var guard1 = ClickLoopGuard()
        for second in stride(from: 0.0, to: 600.0, by: 30.0) {
            XCTAssertTrue(guard1.admit(link, at: second), "at \(second)s")
            XCTAssertTrue(guard1.admit("https://example.com/\(second)", at: second))
        }
    }

    func testAHumanBeingImpatientIsNeverRefused() {
        var loop = ClickLoopGuard()
        for lap in 0 ..< ClickLoopGuard.limit {
            XCTAssertTrue(loop.admit(link, at: Double(lap) * 0.25), "lap \(lap)")
        }
    }

    func testACircuitIsCutOnceAndStaysCut() {
        var loop = ClickLoopGuard()
        var admitted = 0
        for lap in 0 ..< 5000 where loop.admit(link, at: Double(lap) * 0.008) {
            admitted += 1
        }
        XCTAssertEqual(admitted, ClickLoopGuard.limit)
    }

    func testTheRefusalAgesOut() {
        var loop = ClickLoopGuard()
        var last = 0.0
        for lap in 0 ... ClickLoopGuard.limit {
            last = Double(lap) * 0.008
            _ = loop.admit(link, at: last)
        }
        XCTAssertFalse(loop.admit(link, at: last + 0.008))
        XCTAssertFalse(loop.admit(link, at: last + ClickLoopGuard.window - 0.5))
        XCTAssertTrue(loop.admit(link, at: last + ClickLoopGuard.window * 2))
    }

    func testOneLoopingLinkDoesNotBlockTheRest() {
        var loop = ClickLoopGuard()
        for lap in 0 ... (ClickLoopGuard.limit * 3) {
            _ = loop.admit(link, at: Double(lap) * 0.008)
        }
        XCTAssertFalse(loop.admit(link, at: 0.5))
        XCTAssertTrue(loop.admit("https://insight.xonar.com", at: 0.5))
    }

    func testTheTableDoesNotGrowWithOrdinaryBrowsing() {
        var loop = ClickLoopGuard()
        for lap in 0 ..< 2000 {
            XCTAssertTrue(loop.admit("https://example.com/\(lap)", at: Double(lap) * 30))
        }
        XCTAssertEqual(loop.tracked, 1)
    }
}
