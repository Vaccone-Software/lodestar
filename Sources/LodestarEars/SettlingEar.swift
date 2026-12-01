import Foundation
import LodestarCore

public protocol SettlingEar: AnyObject, Sendable {
    var name: String { get }
    var isLoaded: Bool { get }
    func load() async throws
    func transcribe(_ samples: [Float], context: [String]) async throws -> Heard
    func unload()
}

public enum EarTier: String, CaseIterable, Sendable {
    case apple
    case small
    case standard
    case full
    case max
}

extension EarTier {
    public var name: String {
        switch self {
        case .apple: return "Apple only"
        case .small: return "Small"
        case .standard: return "Standard"
        case .full: return "Full"
        case .max: return "Max"
        }
    }

    public var engine: String? {
        self == .apple ? nil : ParakeetEar.Variant.v2.name
    }

    public var backgroundEngine: String? {
        switch self {
        case .apple, .small: return nil
        case .standard: return "qwen3-asr-0.6b"
        case .full, .max: return "qwen3-asr-1.7b"
        }
    }

    public var engines: [String] { [engine, backgroundEngine].compactMap { $0 } }

    public var liveEngine: String? { self == .apple ? nil : EarEngines.nemotron }

    public var memoryNeeded: Double {
        switch self {
        case .apple: return 0
        case .small: return 8
        case .standard: return 16
        case .full: return 24
        case .max: return 64
        }
    }

    public static func resolved(_ named: String, memoryGB: Double, hasModel: (EarTier) -> Bool) -> EarTier {
        let wanted = EarTier(rawValue: named) ?? .max
        let order: [EarTier] = [.max, .full, .standard, .small, .apple]
        let start = order.firstIndex(of: wanted) ?? 0
        for tier in order[start...] where tier == .apple || (memoryGB >= tier.memoryNeeded - 1 && hasModel(tier)) {
            return tier
        }
        return .apple
    }
}

public enum EarEngines {
    public static let nemotron = "nemotron-en-560"

    public static func manifest(_ engine: String) -> EarManifest? {
        switch engine {
        case nemotron: return NemotronStream.manifest
        case ParakeetEar.Variant.v2.name: return ParakeetEar.manifestV2
        case ParakeetEar.Variant.v3.name: return ParakeetEar.manifestV3
        default: return QwenEarFiles.manifest(for: engine)
        }
    }

    public static func displayName(_ engine: String) -> String {
        if engine == nemotron { return "Nemotron" }
        if engine.hasPrefix("parakeet") { return "Parakeet" }
        if engine == "qwen3-asr-0.6b" { return "Qwen3-ASR 0.6B" }
        if engine.hasPrefix("qwen3-asr") { return "Qwen3-ASR" }
        return engine
    }

    public static var all: [String] {
        var seen: [String] = []
        for engine in EarTier.allCases.flatMap({ [$0.liveEngine].compactMap { $0 } + $0.engines })
            where !seen.contains(engine) { seen.append(engine) }
        return seen
    }
}
