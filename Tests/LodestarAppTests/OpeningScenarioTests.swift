import AppKit
@testable import lodestar
@testable import LodestarConfig
@testable import LodestarCore
@testable import LodestarEngine
@testable import LodestarNavigator
@testable import LodestarRecords
@testable import LodestarShell
import XCTest

final class OpeningScenarioTests: XCTestCase {
    private var shown: Set<String> = []

    private func stage() -> Stage {
        let stage = Stage()
        shown = []
        stage.engine.openingDue = { [unowned self] in !shown.contains($0.rawValue) }
        stage.engine.openingShown = { [unowned self] in shown.insert($0.rawValue) }
        return stage
    }

    private func reachTheLastStep(_ stage: Stage) {
        for _ in 0 ..< 2000 {
            guard let run = stage.engine.openings.run, run.index < run.scenes.count - 1 else { return }
            stage.engine.openings.take(.advance)
            stage.engine.openings.roll(by: 0.05)
        }
        XCTFail("the opening never reached its last step")
    }

    private func finish(_ stage: Stage) {
        reachTheLastStep(stage)
        XCTAssertTrue(stage.press("return"), "the last key is the opening's")
        XCTAssertFalse(stage.engine.openingUp)
    }

    func testTheFirstScrollShowsItsOpeningAndThenScrolls() {
        let stage = stage()
        stage.lode("`")
        XCTAssertEqual(stage.engine.openings.run?.opening, .scroll)
        XCTAssertEqual(stage.engine.grammarState, .idle, "nothing scrolls yet")
        XCTAssertFalse(stage.engine.isQuiet, "the keys are the opening's")
        finish(stage)
        stage.pump(until: { stage.engine.grammarState == .scroll })
        XCTAssertEqual(stage.engine.grammarState, .scroll)
        XCTAssertTrue(stage.engine.pill.isVisible)
        stage.press("escape")
        stage.lode("`")
        XCTAssertFalse(stage.engine.openingUp, "once, and never again")
        XCTAssertEqual(stage.engine.grammarState, .scroll)
    }

    func testTheFirstLayoutsShowsItsOpeningAndThenItsKeys() {
        let stage = stage()
        stage.lode("'")
        XCTAssertEqual(stage.engine.openings.run?.opening, .layouts)
        reachTheLastStep(stage)
        stage.hold()
        stage.press("/", shift: true)
        stage.release()
        let layouts = EngineCore.State.chain(kind: .breath, letters: [], deleting: false)
        stage.pump(until: { stage.engine.grammarState == layouts })
        XCTAssertEqual(stage.engine.grammarState, layouts)
        XCTAssertTrue(stage.engine.doorPanel.isVisible)
        stage.press("escape")
        stage.press("escape")
        XCTAssertEqual(stage.engine.grammarState, .idle)
    }

    func testStarQuestionMarkOnTheLastSceneOpensTheDoorWithItsKeys() {
        let stage = stage()
        stage.lode("`")
        reachTheLastStep(stage)
        stage.hold()
        stage.press("/", shift: true)
        stage.release()
        XCTAssertFalse(stage.engine.openingUp)
        stage.pump(until: { stage.engine.grammarState == .scroll })
        XCTAssertEqual(stage.engine.grammarState, .scroll)
        XCTAssertTrue(stage.engine.doorPanel.isVisible)
        stage.press("escape")
        XCTAssertFalse(stage.engine.doorPanel.isVisible)
    }

    func testEscapeSkipsTheOpeningAndOpensTheDoor() {
        let stage = stage()
        stage.lode("`")
        XCTAssertTrue(stage.press("escape"))
        XCTAssertFalse(stage.engine.openingUp)
        stage.pump(until: { stage.engine.grammarState == .scroll })
        XCTAssertEqual(stage.engine.grammarState, .scroll)
        XCTAssertFalse(stage.engine.doorPanel.isVisible, "the keys were not asked for")
        stage.press("escape")
        XCTAssertEqual(stage.engine.grammarState, .idle, "the door's own escape ends it")
        XCTAssertFalse(stage.press("j"), "the keys are the app's again")
    }

    func testEscapeSkipsTheFirstKeepAndShowsTheCards() {
        let stage = stage()
        stage.seedClip("one")
        stage.press("v", shift: true, command: true)
        stage.press("escape")
        stage.pump(until: { stage.engine.grammarState == .paste(searching: false) })
        XCTAssertEqual(stage.engine.grammarState, .paste(searching: false))
        stage.press("escape")
    }

    func testAnEscapeHeldTooLongDoesNotCloseTheDoorItOpened() {
        let stage = stage()
        stage.lode("`")
        stage.keyDown("escape")
        stage.pump(until: { stage.engine.grammarState == .scroll })
        XCTAssertTrue(stage.pressRepeat("escape"))
        XCTAssertEqual(stage.engine.grammarState, .scroll)
        stage.keyUp("escape")
        stage.press("escape")
        XCTAssertEqual(stage.engine.grammarState, .idle)
    }

    func testEscapeOnAReplayOpensNothing() {
        let stage = stage()
        stage.engine.play(.scroll)
        stage.press("escape")
        XCTAssertFalse(stage.engine.openingUp)
        stage.settle(turns: 3)
        XCTAssertEqual(stage.engine.grammarState, .idle)
        XCTAssertFalse(stage.press("j"), "the keys are the app's again")
    }

    func testEveryKeyIsTheOpeningsWhileItIsUp() {
        let stage = stage()
        stage.lode("`")
        XCTAssertTrue(stage.press("q"))
        XCTAssertTrue(stage.press("w", command: true), "no shortcut reaches the app behind it")
        XCTAssertTrue(stage.wheel.isEmpty)
        stage.press("escape")
    }

    func testTheFirstKeepShowsItsOpeningAndThenTheCards() {
        let stage = stage()
        stage.seedClip("one")
        stage.press("v", shift: true, command: true)
        XCTAssertEqual(stage.engine.openings.run?.opening, .keep)
        finish(stage)
        stage.pump(until: { stage.engine.grammarState == .paste(searching: false) })
        XCTAssertEqual(stage.engine.grammarState, .paste(searching: false))
        stage.press("escape")
    }

    func testKeepOpenedOverTheDraftSkipsItsOpening() {
        let stage = stage()
        stage.seedClip("one")
        stage.lode(".")
        stage.pump(until: { stage.draft.isOpen })
        stage.press("v", shift: true, command: true)
        XCTAssertFalse(stage.engine.openingUp, "the draft is on the screen")
    }

    func testKeysPostedByAnAppNeverMeetAnOpening() {
        let stage = stage()
        stage.hold(posted: true)
        stage.press("`", posted: true)
        stage.release(posted: true)
        XCTAssertFalse(stage.engine.openingUp)
        stage.press("escape")
    }

    func testAnOpeningThatIsNotDueNeverShows() {
        let stage = stage()
        stage.engine.openingDue = { _ in false }
        stage.lode("`")
        XCTAssertFalse(stage.engine.openingUp)
        stage.press("escape")
    }

    func testStarQuestionMarkStillShowsEveryKeyOutsideADoor() {
        let stage = stage()
        stage.hold()
        stage.press("/", shift: true)
        stage.release()
        XCTAssertFalse(stage.engine.openingUp, "the question mark is not Select")
        XCTAssertTrue(stage.engine.cheatVisible)
        stage.press("escape")
    }

    func testHoldingStarShowsTheMapAndLettingGoTakesItDown() {
        let stage = stage()
        stage.hold()
        stage.clock.advance(by: 1)
        XCTAssertTrue(stage.engine.isPeeking)
        XCTAssertEqual(stage.hud.owner, .guide)
        stage.release()
        XCTAssertEqual(stage.hud.owner, SurfaceOwner.none)
    }

    func testTheMapLeavesOutWhatIsTurnedOff() {
        let names = StarMap.names(disabled: ["`", ";"], editor: false)
        XCTAssertNil(names["`"])
        XCTAssertNil(names[";"])
        XCTAssertNil(names["tab"])
        XCTAssertEqual(names["/"], "Select")
    }

    func testTheMapNamesEveryAppAndTheProfileItOpens() {
        func app(_ name: String) -> StarMap.App {
            StarMap.App(.app(name), icon: nil)
        }
        let work = StarMap.App(.browserProfile(BrowserProfile(browser: .brave, display: "Work")), icon: nil)
        func lines(_ apps: StarMap.App...) -> [String] {
            StarMapView.lines(apps, room: StarMapView.room(StarMapView.unit)).map(\.text)
        }
        XCTAssertEqual(lines(app("Slack")), ["Slack"])
        XCTAssertEqual(lines(app("Proton Mail")), ["Proton", "Mail"])
        XCTAssertEqual(lines(app("Microsoft Outlook")), ["Outlook"], "the maker is not what anyone calls it")
        XCTAssertEqual(lines(work), ["Brave", "Work"])
        XCTAssertEqual(lines(app("Mail"), app("Messages")), ["Mail", "Messages"])
        XCTAssertEqual(lines(app("Mail"), app("Maps"), work), ["Mail", "2 more"])
        let drawn = StarMapView(StarMap(names: [:], apps: ["w": [work], "m": [app("Mail"), app("Messages")]])).drawn
        XCTAssertEqual(drawn, ["w": "Brave Work", "m": "Mail, Messages"])
    }

    func testNamesNarrowBeforeTheyAreCutAndNeverSpill() {
        let room = StarMapView.room(StarMapView.unit)
        func snug(_ name: String) -> Canvas.Snug {
            Canvas.snug(name, role: .heading, in: room)
        }
        XCTAssertEqual(snug("Messages"), Canvas.Snug(text: "Messages", width: .standard))
        for name in ["Calculator", "Reminders", "Photoshop", "WhatsApp", "Woodsmoke"] {
            XCTAssertEqual(snug(name).text, name, "narrower, and whole")
        }
        let cut = snug("Extraordinarily")
        XCTAssertTrue(cut.text.hasSuffix("…"))
        let font = BarTheme.Role.heading.font(night: true, width: cut.width)
        XCTAssertLessThanOrEqual((cut.text as NSString).size(withAttributes: [.font: font]).width, room)
    }
}
