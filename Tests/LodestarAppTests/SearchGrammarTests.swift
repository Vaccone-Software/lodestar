import AppKit
@testable import lodestar
@testable import LodestarNavigator
@testable import LodestarShell
@testable import LodestarWindows
import Stoic
import StoicTesting
import XCTest

final class SearchGrammarTests: XCTestCase {
    private var stage: Stage!
    private var aimed: [CGPoint] = []
    private var select: SelectController {
        stage.engine.select
    }

    private let upper = CGRect(x: 20, y: 20, width: 200, height: 20)
    private let middle = CGRect(x: 20, y: 120, width: 200, height: 20)
    private let lower = CGRect(x: 20, y: 220, width: 200, height: 20)

    override func setUp() {
        stage = Stage()
        stage.model.stand(WindowModel.Window(
            id: 9, element: AXUIElementCreateSystemWide(), pid: 1, appName: "Brave Browser",
            bundleID: "com.brave.Browser", title: "page",
            frame: CGRect(x: 0, y: 0, width: 1600, height: 1000),
            isMinimized: false, isAlive: true, lastFocused: Date(),
        ))
        select.sensing = { _ in nil }
        select.harvesting = { _, _, _ in }
        select.copyOnComplete = false
        select.commitOnUnique = false
        aimed = []
        select.aim = { [unowned self] point, _ in aimed.append(point) }
    }

    override func tearDown() {
        select.exit()
        stage = nil
    }

    private func line(_ text: String, _ frame: CGRect) -> SelectController.Found {
        (element: AXUIElementCreateSystemWide(), frame: frame, text: text, settable: false, bounded: false, lineTier: true)
    }

    private func settle(_ what: String, file: StaticString = #filePath, line: UInt = #line, until condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(60)
        while !condition() {
            guard Date() < deadline else { XCTFail("never settled: \(what)", file: file, line: line); return }
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
    }

    private func type(_ word: String, matches: Int, file: StaticString = #filePath, line: UInt = #line) {
        for letter in word {
            XCTAssertEqual(select.key(String(letter), shift: false), .pending, file: file, line: line)
        }
        settle("\(word) is drawn", file: file, line: line) {
            select.pill?.state?.text == word && select.shownChips.count == matches
                && select.shownChips.contains { $0.style == .best }
        }
    }

    private var best: [CGRect] {
        select.shownChips.first { $0.style == .best }?.frames ?? []
    }

    func testReturnStartsASelectionAndReturnEndsIt() {
        XCTAssertTrue(select.enter(door: .anchor))
        select.adopt([line("harbor light", upper), line("stone", middle), line("harbor wall", lower)])
        type("sto", matches: 1)
        XCTAssertEqual(select.key("return", shift: false), .pending, "the start is placed")
        XCTAssertEqual(select.pill?.state?.anchored, "stone")
        type("har", matches: 2)
        XCTAssertGreaterThan(best.first?.minY ?? 0, middle.minY, "the far end looks past the start, the way reading goes")
        XCTAssertEqual(select.key("return", shift: false), .done)
    }

    func testOptionTakesAnotherMatchAndShiftOnlyTypesInSelect() throws {
        XCTAssertTrue(select.enter(door: .anchor))
        select.adopt([line("stone one", upper), line("stone two", lower)])
        XCTAssertEqual(select.key("s", shift: true), .pending, "a capital is a letter")
        type("to", matches: 2, typedAlready: "s")
        XCTAssertEqual(select.shownChips.map(\.legend), ["⏎", "⌥K"])
        let other = try XCTUnwrap(select.shownChips.first { $0.style == .match })
        XCTAssertEqual(select.key(other.label, shift: false, option: true), .pending)
        XCTAssertEqual(select.pill?.state?.anchored, "stone")
    }

    private func type(_ rest: String, matches: Int, typedAlready: String) {
        for letter in rest {
            _ = select.key(String(letter), shift: false)
        }
        settle("\(typedAlready + rest) is drawn") {
            select.pill?.state?.text == typedAlready + rest && select.shownChips.count == matches
        }
    }

    func testReturnLandsTheScrollsAim() {
        XCTAssertTrue(select.enter(door: .aim))
        select.adopt([line("sidebar", upper), line("thread", lower), line("threads", middle)])
        type("thr", matches: 2)
        XCTAssertEqual(select.key("return", shift: false), .done)
        settle("the pointer lands") { !aimed.isEmpty }
        XCTAssertEqual(aimed.count, 1)
    }

    func testReturnPressedBeforeTheWordsAreReadTakesTheBestOnceTheyAre() {
        var landed = 0
        select.onAimLanded = { landed += 1 }
        XCTAssertTrue(select.enter(door: .aim))
        for key in ["t", "h", "return"] {
            XCTAssertEqual(select.key(key, shift: false), .pending)
        }
        select.adopt([line("thread", upper), line("threads", lower)])
        settle("the pointer lands") { !aimed.isEmpty }
        XCTAssertEqual(landed, 1, "and the band ends")
    }

    func testAKeyAfterAnEarlyReturnTakesItBack() {
        XCTAssertTrue(select.enter(door: .aim))
        for key in ["t", "return", "h"] {
            XCTAssertEqual(select.key(key, shift: false), .pending)
        }
        select.adopt([line("thread", upper), line("threads", lower)])
        settle("the matches are drawn") { select.shownChips.contains { $0.style == .best } }
        stage.settle(turns: 5)
        XCTAssertTrue(aimed.isEmpty)
    }

    func testTheReturnPlannedForAMatchThatLandedEarlyNeverReachesTheApp() {
        select.commitOnUnique = true
        XCTAssertTrue(select.enter(door: .aim))
        select.adopt([line("quartz harbor", upper)])
        _ = select.key("q", shift: false)
        XCTAssertEqual(select.key("u", shift: false), .done)
        for letter in ["a", "r", "t", "z"] {
            XCTAssertTrue(select.ghostHandleKey(key: letter, held: false, flags: []), "the hand finishing the word")
        }
        XCTAssertTrue(select.ghostHandleKey(key: "return", held: false, flags: []), "and the return it had planned")
        XCTAssertFalse(select.ghostHandleKey(key: "return", held: false, flags: []), "the next one is the app's")
    }

    func testAPickMadeByHandLeavesTheNextReturnToTheApp() {
        XCTAssertTrue(select.enter(door: .aim))
        select.adopt([line("thread", upper), line("threads", lower)])
        type("thr", matches: 2)
        XCTAssertEqual(select.key("return", shift: false), .done)
        XCTAssertFalse(select.ghostHandleKey(key: "return", held: false, flags: []))
    }
}
