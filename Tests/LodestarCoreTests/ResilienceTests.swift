@testable import LodestarConfig
@testable import LodestarCore
@testable import LodestarWindows
import XCTest

final class IntentQueueTests: XCTestCase {
    private func window(_ id: CGWindowID, app: String) -> WindowModel.Window {
        WindowModel.Window(id: id, element: AXUIElementCreateApplication(1), pid: 1,
                           appName: app, bundleID: nil, title: "", frame: .zero,
                           isMinimized: false, isAlive: true, lastFocused: nil, deadAt: nil)
    }

    func testClaimConsumesFirstMatch() {
        var queue = IntentQueue()
        var landed: [CGWindowID] = []
        queue.expect(.init(matches: { $0.appName == "Slack" },
                           action: { landed.append($0.id) },
                           expires: .distantFuture))
        XCTAssertNil(queue.claim(window(1, app: "Brave")))
        queue.claim(window(2, app: "Slack"))?(window(2, app: "Slack"))
        XCTAssertEqual(landed, [2])
        XCTAssertNil(queue.claim(window(3, app: "Slack")), "consumed")
    }

    func testExpiredIntentsNeverFire() {
        var queue = IntentQueue()
        queue.expect(.init(matches: { _ in true }, action: { _ in XCTFail("expired") },
                           expires: Date(timeIntervalSinceNow: -1)))
        XCTAssertNil(queue.claim(window(1, app: "Any")))
    }
}

final class StateStoreTests: XCTestCase {
    private var directory: URL!
    private var file: URL!

    override func setUp() {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("lodestar-tests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        file = directory.appendingPathComponent("state.json")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
    }

    private func makeBreath(_ path: String) -> BreathRecord {
        BreathRecord(path: path, orientation: "horizontal", members: [])
    }

    func testAParkedSpotIsOnDiskAtOnce() {
        let store = SealedFixture.stateStore(file)
        store.setParked([42: CGRect(x: 10, y: 20, width: 300, height: 400)])
        let reloaded = SealedFixture.stateStore(file)
        reloaded.load()
        XCTAssertEqual(reloaded.parkedSpots[42], CGRect(x: 10, y: 20, width: 300, height: 400))
    }

    func testParkedSpotsOnDiskAreWhatTheLastWriterLeftNotWhatThisStoreLoaded() {
        let older = SealedFixture.stateStore(file)
        older.setParked([42: CGRect(x: 10, y: 20, width: 300, height: 400)])
        let successor = SealedFixture.stateStore(file)
        XCTAssertEqual(successor.parkedSpots.keys.sorted(), [42])
        older.setParked([:])
        XCTAssertEqual(successor.parkedSpotsOnDisk(), [:], "the older copy restored its windows")
        XCTAssertEqual(successor.parkedSpots.keys.sorted(), [42], "the loaded state is left as it was")
    }

    func testRoundTripStampsVersion() {
        let store = SealedFixture.stateStore(file)
        store.setBreath(makeBreath("q"))

        let reloaded = SealedFixture.stateStore(file)
        reloaded.load()
        XCTAssertEqual(reloaded.state.breaths.map(\.path), ["q"])
        XCTAssertEqual(reloaded.state.version, Lodestar.stateVersion)
        XCTAssertNil(reloaded.bootWarning)
    }

    private func json(_ object: [String: Any]) -> Data {
        try! JSONSerialization.data(withJSONObject: object)
    }

    private func object(_ data: Data) -> [String: Any] {
        try! JSONSerialization.jsonObject(with: data) as! [String: Any]
    }

    func testEveryStepRunsInOrder() {
        var trail: [Int] = []
        let steps: [Int: (inout [String: Any]) -> Void] = [
            1: { o in trail.append(1); o["one"] = true },
            2: { o in trail.append(2); o["two"] = true },
            3: { o in trail.append(3); o["three"] = true },
        ]
        let out = object(StateMigrations.lift(json(["version": 1]), through: steps, to: 4))
        XCTAssertEqual(trail, [1, 2, 3])
        XCTAssertEqual(out["version"] as? Int, 4)
        XCTAssertEqual(out["one"] as? Bool, true)
        XCTAssertEqual(out["three"] as? Bool, true)
    }

    func testAGapInTheTableDoesNotStallTheChain() {
        var ran: [Int] = []
        let steps: [Int: (inout [String: Any]) -> Void] = [
            1: { _ in ran.append(1) },
            3: { _ in ran.append(3) },
        ]
        let out = object(StateMigrations.lift(json(["version": 1]), through: steps, to: 4))
        XCTAssertEqual(ran, [1, 3])
        XCTAssertEqual(out["version"] as? Int, 4)
    }

    func testAnUnversionedObjectStartsAtZero() {
        var ran: [Int] = []
        let steps: [Int: (inout [String: Any]) -> Void] = [0: { _ in ran.append(0) }]
        let out = object(StateMigrations.lift(json(["breaths": []]), through: steps, to: 1))
        XCTAssertEqual(ran, [0])
        XCTAssertEqual(out["version"] as? Int, 1)
    }

    func testAlreadyCurrentIsUntouched() {
        var ran = false
        let steps: [Int: (inout [String: Any]) -> Void] = [1: { _ in ran = true }]
        let input = json(["version": 2, "keep": "me"])
        XCTAssertEqual(StateMigrations.lift(input, through: steps, to: 2), input)
        XCTAssertFalse(ran)
    }

    func testAFileFromTheFutureIsLeftAlone() {
        let input = json(["version": 9, "breaths": []])
        XCTAssertEqual(StateMigrations.lift(input, through: [:], to: 2), input)
    }

    func testUnreadableDataIsReturnedUnchanged() {
        let garbage = Data("not json at all".utf8)
        XCTAssertEqual(StateMigrations.lift(garbage, through: [:], to: 3), garbage)
    }

    func testThePublicLiftStampsTheCurrentVersion() {
        let out = object(StateMigrations.lift(json(["breaths": []])))
        XCTAssertEqual(out["version"] as? Int, Lodestar.stateVersion)
    }

    func testUnversionedFileLiftsCleanly() throws {
        let v0 = #"{"marks":[],"breaths":[],"parked":[]}"#
        try v0.data(using: .utf8)?.write(to: file)
        let store = SealedFixture.stateStore(file)
        store.load()
        XCTAssertNil(store.bootWarning)
        store.save()
        let raw = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(XCTUnwrap(SealedFixture.openedState(SealedFixture.sealedState(file))))) as? [String: Any])
        XCTAssertEqual(raw["version"] as? Int, Lodestar.stateVersion)
    }

    func testRetiredMarksKeyDecodesAwayQuietly() throws {
        let legacy = #"{"version":1,"marks":[{"path":"q","windowID":1,"appName":"App","title":"T","frame":{"origin":{"x":0,"y":0},"size":{"width":1,"height":1}}}],"breaths":[],"parked":[]}"#
        try legacy.data(using: .utf8)?.write(to: file)
        let store = SealedFixture.stateStore(file)
        store.load()
        XCTAssertNil(store.bootWarning, "a legacy marks key is not corruption")
        store.save()
        let raw = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(XCTUnwrap(SealedFixture.openedState(SealedFixture.sealedState(file))))) as? [String: Any])
        XCTAssertNil(raw["marks"], "the retired key does not survive a save")
    }

    func testCorruptionRestoresFromBackup() throws {
        let store = SealedFixture.stateStore(file)
        store.setBreath(makeBreath("q"))
        store.load()

        try "{ definitely not json".data(using: .utf8)?.write(to: SealedFixture.sealedState(file))
        let recovered = SealedFixture.stateStore(file)
        recovered.load()

        XCTAssertEqual(recovered.state.breaths.map(\.path), ["q"], "backup carried the breaths")
        XCTAssertNotNil(recovered.bootWarning)
        let quarantined = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            .filter { $0.contains("corrupt") }
        XCTAssertEqual(quarantined.count, 1, "the evidence is kept")
    }

    func testCorruptionWithoutBackupStartsFreshLoudly() throws {
        try "nope".data(using: .utf8)?.write(to: SealedFixture.sealedState(file))
        let store = SealedFixture.stateStore(file)
        store.load()
        XCTAssertTrue(store.state.breaths.isEmpty)
        XCTAssertNotNil(store.bootWarning)
    }

    func testBreathCRUDAndLatest() {
        let store = SealedFixture.stateStore(file)
        store.setBreath(BreathRecord(path: "w", orientation: "horizontal", members: []))
        XCTAssertEqual(store.state.latestBreath, "w")
        XCTAssertTrue(store.deleteBreath(at: "w"))
        XCTAssertNil(store.state.latestBreath)
        XCTAssertFalse(store.deleteBreath(at: "w"))
    }
}
