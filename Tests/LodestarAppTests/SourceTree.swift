import Foundation
import XCTest

/// The sources by where they came from: the app target and LodestarCore were split into modules, and a check that
/// reads "the app" or "the core" reads every module now holding what used to be there.
enum SourceTree {
    static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static let sources = root.appendingPathComponent("Sources")

    /// What was the `lodestar` target.
    static let appModules = ["LodestarShell", "LodestarEditor", "LodestarDraft", "LodestarNavigator", "LodestarSettings",
                             "lodestar"]
    /// What was LodestarCore.
    static let coreModules = ["LodestarText", "LodestarCore", "LodestarRecords", "LodestarClipboard", "LodestarConfig",
                              "LodestarLanguage", "LodestarWindows", "LodestarEngine"]
    /// The rest of Sources.
    static let otherTargets = ["LodestarEars", "LodestarMLX", "LodestarModels", "LodestarClipboardReader", "probe"]

    static var app: [URL] {
        directories(appModules)
    }

    static var core: [URL] {
        directories(coreModules)
    }

    static func directories(_ names: [String]) -> [URL] {
        names.map { sources.appendingPathComponent($0, isDirectory: true) }
    }

    static func swiftFiles(in directories: [URL]) -> [URL] {
        directories.flatMap { directory in
            (FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil)?
                .compactMap { $0 as? URL } ?? [])
                .filter { $0.pathExtension == "swift" }
        }.sorted { $0.path < $1.path }
    }

    /// The one file of this name among the app's and the core's modules.
    static func file(_ name: String, file: StaticString = #filePath, line: UInt = #line) -> URL {
        let found = swiftFiles(in: app + core).filter { $0.lastPathComponent == name }
        XCTAssertEqual(found.count, 1, "one \(name) among the app's and the core's sources", file: file, line: line)
        return found.first ?? sources.appendingPathComponent(name)
    }
}

final class SourceTreeTests: XCTestCase {
    func testEveryTargetUnderSourcesIsAccountedFor() throws {
        let present = try FileManager.default.contentsOfDirectory(atPath: SourceTree.sources.path)
            .filter { !$0.hasPrefix(".") }
        let known = Set(SourceTree.appModules + SourceTree.coreModules + SourceTree.otherTargets)
        XCTAssertEqual(Set(present).subtracting(known), [], "a directory under Sources that no scan knows about")
        XCTAssertEqual(known.subtracting(present), [], "a listed target that is not under Sources")
    }

    func testTheScansFindTheWholeAppAndTheWholeCore() {
        XCTAssertGreaterThan(SourceTree.swiftFiles(in: SourceTree.app).count, 120, "the app's sources were found")
        XCTAssertGreaterThan(SourceTree.swiftFiles(in: SourceTree.core).count, 220, "the core's sources were found")
    }
}
