import CoreGraphics
import StoicJSON
import XCTest
@testable import LodestarCore

/// Config.build is where every option in the file becomes behavior: the
/// clamps, the refusals, the fallbacks. It moved into the core so this
/// could exist — before, the most-edited validation in the project had no
/// coverage at all, and every new option was added blind.
final class ConfigBuildTests: XCTestCase {
    private func build(_ json: String) throws -> (Config, [String]) {
        var problems: [String] = []
        let root = try Json.parse(json)
        return (Config.build(from: root, problems: &problems), problems)
    }

    // MARK: - Defaults

    /// The invariant the schema's defaults claim: an empty file yields exactly the
    /// declared defaults. If the schema and the struct ever disagree, the tree
    /// wins silently in production — so pin them together here.
    func testEmptyConfigMatchesTheDeclaredDefaults() throws {
        let (config, problems) = try build("{}")
        XCTAssertEqual(problems, [])
        let bare = Config()
        XCTAssertEqual(config.trigger, bare.trigger)
        XCTAssertEqual(config.autoUpdate, bare.autoUpdate)
        XCTAssertEqual(config.startAtLogin, bare.startAtLogin)
        XCTAssertEqual(config.showMenuBar, bare.showMenuBar)
        XCTAssertEqual(config.scrollSpeed, bare.scrollSpeed)
        XCTAssertEqual(config.webDefault, bare.webDefault)
        XCTAssertEqual(config.webSearchURL, bare.webSearchURL)
    }

    /// Adoption was removed in 0.9.15 — a window Lodestar did not summon is
    /// always left alone. A config still carrying the key must be told it is
    /// gone rather than silently ignored, or the user keeps believing it.
    func testRetiredAdoptionKeyIsReportedNotSwallowed() throws {
        let (_, problems) = try build(#"{"app": {"adopt-new-windows": true}}"#)
        XCTAssertTrue(problems.contains { $0.contains("adopt-new-windows") }, "\(problems)")
    }

    // MARK: - Clamps

    func testScrollValuesClampInsteadOfRefusing() throws {
        XCTAssertEqual(try build(#"{"scroll": {"speed": 99999}}"#).0.scrollSpeed, 4000)
        XCTAssertEqual(try build(#"{"scroll": {"speed": 1}}"#).0.scrollSpeed, 200)
    }

    /// 0.57 fixed what had been choices. A file a person set any of them in
    /// loads clean, and what still is a setting beside them reads as written.
    func testTheSettingsFixedIn057LoadClean() throws {
        let (config, problems) = try build("""
        {"scroll": {"smooth": false, "step": 120, "speed": 2400},
         "coach": {"stand": true, "stand-after": 45},
         "meetings": {"enabled": true, "lead-minutes": 10},
         "app": {"active-display": "focus", "sounds": false}}
        """)
        XCTAssertEqual(problems, [])
        XCTAssertEqual(config.scrollSpeed, 2400)
        XCTAssertTrue(config.standEnabled)
        XCTAssertTrue(config.meetingsEnabled)
        XCTAssertFalse(config.sounds)
    }

    /// Retired in 0.22: the delay is tuned once, for everyone. A file
    /// that still carries the section parses clean and reports nothing.
    func testRetiredHintsSectionParsesClean() throws {
        let (_, problems) = try build(#"{"hints": {"rescan-delay": 0.8}}"#)
        XCTAssertEqual(problems, [])
    }

    // MARK: - Enums fall back loudly

    func testUnknownEnumsKeepTheDefaultAndSaySo() throws {
        let (config, problems) = try build(#"{"app": {"channel": "beta"}}"#)
        XCTAssertEqual(config.channel, .stable)
        XCTAssertTrue(problems.contains { $0.contains("app.channel") }, "\(problems)")

        let (lode, lodeProblems) = try build(#"{"lode": {"trigger": "left-pinky"}}"#)
        XCTAssertEqual(lode.trigger, .rightCommand)
        XCTAssertTrue(lodeProblems.contains { $0.contains("trigger") }, "\(lodeProblems)")
    }

    /// The draft is edited like any Mac field unless the file asks for Vim,
    /// and a style that is neither is flagged and leaves the default.
    func testTheDraftIsStandardUnlessTheFileAsksForVim() throws {
        XCTAssertEqual(try build("{}").0.draftEditingStyle, .standard)
        XCTAssertEqual(try build(#"{"draft": {"editing-style": "vim"}}"#).0.draftEditingStyle, .vim)

        let (config, problems) = try build(#"{"draft": {"editing-style": "helix"}}"#)
        XCTAssertEqual(config.draftEditingStyle, .standard)
        XCTAssertTrue(problems.contains { $0.contains("draft.editing-style") }, "\(problems)")
    }

    /// Pre-0.9.11 files named the lode key "hyper" and must still work —
    /// and the retired raw-hyper value folds into the default on the way.
    func testLegacyHyperSectionStillSetsTheTrigger() throws {
        XCTAssertEqual(try build(#"{"hyper": {"trigger": "raw-hyper"}}"#).0.trigger,
                       .rightCommand)
        XCTAssertEqual(try build(#"{"lode": {"trigger": "left-command"}}"#).0.trigger,
                       .leftCommand)
    }

    /// Light retired after 0.59.0: a file that chose it is held at
    /// Standard, the nearer level and the safer direction, and it loads
    /// without a problem to report.
    func testRetiredLightLevelReadsAsStandard() throws {
        let (config, problems) = try build(#"{"app": {"reduce-loud-audio": "light"}}"#)
        XCTAssertEqual(config.reduceLoudAudio, .standard)
        XCTAssertEqual(problems, [])
        XCTAssertEqual(try build(#"{"app": {"reduce-loud-audio": "strong"}}"#).0.reduceLoudAudio, .strong)
    }

    // MARK: - Gestures

    func testDisablingAGestureFreesExactlyItsKeys() throws {
        let (config, _) = try build(#"{"gestures": {"scroll": false}}"#)
        XCTAssertEqual(config.disabledGestures, ["`"])
        XCTAssertTrue(try build("{}").0.disabledGestures.isEmpty)
    }

    // MARK: - Profile references

    /// A reference carries browser and name; parsing registers the
    /// profile under its canonical (lowercased) key, display casing kept.
    func testReferencesParseAndRegisterThemselves() throws {
        let (config, problems) = try build(#"{"web": {"default": "brave:Work Profile"}}"#)
        XCTAssertEqual(problems, [])
        XCTAssertEqual(config.webDefault, .browser(.brave, profileKey: "brave:work profile"))
        XCTAssertEqual(config.browserProfiles["brave:work profile"]?.display, "Work Profile")
        XCTAssertEqual(config.browserProfiles["brave:work profile"]?.browser, .brave)
    }

    /// web.default is a browser, a profile in one, or another browser's
    /// bundle id. Anything else is reported and nothing is chosen.
    func testWebDefaultIsABrowserAProfileOrABundleID() throws {
        let (config, problems) = try build(#"{"web": {"default": "nowhere"}}"#)
        XCTAssertEqual(config.webDefault, .unset, "nothing chosen survives a bad value")
        XCTAssertTrue(problems.contains { $0.contains("web.default") }, "\(problems)")

        XCTAssertEqual(try build(#"{"web": {"default": "Safari"}}"#).0.webDefault,
                       .browser(.safari, profileKey: nil))
        XCTAssertEqual(try build(#"{"web": {"default": "org.mozilla.firefox"}}"#).0.webDefault,
                       .browser(.firefox, profileKey: nil), "a bundle id Lodestar can address reads as the browser")
        XCTAssertEqual(try build(#"{"web": {"default": "company.thebrowser.Browser"}}"#).0.webDefault,
                       .app(bundleID: "company.thebrowser.Browser"))
        XCTAssertEqual(try build(#"{"web": {"default": "company.thebrowser.Browser"}}"#).0.webDefault.bundleID,
                       "company.thebrowser.Browser")

        let (bad, badProblems) = try build(#"{"web": {"default": "brave:"}}"#)
        XCTAssertEqual(bad.webDefault, .unset)
        XCTAssertEqual(bad.webDefaultWritten, "brave:",
                       "what was written is kept, so nothing seeds over a line the person has to fix")
        XCTAssertTrue(badProblems.contains { $0.contains("browser:name") }, "\(badProblems)")
    }

    /// The written form round-trips, the profile's casing as the browser
    /// spells it.
    func testWebDefaultWritesBackAsItWasWritten() {
        XCTAssertEqual(DefaultBrowser.browser(.brave, profileKey: nil).written(), "brave")
        XCTAssertEqual(DefaultBrowser.browser(.brave, profileKey: "brave:xonar").written(display: "Xonar"),
                       "brave:Xonar")
        XCTAssertEqual(DefaultBrowser.app(bundleID: "company.thebrowser.Browser").written(),
                       "company.thebrowser.Browser")
        XCTAssertEqual(DefaultBrowser.unset.written(), "")
    }

    func testRoutesAndLinksRefuseBareNames() throws {
        let (config, problems) = try build("""
        {"web": {"routes": {"acme.com": "ghost"},
                 "links": {"yt": {"url": "youtube.com", "profile": "ghost"}}}}
        """)
        XCTAssertTrue(config.webRoutes.isEmpty, "a route to nowhere is dropped")
        XCTAssertEqual(config.webLinks.count, 1, "the link survives; only its bad profile is refused")
        XCTAssertNil(config.webLinks.first?.profileKey)
        XCTAssertEqual(problems.filter { $0.contains("ghost") }.count, 2, "\(problems)")
    }

    func testRoutesAndLinksAcceptReferences() throws {
        let (config, problems) = try build("""
        {"web": {"routes": {"acme.com": "chrome:Work"},
                 "links": {"yt": {"url": "youtube.com", "profile": "brave:Personal"}}}}
        """)
        XCTAssertEqual(problems, [])
        XCTAssertEqual(config.webRoutes["acme.com"], "chrome:work")
        XCTAssertEqual(config.webLinks.first?.profileKey, "brave:personal")
    }

    func testLinkWithoutUrlIsReported() throws {
        let (config, problems) = try build(#"{"web": {"links": {"yt": {"profile": "work"}}}}"#)
        XCTAssertTrue(config.webLinks.isEmpty)
        XCTAssertTrue(problems.contains { $0.contains("needs a url") }, "\(problems)")
    }

    // MARK: - Graph

    /// Nothing is reserved as of 0.17 — every verb sits on a key the graph
    /// cannot want, so the whole alphabet builds. The refusal path in
    /// `Config.parse` is kept as a guard in case a verb ever moves back onto
    /// a letter; with an empty reserved set it simply has nothing to refuse.
    func testGraphAcceptsEveryLetterNowThatNoneAreReserved() throws {
        let (config, problems) = try build(#"{"graph": {"s": "Slack", "z": "Zed", "x": "Xcode"}}"#)
        guard case .leaf = config.graph.resolve(["s"]) else { return XCTFail("s should resolve") }
        for letter in ["z", "x"] {
            guard case .leaf = config.graph.resolve([letter]) else {
                return XCTFail("\(letter) should resolve")
            }
        }
        XCTAssertFalse(problems.contains { $0.contains("reserved") }, "\(problems)")
        XCTAssertTrue(Config.reservedTopLevel.isEmpty)
    }

    // MARK: - Key overrides

    func testKeyOverridesTakeNumericCodesAndKnownNames() throws {
        let (config, _) = try build(#"{"keys": {"50": "escape"}}"#)
        XCTAssertEqual(config.keyOverrides[50], "escape")

        let (_, badName) = try build(#"{"keys": {"50": "nonsense"}}"#)
        XCTAssertTrue(badName.contains { $0.contains("unknown key name") }, "\(badName)")

        let (_, badCode) = try build(#"{"keys": {"fifty": "escape"}}"#)
        XCTAssertTrue(badCode.contains { $0.contains("keycodes are numbers") }, "\(badCode)")
    }

    // MARK: - Unknown keys still reach the user

    func testUnknownKeysAreReportedRatherThanIgnored() throws {
        let (_, problems) = try build(#"{"scroll": {"speeed": 1800}}"#)
        XCTAssertTrue(problems.contains { $0.contains("speeed") }, "\(problems)")
    }

    // MARK: - The browser must never be us

    /// The bug this guards: the default browser naming Lodestar makes every
    /// clicked link a closed circuit — macOS hands it to us because we hold
    /// the http role, and we hand it back to ourselves, activating the app on
    /// every lap until it is quit. Load drops the value to "nothing
    /// recorded", which the click path survives, and says so out loud. A
    /// file from before 0.59 that named us in web.clicks.browser arrives here
    /// through the fold into web.default.
    func testAConfigNamingLodestarAsTheBrowserIsDroppedAndReported() throws {
        let (config, problems) = try build(
            #"{"web": {"clicks": {"enabled": true, "browser": "\#(Lodestar.bundleID)"}}}"#
        )
        XCTAssertEqual(config.webDefault, .unset)
        XCTAssertTrue(config.webHandleClicks, "the switch is untouched; only the target is refused")
        XCTAssertTrue(problems.contains { $0.contains("names Lodestar itself") }, "\(problems)")
    }

    /// Standing down is not an escape hatch: a transparent Lodestar still
    /// receives the link and still passes it through, so the loop is
    /// identical. Reported whether clicks are on or off.
    func testTheSelfReferenceIsReportedEvenWithClicksOff() throws {
        let (config, problems) = try build(
            #"{"web": {"default": "\#(Lodestar.bundleID)"}}"#
        )
        XCTAssertEqual(config.webDefault, .unset)
        XCTAssertTrue(problems.contains { $0.contains("names Lodestar itself") }, "\(problems)")
    }

    /// The pre-existing complaint still has to fire on its own terms, and
    /// only one of the two is ever raised for a single fault.
    func testEnabledWithNoBrowserStillReportsTheOriginalProblem() throws {
        let (_, problems) = try build(#"{"web": {"clicks": {"enabled": true}}}"#)
        XCTAssertEqual(problems.filter { $0.contains("web.clicks") || $0.contains("web.default") }.count, 1,
                       "\(problems)")
        XCTAssertTrue(problems.contains { $0.contains("nowhere to go") }, "\(problems)")
    }

    /// A real browser is left exactly as written.
    func testARealBrowserSurvivesUntouched() throws {
        let (config, problems) = try build(
            #"{"web": {"clicks": {"enabled": true}, "default": "com.brave.Browser"}}"#
        )
        XCTAssertEqual(config.webDefault.bundleID, "com.brave.Browser")
        XCTAssertEqual(problems, [])
    }

    /// Mouse scrolling retired: a mouse's own app or a scrolling utility
    /// turns the wheel. A file that still sets it loads clean and keeps
    /// nothing of it.
    func testAFileThatStillSetsMouseScrollingLoadsClean() throws {
        for direction in ["system", "natural", "standard"] {
            let (config, problems) = try build(#"{"app": {"mouse-scrolling": "\#(direction)", "sounds": false}}"#)
            XCTAssertEqual(problems, [], "\(direction): no warning for a retired setting")
            XCTAssertFalse(config.sounds, "the rest of the section still reads")
        }
    }

    // MARK: - Reversed wheels

    /// The table of ticked sources reads whole, a mouse by its roster id and
    /// an app by `app:` and its bundle id, each with the name it is listed by.
    func testTheReversedWheelsTableReadsMiceAndApps() throws {
        let (config, problems) = try build("""
            {"mice": {"reversed-wheels": {"9639:64160:ab12cd34": "ProtoArc EM11 NL",
                                          "app:com.logi.cp-dev-mgr": "Logi Options+"}}}
            """)
        XCTAssertEqual(problems, [])
        XCTAssertEqual(config.reversedWheels, ["9639:64160:ab12cd34": "ProtoArc EM11 NL",
                                               "app:com.logi.cp-dev-mgr": "Logi Options+"])
        XCTAssertEqual(Config().reversedWheels, [:], "nothing is turned until it is asked for")
    }

    /// An id that is neither shape is reported and kept out, so a typo never
    /// ticks anything that could not be told apart from a real source.
    func testAnIdThatIsNeitherShapeIsReportedAndDropped() throws {
        let (config, problems) = try build(#"{"mice": {"reversed-wheels": {"ProtoArc": "x", "app:": "y", "1:2:ab12cd34": "ok"}}}"#)
        XCTAssertEqual(config.reversedWheels, ["1:2:ab12cd34": "ok"])
        XCTAssertEqual(problems.count, 2, "\(problems)")
        XCTAssertTrue(problems.allSatisfy { $0.hasPrefix("mice.reversed-wheels.") }, "\(problems)")
    }

    /// An entry written and removed the way the Settings page does it comes
    /// back through the schema as it went in, dots in an app's id and all.
    func testAnEntryWrittenAndRemovedRoundTrips() throws {
        let path = ["mice", "reversed-wheels", "app:com.logi.cp-dev-mgr"]
        let written = try XCTUnwrap(Json.settingEntry([:], path: path, to: .string("Logi Options+")))
        let (config, problems) = try build(Json.emit(written))
        XCTAssertEqual(problems, [])
        XCTAssertEqual(config.reversedWheels, ["app:com.logi.cp-dev-mgr": "Logi Options+"])
        let (emptied, leftover) = try build(Json.emit(Json.removingEntry(written, path: path)))
        XCTAssertEqual(leftover, [])
        XCTAssertEqual(emptied.reversedWheels, [:], "removed is unticked")
    }

    // MARK: - Appearance

    /// The accent setting retired with Ceramic: Lodestar is International
    /// Orange and nothing else. A file that still sets it, to a colour it once
    /// had or to one it never did, loads clean and keeps nothing of it.
    func testAFileThatStillSetsTheAccentLoadsCleanAndKeepsNothing() throws {
        for accent in ["orange", "system", "teal"] {
            let (config, problems) = try build(#"{"appearance": {"accent": "\#(accent)"}, "scroll": {"speed": 2500}}"#)
            XCTAssertEqual(problems, [], "\(accent): no warning for a retired setting")
            XCTAssertEqual(config.scrollSpeed, 2500, "the rest of the file still reads")
        }
        let (bare, problems) = try build(#"{"appearance": {}}"#)
        XCTAssertEqual(problems, [], "the empty section reads clean")
        XCTAssertEqual(bare.scrollSpeed, Config().scrollSpeed)
    }

    /// Eye comfort is how Lodestar looks since 0.57, not a switch: a file
    /// that turned it off, beside the accent or alone, loads clean.
    func testAFileThatTurnedEyeComfortOffLoadsClean() throws {
        for json in [#"{"appearance": {"eye-comfort": false}}"#,
                     #"{"appearance": {"accent": "orange", "eye-comfort": false}, "scroll": {"speed": 2500}}"#] {
            let (_, problems) = try build(json)
            XCTAssertEqual(problems, [], json)
        }
    }

    // MARK: - Doctrines, not switches

    /// Commit-on-unique and the guide's fade were once switches the app's
    /// own Settings wrote into the file. They are the doctrine now, and a
    /// file that set either must load clean rather than report a key it
    /// was told to write.
    func testRetiredInteractionSwitchesAreStrippedQuietly() throws {
        let root = try Json.parse(#"{"select": {"commit-on-unique": false, "copy-on-complete": true}, "guide": {"fade": false}}"#)
        let normalized = ConfigFile.schema.normalized(ConfigStore.json(root))
        XCTAssertNil(normalized.value(at: jsonPath("guide")), "the guide table is gone with its only key")
        XCTAssertNil(normalized.value(at: jsonPath("select")), "and the select table, copy-on-complete with it (0.57)")
        var problems: [String] = []
        let config = Config.build(from: root, problems: &problems)
        XCTAssertTrue(problems.isEmpty, "\(problems)")
        XCTAssertTrue(config.selectCommitOnUnique, "the doctrine holds whatever the file said")
        XCTAssertTrue(config.guideFade)
    }

    /// Firefox's switch retired in 0.59: a file that still says it loads
    /// clean, and Firefox and Safari references parse like any other.
    func testTheRetiredFirefoxSwitchLoadsClean() throws {
        let (config, problems) = try build(#"{"web": {"firefox-profiles": true, "routes": {"docs": "firefox:Test Profile", "news": "safari:Stevens"}}}"#)
        XCTAssertEqual(problems, [])
        XCTAssertEqual(config.browserProfiles["firefox:test profile"]?.browser, .firefox)
        XCTAssertEqual(config.browserProfiles["safari:stevens"]?.display, "Stevens")
    }
}

