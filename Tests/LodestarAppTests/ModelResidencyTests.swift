import AppKit
@testable import lodestar
@testable import LodestarCore
@testable import LodestarDraft
@testable import LodestarEars
@testable import LodestarEditor
@testable import LodestarLanguage
@testable import LodestarShell
import StoicTesting
import XCTest

final class ModelResidencyTests: XCTestCase {
    private struct Tagged: EditorBackend {
        let engine: EditorEngine
        func respond(to sentence: String, instructions _: String) async throws -> String {
            "\(engine.rawValue): \(sentence)"
        }

        func rewrite(_ text: String, prompt _: IntentPass.Prompt) async throws -> String {
            "\(engine.rawValue): \(text)"
        }
    }

    private final class Loads: @unchecked Sendable {
        private let lock = NSLock()
        private var _entered: [EditorEngine] = []
        private var parked: Set<EditorEngine>
        private var waiting: [EditorEngine: [CheckedContinuation<Void, Never>]] = [:]
        private var inside = 0
        private var _mostInside = 0
        init(parking engines: Set<EditorEngine> = []) {
            parked = engines
        }

        var entered: [EditorEngine] {
            lock.withLock { _entered }
        }

        var mostInside: Int {
            lock.withLock { _mostInside }
        }

        func park(_ engine: EditorEngine) {
            lock.withLock { _ = parked.insert(engine) }
        }

        func count(_ engine: EditorEngine) -> Int {
            lock.withLock { _entered.filter { $0 == engine }.count }
        }

        var total: Int {
            lock.withLock { _entered.count }
        }

        func load(_ engine: EditorEngine) async -> any EditorBackend {
            let wait = lock.withLock { () -> Bool in
                _entered.append(engine)
                inside += 1
                _mostInside = max(_mostInside, inside)
                return parked.contains(engine)
            }
            defer { lock.withLock { inside -= 1 } }
            if wait {
                await withCheckedContinuation { continuation in
                    let through = lock.withLock { () -> Bool in
                        if parked.contains(engine) {
                            waiting[engine, default: []].append(continuation)
                        }
                        return !parked.contains(engine)
                    }
                    if through {
                        continuation.resume()
                    }
                }
            }
            return Tagged(engine: engine)
        }

        func open(_ engine: EditorEngine) {
            let all = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
                parked.remove(engine)
                defer { waiting[engine] = [] }
                return waiting[engine] ?? []
            }
            all.forEach { $0.resume() }
        }
    }

    final class TestTime: @unchecked Sendable {
        private let lock = NSLock()
        private var _now = Date()
        var now: Date {
            lock.withLock { _now }
        }

        func advance(by seconds: TimeInterval) {
            lock.withLock { _now = _now.addingTimeInterval(seconds) }
        }

        var clock: Clock {
            Clock(now: { [self] in now }, after: { _, _ in })
        }
    }

    private final class Clears: @unchecked Sendable {
        private let lock = NSLock()
        private var _count = 0
        var count: Int {
            lock.withLock { _count }
        }

        func note() {
            lock.withLock { _count += 1 }
        }
    }

    private func model(_ loads: Loads, engine: EditorEngine = .standard, clears: Clears? = nil,
                       clock: TestTime? = nil, idleRelease: TimeInterval = 3600) -> EditorModel
    {
        EditorModel(engine: engine, idleRelease: idleRelease, answerDeadline: 8, gateWait: 3, loadDeadline: 60,
                    stuckAfter: 20, gate: MLXGate(),
                    loader: { engine in await loads.load(engine) },
                    clearCache: { clears?.note() },
                    holdClock: { clock?.now ?? Date() },
                    memoryLevel: { .normal })
    }

    private let prompt = IntentPass.Prompt(instructions: "", examples: [])

    private func eventually(_ what: String, _ condition: () -> Bool) async {
        for _ in 0 ..< 500 {
            if condition() {
                return
            }
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("never: \(what)")
    }

    private func window() async {
        try? await Task.sleep(for: .milliseconds(300))
    }

    func testAnIdleModelIsLetGoWhenTheClockReachesItsTimeAndNotBefore() async {
        let clock = TestClock()
        await withTestAmbient(clock: clock) {
            let clears = Clears()
            let model = model(Loads(), clears: clears)
            await model.prepare()
            await eventually("the idle wait is a sleeper on the clock") { clock.sleeperCount == 1 }
            await clock.advance(by: .seconds(3599))
            await window()
            var state = await model.state
            XCTAssertEqual(state, .ready, "a second short of the hour")
            XCTAssertEqual(clears.count, 0)
            await clock.advance(by: .seconds(1))
            await eventually("the weights go at the hour") { clears.count == 1 }
            state = await model.state
            XCTAssertEqual(state, .unloaded)
        }
    }

    func testUseStartsTheIdleHourAgainAndLeavesNoWaitBehind() async {
        let clock = TestClock()
        await withTestAmbient(clock: clock) {
            let clears = Clears()
            let model = model(Loads(), clears: clears)
            await model.prepare()
            await eventually("the idle wait is a sleeper on the clock") { clock.sleeperCount == 1 }
            await clock.advance(by: .seconds(3000))
            let answer = await model.correct("Their going.")
            XCTAssertEqual(answer, "standard: Their going.")
            await eventually("one wait again, the first one cancelled") { clock.sleeperCount == 1 }
            await clock.advance(by: .seconds(3599))
            await window()
            var state = await model.state
            XCTAssertEqual(state, .ready, "an hour after the first wait began, three thousand seconds after the question's")
            XCTAssertEqual(clears.count, 0)
            await clock.advance(by: .seconds(1))
            await eventually("the weights go an hour after the use") { clears.count == 1 }
            state = await model.state
            XCTAssertEqual(state, .unloaded)
        }
    }

    @MainActor func testAReleaseDuringALoadLeavesTheWeightsUnloaded() async {
        let loads = Loads(parking: [.standard])
        let model = model(loads)
        let loading = Task { await model.prepare() }
        await eventually("the load begins") { loads.count(.standard) == 1 }
        await model.release(reason: "memory pressure")
        loads.open(.standard)
        await loading.value
        let state = await model.state
        XCTAssertEqual(state, .unloaded, "the release was asked for while the weights loaded")
        let kept = await model.rewrite("Their going.", prompt: prompt)
        XCTAssertNil(kept, "and the model holds no backend to answer with")
    }

    @MainActor func testAReleaseDuringALoadStillLetsTheQuestionsWaitingOnItReturn() async {
        let loads = Loads(parking: [.standard])
        let model = model(loads)
        let asking = Task { await model.correct("Their going.") }
        await eventually("the load begins") { loads.count(.standard) == 1 }
        await model.release(reason: "memory pressure")
        loads.open(.standard)
        let answer = await asking.value
        XCTAssertNil(answer, "a question that waited before the release gets nothing from the load")
        let state = await model.state
        XCTAssertEqual(state, .unloaded)
        XCTAssertEqual(model.ability, .able, "a load nobody wanted is not a model that cannot answer")
    }

    func testWeightsThatLoadedUnwantedHaveTheirCacheCleared() async {
        let loads = Loads(parking: [.standard])
        let clears = Clears()
        let model = model(loads, clears: clears)
        let loading = Task { await model.prepare() }
        await eventually("the load begins") { loads.count(.standard) == 1 }
        await model.release(reason: "memory pressure")
        XCTAssertEqual(clears.count, 0, "nothing to clear while they load")
        loads.open(.standard)
        await loading.value
        await eventually("the cache is cleared") { clears.count == 1 }
    }

    func testWeightsOfAnEngineChangedAwayFromHaveTheirCacheCleared() async {
        let loads = Loads(parking: [.standard])
        let clears = Clears()
        let model = model(loads, clears: clears)
        let loading = Task { await model.prepare() }
        await eventually("the load begins") { loads.count(.standard) == 1 }
        await model.setEngine(.full)
        loads.open(.standard)
        await loading.value
        await eventually("the cache is cleared") { clears.count == 1 }
        let state = await model.state
        XCTAssertEqual(state, .unloaded, "no load is left standing as loading")
    }

    func testMinimalHoldsNoMLXMemoryToClearWhenDropped() async {
        let loads = Loads(parking: [.minimal])
        let clears = Clears()
        let model = model(loads, engine: .minimal, clears: clears)
        let loading = Task { await model.prepare() }
        await eventually("the load begins") { loads.count(.minimal) == 1 }
        await model.release(reason: "memory pressure")
        loads.open(.minimal)
        await loading.value
        await window()
        XCTAssertEqual(clears.count, 0)
    }

    func testAnUnwantedLoadThatFailsIsNotAFailure() async {
        let gate = MLXGate()
        let latch = Loads(parking: [.standard])
        let model = EditorModel(engine: .standard, idleRelease: 3600, answerDeadline: 8, gateWait: 3, loadDeadline: 60,
                                stuckAfter: 20, gate: gate,
                                loader: { engine in
                                    _ = await latch.load(engine)
                                    throw EditorModelError.missing(engine)
                                },
                                clearCache: {}, memoryLevel: { .normal })
        let loading = Task { await model.prepare() }
        await eventually("the load begins") { latch.count(.standard) == 1 }
        await model.release(reason: "memory pressure")
        latch.open(.standard)
        await loading.value
        let state = await model.state
        XCTAssertEqual(state, .unloaded)
        XCTAssertEqual(model.ability, .able)
    }

    func testAQuestionAfterAReleaseWantsTheRunningLoadAgain() async {
        let loads = Loads(parking: [.standard])
        let model = model(loads)
        let loading = Task { await model.prepare() }
        await eventually("the load begins") { loads.count(.standard) == 1 }
        await model.release(reason: "idle")
        let asking = Task { await model.correct("Their going.") }
        await window()
        loads.open(.standard)
        let answer = await asking.value
        await loading.value
        XCTAssertEqual(answer, "standard: Their going.")
        XCTAssertEqual(loads.entered, [.standard], "a second copy of the weights never began to load")
        let state = await model.state
        XCTAssertEqual(state, .ready)
    }

    func testAQuestionAfterAReleaseDuringAHoldDoesNotWantTheLoadAgain() async {
        let clock = TestTime()
        let loads = Loads(parking: [.standard])
        let model = model(loads, clock: clock)
        let loading = Task { await model.prepare() }
        await eventually("the load begins") { loads.count(.standard) == 1 }
        model.memoryHold.pressed(at: clock.now)
        await model.release(reason: "memory pressure")
        let answer = await model.correct("Their going.")
        XCTAssertNil(answer)
        loads.open(.standard)
        await loading.value
        let state = await model.state
        XCTAssertEqual(state, .unloaded)
        XCTAssertEqual(loads.entered, [.standard])
    }

    @MainActor func testAQuestionAfterAnEngineChangeIsNotAnsweredByTheOldEngine() async {
        let loads = Loads(parking: [.standard])
        let model = model(loads)
        let loading = Task { await model.prepare() }
        await eventually("the first load begins") { loads.count(.standard) == 1 }
        await model.setEngine(.full)
        let asking = Task { await model.correct("Their going.") }
        await window()
        loads.open(.standard)
        let answer = await asking.value
        await loading.value
        XCTAssertNotEqual(answer, "standard: Their going.", "the standard model answered a question put to Full")
        XCTAssertEqual(answer, "full: Their going.")
    }

    func testQuestionsForAnotherEngineWaitForTheRunningLoadAndShareOne() async {
        let loads = Loads(parking: [.standard])
        let model = model(loads)
        let loading = Task { await model.prepare() }
        await eventually("the first load begins") { loads.count(.standard) == 1 }
        await model.setEngine(.full)
        let asking = (0 ..< 3).map { number in Task { await model.correct("Their going \(number).") } }
        await window()
        XCTAssertEqual(loads.entered, [.standard], "Full waits for the load that is running")
        loads.open(.standard)
        var answers: [String?] = []
        for question in asking {
            await answers.append(question.value)
        }
        await loading.value
        XCTAssertEqual(answers, (0 ..< 3).map { "full: Their going \($0)." })
        XCTAssertEqual(loads.entered, [.standard, .full], "one load for Full, shared")
        XCTAssertEqual(loads.mostInside, 1, "never two loads at once")
    }

    private final class World {
        let loads: Loads
        let model: EditorModel
        let clock = TestTime()
        let source = FakeFieldSource()
        let controller: EditorController

        init(_ loads: Loads = Loads(), test: ModelResidencyTests) {
            self.loads = loads
            model = test.model(loads, clock: clock)
            controller = EditorController(source: source, queue: DispatchQueue(label: "test.residency.ax"),
                                          proofreader: model, drawing: FakeMarksDrawing(), hover: nil,
                                          clock: clock.clock, polls: false, modelReady: { $0.usesModel },
                                          memoryLevel: { .normal })
            controller.frontmostApp = { (4242, "com.apple.TextEdit", "TextEdit") }
            controller.apply(enabled: true, engine: .standard, language: "en_US", vocabulary: [], skipApps: [])
        }

        func type(_ text: String) async {
            let field = EditorRig.field(text)
            source.field = field
            for _ in 0 ..< 6 {
                clock.advance(by: 2)
                controller.receive(source.field)
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
    }

    private func dictate(_ world: World) -> EarHost {
        let host = EarHost()
        host.hasCleanup = { _ in true }
        host.install(ear: SlowEar(loaded: true), tier: .max)
        host.sharesEditor = { _ in true }
        let proofreader = world.controller.proofreader
        host.prepareShared = { Task { await proofreader.prepare() } }
        host.warm()
        return host
    }

    @MainActor func testDictationStartingDuringAHoldDoesNotLoadTheWeights() async {
        let world = World(test: self)
        world.controller.memoryPressure()
        await window()
        _ = dictate(world)
        await window()
        XCTAssertEqual(world.loads.entered, [], "warm() reached prepare() and the weights loaded in the middle of the hold")
    }

    @MainActor func testDictationStartingWithNoHoldLoadsTheWeights() async {
        let world = World(test: self)
        _ = dictate(world)
        await eventually("the weights load") { world.loads.count(.standard) == 1 }
    }

    @MainActor func testTheDraftsEditorReadingASentenceDuringAHoldDoesNotLoadTheWeights() async {
        let world = World(test: self)
        world.controller.memoryPressure()
        await window()
        let editor = DraftEditor(proofreader: world.model, clock: world.clock.clock)
        editor.apply(enabled: true, engine: .standard, language: "en_US", vocabulary: [], modelReady: true)
        let text = "Their going to push it."
        _ = editor.textChanged(text, caret: (text as NSString).length, ghost: false)
        await window()
        XCTAssertEqual(world.loads.entered, [], "drain() asked the model for a sentence and the weights loaded in the middle of the hold")
        withExtendedLifetime(editor) {}
    }

    @MainActor func testTheDraftsEditorReadingASentenceWithNoHoldLoadsTheWeights() async {
        let world = World(test: self)
        let editor = DraftEditor(proofreader: world.model, clock: world.clock.clock)
        editor.apply(enabled: true, engine: .standard, language: "en_US", vocabulary: [], modelReady: true)
        let text = "Their going to push it."
        _ = editor.textChanged(text, caret: (text as NSString).length, ghost: false)
        await eventually("the weights load") { world.loads.count(.standard) == 1 }
        withExtendedLifetime(editor) {}
    }

    @MainActor func testTypingInAFieldDuringAHoldDoesNotLoadTheWeights() async {
        let world = World(test: self)
        world.controller.memoryPressure()
        await window()
        await world.type("Their going to push it.")
        XCTAssertEqual(world.loads.entered, [])
    }

    @MainActor func testTypingInAFieldWithNoHoldLoadsTheWeights() async {
        let world = World(test: self)
        await world.type("Their going to push it.")
        await eventually("the weights load") { world.loads.count(.standard) == 1 }
    }

    func testNothingLoadsTheWeightsDuringAHold() async {
        let clock = TestTime()
        let loads = Loads()
        let model = model(loads, clock: clock)
        model.memoryHold.pressed(at: clock.now)
        await model.prepare()
        let answer = await model.correct("Their going.")
        XCTAssertNil(answer)
        XCTAssertEqual(loads.entered, [])
        let state = await model.state
        XCTAssertEqual(state, .unloaded, "waiting is not failing")
        XCTAssertEqual(model.ability, .able)
        clock.advance(by: ModelHold.quiet)
        let later = await model.correct("Their going.")
        XCTAssertEqual(later, "standard: Their going.", "and once the hold is over, the weights load")
        XCTAssertEqual(loads.entered, [.standard])
    }

    func testABackendAlreadyLoadedAnswersDuringAHold() async {
        let clock = TestTime()
        let loads = Loads()
        let model = model(loads, clock: clock)
        await model.prepare()
        model.memoryHold.pressed(at: clock.now)
        let answer = await model.correct("Their going.")
        XCTAssertEqual(answer, "standard: Their going.")
        XCTAssertEqual(loads.entered, [.standard])
    }

    func testTheHoldSaysItsStartAndItsEndOnce() {
        final class Lines: @unchecked Sendable {
            private let lock = NSLock()
            private var all: [String] = []
            func add(_ line: String) {
                lock.withLock { all.append(line) }
            }

            var held: [String] {
                lock.withLock { all.filter { $0.contains("editor held=") } }
            }
        }
        let lines = Lines()
        Log.listener = { lines.add($0) }
        defer { Log.listener = nil }
        let hold = EditorHold()
        let start = Date()
        hold.pressed(at: start)
        for _ in 0 ..< 5 {
            XCTAssertTrue(hold.holds(at: start.addingTimeInterval(1), level: .normal))
        }
        for _ in 0 ..< 5 {
            XCTAssertFalse(hold.holds(at: start.addingTimeInterval(ModelHold.quiet), level: .normal))
        }
        let said = lines.held
        XCTAssertEqual(said.count, 2, "\(said)")
        XCTAssertTrue(said.first?.contains("memory pressure") == true, "\(said)")
        XCTAssertTrue(said.last?.contains("over") == true, "\(said)")
    }

    @MainActor func testAHeldQuestionIsNotRecordedAsUnansweredByTheDraft() async {
        let loads = Loads()
        let world = World(loads, test: self)
        let editor = DraftEditor(proofreader: world.model, clock: world.clock.clock, memoryLevel: { .normal })
        editor.apply(enabled: true, engine: .standard, language: "en_US", vocabulary: [], modelReady: true)
        let text = "Their going to push it."
        let caret = (text as NSString).length
        for round in 1 ... 3 {
            loads.park(.standard)
            _ = editor.textChanged(text, caret: caret, ghost: false)
            await eventually("round \(round): the load begins") { loads.count(.standard) == round }
            world.controller.memoryPressure()
            await window()
            loads.open(.standard)
            await window()
            world.clock.advance(by: ModelHold.quiet)
        }
        _ = editor.textChanged(text, caret: caret, ghost: false)
        await eventually("asked once the hold was over") { loads.count(.standard) == 4 }
        withExtendedLifetime(editor) {}
    }

    @MainActor func testAHeldQuestionIsNotCountedAsSilenceByTheField() async {
        let loads = Loads()
        let world = World(loads, test: self)
        var flashes: [String] = []
        world.controller.flash = { flashes.append($0) }
        for round in 1 ... EditorController.silentAfter {
            loads.park(.standard)
            await world.type("Their going to push change \(round).")
            await eventually("round \(round): the load begins") { loads.count(.standard) >= round }
            world.controller.memoryPressure()
            await window()
            loads.open(.standard)
            await window()
            world.clock.advance(by: ModelHold.quiet)
        }
        XCTAssertEqual(flashes, [], "held away is not silent")
    }

    @MainActor func testMemoryPressureDuringTheEarlyLoadLeavesTheWeightsUnloaded() async {
        let loads = Loads(parking: [.standard])
        let world = World(loads, test: self)
        let early = Task { await world.model.prepare() }
        await eventually("the early load begins") { loads.count(.standard) == 1 }
        world.controller.memoryPressure()
        await window()
        loads.open(.standard)
        await early.value
        let state = await world.model.state
        XCTAssertEqual(state, .unloaded, "the warning came while the weights loaded, and they were kept")
    }

    @MainActor func testSwitchingTheEditorOffDuringTheEarlyLoadLeavesTheWeightsUnloaded() async {
        let loads = Loads(parking: [.standard])
        let world = World(loads, test: self)
        let early = Task { await world.model.prepare() }
        await eventually("the early load begins") { loads.count(.standard) == 1 }
        world.controller.apply(enabled: false, engine: .standard, language: "en_US", vocabulary: [], skipApps: [])
        await window()
        loads.open(.standard)
        await early.value
        let state = await world.model.state
        XCTAssertEqual(state, .unloaded, "the editor went off while the weights loaded, and they were kept")
    }
}
