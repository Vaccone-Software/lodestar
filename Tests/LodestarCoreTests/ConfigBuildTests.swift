import CoreGraphics
@testable import LodestarConfig
@testable import LodestarCore
@testable import LodestarText
import StoicJSON
import XCTest

final class ConfigBuildTests: XCTestCase {
    private func build(_ json: String) throws -> (Config, [String]) {
        var problems: [String] = []
        let root = try Json.parse(json)
        return (Config.build(from: root, problems: &problems), problems)
    }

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

    func testRetiredAdoptionKeyIsReportedNotSwallowed() throws {
        let (_, problems) = try build(#"{"app": {"adopt-new-windows": true}}"#)
        XCTAssertTrue(problems.contains { $0.contains("adopt-new-windows") }, "\(problems)")
    }

    func testScrollValuesClampInsteadOfRefusing() throws {
        XCTAssertEqual(try build(#"{"scroll": {"speed": 99999}}"#).0.scrollSpeed, 4000)
        XCTAssertEqual(try build(#"{"scroll": {"speed": 1}}"#).0.scrollSpeed, 200)
    }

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

    func testRetiredHintsSectionParsesClean() throws {
        let (_, problems) = try build(#"{"hints": {"rescan-delay": 0.8}}"#)
        XCTAssertEqual(problems, [])
    }

    func testUnknownEnumsKeepTheDefaultAndSaySo() throws {
        let (config, problems) = try build(#"{"app": {"channel": "beta"}}"#)
        XCTAssertEqual(config.channel, .stable)
        XCTAssertTrue(problems.contains { $0.contains("app.channel") }, "\(problems)")

        let (lode, lodeProblems) = try build(#"{"lode": {"trigger": "left-pinky"}}"#)
        XCTAssertEqual(lode.trigger, .rightCommand)
        XCTAssertTrue(lodeProblems.contains { $0.contains("trigger") }, "\(lodeProblems)")
    }

    func testTheDraftIsStandardUnlessTheFileAsksForVim() throws {
        XCTAssertEqual(try build("{}").0.draftEditingStyle, .standard)
        XCTAssertEqual(try build(#"{"draft": {"editing-style": "vim"}}"#).0.draftEditingStyle, .vim)

        let (config, problems) = try build(#"{"draft": {"editing-style": "helix"}}"#)
        XCTAssertEqual(config.draftEditingStyle, .standard)
        XCTAssertTrue(problems.contains { $0.contains("draft.editing-style") }, "\(problems)")
    }

    func testLegacyHyperSectionStillSetsTheTrigger() throws {
        XCTAssertEqual(try build(#"{"hyper": {"trigger": "raw-hyper"}}"#).0.trigger,
                       .rightCommand)
        XCTAssertEqual(try build(#"{"lode": {"trigger": "left-command"}}"#).0.trigger,
                       .leftCommand)
    }

    func testRetiredLightLevelReadsAsStandard() throws {
        let (config, problems) = try build(#"{"app": {"reduce-loud-audio": "light"}}"#)
        XCTAssertEqual(config.reduceLoudAudio, .standard)
        XCTAssertEqual(problems, [])
        XCTAssertEqual(try build(#"{"app": {"reduce-loud-audio": "strong"}}"#).0.reduceLoudAudio, .strong)
    }

    func testDisablingAGestureFreesExactlyItsKeys() throws {
        let (config, _) = try build(#"{"gestures": {"scroll": false}}"#)
        XCTAssertEqual(config.disabledGestures, ["`"])
        XCTAssertTrue(try build("{}").0.disabledGestures.isEmpty)
    }

    func testReferencesParseAndRegisterThemselves() throws {
        let (config, problems) = try build(#"{"web": {"default": "brave:Work Profile"}}"#)
        XCTAssertEqual(problems, [])
        XCTAssertEqual(config.webDefault, .browser(.brave, profileKey: "brave:work profile"))
        XCTAssertEqual(config.browserProfiles["brave:work profile"]?.display, "Work Profile")
        XCTAssertEqual(config.browserProfiles["brave:work profile"]?.browser, .brave)
    }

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

    func testKeyOverridesTakeNumericCodesAndKnownNames() throws {
        let (config, _) = try build(#"{"keys": {"50": "escape"}}"#)
        XCTAssertEqual(config.keyOverrides[50], "escape")

        let (_, badName) = try build(#"{"keys": {"50": "nonsense"}}"#)
        XCTAssertTrue(badName.contains { $0.contains("unknown key name") }, "\(badName)")

        let (_, badCode) = try build(#"{"keys": {"fifty": "escape"}}"#)
        XCTAssertTrue(badCode.contains { $0.contains("keycodes are numbers") }, "\(badCode)")
    }

    func testUnknownKeysAreReportedRatherThanIgnored() throws {
        let (_, problems) = try build(#"{"scroll": {"speeed": 1800}}"#)
        XCTAssertTrue(problems.contains { $0.contains("speeed") }, "\(problems)")
    }

    func testAConfigNamingLodestarAsTheBrowserIsDroppedAndReported() throws {
        let (config, problems) = try build(
            #"{"web": {"clicks": {"enabled": true, "browser": "\#(Lodestar.bundleID)"}}}"#,
        )
        XCTAssertEqual(config.webDefault, .unset)
        XCTAssertTrue(config.webHandleClicks, "the switch is untouched; only the target is refused")
        XCTAssertTrue(problems.contains { $0.contains("names Lodestar itself") }, "\(problems)")
    }

    func testTheSelfReferenceIsReportedEvenWithClicksOff() throws {
        let (config, problems) = try build(
            #"{"web": {"default": "\#(Lodestar.bundleID)"}}"#,
        )
        XCTAssertEqual(config.webDefault, .unset)
        XCTAssertTrue(problems.contains { $0.contains("names Lodestar itself") }, "\(problems)")
    }

    func testEnabledWithNoBrowserStillReportsTheOriginalProblem() throws {
        let (_, problems) = try build(#"{"web": {"clicks": {"enabled": true}}}"#)
        XCTAssertEqual(problems.filter { $0.contains("web.clicks") || $0.contains("web.default") }.count, 1,
                       "\(problems)")
        XCTAssertTrue(problems.contains { $0.contains("nowhere to go") }, "\(problems)")
    }

    func testARealBrowserSurvivesUntouched() throws {
        let (config, problems) = try build(
            #"{"web": {"clicks": {"enabled": true}, "default": "com.brave.Browser"}}"#,
        )
        XCTAssertEqual(config.webDefault.bundleID, "com.brave.Browser")
        XCTAssertEqual(problems, [])
    }

    func testAFileThatStillSetsMouseScrollingLoadsClean() throws {
        for direction in ["system", "natural", "standard"] {
            let (config, problems) = try build(#"{"app": {"mouse-scrolling": "\#(direction)", "sounds": false}}"#)
            XCTAssertEqual(problems, [], "\(direction): no warning for a retired setting")
            XCTAssertFalse(config.sounds, "the rest of the section still reads")
        }
    }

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

    func testAnIdThatIsNeitherShapeIsReportedAndDropped() throws {
        let (config, problems) = try build(#"{"mice": {"reversed-wheels": {"ProtoArc": "x", "app:": "y", "1:2:ab12cd34": "ok"}}}"#)
        XCTAssertEqual(config.reversedWheels, ["1:2:ab12cd34": "ok"])
        XCTAssertEqual(problems.count, 2, "\(problems)")
        XCTAssertTrue(problems.allSatisfy { $0.hasPrefix("mice.reversed-wheels.") }, "\(problems)")
    }

    func testTheLockKeysTableReadsTokenIDsWithTheirDots() throws {
        let (config, problems) = try build(#"{"lock": {"enabled": true, "keys": {"com.apple.pivtoken:7E68CA73": "Yubico YubiKey"}}}"#)
        XCTAssertEqual(problems, [])
        XCTAssertTrue(config.lockEnabled)
        XCTAssertEqual(config.lockKeys, ["com.apple.pivtoken:7E68CA73": "Yubico YubiKey"])
        XCTAssertFalse(Config().lockEnabled, "auto-lock is off until it is turned on")
        XCTAssertEqual(Config().lockKeys, [:], "no key locks the Mac until one is chosen")
    }

    func testALockKeyThatIsNotATokenIDIsReportedAndDropped() throws {
        let (config, problems) = try build(#"{"lock": {"keys": {"YubiKey": "x", ":7E68": "y", "com.apple.pivtoken:": "z", "a:b": "ok"}}}"#)
        XCTAssertEqual(config.lockKeys, ["a:b": "ok"])
        XCTAssertEqual(problems.count, 3, "\(problems)")
        XCTAssertTrue(problems.allSatisfy { $0.hasPrefix("lock.keys.") }, "\(problems)")
    }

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

    func testAFileThatTurnedEyeComfortOffLoadsClean() throws {
        for json in [#"{"appearance": {"eye-comfort": false}}"#,
                     #"{"appearance": {"accent": "orange", "eye-comfort": false}, "scroll": {"speed": 2500}}"#]
        {
            let (_, problems) = try build(json)
            XCTAssertEqual(problems, [], json)
        }
    }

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

    func testTheRetiredFirefoxSwitchLoadsClean() throws {
        let (config, problems) = try build(#"{"web": {"firefox-profiles": true, "routes": {"docs": "firefox:Test Profile", "news": "safari:Stevens"}}}"#)
        XCTAssertEqual(problems, [])
        XCTAssertEqual(config.browserProfiles["firefox:test profile"]?.browser, .firefox)
        XCTAssertEqual(config.browserProfiles["safari:stevens"]?.display, "Stevens")
    }
}
