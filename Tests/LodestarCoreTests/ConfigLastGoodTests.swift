import Foundation
@testable import LodestarConfig
import XCTest

final class ConfigLastGoodTests: XCTestCase {
    private var directory: URL!
    private var file: URL!
    private var kept: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("lodestar-lastgood-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        file = directory.appendingPathComponent("lodestar.json")
        kept = directory.appendingPathComponent("config-last-good.json")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
    }

    private func write(_ text: String) throws {
        try text.write(to: file, atomically: true, encoding: .utf8)
    }

    private let mine = #"{"clipboard": {"enabled": false}, "scroll": {"speed": 2222}}"#
    private let broken = #"{"clipboard": {"enabled": false}, "scroll": {"speed": 2222}"#

    func testABrokenFileAtLaunchStandsOnTheLastGoodOne() throws {
        try write(mine)
        XCTAssertEqual(Config.loadSnapshot(from: file, lastGood: kept).problems, [])
        XCTAssertEqual(try String(contentsOf: kept, encoding: .utf8), mine)

        let elsewhere = directory.appendingPathComponent("after-a-relaunch.json")
        try broken.write(to: elsewhere, atomically: true, encoding: .utf8)
        let loaded = Config.loadSnapshot(from: elsewhere, lastGood: kept)
        XCTAssertFalse(loaded.problems.isEmpty, "the break is still told")
        XCTAssertFalse(loaded.config.clipboardEnabled, "what was turned off stays off")
        XCTAssertEqual(loaded.config.scrollSpeed, 2222)
        XCTAssertEqual(try String(contentsOf: kept, encoding: .utf8), mine, "a broken file never replaces the copy")
    }

    func testABrokenFileWithNoCopyKeepsNothingAndSendsNothing() throws {
        try write(broken)
        let loaded = Config.loadSnapshot(from: file, lastGood: kept)
        XCTAssertFalse(loaded.problems.isEmpty)
        XCTAssertFalse(loaded.config.clipboardEnabled, "nobody can say the history was wanted")
        XCTAssertFalse(loaded.config.dailyCount)
        XCTAssertFalse(FileManager.default.fileExists(atPath: kept.path))
    }

    func testAMissingFileIsStillTheDefaults() {
        let loaded = Config.loadSnapshot(from: file, lastGood: kept)
        XCTAssertEqual(loaded.config.clipboardEnabled, Config().clipboardEnabled)
        XCTAssertEqual(loaded.config.dailyCount, Config().dailyCount)
    }

    func testTheCopyIsReadableByItsOwnerAlone() throws {
        try write(mine)
        _ = Config.loadSnapshot(from: file, lastGood: kept)
        let mode = try FileManager.default.attributesOfItem(atPath: kept.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
    }

    func testAnyOtherFileKeepsNoCopyUnlessAsked() throws {
        try write(mine)
        _ = Config.loadSnapshot(from: file)
        XCTAssertFalse(FileManager.default.fileExists(atPath: kept.path))
    }
}
