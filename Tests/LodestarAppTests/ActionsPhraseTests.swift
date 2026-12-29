import AppKit
@testable import lodestar
@testable import LodestarConfig
@testable import LodestarNavigator
@testable import LodestarRecords
@testable import LodestarShell
@testable import LodestarWindows
import XCTest

final class StandInActionsWorld {
    let display = Displays.DisplayInfo(id: 5_050_505, bounds: Stage.screen)
    let model: WindowModel
    let layout: LayoutController
    let parking: ParkingLot
    let actions: Actions
    let observations: ObservationStore
    let directory: URL
    let ids: [CGWindowID]

    init() throws {
        _ = NSApplication.shared
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("lodestar-standin-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let display = display
        let oracle = DisplayOracle(ordered: { [display] }, visibleFrame: { _ in display.bounds },
                                   displayContaining: { _ in display }, uuid: { _ in "standin-display" })
        model = WindowModel(watchesApps: false)
        let mover = RecordingMover()
        parking = ParkingLot(mover: mover, bounds: { [display.bounds] })
        layout = LayoutController(model: model, parking: parking, mover: mover, displays: oracle)
        layout.reconcileDisplays()
        actions = Actions(model: model, parking: parking, layout: layout, appIndex: AppIndex(),
                          store: SealedFixture.stateStore(directory.appendingPathComponent("state.json")),
                          hud: HUD())
        observations = ObservationStore(file: directory.appendingPathComponent("observations.json"),
                                        vault: SealedFixture.vault(directory),
                                        log: SealedFixture.eventLog(directory.appendingPathComponent("events.jsonl")))
        actions.observations = observations
        let listed = CGWindows.liveIDs(onScreenOnly: false).sorted()
        ids = listed.count >= 3 ? Array(listed.prefix(3)) : [71, 72, 73]
        for (index, (id, name)) in zip(ids, ["Ghostty", "Brave", "Slack"]).enumerated() {
            model.stand(window(id, name: name, pid: 990_000 + pid_t(index)))
        }
    }

    func window(_ id: CGWindowID, name: String, pid: pid_t) -> WindowModel.Window {
        WindowModel.Window(
            id: id, element: AXUIElementCreateApplication(pid), pid: pid,
            appName: name, bundleID: nil, title: name,
            frame: CGRect(x: display.bounds.minX + 40, y: display.bounds.minY + 40, width: 600, height: 400),
            isMinimized: false, isAlive: true, lastFocused: nil, deadAt: nil,
        )
    }

    var members: [CGWindowID] {
        layout.members(on: display.id)
    }

    func close() {
        try? FileManager.default.removeItem(at: directory)
    }
}

final class ActionsPhraseTests: XCTestCase {
    private var world: StandInActionsWorld!
    private var actions: Actions {
        world.actions
    }

    private var ids: [CGWindowID] {
        world.ids
    }

    private var members: [CGWindowID] {
        world.members
    }

    override func setUpWithError() throws {
        try super.setUpWithError()
        world = try StandInActionsWorld()
    }

    override func tearDown() {
        world?.close()
        world = nil
        super.tearDown()
    }

    func testALetterOfANewPhraseDoesNotRideAnEarlierPhrasesStep() {
        let (g, s) = (ids[0], ids[2])
        actions.summon(.app("Ghostty"), beside: false, via: .graph, phrase: .opens(1))
        XCTAssertEqual(members, [g])
        actions.summon(.app("Nowhere To Be Found"), beside: true, via: .graph, phrase: .joins(1))
        actions.summon(.app("Slack"), beside: false, via: .graph, phrase: .opens(2))
        XCTAssertEqual(members, [s])
        actions.undoLayout()
        XCTAssertEqual(members, [g], "one undo takes back S, its own phrase, and leaves G")
    }

    func testALetterJoiningItsPhraseRidesItsStep() {
        let (g, b) = (ids[0], ids[1])
        actions.summon(.app("Slack"), beside: false, via: .graph, phrase: .opens(1))
        actions.summon(.app("Ghostty"), beside: false, via: .graph, phrase: .opens(2))
        actions.summon(.app("Brave"), beside: true, via: .graph, phrase: .joins(2))
        XCTAssertEqual(members, [g, b])
        actions.undoLayout()
        XCTAssertEqual(members, [ids[2]], "one undo takes back the whole phrase")
    }

    func testALateLetterDoesNotRideAnotherPhrasesStep() {
        let (g, b, s) = (ids[0], ids[1], ids[2])
        actions.summon(.app("Ghostty"), beside: false, via: .graph, phrase: .opens(1))
        actions.summon(.app("Slack"), beside: false, via: .graph, phrase: .opens(2))
        actions.summon(.app("Brave"), beside: true, via: .graph, phrase: .joins(1))
        XCTAssertEqual(members, [s, b])
        actions.undoLayout()
        XCTAssertEqual(members, [s], "the late letter is a step of its own")
        actions.undoLayout()
        XCTAssertEqual(members, [g])
    }

    func testARestoredLayoutTakesEachAppsOwnWindowWhenTheNumbersHaveMoved() {
        let (g, b, s) = (ids[0], ids[1], ids[2])
        func member(_ id: CGWindowID, _ name: String) -> BreathMember {
            BreathMember(windowID: id, bundleID: nil, appName: name, title: name, frame: .zero, display: "standin-display")
        }
        actions.restoreBreath(BreathRecord(path: "a", orientation: "horizontal", members: [member(s, "Ghostty"), member(b, "Brave")]))
        XCTAssertEqual(Set(members), [g, b], "Slack has the number now, and Slack was never in the layout")
    }

    func testAWindowNumberMacOSGaveToAnotherAppIsNotTheLayoutsWindow() throws {
        let world = try StandInActionsWorld()
        defer { world.close() }
        let window = world.window(71, name: "Notes", pid: 990_050)
        func member(_ bundleID: String?, _ name: String) -> BreathMember {
            BreathMember(windowID: 71, bundleID: bundleID, appName: name, title: "Notes", frame: .zero)
        }
        XCTAssertTrue(Actions.isSameApp(window, member("com.apple.Notes", "notes")), "a name decides when an identifier is missing")
        XCTAssertFalse(Actions.isSameApp(window, member(nil, "Mail")))
        let named = WindowModel.Window(id: 71, element: window.element, pid: window.pid, appName: "Notes",
                                       bundleID: "com.apple.Notes", title: "Notes", frame: window.frame,
                                       isMinimized: false, isAlive: true, lastFocused: nil, deadAt: nil)
        XCTAssertTrue(Actions.isSameApp(named, member("com.apple.Notes", "Notizen")), "an app renamed by the language is the same app")
        XCTAssertFalse(Actions.isSameApp(named, member("com.apple.mail", "Notes")))
    }
}

final class RecordingMover: WindowMoving, @unchecked Sendable {
    func setFrame(_: WindowModel.Window, _: CGRect) -> Bool {
        true
    }

    func setPosition(_: WindowModel.Window, _: CGPoint) -> Bool {
        true
    }

    func raise(_: WindowModel.Window) {}
}
