import XCTest
@testable import LodestarCore

/// The browser, then its profiles. One flat list stopped at nine, which on
/// a Mac with Brave, Safari and Firefox left profiles nobody could reach.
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

    func testTheDefaultBrowserComesFirstAndTakesEnter() {
        var picker = ProfilePicker(profiles: profiles, defaultBrowser: .safari, blank: .lastUsed)
        XCTAssertEqual(picker.stage, .browsers)
        XCTAssertEqual(picker.shelves.map(\.browser), [.safari, .brave, .firefox])
        let first = picker.rendering(header: "Open in, once")
        XCTAssertEqual(first.items.map(\.key), ["s", "b", "f"])
        XCTAssertEqual(first.items.first?.detail, "default · 3 profiles")
        XCTAssertEqual(picker.handle(.enter), .stay)
        XCTAssertEqual(picker.stage, .profiles(.safari))
        XCTAssertEqual(picker.handle(.enter), .chose(.lastUsed(.safari)), "⏎ again is Last used")
    }

    /// A browser's letter is the same on every Mac, whatever else is
    /// installed and whichever is the default.
    func testABrowserIsAlwaysItsLetter() {
        for defaultBrowser in [Browser.brave, .safari, .firefox] {
            var picker = ProfilePicker(profiles: profiles, defaultBrowser: defaultBrowser, blank: .none)
            XCTAssertEqual(picker.handle(.character("f")), .stay)
            XCTAssertEqual(picker.stage, .profiles(.firefox))
            XCTAssertEqual(picker.handle(.character("2")), .chose(.profile("firefox:test profile")))
        }
    }

    /// Every one of Brave's eight is reachable, and a browser with more
    /// than nine runs on into letters rather than stopping.
    func testNothingIsOutOfReach() {
        var picker = ProfilePicker(profiles: profiles, defaultBrowser: .brave, blank: .none)
        _ = picker.handle(.character("b"))
        let shown = picker.rendering(header: "x").items
        XCTAssertEqual(shown.map(\.title), ["Church", "Default", "Google", "Kindora Workspace", "Person 1",
                                            "Personal", "Vaccone.com", "Xonar"])
        XCTAssertEqual(picker.handle(.character("8")), .chose(.profile("brave:xonar")))

        var many: [String: BrowserProfile] = [:]
        for index in 1...12 {
            many["brave:p\(index)"] = BrowserProfile(browser: .brave, display: String(format: "P%02d", index))
        }
        var long = ProfilePicker(profiles: many, defaultBrowser: .brave, blank: .none)
        XCTAssertEqual(long.stage, .profiles(.brave), "one browser skips straight to its profiles")
        XCTAssertEqual(long.rendering(header: "x").items.map(\.key).suffix(3), ["a", "b", "c"])
        XCTAssertEqual(long.handle(.character("c")), .chose(.profile("brave:p12")))
    }

    func testDeleteGoesBackAndEscapeCancels() {
        var picker = ProfilePicker(profiles: profiles, defaultBrowser: .brave, blank: .none)
        _ = picker.handle(.character("s"))
        XCTAssertEqual(picker.handle(.delete), .stay)
        XCTAssertEqual(picker.stage, .browsers)
        XCTAssertEqual(picker.handle(.character("q")), .stay, "a letter no browser has does nothing")
        XCTAssertEqual(picker.handle(.escape), .cancelled)
        var deep = ProfilePicker(profiles: profiles, defaultBrowser: .brave, blank: .none)
        _ = deep.handle(.character("s"))
        XCTAssertEqual(deep.handle(.escape), .cancelled)
        XCTAssertEqual(deep.handle(.character("9")), .stay, "past Safari's three, nothing")
    }

    /// A link may follow the rules instead of a pin: 0 on either step. A
    /// rule has to name a profile, so ⏎ on its profiles chooses nothing and
    /// goes back to the card, as the list always did.
    func testBlanks() {
        var link = ProfilePicker(profiles: profiles, defaultBrowser: .brave, blank: .inherit, current: .inherit)
        XCTAssertEqual(link.rendering(header: "x").items.first?.title, "Inherit")
        XCTAssertEqual(link.rendering(header: "x").items.first?.selected, true)
        XCTAssertEqual(link.handle(.character("0")), .chose(.inherit))
        var rule = ProfilePicker(profiles: profiles, defaultBrowser: .brave, blank: .none)
        _ = rule.handle(.enter)
        XCTAssertEqual(rule.handle(.character("0")), .stay)
        XCTAssertEqual(rule.handle(.enter), .cancelled)
    }

    func testTheCurrentChoiceIsMarkedOnBothSteps() {
        var picker = ProfilePicker(profiles: profiles, defaultBrowser: .brave, blank: .none,
                                   current: .profile("safari:stevens"))
        XCTAssertEqual(picker.rendering(header: "x").items.filter(\.selected).map(\.title), ["Safari"])
        _ = picker.handle(.character("s"))
        XCTAssertEqual(picker.rendering(header: "x").items.filter(\.selected).map(\.title), ["Stevens"])
    }

    func testNoProfilesIsEmpty() {
        XCTAssertTrue(ProfilePicker(profiles: [:], defaultBrowser: nil, blank: .lastUsed).isEmpty)
    }
}
