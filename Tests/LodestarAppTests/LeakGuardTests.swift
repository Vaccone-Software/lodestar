@testable import lodestar
@testable import LodestarCore
@testable import LodestarDraft
@testable import LodestarShell
@testable import LodestarText
@testable import LodestarWindows
import XCTest

final class LeakGuardTests: XCTestCase {
    func testTheGuardIsInstalledWhicheverClassRuns() {
        XCTAssertTrue(LeakGuard.installed)
    }

    func testAStaticLeftChangedIsNamedWithBothValuesAndPutBack() {
        let leaks = LeakGuard.leaks { ActivePolicy.frameOverride = NSRect(x: 1, y: 2, width: 3, height: 4) }
        XCTAssertEqual(leaks.count, 1)
        let leak = leaks.first ?? ""
        XCTAssertTrue(leak.hasPrefix("ActivePolicy.frameOverride was nil when this test began and is (1.0, 2.0, 3.0, 4.0) after it."), leak)
        XCTAssertNil(ActivePolicy.frameOverride, "put back, so the next test does not inherit the leak")
    }

    func testAnOverrideIsNotALeakAndIsOverWhenItsScopeEnds() {
        XCTAssertEqual(LeakGuard.leaks { withPresentationFrame(Stage.screen) { XCTAssertEqual(ActivePolicy.frameOverride, Stage.screen) } }, [])
        XCTAssertNil(ActivePolicy.frameOverride)
        XCTAssertThrowsError(try withPresentationFrame(Stage.screen) { throw CocoaError(.fileNoSuchFile) })
        XCTAssertNil(ActivePolicy.frameOverride, "a throw ends it too")
    }

    func testAStaticSetByTheTestIsPutBackAtItsEnd() {
        setOverride(\ActivePolicy.Type.frameOverride, to: Stage.screen)
        XCTAssertEqual(ActivePolicy.frameOverride, Stage.screen)
        setOverride(\ActivePolicy.Type.frameOverride, to: NSRect(x: 5, y: 5, width: 5, height: 5))
        XCTAssertEqual(ActivePolicy.frameOverride, NSRect(x: 5, y: 5, width: 5, height: 5))
    }

    func testAClosureIsComparedByWhatItAnswers() {
        let moved = LeakGuard.leaks { Accessibility.reduceMotion = { true } }
        XCTAssertEqual(moved.count, 1)
        XCTAssertTrue(moved.first?.hasPrefix("Accessibility.reduceMotion was false when this test began and is true after it.") ?? false,
                      "\(moved)")
        XCTAssertFalse(Accessibility.reduceMotion(), "put back")

        XCTAssertEqual(LeakGuard.leaks { Log.listener = { _ in } }.first?.hasPrefix("Log.listener was none"), true)
        XCTAssertNil(Log.listener)
        XCTAssertEqual(LeakGuard.leaks { BarTheme.accentColor = { BarTheme.internationalOrange } }, [])
    }

    func testTheWordListsAreInstalledBeforeAnyTestAndAreWatchedLikeAnyOther() throws {
        let installed = try XCTUnwrap(CommonWords.frequentListURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: installed.path), installed.path)
        XCTAssertNotNil(DictationLexicon.given)
        let leaks = LeakGuard.leaks { CommonWords.frequentListURL = URL(fileURLWithPath: "/elsewhere.txt") }
        XCTAssertEqual(leaks.count, 1)
        XCTAssertEqual(CommonWords.frequentListURL, installed, "put back")
    }

    func testNoTestAssignsAStaticTheGuardCannotWatchExceptThroughAnOverride() throws {
        let unwatched = ["Pointer.post", "Sounds.play", "FileSense.thumbnailer", "FileSense.dataless", "FileSense.clock",
                         "Players.send", "Players.clock"]
        let patterns = try unwatched.map { try ($0, NSRegularExpression(pattern: "(?<![A-Za-z0-9_.])\($0)\\s*=[^=]")) }
        let tests = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let exempt: Set = ["Stage.swift", "Overrides.swift", "LeakRegistry.swift", "LeakGuardTests.swift"]
        var offenders: [String] = []
        for case let url as URL in try XCTUnwrap(FileManager.default.enumerator(at: tests, includingPropertiesForKeys: nil)) {
            guard url.pathExtension == "swift", !exempt.contains(url.lastPathComponent) else { continue }
            let lines = try String(contentsOf: url, encoding: .utf8).components(separatedBy: "\n")
            for (number, line) in lines.enumerated() where !line.trimmingCharacters(in: .whitespaces).hasPrefix("//") {
                for (name, assignment) in patterns where line.contains(name)
                    && assignment.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length)) != nil
                {
                    offenders.append("\(url.lastPathComponent):\(number + 1) assigns \(name)")
                }
            }
        }
        XCTAssertEqual(offenders, [], "set it with setOverride, which puts it back")
    }
}
