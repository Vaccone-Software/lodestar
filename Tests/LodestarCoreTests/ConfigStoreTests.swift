import Foundation
@testable import LodestarConfig
@testable import LodestarCore
import StoicJSON
import StoicSettings
import XCTest

final class ConfigStoreTests: XCTestCase {
    private var directory: URL!
    private var file: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("lodestar-configstore-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        file = directory.appendingPathComponent("lodestar.json")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
    }

    private func write(_ text: String) throws {
        try text.write(to: file, atomically: true, encoding: .utf8)
    }

    private var onDisk: String {
        (try? String(contentsOf: file, encoding: .utf8)) ?? ""
    }

    private func stamped(_ tree: [String: ConfigValue]) -> String {
        var tree = tree
        tree["$schema"] = .string("lodestar-schema.json")
        tree["version"] = .string(Lodestar.version)
        return Json.emit(tree)
    }

    private var realistic: [String: ConfigValue] {
        [
            "lode": .table(["trigger": .string("left-command"), "tap": .bool(false)]),
            "app": .table(["auto-update": .bool(false), "channel": .string("preview")]),
            "gestures": .table(["scroll": .bool(false), "hints": .bool(false)]),
            "web": .table([
                "search-url": .string("https://search.brave.com/search?q=%s&source=lodestar"),
                "links": .table([
                    "mail": .table(["url": .string("https://mail.google.com/mail/u/0/#inbox"), "profile": .string("brave:Work")]),
                    "quoted": .table(["url": .string("https://example.com/?q=\"a b\"&back=\\slash")]),
                ]),
                "routes": .table(["github.com": .string("brave:Work"), "news.ycombinator.com": .string("brave:Home")]),
            ]),
            "scroll": .table(["speed": .double(2200.5)]),
            "meetings": .table(["enabled": .bool(true), "calendars": .table(["Work": .string("brave:Work")])]),
            "clipboard": .table(["max-size-mb": .int(900), "exclude-apps": .table(["com.1password.1password": .bool(true)])]),
            "editor": .table(["enabled": .bool(false)]),
            "observations": .table(["logbook": .bool(false)]),
            "coach": .table(["stand": .bool(true)]),
            "keys": .table(["10": .string("§"), "50": .string("`")]),
            "graph": .table([
                "b": .table(["x": .string("brave:Work"), "y": .string("Xonar \u{1F680} café")]),
                "eo": .string("Outlook"),
                "g": .string("Ghostty"),
                "s": .string("Slack\ttab \"quoted\" back\\slash"),
            ]),
            "zz-unknown": .table(["note": .string("kept for validation to flag"), "a": .int(1)]),
        ]
    }

    func testACanonicalFileRoundTripsByteForByte() throws {
        let original = stamped(realistic)
        try write(original)
        try Config.edit(in: file) { tree in
            Json.setting(tree, path: ["scroll", "speed"], to: .int(2400))!
        }
        XCTAssertNotEqual(onDisk, original)
        var changed = realistic
        changed["scroll"] = .table(["speed": .int(2400)])
        XCTAssertEqual(onDisk, stamped(changed), "one change, the bytes the old emitter wrote for it")
        try Config.edit(in: file) { tree in
            Json.setting(tree, path: ["scroll", "speed"], to: .double(2200.5))!
        }
        XCTAssertEqual(onDisk, original, "and back, byte for byte")
    }

    func testTheBytesAreThePinnedCanonicalFile() throws {
        try write("""
        {
          "zebra": true,
          "web": {"routes": {"b.com": "brave:B", "a.com": "brave:A"}},
          "lode": {"trigger": "left-command"},
          "graph": {"g": "Ghostty", "b": {"x": "brave:Work"}}
        }
        """)
        try Config.edit(in: file) { Json.setting($0, path: ["scroll", "speed"], to: .int(2200))! }
        XCTAssertEqual(onDisk, """
        {
          "$schema": "lodestar-schema.json",
          "version": "\(Lodestar.version)",
          "lode": {
            "trigger": "left-command"
          },
          "web": {
            "routes": {
              "a.com": "brave:A",
              "b.com": "brave:B"
            }
          },
          "scroll": {
            "speed": 2200
          },
          "graph": {
            "b": {
              "x": "brave:Work"
            },
            "g": "Ghostty"
          },
          "zebra": true
        }

        """)
    }

    func testTheOnlySpellingDifferenceIsBackspaceAndFormFeed() throws {
        let tricky = "a\u{8}b\u{c}c\u{1}d\u{1f}e\u{7f}f\u{2028}g/h"
        try Config.edit(in: file) { tree in
            Json.setting(tree, path: ["graph", "s"], to: .string(tricky))!
        }
        let text = onDisk
        XCTAssertTrue(text.contains(#""a\bb\fc\u0001d\u001fe"#), text)
        let old = stamped(["graph": .table(["s": .string(tricky)])])
        XCTAssertEqual(text.replacingOccurrences(of: #"\b"#, with: #"\u0008"#)
            .replacingOccurrences(of: #"\f"#, with: #"\u000c"#), old)
        XCTAssertEqual(try Json.parse(text).value(at: ["graph", "s"]), .string(tricky))
    }

    func testAFirstLaunchWritesTheHeaderAlone() {
        let (_, problems) = Config.load(from: file)
        XCTAssertEqual(problems, [])
        XCTAssertEqual(onDisk, "{\n  \"$schema\": \"lodestar-schema.json\",\n  \"version\": \"\(Lodestar.version)\"\n}\n")
        let mode = (try? FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int) ?? -1
        XCTAssertEqual(mode, 0o600)
    }

    func testDifferentlyLaidOutFilesConvergeOnTheSameBytes() throws {
        let messy = """
        {
            "graph": {"s": "Slack", "g": "Ghostty",},
            "hyper": {"trigger": "left-command"},
            "scroll": {"step": 60, "speed": 2200.0},
            "$schema": "elsewhere.json",
            "version": "0.1.0"
        }
        """
        let tidy = stamped([
            "lode": .table(["trigger": .string("left-command")]),
            "scroll": .table(["speed": .int(2200)]),
            "graph": .table(["g": .string("Ghostty"), "s": .string("Slack")]),
        ])
        let other = directory.appendingPathComponent("other.json")
        try write(messy)
        try tidy.write(to: other, atomically: true, encoding: .utf8)
        let edit: ([String: ConfigValue]) -> [String: ConfigValue] = {
            Json.setting($0, path: ["scroll", "speed"], to: .int(2400))!
        }
        try Config.edit(in: file, edit)
        try Config.edit(in: other, edit)
        XCTAssertEqual(onDisk, try String(contentsOf: other, encoding: .utf8))
        XCTAssertTrue(onDisk.hasPrefix("{\n  \"$schema\": \"lodestar-schema.json\",\n  \"version\": \"\(Lodestar.version)\",\n  \"lode\""),
                      "the header is the app's, whatever the file held")
        XCTAssertFalse(onDisk.contains("hyper"))
    }

    func testTwoStoresOnOneFileEachApplyToTheOthersResult() throws {
        _ = try ConfigStore.store(at: file)
        let other = try ConfigStore.Store.open(at: file.path, schema: ConfigStore.schema,
                                               format: .handEdited, options: ConfigStore.options())
        for n in 0 ..< 3 {
            try Config.edit(in: file) { Json.setting($0, path: ["graph", "a\(n)"], to: .string("A"))! }
            try other.blockingUpdate(waitingUpTo: .seconds(2)) { value in
                let tree = Json.setting(ConfigStore.tree(of: value), path: ["graph", "b\(n)"], to: .string("B"))!
                value = try ConfigStore.file(from: tree)
            }
        }
        let tree = try Json.parse(onDisk)
        for n in 0 ..< 3 {
            XCTAssertEqual(tree.value(at: ["graph", "a\(n)"]), .string("A"))
            XCTAssertEqual(tree.value(at: ["graph", "b\(n)"]), .string("B"))
        }
        XCTAssertEqual(onDisk, stamped(tree.filter { $0.key != "$schema" && $0.key != "version" }))
    }

    private let withComment = "{\n  // mine\n  \"graph\": {\"s\": \"Slack\"}\n}"

    func testNoEditOrWriteGoesOverAFileThatDoesNotParse() throws {
        try write(withComment)
        XCTAssertThrowsError(try Config.edit(in: file) { Json.setting($0, path: ["scroll", "speed"], to: .int(1))! }) {
            guard case let Config.EditError.unparsed(detail) = $0 else { return XCTFail("\($0)") }
            XCTAssertTrue(detail.hasPrefix("lodestar.json:2:3: comments are not allowed in this file; remove it"), detail)
        }
        XCTAssertThrowsError(try Config.write(tree: ["scroll": .table(["speed": .int(1)])], to: file))
        XCTAssertEqual(onDisk, withComment)
    }

    func testTheCommandLineSeesNoTreeAndSoWritesNothing() throws {
        try write(withComment)
        XCTAssertNil(Config.userTree(from: file))
        try write("{}")
        XCTAssertEqual(Config.userTree(from: file)?.isEmpty, true)
        try FileManager.default.removeItem(at: file)
        XCTAssertEqual(Config.userTree(from: file)?.isEmpty, true, "no file is an empty config, not a broken one")
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), "reading never creates it")
    }

    func testLoadSaysWhereAndLeavesTheFile() throws {
        try write("{\n  \"scroll\": {\n    \"speed\": 2200,,\n  }\n}")
        let before = onDisk
        let (config, problems) = Config.load(from: file)
        XCTAssertEqual(problems.count, 1, "\(problems)")
        XCTAssertTrue(problems[0].hasPrefix("config parse failed (lodestar.json:3:19: "), problems[0])
        XCTAssertTrue(problems[0].hasSuffix("); using defaults — lodestar.json left untouched"), problems[0])
        XCTAssertEqual(config.scrollSpeed, Config().scrollSpeed)
        XCTAssertEqual(onDisk, before)
    }

    func testARepeatedKeyIsAWarningAndTheLastOneIsUsed() throws {
        try write("{\n  \"scroll\": {\n    \"speed\": 2200,\n    \"speed\": 2400\n  }\n}")
        let before = onDisk
        let (config, problems) = Config.load(from: file)
        XCTAssertEqual(config.scrollSpeed, 2400, "the last one counts, not the defaults")
        XCTAssertEqual(problems.count, 1, "\(problems)")
        XCTAssertTrue(problems[0].hasPrefix("config warning: lodestar.json:4:5: "), problems[0])
        XCTAssertFalse(problems[0].contains("using defaults"), problems[0])
        XCTAssertEqual(onDisk, before, "loading never writes")
        XCTAssertEqual(Config.userTree(from: file)?.value(at: ["scroll", "speed"]), .int(2400), "an edit starts from the last one")
    }

    func testATopLevelThatIsNotAnObjectIsAProblemAndIsKept() throws {
        try write("[1, 2]")
        let (_, problems) = Config.load(from: file)
        XCTAssertTrue(problems[0].hasPrefix("config parse failed (lodestar.json:1:1: expected an object, found array)"), problems[0])
        XCTAssertThrowsError(try Config.edit(in: file) { $0 })
        XCTAssertEqual(onDisk, "[1, 2]")
    }

    func testResetKeepsTheBrokenFileAndWritesTheDefaults() throws {
        try write(withComment)
        let backup = directory.appendingPathComponent("lodestar.json.backup-now")
        let kept = try Config.reset(at: file, backingUpTo: backup)
        XCTAssertEqual(kept, backup)
        XCTAssertEqual(try String(contentsOf: backup, encoding: .utf8), withComment, "the person's bytes, exactly")
        XCTAssertEqual(onDisk, "{\n  \"$schema\": \"lodestar-schema.json\",\n  \"version\": \"\(Lodestar.version)\"\n}\n")
        XCTAssertNoThrow(try Config.edit(in: file) { Json.setting($0, path: ["scroll", "speed"], to: .int(2400))! })
    }

    func testResetOfAGoodFileKeepsItToo() throws {
        try write(stamped(realistic))
        let backup = directory.appendingPathComponent("lodestar.json.backup-now")
        XCTAssertEqual(try Config.reset(at: file, backingUpTo: backup), backup)
        XCTAssertEqual(try String(contentsOf: backup, encoding: .utf8), stamped(realistic))
        XCTAssertTrue(onDisk.contains("\"version\"") && !onDisk.contains("graph"))
    }

    func testResetOfNoFileMakesOneAndKeepsNothing() throws {
        let backup = directory.appendingPathComponent("lodestar.json.backup-now")
        XCTAssertNil(try Config.reset(at: file, backingUpTo: backup))
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: backup.path))
    }

    func testResetRefusesToWriteOverAnEarlierBackup() throws {
        try write(withComment)
        let backup = directory.appendingPathComponent("lodestar.json.backup-now")
        try "earlier".write(to: backup, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try Config.reset(at: file, backingUpTo: backup)) {
            guard case Config.ResetError.backupFailed = $0 else { return XCTFail("\($0)") }
        }
        XCTAssertEqual(onDisk, withComment)
        XCTAssertEqual(try String(contentsOf: backup, encoding: .utf8), "earlier")
    }

    func testAnOldBuildsLockIsWaitedOnForTwoSecondsThenBusy() throws {
        try write(stamped(["scroll": .table(["speed": .int(2400)])]))
        let before = try Data(contentsOf: file)
        let held = open(file.path + ".lock", O_RDWR | O_CREAT, 0o600)
        XCTAssertGreaterThanOrEqual(held, 0)
        XCTAssertEqual(flock(held, LOCK_EX | LOCK_NB), 0)
        defer { close(held) }
        var ran = false
        let started = Date()
        XCTAssertThrowsError(try Config.edit(in: file) { ran = true; return $0 }) {
            guard case let Config.EditError.busy(detail) = $0 else { return XCTFail("\($0)") }
            XCTAssertEqual(detail, "waited 2 s for the lock on lodestar.json")
        }
        let waited = Date().timeIntervalSince(started)
        XCTAssertGreaterThanOrEqual(waited, 1.9)
        XCTAssertLessThan(waited, 3.5)
        XCTAssertFalse(ran)
        XCTAssertEqual(try Data(contentsOf: file), before)
    }

    func testTheNewBuildsLockKeepsAnOldBuildOut() throws {
        try write("{}")
        var refused = false
        try Config.edit(in: file) { tree in
            let other = open(file.path + ".lock", O_RDWR | O_CREAT, 0o600)
            defer { close(other) }
            refused = flock(other, LOCK_EX | LOCK_NB) != 0
            return Json.setting(tree, path: ["scroll", "speed"], to: .int(2400))!
        }
        XCTAssertTrue(refused)
    }

    func testAnEditAppliesToWhatTheFileHoldsNow() throws {
        try write(stamped(["scroll": .table(["speed": .int(2400)])]))
        _ = Config.load(from: file)
        try write(stamped(["scroll": .table(["speed": .int(2400)]), "graph": .table(["s": .string("Slack")])]))
        try Config.edit(in: file) { Json.setting($0, path: ["clipboard", "max-size-mb"], to: .int(900))! }
        let tree = try Json.parse(onDisk)
        XCTAssertEqual(tree.value(at: ["graph", "s"]), .string("Slack"), "the other writer's key rides")
        XCTAssertEqual(tree.value(at: ["clipboard", "max-size-mb"]), .int(900))
    }
}

extension ConfigStoreTests {
    func testNumbersAreSpeltAsBefore() throws {
        for value in [200.5, 450.25, 600.1, 1000.5, 3999.9, 1234.456, 2000.0 / 3.0] {
            try Config.edit(in: file) { Json.setting($0, path: ["scroll", "speed"], to: .double(value))! }
            let old = stamped(["scroll": .table(["speed": .double(value)])])
            XCTAssertEqual(onDisk, old, "\(value)")
        }
    }
}
