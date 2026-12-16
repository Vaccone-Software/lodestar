@testable import LodestarConfig
@testable import LodestarCore
@testable import LodestarRecords
@testable import LodestarText
import XCTest

final class SettingsModelTests: XCTestCase {
    private var sections: [SettingsModel.Section] {
        SettingsModel.catalog(config: Config(), machine: .init())
    }

    private func place(_ name: String, _ config: Config = Config(),
                       _ machine: SettingsModel.MachineState = .init()) -> SettingsModel.Section
    {
        SettingsModel.catalog(config: config, machine: machine).first { $0.name == name }!
    }

    func testTheNinePlacesInTheirDigitsOrder() {
        XCTAssertEqual(sections.map(\.name), SettingsModel.placeNames)
        XCTAssertEqual(sections.map(\.name), ["General", "Write", "Switch", "Keep", "Speak",
                                              "Operate", "Routing", "Input", "Wellbeing"])
        XCTAssertEqual(SettingsModel.paneAddresses(count: sections.count),
                       ["0", "1", "2", "3", "4", "5", "6", "7", "8"])
        XCTAssertNil(SettingsModel.pane(forKey: "9", count: sections.count), "9 is no place now")
        XCTAssertEqual(SettingsModel.pane(forKey: "3", count: sections.count), 3)
        XCTAssertNil(SettingsModel.pane(forKey: "a", count: sections.count))
        XCTAssertEqual(SettingsModel.placeIndex("Speak"), 4)
    }

    func testEveryPlaceHasItsPictureSentenceAndLine() {
        for section in sections {
            XCTAssertFalse(section.picture.isEmpty, "\(section.name) has no picture")
            XCTAssertFalse(section.sentence.isEmpty, "\(section.name) says nothing")
            XCTAssertFalse(section.status.isEmpty, "\(section.name) has no line on the overview")
            XCTAssertFalse(section.sentence.hasSuffix("."), "copy ends without a period")
        }
    }

    func testLettersAreFixedByTheCatalog() {
        for section in sections {
            XCTAssertEqual(section.rows.compactMap(\.letter),
                           Array(SettingsModel.labelAlphabet.prefix(section.rows.count)), section.name)
        }
        var off = Config()
        off.logbookEnabled = false
        let before = place("Wellbeing").rows.map { "\($0.letter ?? "")\($0.path)" }
        let after = place("Wellbeing", off).rows.map { "\($0.letter ?? "")\($0.path)" }
        XCTAssertEqual(before, after, "a row dimming never moves a letter")
    }

    func testTheMasterSwitchIsA() throws {
        for (name, path) in [("Write", "editor.enabled"), ("Keep", "clipboard.enabled"),
                             ("Speak", "gestures.draft"), ("Routing", "gestures.web-bar")]
        {
            let first = try XCTUnwrap(place(name).rows.first)
            XCTAssertEqual(first.letter, "a")
            XCTAssertEqual(first.path, path, name)
        }
    }

    func testEveryRowHasAGroup() {
        for section in sections {
            for row in section.rows {
                XCTAssertNotNil(row.group, "\(section.name) · \(row.title)")
            }
        }
    }

    func testEachPlaceHoldsItsSurfaceWhole() {
        XCTAssertTrue(place("Keep").rows.contains { $0.path == "app.units" }, "units read clips")
        XCTAssertTrue(place("Operate").rows.contains { $0.path == "scroll.speed" })
        XCTAssertTrue(place("Operate").rows.contains { $0.path == "gestures.scroll" })
        XCTAssertTrue(place("Operate").rows.contains { $0.title == "Screen recording" })
        XCTAssertTrue(place("General").rows.contains { $0.title == "Accessibility" })
        XCTAssertTrue(place("Input").rows.contains { $0.path == "keys" })
        XCTAssertTrue(place("Input").rows.contains { $0.path == "health.keyboards" })
        XCTAssertTrue(place("Write").rows.contains { $0.path == "editor.skip-apps" })
    }

    func testTheEditingStyleSitsUnderTheMicrophone() throws {
        let rows = place("Speak").rows.filter { $0.group == "Draft" }.map(\.title)
        let microphone = try XCTUnwrap(rows.firstIndex(of: "Input device"))
        XCTAssertEqual(rows[microphone + 1], "Editing style")

        let row = try XCTUnwrap(place("Speak").rows.first { $0.path == "draft.editing-style" })
        guard case let .choice(options, labels, current) = row.control else {
            return XCTFail("the style is a choice")
        }
        XCTAssertEqual(options, ["standard", "vim"])
        XCTAssertEqual(labels, ["Standard", "Vim"])
        XCTAssertEqual(current, "standard")
        XCTAssertTrue(row.isDefault)
        XCTAssertEqual(row.detail, "Edits like any Mac text field. Esc closes the draft")

        var vim = Config()
        vim.draftEditingStyle = .vim
        let chosen = try XCTUnwrap(place("Speak", vim).rows.first { $0.path == "draft.editing-style" })
        guard case let .choice(_, _, now) = chosen.control else { return XCTFail("the style is a choice") }
        XCTAssertEqual(now, "vim")
        XCTAssertFalse(chosen.isDefault)
        XCTAssertEqual(chosen.detail, "Vim's modes and motions. Esc goes to normal mode first")
    }

    func testSearchingForVimOrEditingFindsTheEditingStyle() {
        for query in ["vim", "editing", "style"] {
            XCTAssertEqual(SettingsModel.search(query, in: sections).first?.title, "Editing style", query)
        }
        XCTAssertTrue(SettingsModel.search("keys", in: sections).contains { $0.sectionName == "Speak" })
    }

    func testWordsIsOnePageBehindWriteAndSpeak() throws {
        for name in ["Write", "Speak"] {
            let row = try XCTUnwrap(place(name).rows.first { $0.path == "draft.words" })
            guard case let .page(page) = row.control else { return XCTFail("\(name)'s Words is a door") }
            XCTAssertEqual(page, SettingsModel.wordsPage)
        }
        let pages = SettingsModel.pages(config: Config(), machine: .init())
        let words = try XCTUnwrap(pages.first { $0.name == SettingsModel.wordsPage })
        guard case let .table(kind, _) = try XCTUnwrap(words.rows.first?.control) else { return XCTFail("the page holds the list") }
        XCTAssertEqual(kind, .draftWords)
    }

    func testAboutYouHoldsFourOptionalFacts() {
        var machine = SettingsModel.MachineState()
        machine.person = Person()
        let rows = place("Wellbeing", Config(), machine).rows.filter { $0.group == "About you" }
        XCTAssertEqual(rows.map(\.path), ["health.born", "health.sex", "health.hand", "health.typing"])
        XCTAssertEqual(rows.map(\.path), Person.paths)
        XCTAssertTrue(rows.allSatisfy(\.isDefault), "unset by default")
        XCTAssertFalse(rows.contains { $0.dimmed })
        guard case let .text(year, placeholder) = rows[0].control else { return XCTFail("born is typed") }
        XCTAssertEqual(year, "")
        XCTAssertEqual(placeholder, "Year")
        machine.person = Person(born: 1990, sex: "female", typing: "touch")
        var config = Config()
        config.healthHand = "left"
        let filled = place("Wellbeing", config, machine).rows.filter { $0.group == "About you" }
        XCTAssertEqual(filled.map(\.isDefault), [false, false, true, false], "an old config line is not a fact")
        guard case let .choice(_, _, sex) = filled[1].control else { return XCTFail("sex is chosen") }
        XCTAssertEqual(sex, "female")
    }

    func testInputMonitoringIsAPermissionNotASwitch() {
        let rows = place("Input").rows
        XCTAssertFalse(rows.contains { $0.path == "health.exact-keyboards" || $0.title == "Exact keyboard" })
        var machine = SettingsModel.MachineState()
        machine.inputMonitoring = "Not granted"
        let asking = place("Input", Config(), machine).rows.first { $0.title == "Input Monitoring" }
        XCTAssertEqual(asking?.action?.id, "open-input-monitoring")
        machine.inputMonitoring = "Granted"
        let granted = place("Input", Config(), machine).rows.first { $0.title == "Input Monitoring" }
        XCTAssertNotNil(granted)
        XCTAssertNil(granted?.action, "nothing to open once it is granted")
    }

    func testAboutYouWaitsForTheHealthRecord() {
        let rows = place("Wellbeing").rows.filter { $0.group == "About you" }
        XCTAssertTrue(rows.allSatisfy(\.dimmed), "nothing to show until the sealed facts are read")
        XCTAssertTrue(rows.allSatisfy { $0.detail == "Opens with the health record" })
    }

    func testTheHealthRowSaysTheFingersAssumeTouchTyping() throws {
        let row = try XCTUnwrap(place("Wellbeing").rows.first { $0.path == "observations.health" })
        XCTAssertTrue(row.detail?.contains("touch typist") == true)
    }

    func testThereIsNoBackgroundChoice() {
        var machine = SettingsModel.MachineState()
        for dark in [true, false] {
            machine.isDark = dark
            let rows = place("General", Config(), machine).rows
            XCTAssertNil(rows.first { $0.path == "appearance.background" })
        }
    }

    func testUnitsAreAutomaticUntilChosen() throws {
        var machine = SettingsModel.MachineState()
        machine.unitsInferred = "metric"
        let row = try XCTUnwrap(place("Keep", Config(), machine).rows.first { $0.path == "app.units" })
        guard case let .choice(options, labels, current) = row.control else { return XCTFail("a dropdown") }
        XCTAssertEqual(options, ["", "imperial", "metric"])
        XCTAssertEqual(labels, ["Automatic · Metric", "Imperial", "Metric"])
        XCTAssertEqual(current, "")
        XCTAssertTrue(row.isDefault)
        var chosen = Config()
        chosen.units = "imperial"
        let set = try XCTUnwrap(place("Keep", chosen, machine).rows.first { $0.path == "app.units" })
        XCTAssertFalse(set.isDefault)
    }

    func testTheSearchEnginesOnOffer() throws {
        let row = try XCTUnwrap(sections.flatMap(\.rows).first { $0.path == "web.search-url" })
        XCTAssertEqual(row.presets.map(\.label), ["Brave", "DuckDuckGo", "Google", "Kagi", "Startpage"])
        XCTAssertEqual(row.presets.last?.value, "https://www.startpage.com/sp/search?query=%s")
        XCTAssertTrue(row.presets.allSatisfy { $0.value.contains("%s") })
    }

    func testSwitchListsTheLetters() throws {
        var problems: [String] = []
        let config = try Config.build(from: Json.parse(#"{"graph": {"g": "Ghostty", "b": {"x": "Mail"}, "eo": "Outlook"}}"#),
                                      problems: &problems)
        XCTAssertEqual(problems, [])
        let row = try XCTUnwrap(place("Switch", config).rows.first { $0.path == "graph" })
        guard case let .table(kind, entries) = row.control else { return XCTFail("the letters are a list") }
        XCTAssertEqual(kind, .letters)
        XCTAssertEqual(entries.map(\.key), ["b x", "e o", "g"])
        XCTAssertEqual(entries.map(\.display), ["b x", "e o", "g"], "keystrokes as typed, lowercase")
        XCTAssertEqual(entries.map(\.sub), ["→  Mail", "→  Outlook", "→  Ghostty"])
        XCTAssertFalse(row.isDefault)
        XCTAssertTrue(try XCTUnwrap(place("Switch").rows.first { $0.path == "graph" }?.isDefault), "no letters, nothing changed")
    }

    func testEveryConfigRowWearsItsPath() {
        for section in sections {
            for row in section.rows {
                if case .readout = row.control {
                    continue
                }
                XCTAssertFalse(row.path.isEmpty, "\(section.name) · \(row.title) hides its config path")
            }
        }
    }

    func testPermissionsReadTheMachineAndOfferTheirPane() throws {
        var machine = SettingsModel.MachineState()
        machine.screenRecording = "Not asked yet"
        let row = try XCTUnwrap(place("Operate", Config(), machine).rows.first { $0.title == "Screen recording" })
        XCTAssertTrue(row.path.isEmpty)
        guard case let .readout(state, _) = row.control else { return XCTFail("a readout") }
        XCTAssertEqual(state, "Not granted")
        XCTAssertEqual(row.action?.id, "open-screen-recording")
        XCTAssertTrue(place("Operate", Config(), machine).attention, "the overview marks it")
        machine.screenRecording = "Granted"
        let granted = try XCTUnwrap(place("Operate", Config(), machine).rows.first { $0.title == "Screen recording" })
        XCTAssertNil(granted.action)
    }

    func testDeletingIsAVerbThatAsksTwice() {
        let rows = place("Wellbeing").rows.filter { $0.group == "Delete" }
        XCTAssertEqual(rows.compactMap(\.action?.id), ["delete-logbook", "delete-health"])
        XCTAssertTrue(rows.allSatisfy { $0.action?.destructive == true && $0.action?.confirm != nil })
        XCTAssertEqual(place("Keep").rows.last?.action?.id, "clear-clipboard")
    }

    func testEveryGestureRowWearsItsKeycaps() {
        for section in sections {
            for row in section.rows where row.path.hasPrefix("gestures.") {
                XCTAssertFalse(row.keycaps.isEmpty, "\(row.title) shows no keys")
                XCTAssertFalse(row.title.contains("lode "), "titles are names, not guide copy")
            }
        }
    }

    func testEachRecordGatesWhatReadsIt() throws {
        var config = Config()
        config.observationsHealth = false
        let rows = place("Wellbeing", config).rows
        XCTAssertEqual(rows.map(\.path).prefix(7), ["app.reduce-loud-audio", "coach.stand", "coach.enabled",
                                                    "observations.logbook", "observations.logbook-mb",
                                                    "observations.health", "observations.health-mb"])
        for path in ["observations.health-mb"] + Person.paths {
            XCTAssertTrue(try XCTUnwrap(rows.first { $0.path == path }?.dimmed), "\(path) needs health")
        }
        XCTAssertFalse(try XCTUnwrap(rows.first { $0.path == "coach.enabled" }?.dimmed), "the coach reads the logbook, not health")
    }

    func testTheLogbookSitsUnderTheCoach() {
        let coach = place("Wellbeing").rows.filter { $0.group == "Coach" }.map(\.path)
        XCTAssertEqual(coach, ["coach.enabled", "observations.logbook", "observations.logbook-mb"])
        XCTAssertFalse(place("Wellbeing").rows.contains { $0.group == "Logbook" })
    }

    func testCoachRowDimsWithoutTheLogbook() throws {
        var config = Config()
        config.logbookEnabled = false
        let row = try XCTUnwrap(place("Wellbeing", config).rows.first { $0.path == "coach.enabled" })
        XCTAssertTrue(row.dimmed)
        XCTAssertTrue(row.isDefault, "the dot and the switch agree")
        if case let .toggle(value) = row.control {
            XCTAssertFalse(value, "a dimmed coach never shows as on")
        }
    }

    func testLabelsAreUniqueAndNeverDigits() {
        let labels = SettingsModel.labelAlphabet
        XCTAssertEqual(Set(labels).count, labels.count)
        XCTAssertTrue(labels.allSatisfy { $0.count == 1 && Int($0) == nil },
                      "digits are place addresses and must never label a row")
    }

    func testSearchFindsRowsAndTheWordsPeopleUse() {
        let hits = SettingsModel.search("speed", in: sections)
        XCTAssertEqual(hits.first?.sectionName, "Operate")
        XCTAssertEqual(hits.first?.address, "5 c", "a hit teaches its two keys")
        XCTAssertEqual(SettingsModel.search("clipboard", in: sections).first?.sectionName, "Keep")
        XCTAssertEqual(SettingsModel.search("dictation", in: sections).first?.sectionName, "Speak")
        XCTAssertTrue(SettingsModel.search("", in: sections).isEmpty, "search is a verb, not a view")
    }

    func testEscapePopsExactlyOneLayer() {
        XCTAssertEqual(SettingsModel.popped(.editing), .browsing)
        XCTAssertEqual(SettingsModel.popped(.searching), .browsing)
        XCTAssertNil(SettingsModel.popped(.browsing), "the bottom layer closes")
    }

    func testDefaultConfigReadsAsDefault() {
        for section in sections {
            for row in section.rows where !row.path.isEmpty {
                XCTAssertTrue(row.isDefault, "\(row.path) marked changed on a default config")
            }
        }
    }

    func testChangedValueLosesItsDefaultMark() throws {
        var config = Config()
        config.scrollSpeed = 2400
        config.meetingsEnabled = true
        XCTAssertFalse(try XCTUnwrap(place("Operate", config).rows.first { $0.path == "scroll.speed" }?.isDefault))
        XCTAssertFalse(try XCTUnwrap(place("Routing", config).rows.first { $0.path == "meetings.enabled" }?.isDefault))
    }

    func testBrowsersGroupSaysWhatToTurnOn() {
        var machine = SettingsModel.MachineState()
        machine.browserAccess = [
            .init(browser: .brave, listing: .refused),
            .init(browser: .safari, listing: .notSeen),
            .init(browser: .firefox, listing: .refused),
        ]
        let rows = place("Routing", Config(), machine).rows.filter { $0.group == "Browsers" }
        XCTAssertEqual(rows.map(\.title), ["Brave", "Safari", "Firefox"])
        XCTAssertEqual(rows[0].action?.id, "open-files-and-folders")
        XCTAssertEqual(rows[0].action?.label, "Allow")
        XCTAssertTrue((rows[0].detail ?? "").contains("Brave Browser"), rows[0].detail ?? "")
        XCTAssertNil(rows[1].action)
        XCTAssertTrue((rows[1].detail ?? "").contains("Open Safari once"))
        XCTAssertEqual(rows[2].action?.id, "open-files-and-folders", "Firefox asks exactly as Brave does")
        XCTAssertTrue(rows.allSatisfy(\.path.isEmpty), "nothing in the group is a setting")
        XCTAssertFalse(place("Routing", Config(), machine).attention,
                       "a refused browser nothing names is not worth the eye")
        var naming = Config()
        naming.registerDetected([BrowserProfile(browser: .brave, display: "Work")])
        XCTAssertTrue(place("Routing", naming, machine).attention,
                      "a refused browser the config names draws the eye to Routing")
    }

    func testDefaultIsABrowserThenItsProfiles() {
        var machine = SettingsModel.MachineState()
        machine.browserAccess = [.init(browser: .brave, listing: .profiles([])),
                                 .init(browser: .safari, listing: .profiles([]))]
        machine.detectedProfiles = [
            .init(browser: "brave", browserLabel: "Brave", name: "Xonar"),
            .init(browser: "brave", browserLabel: "Brave", name: "Personal"),
            .init(browser: "safari", browserLabel: "Safari", name: "Stevens"),
        ]
        var config = Config()
        config.webDefault = .browser(.brave, profileKey: nil)
        let rows = place("Routing", config, machine).rows.filter { $0.group == "Default" }
        XCTAssertEqual(rows.map(\.title), ["Default browser", "Default profile"])
        XCTAssertEqual(rows.map(\.path), ["web.default", "web.default"])
        guard case let .choice(browsers, browserLabels, browser) = rows[0].control,
              case let .choice(profiles, profileLabels, profile) = rows[1].control
        else {
            return XCTFail("both rows are choices")
        }
        XCTAssertEqual(browsers, ["brave", "safari"])
        XCTAssertEqual(browserLabels, ["Brave", "Safari"])
        XCTAssertEqual(browser, "brave")
        XCTAssertEqual(profiles, ["brave", "brave:Xonar", "brave:Personal"], "Safari's profile is not Brave's")
        XCTAssertEqual(profileLabels, ["Last used", "Xonar", "Personal"])
        XCTAssertEqual(profile, "brave")

        config.webDefault = .browser(.brave, profileKey: "brave:xonar")
        let chosen = place("Routing", config, machine).rows.filter { $0.group == "Default" }
        guard case let .choice(_, _, current) = chosen[1].control else { return XCTFail() }
        XCTAssertEqual(current, "brave:Xonar")
        XCTAssertTrue(chosen[1].isDefault, "no Reset: it would clear the browser the row shares web.default with")
        XCTAssertFalse(chosen[0].isDefault)
    }

    func testDefaultUnsetAndAnotherBrowser() {
        var machine = SettingsModel.MachineState()
        machine.browserAccess = [.init(browser: .brave, listing: .profiles([]))]
        let unset = place("Routing", Config(), machine).rows.filter { $0.group == "Default" }
        guard case let .choice(options, labels, current) = unset[0].control else { return XCTFail() }
        XCTAssertEqual(options, ["", "brave"])
        XCTAssertEqual(labels.first, "Not chosen")
        XCTAssertEqual(current, "")
        XCTAssertTrue(unset[0].isDefault)

        var config = Config()
        config.webDefault = .app(bundleID: "company.thebrowser.Browser")
        machine.defaultAppName = "Arc"
        let other = place("Routing", config, machine).rows.filter { $0.group == "Default" }
        guard case let .choice(appOptions, appLabels, app) = other[0].control else { return XCTFail() }
        XCTAssertEqual(appOptions.last, "company.thebrowser.Browser")
        XCTAssertEqual(appLabels.last, "Arc", "installed, though not among the browsers found")
        machine.defaultAppName = nil
        let gone = place("Routing", config, machine).rows.filter { $0.group == "Default" }
        guard case let .choice(_, goneLabels, _) = gone[0].control else { return XCTFail() }
        XCTAssertEqual(goneLabels.last, "company.thebrowser.Browser (not installed)")
        machine.defaultAppName = "Arc"
        XCTAssertEqual(app, "company.thebrowser.Browser")
        XCTAssertTrue((other[1].detail ?? "").contains("Arc has no profiles"))

        machine.foundBrowsers = [InstalledBrowser(bundleID: "com.brave.Browser", name: "Brave Browser"),
                                 InstalledBrowser(bundleID: "net.mullvad.mullvadbrowser", name: "Mullvad Browser"),
                                 InstalledBrowser(bundleID: "company.thebrowser.Browser", name: "Arc")]
        let found = place("Routing", config, machine).rows.filter { $0.group == "Default" }
        guard case let .choice(foundOptions, foundLabels, _) = found[0].control else { return XCTFail() }
        XCTAssertEqual(foundOptions, ["brave", "company.thebrowser.Browser", "net.mullvad.mullvadbrowser"])
        XCTAssertEqual(foundLabels, ["Brave", "Arc", "Mullvad Browser"])
    }

    func testReadBrowsersNeedNothing() {
        var machine = SettingsModel.MachineState()
        machine.browserAccess = [.init(browser: .brave, listing: .profiles([ListedProfile(name: "Work", locator: "Default")]))]
        let routing = place("Routing", Config(), machine)
        let row = routing.rows.first { $0.title == "Brave" && $0.group == "Browsers" }
        XCTAssertNil(row?.action)
        XCTAssertFalse(routing.attention)
    }
}

final class SettingsCoverageTests: XCTestCase {
    private static let exceptions: Set<String> = ["editor.model", "draft.model"]
    /// Rows a fresh Mac does not show until a device arrives; testTheLockLeavesHaveRowsOnceAKeyIsSeen covers them.
    private static let shownOnceAKeyIsSeen: Set<String> = ["lock.enabled", "lock.keys.<key>"]

    func testEverySchemaLeafHasARow() {
        let sections = SettingsModel.catalog(config: Config(), machine: .init())
        var covered = Set<String>()
        for section in sections {
            for row in section.rows where !row.path.isEmpty {
                covered.insert(row.path)
            }
        }
        let declared = ConfigSchemaWalk.leafAddresses()
            .subtracting(Self.exceptions)
            .subtracting(Self.shownOnceAKeyIsSeen)
        let uncovered = declared.filter { leaf in
            !covered.contains(where: { leaf == $0 || leaf.hasPrefix($0 + ".") })
        }
        XCTAssertEqual(uncovered.sorted(), [],
                       "config leaves with no settings row — give them one or retire them")
    }

    func testTheLockLeavesHaveRowsOnceAKeyIsSeen() {
        XCTAssertTrue(Self.shownOnceAKeyIsSeen.isSubset(of: ConfigSchemaWalk.leafAddresses()))
        var machine = SettingsModel.MachineState()
        machine.securityKeys = [.init(id: "com.apple.pivtoken:7E68CA73", name: "Yubico YubiKey")]
        let paths = SettingsModel.catalog(config: Config(), machine: machine).flatMap(\.rows).map(\.path)
        for leaf in Self.shownOnceAKeyIsSeen {
            let stem = leaf.replacingOccurrences(of: "<key>", with: "")
            XCTAssertTrue(paths.contains { $0 == leaf || (stem != leaf && $0.hasPrefix(stem) && $0.count > stem.count) }, leaf)
        }
    }

    func testThereIsNoAppearanceRow() {
        let sections = SettingsModel.catalog(config: Config(), machine: .init())
        let rows = sections.flatMap(\.rows)
        XCTAssertEqual(rows.filter { $0.path.hasPrefix("appearance.") }.map(\.path), [])
        XCTAssertFalse(rows.contains { $0.title == "Accent" || $0.title == "Eye comfort" })
    }

    func testReduceLoudAudioIsOneMenuOffInWellbeingsCare() throws {
        let wellbeing = try XCTUnwrap(SettingsModel.catalog(config: Config(), machine: .init()).first { $0.name == "Wellbeing" })
        let titles = wellbeing.rows.filter { $0.group == "Care" }.map(\.title)
        XCTAssertEqual(titles, ["Reduce loud audio", "Walk"])
        let row = try XCTUnwrap(wellbeing.rows.first { $0.path == "app.reduce-loud-audio" })
        guard case let .choice(options, labels, current) = row.control else { return XCTFail("one menu, no slider") }
        XCTAssertEqual(options, ["off", "standard", "strong"], "Light retired: nothing below safe is offered")
        XCTAssertEqual(labels, ["Off", "Standard", "Strong"])
        XCTAssertEqual(current, "off", "off by default")
        XCTAssertEqual(row.isDefault, true)
        XCTAssertNotNil(row.letter)

        var on = Config()
        on.reduceLoudAudio = .standard
        let held = try XCTUnwrap(SettingsModel.catalog(config: on, machine: .init())
            .flatMap(\.rows).first { $0.path == "app.reduce-loud-audio" })
        if case let .choice(_, _, value) = held.control {
            XCTAssertEqual(value, "standard")
        } else {
            XCTFail("one menu")
        }
        XCTAssertEqual(held.isDefault, false)

        for word in ["headphones", "volume", "hearing", "loud"] {
            XCTAssertTrue(SettingsModel.aliases["Wellbeing"]?.split(separator: " ").contains(Substring(word)) == true, word)
        }
    }

    func testTheRetiredInteractionSwitchesAreGone() {
        let sections = SettingsModel.catalog(config: Config(), machine: .init())
        let paths = sections.flatMap(\.rows).compactMap(\.path)
        XCTAssertFalse(paths.contains("select.commit-on-unique"))
        XCTAssertFalse(paths.contains("guide.fade"))
    }
}
