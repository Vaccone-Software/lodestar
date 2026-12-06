import Foundation
import Stoic
import StoicXPC

public enum Models {
    public static let serviceName = "com.vaccone.lodestar.models"

    public static let idleExit: Duration = .seconds(10)

    public static func bytes(_ samples: [Float]) -> Data {
        samples.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    public static func samples(_ bytes: Data) -> [Float] {
        bytes.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
    }
}

public extension Backend {
    static let models = Backend.compute("models")

    static let modelsControl = Backend.system("models.control")
}

/// Handle-naming methods are .long: a non-repeatable .brief attempt is shielded from caller cancellation, so deadlines could not stop it.
public enum ModelsAPI {
    public static let stuckAfter: Duration = .seconds(20)
    public static let earStuckAfter: Duration = .seconds(5)

    public static let loadLanguageModel = XPCMethod<LanguageModelSpec, String, ModelsFailure>(
        Backend.models.idempotent("loadLanguageModel", length: .long), ifStuck: .endService(after: stuckAfter),
    )

    public static let respond = XPCMethod<ModelsGenerate, String, ModelsFailure>(
        Backend.models.notRepeatable("respond", length: .long), ifStuck: .endService(after: stuckAfter),
    )

    public static let score = XPCMethod<ModelsScore, [Double], ModelsFailure>(
        Backend.models.notRepeatable("score", length: .long), ifStuck: .endService(after: stuckAfter),
    )

    public static let rewrite = XPCMethod<ModelsGenerate, String, ModelsFailure>(
        Backend.models.notRepeatable("rewrite", length: .long), ifStuck: .endService(after: stuckAfter),
    )

    public static let warm = XPCMethod<ModelsGenerate, XPCEmpty, ModelsFailure>(
        Backend.models.notRepeatable("warm", length: .long), ifStuck: .endService(after: stuckAfter),
    )

    public static let releaseLanguageModel = XPCMethod<String, XPCEmpty, Never>(
        Backend.modelsControl.idempotent("releaseLanguageModel"),
    )

    public static let loadEar = XPCMethod<EarSpec, XPCEmpty, ModelsFailure>(
        Backend.models.idempotent("loadEar", length: .long), ifStuck: .endService(after: earStuckAfter),
    )

    public static let transcribe = XPCMethod<EarTranscribe, Heard, ModelsFailure>(
        Backend.models.notRepeatable("transcribe", length: .long), ifStuck: .endService(after: earStuckAfter),
    )

    public static let unloadEar = XPCMethod<XPCEmpty, XPCEmpty, Never>(
        Backend.modelsControl.idempotent("unloadEar"),
    )

    public static let stats = XPCMethod<XPCEmpty, ModelsStats, Never>(
        Backend.modelsControl.readOnly("stats"),
    )

    public static let check = XPCMethod<XPCEmpty, ModelsCheck, ModelsFailure>(
        Backend.models.readOnly("check", length: .long),
    )
}

public struct LanguageModelSpec: Codable, Sendable, Hashable {
    public var directory: String
    public var label: String
    public var context: [String: Bool]
    public var cachesInstructions: Bool

    public init(directory: String, label: String, context: [String: Bool] = [:], cachesInstructions: Bool = true) {
        self.directory = directory
        self.label = label
        self.context = context
        self.cachesInstructions = cachesInstructions
    }
}

public struct ModelsGenerate: Codable, Sendable {
    public var handle: String
    public var text: String
    public var prompt: IntentPass.Prompt
    public init(handle: String, text: String, prompt: IntentPass.Prompt) {
        self.handle = handle
        self.text = text
        self.prompt = prompt
    }
}

public struct ModelsScore: Codable, Sendable {
    public var handle: String
    public var text: String
    public var answers: [String]
    public var prompt: IntentPass.Prompt
    public init(handle: String, text: String, answers: [String], prompt: IntentPass.Prompt) {
        self.handle = handle
        self.text = text
        self.answers = answers
        self.prompt = prompt
    }
}

public struct EarSpec: Codable, Sendable, Hashable {
    public var name: String
    public var directory: String
    public init(name: String, directory: String) {
        self.name = name
        self.directory = directory
    }
}

public struct EarTranscribe: Codable, Sendable {
    public var samples: Data
    public var context: [String]
    public init(samples: Data, context: [String]) {
        self.samples = samples
        self.context = context
    }
}

public enum ModelsFailure: Error, Codable, Sendable, Equatable, CustomStringConvertible {
    case notLoaded
    case cancelled
    case failed(String)

    public var description: String {
        switch self {
        case .notLoaded: "the models service holds no such model"
        case .cancelled: "cancelled"
        case let .failed(why): why
        }
    }
}

public struct ModelsStats: Codable, Sendable, Equatable {
    public var pid: Int32
    public var footprintMB: Int
    public var mlxActiveMB: Int?
    public var mlxCacheMB: Int?
    public var languageModels: Int
    public var ear: Bool

    public init(pid: Int32, footprintMB: Int, mlxActiveMB: Int?, mlxCacheMB: Int?, languageModels: Int, ear: Bool) {
        self.pid = pid
        self.footprintMB = footprintMB
        self.mlxActiveMB = mlxActiveMB
        self.mlxCacheMB = mlxCacheMB
        self.languageModels = languageModels
        self.ear = ear
    }
}

public struct ModelsCheck: Codable, Sendable, Equatable {
    public var pid: Int32
    public var answer: String
    public init(pid: Int32, answer: String) {
        self.pid = pid
        self.answer = answer
    }
}

public protocol ServedLanguageModel: Sendable {
    func respond(to sentence: String, instructions: String) async throws -> String
    func rewrite(_ text: String, prompt: IntentPass.Prompt) async throws -> String
    func warm(_ prompt: IntentPass.Prompt) async throws
    func logLikelihoods(of answers: [String], to text: String, prompt: IntentPass.Prompt) async throws -> [Double]
}

public extension ServedLanguageModel {
    func logLikelihoods(of _: [String], to _: String, prompt _: IntentPass.Prompt) async throws -> [Double] {
        throw ModelsFailure.failed("this model does not score")
    }
}

public protocol ServedEar: Sendable {
    func transcribe(_ samples: [Float], context: [String]) async throws -> Heard
    func unload()
}

public protocol ModelsEngine: Sendable {
    func loadLanguageModel(_ spec: LanguageModelSpec) async throws -> any ServedLanguageModel
    func loadEar(_ spec: EarSpec) async throws -> any ServedEar
    func clearCache()
    func memory() -> (activeMB: Int, cacheMB: Int)?
    func check() throws -> String
}
