import AppKit
@testable import lodestar
@testable import LodestarConfig
@testable import LodestarShell
@testable import LodestarWindows
import XCTest

final class StarNoteTests: XCTestCase {
    override func tearDown() {
        GalleryLook.reset()
    }

    private final class Kept {
        var lesson = StarLesson()
        let note = StarNote()

        init() {
            note.lesson = { [unowned self] in lesson }
            note.setLesson = { [unowned self] in lesson = $0 }
        }
    }

    private func offer(_ sentence: String) -> CoachCard.Offer {
        CoachCard.Offer(sentence: sentence, icons: [], name: "Notes", address: ["lode", "N"],
                        record: "Searched 31 times", accept: {}, decline: {})
    }

    private func hud(_ kept: Kept) -> HUD {
        let hud = HUD()
        hud.starNote = kept.note
        return hud
    }

    func testTheLodeKeyDrawsTheMarkAndIsSpokenAsStar() {
        for look in GalleryLook.all {
            for state in KeyTests.states {
                let drawn = KeyTests.draw("lode", state: state, look: look)
                XCTAssertFalse(drawn.ink.isNull, "\(state) \(look.name)")
                XCTAssertGreaterThan(drawn.ink.height, KeyLegend.starSize(.standard) * 0.8,
                                     "\(state) \(look.name): the mark is nearly as tall as it is wide, a word is not")
                XCTAssertEqual(drawn.ink.midY, drawn.face.midY, accuracy: 1, "\(state) \(look.name)")
            }
        }
        XCTAssertEqual(KeyLegend.spoken("lode"), "star")
        XCTAssertEqual(Keycaps.strokes(["lode", "N"], double: true).accessibilityLabel(), "star N twice")
    }

    func testTheStarLooksTheSameWhenItIsTheKeyToPress() {
        for look in GalleryLook.all {
            let resting = KeyTests.draw("lode", state: .resting, look: look)
            let lit = KeyTests.draw("lode", state: .lit, look: look)
            XCTAssertEqual(resting.ink, lit.ink, look.name)
        }
        let star = Key("lode", state: .lit), letter = Key("N", state: .lit)
        XCTAssertFalse(star.lit)
        XCTAssertTrue(letter.lit)
        XCTAssertEqual(star.standing.faceColor, Key("lode").standing.faceColor)
        XCTAssertNotEqual(letter.standing.faceColor, Key("N").standing.faceColor)
        XCTAssertEqual(star.legendColor, Key("lode").legendColor)
        XCTAssertNotEqual(letter.legendColor, Key("N").legendColor)
    }

    func testTheNoteStandsUnderTheSurfaceAndLeavesWithIt() {
        withPresentationFrame(Stage.screen(1400, 900)) {
            let kept = Kept(), hud = hud(kept)
            hud.showCoach(offer("Notes could be one key away"))
            XCTAssertTrue(kept.note.isUp)
            XCTAssertEqual(kept.note.words, "Tap the right Command key twice", "the card accepts with a double tap, so the note says it")
            XCTAssertEqual(kept.lesson.shown, 1)
            hud.hide()
            XCTAssertFalse(kept.note.isUp)
            XCTAssertFalse(kept.note.panel.isVisible)
        }
    }

    func testTheNoteNamesTheKeyAndSaysTwiceOnlyWhereTwiceIsDrawn() {
        XCTAssertEqual(StarLesson.words(for: .rightCommand), "This is the right Command key")
        XCTAssertEqual(StarLesson.words(for: .leftCommand, twice: true), "Tap the left Command key twice")
        let row = Keycaps.line([.init(["lode"], "Go")])
        XCTAssertFalse(StarNote.twice(in: row))
    }

    func testTheNotePointsAtTheStarThatIsTappedTwiceAndNeverAtTheOneThatDeclines() throws {
        func rect(_ view: NSView) throws -> NSRect {
            try XCTUnwrap(view.window).convertToScreen(view.convert(view.bounds, to: nil))
        }
        try withPresentationFrame(Stage.screen(1400, 900)) {
            let kept = Kept(), hud = hud(kept)
            for card in ["voice", "coach"] {
                if card == "voice" {
                    hud.showVoice(sentence: "The editor reads what you write", detail: nil, rows: [
                        GuideRow(keys: ["lode"], double: true, label: "Accept", action: {}, lit: true),
                        GuideRow(keys: ["lode", "⌫"], label: "Decline", action: {}),
                    ])
                } else {
                    hud.showCoach(offer("Notes could be one key away"))
                }
                XCTAssertEqual(kept.note.words, "Tap the right Command key twice", card)
                let content = try XCTUnwrap(kept.note.panel.parent?.contentView, card)
                let placed = try XCTUnwrap(kept.note.placement, card)
                let accept = try rect(XCTUnwrap(StarNote.doubled(in: content), card))
                let decline = try rect(XCTUnwrap(StarNote.star(in: content), card))
                XCTAssertEqual(placed.line.midY, accept.midY, accuracy: 1, card)
                XCTAssertGreaterThan(placed.line.minX, accept.maxX, "\(card): the line stops short of the keys")
                XCTAssertEqual(placed.line.maxX, placed.box.minX, card)
                XCTAssertFalse(placed.line.intersects(decline), card)
                hud.hide()
            }
        }
    }

    func testANoteWithNoRoomBesideTheCardStandsUnderIt() {
        let visible = NSRect(x: 0, y: 0, width: 600, height: 800)
        XCTAssertNil(StarNote.beside(strokes: NSRect(x: 460, y: 300, width: 50, height: 24),
                                     surface: NSRect(x: 100, y: 250, width: 420, height: 200), width: 240, within: visible))
    }

    func testTheNoteNamesTheKeyThatIsSet() {
        withPresentationFrame(Stage.screen(1400, 900)) {
            let kept = Kept(), hud = hud(kept)
            kept.note.trigger = { .leftCommand }
            hud.showCoach(offer("A"))
            XCTAssertEqual(kept.note.words, "Tap the left Command key twice")
            hud.hide()
        }
    }

    func testTheSameSurfaceDrawnAgainCountsOnce() {
        withPresentationFrame(Stage.screen(1400, 900)) {
            let kept = Kept(), hud = hud(kept)
            hud.showCoach(offer("A"))
            hud.showCoach(offer("A"))
            XCTAssertEqual(kept.lesson.shown, 1)
            XCTAssertTrue(kept.note.isUp)
            hud.hide()
        }
    }

    func testASurfaceThatNamesNoStarGetsNoNote() {
        withPresentationFrame(Stage.screen(1400, 900)) {
            let kept = Kept(), hud = hud(kept)
            hud.showVoice(sentence: "The loud part is over", detail: nil, rows: [])
            XCTAssertFalse(kept.note.isUp)
            XCTAssertEqual(kept.lesson.shown, 0)
            hud.hide()
        }
    }

    func testTheNoteIsShownSixTimesAndNoMore() {
        withPresentationFrame(Stage.screen(1400, 900)) {
            let kept = Kept(), hud = hud(kept)
            for time in 1 ... 8 {
                hud.showCoach(offer("Offer \(time)"))
                XCTAssertEqual(kept.note.isUp, time <= StarLesson.mostShown, "time \(time)")
                hud.hide()
            }
            XCTAssertEqual(kept.lesson.shown, StarLesson.mostShown)
        }
    }

    func testThreeAnswersEndItAndOneSurfaceIsAnsweredOnce() {
        withPresentationFrame(Stage.screen(1400, 900)) {
            let kept = Kept(), hud = hud(kept)
            kept.note.starPressed()
            XCTAssertEqual(kept.lesson.answered, 0, "star pressed with no note up is not an answer")
            for time in 1 ... 4 {
                hud.showCoach(offer("Offer \(time)"))
                XCTAssertEqual(kept.note.isUp, time <= StarLesson.enoughAnswers, "time \(time)")
                kept.note.starPressed()
                kept.note.starPressed()
                hud.hide()
            }
            XCTAssertEqual(kept.lesson.answered, StarLesson.enoughAnswers)
        }
    }

    func testTheMeetingChipWearsTheNoteAndKeepsItWhileItCountsDown() {
        withPresentationFrame(Stage.screen(1400, 900)) {
            let kept = Kept()
            let controller = MeetingController.staged(startingIn: 30, starNote: kept.note)
            XCTAssertTrue(kept.note.isUp)
            controller.advanceCountdown()
            XCTAssertTrue(kept.note.isUp)
            XCTAssertEqual(kept.lesson.shown, 1)
            controller.stopForTesting()
            XCTAssertFalse(kept.note.isUp)
        }
    }

    func testTheNoteKeepsOnTheScreenAndItsLineMeetsItsBox() {
        let visible = NSRect(x: 0, y: 0, width: 1400, height: 900)
        let cases: [(name: String, key: NSRect, surface: NSRect)] = [
            ("top right", NSRect(x: 1300, y: 840, width: 32, height: 24), NSRect(x: 1080, y: 826, width: 310, height: 48)),
            ("left", NSRect(x: 12, y: 500, width: 32, height: 24), NSRect(x: 4, y: 480, width: 400, height: 120)),
            ("on the floor", NSRect(x: 700, y: 20, width: 32, height: 24), NSRect(x: 500, y: 6, width: 400, height: 90)),
        ]
        for (name, key, surface) in cases {
            let placed = StarNote.place(key: key, surface: surface, width: 240, within: visible)
            XCTAssertTrue(visible.contains(placed.box), "\(name): \(placed.box)")
            XCTAssertFalse(placed.box.intersects(surface), "\(name): the box clears the surface")
            XCTAssertGreaterThan(placed.line.height, 0, name)
            XCTAssertTrue(placed.line.minX > placed.box.minX && placed.line.maxX < placed.box.maxX, "\(name): the line lands on the box")
            XCTAssertTrue(placed.line.maxY == placed.box.minY || placed.line.minY == placed.box.maxY, "\(name): and touches it")
            XCTAssertFalse(placed.line.intersects(key), "\(name): the line stops short of the key")
        }
    }

    func testTheLessonIsKeptInTheStateFile() throws {
        var state = PersistedState()
        XCTAssertNil(state.starLesson)
        var lesson = StarLesson()
        lesson.noteShown()
        lesson.noteAnswered()
        state.starLesson = lesson
        let back = try JSONDecoder().decode(PersistedState.self, from: JSONEncoder().encode(state))
        XCTAssertEqual(back.starLesson, lesson)
    }
}
