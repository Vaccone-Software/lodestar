import Accelerate
import CoreML
import Foundation
import LodestarCore

/// Ported from FluidAudio (Apache License 2.0, Copyright FluidInference).
/// GPU, not the Neural Engine: there the int8 encoder compiles for minutes, holds 2.4 GB and drops punctuation.
public actor NemotronStream {
    public enum Failure: Error, CustomStringConvertible {
        case missing(String)
        case badVocabulary
        case badMetadata
        case notLoaded
        case badOutput(String)
        /// Core ML can fail to instantiate the encoder silently and answer only zeros.
        case deadEncoder

        public var description: String {
            switch self {
            case let .missing(file): "nemotron: no \(file)"
            case .badVocabulary: "nemotron: the vocabulary is not a token list"
            case .badMetadata: "nemotron: metadata.json is not an object"
            case .notLoaded: "nemotron: not loaded"
            case let .badOutput(what): "nemotron: \(what)"
            case .deadEncoder: "nemotron: the encoder answers only zeros"
            }
        }
    }

    public struct Config: Equatable, Sendable {
        public var sampleRate = 16000
        public var melFeatures = 128
        public var chunkMelFrames = 112
        public var chunkMs = 1120
        public var preEncodeCache = 9
        public var totalMelFrames = 121
        public var vocabSize = 1024
        public var blankIdx = 1024
        public var encoderDim = 1024
        public var decoderHidden = 640
        public var decoderLayers = 2
        public var cacheChannelShape = [1, 24, 70, 1024]
        public var cacheTimeShape = [1, 24, 1024, 8]

        public var chunkSamples: Int {
            chunkMelFrames * 160
        }

        public init() {}

        public init(json data: Data) throws {
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw Failure.badMetadata
            }
            func int(_ key: String, _ fallback: Int) -> Int {
                json[key] as? Int ?? fallback
            }
            sampleRate = int("sample_rate", sampleRate)
            melFeatures = int("mel_features", melFeatures)
            chunkMelFrames = int("chunk_mel_frames", chunkMelFrames)
            chunkMs = int("chunk_ms", chunkMs)
            preEncodeCache = int("pre_encode_cache", preEncodeCache)
            totalMelFrames = int("total_mel_frames", totalMelFrames)
            vocabSize = int("vocab_size", vocabSize)
            blankIdx = int("blank_idx", blankIdx)
            encoderDim = int("encoder_dim", encoderDim)
            decoderHidden = int("decoder_hidden", decoderHidden)
            decoderLayers = int("decoder_layers", decoderLayers)
            cacheChannelShape = json["cache_channel_shape"] as? [Int] ?? cacheChannelShape
            cacheTimeShape = json["cache_time_shape"] as? [Int] ?? cacheTimeShape
        }
    }

    public static let secondsPerFrame = 0.08
    static let maxSymbolsPerFrame = 10

    enum File {
        static let encoder = "encoder/encoder_int8.mlmodelc"
        static let decoderJoint = "decoder_joint.mlmodelc"
        static let metadata = "metadata.json"
        static let tokenizer = "tokenizer.json"
    }

    private struct Models {
        let encoder: MLModel
        let decoderJoint: MLModel
        let vocabulary: NemotronVocabulary
        let config: Config
    }

    private struct Session {
        var cacheChannel: MLMultiArray
        var cacheTime: MLMultiArray
        var cacheLen: MLMultiArray
        var melCache: [Float]?
        var h: MLMultiArray
        var c: MLMultiArray
        var lastToken: Int32
        var audio: Chunker
        var frameBase = 0
    }

    struct Chunker: Equatable, Sendable {
        let size: Int
        private(set) var pending: [Float] = []

        init(size: Int) {
            self.size = size
        }

        mutating func append(_ samples: [Float]) {
            pending.append(contentsOf: samples)
        }

        var next: [Float]? {
            pending.count >= size ? Array(pending.prefix(size)) : nil
        }

        mutating func drop() {
            pending.removeFirst(min(size, pending.count))
        }

        var tail: [Float]? {
            if pending.isEmpty {
                return nil
            }
            let left = Array(pending.prefix(size))
            return left + [Float](repeating: 0, count: size - left.count)
        }
    }

    public let folder: URL
    private var models: Models?
    private var session: Session?
    private var mel: NemotronMel?
    public private(set) var chunks = 0
    public private(set) var take = 0

    public init(folder: URL) {
        self.folder = folder
    }

    public var isLoaded: Bool {
        models != nil
    }

    public var config: Config? {
        models?.config
    }

    public func load() async throws {
        if models != nil {
            return
        }
        let metadataURL = folder.appendingPathComponent(File.metadata)
        let config: Config = if FileManager.default.fileExists(atPath: metadataURL.path) {
            try Config(json: Data(contentsOf: metadataURL))
        } else {
            Config()
        }
        let tokenizerURL = folder.appendingPathComponent(File.tokenizer)
        guard FileManager.default.fileExists(atPath: tokenizerURL.path) else { throw Failure.missing(tokenizerURL.path) }
        let vocabulary = try NemotronVocabulary(json: Data(contentsOf: tokenizerURL))

        let folderURL = folder
        let loadModel: @Sendable (String) async throws -> MLModel = { path in
            let url = folderURL.appendingPathComponent(path)
            guard FileManager.default.fileExists(atPath: url.path) else { throw Failure.missing(url.path) }
            let configuration = MLModelConfiguration()
            configuration.computeUnits = .cpuAndGPU
            return try await MLModel.load(contentsOf: url, configuration: configuration)
        }
        async let encoder = loadModel(File.encoder)
        async let decoderJoint = loadModel(File.decoderJoint)
        let loaded = try await Models(encoder: encoder, decoderJoint: decoderJoint,
                                      vocabulary: vocabulary, config: config)
        models = loaded
        mel = NemotronMel(mels: config.melFeatures)
        session = try Self.freshSession(config)
    }

    public func warm() async throws {
        guard let models else { throw Failure.notLoaded }
        let config = models.config
        let fresh = try Self.freshSession(config)
        let input = try MLMultiArray(shape: [1, NSNumber(value: config.melFeatures), NSNumber(value: config.totalMelFrames)],
                                     dataType: .float32)
        input.withUnsafeMutableBufferPointer(ofType: Float.self) { pointer, _ in
            for i in 0 ..< pointer.count {
                pointer[i] = Float(i % 17) * 0.01 + 0.1
            }
        }
        let output = try encode(input, session: fresh, models: models)
        guard let encoded = output.featureValue(for: "encoded")?.multiArrayValue else {
            throw Failure.badOutput("the encoder gave no `encoded`")
        }
        let values = encoded.dataPointer.bindMemory(to: Float.self, capacity: encoded.count)
        let alive = (0 ..< encoded.count).contains { values[$0] != 0 }
        guard alive else { throw Failure.deadEncoder }
        let step = try Self.encoderStep(encoded, at: 0)
        _ = try decode(token: fresh.lastToken, h: fresh.h, c: fresh.c, step: step, models: models)
    }

    public func unload() {
        models = nil
        session = nil
        mel = nil
        take += 1
    }

    @discardableResult
    public func reset() throws -> Int {
        guard let models else { throw Failure.notLoaded }
        session = try Self.freshSession(models.config)
        take += 1
        return take
    }

    public func feed(_ samples: [Float], take asked: Int) async throws -> (tokens: [Token], chunks: Int)? {
        guard asked == take else { return nil }
        let before = chunks
        let tokens = try heard(samples)
        return (tokens, chunks - before)
    }

    public func finish(take asked: Int) async throws -> [Token]? {
        guard asked == take else { return nil }
        return try finished()
    }

    public func feed(_ samples: [Float]) async throws -> [Token] {
        try heard(samples)
    }

    private func heard(_ samples: [Float]) throws -> [Token] {
        guard let models, var session else { throw Failure.notLoaded }
        session.audio.append(samples)
        var tokens: [Token] = []
        defer { self.session = session }
        while let chunk = session.audio.next {
            try Task.checkCancellation()
            tokens += try autoreleasepool {
                try hear(chunk, session: &session, models: models)
            }
            session.audio.drop()
        }
        return tokens
    }

    public func finish() async throws -> [Token] {
        try finished()
    }

    private func finished() throws -> [Token] {
        guard let models, var session else { throw Failure.notLoaded }
        try Task.checkCancellation()
        var tokens: [Token] = []
        if let tail = session.audio.tail {
            tokens = try autoreleasepool {
                try hear(tail, session: &session, models: models)
            }
        }
        self.session = try Self.freshSession(models.config)
        return tokens
    }

    private func hear(_ samples: [Float], session: inout Session, models: Models) throws -> [Token] {
        guard let mel else { throw Failure.notLoaded }
        let config = models.config
        let chunkMel = mel.logMel(samples)
        let input = try Self.encoderInput(chunkMel, cache: session.melCache, config: config)
        let output = try encode(input, session: session, models: models)
        guard let encoded = output.featureValue(for: "encoded")?.multiArrayValue else {
            throw Failure.badOutput("the encoder gave no `encoded`")
        }
        var next = session
        if let channel = output.featureValue(for: "cache_channel_out")?.multiArrayValue {
            next.cacheChannel = channel
        }
        if let time = output.featureValue(for: "cache_time_out")?.multiArrayValue {
            next.cacheTime = time
        }
        if let length = output.featureValue(for: "cache_len_out")?.multiArrayValue {
            next.cacheLen = length
        }
        next.melCache = Self.melCache(chunkMel, config: config)

        var tokens: [Token] = []
        let frames = encoded.shape[2].intValue
        for t in 0 ..< frames {
            let step = try Self.encoderStep(encoded, at: t)
            for _ in 0 ..< Self.maxSymbolsPerFrame {
                let (token, h, c) = try decode(token: next.lastToken, h: next.h, c: next.c, step: step, models: models)
                if token == config.blankIdx {
                    break
                }
                let start = Double(next.frameBase + t) * Self.secondsPerFrame
                tokens.append(Token(models.vocabulary[token] ?? "", start: start, end: start + Self.secondsPerFrame))
                next.lastToken = Int32(token)
                next.h = h
                next.c = c
            }
        }
        next.frameBase += frames
        session = next
        chunks += 1
        return tokens
    }

    private func encode(_ input: MLMultiArray, session: Session, models: Models) throws -> MLFeatureProvider {
        let length = try MLMultiArray(shape: [1], dataType: .int32)
        length[0] = NSNumber(value: models.config.totalMelFrames)
        return try models.encoder.prediction(from: MLDictionaryFeatureProvider(dictionary: [
            "mel": MLFeatureValue(multiArray: input),
            "mel_length": MLFeatureValue(multiArray: length),
            "cache_channel": MLFeatureValue(multiArray: session.cacheChannel),
            "cache_time": MLFeatureValue(multiArray: session.cacheTime),
            "cache_len": MLFeatureValue(multiArray: session.cacheLen),
        ]))
    }

    private func decode(token: Int32, h: MLMultiArray, c: MLMultiArray, step: MLMultiArray,
                        models: Models) throws -> (Int, MLMultiArray, MLMultiArray)
    {
        let tokenInput = try MLMultiArray(shape: [1, 1], dataType: .int32)
        tokenInput[0] = NSNumber(value: token)
        let tokenLength = try MLMultiArray(shape: [1], dataType: .int32)
        tokenLength[0] = 1
        let output = try models.decoderJoint.prediction(from: MLDictionaryFeatureProvider(dictionary: [
            "token": MLFeatureValue(multiArray: tokenInput),
            "token_length": MLFeatureValue(multiArray: tokenLength),
            "h_in": MLFeatureValue(multiArray: h),
            "c_in": MLFeatureValue(multiArray: c),
            "encoder": MLFeatureValue(multiArray: step),
        ]))
        guard let logits = output.featureValue(for: "logits")?.multiArrayValue,
              let hOut = output.featureValue(for: "h_out")?.multiArrayValue,
              let cOut = output.featureValue(for: "c_out")?.multiArrayValue
        else { throw Failure.badOutput("the decoder gave no logits or state") }
        return (Self.argmax(logits), hOut, cOut)
    }

    private static func freshSession(_ config: Config) throws -> Session {
        func zeros(_ shape: [Int], _ type: MLMultiArrayDataType = .float32) throws -> MLMultiArray {
            let array = try MLMultiArray(shape: shape.map { NSNumber(value: $0) }, dataType: type)
            array.withUnsafeMutableBytes { bytes, _ in _ = memset(bytes.baseAddress!, 0, bytes.count) }
            return array
        }
        let length = try zeros([1], .int32)
        // 1, not 0: a zero-length slice fails the encoder's Core ML shape inference.
        length[0] = 1
        return try Session(cacheChannel: zeros(config.cacheChannelShape), cacheTime: zeros(config.cacheTimeShape),
                           cacheLen: length, melCache: nil,
                           h: zeros([config.decoderLayers, 1, config.decoderHidden]),
                           c: zeros([config.decoderLayers, 1, config.decoderHidden]),
                           lastToken: Int32(config.blankIdx), audio: Chunker(size: config.chunkSamples))
    }

    static func encoderInput(_ chunk: (values: [Float], frames: Int), cache: [Float]?,
                             config: Config) throws -> MLMultiArray
    {
        let total = config.totalMelFrames, mels = config.melFeatures
        let result = try MLMultiArray(shape: [1, NSNumber(value: mels), NSNumber(value: total)], dataType: .float32)
        let values = encoderInputValues(chunk, cache: cache, config: config)
        result.withUnsafeMutableBufferPointer(ofType: Float.self) { pointer, strides in
            let s1 = strides[1], s2 = strides[2]
            for m in 0 ..< mels {
                for t in 0 ..< total {
                    pointer[m * s1 + t * s2] = values[m * total + t]
                }
            }
        }
        return result
    }

    static func encoderInputValues(_ chunk: (values: [Float], frames: Int), cache: [Float]?,
                                   config: Config) -> [Float]
    {
        let total = config.totalMelFrames, mels = config.melFeatures
        var values = [Float](repeating: 0, count: mels * total)
        if let cache {
            let cached = cache.count / mels
            for m in 0 ..< mels {
                for t in 0 ..< cached {
                    values[m * total + t] = cache[m * cached + t]
                }
            }
        }
        let copied = min(chunk.frames, total - config.preEncodeCache)
        for m in 0 ..< mels {
            for t in 0 ..< copied {
                values[m * total + config.preEncodeCache + t] = chunk.values[m * chunk.frames + t]
            }
        }
        return values
    }

    static func melCache(_ chunk: (values: [Float], frames: Int), config: Config) -> [Float] {
        let mels = config.melFeatures
        let kept = min(config.preEncodeCache, chunk.frames)
        let first = chunk.frames - kept
        var cache = [Float](repeating: 0, count: mels * kept)
        for m in 0 ..< mels {
            for t in 0 ..< kept {
                cache[m * kept + t] = chunk.values[m * chunk.frames + first + t]
            }
        }
        return cache
    }

    static func encoderStep(_ encoded: MLMultiArray, at t: Int) throws -> MLMultiArray {
        let dim = encoded.shape[1].intValue
        let s1 = encoded.strides[1].intValue, s2 = encoded.strides[2].intValue
        let step = try MLMultiArray(shape: [1, NSNumber(value: dim), 1], dataType: .float32)
        // Read through the strides: a GPU output may be laid out padded.
        let source = encoded.dataPointer.bindMemory(to: Float.self, capacity: encoded.count)
        step.withUnsafeMutableBufferPointer(ofType: Float.self) { destination, _ in
            for d in 0 ..< dim {
                destination[d] = source[d * s1 + t * s2]
            }
        }
        return step
    }

    static func argmax(_ logits: MLMultiArray) -> Int {
        let pointer = logits.dataPointer.bindMemory(to: Float.self, capacity: logits.count)
        var value: Float = -.infinity
        var index: vDSP_Length = 0
        vDSP_maxvi(pointer, 1, &value, &index, vDSP_Length(logits.count))
        return Int(index)
    }
}
