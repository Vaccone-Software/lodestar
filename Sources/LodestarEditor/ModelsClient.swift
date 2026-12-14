import Foundation
import LodestarCore
import LodestarEars
import LodestarLanguage
import Stoic
import StoicXPC
import Synchronization

enum ModelsError: Error, CustomStringConvertible {
    case interrupted
    case unreadable
    case timedOut(String)
    case unavailable(String)

    var description: String {
        switch self {
        case .interrupted: "the models service ended before it answered"
        case .unreadable: "the models service answered something unreadable"
        case let .timedOut(what): what
        case let .unavailable(why): "the models service is unavailable: \(why)"
        }
    }
}

package final class ModelsClient: Sendable {
    package static let shared = ModelsClient()

    let peer: XPCPeer

    private struct Resident {
        var handles: [String: Int] = [:]
        var ear: Int?
        var earLoads = 0
        var earUnloads = 0
    }

    private let resident = Mutex(Resident())

    private let releases = ResidencyLane()
    private let earUnloads = ResidencyLane()

    init(peer: XPCPeer = XPCPeer(service: Models.serviceName, build: Build.id)) {
        self.peer = peer
    }

    var run: Int? {
        peer.run?.number
    }

    var holds: Bool {
        guard let live = run else { return false }
        return resident.withLock { $0.handles.values.contains(live) || $0.ear == live }
    }

    func loadLanguageModel(_ spec: LanguageModelSpec) async throws -> ServiceLanguageModel {
        await releases.settled()
        let handle = try await call(ModelsAPI.loadLanguageModel, spec)
        let run = run
        resident.withLock { resident in
            guard let run else { return }
            resident.handles = resident.handles.filter { $0.value == run }
            resident.handles[handle] = run
        }
        return ServiceLanguageModel(client: self, handle: handle, run: run, label: spec.label)
    }

    func respond(_ handle: String, to sentence: String, instructions: String) async throws -> String {
        try await call(ModelsAPI.respond, ModelsGenerate(
            handle: handle, text: sentence, prompt: IntentPass.Prompt(instructions: instructions, examples: []),
        ))
    }

    func score(_ handle: String, _ answers: [String], to text: String, instructions: String) async throws -> [Double] {
        try await call(ModelsAPI.score, ModelsScore(
            handle: handle, text: text, answers: answers, prompt: IntentPass.Prompt(instructions: instructions, examples: []),
        ))
    }

    func rewrite(_ handle: String, _ text: String, prompt: IntentPass.Prompt) async throws -> String {
        try await call(ModelsAPI.rewrite, ModelsGenerate(handle: handle, text: text, prompt: prompt))
    }

    func warm(_ handle: String, prompt: IntentPass.Prompt) async throws {
        _ = try await call(ModelsAPI.warm, ModelsGenerate(handle: handle, text: "", prompt: prompt))
    }

    func release(_ handle: String, run: Int?) {
        let held = resident.withLock { $0.handles.removeValue(forKey: handle) != nil }
        guard held, let run, run == self.run else { return }
        let peer = peer
        releases.run {
            await Log.attempt("models: could not tell the service to release a language model") {
                try await peer.call(ModelsAPI.releaseLanguageModel, handle, ifRunning: true)
            }
        }
    }

    func released() async {
        await releases.settled()
    }

    func loadEar(_ spec: EarSpec) async throws -> Int? {
        await earUnloads.settled()
        let asked = resident.withLock { resident -> Int in
            resident.earLoads += 1
            return resident.earUnloads
        }
        defer { resident.withLock { $0.earLoads -= 1 } }
        _ = try await call(ModelsAPI.loadEar, spec)
        let run = run
        let orphaned = resident.withLock { resident -> Bool in
            if resident.earUnloads == asked {
                resident.ear = run
                return false
            }
            return resident.earLoads == 1
        }
        if orphaned {
            sendUnload()
        }
        return run
    }

    func transcribe(_ samples: [Float], context: [String]) async throws -> Heard {
        try await call(ModelsAPI.transcribe, EarTranscribe(samples: Models.bytes(samples), context: context))
    }

    func unloadEar() {
        let (held, loading) = resident.withLock { resident -> (Int?, Bool) in
            defer {
                resident.ear = nil
                resident.earUnloads += 1
            }
            return (resident.ear, resident.earLoads > 0)
        }
        guard let run, loading || held == run else { return }
        sendUnload()
    }

    private func sendUnload() {
        let peer = peer
        earUnloads.run {
            await Log.attempt("models: could not tell the service to unload the ear") {
                try await peer.call(ModelsAPI.unloadEar, XPCEmpty(), ifRunning: true)
            }
        }
    }

    package func memoryReading(timeout: TimeInterval = 1) -> ModelsStats? {
        guard holds else { return nil }
        let answer = Mailbox<ModelsStats?>()
        Task {
            await answer.put(try? withTimeout(.seconds(timeout)) { try await self.stats(ifRunning: true) })
        }
        return answer.take(within: timeout + 1) ?? nil
    }

    func stats(ifRunning: Bool = false) async throws -> ModelsStats {
        try await call(ModelsAPI.stats, XPCEmpty(), ifRunning: ifRunning)
    }

    package func check() async throws -> ModelsCheck {
        try await call(ModelsAPI.check, XPCEmpty())
    }

    private func call<Request, Reply, Failure>(
        _ method: XPCMethod<Request, Reply, Failure>, _ request: Request, ifRunning: Bool = false,
    ) async throws -> Reply {
        do throws(OperationError<XPCCallError<Failure>>) {
            return try await peer.call(method, request, ifRunning: ifRunning)
        } catch {
            throw Self.mapped(error)
        }
    }

    static func mapped(_ error: OperationError<XPCCallError<some Error & Sendable>>) -> any Error {
        switch error.stop {
        case .cancelled:
            return CancellationError()
        case let .rejected(rejection):
            return rejection.reason == .deadlineExceeded
                ? ModelsError.timedOut("the models service did not answer in time")
                : ModelsError.unavailable("\(rejection)")
        case let .failed(call):
            switch call {
            case let .failed(failure):
                if let failure = failure as? ModelsFailure {
                    return failure == .cancelled ? CancellationError() : failure
                }
                return failure
            case .lost, .ended:
                return ModelsError.interrupted
            case .cancelled:
                return CancellationError()
            case .notRunning:
                return ModelsError.unavailable("it is not running")
            case let .buildMismatch(expected, found):
                return ModelsError.unavailable("it is build \(found) and this app is build \(expected): restart Lodestar")
            case let .unavailable(why):
                return ModelsError.unavailable("\(why)")
            case .refused, .protocolViolation:
                return ModelsError.unreadable
            }
        }
    }

    private final class Mailbox<Value: Sendable>: Sendable {
        private let value = Mutex<Value?>(nil)
        private let ready = DispatchSemaphore(value: 0)
        func put(_ value: Value) {
            self.value.withLock { $0 = value }
            ready.signal()
        }

        func take(within timeout: TimeInterval) -> Value? {
            guard ready.wait(timeout: .now() + timeout) == .success else { return nil }
            return value.withLock { $0 }
        }
    }
}

final class ServiceLanguageModel: EditorBackend, Sendable {
    let client: ModelsClient
    let handle: String
    let run: Int?
    let label: String
    private let refused = Mutex(false)

    init(client: ModelsClient, handle: String, run: Int?, label: String) {
        self.client = client
        self.handle = handle
        self.run = run
        self.label = label
    }

    var isLost: Bool {
        refused.withLock { $0 } || run == nil || client.run != run
    }

    func respond(to sentence: String, instructions: String) async throws -> String {
        try await asked { try await self.client.respond(self.handle, to: sentence, instructions: instructions) }
    }

    func rewrite(_ text: String, prompt: IntentPass.Prompt) async throws -> String {
        try await asked { try await self.client.rewrite(self.handle, text, prompt: prompt) }
    }

    var scores: Bool {
        true
    }

    func likelihoods(of answers: [String], to text: String, instructions: String) async throws -> [Double] {
        try await asked { try await self.client.score(self.handle, answers, to: text, instructions: instructions) }
    }

    func warm(_ prompt: IntentPass.Prompt) async throws {
        try await asked { try await self.client.warm(self.handle, prompt: prompt) }
    }

    private func asked<T>(_ work: () async throws -> T) async throws -> T {
        do {
            return try await work()
        } catch ModelsFailure.notLoaded {
            refused.withLock { $0 = true }
            throw ModelsFailure.notLoaded
        }
    }

    deinit { client.release(handle, run: run) }
}

package final class ServiceEar: SettlingEar, Sendable {
    package let name: String
    let folder: URL
    private let client: ModelsClient
    private let gate: MLXGate
    let loadDeadline: TimeInterval
    let phraseDeadline: TimeInterval
    private struct Loading {
        var wanted = false
        var loadedRun: Int?
    }

    private let loading = Mutex(Loading())

    package init(name: String, folder: URL, client: ModelsClient = .shared, gate: MLXGate = .shared,
                 loadDeadline: TimeInterval = 120, phraseDeadline: TimeInterval = 30)
    {
        self.name = name
        self.folder = folder
        self.client = client
        self.gate = gate
        self.loadDeadline = loadDeadline
        self.phraseDeadline = phraseDeadline
    }

    package var isLoaded: Bool {
        let loaded = loading.withLock { $0.loadedRun }
        return loaded != nil && loaded == client.run
    }

    package func load() async throws {
        loading.withLock { $0.wanted = true }
        let spec = EarSpec(name: name, directory: folder.path)
        let run = try await laned(loadDeadline, "the ear did not load") { try await self.client.loadEar(spec) }
        loading.withLock {
            if $0.wanted {
                $0.loadedRun = run
            }
        }
    }

    package func transcribe(_ samples: [Float], context: [String]) async throws -> Heard {
        if !isLoaded {
            guard loading.withLock({ $0.wanted }) else { throw ModelsFailure.notLoaded }
            Log.info("draft", ["ear": name, "loading again": "the models service started afresh"])
            try await load()
        }
        do {
            return try await laned(phraseDeadline, "the ear did not hear a phrase") {
                try await self.client.transcribe(samples, context: context)
            }
        } catch ModelsFailure.notLoaded {
            loading.withLock { $0.loadedRun = nil }
            throw ModelsFailure.notLoaded
        }
    }

    package func unload() {
        loading.withLock {
            $0.wanted = false
            $0.loadedRun = nil
        }
        client.unloadEar()
    }

    private func laned<T: Sendable>(_ deadline: TimeInterval, _ what: String,
                                    _ work: @escaping @Sendable () async throws -> T) async throws -> T
    {
        guard let permit = await gate.acquire() else { throw CancellationError() }
        defer { gate.release(permit) }
        do {
            return try await withTimeout(.seconds(deadline)) { try await work() }
        } catch ModelsError.timedOut {
            let why = "\(what) in \(Int(deadline)) s"
            Log.error("draft: \(why)")
            throw ModelsError.timedOut(why)
        }
    }
}
