import Foundation
@testable import LodestarConfig
import Stoic
import StoicJSON
import StoicSettings
import StoicTesting
import XCTest

final class ConfigWatcherTests: XCTestCase {
    private var directory: URL!
    private var file: URL!
    private var watcher: ConfigWatcher?
    private var arrivals = 0

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("lodestar-configwatch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        file = directory.appendingPathComponent("lodestar.json")
        arrivals = 0
    }

    override func tearDown() {
        watcher?.stop()
        watcher = nil
        try? FileManager.default.removeItem(at: directory)
    }

    private func start(debounce: Duration = .milliseconds(40), clock: TestClock? = nil,
                       _ arrived: @escaping () -> Void = {}) throws -> ConfigStore.Store
    {
        let store = try ConfigStore.store(at: file)
        let watcher = ConfigWatcher(store: store, debounce: debounce) { [unowned self] in
            arrivals += 1
            let problem = store.fileProblem
            self.watcher?.didApply(ConfigStore.Snapshot(value: store.value, problem: problem))
            arrived()
        }
        if let clock {
            try withAmbient({ $0.clock = clock.erased }) { try watcher.start() }
        } else {
            try watcher.start()
        }
        self.watcher = watcher
        return store
    }

    private func advance(_ clock: TestClock, by step: Duration = .milliseconds(200), until what: String,
                         seconds: Double = 5, _ condition: () -> Bool)
    {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition(), Date() < deadline {
            Task { await clock.advance(by: step) }
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
        XCTAssertTrue(condition(), "timed out waiting for \(what)")
    }

    private func wait(_ what: String, seconds: Double = 5, until condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition(), Date() < deadline {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
        XCTAssertTrue(condition(), "timed out waiting for \(what)")
    }

    private func settle(_ seconds: Double = 0.5) {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
    }

    private func save(_ text: String) throws {
        try text.write(to: file, atomically: true, encoding: .utf8)
    }

    private func json(_ speed: Int) -> String {
        "{\n  \"scroll\": {\n    \"speed\": \(speed)\n  }\n}\n"
    }

    private func speed(_ store: ConfigStore.Store) -> Int? {
        Int(store.value.scroll.speed)
    }

    func testASaveByRenameReloadsAndArrivesOnce() throws {
        try save(json(2200))
        let store = try start()
        XCTAssertEqual(speed(store), 2200)
        try save(json(2400))
        wait("the reload") { arrivals == 1 }
        XCTAssertEqual(speed(store), 2400)
        settle()
        XCTAssertEqual(arrivals, 1, "one save, one arrival")
    }

    func testABurstIsOneArrival() throws {
        let clock = TestClock()
        try save(json(2200))
        let store = try start(debounce: .milliseconds(150), clock: clock)
        for value in [2300, 2400, 2500] {
            try save(json(value))
            Thread.sleep(forTimeInterval: 0.25)
        }
        XCTAssertEqual(arrivals, 0, "nothing is due while the clock stands still")
        advance(clock, until: "the reload") { arrivals >= 1 }
        for _ in 0 ..< 10 {
            Task { await clock.advance(by: .milliseconds(200)) }
            settle(0.02)
        }
        XCTAssertEqual(arrivals, 1)
        XCTAssertEqual(speed(store), 2500)
    }

    func testAFileCreatedLaterIsPickedUp() throws {
        let store = try start()
        XCTAssertEqual(speed(store), 1800, "the defaults, until there is a file")
        try save(json(2400))
        wait("the create") { arrivals == 1 }
        XCTAssertEqual(speed(store), 2400)
    }

    func testAnUnparsableSaveKeepsTheLastGoodConfig() throws {
        try save(json(2200))
        let store = try start()
        let broken = "{\n  \"scroll\": {\n    \"speed\": 2400\n    // a note\n  }\n}\n"
        try save(broken)
        wait("the problem") { arrivals == 1 }
        XCTAssertEqual(speed(store), 2200, "the last good value")
        guard let problem = store.fileProblem, let at = ConfigStore.location(of: problem) else {
            return XCTFail("no problem: \(String(describing: store.fileProblem))")
        }
        XCTAssertEqual(at.line, 4)
        XCTAssertEqual(at.column, 5)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), broken, "the file is as the person left it")

        let loaded = Config.loadSnapshot(from: file, reload: false)
        XCTAssertEqual(loaded.config.scrollSpeed, 2200, "the config in force is the last good one")
        XCTAssertEqual(loaded.problems.count, 1)
        XCTAssertTrue(loaded.problems[0].hasPrefix("config parse failed (lodestar.json:4:5: "), loaded.problems[0])
        XCTAssertTrue(loaded.problems[0].hasSuffix("); keeping the last good config — lodestar.json left untouched"), loaded.problems[0])
        XCTAssertNotNil(loaded.snapshot?.problem)

        try save(broken)
        settle()
        XCTAssertEqual(arrivals, 1)

        try save(json(2600))
        wait("the fix") { arrivals == 2 }
        XCTAssertNil(store.fileProblem)
        XCTAssertEqual(speed(store), 2600)
    }

    func testAFixThatLeavesTheValueAsItWasStillArrives() throws {
        try save(json(2200))
        let store = try start()
        try save("{ not json")
        wait("the problem") { arrivals == 1 }
        try save(json(2200))
        wait("the fix") { arrivals == 2 }
        XCTAssertNil(store.fileProblem)
    }

    func testOwnWritesAreNotAppliedTwice() throws {
        try save(json(2200))
        let store = try start()
        try Config.edit(in: file) { Json.setting($0, path: ["scroll", "speed"], to: .int(2500))! }
        try Config.edit(in: file) { Json.setting($0, path: ["graph", "s"], to: .string("Slack"))! }
        settle(0.7)
        XCTAssertEqual(arrivals, 0)
        XCTAssertEqual(speed(store), 2500)
        try save(json(2600))
        wait("the outside edit") { arrivals == 1 }
    }

    func testAnEditThatFindsTheFileMovedArrivesOnceForTheFilesChange() throws {
        try save(json(2200))
        let store = try start(debounce: .seconds(30))
        try save("{\n  \"graph\": {\n    \"s\": \"Slack\"\n  },\n  \"scroll\": {\n    \"speed\": 2200\n  }\n}\n")
        try Config.edit(in: file) { Json.setting($0, path: ["scroll", "speed"], to: .int(2500))! }
        wait("the file's change") { arrivals == 1 }
        settle(0.2)
        XCTAssertEqual(arrivals, 1)
        let tree = ConfigStore.tree(of: store.value)
        XCTAssertEqual(tree.value(at: ["graph", "s"]), .string("Slack"))
        XCTAssertEqual(tree.value(at: ["scroll", "speed"]), .int(2500))
    }

    func testAnArrivalTheAppAlreadyAppliedIsNotToldAgain() throws {
        try save(json(2200))
        let store = try start(debounce: .milliseconds(40))
        try save(json(2400))
        try store.reload()
        let applied = ConfigStore.Snapshot(value: store.value, problem: store.fileProblem)
        watcher?.didApply(applied)
        settle(0.5)
        XCTAssertEqual(arrivals, 0, "the store's change was applied already")
        try save(json(2600))
        wait("the next edit") { arrivals == 1 }
    }

    func testTheLedgerKnowsWhatWasApplied() {
        let ledger = ConfigApplyLedger()
        func at(_ speed: Double) -> ConfigStore.Snapshot {
            var file = ConfigFile()
            file.scroll.speed = speed
            return ConfigStore.Snapshot(value: file, problem: nil)
        }
        let a = at(1000), b = at(2000)
        XCTAssertTrue(ledger.needsApply(a), "nothing applied yet")
        ledger.didApply(a)
        XCTAssertFalse(ledger.needsApply(a))
        XCTAssertTrue(ledger.needsApply(b))
        ledger.ownUpdate(SettingsChange(old: a.value, new: b.value, cause: .update))
        XCTAssertFalse(ledger.needsApply(b))
        let c = at(3000)
        ledger.didApply(c)
        ledger.ownUpdate(SettingsChange(old: a.value, new: b.value, cause: .update))
        XCTAssertFalse(ledger.needsApply(c))
        XCTAssertTrue(ledger.needsApply(b))
    }

    func testTheExplicitReloadAlwaysApplies() throws {
        try save(json(2200))
        let store = try ConfigStore.store(at: file)
        var applied: [Int?] = []
        func reload() {
            var done = false
            ConfigWatcher.reloadThenApply(store) { applied.append(self.speed(store)); done = true }
            wait("the apply") { done }
        }
        reload()
        XCTAssertEqual(applied, [2200])
        try save(json(2400))
        reload()
        XCTAssertEqual(applied, [2200, 2400])
        try save("{ broken")
        reload()
        XCTAssertEqual(applied, [2200, 2400, 2400])
        XCTAssertNotNil(store.fileProblem)
        var done = false
        ConfigWatcher.reloadThenApply(nil) { done = true }
        wait("the apply") { done }
    }
}
