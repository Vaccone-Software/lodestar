import XCTest
@testable import LodestarCore

/// The browser, then its profiles. One flat list stopped at nine, which on
/// a Mac with Brave, Safari and Firefox left profiles nobody could reach;
/// and Open in reaches every browser on the Mac, profiles or not.
final class ProfilePickerTests: XCTestCase {
    /// The probed Mac: eight Brave profiles, three Safari, two Firefox.
    private let profiles: [String: BrowserProfile] = {
        var all: [String: BrowserProfile] = [:]
        for name in ["Church", "Default", "Google", "Kindora Workspace", "Person 1", "Personal", "Vaccone.com", "Xonar"] {
            all["brave:\(name.lowercased())"] = BrowserProfile(browser: .brave, display: name)
        }
        for name in ["Personal", "Stevens", "YouTube"] {
            all["safari:\(name.lowercased())"] = BrowserProfile(browser: .safari, display: name)
        }
        for name in ["Original profile", "Test Profile"] {
            all["firefox:\(name.lowercased())"] = BrowserProfile(browser: .firefox, display: name)
        }
        return all
    }()

    /// The keys this Mac gave its browsers.
    private let keys: [String: Character] = [
        "com.brave.Browser": "a", "com.apple.Safari": "s", "org.mozilla.firefox": "d",
        "net.mullvad.mullvadbrowser": "f", "org.torproject.torbrowser": "g",
    ]
    private let mullvad = InstalledBrowser(bundleID: "net.mullvad.mullvadbrowser", name: "Mullvad Browser")
    private let tor = InstalledBrowser(bundleID: "org.torproject.torbrowser", name: "Tor Browser")

    func testTheDefaultBrowserComesFirstAndTakesEnter() {
        var picker = ProfilePicker(profiles: profiles, defaultBundleID: "com.apple.Safari", keys: keys, blank: .lastUsed)
        XCTAssertEqual(picker.stage, .browsers)
        XCTAssertEqual(picker.shelves.compactMap(\.browser), [.safari, .brave, .firefox])
        let first = picker.rendering(header: "Open in, once")
        XCTAssertEqual(first.items.map(\.key), ["s", "a", "d"], "each browser's own key, whatever the order")
        XCTAssertEqual(first.items.first?.detail, "default · 3 profiles")
        XCTAssertEqual(picker.handle(.enter), .stay)
        XCTAssertEqual(picker.stage, .profiles(.safari))
        XCTAssertEqual(picker.handle(.enter), .chose(.lastUsed(.safari)), "⏎ again is Last used")
    }

    /// A browser's key is the one this Mac gave it, whichever is the default.
    func testABrowserIsAlwaysItsKey() {
        for defaultID in ["com.brave.Browser", "com.apple.Safari", "org.mozilla.firefox"] {
            var picker = ProfilePicker(profiles: profiles, defaultBundleID: defaultID, keys: keys, blank: .none)
            XCTAssertEqual(picker.handle(.character("d")), .stay)
            XCTAssertEqual(picker.stage, .profiles(.firefox))
            XCTAssertEqual(picker.handle(.character("2")), .chose(.profile("firefox:test profile")))
        }
    }

    /// A browser this Mac has not given a key yet takes the next free one
    /// of the home row, never one already given.
    func testKeysComeFromTheHomeRowAndAreKept() {
        XCTAssertEqual(BrowserKeys.assign([:], to: ["x", "y", "z"]), ["x": "a", "y": "s", "z": "d"])
        let kept = BrowserKeys.assign(["old": "a", "y": "s"], to: ["x", "y"])
        XCTAssertEqual(kept["x"], "d", "a and s are taken, even by a browser not here now")
        XCTAssertEqual(kept["y"], "s")
        XCTAssertEqual(kept["old"], "a", "a key once given is never taken back")
        XCTAssertEqual(Set(BrowserKeys.order).count, BrowserKeys.order.count)
        XCTAssertFalse(BrowserKeys.order.contains { $0.isNumber }, "digits are profiles'")
        let fresh = ProfilePicker(profiles: profiles, apps: [mullvad], defaultBundleID: nil, blank: .lastUsed)
        XCTAssertEqual(fresh.shelves.compactMap(\.key), ["a", "s", "d", "f"])
    }

    /// Every one of Brave's eight is reachable, and a browser with more
    /// than nine runs on into letters rather than stopping.
    func testNothingIsOutOfReach() {
        var picker = ProfilePicker(profiles: profiles, defaultBundleID: "com.brave.Browser", keys: keys, blank: .none)
        _ = picker.handle(.character("a"))
        let shown = picker.rendering(header: "x").items
        XCTAssertEqual(shown.map(\.title), ["Church", "Default", "Google", "Kindora Workspace", "Person 1",
                                            "Personal", "Vaccone.com", "Xonar"])
        XCTAssertEqual(picker.handle(.character("8")), .chose(.profile("brave:xonar")))

        var many: [String: BrowserProfile] = [:]
        for index in 1...12 {
            many["brave:p\(index)"] = BrowserProfile(browser: .brave, display: String(format: "P%02d", index))
        }
        var long = ProfilePicker(profiles: many, defaultBundleID: "com.brave.Browser", blank: .none)
        XCTAssertEqual(long.stage, .profiles(.brave), "one browser and nothing else skips straight to its profiles")
        XCTAssertEqual(long.rendering(header: "x").items.map(\.key).suffix(3), ["a", "b", "c"])
        XCTAssertEqual(long.handle(.character("c")), .chose(.profile("brave:p12")))
    }

    func testDeleteGoesBackAndEscapeCancels() {
        var picker = ProfilePicker(profiles: profiles, defaultBundleID: "com.brave.Browser", keys: keys, blank: .none)
        _ = picker.handle(.character("s"))
        XCTAssertEqual(picker.handle(.delete), .stay)
        XCTAssertEqual(picker.stage, .browsers)
        XCTAssertEqual(picker.handle(.character("q")), .stay, "a key no browser has does nothing")
        XCTAssertEqual(picker.handle(.escape), .cancelled)
        var deep = ProfilePicker(profiles: profiles, defaultBundleID: "com.brave.Browser", keys: keys, blank: .none)
        _ = deep.handle(.character("s"))
        XCTAssertEqual(deep.handle(.character("9")), .stay, "past Safari's three, nothing")
        XCTAssertEqual(deep.handle(.escape), .cancelled)
    }

    /// A link may follow the rules instead of a pin: 0 on either step. A
    /// rule has to name a profile, so ⏎ on its profiles chooses nothing and
    /// goes back to the card, as the list always did.
    func testBlanks() {
        var link = ProfilePicker(profiles: profiles, defaultBundleID: "com.brave.Browser", keys: keys,
                                 blank: .inherit, current: .inherit)
        XCTAssertEqual(link.rendering(header: "x").items.first?.title, "Inherit")
        XCTAssertEqual(link.rendering(header: "x").items.first?.selected, true)
        XCTAssertEqual(link.handle(.character("0")), .chose(.inherit))
        var rule = ProfilePicker(profiles: profiles, defaultBundleID: "com.brave.Browser", keys: keys, blank: .none)
        _ = rule.handle(.enter)
        XCTAssertEqual(rule.handle(.character("0")), .stay)
        XCTAssertEqual(rule.handle(.enter), .cancelled)
    }

    func testTheCurrentChoiceIsMarkedOnBothSteps() {
        var picker = ProfilePicker(profiles: profiles, defaultBundleID: "com.brave.Browser", keys: keys,
                                   blank: .none, current: .profile("safari:stevens"))
        XCTAssertEqual(picker.rendering(header: "x").items.filter(\.selected).map(\.title), ["Safari"])
        _ = picker.handle(.character("s"))
        XCTAssertEqual(picker.rendering(header: "x").items.filter(\.selected).map(\.title), ["Stevens"])
    }

    // MARK: - Browsers with no profiles to choose

    /// Mullvad and Tor are listed after the profile browsers, by name, and
    /// choosing one is choosing it: no second step.
    func testABrowserWithoutProfilesIsChosenAtOnce() {
        var picker = ProfilePicker(profiles: profiles, apps: [tor, mullvad], defaultBundleID: "com.brave.Browser",
                                   keys: keys, blank: .lastUsed, current: .app("org.torproject.torbrowser"))
        let first = picker.rendering(header: "x").items
        XCTAssertEqual(first.map(\.title), ["Brave", "Safari", "Firefox", "Mullvad Browser", "Tor Browser"])
        XCTAssertEqual(first.last?.detail, nil, "no count of profiles it has none of")
        XCTAssertEqual(first.filter(\.selected).map(\.title), ["Tor Browser"])
        XCTAssertEqual(picker.handle(.character("f")), .chose(.app("net.mullvad.mullvadbrowser")))
    }

    /// The default may be one of them: ⏎ chooses it at once.
    func testEnterTakesADefaultThatHasNoProfiles() {
        var picker = ProfilePicker(profiles: profiles, apps: [mullvad], defaultBundleID: mullvad.bundleID,
                                   keys: keys, blank: .lastUsed)
        XCTAssertEqual(picker.rendering(header: "x").items.first?.detail, "default")
        XCTAssertEqual(picker.handle(.enter), .chose(.app(mullvad.bundleID)))
    }

    /// A browser whose profiles macOS keeps from Lodestar is offered as it
    /// is, rather than as profiles that would not open.
    func testAnUnreadableBrowserIsOfferedAsItIs() {
        let firefox = InstalledBrowser(bundleID: "org.mozilla.firefox", name: "Firefox")
        var picker = ProfilePicker(profiles: profiles, apps: [firefox], unreadable: [.firefox],
                                   defaultBundleID: "com.brave.Browser", keys: keys, blank: .lastUsed)
        let shelf = picker.shelves.first { $0.bundleID == firefox.bundleID }
        XCTAssertEqual(shelf?.isApp, true)
        XCTAssertEqual(picker.handle(.character("d")), .chose(.app("org.mozilla.firefox")))
    }

    /// With one profile browser and nothing else there is nothing to choose
    /// between; with another browser on the Mac, there is.
    func testTheFirstStepIsSkippedOnlyWithOneBrowserAlone() {
        let brave = profiles.filter { $0.value.browser == .brave }
        XCTAssertEqual(ProfilePicker(profiles: brave, defaultBundleID: nil, blank: .lastUsed).stage, .profiles(.brave))
        XCTAssertEqual(ProfilePicker(profiles: brave, apps: [mullvad], defaultBundleID: nil, blank: .lastUsed).stage,
                       .browsers)
    }

    func testNoProfilesAndNoBrowsersIsEmpty() {
        XCTAssertTrue(ProfilePicker(profiles: [:], defaultBundleID: nil, blank: .lastUsed).isEmpty)
        XCTAssertFalse(ProfilePicker(profiles: [:], apps: [tor], defaultBundleID: nil, blank: .lastUsed).isEmpty)
    }
}
