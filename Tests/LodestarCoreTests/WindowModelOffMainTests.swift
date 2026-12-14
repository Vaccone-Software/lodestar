import ApplicationServices
@testable import LodestarWindows
import XCTest

final class WindowModelOffMainTests: XCTestCase {
    final class ScriptedReader: WindowAXReader, @unchecked Sendable {
        let lock = NSLock()
        var ids: [pid_t: CGWindowID] = [:]
        var delay: [pid_t: TimeInterval] = [:]
        var titles: [pid_t: String] = [:]
        var reads = 0
        var focused: [pid_t: AXUIElement] = [:]
        var frames: [pid_t: CGRect] = [:]
        var frameDelay: TimeInterval = 0
        var held = Set<pid_t>()
        var holdFrames = false
        let entered = DispatchSemaphore(value: 0)
        private let released = DispatchSemaphore(value: 0)
        private(set) var finished = Set<pid_t>()

        func release(_ count: Int = 8) {
            for _ in 0 ..< count {
                released.signal()
            }
        }

        func done(_ n: Int32) -> Bool {
            lock.withLock { finished.contains(900_000 + n) }
        }

        private func holdIfAsked(_ pid: pid_t, frames: Bool = false) {
            let asked = lock.withLock { held.contains(pid) || (frames && holdFrames) }
            guard asked else { return }
            entered.signal()
            _ = released.wait(timeout: .now() + 5)
        }

        private func pid(_ element: AXUIElement) -> pid_t {
            var pid: pid_t = 0
            AXUIElementGetPid(element, &pid)
            return pid
        }

        private func wait(_ element: AXUIElement) {
            let seconds = lock.withLock { delay[pid(element)] ?? 0 }
            if seconds > 0 {
                Thread.sleep(forTimeInterval: seconds)
            }
            holdIfAsked(pid(element))
            lock.withLock { _ = finished.insert(pid(element)) }
        }

        func windowID(of element: AXUIElement) -> CGWindowID? {
            wait(element)
            return lock.withLock { ids[pid(element)] }
        }

        func reading(of element: AXUIElement) -> WindowModel.Reading? {
            lock.withLock { reads += 1 }
            let title = lock.withLock { titles[pid(element)] ?? "" }
            return .init(title: title, frame: CGRect(x: 0, y: 0, width: 800, height: 600), isMinimized: false,
                         subrole: "AXStandardWindow")
        }

        func title(of element: AXUIElement) -> String? {
            wait(element)
            return lock.withLock { titles[pid(element)] }
        }

        func frame(of element: AXUIElement) -> CGRect? {
            let (seen, seconds) = lock.withLock {
                (frames[pid(element)] ?? CGRect(x: 10, y: 10, width: 500, height: 400), frameDelay)
            }
            if seconds > 0 {
                Thread.sleep(forTimeInterval: seconds)
            }
            holdIfAsked(pid(element), frames: true)
            return seen
        }

        var appWindows: [pid_t: [AXUIElement]] = [:]
        func windows(of pid: pid_t) -> [AXUIElement]? {
            lock.withLock { appWindows[pid] ?? [] }
        }

        func focusedWindow(of pid: pid_t) -> AXUIElement? {
            lock.withLock { focused[pid] }
        }

        var unanswering = Set<pid_t>()
        var unansweredAsks: [pid_t: Int] = [:]
        var focusAsks: [pid_t: Int] = [:]
        func focusedWindowAnswer(of pid: pid_t) -> FocusedWindowAnswer {
            let asked = lock.withLock { () -> Int in
                focusAsks[pid, default: 0] += 1
                return focusAsks[pid]!
            }
            holdIfAsked(pid)
            if lock.withLock({ unanswering.contains(pid) || asked <= (unansweredAsks[pid] ?? 0) }) {
                return .unanswered
            }
            return focusedWindow(of: pid).map { .window($0) } ?? .none
        }
    }

    private let appPid: pid_t = 424_242
    private func app(_ pid: pid_t) -> WindowModel.AppInfo {
        .init(pid: pid, name: "App \(pid)", bundleID: "test.\(pid)")
    }

    private func window(_ n: Int32) -> AXUIElement {
        AXUIElementCreateApplication(900_000 + n)
    }

    private func model(_ reader: ScriptedReader, frontmost _: pid_t? = nil) -> WindowModel {
        let model = WindowModel(reader: reader, appLookup: { [unowned self] pid in app(pid) })
        model.frontmostApp = { nil }
        return model
    }

    private func pump(until condition: () -> Bool, within seconds: TimeInterval = 3) {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition(), Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
    }

    func testRefreshingFramesLeavesMainFreeWhileAnAppIsSlow() {
        let reader = ScriptedReader()
        reader.ids[900_031] = 31
        let model = model(reader)
        model.receiveForTesting(kAXWindowCreatedNotification, element: window(31), pid: appPid)
        pump { model.window(31) != nil }
        let moved = CGRect(x: 40, y: 50, width: 600, height: 500)
        reader.lock.withLock {
            reader.frames[900_031] = moved
            reader.holdFrames = true
        }
        var done = false
        model.refreshFrames([31]) { done = true }
        XCTAssertEqual(reader.entered.wait(timeout: .now() + 3), .success)
        XCTAssertFalse(done)
        reader.release()
        pump { done && model.window(31)?.frame == moved }
        XCTAssertTrue(done)
        XCTAssertEqual(model.window(31)?.frame, moved)
    }

    func testRefreshingNoLiveWindowsCompletesAtOnce() {
        let model = model(ScriptedReader())
        var done = false
        model.refreshFrames([77]) { done = true }
        XCTAssertTrue(done)
    }

    func testRefreshingAnAppsWindowsTakesTheirTitlesAsTheyStand() {
        let reader = ScriptedReader()
        reader.ids[900_021] = 21
        reader.titles[900_021] = "New Tab - Brave"
        reader.appWindows[appPid] = [window(21)]
        let model = model(reader)
        model.receiveForTesting(kAXWindowCreatedNotification, element: window(21), pid: appPid)
        pump { model.window(21) != nil }
        XCTAssertEqual(model.window(21)?.title, "New Tab - Brave")

        reader.titles[900_021] = "Inbox - Brave - Xonar"
        var done = false
        model.refreshWindows(pids: [appPid]) { done = true }
        pump { done }
        XCTAssertEqual(model.window(21)?.title, "Inbox - Brave - Xonar", "the title as it stands now")
    }

    func testRefreshingFindsAWindowNeverTracked() {
        let reader = ScriptedReader()
        reader.ids[900_022] = 22
        reader.titles[900_022] = "Docs - Brave - Default"
        reader.appWindows[appPid] = [window(22)]
        let model = model(reader)
        var done = false
        model.refreshWindows(pids: [appPid]) { done = true }
        pump { done }
        XCTAssertEqual(model.window(22)?.title, "Docs - Brave - Default")
    }

    func testANewWindowFromAHungAppNeverHoldsTheMainThread() {
        let reader = ScriptedReader()
        reader.ids[900_001] = 11
        reader.held = [900_001]
        let model = model(reader)
        var created: [CGWindowID] = []
        model.onCreated = { created.append($0) }
        model.receiveForTesting(kAXWindowCreatedNotification, element: window(1), pid: appPid)
        XCTAssertFalse(reader.done(1), "the notification came back while the hung read was still out")
        XCTAssertNil(model.window(11), "not known until the reading lands")
        reader.release()
        pump { model.window(11) != nil }
        XCTAssertEqual(model.window(11)?.appName, "App \(appPid)")
        XCTAssertEqual(created, [11], "announced once, when it is known")
    }

    func testAWindowDestroyedWhileBeingReadNeverArrives() {
        let reader = ScriptedReader()
        reader.ids[900_002] = 12
        reader.delay[900_002] = 0.3
        let model = model(reader)
        var created: [CGWindowID] = []
        model.onCreated = { created.append($0) }
        model.receiveForTesting(kAXWindowCreatedNotification, element: window(2), pid: appPid)
        model.receiveForTesting(kAXUIElementDestroyedNotification, element: window(2), pid: appPid)
        var barrier = false
        model.refreshWindows(pids: [appPid]) { barrier = true }
        pump(until: { barrier })
        XCTAssertTrue(barrier)
        XCTAssertTrue(reader.done(2), "the read finished")
        XCTAssertNil(model.window(12))
        XCTAssertTrue(created.isEmpty, "a popup that closed before it was read is never announced")
    }

    func testAHungAppDoesNotDelayAnotherAppsWindows() {
        let reader = ScriptedReader()
        reader.ids[900_003] = 13
        reader.delay[900_003] = 2.0
        reader.ids[900_004] = 14
        let model = model(reader)
        model.receiveForTesting(kAXWindowCreatedNotification, element: window(3), pid: 1001)
        model.receiveForTesting(kAXWindowCreatedNotification, element: window(4), pid: 1002)
        pump(until: { model.window(14) != nil }, within: 1)
        XCTAssertNotNil(model.window(14), "the quick app's window is known")
        XCTAssertNil(model.window(13), "while the hung app's is still being read")
    }

    func testAFocusChangeTakesEffectWhenTheReadingLands() {
        let reader = ScriptedReader()
        reader.ids[900_005] = 15
        reader.delay[900_005] = 0.2
        let model = model(reader)
        model.frontmostApp = { nil }
        var focused: [CGWindowID] = []
        model.onFocus = { focused.append($0) }
        model.receiveForTesting(kAXFocusedWindowChangedNotification, element: window(5), pid: appPid)
        pump { model.window(15) != nil }
        XCTAssertTrue(focused.isEmpty)
        XCTAssertNil(model.focusedID)
    }

    func testATitleChangeIsReadOffMainAndAnnounced() {
        let reader = ScriptedReader()
        reader.ids[900_006] = 16
        reader.titles[900_006] = "Draft"
        let model = model(reader)
        model.receiveForTesting(kAXWindowCreatedNotification, element: window(6), pid: appPid)
        pump { model.window(16) != nil }
        XCTAssertEqual(model.window(16)?.title, "Draft")
        reader.lock.withLock {
            reader.titles[900_006] = "Final"
            reader.held = [900_006]
        }
        var changed: [CGWindowID] = []
        model.onTitleChanged = { changed.append($0) }
        model.receiveForTesting(kAXTitleChangedNotification, element: window(6), pid: appPid)
        XCTAssertTrue(changed.isEmpty, "the title is not read on main: the read is still held")
        reader.release()
        pump { !changed.isEmpty }
        XCTAssertEqual(model.window(16)?.title, "Final")
        XCTAssertEqual(changed, [16])
    }

    func testFocusEndsWhereTheHandEnded() {
        let reader = ScriptedReader()
        let me = appPid
        reader.ids[900_010] = 20
        reader.ids[900_011] = 21
        let model = model(reader)
        model.frontmostPid = { me }
        model.receiveForTesting(kAXWindowCreatedNotification, element: window(10), pid: me)
        pump { model.window(20) != nil }
        reader.lock.withLock { reader.delay[900_011] = 0.3 }
        model.receiveForTesting(kAXFocusedWindowChangedNotification, element: window(11), pid: me)
        model.receiveForTesting(kAXFocusedWindowChangedNotification, element: window(10), pid: me)
        pump(until: { model.window(21) != nil })
        pump(until: { false }, within: 0.2)
        XCTAssertEqual(model.focusedID, 20, "the window focused last, not the one read last")
    }

    func testAMoveDuringAFrameReadIsReadAgain() {
        let reader = ScriptedReader()
        reader.ids[900_012] = 22
        let model = model(reader)
        model.receiveForTesting(kAXWindowCreatedNotification, element: window(12), pid: appPid)
        pump { model.window(22) != nil }
        let first = CGRect(x: 100, y: 100, width: 600, height: 400)
        let last = CGRect(x: 300, y: 200, width: 600, height: 400)
        reader.lock.withLock {
            reader.frames[900_012] = first
            reader.holdFrames = true
        }
        model.receiveForTesting(kAXMovedNotification, element: window(12), pid: appPid)
        XCTAssertEqual(reader.entered.wait(timeout: .now() + 2), .success, "the frame read started")
        reader.lock.withLock { reader.frames[900_012] = last }
        model.receiveForTesting(kAXMovedNotification, element: window(12), pid: appPid)
        reader.lock.withLock { reader.holdFrames = false }
        reader.release()
        pump(until: { model.window(22)?.frame == last }, within: 2)
        XCTAssertEqual(model.window(22)?.frame, last, "where the window ended, not where the first read found it")
    }

    func testTwoNoticesForOneWindowReadItOnce() {
        let reader = ScriptedReader()
        reader.ids[900_007] = 17
        reader.delay[900_007] = 0.2
        let model = model(reader)
        var created = 0
        model.onCreated = { _ in created += 1 }
        model.receiveForTesting(kAXWindowCreatedNotification, element: window(7), pid: appPid)
        model.receiveForTesting(kAXFocusedWindowChangedNotification, element: window(7), pid: appPid)
        pump { model.window(17) != nil }
        pump(until: { false }, within: 0.3)
        XCTAssertEqual(created, 1)
        XCTAssertEqual(reader.lock.withLock { reader.reads }, 1, "one reading for both notices")
    }

    func testTheOldElementOfARevivedWindowCannotBuryIt() {
        let reader = ScriptedReader()
        reader.ids[900_032] = 52
        reader.ids[900_033] = 52
        let model = model(reader)
        var destroyed: [CGWindowID] = []
        model.onDestroyed = { destroyed.append($0) }
        model.receiveForTesting(kAXWindowCreatedNotification, element: window(32), pid: appPid)
        pump { model.window(52) != nil }
        reader.lock.withLock { reader.appWindows[appPid] = [window(33)] }
        var done = false
        model.refreshWindows(pids: [appPid]) { done = true }
        pump { done }
        model.receiveForTesting(kAXUIElementDestroyedNotification, element: window(32), pid: appPid)
        XCTAssertEqual(model.window(52)?.isAlive, true, "the handle the app threw away does not bury the window")
        XCTAssertTrue(destroyed.isEmpty)
        model.receiveForTesting(kAXUIElementDestroyedNotification, element: window(33), pid: appPid)
        XCTAssertEqual(model.window(52)?.isAlive, false, "the handle it holds now still does")
    }

    func testAFreshElementForABuriedWindowRevivesIt() {
        let reader = ScriptedReader()
        let me = appPid
        reader.ids[900_030] = 50
        reader.ids[900_031] = 50
        reader.titles[900_031] = "Zoom Meeting"
        let model = model(reader)
        model.frontmostPid = { me }
        var destroyed: [CGWindowID] = []
        model.onDestroyed = { destroyed.append($0) }
        model.receiveForTesting(kAXFocusedWindowChangedNotification, element: window(30), pid: me)
        pump { model.focusedID == 50 }
        let focusedAt = model.window(50)?.lastFocused
        XCTAssertNotNil(focusedAt)

        model.receiveForTesting(kAXUIElementDestroyedNotification, element: window(30), pid: me)
        XCTAssertEqual(model.window(50)?.isAlive, false, "the dead handle buries the record")
        XCTAssertEqual(destroyed, [50])

        model.receiveForTesting(kAXFocusedWindowChangedNotification, element: window(31), pid: me)
        pump { model.window(50)?.isAlive == true }
        XCTAssertEqual(model.window(50)?.isAlive, true, "revived, not ignored")
        XCTAssertEqual(model.window(50)?.title, "Zoom Meeting")
        var pid: pid_t = 0
        if let element = model.window(50)?.element {
            AXUIElementGetPid(element, &pid)
        }
        XCTAssertEqual(pid, 900_031, "the fresh element is the one held")
        XCTAssertNotNil(model.window(50)?.lastFocused, "its history kept")
        XCTAssertEqual(model.focusedID, 50, "and focused again")
        model.receiveForTesting(kAXUIElementDestroyedNotification, element: window(30), pid: me)
        XCTAssertEqual(model.window(50)?.isAlive, true)
    }
}

final class WindowModelLiveTests: XCTestCase {
    func testTheLaunchScanRunsOffMainAndFindsTheWindows() throws {
        guard ProcessInfo.processInfo.environment["LODESTAR_LIVE_MODEL"] != nil else {
            throw XCTSkip("set LODESTAR_LIVE_MODEL to scan the apps running now")
        }
        guard AXIsProcessTrusted() else { throw XCTSkip("not trusted for accessibility") }
        let model = WindowModel()
        var traces: [String] = []
        model.onTrace = { traces.append($0) }
        let started = Date()
        model.start()
        let startCost = Date().timeIntervalSince(started)
        let deadline = Date().addingTimeInterval(20)
        while !traces.contains(where: { $0.hasPrefix("seeded") }), Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        RunLoop.main.run(until: Date().addingTimeInterval(2))
        let alive = model.windows.values.filter(\.isAlive).count
        print("LIVE start()=\(Int(startCost * 1000))ms \(traces.first { $0.hasPrefix("seeded") } ?? "no seed line") alive=\(alive)")
        model.stop()
        XCTAssertLessThan(startCost, 0.5, "start returns without reading every window")
        XCTAssertGreaterThan(alive, 0, "and the windows still arrive")
    }
}
