@testable import lodestar
@testable import LodestarDraft
@testable import LodestarNavigator
@testable import LodestarShell
@testable import LodestarWindows
import Stoic
import StoicTesting
import XCTest

@MainActor final class AmbientWindowTests: XCTestCase {
    private let clock = TestClock()

    private func held<R>(_ body: () -> R) -> R {
        withAmbient({ $0.clock = clock.erased }) { body() }
    }

    private func eventually(_ what: String, file: StaticString = #filePath, line: UInt = #line,
                            _ condition: () -> Bool) async
    {
        let until = Date().addingTimeInterval(EditorRig.patience)
        while !condition(), Date() < until {
            try? await Task.sleep(for: .milliseconds(2))
        }
        XCTAssertTrue(condition(), what, file: file, line: line)
    }

    func testAnAppIsWarmedOncePerHalfMinute() async {
        let one: pid_t = 2_000_000_001, other: pid_t = 2_000_000_002
        XCTAssertTrue(held { AXWarmer.warm(one) })
        XCTAssertFalse(held { AXWarmer.warm(one) })
        await clock.advance(by: .seconds(29))
        XCTAssertFalse(held { AXWarmer.warm(one) }, "not yet")
        XCTAssertTrue(held { AXWarmer.warm(other) }, "another app's half minute is its own")
        await clock.advance(by: .seconds(1))
        XCTAssertTrue(held { AXWarmer.warm(one) })
        XCTAssertFalse(held { AXWarmer.warm(other) })
    }

    func testAnAppSkippedAsHungIsWarmedOnceItAnswers() {
        let pid = getpid()
        let hung = HungApps(ask: { _ in .cannotComplete })
        hung.heard(.cannotComplete, pid: pid)
        defer { hung.heard(.success, pid: pid) }
        XCTAssertFalse(held { AXWarmer.warm(pid, hung: hung) }, "a hung app is not asked")
        hung.heard(.success, pid: pid)
        XCTAssertTrue(held { AXWarmer.warm(pid, hung: hung) }, "so the first focus after it answers warms it")
    }

    func testTheIndexIsReadAgainOnceItIsStale() async {
        let index = AppIndex()
        held { index.refresh() }
        held { index.refreshIfStale() }
        XCTAssertFalse(index.scanning, "fresh")
        await clock.advance(by: .seconds(30))
        held { index.refreshIfStale() }
        XCTAssertFalse(index.scanning, "half a minute is not more than one")
        await clock.advance(by: .seconds(1))
        held { index.refreshIfStale() }
        XCTAssertTrue(index.scanning)
        await eventually("it is read") { !index.scanning }
        held { index.refreshIfStale() }
        XCTAssertFalse(index.scanning, "fresh again, on the clock it was asked on")
        await clock.advance(by: .seconds(31))
        held { index.refreshIfStale() }
        XCTAssertTrue(index.scanning)
        await eventually("and read again") { !index.scanning }
    }

    func testBrowserProfilesAreReadOffTheMainThreadAndAdoptedOnce() async {
        var adopted = 0
        held { BrowserProfiles.prefetch(fresh: true) { adopted += 1 } }
        XCTAssertTrue(held { BrowserProfiles.waitForPrefetch(upTo: 10) }, "the wait installs what was read")
        XCTAssertFalse(held { BrowserProfiles.waitForPrefetch(upTo: 1) }, "nothing is left to wait for")
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(adopted, 0, "the read the wait installed is not adopted again when its turn on main comes")
    }

    func testALaunchCanWaitForTheScanItStartedOffTheMainThread() {
        let index = AppIndex()
        held { index.refreshIfStale() }
        XCTAssertTrue(index.scanning)
        held { index.waitForScan(upTo: 10) }
        XCTAssertFalse(index.scanning)
        XCTAssertFalse(index.entries.isEmpty, "the scan is installed without the main queue turning")
    }

    func testARepositorysNamesAreKeptTenMinutes() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("lodestar-names-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        var answers = 0
        func answeredAtOnce() -> Bool {
            let before = answers
            held { RepoNames.index(for: root) { _ in answers += 1 } }
            return answers > before
        }
        XCTAssertFalse(answeredAtOnce(), "read off the main thread")
        await eventually("read") { answers == 1 }
        XCTAssertTrue(answeredAtOnce())
        await clock.advance(by: .seconds(599))
        XCTAssertTrue(answeredAtOnce())
        await clock.advance(by: .seconds(1))
        XCTAssertFalse(answeredAtOnce(), "ten minutes on, it is read again")
        await eventually("read again") { answers == 4 }
    }
}
