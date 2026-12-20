@testable import LodestarConfig
@testable import LodestarCore
@testable import LodestarRecords
@testable import LodestarText
import StoicJSON
import XCTest

final class ConfigCoverageTests: XCTestCase {
    struct Probe {
        let path: [String]
        let value: ConfigValue
        var context: [String: ConfigValue] = [:]
        let landed: (Config) -> Bool
    }

    static let probes: [Probe] = [
        Probe(path: ["lode", "trigger"], value: .string("left-command")) { $0.trigger == .leftCommand },
        Probe(path: ["lode", "tap"], value: .bool(false)) { !$0.lodeTap },
        Probe(path: ["app", "auto-update"], value: .bool(false)) { !$0.autoUpdate },
        Probe(path: ["app", "channel"], value: .string("preview")) { $0.channel == .preview },
        Probe(path: ["app", "daily-count"], value: .bool(false)) { !$0.dailyCount },
        Probe(path: ["app", "sounds"], value: .bool(false)) { !$0.sounds },
        Probe(path: ["app", "reduce-loud-audio"], value: .string("strong")) { $0.reduceLoudAudio == .strong },
        Probe(path: ["app", "show-menu-bar"], value: .bool(false)) { !$0.showMenuBar },
        Probe(path: ["app", "start-at-login"], value: .bool(false)) { !$0.startAtLogin },

        Probe(path: ["scroll", "speed"], value: .int(2500)) { $0.scrollSpeed == 2500 },

        Probe(path: ["clipboard", "enabled"], value: .bool(false)) { !$0.clipboardEnabled },
        Probe(path: ["clipboard", "max-size-mb"], value: .int(42)) { $0.clipboardMaxBytes == 42_000_000 },
        Probe(path: ["clipboard", "save-to"], value: .string("~/Pictures/Clips")) {
            $0.clipboardSaveFolder == "~/Pictures/Clips"
        },
        Probe(path: ["clipboard", "exclude-apps", "com.example.vault"], value: .bool(true)) {
            $0.clipboardExcludedApps.contains("com.example.vault")
        },
        Probe(path: ["clipboard", "exclude", "hunter2"], value: .bool(true)) {
            $0.clipboardExcludePatterns.contains("hunter2")
        },
        Probe(path: ["app", "units"], value: .string("metric")) {
            $0.units == "metric"
        },
        Probe(path: ["draft", "words", "Ghostty"], value: .bool(true)) {
            $0.draftWords.contains("Ghostty")
        },
        Probe(path: ["draft", "editing-style"], value: .string("vim")) { $0.draftEditingStyle == .vim },
        Probe(path: ["draft", "input"], value: .string("MacBook Pro Microphone")) {
            $0.draftInput == "MacBook Pro Microphone"
        },
        Probe(path: ["draft", "model"], value: .string("standard")) {
            $0.draftModel == "standard"
        },

        Probe(path: ["observations", "logbook"], value: .bool(false)) { !$0.logbookEnabled },
        Probe(path: ["observations", "logbook-mb"], value: .int(128)) { $0.logbookBytes == 128 << 20 },
        Probe(path: ["observations", "health-mb"], value: .int(2048)) { $0.healthBytes == 2048 << 20 },
        Probe(path: ["observations", "health"], value: .bool(false)) { !$0.observationsHealth },
        Probe(path: ["coach", "enabled"], value: .bool(false)) { !$0.coachEnabled },
        Probe(path: ["coach", "stand"], value: .bool(true)) { $0.standEnabled },
        Probe(path: ["health", "born"], value: .string("1990")) { $0.healthBorn == 1990 },
        Probe(path: ["health", "hand"], value: .string("left")) { $0.healthHand == "left" },

        Probe(path: ["keys", "50"], value: .string("-")) { $0.keyOverrides[50] == "-" },
        Probe(path: ["graph", "s"], value: .string("Slack")) {
            if case .leaf(.app("Slack")) = $0.graph.resolve(["s"]) {
                return true
            }
            return false
        },

        Probe(path: ["web", "default"], value: .string("brave:Work")) {
            $0.webDefault == .browser(.brave, profileKey: "brave:work")
        },
        Probe(path: ["web", "search-url"], value: .string("https://example.com/?q=%s")) {
            $0.webSearchURL == "https://example.com/?q=%s"
        },
        Probe(path: ["web", "routes", "example.com"], value: .string("brave:Work")) {
            $0.webRoutes["example.com"] == "brave:work"
        },

        Probe(path: ["meetings", "enabled"], value: .bool(true)) { $0.meetingsEnabled },
        Probe(path: ["meetings", "calendars", "Work"], value: .string("brave:Work")) {
            $0.meetingsCalendars["Work"] == "brave:work"
        },
        Probe(path: ["web", "links", "gh", "url"], value: .string("https://github.com")) {
            $0.webLinks.contains { $0.name == "gh" && $0.url == "https://github.com" }
        },
        Probe(path: ["web", "links", "gh", "profile"], value: .string("brave:Work"),
              context: ["web": .table(["links": .table(["gh": .table([
                  "url": .string("https://github.com"),
              ])])])]) {
            $0.webLinks.contains { $0.name == "gh" && $0.profileKey == "brave:work" }
        },
        Probe(path: ["web", "clicks", "enabled"], value: .bool(true),
              context: ["web": .table(["default": .string("brave")])])
        {
            $0.webHandleClicks
        },
        Probe(path: ["editor", "enabled"], value: .bool(false)) { !$0.editorEnabled },
        Probe(path: ["editor", "model"], value: .string("full")) { $0.editorModel == "full" },
        Probe(path: ["editor", "skip-apps", "com.apple.mail"], value: .bool(true)) {
            $0.editorSkipApps.contains("com.apple.mail")
        },
        Probe(path: ["mice", "reversed-wheels", "9639:64160:ab12cd34"], value: .string("ProtoArc EM11 NL")) {
            $0.reversedWheels["9639:64160:ab12cd34"] == "ProtoArc EM11 NL"
        },
        Probe(path: ["lock", "enabled"], value: .bool(true)) { $0.lockEnabled },
        Probe(path: ["lock", "keys", "com.apple.pivtoken:7E68CA73"], value: .string("Yubico YubiKey")) {
            $0.lockKeys["com.apple.pivtoken:7E68CA73"] == "Yubico YubiKey"
        },
        Probe(path: ["health", "keyboards", "7504:24926:782ec294", "enter"], value: .string("right thumb")) {
            $0.fingerMap.keyboards["7504:24926:782ec294"]?[.enter] == FingerMap.Placement(.right, .thumb)
        },
    ] + Gestures.roster.map { verb in
        Probe(path: ["gestures", verb.name], value: .bool(false)) { config in
            !verb.keys.isEmpty && verb.keys.allSatisfy(config.disabledGestures.contains)
        }
    }

    func testEverySchemaLeafIsCovered() {
        let declared = ConfigSchemaWalk.leafAddresses()
        let probed = Set(Self.probes.map { ConfigSchemaWalk.address(of: $0.path) })
        XCTAssertEqual(declared.subtracting(probed), [],
                       "schema leaves with no probe — wire them into Config.build, then add a case here")
        XCTAssertEqual(probed.subtracting(declared), [],
                       "probes for leaves the schema no longer declares")
    }

    func testEverySchemaLeafReachesConfig() {
        for probe in Self.probes {
            var problems: [String] = []
            let root = Json.merged(defaults: probe.context,
                                   overlay: Self.tree(probe.path, probe.value))
            let config = Config.build(from: root, problems: &problems)
            XCTAssertTrue(problems.isEmpty,
                          "\(ConfigSchemaWalk.address(of: probe.path)) reported problems: \(problems)")
            XCTAssertTrue(probe.landed(config),
                          "\(ConfigSchemaWalk.address(of: probe.path)) is declared in the schema but never reaches Config")
        }
    }

    func testEverySchemaLeafIsDocumented() {
        for leaf in ConfigSchemaWalk.leaves() {
            XCTAssertFalse((leaf.doc ?? "").isEmpty, "\(leaf.address) has no description in the schema")
        }
    }

    private func normalized(_ tree: [String: ConfigValue]) -> JSONValue {
        ConfigFile.schema.normalized(ConfigStore.json(tree))
    }

    func testRetiredSectionsAreDroppedSilently() {
        for retired in [["you", "name"], ["double-tap", "cmd"], ["hints", "letters"],
                        ["hints", "rescan-delay"], ["app", "auto-reload"], ["gestures", "tabs"],
                        ["gestures", "back-forward"], ["gestures", "cheat-sheet"],
                        ["appearance", "background"], ["appearance", "accent"], ["web", "clicks", "trace"],
                        ["select", "commit-on-unique"], ["guide", "fade"]]
        {
            var problems: [String] = []
            _ = Config.build(from: Self.tree(retired, .string("x")), problems: &problems)
            XCTAssertEqual(problems, [], "\(retired.joined(separator: ".")) was reported after its retirement")
            XCTAssertNil(normalized(Self.tree(retired, .string("x"))).value(at: JSONPath(retired.map { .key($0) })),
                         "\(retired.joined(separator: ".")) survived its retirement")
        }
        let hyper = normalized(Self.tree(["lode", "trigger"], .string("raw-hyper")))
        XCTAssertEqual(hyper.value(at: jsonPath("lode", "trigger"))?.string, "right-command",
                       "the old hyper trigger folds into the default")
    }

    func testTheOldObservationsSwitchBecomesTheLogbook() {
        let migrated = normalized(Self.tree(["observations", "enabled"], .bool(false)))
        XCTAssertNil(migrated.value(at: jsonPath("observations", "enabled")))
        XCTAssertEqual(migrated.value(at: jsonPath("observations", "logbook"))?.bool, false)
        var problems: [String] = []
        let config = Config.build(from: Self.tree(["observations", "enabled"], .bool(false)), problems: &problems)
        XCTAssertEqual(problems, [])
        XCTAssertFalse(config.logbookEnabled)
    }

    func testProfileRegistryMigratesReferencesThenDrops() {
        let root: [String: ConfigValue] = [
            "profiles": .table(["brave": .table(["work": .string("Xonar")])]),
            "web": .table([
                "fallback": .string("work"),
                "routes": .table(["x.com": .string("work")]),
                "links": .table(["gh": .table(["url": .string("github.com"),
                                               "profile": .string("work")])]),
            ]),
            "meetings": .table(["calendars": .table(["Work": .string("work")])]),
            "graph": .table(["b": .table(["x": .string("brave:work")])]),
        ]
        let migrated = normalized(root)
        XCTAssertNil(migrated.value(at: jsonPath("profiles")), "the registry is gone")
        XCTAssertEqual(migrated.value(at: jsonPath("web", "default"))?.string, "brave:Xonar",
                       "the registry's fallback, then 0.59's default")
        XCTAssertNil(migrated.value(at: jsonPath("web", "fallback")))
        XCTAssertEqual(migrated.value(at: jsonPath("web", "routes", "x.com"))?.string, "brave:Xonar")
        XCTAssertEqual(migrated.value(at: jsonPath("web", "links", "gh", "profile"))?.string, "brave:Xonar")
        XCTAssertEqual(migrated.value(at: jsonPath("meetings", "calendars", "Work"))?.string, "brave:Xonar")
        XCTAssertEqual(migrated.value(at: jsonPath("graph", "b", "x"))?.string, "brave:Xonar")
        var problems: [String] = []
        let config = Config.build(from: root, problems: &problems)
        XCTAssertEqual(problems, [])
        XCTAssertEqual(config.webDefault, .browser(.brave, profileKey: "brave:xonar"))
    }

    func testFallbackAndClickBrowserFoldIntoTheDefault() {
        func folded(_ web: [String: ConfigValue]) -> JSONValue {
            normalized(["web": .table(web)])
        }
        let named = folded(["fallback": .string("brave:Work"),
                            "clicks": .table(["enabled": .bool(true), "browser": .string("com.apple.Safari")])])
        XCTAssertEqual(named.value(at: jsonPath("web", "default"))?.string, "brave:Work")
        XCTAssertNil(named.value(at: jsonPath("web", "fallback")))
        XCTAssertNil(named.value(at: jsonPath("web", "clicks", "browser")))
        XCTAssertEqual(named.value(at: jsonPath("web", "clicks", "enabled")), .bool(true))

        let recent = folded(["fallback": .string("most-recent"),
                             "clicks": .table(["browser": .string("com.brave.Browser")])])
        XCTAssertEqual(recent.value(at: jsonPath("web", "default"))?.string, "brave")
        XCTAssertNil(recent.value(at: jsonPath("web", "clicks")), "a clicks section left empty goes")

        let other = folded(["clicks": .table(["browser": .string("company.thebrowser.Browser")])])
        XCTAssertEqual(other.value(at: jsonPath("web", "default"))?.string, "company.thebrowser.Browser")

        let modern = folded(["default": .string("safari"), "fallback": .string("brave:Work")])
        XCTAssertEqual(modern.value(at: jsonPath("web", "default"))?.string, "safari")
        XCTAssertNil(modern.value(at: jsonPath("web", "fallback")))

        let untouched = folded(["fallback": .string("most-recent")])
        XCTAssertNil(untouched.value(at: jsonPath("web", "default")), "nothing chosen stays unset")
    }

    func testMigrationLeavesModernReferencesAlone() {
        let root: [String: ConfigValue] = [
            "web": .table(["default": .string("brave"),
                           "routes": .table(["x.com": .string("brave:Xonar")])]),
        ]
        let migrated = normalized(root)
        XCTAssertEqual(migrated.value(at: jsonPath("web", "default"))?.string, "brave")
        XCTAssertEqual(migrated.value(at: jsonPath("web", "routes", "x.com"))?.string, "brave:Xonar")
    }

    private static func tree(_ path: [String], _ value: ConfigValue) -> [String: ConfigValue] {
        var node = value
        for key in path.dropFirst().reversed() {
            node = .table([key: node])
        }
        return [path[0]: node]
    }
}
