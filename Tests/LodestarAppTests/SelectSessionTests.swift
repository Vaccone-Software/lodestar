import AppKit
import XCTest
@testable import lodestar
@testable import LodestarCore

/// One select session, from entry to its end: what it counts, what it
/// records, and what it leaves behind.
final class SelectSessionTests: XCTestCase {
    private var stage: Stage!
    private var directory: URL!

    override func setUp() {
        stage = Stage()
        stage.model.stand(WindowModel.Window(
            id: 9, element: AXUIElementCreateSystemWide(), pid: 1, appName: "Brave Browser",
            bundleID: "com.brave.Browser", title: "page",
            frame: CGRect(x: 0, y: 0, width: 1600, height: 1000),
            isMinimized: false, isAlive: true, lastFocused: Date()))
        stage.engine.select.sensing = { _, _ in }
        stage.engine.select.harvesting = { _, _, completion in completion([]) }
        stage.engine.select.copyOnComplete = false
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("lodestar-select-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() {
        stage.engine.select.exit()
        stage = nil
        try? FileManager.default.removeItem(at: directory)
    }

    private func settle(_ what: String, file: StaticString = #filePath, line: UInt = #line,
                        until condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(60)
        while !condition() {
            guard Date() < deadline else { XCTFail("never settled: \(what)", file: file, line: line); return }
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
    }

    /// Sticky `lode ⇧;`: each fire rescans. The rescan began a new session
    /// over the old one without ending it, so N fires counted the verb
    /// N + 1 times and wrote one record. Each session now ends as every
    /// session does before the next begins: as many records as verbs.
    func testEachStickyRescanEndsTheSessionBeforeTheNextBegins() {
        let store = ObservationStore(file: directory.appendingPathComponent("observations.json"),
                                     vault: SealedFixture.vault(directory))
        let select = stage.engine.select
        select.observations = store
        XCTAssertTrue(select.enter(door: .click, sticky: true))
        for fired in 1...3 {
            select.rescanClick()
            settle("rescan \(fired)") { store.observations.verbs["hints"] == fired + 1 }
        }
        select.exit()
        let sessions = store.observations.selects.values.reduce(0) { $0 + $1.completed + $1.abandoned }
        XCTAssertEqual(store.observations.verbs["hints"], 4)
        XCTAssertEqual(sessions, 4, "one record for each session counted")
    }
}
