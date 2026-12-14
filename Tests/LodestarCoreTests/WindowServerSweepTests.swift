import ApplicationServices
@testable import LodestarWindows
import Stoic
import StoicTesting
import XCTest

final class WindowServerSweepTests: XCTestCase {
    typealias ScriptedReader = WindowModelOffMainTests.ScriptedReader

    private let pid: pid_t = 717_171
    private let clock = TestClock()

    private func held<R>(_ body: () -> R) -> R {
        withAmbient({ $0.clock = clock.erased }) { body() }
    }

    private func pump(until condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(3)
        while !condition(), Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
    }

    func testTheWindowServerIsListedOncePerFreshnessAndANewWindowIsNotBuriedByAnOldList() async {
        let reader = ScriptedReader()
        let id: CGWindowID = 4242
        reader.ids[900_070] = id
        let model = WindowModel(reader: reader, appLookup: { [pid] in
            .init(pid: $0 == pid ? pid : $0, name: "App", bundleID: "test.sweep")
        })
        model.frontmostPid = { [pid] in pid }
        var listing: Set<CGWindowID> = [1]
        var lists = 0
        model.listWindowServerIDs = {
            lists += 1
            return listing
        }
        held { model.sweepAgainstWindowServer() }
        XCTAssertEqual(lists, 1)

        listing = [1, id]
        model.receiveForTesting(kAXFocusedWindowChangedNotification,
                                element: AXUIElementCreateApplication(900_070), pid: pid)
        pump { model.focusedID == id }
        XCTAssertEqual(model.focusedID, id)
        held { model.sweepAgainstWindowServer() }
        XCTAssertEqual(model.windows[id]?.isAlive, true, "a list older than the window is checked again before it buries")
        XCTAssertEqual(lists, 2)
        held { model.sweepAgainstWindowServer() }
        XCTAssertEqual(lists, 2, "a fresh list is reused")

        await clock.advance(by: WindowModel.windowServerFreshness)
        listing = [1]
        held { model.sweepAgainstWindowServer() }
        XCTAssertEqual(lists, 3, "a stale one is not")
        XCTAssertEqual(model.windows[id]?.isAlive, false)
    }
}
