import AppKit
@testable import lodestar
@testable import LodestarConfig
@testable import LodestarSettings
import XCTest

final class SettingsEntriesTests: XCTestCase {
    func testANumberIsReadAsTypedOrRefused() {
        for (typed, number) in ["900": 900, " 1,800 ": 1800, "1.800": 1800, "1 800": 1800, "1'800": 1800, "-5": -5] {
            XCTAssertEqual(SettingsController.number(from: typed), number, typed)
        }
        for typed in ["", "abc", "12abc", "1.8", "1,80", "9999999999999999999999"] {
            XCTAssertNil(SettingsController.number(from: typed), typed)
        }
    }

    private func adding(_ id: String, _ fields: [String: String], config: Config) -> [[String]] {
        var written: [[String]] = []
        let settings = SettingsController.preview(-1)
        settings.applyEntries = { removals, sets in
            written += removals + sets.map(\.0)
            return nil
        }
        settings.config = config
        settings.renderForTesting(place: SettingsModel.placeIndex("Routing"))
        for (key, text) in fields {
            (settings.addInputForTesting(key) as? NSTextField)?.stringValue = text
        }
        settings.addForTesting(id)
        settings.close()
        return written
    }

    func testAddingALinkUnderANameInUseChangesNothing() {
        var config = Config()
        config.webLinks = [Config.WebLink(name: "mail", url: "https://mail.example.com", profileKey: nil)]
        XCTAssertEqual(adding("links", ["links": "Mail", "links.url": "https://other.example.com"], config: config), [])
        XCTAssertEqual(adding("links", ["links": "post", "links.url": "https://other.example.com"], config: config).count, 1)
    }

    func testSavingARouteWhoseProfileIsNotOnThisMacKeepsTheProfile() {
        var written: [ConfigValue] = []
        let settings = SettingsController.preview(-1)
        settings.applyEntries = { _, sets in
            written += sets.map(\.1)
            return nil
        }
        var config = Config()
        config.webRoutes = ["example.com": "chrome:Old Job", "taken.com": "brave:Work"]
        settings.config = config
        settings.renderForTesting(place: SettingsModel.placeIndex("Routing"))
        settings.editEntryForTesting(kind: .routes, key: "example.com")
        (settings.addInputForTesting("routes") as? NSTextField)?.stringValue = "taken.com"
        settings.addForTesting("routes")
        XCTAssertEqual(written, [], "a rename onto another rule writes over nothing")
        (settings.addInputForTesting("routes") as? NSTextField)?.stringValue = "example.org"
        settings.addForTesting("routes")
        XCTAssertEqual(written, [.string("chrome:Old Job")])
        settings.close()
    }

    func testAProfileThatIsNotOnThisMacStaysChosen() {
        let here = SettingsModel.DetectedProfile(browser: "brave", browserLabel: "Brave", name: "Work")
        let pair = ProfilePair(detected: [here], defaultBrowser: nil, inherit: true)
        pair.select("chrome:Old Job")
        XCTAssertEqual(pair.token, "chrome:Old Job", "saving the row keeps what the file said")
        XCTAssertEqual(pair.browserPopup.titleOfSelectedItem, "chrome:Old Job (not found)")
        pair.select("chrome:Older Job")
        XCTAssertEqual(pair.token, "chrome:Older Job")
        XCTAssertEqual(pair.browserPopup.itemTitles.filter { $0.hasSuffix("(not found)") }.count, 1)
        pair.browserPopup.selectItem(at: 0)
        XCTAssertEqual(pair.token, "inherit")
        pair.select("brave:work")
        XCTAssertEqual(pair.token, "brave:Work")
    }
}
