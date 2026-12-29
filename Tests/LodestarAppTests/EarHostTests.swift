@testable import lodestar
@testable import LodestarConfig
@testable import LodestarDraft
@testable import LodestarEars
@testable import LodestarEditor
@testable import LodestarLanguage
@testable import LodestarShell
import Stoic
import StoicTesting
import XCTest

final class SlowEar: SettlingEar, @unchecked Sendable {
    let name = "slow"
    private let lock = NSLock()
    private var _loaded: Bool
    private var _unloads = 0
    private var waiting: CheckedContinuation<Void, Never>?
    private var opened = false
    private var _fails = false
    private var _whenLoading: (@Sendable () -> Void)?
    init(loaded: Bool = false) {
        _loaded = loaded
    }

    func whenLoading(_ body: @escaping @Sendable () -> Void) {
        lock.withLock { _whenLoading = body }
    }

    var isLoaded: Bool {
        lock.withLock { _loaded }
    }

    var unloads: Int {
        lock.withLock { _unloads }
    }

    func failTheLoad() {
        lock.withLock { _fails = true }
    }

    func finishLoading() {
        let waiter = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            opened = true
            defer { waiting = nil }
            return waiting
        }
        waiter?.resume()
    }

    func load() async throws {
        lock.withLock { _whenLoading }?()
        await withCheckedContinuation { continuation in
            let through = lock.withLock { () -> Bool in
                if !opened {
                    waiting = continuation
                }
                return opened
            }
            if through {
                continuation.resume()
            }
        }
        if lock.withLock({ _fails }) {
            throw NSError(domain: "SlowEar", code: 1)
        }
        lock.withLock { _loaded = true }
    }

    func unload() {
        lock.withLock { _loaded = false; _unloads += 1 }
    }

    func transcribe(_: [Float], context _: [String]) async throws -> Heard {
        Heard("")
    }
}

final class WordsEar: SettlingEar, @unchecked Sendable {
    let name: String
    private let words: String
    private let lock = NSLock()
    private var _loaded: Bool
    private var _loads = 0
    private var _context: [String] = []
    init(_ name: String, hears words: String, loaded: Bool = true) {
        self.name = name; self.words = words; _loaded = loaded
    }

    var isLoaded: Bool {
        lock.withLock { _loaded }
    }

    var loads: Int {
        lock.withLock { _loads }
    }

    var context: [String] {
        lock.withLock { _context }
    }

    func load() async throws {
        lock.withLock { _loaded = true; _loads += 1 }
    }

    func unload() {
        lock.withLock { _loaded = false }
    }

    func transcribe(_: [Float], context: [String]) async throws -> Heard {
        lock.withLock { _context = context }
        return Heard(words)
    }
}

private final class Loads: @unchecked Sendable {
    private let lock = NSLock()
    private var _count = 0
    var count: Int {
        lock.withLock { _count }
    }

    func note() {
        lock.withLock { _count += 1 }
    }
}

private final class Door: @unchecked Sendable {
    private let lock = NSLock()
    private var opened: Bool
    private var waiting: [CheckedContinuation<Void, Never>] = []
    init(opened: Bool = false) {
        self.opened = opened
    }

    var held: Int {
        lock.withLock { waiting.count }
    }

    func wait() async {
        await withCheckedContinuation { continuation in
            let through = lock.withLock { () -> Bool in
                if !opened {
                    waiting.append(continuation)
                }
                return opened
            }
            if through {
                continuation.resume()
            }
        }
    }

    func open() {
        let all = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            opened = true
            defer { waiting = [] }
            return waiting
        }
        all.forEach { $0.resume() }
    }
}

private final class Ledger: @unchecked Sendable {
    private let lock = NSLock()
    private var _order: [Int] = []
    private var inside = 0
    private var _mostInside = 0
    var order: [Int] {
        lock.withLock { _order }
    }

    var mostInside: Int {
        lock.withLock { _mostInside }
    }

    func enter() {
        lock.withLock { inside += 1; _mostInside = max(_mostInside, inside) }
    }

    func leave(_ piece: Int) {
        lock.withLock { inside -= 1; _order.append(piece) }
    }
}

private final class Weights: @unchecked Sendable {
    private final class Loaded: EditorBackend, @unchecked Sendable {
        private let ledger: Weights
        init(_ ledger: Weights) {
            self.ledger = ledger
        }

        deinit { ledger.lock.withLock { ledger._alive -= 1 } }
        func respond(to sentence: String, instructions _: String) async throws -> String {
            sentence
        }

        func rewrite(_ text: String, prompt _: IntentPass.Prompt) async throws -> String {
            text
        }
    }

    private let lock = NSLock()
    private var _made = 0
    private var _alive = 0
    var made: Int {
        lock.withLock { _made }
    }

    var alive: Int {
        lock.withLock { _alive }
    }

    func make() -> any EditorBackend {
        lock.withLock { _made += 1; _alive += 1 }
        return Loaded(self)
    }
}

private struct Quiet: EditorBackend {
    func respond(to sentence: String, instructions _: String) async throws -> String {
        sentence
    }

    func rewrite(_ text: String, prompt _: IntentPass.Prompt) async throws -> String {
        text
    }
}

@MainActor final class EarHostTests: XCTestCase {
    private let clock = TestClock()

    private final class Wall: @unchecked Sendable {
        private let lock = NSLock()
        private var now = Date(timeIntervalSince1970: 1_767_225_600)
        private let step: TimeInterval
        init(step: TimeInterval = 0) {
            self.step = step
        }

        func read() -> Date {
            lock.withLock { now += step; return now }
        }

        func pass(_ seconds: TimeInterval) {
            lock.withLock { now += seconds }
        }
    }

    private final class Level: @unchecked Sendable {
        private let lock = NSLock()
        private var level = MemoryLevel.normal
        func read() -> MemoryLevel {
            lock.withLock { level }
        }

        func set(_ new: MemoryLevel) {
            lock.withLock { level = new }
        }
    }

    private func host(ear: SlowEar, loads: Loads, wall: Wall = Wall(step: 600),
                      level: Level = Level()) -> (EarHost, DraftModel)
    {
        let host = EarHost(clock: clock.erased)
        let model = DraftModel(model: .qwen36, gate: MLXGate(), loader: { _ in loads.note(); return Quiet() }, clearCache: {},
                               holdClock: wall.read, memoryLevel: level.read)
        host.hasCleanup = { _ in true }
        host.install(ear: ear, tier: .max, model: model)
        return (host, model)
    }

    private func pump(until condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(5)
        while !condition(), Date() < deadline {
            Stage.pump()
        }
        XCTAssertTrue(condition(), "still waiting after 5 s")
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

    private func pass(_ time: Duration) async {
        await clock.advance(by: time)
        for _ in 0 ..< 10 {
            try? await Task.sleep(for: .milliseconds(1))
        }
    }

    private func passHoldingMain(_ time: Duration) {
        let clock = clock
        let passed = DispatchSemaphore(value: 0)
        Task.detached {
            await clock.advance(by: time)
            passed.signal()
        }
        passed.wait()
        Thread.sleep(forTimeInterval: 0.003)
    }

    func testTheEditorWaitsForAFetchUnderWayAndNotForOneThatFailed() {
        let broken = EditorManifest(repo: "example/shared", revision: "1", files: [.init(path: "a", size: 1, sha256: "not a digest")])
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lodestar-shared-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let host = EarHost(clock: clock.erased, cleanupDownload: EditorDownload(root: root, manifests: { _ in broken }))
        var settled = 0
        host.cleanupSettled = { settled += 1 }
        XCTAssertNil(host.fetchingCleanup)
        host.cleanupDownload.fetch(.cleanup(.qwen36))
        XCTAssertEqual(host.fetchingCleanup?.folder, CleanupModel.qwen36.manifest.folder)
        pump(until: { settled == 1 })
        XCTAssertNil(host.fetchingCleanup, "a failed fetch holds nobody up")
    }

    func testTheEarStaysThirtyMinutesAndTheModelFive() async {
        XCTAssertEqual(EarHost.idle, .seconds(30 * 60))
        XCTAssertEqual(EarHost.modelIdle, .seconds(5 * 60))
        let ear = SlowEar(loaded: true)
        let loads = Loads()
        let (host, model) = host(ear: ear, loads: loads)
        host.warm()
        await eventually("the model loads") { loads.count == 1 }
        await model.load()
        host.rest()
        await pass(.seconds(4 * 60))
        let early = await model.isLoaded
        XCTAssertTrue(early, "the model is held through its five minutes")
        await pass(.seconds(90))
        await settleReleased(model)
        XCTAssertTrue(ear.isLoaded, "the ear is still warm at six minutes")
        await pass(.seconds(20 * 60))
        XCTAssertTrue(ear.isLoaded, "and at twenty-six")
        await pass(.seconds(5 * 60))
        await eventually("gone after thirty") { !ear.isLoaded }
        XCTAssertEqual(ear.unloads, 1)
    }

    func testADraftOpeningAgainKeepsTheEar() async {
        let ear = SlowEar(loaded: true)
        let (host, _) = host(ear: ear, loads: Loads())
        host.warm()
        host.rest()
        await pass(.seconds(29 * 60))
        host.warm()
        host.rest()
        await pass(.seconds(29 * 60))
        XCTAssertTrue(ear.isLoaded, "the clock starts again at each close")
        await pass(.seconds(2 * 60))
        await eventually("gone") { !ear.isLoaded }
    }

    func testAnOpenDraftLeavesNoTimerBehind() async {
        let (host, _) = host(ear: SlowEar(loaded: true), loads: Loads())
        for _ in 0 ..< 5 {
            host.warm()
            host.rest()
        }
        await eventually("one span each, counted from the last close") { clock.sleeperCount == 2 }
        host.warm()
        await eventually("and none while a draft is open") { clock.sleeperCount == 0 }
    }

    func testASpanThatRunsOutAsADraftOpensTakesNothing() async {
        let ear = SlowEar(loaded: true)
        ear.finishLoading()
        let (host, model) = host(ear: ear, loads: Loads())
        host.warm()
        await settleLoaded(model)
        for draft in 1 ... 30 {
            host.rest()
            await eventually("both count") { clock.sleeperCount == 2 }
            passHoldingMain(.seconds(30 * 60))
            host.warm()
            XCTAssertTrue(ear.isLoaded, "draft \(draft) opened on a cold ear")
            await pass(.zero)
            await host.settled()
            let loaded = await model.isLoaded
            XCTAssertTrue(ear.isLoaded && loaded, "draft \(draft) lost what it hears with")
        }
    }

    func testTheEarBehindLoadsAfterTheQuickOne() {
        let quick = SlowEar()
        let behind = SlowEar()
        let loads = Loads()
        let host = EarHost(clock: clock.erased)
        host.hasCleanup = { _ in true }
        host.install(ear: quick, behind: behind, tier: .max,
                     model: DraftModel(model: .qwen36, gate: MLXGate(), loader: { _ in loads.note(); return Quiet() }, clearCache: {}))
        var told = 0
        host.loaded = { told += 1 }
        host.warm()
        behind.finishLoading()
        pump(until: { true })
        XCTAssertFalse(behind.isLoaded, "not before the quick ear")
        quick.finishLoading()
        pump(until: { behind.isLoaded && loads.count == 1 })
        XCTAssertEqual(told, 2, "each ear says when it is in")
    }

    func testAWarningLetsTheEarBehindGoAndKeepsTheQuickOne() async {
        let quick = SlowEar(loaded: true)
        let behind = SlowEar(loaded: true)
        let host = EarHost(clock: clock.erased)
        host.install(ear: quick, behind: behind, tier: .full)
        host.warm()
        host.rest()
        host.memoryWarning()
        XCTAssertFalse(behind.isLoaded)
        XCTAssertTrue(quick.isLoaded)
        await pass(.seconds(31 * 60))
        await eventually("and both go after thirty minutes") { !quick.isLoaded }
    }

    func testMemoryPressureLetsAGoneRestingEarGoAtOnce() async {
        let ear = SlowEar(loaded: true)
        let (host, _) = host(ear: ear, loads: Loads())
        host.warm()
        host.rest()
        await pass(.seconds(60))
        host.memoryPressure()
        XCTAssertFalse(ear.isLoaded)
        await pass(.seconds(40 * 60))
        XCTAssertEqual(ear.unloads, 1, "and the idle release finds nothing more to do")
    }

    func testMemoryPressureWhileDictatingWaitsForTheDraftToClose() {
        let ear = SlowEar(loaded: true)
        let (host, _) = host(ear: ear, loads: Loads())
        host.warm()
        host.memoryPressure()
        XCTAssertTrue(ear.isLoaded, "not mid-sentence")
        host.rest()
        XCTAssertFalse(ear.isLoaded, "the moment the draft closes")
    }

    func testAnEarArrivingMidDraftLeavesTheDraftItsEar() async {
        let ear = SlowEar(loaded: true)
        let (host, _) = host(ear: ear, loads: Loads())
        host.warm()
        host.arrived()
        host.memoryPressure()
        XCTAssertTrue(ear.isLoaded, "not mid-sentence")
        await eventually("no span counts while the draft is open") { clock.sleeperCount == 0 }
        host.rest()
        XCTAssertFalse(ear.isLoaded, "the moment the draft closes")
    }

    func testAnEarArrivingWithNoDraftRestsAsAfterOne() async {
        let ear = SlowEar(loaded: true)
        let (host, _) = host(ear: ear, loads: Loads())
        host.arrived()
        await pass(.seconds(29 * 60))
        XCTAssertTrue(ear.isLoaded)
        await pass(.seconds(2 * 60))
        await eventually("gone after thirty minutes") { !ear.isLoaded }
    }

    func testMemoryPressureAsADraftClosesMidLoadLetsTheEarGoOnceItIsIn() {
        let ear = SlowEar()
        let loads = Loads()
        let (host, _) = host(ear: ear, loads: loads)
        host.warm()
        host.memoryPressure()
        host.rest()
        ear.finishLoading()
        pump(until: { ear.unloads == 1 })
        XCTAssertFalse(ear.isLoaded)
        for _ in 0 ..< 50 {
            Stage.pump()
        }
        XCTAssertEqual(loads.count, 0, "no draft wants the language model")
    }

    private func settleReleased(_ model: DraftModel, file: StaticString = #filePath, line: UInt = #line) async {
        let until = Date().addingTimeInterval(EditorRig.patience)
        while await model.isLoaded {
            guard Date() < until else { XCTFail("the model stayed", file: file, line: line); return }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    private func settleLoaded(_ model: DraftModel, file: StaticString = #filePath, line: UInt = #line) async {
        let until = Date().addingTimeInterval(EditorRig.patience)
        while await !model.isLoaded {
            guard Date() < until else { XCTFail("the model never loaded", file: file, line: line); return }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    func testATestsModelNeverWaitsOnTheProcesssGate() async throws {
        let taken = await MLXGate.shared.acquire(within: .seconds(5))
        let permit = try XCTUnwrap(taken, "the shared gate is free to take")
        defer { MLXGate.shared.release(permit) }
        let (_, model) = host(ear: SlowEar(loaded: true), loads: Loads())
        let began = ContinuousClock.now
        await model.load()
        let loaded = await model.isLoaded
        XCTAssertTrue(loaded, "loaded while another test holds the shared gate")
        XCTAssertLessThan(began.duration(to: .now), .seconds(5))
    }

    func testALoadThatJoinsAnotherReturnsWithTheModelIn() async {
        let door = Door()
        let model = DraftModel(model: .qwen36, gate: MLXGate(), loader: { _ in await door.wait(); return Quiet() }, clearCache: {})
        let first = Task.detached(priority: .utility) { await model.load() }
        await eventually("the first load reaches the loader") { door.held == 1 }
        let joined = Task(priority: .userInitiated) { () -> Bool in
            await model.load()
            return await model.isLoaded
        }
        try? await Task.sleep(for: .milliseconds(20))
        door.open()
        let loaded = await joined.value
        XCTAssertTrue(loaded, "a load that joined another returned before the model was in")
        await first.value
    }

    func testAWarningLetsTheRestingModelGoAndKeepsTheEar() async {
        let ear = SlowEar(loaded: true)
        let (host, model) = host(ear: ear, loads: Loads())
        await model.load()
        host.rest()
        host.memoryWarning()
        await settleReleased(model)
        XCTAssertTrue(ear.isLoaded, "the ear waits for critical")
        XCTAssertEqual(ear.unloads, 0)
    }

    func testAWarningWhileDictatingWaitsForTheDraftToClose() async {
        let ear = SlowEar(loaded: true)
        let (host, model) = host(ear: ear, loads: Loads())
        host.warm()
        await settleLoaded(model)
        host.memoryWarning()
        let during = await model.isLoaded
        XCTAssertTrue(during, "not mid-sentence")
        host.rest()
        await settleReleased(model)
        XCTAssertTrue(ear.isLoaded)
    }

    func testAWarningWithNothingLoadedAsksNothing() async {
        let ear = SlowEar(loaded: true)
        let loads = Loads()
        let (host, model) = host(ear: ear, loads: loads)
        host.rest()
        host.memoryWarning()
        let loaded = await model.isLoaded
        XCTAssertFalse(loaded)
        XCTAssertEqual(loads.count, 0)
    }

    func testCriticalLetsTheRestingModelGoToo() async {
        let ear = SlowEar(loaded: true)
        let (host, model) = host(ear: ear, loads: Loads())
        await model.load()
        host.rest()
        host.memoryPressure()
        await settleReleased(model)
        XCTAssertFalse(ear.isLoaded)
    }

    func testCriticalWhileDictatingLetsTheModelGoWhenTheDraftCloses() async {
        let ear = SlowEar(loaded: true)
        let (host, model) = host(ear: ear, loads: Loads())
        host.warm()
        await settleLoaded(model)
        host.memoryPressure()
        let during = await model.isLoaded
        XCTAssertTrue(during, "not mid-sentence")
        host.rest()
        await settleReleased(model)
    }

    func testTheSignalIsAnsweredOnce() async {
        let ear = SlowEar(loaded: true)
        let (host, model) = host(ear: ear, loads: Loads())
        host.warm()
        await settleLoaded(model)
        host.memoryWarning()
        host.rest()
        await settleReleased(model)
        host.warm()
        await settleLoaded(model)
        host.rest()
        let after = await model.isLoaded
        XCTAssertTrue(after, "this draft's close is not the warning's")
    }

    func testAWarningKeepsTheDraftsModelAwayFromTheNextDraft() async {
        await heldAway(by: { $0.memoryWarning() })
    }

    func testCriticalMemoryKeepsTheDraftsModelAwayFromTheNextDraft() async {
        await heldAway(by: { $0.memoryPressure() })
    }

    private func heldAway(by signal: (EarHost) -> Void, file: StaticString = #filePath, line: UInt = #line) async {
        let ear = SlowEar(loaded: true)
        ear.finishLoading()
        let loads = Loads()
        let wall = Wall()
        let (host, model) = host(ear: ear, loads: loads, wall: wall)
        host.warm()
        await settleLoaded(model)
        signal(host)
        host.rest()
        await settleReleased(model)
        wall.pass(60)
        host.warm()
        await eventually("the ears are in", file: file, line: line) { !host.earsLoading }
        await host.settled()
        let loaded = await model.isLoaded
        XCTAssertFalse(loaded, "held away a minute after the signal", file: file, line: line)
        XCTAssertEqual(loads.count, 1, file: file, line: line)
        host.rest()
        wall.pass(ModelHold.quiet)
        host.warm()
        await settleLoaded(model)
        XCTAssertEqual(loads.count, 2, "back once the quiet has lasted", file: file, line: line)
    }

    func testTheHoldLastsWhileMemoryIsStillShort() async {
        let ear = SlowEar(loaded: true)
        let loads = Loads()
        let wall = Wall()
        let level = Level()
        let (host, model) = host(ear: ear, loads: loads, wall: wall, level: level)
        host.warm()
        await settleLoaded(model)
        host.memoryWarning()
        host.rest()
        await settleReleased(model)
        level.set(.warning)
        wall.pass(ModelHold.quiet + 60)
        host.warm()
        await eventually("the ears are in") { !host.earsLoading }
        await host.settled()
        XCTAssertEqual(loads.count, 1, "memory is still short")
        host.rest()
        level.set(.normal)
        host.warm()
        await settleLoaded(model)
        XCTAssertEqual(loads.count, 2, "and the model is back once it is not")
    }

    func testTheModelLoadsOnlyAfterTheEar() {
        let ear = SlowEar()
        let loads = Loads()
        let (host, _) = host(ear: ear, loads: loads)
        var announced = 0
        host.loaded = { announced += 1 }
        host.warm()
        host.warm()
        for _ in 0 ..< 50 {
            Stage.pump()
        }
        XCTAssertEqual(loads.count, 0, "the 1.7B ear has the disk to itself")
        ear.finishLoading()
        pump(until: { loads.count == 1 })
        XCTAssertTrue(ear.isLoaded)
        XCTAssertEqual(announced, 1, "a second start while it loaded did not load it twice")
    }

    func testTheModelLoadsEvenIfTheEarFailed() {
        let ear = SlowEar()
        ear.failTheLoad()
        let loads = Loads()
        let (host, _) = host(ear: ear, loads: loads)
        var announced = 0
        host.loaded = { announced += 1 }
        host.warm()
        ear.finishLoading()
        pump(until: { loads.count == 1 })
        XCTAssertEqual(announced, 0, "nothing to hear with")
    }

    func testAWarmEarLetsTheModelStartAtOnce() {
        let loads = Loads()
        let (host, _) = host(ear: SlowEar(loaded: true), loads: loads)
        host.warm()
        pump(until: { loads.count == 1 })
    }

    private func doored(_ door: Door, weights: Weights) -> EarHost {
        let host = EarHost(clock: clock.erased)
        let model = DraftModel(model: .qwen36, gate: MLXGate(), loader: { _ in
            await door.wait()
            return weights.make()
        }, clearCache: {}, holdClock: Wall(step: 600).read, memoryLevel: { .normal })
        host.hasCleanup = { _ in true }
        host.install(ear: SlowEar(loaded: true), tier: .max, model: model)
        return host
    }

    private func settleLetGo(_ weights: Weights, file: StaticString = #filePath, line: UInt = #line) async {
        let until = Date().addingTimeInterval(EditorRig.patience)
        while weights.made == 0 || weights.alive > 0 {
            guard Date() < until else {
                XCTFail("made \(weights.made), still in memory \(weights.alive)", file: file, line: line)
                return
            }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    func testAReleaseAskedDuringTheLoadLetsGoWhatItBrings() async {
        let door = Door()
        let weights = Weights()
        let host = doored(door, weights: weights)
        host.warm()
        await eventually("the load began") { door.held == 1 }
        host.rest()
        host.memoryWarning()
        door.open()
        await settleLetGo(weights)
    }

    func testTheIdleReleaseAskedDuringTheLoadLetsGoWhatItBrings() async {
        let door = Door()
        let weights = Weights()
        let host = doored(door, weights: weights)
        host.warm()
        await eventually("the load began") { door.held == 1 }
        host.rest()
        await pass(.seconds(5 * 60 + 1))
        door.open()
        await settleLetGo(weights)
    }

    func testTheNextDraftsLoadFollowsTheReleaseBeforeIt() async {
        let weights = Weights()
        let host = doored(Door(opened: true), weights: weights)
        for draft in 1 ... 50 {
            host.warm()
            await host.settled()
            host.rest()
            host.memoryWarning()
            host.warm()
            await host.settled()
            let loaded = await host.draftModel?.isLoaded
            XCTAssertEqual(loaded, true, "draft \(draft) lost its model to the last one's release")
            host.rest()
            host.memoryWarning()
            await host.settled()
        }
    }

    func testAModelReplacedDuringItsLoadIsLetGo() async {
        let door = Door()
        let weights = Weights()
        let host = doored(door, weights: weights)
        let model = host.draftModel
        host.warm()
        await eventually("the load began") { door.held == 1 }
        host.sharesEditor = { _ in true }
        host.editorChanged()
        XCTAssertNil(host.draftModel, "the editor holds the same weights now")
        door.open()
        await settleLetGo(weights)
        withExtendedLifetime(model) {}
    }

    func testALanesPiecesRunOneAtATimeInTheOrderAsked() async {
        let lane = ResidencyLane()
        let ran = Ledger()
        for piece in 0 ..< 200 {
            lane.run(priority: piece.isMultiple(of: 2) ? .utility : .high) {
                ran.enter()
                await Task.yield()
                ran.leave(piece)
            }
        }
        await lane.settled()
        XCTAssertEqual(ran.order, Array(0 ..< 200))
        XCTAssertEqual(ran.mostInside, 1)
    }

    private func record(_ name: EventName) -> @Sendable () -> Void {
        { Ambient.current.instrumentation.record(Event(name, level: .info)) }
    }

    func testTheEarLoadsInTheAmbientContextThatWarmedIt() {
        let ear = SlowEar()
        ear.whenLoading(record("test.ear_loading"))
        let (host, _) = host(ear: ear, loads: Loads())
        let events = RecordingInstrumentation()
        withAmbient({ $0.instrumentation = events }) { host.warm() }
        ear.finishLoading()
        pump(until: { events.names.contains("test.ear_loading") })
        XCTAssertEqual(events.names.filter { $0 == "test.ear_loading" }.count, 1)
    }

    func testTheLanguageModelLoadsInTheAmbientContextThatWarmedTheEar() {
        let events = RecordingInstrumentation()
        let host = EarHost(clock: clock.erased)
        let loaded = Loads()
        let model = DraftModel(model: .qwen36, gate: MLXGate(), loader: { _ in
            loaded.note()
            Ambient.current.instrumentation.record(Event("test.model_loading", level: .info))
            return Quiet()
        }, clearCache: {})
        host.hasCleanup = { _ in true }
        host.install(ear: SlowEar(loaded: true), tier: .max, model: model)
        withAmbient({ $0.instrumentation = events }) { host.warm() }
        pump(until: { events.names.contains("test.model_loading") })
        XCTAssertEqual(loaded.count, 1)
    }

    private func heard(_ host: EarHost, context: [String] = []) async -> (text: String, ear: String)? {
        var answer: (text: String, ear: String)?
        var finished = false
        host.hear([Float](repeating: 0, count: 16000), context: context) { result in
            if case let .success(heard) = result {
                answer = (heard.heard.text, heard.ear)
            }
            finished = true
        }
        await eventually("heard") { finished }
        return answer
    }

    func testAFileIsHeardByTheEarDictationKeeps() async {
        let quick = WordsEar("parakeet", hears: "private link")
        let behind = WordsEar("qwen", hears: "PrivateLink")
        let host = EarHost(clock: clock.erased)
        host.install(ear: quick, behind: behind, tier: .full)
        let answer = await heard(host, context: ["PrivateLink"])
        XCTAssertEqual(answer?.text, "PrivateLink")
        XCTAssertEqual(answer?.ear, "qwen")
        XCTAssertEqual(behind.context, ["PrivateLink"], "the names reach the ear")

        let alone = EarHost(clock: clock.erased)
        alone.install(ear: quick, tier: .small)
        let quickest = await heard(alone)
        XCTAssertEqual(quickest?.ear, "parakeet", "the quick ear, on a setup without one behind")
    }

    func testAColdEarLoadsAndRestsAsForADraft() async {
        let ear = WordsEar("parakeet", hears: "hello", loaded: false)
        let host = EarHost(clock: clock.erased)
        host.install(ear: ear, tier: .small)
        let first = await heard(host)
        XCTAssertEqual(first?.text, "hello")
        XCTAssertEqual(ear.loads, 1)
        let second = await heard(host)
        XCTAssertEqual(second?.text, "hello")
        XCTAssertEqual(ear.loads, 1, "warm the second time")
        await pass(.seconds(29 * 60))
        XCTAssertTrue(ear.isLoaded)
        await pass(.seconds(2 * 60))
        await eventually("let go after thirty minutes") { !ear.isLoaded }
    }

    func testAFileHeardDuringADraftDoesNotRestItsEar() async {
        let ear = WordsEar("parakeet", hears: "hello")
        let host = EarHost(clock: clock.erased)
        host.install(ear: ear, tier: .small)
        host.warm()
        _ = await heard(host)
        await pass(.seconds(40 * 60))
        XCTAssertTrue(ear.isLoaded, "the draft is still open")
    }

    func testAFileWaitsForTheDraftsLoad() {
        let ear = SlowEar()
        let host = EarHost(clock: clock.erased)
        host.install(ear: ear, tier: .small)
        host.warm()
        var finished = false
        host.hear([0], context: []) { _ in finished = true }
        pump(until: { true })
        XCTAssertFalse(finished, "waits for the load")
        ear.finishLoading()
        pump(until: { finished })
        XCTAssertTrue(ear.isLoaded)
    }

    func testTwoFilesHeardAtOnceShareOneLoad() async {
        let ear = WordsEar("parakeet", hears: "hello", loaded: false)
        let host = EarHost(clock: clock.erased)
        host.install(ear: ear, tier: .small)
        var heard: [String] = []
        for _ in 0 ..< 2 {
            host.hear([0], context: []) { result in heard.append((try? result.get().heard.text) ?? "failed") }
        }
        await eventually("both are heard") { heard.count == 2 }
        XCTAssertEqual(heard, ["hello", "hello"])
        XCTAssertEqual(ear.loads, 1)
    }

    func testAFileIsToldWhyItsEarDidNotLoad() async {
        let ear = SlowEar()
        ear.failTheLoad()
        ear.finishLoading()
        let host = EarHost(clock: clock.erased)
        host.install(ear: ear, tier: .small)
        var failure: NSError?
        host.hear([0], context: []) { result in
            if case let .failure(error) = result {
                failure = error as NSError
            }
        }
        await eventually("it says so") { failure != nil }
        XCTAssertEqual(failure?.domain, "SlowEar")
        await eventually("and rests") { clock.sleeperCount == 1 }
        await pass(.seconds(30 * 60))
        await eventually("for thirty minutes") { ear.unloads == 1 }
    }

    func testWithNoEarItSaysSo() {
        let host = EarHost(clock: clock.erased)
        host.install(ear: nil, tier: .apple)
        var problem: String?
        host.hear([0], context: []) { result in
            if case let .failure(error) = result {
                problem = "\(error)"
            }
        }
        XCTAssertEqual(problem, "dictation has no ear on this Mac yet (Settings › Dictation)")
    }
}

final class DraftModelsConsentTests: XCTestCase {
    func testAutomaticFetchesNothingUntilAccepted() {
        let host = EarHost()
        host.mayFetch = { false }
        host.configure("")
        host.fetchNow()
        XCTAssertNil(host.download.model, "nothing on its way before the yes")
        XCTAssertNil(host.cleanupDownload.model)
    }

    func testTheCardSaysTheModelsRunOnThisMac() throws {
        let consent = EditorConsent(tag: EditorConsent.draftTag, sentence: EditorConsent.draftSentence)
        var shown: (sentence: String, detail: String?, rows: [GuideRow])?
        var declined = 0
        consent.present = { shown = ($0, $1, $2) }
        consent.isShowing = { shown != nil }
        consent.clear = { shown = nil }
        consent.declined = { declined += 1 }
        consent.ask(detail: "About 3.1 GB, downloaded once in the background")
        let card = try XCTUnwrap(shown)
        XCTAssertTrue(card.sentence.contains("on this Mac"), card.sentence)
        XCTAssertFalse(card.sentence.hasSuffix("."))
        XCTAssertEqual(card.rows.map(\.label), ["Accept", "Decline"])
        XCTAssertNotEqual(consent.tag, EditorConsent.tag, "the editor's card and the draft's are told apart")
        XCTAssertTrue(consent.dismiss())
        XCTAssertEqual(declined, 1)
    }

    func testTurningTheDownloadDownKeepsSpeakAndLeavesAWayBack() throws {
        let tree = try XCTUnwrap(Json.setting([:], path: ["draft", "model"], to: .string("apple")))
        XCTAssertEqual(tree["draft"]?.table?["model"]?.string, "apple")
        let host = EarHost()
        XCTAssertNil(host.offeredSize, "nothing was turned down")
        host.configure("apple")
        XCTAssertFalse(host.needsDownload, "a no is not asked again")
        guard EditorEngine.physicalGB >= EarTier.small.memoryNeeded else { return }
        let size = try XCTUnwrap(host.offeredSize)
        var machine = SettingsModel.MachineState()
        func speak() -> SettingsModel.Section? {
            SettingsModel.catalog(config: Config(), machine: machine).first { $0.name == "Speak" }
        }
        XCTAssertNil(speak()?.rows.first { $0.title == "Dictation model" })
        machine.draftModelsOffered = size
        let row = try XCTUnwrap(speak()?.rows.first { $0.title == "Dictation model" })
        XCTAssertEqual(row.action?.id, "download-draft-models")
        XCTAssertTrue(row.detail?.contains(size) ?? false)
    }

    func testTheYesIsRememberedOnThisMac() {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("state-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let store = SealedFixture.stateStore(file)
        XCTAssertFalse(store.draftModelsConsented)
        store.setDraftModelsConsent(Date())
        let again = SealedFixture.stateStore(file)
        again.load()
        XCTAssertTrue(again.draftModelsConsented)
    }
}
