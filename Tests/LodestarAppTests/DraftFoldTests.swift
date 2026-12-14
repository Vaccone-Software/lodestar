import AppKit
@testable import lodestar
@testable import LodestarDraft
@testable import LodestarShell
@testable import LodestarText
@testable import LodestarWindows
import XCTest

final class DraftFoldTests: XCTestCase {
    private var panel: DraftPanel!

    private var reduceMotion: (() -> Bool)!
    private var frame: NSRect?

    override func setUp() {
        super.setUp()
        frame = ActivePolicy.frameOverride
        ActivePolicy.frameOverride = Stage.screen
        reduceMotion = Accessibility.reduceMotion
        Accessibility.reduceMotion = { false }
        panel = DraftPanel()
    }

    override func tearDown() {
        panel.hide()
        panel = nil
        Accessibility.reduceMotion = reduceMotion
        ActivePolicy.frameOverride = frame
        super.tearDown()
    }

    private var long: String {
        Array(repeating: "The quick brown fox jumps over the lazy dog and keeps going.", count: 12)
            .joined(separator: " ")
    }

    private func view(_ text: String, ghost: String = "", editor: Vim.Mode = .insert) -> DraftView {
        var buffer = Draft.Buffer(text: text)
        buffer.setCursor(buffer.count)
        if !ghost.isEmpty {
            buffer.showGhost(ghost)
        }
        var view = DraftView(buffer: buffer, mode: editor == .insert ? .insert : .normal,
                             speech: SpeechState.listening(input: "Mic"),
                             input: "Mic", level: 0.5,
                             destination: ("Ghostty", nil), replacing: false)
        view.editor = editor
        view.micOn = true
        return view
    }

    private func visibleLines() -> (whole: Int, cut: Int) {
        let text = panel.textView
        guard let layout = text.layoutManager else { return (0, 0) }
        let visible = text.enclosingScrollView!.contentView.bounds
        var whole = 0, cut = 0
        layout.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: layout.numberOfGlyphs)) {
            rect, _, _, _, _ in
            guard rect.maxY > visible.minY + 0.5, rect.minY < visible.maxY - 0.5 else { return }
            if rect.minY >= visible.minY - 0.5, rect.maxY <= visible.maxY + 0.5 {
                whole += 1
            } else {
                cut += 1
            }
        }
        return (whole, cut)
    }

    func testSpeakingHoldsItsWholeLines() {
        panel.show(view(long, ghost: "and the ghost of what comes next"))
        XCTAssertFalse(panel.expanded)
        let lines = visibleLines()
        XCTAssertEqual(lines.whole, DraftPanel.compactLines)
        XCTAssertEqual(lines.cut, 0, "no line is cut by the window's edges")
    }

    func testThePanelShowsWhatTheViewSays() {
        panel.show(view(long, ghost: "spoken"))
        let folded = panel.frame.height
        let foldedText = panel.textFrame.height
        var open = view(long, editor: .normal)
        open.expanded = true
        panel.show(open)
        XCTAssertTrue(panel.expanded)
        XCTAssertGreaterThan(panel.frame.height, folded)
        panel.show(view(long, editor: .normal))
        XCTAssertFalse(panel.expanded, "normal mode alone does not open it")
        XCTAssertEqual(panel.textFrame.height, foldedText, accuracy: 0.5, "the same three lines")
        XCTAssertEqual(panel.frame.height, folded, accuracy: 0.5, "and the same glass: the foot stands in both modes")
        var typed = view(long)
        typed.micOn = false
        panel.show(typed)
        XCTAssertFalse(panel.expanded, "typing with the mic off stays three lines")
    }

    func testAShortDraftIsNotPaddedToItsLines() {
        panel.show(view("A few words", ghost: "and more"))
        XCTAssertLessThan(panel.frame.height, 160)
    }

    func testTheInputIsNamedWhileTheMicIsWanted() {
        var opening = DraftView(buffer: Draft.Buffer(), mode: .insert, speech: .preparing(progress: nil),
                                destination: ("Ghostty", nil), replacing: false)
        opening.micOn = true
        panel.show(opening)
        XCTAssertTrue(panel.inputNamed)
        panel.show(view("", ghost: "hello"))
        XCTAssertTrue(panel.inputNamed, "still named once heard")
        var silent = view("", ghost: "hello")
        silent.silent = true
        panel.show(silent)
        XCTAssertTrue(panel.inputNamed, "hearing nothing names the mic it is not hearing")
        var off = view("hello")
        off.micOn = false
        panel.show(off)
        XCTAssertFalse(panel.inputNamed, "a muted draft names no microphone")
    }

    func testTheLightBurnsOnlyWhileTheMicrophoneIsLive() {
        panel.show(view("", ghost: "x"))
        XCTAssertGreaterThan(panel.lightLength, 0)
        var off = view("x")
        off.micOn = false
        panel.show(off)
        XCTAssertEqual(panel.lightLength, 0)
        panel.show(view("x", editor: .normal))
        XCTAssertEqual(panel.lightLength, 0, "normal mode: the mic waits, the light is out")
    }

    func testTheLightSaysItsStateToVoiceOver() {
        let light = VoiceLight(frame: NSRect(x: 0, y: 0, width: 200, height: 60))
        XCTAssertEqual(light.accessibilityValue() as? String, "off")
        light.show(level: 0.4)
        XCTAssertEqual(light.accessibilityValue() as? String, "listening")
        XCTAssertEqual(light.accessibilityLabel(), "Microphone")
        light.show(level: nil)
        XCTAssertEqual(light.accessibilityValue() as? String, "off")
    }

    func testTheLightWaitsInGreyWhileTheMicrophoneOpens() {
        var opening = view("")
        opening = DraftView(buffer: opening.buffer, mode: .insert, editor: .insert, speech: nil,
                            micOn: true, destination: ("Ghostty", nil), replacing: false)
        panel.show(opening)
        XCTAssertEqual(panel.lightState, .waiting)
        XCTAssertEqual(panel.lightLength, VoiceLight.floor, accuracy: 0.001)
        var preparing = opening
        preparing = DraftView(buffer: opening.buffer, mode: .insert, editor: .insert,
                              speech: .preparing(progress: 0.4), micOn: true,
                              destination: ("Ghostty", nil), replacing: false)
        panel.show(preparing)
        XCTAssertEqual(panel.lightState, .waiting, "a model still arriving is waiting too")
        let failed = DraftView(buffer: opening.buffer, mode: .insert, editor: .insert,
                               speech: .failed("the microphone did not open"), micOn: true,
                               destination: ("Ghostty", nil), replacing: false)
        panel.show(failed)
        XCTAssertEqual(panel.lightState, .waiting, "failed is wanted and not heard: grey, the note says why")
        panel.show(view(""))
        if case .listening = panel.lightState {} else {
            XCTFail("heard: the accent")
        }
        var off = view("")
        off.micOn = false
        panel.show(off)
        XCTAssertEqual(panel.lightState, .off)
    }

    func testTheGlassStandsWhereTheDraftAlwaysStood() {
        panel.show(view(long))
        let screen = ActivePolicy.presentationFrame
        let glass = SoftShadow.inset(panel.panel.frame)
        XCTAssertEqual(glass, panel.frame, "the window is where the glass says")
        XCTAssertEqual(glass.minY, screen.minY + DraftPanel.margin, accuracy: 0.5)
        XCTAssertFalse(panel.panel.hasShadow, "the shadow is drawn, not the system's")
    }

    func testOnlyTheGlassTakesThePointer() {
        panel.show(view("hello"))
        let glass = panel.frame
        panel.gatePointer(at: NSPoint(x: glass.midX, y: glass.midY))
        XCTAssertTrue(panel.takesPointer)
        panel.gatePointer(at: NSPoint(x: glass.midX, y: glass.minY - 10))
        XCTAssertFalse(panel.takesPointer, "under the glass, in its shadow")
        panel.gatePointer(at: NSPoint(x: glass.maxX + 30, y: glass.midY))
        XCTAssertFalse(panel.takesPointer)
    }

    func testAFoldIsInstantAndEndsWhereTheLayoutSaid() {
        panel.show(view(long, ghost: "spoken"))
        let folded = panel.frame
        var open = view(long, editor: .normal)
        open.expanded = true
        panel.show(open)
        XCTAssertEqual(SoftShadow.inset(panel.panel.frame), panel.frame, "open, at once")
        XCTAssertGreaterThan(panel.frame.height, folded.height)
        XCTAssertEqual(MotionTests.animations(in: panel.panel.contentView), [], "and nothing is left running")
        panel.show(view(long, ghost: "spoken"))
        XCTAssertEqual(SoftShadow.inset(panel.panel.frame), panel.frame, "shut, at once")
        XCTAssertEqual(panel.frame.height, folded.height, accuracy: 0.5)
    }

    func testTheInputMenuIsDrawnBesideTheDraft() {
        var v = view("hello")
        v.inputs = ["MacBook Pro Microphone", "AirPods"]
        v.systemInput = "AirPods"
        v.chosenInput = "MacBook Pro Microphone"
        var picked: String?? = .none
        panel.onChooseInput = { picked = .some($0) }
        panel.show(v)
        XCTAssertEqual(panel.inputTitle, "MacBook Pro Microphone")
        panel.toggleInputMenu()
        let menu = panel.inputMenuForTests
        XCTAssertTrue(menu.isVisible)
        XCTAssertEqual(menu.titles, ["System (AirPods)", "MacBook Pro Microphone", "AirPods"])
        XCTAssertEqual(menu.currentTitle, "MacBook Pro Microphone")
        XCTAssertFalse(menu.frame.intersects(panel.frame), "beside the draft, never over its words")
        XCTAssertEqual(menu.frame.minY, panel.frame.minY, accuracy: 0.5, "level with the foot")
        menu.choose("System (AirPods)")
        XCTAssertEqual(picked, .some(nil), "System is the default: no device named")
        XCTAssertFalse(menu.isVisible)
        panel.toggleInputMenu()
        panel.hide()
        XCTAssertFalse(menu.isVisible, "the menu goes with the draft")
    }

    func testTheCursorsLineStaysInViewAtTheStartOfALine() {
        let lines = (1 ... 8).map { "line \($0)" }.joined(separator: "\n")
        var buffer = Draft.Buffer(text: lines)
        buffer.setCursor(lines.count - "line 8".count)
        var v = DraftView(buffer: buffer, mode: .normal, editor: .normal,
                          speech: nil, destination: ("Ghostty", nil), replacing: false)
        v.micOn = false
        panel.show(v)
        XCTAssertTrue(lineOfCaretIsVisible(), "the cursor at the start of the last line")
        var trailing = Draft.Buffer(text: lines + "\n")
        trailing.setCursor(trailing.count)
        var t = DraftView(buffer: trailing, mode: .insert, editor: .insert,
                          speech: nil, destination: ("Ghostty", nil), replacing: false)
        t.micOn = false
        panel.show(t)
        XCTAssertTrue(lineOfCaretIsVisible(), "after ⇧⏎, the empty line the caret stands on")
        XCTAssertEqual(visibleLines().cut, 0)
    }

    private func lineOfCaretIsVisible() -> Bool {
        let clip = panel.textView.enclosingScrollView!.contentView
        let scroll = panel.textFrame
        return panel.caretFrame.minY >= scroll.minY - 0.5 && panel.caretFrame.maxY <= scroll.maxY + 0.5
            && clip.bounds.height > 0
    }

    func testFoldingBackShowsTheLastLines() throws {
        var open = view(long)
        open.expanded = true
        panel.show(view(long, ghost: "x"))
        panel.show(open)
        panel.show(view(long))
        let clip = try XCTUnwrap(panel.textView.enclosingScrollView?.contentView)
        XCTAssertGreaterThan(clip.bounds.minY, 0, "scrolled to the end, not the top")
        XCTAssertEqual(visibleLines().cut, 0)
        XCTAssertTrue(lineOfCaretIsVisible())
    }

    func testTheLightBurnsWhileSpeakingOverASelection() {
        var buffer = Draft.Buffer(text: "change these words")
        buffer.setCursor(7)
        var v = DraftView(buffer: buffer, mode: .normal, editor: .visual(line: false),
                          selection: 7 ..< 12, speech: .listening(input: "Mic"), input: "Mic",
                          level: 0.5, destination: ("Ghostty", nil), replacing: false)
        v.micOn = true
        panel.show(v)
        if case .listening = panel.lightState {} else {
            XCTFail("over a selection the mic writes: lit")
        }
    }

    func testTheInputMenuStaysOnScreenBesideAWideDraft() {
        let screen = ActivePolicy.presentationFrame
        var v = view("let value = compute(input)")
        v.inputs = ["MacBook Pro Microphone", "CalDigit Thunderbolt 3 Audio"]
        v.width = screen.width - 44
        panel.show(v)
        panel.toggleInputMenu()
        let menu = panel.inputMenuForTests.frame
        XCTAssertTrue(screen.contains(menu), "on screen: \(menu) in \(screen)")
        XCTAssertFalse(menu.intersects(panel.frame), "and never over the words")
    }

    func testASilentRoomStillShowsTheFloor() {
        var quiet = view("")
        quiet.level = 0
        panel.show(quiet)
        XCTAssertEqual(panel.lightLength, VoiceLight.floor, accuracy: 0.001)
    }

    func testReduceMotionHoldsTheLightWhole() {
        Accessibility.reduceMotion = { true }
        var quiet = view("")
        quiet.level = 0
        panel.show(quiet)
        XCTAssertEqual(panel.lightLength, 1, accuracy: 0.001)
    }

    private func numbered(_ count: Int) -> String {
        (1 ... count).map { "line \($0)" }.joined(separator: "\n")
    }

    private func standing(on line: Int, of count: Int = 12) -> DraftView {
        var buffer = Draft.Buffer(text: numbered(count))
        buffer.setCursor(buffer.lineStartOfLine(line - 1))
        var view = DraftView(buffer: buffer, mode: .insert, editor: .insert, speech: nil,
                             destination: ("Ghostty", nil), replacing: false)
        view.style = .standard
        return view
    }

    private func top(ofLine line: Int) -> CGFloat {
        var tops: [CGFloat] = []
        let layout = panel.textView.layoutManager!
        layout.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: layout.numberOfGlyphs)) {
            rect, _, _, _, _ in tops.append(rect.minY)
        }
        return tops[line - 1]
    }

    func testAMoveInsideTheWindowLeavesItWhereItStood() {
        panel.show(standing(on: 12))
        XCTAssertEqual(panel.textScrollOrigin, top(ofLine: 10), accuracy: 0.5, "ends on the cursor's line")
        panel.show(standing(on: 10))
        XCTAssertEqual(panel.textScrollOrigin, top(ofLine: 10), accuracy: 0.5, "the top line, and nothing moved")
        panel.show(standing(on: 11))
        XCTAssertEqual(panel.textScrollOrigin, top(ofLine: 10), accuracy: 0.5)
        XCTAssertEqual(visibleLines().cut, 0)
    }

    func testAMoveAboveTheWindowStartsItOnThatLineAndOneBelowEndsItThere() {
        panel.show(standing(on: 12))
        panel.show(standing(on: 5))
        XCTAssertEqual(panel.textScrollOrigin, top(ofLine: 5), accuracy: 0.5, "above: starts on the cursor's line")
        panel.show(standing(on: 6))
        XCTAssertEqual(panel.textScrollOrigin, top(ofLine: 5), accuracy: 0.5, "inside again: held")
        panel.show(standing(on: 10))
        XCTAssertEqual(panel.textScrollOrigin, top(ofLine: 8), accuracy: 0.5, "below: ends on the cursor's line")
    }

    func testTextArrivingAtTheEndStillShowsTheLastLines() {
        panel.show(standing(on: 12))
        for count in 13 ... 15 {
            var view = standing(on: 1, of: count)
            var buffer = view.buffer
            buffer.moveEnd()
            view = DraftView(buffer: buffer, mode: .insert, editor: .insert, speech: nil,
                             destination: ("Ghostty", nil), replacing: false)
            panel.show(view)
            XCTAssertEqual(panel.textScrollOrigin, top(ofLine: count - DraftPanel.compactLines + 1), accuracy: 0.5, "\(count) lines")
        }
        XCTAssertEqual(visibleLines().whole, DraftPanel.compactLines)
    }

    func testAWindowThatIsNoLongerFullIsFoundAgainOnTheCursor() {
        panel.show(standing(on: 12))
        panel.show(standing(on: 4, of: 5))
        XCTAssertEqual(panel.textScrollOrigin, top(ofLine: 2), accuracy: 0.5,
                       "the old window began past where a full one can: it ends on the cursor's line")
        panel.show(standing(on: 5, of: 5))
        XCTAssertEqual(panel.textScrollOrigin, top(ofLine: 3), accuracy: 0.5, "and holds there")
    }

    func testOpeningThenFoldingFindsTheWindowAfresh() {
        panel.show(standing(on: 12))
        panel.show(standing(on: 11))
        XCTAssertEqual(panel.textScrollOrigin, top(ofLine: 10), accuracy: 0.5, "held while folded")
        var open = standing(on: 11)
        open.expanded = true
        panel.show(open)
        panel.show(standing(on: 11))
        XCTAssertEqual(panel.textScrollOrigin, top(ofLine: 9), accuracy: 0.5,
                       "folded again, it ends on the cursor's line like a first fold")
    }

    func testHidingForgetsTheWindow() {
        panel.show(standing(on: 12))
        panel.hide()
        panel.show(standing(on: 10))
        XCTAssertEqual(panel.textScrollOrigin, top(ofLine: 8), accuracy: 0.5)
    }

    func testTheWindowTheHandScrolledToIsAdoptedBeforeTheNextRender() throws {
        panel.show(standing(on: 12))
        let clip = try XCTUnwrap(panel.textView.enclosingScrollView?.contentView)
        clip.scroll(to: NSPoint(x: 0, y: top(ofLine: 5)))
        panel.adoptVisibleWindow()
        panel.show(standing(on: 6))
        XCTAssertEqual(panel.textScrollOrigin, top(ofLine: 5), accuracy: 0.5,
                       "line 6 is inside the window the hand scrolled to: nothing moved")
    }

    func testWithoutAdoptingTheRenderTakesTheWindowBackToTheCursor() throws {
        panel.show(standing(on: 12))
        let clip = try XCTUnwrap(panel.textView.enclosingScrollView?.contentView)
        clip.scroll(to: NSPoint(x: 0, y: top(ofLine: 5)))
        panel.show(standing(on: 6))
        XCTAssertEqual(panel.textScrollOrigin, top(ofLine: 6), accuracy: 0.5,
                       "the old window was lines 10 to 12, and line 6 is above it")
    }
}
