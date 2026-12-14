@testable import LodestarConfig
@testable import LodestarCore
import XCTest

final class ConfigEditTests: XCTestCase {
    private var directory: URL!
    private var file: URL!

    override func setUp() {
        super.setUp()
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("lodestar-config-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        file = directory.appendingPathComponent("lodestar.json")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    private func write(_ text: String) {
        try? text.write(to: file, atomically: true, encoding: .utf8)
    }

    private var onDisk: String {
        (try? String(contentsOf: file, encoding: .utf8)) ?? ""
    }

    func testEditsAnExistingConfigAndKeepsEverythingElse() throws {
        write(#"{"graph": {"s": "Slack"}, "scroll": {"speed": 2200}}"#)
        try Config.edit(in: file) { tree in
            Json.setting(tree, path: ["scroll", "speed"], to: .int(2400))!
        }
        let round = try Json.parse(onDisk)
        XCTAssertEqual(round.value(at: ["scroll", "speed"]), .int(2400))
        XCTAssertEqual(round.value(at: ["graph", "s"]), .string("Slack"), "the rest rides untouched")
        XCTAssertEqual(round["version"], .string(Lodestar.version), "every write stamps the release")
    }

    func testWritesAFreshConfigWhenNoneExists() throws {
        try Config.edit(in: file) { tree in
            Json.setting(tree, path: ["scroll", "speed"], to: .int(2400))!
        }
        XCTAssertEqual(try Json.parse(onDisk).value(at: ["scroll", "speed"]), .int(2400))
    }

    func testRefusesToWriteOverAConfigThatDoesNotParse() {
        let broken = "{\n  // mine\n  \"graph\": {\"s\": \"Slack\"}\n}"
        write(broken)

        XCTAssertThrowsError(try Config.edit(in: file) { tree in
            Json.setting(tree, path: ["scroll", "speed"], to: .int(2400))!
        }) { error in
            guard case Config.EditError.unparsed = error else {
                return XCTFail("expected .unparsed, got \(error)")
            }
        }
        XCTAssertEqual(onDisk, broken, "the user's file must be exactly as they left it")
    }

    func testRefusesToWriteOverAConfigThatIsNotUTF8() {
        try? Data([0x7B, 0x80, 0x7D]).write(to: file)

        XCTAssertThrowsError(try Config.edit(in: file) { _ in ["a": .bool(true)] }) { error in
            guard case Config.EditError.unreadable = error else {
                return XCTFail("expected .unreadable, got \(error)")
            }
        }
        XCTAssertEqual(try? Data(contentsOf: file), Data([0x7B, 0x80, 0x7D]))
    }

    func testATransformThatThrowsWritesNothing() {
        let original = #"{"graph": {"s": "Slack"}}"#
        write(original)
        struct Nope: Error {}

        XCTAssertThrowsError(try Config.edit(in: file) { _ in throw Nope() })
        XCTAssertEqual(onDisk, original)
    }

    func testLoadReportsAnUnparseableFileWithoutReplacingIt() {
        let broken = "{ not json at all"
        write(broken)
        let (config, problems) = Config.load(from: file)
        XCTAssertEqual(onDisk, broken, "load must never write over a file it could not read")
        XCTAssertFalse(problems.isEmpty, "and it must say so")
        XCTAssertEqual(config.scrollSpeed, Config().scrollSpeed, "defaults in memory only")
    }

    func testLoadDoesNotReplaceANonUTF8File() {
        let bytes = Data([0x7B, 0x80, 0x7D])
        try? bytes.write(to: file)
        let (_, problems) = Config.load(from: file)
        XCTAssertEqual(try? Data(contentsOf: file), bytes)
        XCTAssertTrue(problems.contains { $0.contains("UTF-8") }, "\(problems)")
    }

    func testLoadWritesDefaultsOnlyWhenNothingIsThere() {
        let (_, problems) = Config.load(from: file)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        XCTAssertEqual(problems, [])
        XCTAssertEqual(try? Json.parse(onDisk)["version"], .string(Lodestar.version))
    }

    func testLoadReportsAnOverflowingNumberWhereItIs() {
        let text = #"{"scroll": {"speed": -1e400}}"#
        write(text)
        let (_, problems) = Config.load(from: file)
        XCTAssertTrue(problems.contains {
            $0.hasPrefix("config parse failed (lodestar.json:1:22: ")
                && $0.hasSuffix("; using defaults — lodestar.json left untouched")
        }, "\(problems)")
        XCTAssertEqual(onDisk, text)
    }

    func testLoadReportsValuesItHadToDrop() {
        write(#"{"graph": {"s": ["Slack"]}}"#)
        let (_, problems) = Config.load(from: file)
        XCTAssertTrue(problems.contains { $0.contains("graph.s") && $0.contains("list") }, "\(problems)")
    }
}
