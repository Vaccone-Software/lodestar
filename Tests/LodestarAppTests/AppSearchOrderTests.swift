import Foundation
@testable import LodestarNavigator
import XCTest

final class AppSearchOrderTests: XCTestCase {
    private func app(_ name: String, running: Bool = false) -> AppIndex.Entry {
        AppIndex.Entry(name: name, url: URL(fileURLWithPath: "/Applications/\(name).app"),
                       isRunning: running, pid: nil, bundleID: "test.\(name)")
    }

    private func names(_ query: String, _ entries: [AppIndex.Entry],
                       usage: [String: Double] = [:], limit: Int = 8) -> [String]
    {
        AppIndex.ranked(query, in: entries, usageBoost: { usage[$0 ?? ""] ?? 0 }, limit: limit).map(\.name)
    }

    func testNothingTypedIsUsageThenRunningThenName() {
        let entries = [app("Zed"), app("Safari", running: true), app("Mail"), app("Notes")]
        XCTAssertEqual(names("", entries, usage: ["test.Notes": 3]), ["Notes", "Safari", "Mail", "Zed"])
    }

    func testABetterMatchBeatsHeavierUse() {
        let entries = [app("Pixelmator"), app("Proton Mail")]
        XCTAssertEqual(names("pm", entries, usage: ["test.Pixelmator": 6]), ["Proton Mail", "Pixelmator"],
                       "initials outrank scattered letters, however often the scattered one is used")
    }

    func testUseDecidesBetweenEqualMatches() {
        let entries = [app("Signal"), app("Slack"), app("Spotify")]
        XCTAssertEqual(names("s", entries, usage: ["test.Spotify": 2]).first, "Spotify")
        XCTAssertEqual(names("s", entries).first, "Signal", "and with no use, the name")
    }

    func testOneSwappedPairStillFindsTheApp() {
        XCTAssertEqual(names("ldo", [app("Mail"), app("Lodestar")]), ["Lodestar"])
    }

    func testAnAccentIsNotNeededToFindIt() {
        XCTAssertEqual(names("cafe", [app("Café Notes"), app("Calendar")]), ["Café Notes"])
    }

    func testTheLimitIsTheTopOfTheFullOrder() {
        let entries = ["Safari", "Signal", "Slack", "Spotify", "Steam"].map { app($0) }
        XCTAssertEqual(names("s", entries, limit: 2), Array(names("s", entries).prefix(2)))
    }
}
