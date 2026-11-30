import ApplicationServices
import Stoic
import XCTest
@testable import LodestarCore

/// The focused window follows the app in front. When the app that came to
/// the front names no focused window (Finder over the desktop), the model
/// says it does not know, rather than keeping the window of the app before.
final class WindowFocusTests: XCTestCase {
    typealias ScriptedReader = WindowModelOffMainTests.ScriptedReader

    private let editorPid: pid_t = 515_151
    private let finderPid: pid_t = 626_262
    private func app(_ pid: pid_t) -> WindowModel.AppInfo { .init(pid: pid, name: "App \(pid)", bundleID: "test.\(pid)") }
    private func window(_ n: Int32) -> AXUIElement { AXUIElementCreateApplication(900_000 + n) }

    private func pump(until condition: () -> Bool, within seconds: TimeInterval = 3) {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition(), Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
    }

    /// The app's queue has answered everything asked of it so far, and
    /// main has taken the answers.
    private func drain(_ model: WindowModel, _ pid: pid_t) {
        var done = false
        model.refreshWindows(pids: [pid]) { done = true }
        pump { done }
        XCTAssertTrue(done)
    }

    /// A window id the window server lists, so focusing an app (which sweeps
    /// the model against the server) does not bury the stand-in as a ghost.
    /// Any id at all when the server lists none: the sweep then touches nothing.
    private var listed: CGWindowID { CGWindows.liveIDs(onScreenOnly: false).sorted().first ?? 60 }

    func testAnAppThatNamesNoFocusedWindowLeavesFocusUnknown() {
        let reader = ScriptedReader()
        let id = listed
        reader.ids[900_040] = id
        let model = WindowModel(reader: reader, appLookup: { [unowned self] pid in self.app(pid) })
        var front = editorPid
        model.frontmostPid = { front }
        model.receiveForTesting(kAXFocusedWindowChangedNotification, element: window(40), pid: editorPid)
        pump { model.focusedID == id }
        XCTAssertEqual(model.focusedID, id)

        // Finder comes to the front over the desktop: no focused window.
        front = finderPid
        model.activatedForTesting(app(finderPid))
        drain(model, finderPid)
        XCTAssertNil(model.focusedID, "the editor's window is not the focused one any more")
        XCTAssertNil(model.focusedWindow)
    }

    func testTheFocusLostIsAnnouncedOnce() {
        let reader = ScriptedReader()
        let id = listed
        reader.ids[900_041] = id
        let model = WindowModel(reader: reader, appLookup: { [unowned self] pid in self.app(pid) })
        var front = editorPid
        model.frontmostPid = { front }
        var lost = 0
        model.onFocusLost = { lost += 1 }
        model.receiveForTesting(kAXFocusedWindowChangedNotification, element: window(41), pid: editorPid)
        pump { model.focusedID == id }
        front = finderPid
        model.activatedForTesting(app(finderPid))
        drain(model, finderPid)
        XCTAssertEqual(model.focus, .unknown(pid: finderPid))
        XCTAssertEqual(lost, 1, "the outline hears that the focus left the window, once")
    }

    func testTheSameAppComingToTheFrontAgainKeepsItsWindow() {
        let reader = ScriptedReader()
        let id = listed
        reader.ids[900_042] = id
        reader.focused[editorPid] = window(42)
        let model = WindowModel(reader: reader, appLookup: { [unowned self] pid in self.app(pid) })
        model.frontmostPid = { [unowned self] in self.editorPid }
        var focused: [CGWindowID] = []
        model.onFocus = { focused.append($0) }
        model.receiveForTesting(kAXFocusedWindowChangedNotification, element: window(42), pid: editorPid)
        pump { model.focusedID == id }
        model.activatedForTesting(app(editorPid))
        XCTAssertEqual(model.focusedID, id, "no gap while the app is asked again")
        drain(model, editorPid)
        XCTAssertEqual(model.focusedID, id)
        XCTAssertEqual(focused, [id], "announced once")
    }

    /// The app in front, asked again, now names no window (its window was
    /// minimized, say): the focus is not known, though the app is the same.
    func testTheAppInFrontNamingNoWindowAnyMoreLeavesFocusUnknown() {
        let reader = ScriptedReader()
        let id = listed
        reader.ids[900_043] = id
        let model = WindowModel(reader: reader, appLookup: { [unowned self] pid in self.app(pid) })
        model.frontmostPid = { [unowned self] in self.editorPid }
        model.receiveForTesting(kAXFocusedWindowChangedNotification, element: window(43), pid: editorPid)
        pump { model.focusedID == id }
        model.activatedForTesting(app(editorPid))
        drain(model, editorPid)
        XCTAssertEqual(model.focus, .unknown(pid: editorPid))
    }

    // MARK: - The machine

    typealias Focus = WindowModel.Focus
    private static let pids: [pid_t] = [1, 2]
    private static let ids: [CGWindowID] = [10, 20]
    private static var events: [Focus.Event] {
        pids.flatMap { pid in [Focus.Event.activated(pid), .namesNone(pid)] }
            + ids.flatMap { id in pids.map { Focus.Event.focused(id, pid: $0) } + [.buried(id)] }
    }

    func testTheFocusGraph() {
        let graph = StateGraph.explore(from: Focus.unknown(pid: nil), events: Self.events,
                                       transition: Focus.transition)
        XCTAssertTrue(graph.isComplete)
        XCTAssertEqual(graph.invalid.count, 0)
        let declared: [Focus] = Self.pids.map { Focus.unknown(pid: $0) }
            + Self.ids.flatMap { id in Self.pids.map { Focus.known(id, pid: $0) } }
        XCTAssertEqual(graph.unreachable(of: declared), [])
        // Before anything is heard is the one state never returned to, and
        // it is still left: no state is a dead end.
        XCTAssertEqual(graph.deadEnds, [])
        XCTAssertEqual(Set(graph.states), Set(declared + [.unknown(pid: nil)]))
    }

    /// A seeded walk of what the workspace and the apps say, in any order.
    /// The model sends `focused` and `namesNone` only for the app in front
    /// (it checks before it sends), and the walk does the same. After every
    /// step: a known window is always the front app's, and a window that
    /// died is never the focused one.
    func testTheFocusIsNeverAnotherAppsWindow() {
        for seed: UInt64 in [1, 7, 42, 2026] {
            var rng = SeededLCG(seed)
            var focus = Focus.unknown(pid: nil)
            var front: pid_t?
            var dead = Set<CGWindowID>()
            for step in 0..<4000 {
                let pid = Self.pids[rng.next(Self.pids.count)]
                let id = Self.ids[rng.next(Self.ids.count)]
                let event: Focus.Event
                switch rng.next(4) {
                case 0: event = .activated(pid); front = pid
                case 1: event = .focused(id, pid: front ?? pid); front = front ?? pid; dead.remove(id)
                case 2: event = .namesNone(front ?? pid); front = front ?? pid
                default: event = .buried(id); dead.insert(id)
                }
                if case .to(let next, _) = Focus.transition(from: focus, on: event) { focus = next }
                if case .known(let known, let owner) = focus {
                    XCTAssertEqual(owner, front, "seed \(seed) step \(step): another app's window")
                    XCTAssertFalse(dead.contains(known), "seed \(seed) step \(step): a dead window focused")
                }
                if case .namesNone(let p) = event { XCTAssertEqual(focus, .unknown(pid: p)) }
            }
        }
    }
}

/// A small fixed-seed generator for the walks: the same steps every run.
struct SeededLCG {
    private var state: UInt64
    init(_ seed: UInt64) { state = seed &* 6364136223846793005 &+ 1442695040888963407 }
    mutating func next(_ bound: Int) -> Int {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Int((state >> 33) % UInt64(bound))
    }
}
