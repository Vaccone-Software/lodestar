import AppKit
@testable import lodestar
@testable import LodestarDraft
@testable import LodestarShell
@testable import LodestarText
@testable import LodestarWindows
import XCTest

final class DraftKeysCeilingTests: XCTestCase {
    private var panel: DraftPanel!

    override func setUp() {
        super.setUp()
        panel = DraftPanel()
    }

    override func tearDown() {
        panel.hide()
        panel = nil
        super.tearDown()
    }

    private func view(_ text: String) -> DraftView {
        var buffer = Draft.Buffer(text: text)
        buffer.setCursor(buffer.count)
        var view = DraftView(buffer: buffer, mode: .insert,
                             speech: SpeechState.listening(input: "Mic"),
                             destination: ("Ghostty", nil), replacing: false)
        view.editor = Vim.Mode.insert
        view.micOn = true
        view.expanded = true
        return view
    }

    private var tall: String {
        Array(repeating: "The quick brown fox jumps over the lazy dog and keeps going.",
              count: 200).joined(separator: " ")
    }

    private var sections: [CheatSheet.Section] {
        DraftPanel.draftSections(style: .standard, editor: .insert, card: false)
    }

    func testAFullDraftDoesNotGrowPastTheTopOfTheScreen() {
        let screen = ActivePolicy.presentationFrame
        panel.show(view(tall))
        let before = panel.frame
        XCTAssertLessThanOrEqual(before.maxY, screen.maxY)
        panel.showKeys(sections)
        let after = panel.frame
        XCTAssertLessThanOrEqual(after.maxY, screen.maxY,
                                 "the glass may not run off the top to hold its keys")
        XCTAssertEqual(after.height, before.height, accuracy: 0.5,
                       "at the ceiling there is no room to take, so the text gives it instead")
    }

    func testTheKeysNeverDrawOverTheText() {
        panel.show(view(tall))
        panel.showKeys(sections)
        XCTAssertGreaterThanOrEqual(panel.textFrame.minY, panel.keysFrame.maxY,
                                    "the text begins above the keys at the first frame")
    }

    func testADraftWithRoomStillGrows() {
        panel.show(view("Two short lines of dictation, and nothing more."))
        let before = panel.frame.height
        panel.showKeys(sections)
        XCTAssertGreaterThan(panel.frame.height, before + 100,
                             "the ordinary draft opens by the keys' whole band")
        XCTAssertGreaterThanOrEqual(panel.textFrame.minY, panel.keysFrame.maxY)
    }

    func testTheTextScrollsRatherThanDisappears() {
        panel.show(view(tall))
        panel.showKeys(sections)
        XCTAssertTrue(panel.textOverflows, "more text than room means a scroller")
        XCTAssertGreaterThan(panel.textScrollOrigin, 0,
                             "the window onto the text has moved down to the cursor")
    }

    func testTheKeysStayInsideANarrowGlass() {
        var narrow = view("short")
        narrow.width = 380
        panel.show(narrow)
        panel.showKeys(sections)
        XCTAssertEqual(panel.frame.width, 380, accuracy: 0.5)
        XCTAssertLessThanOrEqual(panel.keysFrame.maxX, panel.frame.width,
                                 "the columns may not run out through the side of the glass")
    }

    func testTheClipDoorKeepsItsCeilingAboveTheStrip() {
        let screen = ActivePolicy.presentationFrame
        var above = view(tall)
        above.standsAbove = 220
        panel.show(above)
        panel.showKeys(DraftPanel.draftSections(style: .standard, editor: .insert, card: true))
        XCTAssertLessThanOrEqual(panel.frame.maxY, screen.maxY)
        XCTAssertGreaterThanOrEqual(panel.frame.minY - screen.minY, 220,
                                    "the door stands above the strip, keys or no keys (screen at \(screen.minY))")
        XCTAssertGreaterThanOrEqual(panel.textFrame.minY, panel.keysFrame.maxY)
    }

    func testTogglingBackRestoresTheLayout() {
        panel.show(view(tall))
        let closed = panel.frame
        let text = panel.textFrame
        panel.showKeys(sections)
        panel.hideKeys()
        XCTAssertEqual(panel.frame.height, closed.height, accuracy: 0.5)
        XCTAssertEqual(panel.textFrame.minY, text.minY, accuracy: 0.5)
        XCTAssertEqual(panel.keysFrame, .zero, "the keys are gone, not merely invisible")
    }
}
