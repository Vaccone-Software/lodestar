import ApplicationServices
@testable import LodestarWindows
import Stoic
import XCTest

final class WindowFocusTests: XCTestCase {
    typealias ScriptedReader = WindowModelOffMainTests.ScriptedReader

    private let editorPid: pid_t = 515_151
    private let finderPid: pid_t = 626_262
    private func app(_ pid: pid_t) -> WindowModel.AppInfo {
        .init(pid: pid, name: "App \(pid)", bundleID: "test.\(pid)")
    }

    private func window(_ n: Int32) -> AXUIElement {
        AXUIElementCreateApplication(900_000 + n)
    }

    private func pump(until condition: () -> Bool, within seconds: TimeInterval = 3) {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition(), Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
    }

    private func drain(_ model: WindowModel, _ pid: pid_t) {
        var done = false
        model.refreshWindows(pids: [pid]) { done = true }
        pump { done }
        XCTAssertTrue(done)
    }

    private var listed: CGWindowID {
        CGWindows.liveIDs(onScreenOnly: false).sorted().first ?? 60
    }

    func testAnAppThatNamesNoFocusedWindowLeavesFocusUnknown() {
        let reader = ScriptedReader()
        let id = listed
        reader.ids[900_040] = id
        let model = WindowModel(reader: reader, appLookup: { [unowned self] pid in app(pid) })
        var front = editorPid
        model.frontmostPid = { front }
        model.receiveForTesting(kAXFocusedWindowChangedNotification, element: window(40), pid: editorPid)
        pump { model.focusedID == id }
        XCTAssertEqual(model.focusedID, id)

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
        let model = WindowModel(reader: reader, appLookup: { [unowned self] pid in app(pid) })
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
        let model = WindowModel(reader: reader, appLookup: { [unowned self] pid in app(pid) })
        model.frontmostPid = { [unowned self] in editorPid }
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

    func testTheAppInFrontNamingNoWindowAnyMoreLeavesFocusUnknown() {
        let reader = ScriptedReader()
        let id = listed
        reader.ids[900_043] = id
        let model = WindowModel(reader: reader, appLookup: { [unowned self] pid in app(pid) })
        model.frontmostPid = { [unowned self] in editorPid }
        model.receiveForTesting(kAXFocusedWindowChangedNotification, element: window(43), pid: editorPid)
        pump { model.focusedID == id }
        model.activatedForTesting(app(editorPid))
        drain(model, editorPid)
        XCTAssertEqual(model.focus, .unknown(pid: editorPid))
    }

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
        XCTAssertEqual(graph.deadEnds, [])
        XCTAssertEqual(Set(graph.states), Set(declared + [.unknown(pid: nil)]))
    }

    func testTheFocusIsNeverAnotherAppsWindow() {
        for seed: UInt64 in [1, 7, 42, 2026] {
            var rng = SeededLCG(seed)
            var focus = Focus.unknown(pid: nil)
            var front: pid_t?
            var dead = Set<CGWindowID>()
            var refused = 0
            for step in 0 ..< 4000 {
                let pid = Self.pids[rng.next(Self.pids.count)]
                let id = Self.ids[rng.next(Self.ids.count)]
                let event: Focus.Event = switch rng.next(4) {
                case 0: .activated(pid)
                case 1: .focused(id, pid: pid)
                case 2: .namesNone(pid)
                default: .buried(id)
                }
                guard Focus.admits(event, front: front) else { refused += 1; continue }
                switch event {
                case let .activated(p): front = p
                case let .focused(i, _): dead.remove(i)
                case let .buried(i): dead.insert(i)
                case .namesNone: break
                }
                if case let .to(next, _) = Focus.transition(from: focus, on: event) {
                    focus = next
                }
                if case let .known(known, owner) = focus {
                    XCTAssertEqual(owner, front, "seed \(seed) step \(step): another app's window")
                    XCTAssertFalse(dead.contains(known), "seed \(seed) step \(step): a dead window focused")
                }
                if case let .namesNone(p) = event {
                    XCTAssertEqual(focus, .unknown(pid: p))
                }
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

    func testAnotherAppInFrontMakesFocusUnknownBeforeItAnswers() {
        let reader = ScriptedReader()
        let id = listed
        reader.ids[900_044] = id
        let model = WindowModel(reader: reader, appLookup: { [unowned self] pid in app(pid) })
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

    func testABackgroundAppsNoticeDoesNotDropTheFrontAppsAnswer() {
        let reader = ScriptedReader()
        let id = listed
        reader.ids[900_046] = id
        reader.ids[900_047] = id + 1
        reader.focused[finderPid] = window(46)
        let model = WindowModel(reader: reader, appLookup: { [unowned self] pid in app(pid) })
        model.frontmostPid = { [unowned self] in finderPid }
        reader.lock.withLock { reader.held = [finderPid] }
        model.activatedForTesting(app(finderPid))
        XCTAssertEqual(reader.entered.wait(timeout: .now() + 2), .success, "Finder is being asked")
        model.receiveForTesting(kAXFocusedWindowChangedNotification, element: window(47), pid: editorPid)
        reader.release()
        drain(model, finderPid)
        pump { model.focusedID == id }
        XCTAssertEqual(model.focus, .known(id, pid: finderPid), "the editor's notice in the background changes nothing in front")
    }

    func testTheSameAppToTheFrontKeepsItsWindowWhileItIsAsked() {
        let reader = ScriptedReader()
        let id = listed
        reader.ids[900_045] = id
        reader.focused[editorPid] = window(45)
        let model = WindowModel(reader: reader, appLookup: { [unowned self] pid in app(pid) })
        model.frontmostPid = { [unowned self] in editorPid }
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

    func testAnAppThatDoesNotAnswerKeepsItsWindow() {
        let reader = ScriptedReader()
        let id = listed
        reader.ids[900_046] = id
        let model = WindowModel(reader: reader, appLookup: { [unowned self] pid in app(pid) })
        model.frontmostPid = { [unowned self] in editorPid }
        model.receiveForTesting(kAXFocusedWindowChangedNotification, element: window(46), pid: editorPid)
        pump { model.focusedID == id }
        reader.lock.withLock { reader.unanswering = [editorPid] }
        model.activatedForTesting(app(editorPid))
        drain(model, editorPid)
        XCTAssertEqual(model.focus, .known(id, pid: editorPid), "no answer is not an answer of none")
    }

    func testAnotherAppThatDoesNotAnswerIsLeftUnknownUntilItSpeaks() {
        let reader = ScriptedReader()
        let id = listed
        reader.ids[900_047] = id
        let model = WindowModel(reader: reader, appLookup: { [unowned self] pid in app(pid) })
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

    func testAnAppThatDidNotAnswerIsAskedOnceMore() {
        let reader = ScriptedReader()
        let id = listed
        reader.ids[900_049] = id
        let model = WindowModel(reader: reader, appLookup: { [unowned self] pid in app(pid) })
        model.reaskDelay = .milliseconds(100)
        let front = finderPid
        model.frontmostPid = { front }
        reader.unansweredAsks[finderPid] = 1
        reader.focused[finderPid] = window(49)
        model.activatedForTesting(app(finderPid))
        XCTAssertEqual(model.focus, .unknown(pid: finderPid))
        pump { model.focusedID == id }
        XCTAssertEqual(model.focus, .known(id, pid: finderPid), "the second answer is taken")
        XCTAssertEqual(reader.lock.withLock { reader.focusAsks[finderPid] }, 2)
    }

    func testAnAppIsAskedAgainOnlyOnce() {
        let reader = ScriptedReader()
        let model = WindowModel(reader: reader, appLookup: { [unowned self] pid in app(pid) })
        model.reaskDelay = .milliseconds(50)
        let front = finderPid
        model.frontmostPid = { front }
        reader.lock.withLock { reader.unanswering = [finderPid] }
        model.activatedForTesting(app(finderPid))
        pump(until: { false }, within: 0.6)
        drain(model, finderPid)
        XCTAssertEqual(reader.lock.withLock { reader.focusAsks[finderPid] }, 2)
    }

    func testNoSecondAskOnceFocusHasMovedOn() {
        let reader = ScriptedReader()
        let id = listed
        reader.ids[900_050] = id
        let model = WindowModel(reader: reader, appLookup: { [unowned self] pid in app(pid) })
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

    func testNoSecondAskOnceTheAppIsNoLongerInFront() {
        let reader = ScriptedReader()
        let model = WindowModel(reader: reader, appLookup: { [unowned self] pid in app(pid) })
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

    func testOnlyTheAppsOwnWordIsNone() {
        func none(_ answer: FocusedWindowAnswer) -> Bool {
            if case .none = answer {
                return true
            }; return false
        }
        func unanswered(_ answer: FocusedWindowAnswer) -> Bool {
            if case .unanswered = answer {
                return true
            }; return false
        }
        XCTAssertTrue(none(LiveWindowAXReader.answer(.noValue, nil)))
        XCTAssertTrue(none(LiveWindowAXReader.answer(.attributeUnsupported, nil)))
        XCTAssertTrue(none(LiveWindowAXReader.answer(.success, nil)))
        for error: AXError in [.cannotComplete, .failure, .invalidUIElement, .apiDisabled, .notImplemented] {
            XCTAssertTrue(unanswered(LiveWindowAXReader.answer(error, nil)), "\(error.rawValue) is no answer")
        }
        let element = window(48)
        if case let .window(named) = LiveWindowAXReader.answer(.success, element) {
            XCTAssertTrue(CFEqual(named, element))
        } else {
            XCTFail("a window")
        }
    }
}

struct SeededLCG {
    private var state: UInt64
    init(_ seed: UInt64) {
        state = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
    }

    mutating func next(_ bound: Int) -> Int {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Int((state >> 33) % UInt64(bound))
    }
}
