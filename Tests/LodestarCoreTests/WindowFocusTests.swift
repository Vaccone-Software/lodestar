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
        // graph: Focus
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

    /// A seeded walk of what the workspace and the apps say, in any order:
    /// focus notices and answers come from any app, in front or not, and
    /// go through the model's own `admits` guard as they do in the model.
    /// After every step: a known window is always the front app's, and a
    /// window that died is never the focused one.
    func testTheFocusIsNeverAnotherAppsWindow() {
        for seed: UInt64 in [1, 7, 42, 2026] {
            var rng = SeededLCG(seed)
            var focus = Focus.unknown(pid: nil)
            var front: pid_t?
            var dead = Set<CGWindowID>()
            var refused = 0
            for step in 0..<4000 {
                let pid = Self.pids[rng.next(Self.pids.count)]
                let id = Self.ids[rng.next(Self.ids.count)]
                let event: Focus.Event
                switch rng.next(4) {
                case 0: event = .activated(pid)
                case 1: event = .focused(id, pid: pid)
                case 2: event = .namesNone(pid)
                default: event = .buried(id)
                }
                guard Focus.admits(event, front: front) else { refused += 1; continue }
                switch event {
                case .activated(let p): front = p
                case .focused(let i, _): dead.remove(i)
                case .buried(let i): dead.insert(i)
                case .namesNone: break
                }
                if case .to(let next, _) = Focus.transition(from: focus, on: event) { focus = next }
                if case .known(let known, let owner) = focus {
                    XCTAssertEqual(owner, front, "seed \(seed) step \(step): another app's window")
                    XCTAssertFalse(dead.contains(known), "seed \(seed) step \(step): a dead window focused")
                }
                if case .namesNone(let p) = event { XCTAssertEqual(focus, .unknown(pid: p)) }
            }
            XCTAssertGreaterThan(refused, 100, "seed \(seed): background apps spoke and were not taken")
        }
    }

    func testABackgroundAppsWordIsNotTaken() {
        XCTAssertFalse(Focus.admits(.focused(10, pid: 2), front: 1))
        XCTAssertFalse(Focus.admits(.namesNone(2), front: 1))
        XCTAssertFalse(Focus.admits(.focused(10, pid: 2), front: nil))
        XCTAssertTrue(Focus.admits(.focused(10, pid: 1), front: 1))
        XCTAssertTrue(Focus.admits(.activated(2), front: 1))
    }

    // MARK: - Before the app answers, and when it does not

    /// Another app comes to the front: the focus is unknown at once, and the
    /// outline hears it, before that app has said anything.
    func testAnotherAppInFrontMakesFocusUnknownBeforeItAnswers() {
        let reader = ScriptedReader()
        let id = listed
        reader.ids[900_044] = id
        let model = WindowModel(reader: reader, appLookup: { [unowned self] pid in self.app(pid) })
        var front = editorPid
        model.frontmostPid = { front }
        var lost = 0
        model.onFocusLost = { lost += 1 }
        model.receiveForTesting(kAXFocusedWindowChangedNotification, element: window(44), pid: editorPid)
        pump { model.focusedID == id }
        reader.lock.withLock { reader.held = [finderPid] }
        front = finderPid
        model.activatedForTesting(app(finderPid))
        XCTAssertEqual(reader.entered.wait(timeout: .now() + 2), .success, "Finder is being asked")
        XCTAssertEqual(model.focus, .unknown(pid: finderPid), "unknown before Finder answers")
        XCTAssertEqual(lost, 1)
        reader.release()
        drain(model, finderPid)
        XCTAssertEqual(model.focus, .unknown(pid: finderPid))
        XCTAssertEqual(lost, 1, "said once")
    }

    /// The same app to the front again: its window stays focused while the
    /// app is asked, and after.
    func testTheSameAppToTheFrontKeepsItsWindowWhileItIsAsked() {
        let reader = ScriptedReader()
        let id = listed
        reader.ids[900_045] = id
        reader.focused[editorPid] = window(45)
        let model = WindowModel(reader: reader, appLookup: { [unowned self] pid in self.app(pid) })
        model.frontmostPid = { [unowned self] in self.editorPid }
        var lost = 0
        model.onFocusLost = { lost += 1 }
        model.receiveForTesting(kAXFocusedWindowChangedNotification, element: window(45), pid: editorPid)
        pump { model.focusedID == id }
        reader.lock.withLock { reader.held = [editorPid] }
        model.activatedForTesting(app(editorPid))
        XCTAssertEqual(reader.entered.wait(timeout: .now() + 2), .success)
        XCTAssertEqual(model.focus, .known(id, pid: editorPid), "no gap while the app is asked")
        reader.release()
        drain(model, editorPid)
        XCTAssertEqual(model.focus, .known(id, pid: editorPid))
        XCTAssertEqual(lost, 0)
    }

    /// An app that does not answer (busy, a cold tree, a timeout) has said
    /// nothing about its windows: its window stays focused.
    func testAnAppThatDoesNotAnswerKeepsItsWindow() {
        let reader = ScriptedReader()
        let id = listed
        reader.ids[900_046] = id
        let model = WindowModel(reader: reader, appLookup: { [unowned self] pid in self.app(pid) })
        model.frontmostPid = { [unowned self] in self.editorPid }
        model.receiveForTesting(kAXFocusedWindowChangedNotification, element: window(46), pid: editorPid)
        pump { model.focusedID == id }
        reader.lock.withLock { reader.unanswering = [editorPid] }
        model.activatedForTesting(app(editorPid))
        drain(model, editorPid)
        XCTAssertEqual(model.focus, .known(id, pid: editorPid), "no answer is not an answer of none")
    }

    /// Another app that does not answer is not known to have no window:
    /// its focus is unknown, as at activation, and a notice from it later
    /// is taken.
    func testAnotherAppThatDoesNotAnswerIsLeftUnknownUntilItSpeaks() {
        let reader = ScriptedReader()
        let id = listed
        reader.ids[900_047] = id
        let model = WindowModel(reader: reader, appLookup: { [unowned self] pid in self.app(pid) })
        let front = finderPid
        model.frontmostPid = { front }
        reader.lock.withLock { reader.unanswering = [finderPid] }
        model.activatedForTesting(app(finderPid))
        drain(model, finderPid)
        XCTAssertEqual(model.focus, .unknown(pid: finderPid))
        model.receiveForTesting(kAXFocusedWindowChangedNotification, element: window(47), pid: finderPid)
        pump { model.focusedID == id }
        XCTAssertEqual(model.focus, .known(id, pid: finderPid))
    }

    /// An app that did not answer (a cold browser tree) is asked once more
    /// a moment later, and its answer then is taken.
    func testAnAppThatDidNotAnswerIsAskedOnceMore() {
        let reader = ScriptedReader()
        let id = listed
        reader.ids[900_049] = id
        let model = WindowModel(reader: reader, appLookup: { [unowned self] pid in self.app(pid) })
        model.reaskDelay = .milliseconds(100)
        let front = finderPid
        model.frontmostPid = { front }
        // No answer the first time, its window the second.
        reader.unansweredAsks[finderPid] = 1
        reader.focused[finderPid] = window(49)
        model.activatedForTesting(app(finderPid))
        XCTAssertEqual(model.focus, .unknown(pid: finderPid))
        pump { model.focusedID == id }
        XCTAssertEqual(model.focus, .known(id, pid: finderPid), "the second answer is taken")
        XCTAssertEqual(reader.lock.withLock { reader.focusAsks[finderPid] }, 2)
    }

    /// Asked once more and no more: an app that never answers is not asked
    /// in a loop.
    func testAnAppIsAskedAgainOnlyOnce() {
        let reader = ScriptedReader()
        let model = WindowModel(reader: reader, appLookup: { [unowned self] pid in self.app(pid) })
        model.reaskDelay = .milliseconds(50)
        let front = finderPid
        model.frontmostPid = { front }
        reader.lock.withLock { reader.unanswering = [finderPid] }
        model.activatedForTesting(app(finderPid))
        pump(until: { false }, within: 0.6)
        drain(model, finderPid)
        XCTAssertEqual(reader.lock.withLock { reader.focusAsks[finderPid] }, 2)
    }

    /// A later word on focus meanwhile (the app's own focus notice) and the
    /// question is not asked again.
    func testNoSecondAskOnceFocusHasMovedOn() {
        let reader = ScriptedReader()
        let id = listed
        reader.ids[900_050] = id
        let model = WindowModel(reader: reader, appLookup: { [unowned self] pid in self.app(pid) })
        model.reaskDelay = .milliseconds(150)
        let front = finderPid
        model.frontmostPid = { front }
        reader.lock.withLock { reader.unanswering = [finderPid] }
        model.activatedForTesting(app(finderPid))
        drain(model, finderPid)
        model.receiveForTesting(kAXFocusedWindowChangedNotification, element: window(50), pid: finderPid)
        pump { model.focusedID == id }
        pump(until: { false }, within: 0.4)
        drain(model, finderPid)
        XCTAssertEqual(reader.lock.withLock { reader.focusAsks[finderPid] }, 1)
        XCTAssertEqual(model.focus, .known(id, pid: finderPid))
    }

    /// The app is no longer in front when the moment comes: not asked again.
    func testNoSecondAskOnceTheAppIsNoLongerInFront() {
        let reader = ScriptedReader()
        let model = WindowModel(reader: reader, appLookup: { [unowned self] pid in self.app(pid) })
        model.reaskDelay = .milliseconds(150)
        var front = finderPid
        model.frontmostPid = { front }
        reader.lock.withLock { reader.unanswering = [finderPid] }
        model.activatedForTesting(app(finderPid))
        drain(model, finderPid)
        front = editorPid
        pump(until: { false }, within: 0.4)
        drain(model, finderPid)
        XCTAssertEqual(reader.lock.withLock { reader.focusAsks[finderPid] }, 1)
    }

    /// The live reader's reading of accessibility's answer: only the app's
    /// own "no value" or "no such attribute" is none.
    func testOnlyTheAppsOwnWordIsNone() {
        func none(_ answer: FocusedWindowAnswer) -> Bool { if case .none = answer { return true }; return false }
        func unanswered(_ answer: FocusedWindowAnswer) -> Bool {
            if case .unanswered = answer { return true }; return false
        }
        XCTAssertTrue(none(LiveWindowAXReader.answer(.noValue, nil)))
        XCTAssertTrue(none(LiveWindowAXReader.answer(.attributeUnsupported, nil)))
        XCTAssertTrue(none(LiveWindowAXReader.answer(.success, nil)))
        for error: AXError in [.cannotComplete, .failure, .invalidUIElement, .apiDisabled, .notImplemented] {
            XCTAssertTrue(unanswered(LiveWindowAXReader.answer(error, nil)), "\(error.rawValue) is no answer")
        }
        let element = window(48)
        if case .window(let named) = LiveWindowAXReader.answer(.success, element) {
            XCTAssertTrue(CFEqual(named, element))
        } else {
            XCTFail("a window")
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
