import XCTest
@testable import LodestarCore

/// Which profile a destination opens in, and what decided it. The precedence
/// is the whole contract: a pin beats a rule, a rule beats the default
/// profile, the default profile beats the profile you were last in.
final class WebProfilesTests: XCTestCase {
    private let google = BrowserProfile(browser: .brave, display: "Google")
    private let work = BrowserProfile(browser: .chrome, display: "Work")
    private let personal = BrowserProfile(browser: .brave, display: "Personal")

    private func context(routes: [String: String] = [:], fallback: String? = nil,
                         defaultBrowser: Browser? = nil,
                         mostRecent: BrowserProfile? = nil) -> WebContext {
        let profiles = ["google": google, "work": work, "personal": personal]
        var chosen = DefaultBrowser.unset
        if let fallback, let profile = profiles[fallback] {
            chosen = .browser(profile.browser, profileKey: fallback)
        } else if let defaultBrowser {
            chosen = .browser(defaultBrowser, profileKey: nil)
        }
        return WebContext(routes: routes, profiles: profiles, defaultBrowser: chosen, mostRecent: mostRecent)
    }

    func testPinBeatsEverything() {
        let resolved = context(routes: ["youtube": "google"], fallback: "personal",
                              mostRecent: work)
            .resolve(pinned: "work", routedOn: "youtube.com")
        XCTAssertEqual(resolved.profile, work)
        XCTAssertEqual(resolved.source, .pinned)
    }

    func testARuleBeatsTheFallbackAndNamesItsPattern() {
        let resolved = context(routes: ["youtube": "google"], fallback: "personal")
            .resolve(pinned: nil, routedOn: "music.youtube.com/playlist")
        XCTAssertEqual(resolved.profile, google)
        XCTAssertEqual(resolved.source, .route("youtube"))
        XCTAssertEqual(resolved.source.routePattern, "youtube")
        XCTAssertEqual(resolved.source.phrase, "matched youtube")
        XCTAssertEqual(resolved.source.label, "route")
    }

    func testRulesMatchQueriesNotJustHosts() {
        // The reason a search row is worth routing at all.
        let resolved = context(routes: ["acme": "work"])
            .resolve(pinned: nil, routedOn: "acme deploy runbook")
        XCTAssertEqual(resolved.profile, work)
        XCTAssertEqual(resolved.source, .route("acme"))
    }

    func testTheDefaultProfileBeatsLastUsed() {
        let resolved = context(fallback: "personal", mostRecent: work)
            .resolve(pinned: nil, routedOn: "unrouted.com")
        XCTAssertEqual(resolved.profile, personal)
        XCTAssertEqual(resolved.source, .defaultProfile)
    }

    func testLastUsedWhenNoProfileIsChosen() {
        let resolved = context(mostRecent: work)
            .resolve(pinned: nil, routedOn: "unrouted.com")
        XCTAssertEqual(resolved.profile, work)
        XCTAssertEqual(resolved.source, .recent)
        XCTAssertEqual(resolved.source.phrase, "last used")
    }

    /// A default browser keeps an unrouted link in it: the window you were
    /// in last counts only when it is that browser's, and with none open the
    /// answer is still one of its profiles, never another browser's.
    func testTheDefaultBrowserKeepsTheLinkInIt() {
        let elsewhere = context(defaultBrowser: .brave, mostRecent: work)
            .resolve(pinned: nil, routedOn: "unrouted.com")
        XCTAssertEqual(elsewhere.profile.browser, .brave, "Chrome's window is not Brave's last used")
        XCTAssertEqual(elsewhere.source, .none)
        XCTAssertEqual(elsewhere.profile, google)
        let inside = context(defaultBrowser: .brave, mostRecent: personal)
            .resolve(pinned: nil, routedOn: "unrouted.com")
        XCTAssertEqual(inside.profile, personal)
        XCTAssertEqual(inside.source, .recent)
        let chrome = context(defaultBrowser: .chrome).resolve(pinned: nil, routedOn: "x.com")
        XCTAssertEqual(chrome.profile, work)
    }

    func testWithNothingToGoOnItStillNamesSomewhere() {
        // A destination always has somewhere to go, even with no browser open.
        let resolved = context().resolve(pinned: nil, routedOn: "unrouted.com")
        XCTAssertEqual(resolved.source, .none)
        XCTAssertEqual(resolved.profile, google) // alphabetically first display
        // And with no registry at all, something openable rather than nil.
        let bare = WebContext().resolve(pinned: nil, routedOn: "x.com")
        XCTAssertEqual(bare.source, .none)
        XCTAssertEqual(bare.profile.browser, .brave)
    }

    func testAPinToAnUnknownKeyFallsThroughRatherThanFailing() {
        // A renamed profile is flagged at reload; resolution must not die on it.
        let resolved = context(routes: ["youtube": "google"])
            .resolve(pinned: "deleted-profile", routedOn: "youtube.com")
        XCTAssertEqual(resolved.source, .route("youtube"))
    }

    func testProfileKeysAreSortedSoDigitsNeverShuffle() {
        XCTAssertEqual(context().profileKeys, ["google", "personal", "work"])
    }
}
