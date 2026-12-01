import AppKit
import Stoic
import StoicTesting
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
        stage.engine.select.sensing = { _ in nil }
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

    /// What a session's reading finds, handed in when the test says: the
    /// readings asked for, in order, each still waiting for its words.
    private final class Reader {
        private(set) var asked: [CheckedContinuation<[SelectController.Found]?, Never>] = []
        @MainActor func read() async -> [SelectController.Found]? {
            await withCheckedContinuation { asked.append($0) }
        }
        func answer(_ index: Int, _ text: String) {
            asked[index].resume(returning: [(element: AXUIElementCreateSystemWide(),
                                             frame: CGRect(x: 20, y: 20, width: 200, height: 20),
                                             text: text, settable: false, bounded: false, lineTier: true)])
        }
    }

    /// Spin until `condition`, and at every turn hold that no words have
    /// landed in the session standing.
    private func settleReadingNothing(_ what: String, file: StaticString = #filePath, line: UInt = #line,
                                      until condition: () -> Bool) {
        settle(what, file: file, line: line) {
            XCTAssertEqual(stage.engine.select.world, .none, "words landed while waiting for \(what)", file: file, line: line)
            return condition()
        }
    }

    /// The reading of a session that has ended answers late: its words land
    /// nowhere, and the next session reads only its own. The session's
    /// machine ends the reading's work when the session ends; that the
    /// words come back to the main thread after it must not matter.
    func testWordsReadForASessionThatEndedLandNowhere() {
        let select = stage.engine.select
        let reader = Reader()
        select.sensing = { _ in await reader.read() }
        XCTAssertTrue(select.enter(door: .anchor))
        settle("the first session asked") { reader.asked.count == 1 }
        select.exit()
        reader.answer(0, "stale harbor")
        XCTAssertTrue(select.enter(door: .anchor))
        // The next session's reading starts only once the last one's work
        // has stopped, so by its ask the late words have come and gone.
        settleReadingNothing("the second session asked") { reader.asked.count == 2 }
        reader.answer(1, "fresh quartz")
        settle("the second session's words landed") { select.world == .ax }
    }

    /// A sticky click door's rescan ends the fired session's reading. Its
    /// words arriving during the beat before the next session, or after,
    /// land in neither.
    func testWordsReadForASessionARescanEndedLandNowhere() {
        let select = stage.engine.select
        let reader = Reader()
        select.sensing = { _ in await reader.read() }
        XCTAssertTrue(select.enter(door: .click, sticky: true))
        settle("the first session asked") { reader.asked.count == 1 }
        select.rescanClick()
        reader.answer(0, "stale harbor")
        settleReadingNothing("the rescan's session asked") { reader.asked.count == 2 }
        reader.answer(1, "fresh quartz")
        settle("the rescan's session's words landed") { select.world == .ax }
    }

    /// Sticky fires closer together than the beat: the session the first
    /// one fired from rescans once, a beat after that first fire. Each fire
    /// restarting the beat left the old chips standing for as long as the
    /// hand kept firing, every pick landing on a screen read before it.
    func testFiresInsideTheBeatRescanOnceABeatAfterTheFirst() throws {
        let time = TestClock()
        let store = ObservationStore(file: directory.appendingPathComponent("observations.json"),
                                     vault: SealedFixture.vault(directory))
        let select = stage.engine.select
        select.observations = store
        func advance(_ duration: Duration) {
            let moved = expectation(description: "the clock moved")
            Task { await time.advance(by: duration); moved.fulfill() }
            wait(for: [moved], timeout: 60)
        }
        try withAmbient({ $0.clock = time.erased }) {
            XCTAssertTrue(select.enter(door: .click, sticky: true))
            let first = time.now
            select.rescanClick()
            let beat = first.advanced(by: SelectController.rescanAfter)
            settle("the beat began") { time.pendingDeadlines.contains(beat) }
            advance(.milliseconds(300))
            select.rescanClick()
            stage.settle(turns: 5)
            advance(.milliseconds(200))
            settle("the rescan a beat after the first fire") { store.observations.verbs["hints"] == 2 }
            advance(.milliseconds(600))
            stage.settle(turns: 5)
            XCTAssertEqual(store.observations.verbs["hints"], 2, "one rescan for the two fires")
        }
    }

    /// A pick that uniqueness made mid-word leaves the word's tail to be
    /// absorbed, so the hand finishing the word it planned types nothing
    /// into the app. Where no highlight stands (an aim, a native
    /// selection) nothing ended the tail, and a letter long after was
    /// swallowed. The tail lasts while the hand is still spelling.
    func testTheWordsTailIsLetGoOnceTheHandHasMovedOn() throws {
        let time = TestClock()
        let select = stage.engine.select
        select.commitOnUnique = true
        var aimed: [String?] = []
        select.aim = { _, word in aimed.append(word) }
        try withAmbient({ $0.clock = time.erased }) {
            XCTAssertTrue(select.enter(door: .aim))
            select.adopt([(element: AXUIElementCreateSystemWide(), frame: CGRect(x: 20, y: 20, width: 200, height: 20),
                           text: "quartz harbor", settable: false, bounded: false, lineTier: true)])
            _ = select.key("q", shift: false)
            XCTAssertEqual(select.key("u", shift: false), .done, "one word starts so: the pick is made")
            XCTAssertTrue(select.ghostHandleKey(key: "a", held: false, flags: []), "the hand finishing the word")
            let later = expectation(description: "the clock moved")
            Task { await time.advance(by: .seconds(30)); later.fulfill() }
            wait(for: [later], timeout: 60)
            XCTAssertFalse(select.ghostHandleKey(key: "r", held: false, flags: []),
                           "half a minute on, a letter is the hand's next thought, not the word")
        }
    }

    /// The second reading, counted: the first answer corrects the pixels,
    /// and any later one would not, so a reading asked for again shows. The
    /// first may be held, to press ⌘C while it is still reading.
    private final class Reading {
        private(set) var count = 0
        var holdsFirst = false
        private var held: (() -> Void)?
        func read(_ rects: [CGRect], _ answer: @escaping @Sendable ([String]) -> Void) {
            count += 1
            let lines = rects.map { _ in count == 1 ? "hello" : "jello" }
            if count == 1, holdsFirst { held = { answer(lines) } } else { answer(lines) }
        }
        func release() { held?(); held = nil }
    }

    /// A pick on "he1lo" copied, the mode ended, the highlight standing.
    private func holdCopied(_ reading: Reading) {
        let select = stage.engine.select
        select.copyOnComplete = true
        select.commitOnUnique = true
        select.rereading = { reading.read($0, $1) }
        XCTAssertTrue(select.enter(door: .anchor))
        // Beyond the focused window's edge, so the app is never asked to
        // drag over it: the second reading is the only one.
        select.adopt([(element: AXUIElementCreateSystemWide(), frame: CGRect(x: 1700, y: 20, width: 200, height: 20),
                       text: "he1lo", settable: false, bounded: false, lineTier: true)])
        _ = select.key("h", shift: false)
        _ = select.key("e", shift: false)
        XCTAssertEqual(select.copySelection(), .done)
        select.exit()
    }

    /// A held span's copy is read twice, and the second reading corrects
    /// what the pixels said. ⌘C on the highlight still standing served the
    /// raw pixels again over the corrected text, and asked for the readings
    /// again with nothing left to read them from.
    func testCommandCOnAStandingHighlightServesTheCorrectedText() throws {
        let reading = Reading()
        let board = SystemEvents.pasteboard
        holdCopied(reading)
        settle("the second reading corrected the copy") { board.string(forType: .string) == "hello" }
        XCTAssertTrue(stage.engine.select.ghostHandleKey(key: "c", held: false, flags: .maskCommand), "⌘C on the highlight")
        XCTAssertEqual(board.string(forType: .string), "hello", "the corrected text, not the pixels again")
        XCTAssertEqual(reading.count, 1, "the settled copy is served as it is, never read again")
    }

    /// ⌘C while the copy is still being read: what stands is served, and
    /// the reading under way finishes it, rather than starting over from
    /// the pixels with nothing to read them from.
    func testCommandCWhileTheCopyIsStillReadingLetsThatReadingFinishIt() throws {
        let reading = Reading()
        reading.holdsFirst = true
        let board = SystemEvents.pasteboard
        holdCopied(reading)
        XCTAssertEqual(reading.count, 1, "the reading has begun")
        XCTAssertEqual(board.string(forType: .string), "he1lo", "the pixels at once, so a paste is never early")
        XCTAssertTrue(stage.engine.select.ghostHandleKey(key: "c", held: false, flags: .maskCommand), "⌘C on the highlight")
        XCTAssertEqual(reading.count, 1, "no reading started over")
        reading.release()
        settle("the reading under way corrected the copy") { board.string(forType: .string) == "hello" }
    }
}
