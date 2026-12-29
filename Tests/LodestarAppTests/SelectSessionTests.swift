import AppKit
@testable import lodestar
@testable import LodestarEngine
@testable import LodestarNavigator
@testable import LodestarRecords
@testable import LodestarShell
@testable import LodestarWindows
import Stoic
import StoicTesting
import XCTest

final class SelectSessionTests: XCTestCase {
    private var stage: Stage!
    private var directory: URL!

    override func setUp() {
        stage = Stage()
        stage.model.stand(WindowModel.Window(
            id: 9, element: AXUIElementCreateSystemWide(), pid: 1, appName: "Brave Browser",
            bundleID: "com.brave.Browser", title: "page",
            frame: CGRect(x: 0, y: 0, width: 1600, height: 1000),
            isMinimized: false, isAlive: true, lastFocused: Date(),
        ))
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
                        until condition: () -> Bool)
    {
        let deadline = Date().addingTimeInterval(60)
        while !condition() {
            guard Date() < deadline else { XCTFail("never settled: \(what)", file: file, line: line); return }
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
    }

    func testEachStickyRescanEndsTheSessionBeforeTheNextBegins() {
        let store = ObservationStore(file: directory.appendingPathComponent("observations.json"),
                                     vault: SealedFixture.vault(directory))
        let select = stage.engine.select
        select.observations = store
        XCTAssertTrue(select.enter(door: .click))
        for fired in 1 ... 3 {
            select.rescanClick()
            settle("rescan \(fired)") { store.observations.verbs["hints"] == fired + 1 }
        }
        select.exit()
        let sessions = store.observations.selects.values.reduce(0) { $0 + $1.completed + $1.abandoned }
        XCTAssertEqual(store.observations.verbs["hints"], 4)
        XCTAssertEqual(sessions, 4, "one record for each session counted")
    }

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

    private func settleReadingNothing(_ what: String, file: StaticString = #filePath, line: UInt = #line,
                                      until condition: () -> Bool)
    {
        settle(what, file: file, line: line) {
            XCTAssertEqual(stage.engine.select.world, .none, "words landed while waiting for \(what)", file: file, line: line)
            return condition()
        }
    }

    func testWordsReadForASessionThatEndedLandNowhere() {
        let select = stage.engine.select
        let reader = Reader()
        select.sensing = { _ in await reader.read() }
        XCTAssertTrue(select.enter(door: .anchor))
        settle("the first session asked") { reader.asked.count == 1 }
        select.exit()
        reader.answer(0, "stale harbor")
        XCTAssertTrue(select.enter(door: .anchor))
        settleReadingNothing("the second session asked") { reader.asked.count == 2 }
        reader.answer(1, "fresh quartz")
        settle("the second session's words landed") { select.world == .ax }
    }

    func testWordsReadForASessionARescanEndedLandNowhere() {
        let select = stage.engine.select
        let reader = Reader()
        select.sensing = { _ in await reader.read() }
        XCTAssertTrue(select.enter(door: .click))
        settle("the first session asked") { reader.asked.count == 1 }
        select.rescanClick()
        reader.answer(0, "stale harbor")
        settleReadingNothing("the rescan's session asked") { reader.asked.count == 2 }
        reader.answer(1, "fresh quartz")
        settle("the rescan's session's words landed") { select.world == .ax }
    }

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
            XCTAssertTrue(select.enter(door: .click))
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

    func testTheClickDoorsEntryIsNeverPaintedOverByAStaleQuerysChips() {
        let select = stage.engine.select
        XCTAssertTrue(select.enter(door: .click))
        select.adopt([(element: AXUIElementCreateSystemWide(), frame: CGRect(x: 20, y: 20, width: 400, height: 20),
                       text: "a cat and a dog", settable: false, bounded: false, lineTier: true)])
        XCTAssertEqual(select.key("/", shift: false), .pending)
        XCTAssertEqual(select.key("a", shift: false), .pending)
        settle("the query's chips are drawn") { select.shownChips.contains { $0.style == .match } }
        select.backspace()
        XCTAssertEqual(select.key("a", shift: false), .pending)
        select.backspace()
        stage.settle(turns: 20)
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        XCTAssertFalse(select.shownChips.contains { $0.style == .match },
                       "the emptied query shows the entry, not the chips a letter asked for")
    }

    private final class Reading {
        private(set) var count = 0
        var holdsFirst = false
        private var held: (() -> Void)?
        func read(_ rects: [CGRect], _ answer: @escaping @Sendable ([String]) -> Void) {
            count += 1
            let lines = rects.map { _ in count == 1 ? "hello" : "jello" }
            if count == 1, holdsFirst {
                held = { answer(lines) }
            } else {
                answer(lines)
            }
        }

        func release() {
            held?(); held = nil
        }
    }

    private func holdCopied(_ reading: Reading) {
        let select = stage.engine.select
        select.copyOnComplete = true
        select.commitOnUnique = true
        select.rereading = { reading.read($0, $1) }
        XCTAssertTrue(select.enter(door: .anchor))
        select.adopt([(element: AXUIElementCreateSystemWide(), frame: CGRect(x: 1700, y: 20, width: 200, height: 20),
                       text: "he1lo", settable: false, bounded: false, lineTier: true)])
        _ = select.key("h", shift: false)
        _ = select.key("e", shift: false)
        XCTAssertEqual(select.copySelection(), .done)
        select.exit()
    }

    func testCommandCOnAStandingHighlightServesTheCorrectedText() {
        let reading = Reading()
        let board = SystemEvents.pasteboard
        holdCopied(reading)
        settle("the second reading corrected the copy") { board.string(forType: .string) == "hello" }
        XCTAssertTrue(stage.engine.select.ghostHandleKey(key: "c", held: false, flags: .maskCommand), "⌘C on the highlight")
        XCTAssertEqual(board.string(forType: .string), "hello", "the corrected text, not the pixels again")
        XCTAssertEqual(reading.count, 1, "the settled copy is served as it is, never read again")
    }

    func testCommandCWhileTheCopyIsStillReadingLetsThatReadingFinishIt() {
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

    func testASymbolTypedBeforeTheWordsAreReadIsTheSymbol() {
        let select = stage.engine.select
        XCTAssertTrue(select.enter(door: .anchor))
        _ = select.key("4", shift: true)
        _ = select.key("1", shift: false)
        select.adopt([(element: AXUIElementCreateSystemWide(), frame: CGRect(x: 20, y: 20, width: 400, height: 20),
                       text: "41 people paid $100", settable: false, bounded: false, lineTier: true)])
        XCTAssertEqual(select.queryForTesting, "$1")
    }

    func testLettersFromAnEmptiedSearchWaitForTheEyeToFindThemAgain() throws {
        let time = TestClock()
        let select = stage.engine.select
        try withAmbient({ $0.clock = time.erased }) {
            XCTAssertTrue(select.enter(door: .click))
            XCTAssertEqual(select.key("/", shift: false), .pending)
            XCTAssertNil(select.lettersDrawnAt)
            select.backspace()
            XCTAssertNil(select.lettersDrawnAt, "nothing was typed, so nothing is still on its way")
            select.paste("s")
            select.backspace()
            select.backspace()
            let emptied: AnyClock.Instant = time.erased.now
            XCTAssertEqual(select.lettersDrawnAt, emptied, "a letter meant for the search presses nothing for a moment")
        }
    }

    func testAWordReadFromPixelsIsOnlySelectedInTheFieldItWasPickedIn() {
        let field = CGRect(x: 100, y: 100, width: 400, height: 200)
        let picked = [CGRect(x: 120, y: 120, width: 60, height: 16)]
        XCTAssertTrue(SelectController.isPicked(picked, in: field, foundAt: CGRect(x: 121, y: 119, width: 58, height: 18)))
        XCTAssertTrue(SelectController.isPicked(picked, in: field, foundAt: nil), "an app that will not say where")
        XCTAssertFalse(SelectController.isPicked(picked, in: field, foundAt: CGRect(x: 121, y: 260, width: 58, height: 18)),
                       "the same word further down is not the one picked")
        XCTAssertFalse(SelectController.isPicked([CGRect(x: 700, y: 120, width: 60, height: 16)], in: field, foundAt: nil),
                       "a word beside the field is not in it")
        XCTAssertFalse(SelectController.isPicked([], in: field, foundAt: nil))
    }
}
