import AppKit
@testable import lodestar
@testable import LodestarConfig
@testable import LodestarSettings
import XCTest

final class SettingsFolderTests: XCTestCase {
    private let keep = 3

    private func window(_ written: @escaping (String, ConfigValue) -> Void) -> SettingsController {
        let settings = SettingsController()
        settings.apply = { path, value in written(path, value); return nil }
        return settings
    }

    private func letter(_ settings: SettingsController) throws -> String {
        let index = try XCTUnwrap(settings.sectionsForTesting[keep].rows.firstIndex { $0.path == "clipboard.save-to" })
        return SettingsModel.labelAlphabet[index]
    }

    func testSaveImagesToIsAFolder() throws {
        let rows = SettingsModel.catalog(config: Config(), machine: .init())[keep].rows
        let row = try XCTUnwrap(rows.first { $0.path == "clipboard.save-to" })
        XCTAssertEqual(row.control, .folder("~/Downloads"))
        XCTAssertTrue(row.isDefault)
    }

    func testTheLetterOpensThePanelWhereTheFolderIsAndWritesTheChoice() throws {
        var written: [(String, ConfigValue)] = []
        let settings = window { written.append(($0, $1)) }
        var openedAt: URL?
        settings.chooseFolder = { start in
            openedAt = start
            return URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Pictures/Clips", isDirectory: true)
        }
        settings.renderForTesting(place: keep)
        try settings.pressForTesting(letter(settings))
        XCTAssertEqual(openedAt?.standardizedFileURL.path,
                       URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Downloads").path)
        XCTAssertEqual(written.map(\.0), ["clipboard.save-to"])
        XCTAssertEqual(written.first?.1, .string("~/Pictures/Clips"), "the home folder written as ~")
        settings.close()
    }

    func testACancelledPanelWritesNothing() throws {
        var written: [(String, ConfigValue)] = []
        let settings = window { written.append(($0, $1)) }
        settings.chooseFolder = { _ in nil }
        settings.renderForTesting(place: keep)
        try settings.pressForTesting(letter(settings))
        XCTAssertTrue(written.isEmpty)
        settings.close()
    }
}
