@testable import LodestarEngine
@testable import LodestarWindows
import XCTest

final class HintLabelsTests: XCTestCase {
    func testSinglesWhileTheySuffice() {
        XCTAssertEqual(HintLabels.labels(count: 3, alphabet: "asdfghjkl"), ["a", "s", "d"])
        XCTAssertEqual(HintLabels.labels(count: 9, alphabet: "asdfghjkl").count, 9)
    }

    func testPairsBeyondTheAlphabet() {
        let labels = HintLabels.labels(count: 12, alphabet: "asdf")
        XCTAssertEqual(labels.count, 12)
        XCTAssertTrue(labels.allSatisfy { $0.count == 2 }, "uniform length — never mixed")
        XCTAssertEqual(labels[0], "aa")
    }

    func testLabelsArePrefixFreeAndUnique() {
        for count in [1, 5, 9, 10, 40, 81] {
            let labels = HintLabels.labels(count: count, alphabet: "asdfghjkl")
            XCTAssertEqual(Set(labels).count, labels.count, "unique at \(count)")
            for a in labels {
                for b in labels where a != b {
                    XCTAssertFalse(b.hasPrefix(a), "'\(a)' shadows '\(b)'")
                }
            }
        }
    }

    func testSanitizeDedupesAndFallsBack() {
        XCTAssertEqual(HintLabels.sanitize("AaSsDdFf"), ["a", "s", "d", "f"])
        XCTAssertEqual(HintLabels.sanitize("a1b!c"), Array(HintLabels.homeRow), "3 letters is too few")
        XCTAssertEqual(HintLabels.sanitize(""), Array(HintLabels.homeRow))
        XCTAssertEqual(HintLabels.labels(count: 3, alphabet: HintLabels.homeRow), ["j", "k", "l"],
                       "the right index finger takes the first label")
    }

    func testCapacityIsAlphabetSquared() {
        XCTAssertEqual(HintLabels.capacity(alphabet: "asdfghjkl"), 81)
        XCTAssertEqual(HintLabels.capacity(alphabet: "xx"), 81, "fallback alphabet")
    }

    func testEverythingWearsAChipWhileSinglesSuffice() {
        let chipped = HintLabels.chipped(unreachable: [false, true, false],
                                         alphabet: "asdfghjkl")
        XCTAssertEqual(chipped, [0, 1, 2])
    }

    func testPastTheAlphabetOnlyTheWordlessKeepChips() {
        var unreachable = [Bool](repeating: false, count: 12)
        unreachable[2] = true
        unreachable[7] = true
        unreachable[11] = true
        XCTAssertEqual(HintLabels.chipped(unreachable: unreachable, alphabet: "asdfghjkl"),
                       [2, 7, 11])
    }

    func testChipsHoldReadingOrderAndStopAtCapacity() {
        let unreachable = [Bool](repeating: true, count: 500)
        let chipped = HintLabels.chipped(unreachable: unreachable, alphabet: "asdf")
        XCTAssertEqual(chipped.count, 16, "alphabet squared, never past it")
        XCTAssertEqual(chipped, Array(0 ..< 16), "the order the harvest walked in")
    }

    func testAWindowOfNamedTargetsDrawsNoChips() {
        let unreachable = [Bool](repeating: false, count: 40)
        XCTAssertTrue(HintLabels.chipped(unreachable: unreachable, alphabet: "asdfghjkl").isEmpty,
                      "everything here is reachable by typing it")
    }

    func testAWordInsideTheTargetIsItsAddress() {
        let button = CGRect(x: 100, y: 100, width: 80, height: 24)
        let label = CGRect(x: 108, y: 104, width: 60, height: 16)
        XCTAssertTrue(HintLabels.paintsWord(target: button, words: [label]))
    }

    func testAnIconButtonPaintsNoWordAndSoEarnsAChip() {
        let icon = CGRect(x: 300, y: 40, width: 32, height: 32)
        let elsewhere = [CGRect(x: 10, y: 400, width: 90, height: 16),
                         CGRect(x: 500, y: 40, width: 70, height: 16)]
        XCTAssertFalse(HintLabels.paintsWord(target: icon, words: elsewhere))
    }

    func testAWordBesideACheckboxBelongsToTheLabel() {
        let box = CGRect(x: 100, y: 100, width: 14, height: 14)
        let caption = CGRect(x: 120, y: 100, width: 80, height: 14)
        XCTAssertFalse(HintLabels.paintsWord(target: box, words: [caption]))
        XCTAssertTrue(HintLabels.paintsWord(target: caption, words: [caption]))
    }

    func testAWordClippedByTheTargetsEdgeIsNotItsAddress() {
        let row = CGRect(x: 0, y: 200, width: 400, height: 40)
        let heading = CGRect(x: 0, y: 170, width: 200, height: 40)
        XCTAssertFalse(HintLabels.paintsWord(target: row, words: [heading]),
                       "half a word inside is not an address")
    }

    func testNoWordsAtAllMeansNothingIsTypeable() {
        XCTAssertFalse(HintLabels.paintsWord(target: CGRect(x: 0, y: 0, width: 50, height: 20),
                                             words: []))
    }

    func testAnEmptyTargetIsNeverTypeable() {
        XCTAssertFalse(HintLabels.paintsWord(target: .null, words: [CGRect(x: 0, y: 0, width: 9, height: 9)]))
        XCTAssertFalse(HintLabels.paintsWord(target: .zero, words: [CGRect(x: 0, y: 0, width: 9, height: 9)]))
    }

    func testNoHarvestNoChips() {
        XCTAssertFalse(HintLabels.spendChipsNow(harvested: nil, alphabet: 26,
                                                words: 400, forced: true),
                       "the tree has not answered; there is nothing to label")
    }

    func testASmallHarvestNeedsNoWords() {
        XCTAssertTrue(HintLabels.spendChipsNow(harvested: 3, alphabet: 26,
                                               words: 0, forced: false))
    }

    func testALargeHarvestWaitsForTheWords() {
        XCTAssertFalse(HintLabels.spendChipsNow(harvested: 107, alphabet: 26,
                                                words: 0, forced: false))
    }

    func testTheWordsReleaseTheChips() {
        XCTAssertTrue(HintLabels.spendChipsNow(harvested: 107, alphabet: 26,
                                               words: 76, forced: false))
    }

    func testAWindowWithNoWordsComingIsNotMadeToWaitForever() {
        XCTAssertTrue(HintLabels.spendChipsNow(harvested: 107, alphabet: 26,
                                               words: 0, forced: true))
    }

    func testMatchTiers() {
        let labels = ["aa", "as", "d"]
        XCTAssertEqual(HintLabels.match(typed: "d", labels: labels), .exact(2))
        XCTAssertEqual(HintLabels.match(typed: "a", labels: labels), .partial)
        XCTAssertEqual(HintLabels.match(typed: "q", labels: labels), .none)
        XCTAssertEqual(HintLabels.match(typed: "aa", labels: labels), .exact(0))
    }
}

final class EngineHintsTests: XCTestCase {
    var core = EngineCore()
    var world = WorldStub()

    override func setUp() {
        core = EngineCore()
        world = WorldStub()
    }

    private func press(_ key: String, held: Bool = true, shift: Bool = false,
                       control: Bool = false) -> [EngineEffect]
    {
        core.keyDown(key: key, held: held, shift: shift, control: control, world: world)
    }

    func testSemicolonEntersHints() {
        XCTAssertEqual(press(";"), [.hideBars])
        XCTAssertEqual(core.state, .hints)
    }

    func testShiftedSemicolonOpensTheSameLens() {
        XCTAssertEqual(press(";", shift: true), [.hideBars])
        XCTAssertEqual(core.state, .hints)
    }

    func testEntryWithNoWindowFlashes() {
        world.hintsEnterSucceeds = false
        XCTAssertEqual(press(";"), [.hideBars, .flash("✕ no focused window to hint")])
        XCTAssertEqual(core.state, .idle)
    }

    func testFireExitsSingleShot() {
        _ = press(";")
        world.hintOutcomes["a"] = .fired
        XCTAssertEqual(press("a", held: false), [.exitHints])
        XCTAssertEqual(core.state, .idle)
    }

    func testAFireThatStaysRescansAndTheNextPlainOneLeaves() {
        _ = press(";")
        world.hintOutcomes["a"] = .firedStaying
        XCTAssertEqual(press("a", held: false, shift: true), [.hintRescan])
        XCTAssertEqual(core.state, .hints, "the clicking lens stays open")
        world.hintOutcomes["b"] = .fired
        XCTAssertEqual(press("b", held: false), [.exitHints])
        XCTAssertEqual(core.state, .idle)
    }

    func testEscapeLeavesTheSearchBeforeItLeavesTheLens() {
        _ = press(";")
        world.hintSearching = true
        XCTAssertEqual(press("escape", held: false), [])
        XCTAssertEqual(core.state, .hints, "the letters are back")
        XCTAssertEqual(press("escape", held: false), [.exitHints])
        XCTAssertEqual(core.state, .idle)
    }

    func testTheBestMatchIsWhatPressesThenWhatStartsAWordThenWhatReadsFirst() {
        func candidate(_ visible: Bool, _ pressable: Bool, _ startsWord: Bool) -> HintLabels.Candidate {
            .init(visible: visible, pressable: pressable, startsWord: startsWord)
        }
        XCTAssertNil(HintLabels.best(among: []))
        XCTAssertNil(HintLabels.best(among: [candidate(false, true, true)]), "what is not drawn is never the best")
        XCTAssertEqual(HintLabels.best(among: [candidate(true, false, true), candidate(true, true, false)]), 1)
        XCTAssertEqual(HintLabels.best(among: [candidate(true, true, false), candidate(true, true, true)]), 1)
        XCTAssertEqual(HintLabels.best(among: [candidate(true, true, true), candidate(true, true, true)]), 0)
    }

    func testAMatchStartsAWordAtTheLineOrAfterWhatIsNotALetter() {
        let text = "Save as (save) unsaved" as NSString
        XCTAssertTrue(HintLabels.startsWord(NSRange(location: 0, length: 4), in: text))
        XCTAssertTrue(HintLabels.startsWord(NSRange(location: 9, length: 4), in: text))
        XCTAssertFalse(HintLabels.startsWord(NSRange(location: 17, length: 4), in: text))
    }

    func testAHandedBackKeyEndsTheLensAndReachesTheApp() {
        _ = press(";", shift: true)
        world.hintOutcomes["return"] = .handBack
        XCTAssertEqual(press("return", held: false), [.exitHints, .passThrough])
        XCTAssertEqual(core.state, .idle)
    }

    func testPendingAndIgnoredAreSwallowed() {
        _ = press(";")
        world.hintOutcomes["a"] = .pending
        XCTAssertEqual(press("a", held: false), [])
        world.hintOutcomes["q"] = .ignored
        XCTAssertEqual(press("q", held: false), [])
        XCTAssertEqual(core.state, .hints)
    }

    func testShiftReachesTheOracle() {
        _ = press(";")
        world.hintOutcomes["a"] = .fired
        _ = press("a", held: false, shift: true)
        XCTAssertEqual(world.calls.last, "hintType:a:shift")
    }

    func testATextInputFireEndsTheLensEvenWithShift() {
        _ = press(";", shift: true)
        world.hintOutcomes["a"] = .firedFocus
        XCTAssertEqual(press("a", held: false, shift: true), [.exitHints])
        XCTAssertTrue(core.isIdle)
    }

    func testControlRidesEachKeystrokeSeparately() {
        _ = press(";")
        world.hintOutcomes["a"] = .pending
        world.hintOutcomes["b"] = .pending
        world.hintOutcomes["c"] = .fired
        _ = press("a", held: false, shift: true, control: true)
        XCTAssertEqual(world.calls.last, "hintType:a:shift:control")
        _ = press("b", held: false)
        XCTAssertEqual(world.calls.last, "hintType:b",
                       "the first key's control never lingers into the next")
        _ = press("c", held: false, control: true)
        XCTAssertEqual(world.calls.last, "hintType:c:control",
                       "a label-completing key carries its own control")
    }

    func testEscapeAndRepeatSemicolonExit() {
        _ = press(";")
        XCTAssertEqual(press("escape", held: false), [.exitHints])
        XCTAssertEqual(core.state, .idle)

        _ = press(";")
        XCTAssertEqual(press(";"), [.exitHints], "lode ; toggles out quietly")
        XCTAssertEqual(core.state, .idle)
    }

    func testOtherLodeVerbsExitAndExecute() {
        world.graph = ["s": .leaf]
        _ = press(";")
        XCTAssertEqual(press("s"),
                       [.exitHints, .hideGuide, .summonGraph(letters: ["s"], beside: false, phrase: .opens(1))])
        XCTAssertEqual(core.state, .idle)
    }

    func testDeleteBackspacesAndOthersAreSwallowed() {
        _ = press(";")
        XCTAssertEqual(press("delete", held: false), [.hintBackspace])
        XCTAssertEqual(press("3", held: false), [])
        XCTAssertEqual(press("space", held: false), [])
        XCTAssertEqual(core.state, .hints)
    }
}
