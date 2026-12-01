import XCTest
@testable import LodestarCore

/// The grammar, exercised without a window server: a scripted world answers
/// the core's questions, and every test asserts (state, effects) exactly.
final class WorldStub: EngineWorld {
    /// joined letters → resolution ("sg" for [s, g]).
    var graph: [String: GraphResolution] = [:]
    /// scripted outcomes per operation, keyed "op:path" (e.g. "markGo:q").
    var outcomes: [String: ChainStep] = [:]
    /// every world call, in order.
    var calls: [String] = []

    /// joined letters → the address that replaced them.
    var superseded: [String: String] = [:]

    var searcherVisible = false
    var webBarVisible = false
    var commandsBarVisible = false
    var draftVisible = false
    var cheatVisible = false
    var hasFocusedApp = true
    var scrollEnterSucceeds = true
    var hintsEnterSucceeds = true
    var hintOutcomes: [String: HintStep] = [:]
    var selectEnterSucceeds = true
    var selectOutcomes: [String: SelectStep] = [:]

    func supersededBy(_ letters: [String]) -> String? {
        superseded[letters.joined()]
    }

    func enterSelect() -> Bool {
        calls.append("enterSelect")
        return selectEnterSucceeds
    }

    func selectKey(_ key: String, shift: Bool) -> SelectStep {
        let name = "selectKey:\(shift ? "S" : "")\(key)"
        calls.append(name)
        return selectOutcomes[name] ?? .pending
    }

    var selectCopyStep = SelectStep.done
    func selectCopy() -> SelectStep {
        calls.append("selectCopy")
        return selectCopyStep
    }

    /// What the controller would say: copy-on-complete on, a start anchored.
    var selectEscapeCopiesNow = false
    var selectEscapeCopies: Bool { selectEscapeCopiesNow }
    func selectEscapeCopy() {
        calls.append("selectEscapeCopy")
    }

    func resolveGraph(_ letters: [String]) -> GraphResolution {
        calls.append("resolve:\(letters.joined())")
        return graph[letters.joined()] ?? .miss
    }

    private func step(_ op: String, _ letters: [String]) -> ChainStep {
        let key = "\(op):\(letters.joined())"
        calls.append(key)
        return outcomes[key] ?? .continuing(hint: nil)
    }

    func breathGo(_ letters: [String]) -> ChainStep { step("breathGo", letters) }
    func breathBind(_ letters: [String]) -> ChainStep { step("breathBind", letters) }
    func breathDelete(_ letters: [String]) -> ChainStep { step("breathDelete", letters) }
    func breathUpdateLatest() -> ChainStep {
        calls.append("breathUpdateLatest")
        return outcomes["breathUpdateLatest"] ?? .done(flash: "updated")
    }

    func enterScroll() -> Bool {
        calls.append("enterScroll")
        return scrollEnterSucceeds
    }

    var scrollAimEnterSucceeds = true
    func enterScrollAim() -> Bool {
        calls.append("enterScrollAim")
        return scrollAimEnterSucceeds
    }

    var historyNotice: String?
    var pasteAvailable = true
    func enterPaste() -> Bool {
        calls.append("enterPaste")
        return pasteAvailable
    }

    /// Addresses with a card behind them right now. Default covers the
    /// first three recents and pin one.
    var pasteCards: Set<String> = ["a", "s", "d", "1"]

    func pasteCardExists(address: String) -> Bool {
        calls.append("pasteCardExists:\(address)")
        return pasteCards.contains(address)
    }

    /// Whether the card whose actions stand is an image.
    var panelIsImage = false
    func pastePanelIsImage() -> Bool {
        calls.append("pastePanelIsImage")
        return panelIsImage
    }

    /// Bring's cards on show, by label; nil is every label.
    var bringCards: Set<String>?
    func bringCardExists(_ label: String) -> Bool { bringCards?.contains(label) ?? true }
    /// Keep's cards that have a reading, by address ("best" for nil);
    /// nil is every card.
    var readings: Set<String>?
    func pasteReadingExists(address: String?) -> Bool { readings?.contains(address ?? "best") ?? true }

    /// Whether the search has a best match for ⏎ to take.
    var bestMatch = true
    func pasteBestMatchExists() -> Bool { bestMatch }

    /// Whether Keep's search is empty.
    var queryEmpty = true
    func pasteQueryIsEmpty() -> Bool { queryEmpty }

    /// Whether Bring finds a window to read.
    var bringSucceeds = true
    func enterBring(carryingQuery: Bool) -> Bool {
        calls.append("enterBring:\(carryingQuery)")
        return bringSucceeds
    }

    /// Whether the card whose actions stand is a copy of files, and whether
    /// the Finder is in front for it to move into.
    var panelIsFiles = false
    var panelMovesHere = false
    func pastePanelIsFiles() -> Bool { panelIsFiles }
    /// Whether that copy of files is one file, which opens.
    var panelOpens = false
    func pastePanelOpens() -> Bool { panelOpens }
    /// Whether the door that stands is open on a file rather than a kept
    /// picture.
    var doorIsFile = false
    func pasteDoorIsFile() -> Bool { doorIsFile }
    func pastePanelMovesHere() -> Bool { panelMovesHere }

    /// Whether the card whose actions stand is a keepsake.
    var panelIsKept = false
    func pastePanelIsKept() -> Bool {
        calls.append("pastePanelIsKept")
        return panelIsKept
    }

    func enterHints(sticky: Bool) -> Bool {
        calls.append("enterHints\(sticky ? ":sticky" : "")")
        return hintsEnterSucceeds
    }

    func hintType(_ letter: String, shift: Bool, control: Bool) -> HintStep {
        calls.append("hintType:\(letter)\(shift ? ":shift" : "")\(control ? ":control" : "")")
        return hintOutcomes[letter] ?? .ignored
    }
}

final class EngineTests: XCTestCase {
    var core = EngineCore()
    var world = WorldStub()

    override func setUp() {
        core = EngineCore()
        world = WorldStub()
    }

    private func press(_ key: String, held: Bool = true, shift: Bool = false) -> [EngineEffect] {
        core.keyDown(key: key, held: held, shift: shift, world: world)
    }

    // MARK: - Trigger classification

    func testRightCommandDeviceBitTriggers() {
        let flags = CGEventFlags(rawValue: CGEventFlags.maskCommand.rawValue | EngineCore.rightCommandBit)
        let (held, shift) = EngineCore.classify(flags, trigger: .rightCommand)
        XCTAssertTrue(held)
        XCTAssertFalse(shift)
    }

    func testPlainCommandWithoutDeviceBitDoesNotTrigger() {
        let (held, _) = EngineCore.classify(.maskCommand, trigger: .rightCommand)
        XCTAssertFalse(held)
    }

    func testMehChordTriggers() {
        let (held, shift) = EngineCore.classify(EngineCore.meh, trigger: .rightCommand)
        XCTAssertTrue(held)
        XCTAssertFalse(shift)
    }

    func testMehWithShiftKeepsShiftMeaning() {
        let flags = CGEventFlags(rawValue: EngineCore.meh.rawValue | CGEventFlags.maskShift.rawValue)
        let (held, shift) = EngineCore.classify(flags, trigger: .rightCommand)
        XCTAssertTrue(held)
        XCTAssertTrue(shift)
    }

    func testLeftCommandDeviceBitTriggersWhenChosen() {
        let flags = CGEventFlags(rawValue: CGEventFlags.maskCommand.rawValue
            | EngineCore.leftCommandBit)
        let (held, shift) = EngineCore.classify(flags, trigger: .leftCommand)
        XCTAssertTrue(held)
        XCTAssertFalse(shift)
        let (rightAsLeft, _) = EngineCore.classify(
            CGEventFlags(rawValue: CGEventFlags.maskCommand.rawValue
                | EngineCore.rightCommandBit), trigger: .leftCommand)
        XCTAssertFalse(rightAsLeft, "the other command key stays the system's")
        let (meh, _) = EngineCore.classify(EngineCore.meh, trigger: .leftCommand)
        XCTAssertTrue(meh, "a hyper shim works under either trigger")
    }

    func testChainShiftReadsBareShiftWhenLodeReleased() {
        XCTAssertTrue(EngineCore.chainShift(.maskShift))
        XCTAssertFalse(EngineCore.chainShift([]))
    }

    // MARK: - Idle dispatch

    func testUnheldKeysPassThrough() {
        XCTAssertEqual(press("s", held: false), [.passThrough])
        XCTAssertEqual(core.state, .idle)
    }

    func testUnboundKeysPassThroughWhileHeld() {
        XCTAssertEqual(press("down"), [.passThrough])
        // Plain / spent its reservation in 0.15.0: it enters select now.
        _ = press("/")
        XCTAssertEqual(core.state, .select)
    }

    func testQuestionMarkTogglesCheat() {
        XCTAssertEqual(press("/", shift: true), [.toggleCheat])
    }

    func testAnyVerbDismissesVisibleCheatFirst() {
        world.cheatVisible = true
        XCTAssertEqual(press("\\"), [.dismissCheat, .flipOrientation])
        world.cheatVisible = true
        XCTAssertEqual(press("/", shift: true), [.toggleCheat],
                       "? itself toggles rather than dismiss-then-reopen")
    }

    func testEscapeDismissesVisibleCheat() {
        world.cheatVisible = true
        XCTAssertEqual(press("escape", held: false), [.dismissCheat],
                       "swallowed — the escape was aimed at the help")
        world.cheatVisible = true
        XCTAssertEqual(press("escape"), [.dismissCheat], "lode escape too")
        world.cheatVisible = false
        XCTAssertEqual(press("escape", held: false), [.passThrough],
                       "no cheat: a plain escape is the app's")
    }

    func testSearcherTogglesOnSpace() {
        XCTAssertEqual(press("space"), [.hideBars, .showSearcher])
        world.searcherVisible = true
        XCTAssertEqual(press("space"), [.hideBars], "visible searcher hides, not reopens")
    }

    /// `.` opens the draft speaking, `⇧.` opens it editing; once it is up
    /// the same keys set its posture instead of reopening it, because a
    /// reopen would drop the text and a toggle would need reading first.
    func testDraftDoorsAndPosture() {
        XCTAssertEqual(press("."), [.hideBars, .showDraft(door: .speak)])
        XCTAssertEqual(press(".", shift: true), [.hideBars, .showDraft(door: .edit)])
        world.draftVisible = true
        XCTAssertEqual(press("."), [.draftPosture(door: .speak)])
        XCTAssertEqual(press(".", shift: true), [.draftPosture(door: .edit)])
        XCTAssertEqual(core.state, .idle, "the draft is a bar, not an engine state")
    }

    func testWebBarAndCommandsToggle() {
        XCTAssertEqual(press("return"), [.hideBars, .showWebBar])
        XCTAssertEqual(press("-"), [.hideBars, .showCommandsBar])
        world.webBarVisible = true
        XCTAssertEqual(press("return"), [.hideBars])
        world.webBarVisible = false
        world.commandsBarVisible = true
        XCTAssertEqual(press("-"), [.hideBars])
    }

    func testCommaOpensSettings() {
        XCTAssertEqual(press(","), [.hideBars, .openSettings])
        XCTAssertEqual(core.state, .idle, "settings is a window, not a mode")
    }

    func testBacktickEntersScroll() {
        XCTAssertEqual(press("`"), [.hideBars, .enterScroll, .scrollGuide])
        XCTAssertEqual(core.state, .scroll)
    }

    func testBacktickWithNothingToScrollStaysIdle() {
        world.scrollEnterSucceeds = false
        XCTAssertEqual(press("`"), [.hideBars, .flash("✕ no focused window to scroll")])
        XCTAssertEqual(core.state, .idle)
    }

    func testShiftTabOpensWindowChooser() {
        XCTAssertEqual(press("tab", shift: true), [.openWindowChooser])
        world.hasFocusedApp = false
        XCTAssertEqual(press("tab", shift: true), [.flash("✕ no focused window")])
    }

    func testTabWithTheEditorOffBelongsToTheApp() {
        // The tabs door was retired: the key is the editor's lens alone,
        // and with the editor off it passes through.
        XCTAssertEqual(press("tab"), [.passThrough])
        XCTAssertEqual(core.state, .idle)
    }

    func testTabInsideSearcherIsSwallowed() {
        world.searcherVisible = true
        XCTAssertEqual(press("tab"), [], "the searcher owns its tab")
    }

    func testMaximizeFocused() {
        XCTAssertEqual(press("0"), [.maximizeFocused(beside: false)])
        XCTAssertEqual(press("0", shift: true), [.maximizeFocused(beside: true)])
        world.hasFocusedApp = false
        XCTAssertEqual(press("0"), [.flash("✕ no focused window to maximize")])
        XCTAssertEqual(core.state, .idle)
    }

    /// The number row is one sentence: 0 collapses to one window, 1…9 pick
    /// among many. Nothing sweeps, and the old claim key is free; the minus
    /// beside it took the commands bar in 0.26.
    func testEqualsIsFreeAndMinusIsCommands() {
        XCTAssertEqual(press("="), [.passThrough])
        XCTAssertEqual(press("-"), [.hideBars, .showCommandsBar])
        XCTAssertEqual(core.state, .idle)
    }

    func testLayoutVerbs() {
        XCTAssertEqual(press("\\"), [.flipOrientation])
        XCTAssertEqual(press("left"), [.undoLayout])
        XCTAssertEqual(press("right"), [.redoLayout])
    }

    func testDisplayMoves() {
        XCTAssertEqual(press("["), [.moveDisplay(direction: -1, beside: false)])
        XCTAssertEqual(press("]", shift: true), [.moveDisplay(direction: 1, beside: true)])
    }

    func testDigitsJumpAndShiftedDigitsReorder() {
        XCTAssertEqual(press("3"), [.indexJump(3)])
        XCTAssertEqual(press("3", shift: true), [.reorder(3)])
    }

    func testQuoteStartsTheBreathChain() {
        XCTAssertEqual(press("'"), [.showGuide(kind: .breath, letters: [], deleting: false, note: nil)])
        XCTAssertEqual(core.state, .chain(kind: .breath, letters: [], deleting: false))
    }

    /// Undo moved to the arrows in 0.17 and the attention timeline was
    /// retired, so every letter is an ordinary chain starter again.
    func testEveryLetterWalksTheGraph() {
        for letter in ["x", "z", "o"] {
            XCTAssertEqual(press(letter),
                           [.hideGuide, .flash("✕ \(letter) is not on the graph")])
            XCTAssertEqual(core.state, .idle)
        }
    }

    // MARK: - Graph chains

    func testGraphLeafSummonsImmediately() {
        world.graph = ["s": .leaf]
        XCTAssertEqual(press("s"), [.hideGuide, .summonGraph(letters: ["s"], beside: false, phrase: .opens(1))])
        XCTAssertEqual(core.state, .idle)
    }

    func testGraphShiftMeansBeside() {
        world.graph = ["s": .leaf]
        XCTAssertEqual(press("s", shift: true), [.hideGuide, .summonGraph(letters: ["s"], beside: true, phrase: .opens(1))])
    }

    func testGraphWalksDeeperThenResolves() {
        world.graph = ["e": .deeper, "eo": .leaf]
        XCTAssertEqual(press("e"), [.showGuide(kind: .graph, letters: ["e"], deleting: false, note: nil)])
        XCTAssertEqual(core.state, .chain(kind: .graph, letters: ["e"], deleting: false))
        XCTAssertEqual(press("o"), [.hideGuide, .summonGraph(letters: ["e", "o"], beside: false, phrase: .opens(1))])
        XCTAssertEqual(core.state, .idle)
    }

    func testFirstLetterMissExitsWithFlash() {
        XCTAssertEqual(press("q"), [.hideGuide, .flash("✕ q is not on the graph")])
        XCTAssertEqual(core.state, .idle, "a stray lode+letter must not trap the user in a mode")
    }

    func testMidChainMissKeepsValidPrefix() {
        world.graph = ["e": .deeper]
        _ = press("e")
        XCTAssertEqual(press("q"), [.showGuide(kind: .graph, letters: ["e"], deleting: false,
                                               note: "✕ e q is not on the graph")])
        XCTAssertEqual(core.state, .chain(kind: .graph, letters: ["e"], deleting: false))
    }

    func testEscapeClearsChain() {
        world.graph = ["e": .deeper]
        _ = press("e")
        XCTAssertEqual(press("escape"), [.hideGuide])
        XCTAssertEqual(core.state, .idle)
    }

    /// A tap macOS disabled dropped the letters that would have finished
    /// the chain, and a sticky chain waits forever — swallowing every key
    /// after it. Reset is what the engine does when it stops being sure it
    /// heard everything.
    func testResetAbandonsWhateverIsInFlight() {
        XCTAssertEqual(core.reset(), [], "idle resets to nothing at all")

        world.graph = ["e": .deeper]
        _ = press("e")
        XCTAssertEqual(core.reset(), [.hideGuide])
        XCTAssertEqual(core.state, .idle)

        _ = press("`")
        XCTAssertEqual(core.state, .scroll)
        XCTAssertEqual(core.reset(), [.scrollExit(reason: .reset), .hideGuide])
        XCTAssertEqual(core.state, .idle)

        _ = press(";")
        XCTAssertEqual(core.state, .hints(sticky: false))
        XCTAssertEqual(core.reset(), [.exitHints])
        XCTAssertEqual(core.state, .idle)
    }

    func testChainSwallowsStrayKeys() {
        world.graph = ["e": .deeper]
        _ = press("e")
        XCTAssertEqual(press("space"), [], "half-finished chains never leak keystrokes")
        XCTAssertEqual(press("3"), [])
        XCTAssertEqual(core.state, .chain(kind: .graph, letters: ["e"], deleting: false))
    }

    // MARK: - Chain mechanics (breaths carry them now)

    func testBreathGoContinuesThenLands() {
        world.outcomes["breathGo:q"] = .continuing(hint: nil)
        world.outcomes["breathGo:qa"] = .done(flash: nil)
        _ = press("'")
        XCTAssertEqual(press("q"), [.showGuide(kind: .breath, letters: ["q"], deleting: false, note: nil)])
        XCTAssertEqual(press("a"), [.hideGuide])
        XCTAssertEqual(core.state, .idle)
        XCTAssertEqual(world.calls, ["breathGo:q", "breathGo:qa"])
    }

    func testRefusedBindStaysInChainWithNote() {
        world.outcomes["breathBind:q"] = .failed(flash: "✕ Q would shadow QA")
        _ = press("'")
        XCTAssertEqual(press("q", shift: true),
                       [.showGuide(kind: .breath, letters: [], deleting: false, note: "✕ Q would shadow QA")])
        XCTAssertEqual(core.state, .chain(kind: .breath, letters: [], deleting: false),
                       "a refused bind is information, not an exit")
    }

    func testDeleteArmsThenDeletes() {
        world.outcomes["breathDelete:q"] = .done(flash: "◎ Q deleted")
        _ = press("'")
        XCTAssertEqual(press("delete"), [.showGuide(kind: .breath, letters: [], deleting: true, note: nil)])
        XCTAssertEqual(core.state, .chain(kind: .breath, letters: [], deleting: true))
        XCTAssertEqual(press("q"), [.hideGuide, .flash("◎ Q deleted")])
        XCTAssertEqual(core.state, .idle)
    }

    func testDeleteDisarmsOnSecondPress() {
        _ = press("'")
        _ = press("delete")
        XCTAssertEqual(press("delete"), [.showGuide(kind: .breath, letters: [], deleting: false, note: nil)])
        XCTAssertEqual(core.state, .chain(kind: .breath, letters: [], deleting: false))
    }

    func testDeleteCollectsMultiLetterPaths() {
        world.outcomes["breathDelete:q"] = .continuing(hint: nil)
        world.outcomes["breathDelete:qa"] = .done(flash: nil)
        _ = press("'")
        _ = press("delete")
        XCTAssertEqual(press("q"), [.showGuide(kind: .breath, letters: ["q"], deleting: true, note: nil)])
        XCTAssertEqual(core.state, .chain(kind: .breath, letters: ["q"], deleting: true), "still armed")
        XCTAssertEqual(press("a"), [.hideGuide])
    }

    func testGraphChainIgnoresDelete() {
        world.graph = ["e": .deeper]
        _ = press("e")
        XCTAssertEqual(press("delete"), [], "nothing to delete on the graph")
        XCTAssertEqual(core.state, .chain(kind: .graph, letters: ["e"], deleting: false))
    }

    // MARK: - Breaths

    func testBreathDoubleTapUpdatesLatest() {
        world.outcomes["breathUpdateLatest"] = .done(flash: "◎ updated")
        _ = press("'")
        XCTAssertEqual(press("'"), [.hideGuide, .flash("◎ updated")])
        XCTAssertEqual(core.state, .idle)
        XCTAssertEqual(world.calls, ["breathUpdateLatest"])
    }

    func testQuoteMidPathIsSwallowed() {
        world.outcomes["breathGo:a"] = .continuing(hint: nil)
        _ = press("'")
        _ = press("a")
        XCTAssertEqual(press("'"), [], "the double-tap only means update from the chain's root")
        XCTAssertEqual(core.state, .chain(kind: .breath, letters: ["a"], deleting: false))
    }

    func testQuoteWhileDeletingIsSwallowed() {
        _ = press("'")
        _ = press("delete")
        XCTAssertEqual(press("'"), [])
        XCTAssertEqual(core.state, .chain(kind: .breath, letters: [], deleting: true))
    }

    func testBreathBindAndGo() {
        world.outcomes["breathBind:w"] = .done(flash: "◎ breath W saved · 2 windows")
        _ = press("'")
        XCTAssertEqual(press("w", shift: true), [.hideGuide, .flash("◎ breath W saved · 2 windows")])

        world.outcomes["breathGo:w"] = .done(flash: nil)
        _ = press("'")
        XCTAssertEqual(press("w"), [.hideGuide])
        XCTAssertEqual(world.calls, ["breathBind:w", "breathGo:w"])
    }

    // MARK: - Scroll mode

    private func enterScrollMode() {
        _ = press("`")
        XCTAssertEqual(core.state, .scroll)
        world.calls = []
    }

    func testScrollDirectionKeys() {
        enterScrollMode()
        XCTAssertEqual(press("j", held: false), [.scrollCancelPendingG, .scrollDirectionDown("j", fast: false)])
        XCTAssertEqual(press("k", held: false), [.scrollCancelPendingG, .scrollDirectionDown("k", fast: false)])
        XCTAssertEqual(press("h", held: false), [.scrollCancelPendingG, .scrollDirectionDown("h", fast: false)])
        XCTAssertEqual(press("l", held: false), [.scrollCancelPendingG, .scrollDirectionDown("l", fast: false)])
    }

    func testScrollShiftIsFast() {
        enterScrollMode()
        for key in ["j", "k", "h", "l"] {
            XCTAssertEqual(press(key, held: false, shift: true),
                           [.scrollCancelPendingG, .scrollDirectionDown(key, fast: true)])
        }
        XCTAssertEqual(press("d", held: false, shift: true), [.scrollCancelPendingG, .scrollFullPage(down: true)])
        XCTAssertEqual(press("u", held: false, shift: true), [.scrollCancelPendingG, .scrollFullPage(down: false)])
        XCTAssertEqual(core.state, .scroll)
    }

    func testScrollKeyUpsSwallowedOnlyForDirections() {
        enterScrollMode()
        XCTAssertEqual(core.keyUp(key: "j"), [.scrollDirectionUp("j")])
        XCTAssertEqual(core.keyUp(key: "s"), [.passThrough])
    }

    func testKeyUpsPassThroughOutsideScroll() {
        XCTAssertEqual(core.keyUp(key: "j"), [.passThrough])
    }

    func testScrollHalfPagesAndEnds() {
        enterScrollMode()
        XCTAssertEqual(press("d", held: false), [.scrollCancelPendingG, .scrollHalfPage(down: true)])
        XCTAssertEqual(press("u", held: false), [.scrollCancelPendingG, .scrollHalfPage(down: false)])
        XCTAssertEqual(press("g", held: false), [.scrollTapG], "gg is the scroller's two-tap")
        XCTAssertEqual(press("g", held: false, shift: true), [.scrollCancelPendingG, .scrollToBottom])
    }

    func testScrollHorizontalEnds() {
        enterScrollMode()
        XCTAssertEqual(press("0", held: false), [.scrollCancelPendingG, .scrollToSide(left: true)])
        XCTAssertEqual(press("4", held: false, shift: true),
                       [.scrollCancelPendingG, .scrollToSide(left: false)], "$ is shift 4")
        XCTAssertEqual(press("4", held: false), [.scrollCancelPendingG], "a bare digit is swallowed")
        XCTAssertEqual(core.state, .scroll)
    }

    func testPointerEndsScrollMode() {
        enterScrollMode()
        XCTAssertEqual(core.leaveScroll(reason: .click), [.scrollExit(reason: .click), .hideGuide])
        XCTAssertEqual(core.state, .idle)
        enterScrollMode()
        XCTAssertEqual(core.leaveScroll(reason: .wheel), [.scrollExit(reason: .wheel), .hideGuide])
        XCTAssertEqual(core.state, .idle)
        XCTAssertEqual(core.leaveScroll(reason: .click), [], "a no-op when the lens is not up")
    }

    func testPointerEndsTheAimBandToo() {
        enterAim()
        XCTAssertEqual(core.leaveScroll(reason: .click),
                       [.scrollAimEnd, .scrollExit(reason: .click), .hideGuide])
        XCTAssertEqual(core.state, .idle)
    }

    func testPointerLeavesOtherModesAlone() {
        _ = press("/")
        XCTAssertEqual(core.state, .select)
        XCTAssertEqual(core.leaveScroll(reason: .click), [])
        XCTAssertEqual(core.state, .select)
    }

    // MARK: - The sheet inside a lens

    func testQuestionInsideScrollTogglesTheSheetAndStays() {
        enterScrollMode()
        XCTAssertEqual(press("/", held: false, shift: true), [.scrollCancelPendingG],
                       "a plain ? is a character, never a door")
        XCTAssertEqual(press("/", shift: true), [.toggleCheat], "lode ? is the one door")
        XCTAssertEqual(core.state, .scroll, "the lens stays up")
        world.cheatVisible = true
        XCTAssertEqual(press("escape", held: false), [.dismissCheat], "escape is the sheet's")
        XCTAssertEqual(core.state, .scroll)
        world.cheatVisible = false
        XCTAssertEqual(press("escape", held: false), [.scrollCancelPendingG, .scrollExit(reason: .escape), .hideGuide])
        XCTAssertEqual(core.state, .idle)
    }

    func testAQuietExitTakesTheSheetDownWithIt() {
        enterScrollMode()
        world.cheatVisible = true
        XCTAssertEqual(press("j"), [.scrollExit(reason: .lode), .hideGuide, .dismissCheat])
        XCTAssertEqual(core.state, .idle)
    }

    func testTheSheetInsideTheAimBand() {
        enterAim()
        XCTAssertEqual(press("/", shift: true), [.toggleCheat])
        XCTAssertEqual(core.state, .scrollAim)
        world.cheatVisible = true
        XCTAssertEqual(press("escape", held: false), [.dismissCheat])
        XCTAssertEqual(core.state, .scrollAim)
        XCTAssertTrue(world.calls.isEmpty, "select never saw the sheet's keys")
    }

    func testTheSheetInsideHints() {
        _ = press(";")
        XCTAssertEqual(core.state, .hints(sticky: false))
        XCTAssertEqual(press("/", shift: true), [.toggleCheat], "lode ? never reaches the search")
        XCTAssertEqual(core.state, .hints(sticky: false))
        world.cheatVisible = true
        XCTAssertEqual(press("escape", held: false), [.dismissCheat])
        XCTAssertEqual(core.state, .hints(sticky: false))
        XCTAssertEqual(press(";"), [.exitHints, .dismissCheat], "a quiet exit takes the sheet down")
    }

    func testTheSheetInsideSelect() {
        _ = press("/")
        XCTAssertEqual(core.state, .select)
        world.calls = []
        XCTAssertEqual(press("/", shift: true), [.toggleCheat], "lode ? never reaches the search")
        XCTAssertEqual(core.state, .select)
        XCTAssertTrue(world.calls.isEmpty, "select never saw the sheet's key")
        world.cheatVisible = true
        XCTAssertEqual(press("escape", held: false), [.dismissCheat])
        XCTAssertEqual(core.state, .select)
        world.cheatVisible = false
        XCTAssertEqual(press("escape", held: false), [.exitSelect])
        XCTAssertEqual(core.state, .idle)
    }

    func testQuestionInsideTheStripTogglesTheSheetAndEscapeTakesItDown() {
        _ = core.openPaste(world: world)
        XCTAssertEqual(core.state, .paste(searching: false))
        XCTAssertEqual(press("/", shift: true), [.toggleCheat], "lode ? with the strip up")
        XCTAssertEqual(core.state, .paste(searching: false), "the strip stays up")
        world.cheatVisible = true
        XCTAssertEqual(press("escape", held: false), [.dismissCheat])
        XCTAssertEqual(core.state, .paste(searching: false))
        world.cheatVisible = false
        XCTAssertEqual(press("escape", held: false), [.exitPaste])
        XCTAssertEqual(core.state, .idle)
    }

    func testScrollTabIsSwallowedLikeAnyOtherKey() {
        // Pane cycling was retired: the tree names no panes in a web view
        // or an Electron app, so the key never had anything to cycle.
        enterScrollMode()
        XCTAssertEqual(press("tab", held: false), [.scrollCancelPendingG])
        XCTAssertEqual(core.state, .scroll)
    }

    // MARK: - The aim band

    private func enterAim() {
        enterScrollMode()
        XCTAssertEqual(press("/", held: false), [.scrollCancelPendingG, .hideGuide])
        XCTAssertEqual(core.state, .scrollAim)
        XCTAssertEqual(world.calls, ["enterScrollAim"])
        world.calls = []
    }

    func testSlashOpensTheAimBand() {
        enterAim()
    }

    func testAimBandNeedsAWindow() {
        enterScrollMode()
        world.scrollAimEnterSucceeds = false
        XCTAssertEqual(press("/", held: false),
                       [.scrollCancelPendingG, .flash("✕ no focused window to aim in")])
        XCTAssertEqual(core.state, .scroll, "scroll mode stays on")
    }

    func testQuestionMarkInScrollIsTheSheet() {
        enterScrollMode()
        XCTAssertEqual(press("/", shift: true), [.toggleCheat])
        XCTAssertEqual(core.state, .scroll)
    }

    func testAimKeysFeedSelect() {
        enterAim()
        XCTAssertEqual(press("t", held: false), [])
        XCTAssertEqual(press("h", held: false), [], "h is a letter here, not a direction")
        XCTAssertEqual(world.calls, ["selectKey:t", "selectKey:h"])
        XCTAssertEqual(core.state, .scrollAim)
    }

    func testAimKeyUpsPassThrough() {
        enterAim()
        XCTAssertEqual(core.keyUp(key: "j"), [.passThrough], "no glide to stop while aiming")
    }

    func testAimPickStepsBackToScroll() {
        enterAim()
        world.selectOutcomes["selectKey:Sa"] = .done
        XCTAssertEqual(press("a", held: false, shift: true), [.scrollAimEnd, .scrollGuide])
        XCTAssertEqual(core.state, .scroll, "the pointer moved; the wheel is scroll's again")
    }

    func testAimLandingOffTheKeystrokeStepsBack() {
        enterAim()
        XCTAssertEqual(core.aimLanded(), [.scrollAimEnd, .scrollGuide])
        XCTAssertEqual(core.state, .scroll)
        XCTAssertEqual(core.aimLanded(), [], "a no-op from scroll itself")
    }

    func testAimEscapeStepsBackToScroll() {
        enterAim()
        XCTAssertEqual(press("escape", held: false), [.scrollAimEnd, .scrollGuide])
        XCTAssertEqual(core.state, .scroll)
    }

    func testAimBackspaceAndPasteAreSelects() {
        enterAim()
        XCTAssertEqual(press("delete", held: false), [.selectBackspace])
        XCTAssertEqual(core.keyDown(key: "v", held: false, shift: false, command: true, world: world),
                       [.selectPaste])
        XCTAssertEqual(core.state, .scrollAim)
    }

    func testAimLodeVerbEndsBothAndExecutes() {
        world.graph = ["s": .leaf]
        enterAim()
        XCTAssertEqual(press("s"),
                       [.scrollAimEnd, .scrollExit(reason: .verb), .hideGuide, .hideGuide,
                        .summonGraph(letters: ["s"], beside: false, phrase: .opens(1))])
        XCTAssertEqual(core.state, .idle)
    }

    func testAimLodeJAndEscapeEndBothQuietly() {
        enterAim()
        XCTAssertEqual(press("j"), [.scrollAimEnd, .scrollExit(reason: .lode), .hideGuide])
        XCTAssertEqual(core.state, .idle)
        enterAim()
        XCTAssertEqual(press("escape"), [.scrollAimEnd, .scrollExit(reason: .lode), .hideGuide])
        XCTAssertEqual(core.state, .idle)
    }

    func testResetFromAimEndsBoth() {
        enterAim()
        XCTAssertEqual(core.reset(), [.scrollAimEnd, .scrollExit(reason: .reset), .hideGuide])
        XCTAssertEqual(core.state, .idle)
    }

    func testScrollSwallowsPlainTyping() {
        enterScrollMode()
        XCTAssertEqual(press("s", held: false), [.scrollCancelPendingG], "mode discipline")
        XCTAssertEqual(core.state, .scroll)
    }

    func testScrollEscapeExits() {
        enterScrollMode()
        XCTAssertEqual(press("escape", held: false), [.scrollCancelPendingG, .scrollExit(reason: .escape), .hideGuide])
        XCTAssertEqual(core.state, .idle)
    }

    func testScrollLodeJAndEscapeExitQuietly() {
        enterScrollMode()
        XCTAssertEqual(press("j"), [.scrollExit(reason: .lode), .hideGuide])
        XCTAssertEqual(core.state, .idle)

        enterScrollMode()
        XCTAssertEqual(press("escape"), [.scrollExit(reason: .lode), .hideGuide])
        XCTAssertEqual(core.state, .idle)
    }

    func testScrollExitAndExecute() {
        world.graph = ["s": .leaf]
        enterScrollMode()
        XCTAssertEqual(press("s"),
                       [.scrollExit(reason: .verb), .hideGuide, .hideGuide, .summonGraph(letters: ["s"], beside: false, phrase: .opens(1))],
                       "any other lode verb exits and executes immediately")
        XCTAssertEqual(core.state, .idle)
    }

    func testScrollExitAndExecutePassesUnboundKeys() {
        enterScrollMode()
        XCTAssertEqual(press("down"), [.scrollExit(reason: .verb), .hideGuide, .passThrough])
        XCTAssertEqual(core.state, .idle)
    }

    func testScrollBacktickTogglesBackIn() {
        enterScrollMode()
        let effects = press("`")
        XCTAssertEqual(effects, [.scrollExit(reason: .toggle), .hideGuide, .hideBars, .enterScroll, .scrollGuide])
        XCTAssertEqual(core.state, .scroll, "backtick exits and immediately re-enters — a toggle")
    }

    // MARK: - The chord

    func testLettersUnderOneHoldJoinBeside() {
        world.graph = ["g": .leaf, "b": .leaf, "s": .leaf]
        XCTAssertEqual(press("g"), [.hideGuide, .summonGraph(letters: ["g"], beside: false, phrase: .opens(1))])
        XCTAssertEqual(press("b"), [.hideGuide, .summonGraph(letters: ["b"], beside: true, phrase: .joins(1))],
                       "the second letter under the same hold joins beside")
        XCTAssertEqual(press("s"), [.hideGuide, .summonGraph(letters: ["s"], beside: true, phrase: .joins(1))],
                       "and a third makes a third column")
        core.lode(held: false)
        XCTAssertEqual(press("b"), [.hideGuide, .summonGraph(letters: ["b"], beside: false, phrase: .opens(2))],
                       "lifting lode ends the phrase")
    }

    func testAChainCompletesInsideThePhrase() {
        world.graph = ["g": .leaf, "e": .deeper, "eo": .leaf]
        _ = press("g")
        XCTAssertEqual(press("e"), [.showGuide(kind: .graph, letters: ["e"], deleting: false, note: nil)])
        XCTAssertEqual(press("o"), [.hideGuide, .summonGraph(letters: ["e", "o"], beside: true, phrase: .joins(1))])
    }

    func testAStickyChainAfterTheLiftIsASingleSummon() {
        world.graph = ["g": .leaf, "e": .deeper, "eo": .leaf]
        _ = press("g")
        _ = press("e")
        core.lode(held: false)
        let effects = core.keyDown(key: "o", held: false, shift: false, world: world)
        XCTAssertEqual(effects, [.hideGuide, .summonGraph(letters: ["e", "o"], beside: false, phrase: .opens(2))],
                       "the phrase never crosses a lift")
    }

    func testDigitsKeepTheirMeaningUnderAHold() {
        world.graph = ["g": .leaf]
        _ = press("g")
        XCTAssertEqual(press("2"), [.indexJump(2)], "moving inside the split is the digits' job")
        XCTAssertEqual(press("g"), [.hideGuide, .summonGraph(letters: ["g"], beside: true, phrase: .joins(1))],
                       "a digit does not end the phrase")
    }

    func testAResetEndsThePhrase() {
        world.graph = ["g": .leaf, "b": .leaf]
        _ = press("g")
        _ = core.reset()
        XCTAssertEqual(press("b"), [.hideGuide, .summonGraph(letters: ["b"], beside: false, phrase: .opens(2))])
    }
}
