import Foundation
import LodestarCore
import LodestarEars
import LodestarLanguage
import MLX
import Tokenizers

// stoic:allow(unchecked-sendable): `model` and `tokenizer` are touched only on `queue`, a serial DispatchQueue (load and transcribe run through `onQueue`, unload through `queue.async`); `loaded` only under `lock`; `name` and `folder` are `let`s
public final class QwenEar: SettlingEar, @unchecked Sendable {
    public let name: String
    public let folder: URL

    private let queue = DispatchQueue(label: "com.vaccone.lodestar.ear.qwen", qos: .userInitiated)
    private var model: QwenASRModel?
    private var tokenizer: Tokenizer?
    private let lock = NSLock()
    private var loaded = false

    public init(name: String, folder: URL) {
        self.name = name
        self.folder = folder
    }

    public var isLoaded: Bool {
        lock.withLock { loaded }
    }

    public func load() async throws {
        try await onQueue {
            guard self.model == nil else { return }
            let tokenizer = try QwenTokenizer.load(self.folder)
            try QwenPrompt.check(tokenizer)
            try MLXGate.shared.runBlocking {
                MLXCap.apply()
                let model = try QwenASRModel.load(self.folder)
                _ = try Self.hear([Float](repeating: 0, count: QwenMel.sampleRate), context: ["Lodestar"],
                                  model: model, tokenizer: tokenizer, cap: 4)
                self.model = model
                self.tokenizer = tokenizer
                self.lock.withLock { self.loaded = true }
            }
        }
    }

    public func transcribe(_ samples: [Float], context: [String]) async throws -> Heard {
        try await onQueue {
            guard let model = self.model, let tokenizer = self.tokenizer else { throw QwenEarError.notLoaded }
            return try MLXGate.shared.runBlocking {
                try Heard(Self.hear(samples, context: context, model: model, tokenizer: tokenizer))
            }
        }
    }

    public func unload() {
        lock.withLock { loaded = false }
        queue.async {
            do {
                try MLXGate.shared.runBlocking {
                    self.model = nil
                    self.tokenizer = nil
                    self.lock.withLock { self.loaded = false }
                    Memory.clearCache()
                }
            } catch {
                self.lock.withLock { self.loaded = self.model != nil }
                Log.error("draft: the ear stayed loaded", ["ear": self.name, "error": "\(error)"])
            }
        }
    }

    private func onQueue<T>(_ work: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { continuation.resume(with: Result { try work() }) }
        }
    }

    static func hear(_ samples: [Float], context: [String], model: QwenASRModel, tokenizer: Tokenizer,
                     cap: Int? = nil) throws -> String
    {
        var audio = samples
        if audio.count < QwenMel.sampleRate {
            audio += [Float](repeating: 0, count: QwenMel.sampleRate - audio.count)
        }
        let mel = QwenMel.features(audio)
        let count = qwenAudioTokens(frames: mel.dim(1))
        let heard = model.audioTower(mel)

        let ids = QwenPrompt.ids(audioTokens: count, system: QwenPrompt.system(context)) {
            tokenizer.encode(text: $0, addSpecialTokens: false)
        }
        let decoder = model.model
        guard let first = ids.firstIndex(of: QwenPrompt.audioPad) else { throw QwenEarError.badPrompt }
        let prefixEmbedded = decoder.embedTokens(MLXArray(ids[..<first].map(Int32.init)))
        let suffixEmbedded = decoder.embedTokens(MLXArray(ids[(first + count)...].map(Int32.init)))
        let input = concatenated([prefixEmbedded, heard.asType(prefixEmbedded.dtype), suffixEmbedded], axis: 0)
            .expandedDimensions(axis: 0)

        let cache = decoder.makeCache()
        var token = argMax(decoder.lastLogits(input, cache: cache), axis: -1)
        asyncEval(token)
        var out: [Int] = []
        for _ in 0 ..< (cap ?? QwenPrompt.tokenCap(seconds: Double(samples.count) / Double(QwenMel.sampleRate))) {
            let next = argMax(decoder.lastLogits(decoder.embedTokens(token.reshaped(1, 1)), cache: cache), axis: -1)
            asyncEval(next)
            let id = token.item(Int.self)
            if QwenPrompt.endOfTurn.contains(id) {
                break
            }
            out.append(id)
            token = next
        }
        return tokenizer.decode(tokens: out, skipSpecialTokens: true).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

public enum QwenPrompt {
    static let endOfText = 151_643
    static let imStart = 151_644
    static let imEnd = 151_645
    static let audioStart = 151_669
    static let audioEnd = 151_670
    static let audioPad = 151_676
    static let asrText = 151_704
    static let endOfTurn: Set<Int> = [endOfText, imEnd]

    public static func system(_ context: [String]) -> String? {
        let terms = context.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !terms.isEmpty else { return nil }
        return "Dictation by a software developer. Names and terms that may come up: "
            + terms.joined(separator: ", ") + ". Transcribe only what is said."
    }

    static func ids(audioTokens: Int, system: String?, encode: (String) -> [Int]) -> [Int] {
        var ids = [imStart]
        ids += encode("system\n" + (system.map { $0 + "\n" } ?? ""))
        ids += [imEnd] + encode("\n") + [imStart] + encode("user\n") + [audioStart]
        ids += [Int](repeating: audioPad, count: audioTokens)
        ids += [audioEnd, imEnd] + encode("\n") + [imStart] + encode("assistant\nlanguage English") + [asrText]
        return ids
    }

    public static func tokenCap(seconds: Double) -> Int {
        32 + Int((max(seconds, 0) * 12).rounded(.up))
    }

    static func check(_ tokenizer: Tokenizer) throws {
        let expected: [String: Int] = [
            "<|endoftext|>": endOfText, "<|im_start|>": imStart, "<|im_end|>": imEnd,
            "<|audio_start|>": audioStart, "<|audio_end|>": audioEnd, "<|audio_pad|>": audioPad,
            "<asr_text>": asrText,
        ]
        for (token, id) in expected where tokenizer.convertTokenToId(token) != id {
            throw QwenEarError.tokenizer(token)
        }
    }
}

enum QwenEarError: Error, CustomStringConvertible {
    case missing(String)
    case badConfig(String)
    case tokenizer(String)
    case badPrompt
    case notLoaded

    var description: String {
        switch self {
        case let .missing(file): "qwen ear: \(file) missing or unreadable"
        case let .badConfig(key): "qwen ear: config has no usable \(key)"
        case let .tokenizer(token): "qwen ear: tokenizer disagrees on \(token)"
        case .badPrompt: "qwen ear: prompt has no audio"
        case .notLoaded: "qwen ear: not loaded"
        }
    }
}
