import AppKit
import XCTest
@testable import lodestar
@testable import LodestarCore

/// The real `Actions` and layout over stand-in windows nobody can move (the
/// mover records), on the stage's display off every real one.
final class StandInActionsWorld {
    let display = Displays.DisplayInfo(id: 5_050_505, bounds: Stage.screen)
    let model: WindowModel
    let layout: LayoutController
    let parking: ParkingLot
    let actions: Actions
    let observations: ObservationStore
    let directory: URL
    /// Ghostty, Brave and Slack, in that order.
    let ids: [CGWindowID]

    init() throws {
        _ = NSApplication.shared
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("lodestar-standin-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let display = self.display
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
        // Ids the window server lists, so the liveness sweep keeps the
        // stand-ins; any ids when it lists none, since then it keeps all.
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
            isMinimized: false, isAlive: true, lastFocused: nil, deadAt: nil)
    }

    var members: [CGWindowID] { layout.members(on: display.id) }

    func close() { try? FileManager.default.removeItem(at: directory) }
}

/// A chord phrase's undo, through the real `Actions` and layout: a letter
/// joins the step of its own phrase's first letter and of no other.
final class ActionsPhraseTests: XCTestCase {
    private var world: StandInActionsWorld!
    private var actions: Actions { world.actions }
    private var ids: [CGWindowID] { world.ids }
    private var members: [CGWindowID] { world.members }

    override func setUpWithError() throws {
        try super.setUpWithError()
        world = try StandInActionsWorld()
    }

    override func tearDown() {
        world?.close()
        world = nil
        super.tearDown()
    }

    /// `lode G B` with B not there to place, lode lifted, then `lode S`:
    /// S is a phrase of its own, and one undo takes back S alone.
    func testALetterOfANewPhraseDoesNotRideAnEarlierPhrasesStep() {
        let (g, s) = (ids[0], ids[2])
        actions.summon(.app("Ghostty"), beside: false, via: .graph, phrase: .opens(1))
        XCTAssertEqual(members, [g])
        // B joins the phrase, and has no window to place yet.
        actions.summon(.app("Nowhere To Be Found"), beside: true, via: .graph, phrase: .joins(1))
        // Lode lifted; a new hold, its first letter.
        actions.summon(.app("Slack"), beside: false, via: .graph, phrase: .opens(2))
        XCTAssertEqual(members, [s])
        actions.undoLayout()
        XCTAssertEqual(members, [g], "one undo takes back S, its own phrase, and leaves G")
    }

    /// The baseline: a later letter of the same phrase rides its step.
    func testALetterJoiningItsPhraseRidesItsStep() {
        let (g, b) = (ids[0], ids[1])
        actions.summon(.app("Slack"), beside: false, via: .graph, phrase: .opens(1))
        actions.summon(.app("Ghostty"), beside: false, via: .graph, phrase: .opens(2))
        actions.summon(.app("Brave"), beside: true, via: .graph, phrase: .joins(2))
        XCTAssertEqual(members, [g, b])
        actions.undoLayout()
        XCTAssertEqual(members, [ids[2]], "one undo takes back the whole phrase")
    }

    /// A later letter whose window lands after another phrase has recorded
    /// does not fold into that phrase's step.
    func testALateLetterDoesNotRideAnotherPhrasesStep() {
        let (g, b, s) = (ids[0], ids[1], ids[2])
        actions.summon(.app("Ghostty"), beside: false, via: .graph, phrase: .opens(1))
        actions.summon(.app("Slack"), beside: false, via: .graph, phrase: .opens(2))
        // Phrase 1's second letter, its window arriving only now.
        actions.summon(.app("Brave"), beside: true, via: .graph, phrase: .joins(1))
        XCTAssertEqual(members, [s, b])
        actions.undoLayout()
        XCTAssertEqual(members, [s], "the late letter is a step of its own")
        actions.undoLayout()
        XCTAssertEqual(members, [g])
    }
}

/// Moves nothing and says every move landed.
final class RecordingMover: WindowMoving, @unchecked Sendable {
    func setFrame(_ window: WindowModel.Window, _ frame: CGRect) -> Bool { true }
    func setPosition(_ window: WindowModel.Window, _ point: CGPoint) -> Bool { true }
    func raise(_ window: WindowModel.Window) {}
}
