import Foundation
import LodestarLanguage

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

public extension EarTier {
    var name: String {
        switch self {
        case .apple: "Apple only"
        case .small: "Small"
        case .standard: "Standard"
        case .full: "Full"
        case .max: "Max"
        }
    }

    var engine: String? {
        self == .apple ? nil : ParakeetEar.Variant.v2.name
    }

    var backgroundEngine: String? {
        switch self {
        case .apple, .small: nil
        case .standard: "qwen3-asr-0.6b"
        case .full, .max: "qwen3-asr-1.7b"
        }
    }

    var engines: [String] {
        [engine, backgroundEngine].compactMap(\.self)
    }

    var liveEngine: String? {
        self == .apple ? nil : EarEngines.nemotron
    }

    var memoryNeeded: Double {
        switch self {
        case .apple: 0
        case .small: 8
        case .standard: 16
        case .full: 24
        case .max: 64
        }
    }

    static func resolved(_ named: String, memoryGB: Double, hasModel: (EarTier) -> Bool) -> EarTier {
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
        case nemotron: NemotronStream.manifest
        case ParakeetEar.Variant.v2.name: ParakeetEar.manifestV2
        case ParakeetEar.Variant.v3.name: ParakeetEar.manifestV3
        default: QwenEarFiles.manifest(for: engine)
        }
    }

    public static func displayName(_ engine: String) -> String {
        if engine == nemotron {
            return "Nemotron"
        }
        if engine.hasPrefix("parakeet") {
            return "Parakeet"
        }
        if engine == "qwen3-asr-0.6b" {
            return "Qwen3-ASR 0.6B"
        }
        if engine.hasPrefix("qwen3-asr") {
            return "Qwen3-ASR"
        }
        return engine
    }

    public static var all: [String] {
        var seen: [String] = []
        for engine in EarTier.allCases.flatMap({ [$0.liveEngine].compactMap(\.self) + $0.engines })
            where !seen.contains(engine)
        {
            seen.append(engine)
        }
        return seen
    }
}
