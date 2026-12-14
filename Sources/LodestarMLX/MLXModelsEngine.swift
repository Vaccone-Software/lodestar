import Foundation
import LodestarEars
import LodestarLanguage
import MLX

public struct MLXModelsEngine: ModelsEngine {
    public init() {}

    public func loadLanguageModel(_ spec: LanguageModelSpec) async throws -> any ServedLanguageModel {
        try await MLXLanguageModels.load(spec)
    }

    public func loadEar(_ spec: EarSpec) async throws -> any ServedEar {
        guard QwenEarFiles.manifest(for: spec.name) != nil else {
            throw ModelsFailure.failed("no MLX ear called \(spec.name)")
        }
        let ear = QwenEar(name: spec.name, folder: URL(fileURLWithPath: spec.directory, isDirectory: true))
        try await ear.load()
        return ServedQwenEar(ear: ear)
    }

    public func clearCache() {
        Memory.clearCache()
    }

    public func memory() -> (activeMB: Int, cacheMB: Int)? {
        MLXCap.reading()
    }

    public func check() throws -> String {
        MLXCap.apply()
        let values = MLXArray([1, 2, 3, 4] as [Float])
        let sum = (values * values).sum().item(Float.self)
        return "sum of squares \(Int(sum)) on \(GPU.deviceInfo().architecture)"
    }
}

private struct ServedQwenEar: ServedEar {
    let ear: QwenEar

    func transcribe(_ samples: [Float], context: [String]) async throws -> Heard {
        try await ear.transcribe(samples, context: context)
    }

    func unload() {
        ear.unload()
    }
}
