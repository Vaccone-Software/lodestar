import Foundation
import LodestarCore
import LodestarEars
import Stoic

/// The language model dictation asks what was meant (`IntentPass`), one
/// per Speak tier, chosen there and nowhere else: what Write runs never
/// decides it. Measured on the maker's 60 recordings after the full
/// pipeline (6.1% of words wrong), checked: Gemma 4 E2B 4.6%, Qwen3.6 35B
/// 3.9%. Qwen3 1.7B (4.8%) was tried for small Macs and dropped with them:
/// on the hand-written set it got 11 of 28 right against Gemma's 25.
enum CleanupModel: String, CaseIterable {
    case gemma
    case qwen36

    var name: String {
        switch self {
        case .gemma: return "Gemma 4 E2B"
        case .qwen36: return "Qwen3.6 35B"
        }
    }

    var manifest: EditorManifest {
        switch self {
        case .gemma: return .standard
        case .qwen36: return .full
        }
    }

    /// The editor's engine that runs these same weights:
    /// then the two share one copy, on disk and, while both want it, in
    /// memory.
    var editorEngine: EditorEngine {
        switch self {
        case .gemma: return .standard
        case .qwen36: return .full
        }
    }

    /// Qwen thinks unless told not to; a reasoning trace is not a sentence.
    var additionalContext: [String: Bool] {
        self == .gemma ? [:] : ["enable_thinking": false]
    }
}

extension EarTier {
    /// The model this tier writes what was meant with. Apple only has none:
    /// the settler's cue rule is all it does.
    var cleanup: CleanupModel? {
        switch self {
        case .apple, .small: return nil
        case .standard, .full: return .gemma
        case .max: return .qwen36
        }
    }
}

/// The draft's own copy of its model, held as the ear is: loaded when
/// dictation starts, let go when the ear rests. Used only when the editor
/// does not already hold the same weights.
///
/// Its loads, readings and rewrites take the process's MLX lane as the
/// editor's do (`ModelCalls`), so neither reads at the same moment as the
/// other or as the ear, and a generation that never comes back is let go of
/// with its backend rather than wedging the intent pass (and, in the models
/// service, ends it: `ModelsAPI`'s `ifStuck`). A service that ended for any reason
/// leaves the backend lost: the pass asks nothing until the next dictation
/// loads it again.
actor DraftModel {
    typealias Loader = @Sendable (CleanupModel) async throws -> any EditorBackend
    let model: CleanupModel
    private var backend: (any EditorBackend)?
    /// The load on its way. It ends once what it brought is stored, so a
    /// caller that waits on it returns with the model in.
    private var loading: Task<Void, Never>?
    private var warmed: Set<IntentPass.Prompt> = []
    private let loader: Loader
    private let clearCache: @Sendable () -> Void
    private let calls: ModelCalls
    /// A load's own deadline and wait for the GPU, as the editor's.
    let loadDeadline: TimeInterval
    /// A warning sent the weights away: the next dictation does not bring
    /// them straight back (`ModelHold`), as the editor's do not.
    nonisolated let memoryHold = EditorHold(subsystem: "intent")
    private let holdClock: @Sendable () -> Date
    private let memoryLevel: @Sendable () -> MemoryLevel

    init(model: CleanupModel, loadDeadline: TimeInterval = 60, stuckAfter: TimeInterval = ModelCalls.defaultStuckAfter,
         gate: MLXGate = .shared, loader: @escaping Loader = DraftModel.load,
         // The service clears MLX's cache itself when it lets a model go.
         clearCache: @escaping @Sendable () -> Void = {},
         holdClock: @escaping @Sendable () -> Date = { Moment.now.date },
         memoryLevel: @escaping @Sendable () -> MemoryLevel = { .current }) {
        self.model = model
        self.holdClock = holdClock
        self.memoryLevel = memoryLevel
        self.loadDeadline = loadDeadline
        self.calls = ModelCalls(name: "intent.model", gate: gate, stuckAfter: stuckAfter)
        self.loader = loader
        self.clearCache = clearCache
    }

    static let load: Loader = { model in
        guard let directory = EditorModels.directory(for: model.manifest) else {
            throw EditorModelError.unavailable("\(model.name) is not on this Mac")
        }
        return try await EditorModel.load(fromDirectory: directory, label: model.rawValue,
                                          additionalContext: model.additionalContext)
    }

    var isLoaded: Bool { backend.map { !$0.isLost } ?? false }

    /// macOS said memory is short or critical: the hold starts now.
    nonisolated func memoryPressed() {
        memoryHold.pressed(at: holdClock())
    }

    /// Dictation started: the weights load now, once, unless a warning
    /// holds them away.
    func load() async {
        recoverIfStuck()
        dropIfLost()
        if backend != nil { return }
        if memoryHold.holds(at: holdClock(), level: memoryLevel()) { return }
        if let loading { await loading.value; return }
        let began = ContinuousClock.now
        let model = self.model
        let loader = self.loader
        let calls = self.calls
        let clear = self.clearCache
        let deadline = loadDeadline
        // What the load brought is stored inside the task, on this actor,
        // before the task ends. Stored by whoever began it after awaiting the
        // task, a second caller waiting on the same task could be given its
        // turn first (it may well have the higher priority) and return with
        // nothing in yet.
        let task = Task { () -> Void in
            let asked = await calls.ask(deadline: deadline, wait: deadline) { () -> Result<any EditorBackend, Error>? in
                calls.clearIfPending(clear)
                do { return .success(try await loader(model)) } catch { return .failure(error) }
            }
            var loaded: (any EditorBackend)?
            switch asked {
            case .answer(.success(let backend)): loaded = backend
            case .answer(.failure(let error)):
                Log.info("intent", ["model": model.rawValue, "load failed": "\(error)"])
            case .unanswered, .busy:
                Log.info("intent", ["model": model.rawValue, "load failed": "no answer in \(Int(deadline)) seconds"])
            }
            self.loadEnded(with: loaded, began: began)
        }
        loading = task
        await task.value
    }

    private func loadEnded(with loaded: (any EditorBackend)?, began: ContinuousClock.Instant) {
        backend = loaded
        loading = nil
        calls.loadEnded(succeeded: loaded != nil)
        if loaded != nil {
            calls.backendReplaced()
            Log.info("intent", ["model": model.rawValue, "loaded ms": Int(began.secondsElapsed * 1000)])
        }
    }

    /// A generation that overran and has not stopped: its backend goes, and
    /// the next dictation loads another.
    private func recoverIfStuck() {
        let lost = calls.recoverIfStuck()
        guard lost > 0 else { return }
        backend = nil
        warmed = []
        calls.clearCacheSoon(clearCache)
        Log.info("intent", ["model": model.rawValue, "recovered": "the model stopped answering", "generations": lost])
    }

    /// The models service it was loaded in has ended: the next dictation
    /// loads it again.
    private func dropIfLost() {
        guard let backend, backend.isLost else { return }
        self.backend = nil
        warmed = []
        calls.backendReplaced()
        Log.info("intent", ["model": model.rawValue, "lost": "the models service ended"])
    }

    /// As `EditorModel.rewrite`: never a load, the prompt's beginning read
    /// once with no deadline, then the answer under one.
    func rewrite(_ text: String, prompt: IntentPass.Prompt) async -> String? {
        recoverIfStuck()
        dropIfLost()
        guard let backend else { return nil }
        if !warmed.contains(prompt) {
            let reading = calls.generation
            let read = await calls.ask(deadline: EditorModel.warmDeadline, wait: EditorModel.warmWait) {
                (try? await backend.warm(prompt)).map { true }
            }
            guard read.value != nil else { return nil }
            // Let go, or replaced, while it read: the weights that read it
            // are gone, and the next ones read it themselves.
            guard calls.generation == reading else { return nil }
            warmed.insert(prompt)
        }
        let began = ContinuousClock.now
        let answer = await calls.ask(deadline: EditorModel.rewriteDeadline, wait: EditorModel.rewriteWait) {
            try? await backend.rewrite(text, prompt: prompt)
        }.value
        Log.info("intent", ["asked": text.count, "answered": answer != nil,
                            "ms": Int(began.secondsElapsed * 1000), "engine": model.rawValue])
        return answer
    }

    func release() {
        guard backend != nil else { return }
        backend = nil
        warmed = []
        calls.clearCacheSoon(clearCache)
        calls.backendReplaced()
        Log.info("intent", ["model": model.rawValue, "released": true])
    }
}
