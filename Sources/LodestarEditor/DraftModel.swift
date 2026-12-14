import Foundation
import LodestarCore
import LodestarEars
import LodestarLanguage
import Stoic

package enum CleanupModel: String, CaseIterable {
    case gemma
    case qwen36

    var name: String {
        switch self {
        case .gemma: "Gemma 4 E2B"
        case .qwen36: "Qwen3.6 35B"
        }
    }

    package var manifest: EditorManifest {
        switch self {
        case .gemma: .standard
        case .qwen36: .full
        }
    }

    package var editorEngine: EditorEngine {
        switch self {
        case .gemma: .standard
        case .qwen36: .full
        }
    }

    var additionalContext: [String: Bool] {
        self == .gemma ? [:] : ["enable_thinking": false]
    }
}

package extension EarTier {
    var cleanup: CleanupModel? {
        switch self {
        case .apple, .small: nil
        case .standard, .full: .gemma
        case .max: .qwen36
        }
    }
}

package actor DraftModel {
    package typealias Loader = @Sendable (CleanupModel) async throws -> any EditorBackend
    package nonisolated let model: CleanupModel
    private var backend: (any EditorBackend)?
    private var loading: Task<Void, Never>?
    private var warmed: Set<IntentPass.Prompt> = []
    private let loader: Loader
    private let clearCache: @Sendable () -> Void
    private let calls: ModelCalls
    let loadDeadline: TimeInterval
    nonisolated let memoryHold = EditorHold(subsystem: "intent")
    private let holdClock: @Sendable () -> Date
    private let memoryLevel: @Sendable () -> MemoryLevel

    package init(model: CleanupModel, loadDeadline: TimeInterval = 60, stuckAfter: TimeInterval = ModelCalls.defaultStuckAfter,
                 gate: MLXGate = .shared, loader: @escaping Loader = DraftModel.load,
                 clearCache: @escaping @Sendable () -> Void = {},
                 holdClock: @escaping @Sendable () -> Date = { Moment.now.date },
                 memoryLevel: @escaping @Sendable () -> MemoryLevel = { .current })
    {
        self.model = model
        self.holdClock = holdClock
        self.memoryLevel = memoryLevel
        self.loadDeadline = loadDeadline
        calls = ModelCalls(name: "intent.model", gate: gate, stuckAfter: stuckAfter)
        self.loader = loader
        self.clearCache = clearCache
    }

    package static let load: Loader = { model in
        guard let directory = EditorModels.directory(for: model.manifest) else {
            throw EditorModelError.unavailable("\(model.name) is not on this Mac")
        }
        return try await EditorModel.load(fromDirectory: directory, label: model.rawValue,
                                          additionalContext: model.additionalContext)
    }

    var isLoaded: Bool {
        backend.map { !$0.isLost } ?? false
    }

    package nonisolated func memoryPressed() {
        memoryHold.pressed(at: holdClock())
    }

    package func load() async {
        recoverIfStuck()
        dropIfLost()
        if backend != nil {
            return
        }
        if memoryHold.holds(at: holdClock(), level: memoryLevel()) {
            return
        }
        if let loading {
            await loading.value; return
        }
        let began = ContinuousClock.now
        let model = model
        let loader = loader
        let calls = calls
        let clear = clearCache
        let deadline = loadDeadline
        // Store inside the task: a second awaiter may resume before the starter and find nothing loaded.
        let task = Task { () in
            let asked = await calls.ask(deadline: deadline, wait: deadline) { () -> Result<any EditorBackend, Error>? in
                calls.clearIfPending(clear)
                do { return try await .success(loader(model)) } catch { return .failure(error) }
            }
            var loaded: (any EditorBackend)?
            switch asked {
            case let .answer(.success(backend)): loaded = backend
            case let .answer(.failure(error)):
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

    private func recoverIfStuck() {
        let lost = calls.recoverIfStuck()
        guard lost > 0 else { return }
        backend = nil
        warmed = []
        calls.clearCacheSoon(clearCache)
        Log.info("intent", ["model": model.rawValue, "recovered": "the model stopped answering", "generations": lost])
    }

    private func dropIfLost() {
        guard let backend, backend.isLost else { return }
        self.backend = nil
        warmed = []
        calls.backendReplaced()
        Log.info("intent", ["model": model.rawValue, "lost": "the models service ended"])
    }

    package func rewrite(_ text: String, prompt: IntentPass.Prompt) async -> String? {
        recoverIfStuck()
        dropIfLost()
        guard let backend else { return nil }
        if !warmed.contains(prompt) {
            let reading = calls.generation
            let read = await calls.ask(deadline: EditorModel.warmDeadline, wait: EditorModel.warmWait) {
                await (try? backend.warm(prompt)).map { true }
            }
            guard read.value != nil, calls.generation == reading else { return nil }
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

    package func release() {
        guard backend != nil else { return }
        backend = nil
        warmed = []
        calls.clearCacheSoon(clearCache)
        calls.backendReplaced()
        Log.info("intent", ["model": model.rawValue, "released": true])
    }
}
