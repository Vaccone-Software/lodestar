import Foundation
import LodestarCore
import LodestarLanguage
import MLX
import MLXHuggingFace
import MLXLLM
import MLXLMCommon
import Tokenizers

public enum MLXLanguageModels {
    public static func settleRandomState() {
        eval(MLXRandom.globalState)
    }

    public static func load(_ spec: LanguageModelSpec) async throws -> MLXLanguageModel {
        MLXCap.apply()
        let container = try await LLMModelFactory.shared.loadContainer(
            from: URL(fileURLWithPath: spec.directory, isDirectory: true), using: #huggingFaceTokenizerLoader(),
        )
        settleRandomState()
        let context: [String: any Sendable]? = spec.context.isEmpty ? nil : spec.context.mapValues { $0 }
        return MLXLanguageModel(container: container, label: spec.label, additionalContext: context,
                                cachesInstructions: spec.cachesInstructions)
    }
}

// stoic:allow(unchecked-sendable): `prefixes` and `prefixTried` are touched only by `ensurePrefix` and the cache lookup, both called only inside `container.perform`, which runs one closure at a time (ModelContainer keeps its context in a SerialAccessContainer); every other stored property is a `let`
public final class MLXLanguageModel: ServedLanguageModel, @unchecked Sendable {
    let container: ModelContainer
    let label: String
    let additionalContext: [String: any Sendable]?
    let cachesInstructions: Bool
    private var prefixes: [(prompt: IntentPass.Prompt, tokens: [Int], cache: [KVCache])] = []
    static let prefixesKept = 4
    private var prefixTried: Set<IntentPass.Prompt> = []

    init(container: ModelContainer, label: String, additionalContext: [String: any Sendable]?,
         cachesInstructions: Bool = true)
    {
        self.container = container
        self.label = label
        self.additionalContext = additionalContext
        self.cachesInstructions = cachesInstructions
    }

    private func parameters(for sentence: String) -> GenerateParameters {
        GenerateParameters(maxTokens: max(24, sentence.count / 2 + 16), temperature: 0)
    }

    public func respond(to sentence: String, instructions: String) async throws -> String {
        guard cachesInstructions else {
            let session = ChatSession(container, instructions: instructions,
                                      generateParameters: parameters(for: sentence),
                                      additionalContext: additionalContext)
            return try await session.respond(to: sentence)
        }
        let parameters = parameters(for: sentence)
        return try await answer(sentence, prompt: IntentPass.Prompt(instructions: instructions, examples: []),
                                lookup: Self.looksUp, parameters: { _ in parameters })
    }

    public func warm(_ prompt: IntentPass.Prompt) async throws {
        guard cachesInstructions else { return }
        let additional = additionalContext
        try await container.perform { (context: ModelContext) async throws in
            try await self.ensurePrefix(prompt, context: context, additional: additional,
                                        parameters: GenerateParameters(maxTokens: 24, temperature: 0))
        }
    }

    public func rewrite(_ text: String, prompt: IntentPass.Prompt) async throws -> String {
        try await answer(text, prompt: prompt, parameters: { count in
            GenerateParameters(maxTokens: IntentPass.maxTokens(forInputTokens: count), temperature: 0)
        })
    }

    private func answer(_ text: String, prompt: IntentPass.Prompt, lookup: Bool = false,
                        parameters: @escaping @Sendable (Int) -> GenerateParameters) async throws -> String
    {
        let additional = additionalContext
        let caching = cachesInstructions
        return try await container.perform { (context: ModelContext) async throws -> String in
            let source = context.tokenizer.encode(text: text, addSpecialTokens: false)
            let parameters = parameters(source.count)
            let full = try await Self.tokens(text, prompt: prompt, context: context, additional: additional)
            if caching {
                try await self.ensurePrefix(prompt, context: context, additional: additional, parameters: parameters)
            }
            var cache: [KVCache]
            var rest: [Int]
            if caching, let prefix = self.prefixes.last(where: { $0.prompt == prompt }),
               full.count > prefix.tokens.count, Array(full.prefix(prefix.tokens.count)) == prefix.tokens
            {
                cache = prefix.cache.map { $0.copy() }
                rest = Array(full.dropFirst(prefix.tokens.count))
            } else {
                cache = try context.model.newCache(parameters: parameters)
                rest = full
            }
            if lookup, parameters.temperature == 0, canTrimPromptCache(cache) {
                let tokens = try Self.lookupDecode(rest, source: source, cache: cache,
                                                   maxTokens: parameters.maxTokens ?? 256,
                                                   stops: Self.stopTokens(context), model: context.model)
                return context.tokenizer.decode(tokenIds: tokens)
            }
            let stream = try MLXLMCommon.generate(
                input: LMInput(tokens: MLXArray(rest)), cache: cache, parameters: parameters, context: context,
            )
            var text = ""
            for await generation in stream {
                if Task.isCancelled {
                    break
                }
                if case let .chunk(chunk) = generation {
                    text += chunk
                }
            }
            try Task.checkCancellation()
            return text
        }
    }

    public func logLikelihoods(of answers: [String], to text: String, prompt: IntentPass.Prompt) async throws -> [Double] {
        let additional = additionalContext
        let caching = cachesInstructions
        return try await container.perform { (context: ModelContext) async throws -> [Double] in
            let full = try await Self.tokens(text, prompt: prompt, context: context, additional: additional)
            let parameters = GenerateParameters(maxTokens: 1, temperature: 0)
            if caching {
                try await self.ensurePrefix(prompt, context: context, additional: additional, parameters: parameters)
            }
            var baseCache: [KVCache]
            let rest: [Int]
            if caching, let prefix = self.prefixes.last(where: { $0.prompt == prompt }),
               full.count > prefix.tokens.count, Array(full.prefix(prefix.tokens.count)) == prefix.tokens
            {
                baseCache = prefix.cache.map { $0.copy() }
                rest = Array(full.dropFirst(prefix.tokens.count))
            } else {
                baseCache = try context.model.newCache(parameters: parameters)
                rest = full
            }
            // Prefill the shared prompt suffix once, then branch per candidate answer over reply tokens only.
            let prefillOut = context.model(LMInput.Text(tokens: MLXArray(rest))[text: .newAxis],
                                           cache: baseCache, state: nil)
            let lastRestLogit = prefillOut.logits[0, rest.count - 1].expandedDimensions(axis: 0)
            var toEval: [MLXArray] = [lastRestLogit]
            for layer in baseCache {
                toEval.append(contentsOf: layer.state)
            }
            eval(toEval)

            var pendingScores: [MLXArray?] = []
            pendingScores.reserveCapacity(answers.count)
            for answer in answers {
                let reply = context.tokenizer.encode(text: answer, addSpecialTokens: false)
                guard !reply.isEmpty else {
                    pendingScores.append(nil)
                    continue
                }
                let predLogits: MLXArray
                if reply.count == 1 {
                    predLogits = lastRestLogit.asType(.float32)
                } else {
                    let cache = baseCache.map { $0.copy() }
                    let tail = Array(reply.dropLast())
                    let replyOut = context.model(LMInput.Text(tokens: MLXArray(tail))[text: .newAxis],
                                                 cache: cache, state: nil).logits[0]
                    predLogits = concatenated([lastRestLogit, replyOut], axis: 0).asType(.float32)
                }
                let logProbs = predLogits - logSumExp(predLogits, axis: -1, keepDims: true)
                let picked = takeAlong(logProbs,
                                       MLXArray(reply.map(Int32.init))[0..., .newAxis], axis: -1)
                pendingScores.append(picked.sum())
            }
            let arrays = pendingScores.compactMap(\.self)
            if !arrays.isEmpty {
                eval(arrays)
            }
            return pendingScores.map { $0.map { Double($0.item(Float.self)) } ?? 0.0 }
        }
    }

    static let looksUp = ProcessInfo.processInfo.environment["LODESTAR_EDITOR_NO_LOOKUP"] == nil
    static let guessLimit = 24

    static func lookupDecode(_ rest: [Int], source: [Int], cache: [KVCache], maxTokens: Int,
                             stops: Set<Int>, model: any LanguageModel) throws -> [Int]
    {
        let logits: MLXArray = switch try model.prepare(LMInput(tokens: MLXArray(rest)), cache: cache, state: nil, prefill: .init(stepSize: 512)) {
        case let .tokens(remaining):
            model(remaining[text: .newAxis], cache: cache, state: nil).logits
        case let .logits(result):
            result.logits
        }
        var next = argMax(logits[0, -1], axis: -1).item(Int.self)
        var out: [Int] = []
        while !stops.contains(next) {
            try Task.checkCancellation()
            out.append(next)
            if out.count >= maxTokens {
                break
            }
            var guess = PromptLookup.draft(after: out, in: source, limit: min(guessLimit, maxTokens - out.count))
            if let stop = guess.firstIndex(where: stops.contains) {
                guess = Array(guess[..<stop])
            }
            if !canTakeBack(guess.count, of: 1 + guess.count, from: cache) {
                guess = []
            }
            let step = model(LMInput.Text(tokens: MLXArray([next] + guess))[text: .newAxis], cache: cache, state: nil)
            let predicted = argMax(step.logits[0], axis: -1).asType(.int32).asArray(Int32.self).map(Int.init)
            let kept = PromptLookup.accepted(guess, predicted: predicted)
            out += guess[..<kept]
            next = predicted[kept]
            if kept < guess.count {
                trimPromptCache(cache, numTokens: guess.count - kept)
            }
            if out.count >= maxTokens {
                break
            }
        }
        return out
    }

    static func canTakeBack(_ count: Int, of adding: Int, from cache: [KVCache]) -> Bool {
        guard count > 0 else { return true }
        return cache.allSatisfy { layer in
            layer.isTrimmable && (layer.maxSize.map { layer.offset + adding < $0 } ?? true)
        }
    }

    static func stopTokens(_ context: ModelContext) -> Set<Int> {
        var stops = context.configuration.eosTokenIds
        if let eos = context.tokenizer.eosTokenId {
            stops.insert(eos)
        }
        for token in context.configuration.extraEOSTokens {
            if let id = context.tokenizer.convertTokenToId(token) {
                stops.insert(id)
            }
        }
        if let unknown = context.tokenizer.unknownTokenId {
            stops.insert(unknown)
        }
        return stops
    }

    private static func tokens(_ text: String, prompt: IntentPass.Prompt, context: ModelContext,
                               additional: [String: any Sendable]?) async throws -> [Int]
    {
        let chat: [Chat.Message] = [.system(prompt.instructions)]
            + prompt.examples.flatMap { [Chat.Message.user($0.said), .assistant($0.meant)] }
            + [.user(text)]
        let input = try await context.processor.prepare(input: UserInput(chat: chat, additionalContext: additional))
        return input.text.tokens.asArray(Int.self)
    }

    private func ensurePrefix(_ prompt: IntentPass.Prompt, context: ModelContext,
                              additional: [String: any Sendable]?, parameters: GenerateParameters) async throws
    {
        guard !prefixes.contains(where: { $0.prompt == prompt }), !prefixTried.contains(prompt) else { return }
        let built = try await buildPrefix(context: context, parameters: parameters, tokens: {
            try await Self.tokens($0, prompt: prompt, context: context, additional: additional)
        })
        prefixTried.insert(prompt)
        guard let built else { return }
        prefixes.append((prompt, built.tokens, built.cache))
        if prefixes.count > Self.prefixesKept {
            let gone = prefixes.removeFirst()
            prefixTried.remove(gone.prompt)
        }
    }

    /// Two tokens dropped: a word's first BPE piece can merge with the header's last token.
    private func buildPrefix(context: ModelContext, parameters: GenerateParameters,
                             tokens: (String) async throws -> [Int]) async throws -> (tokens: [Int], cache: [KVCache])?
    {
        let a = try await tokens("Alpha."), b = try await tokens("Zulu?")
        var shared = zip(a, b).prefix { $0 == $1 }.map(\.0)
        shared = Array(shared.dropLast(2))
        guard shared.count > 8 else { return nil }
        let cache = try context.model.newCache(parameters: parameters)
        switch try context.model.prepare(LMInput(tokens: MLXArray(shared)), cache: cache, state: nil, prefill: .init(stepSize: 512)) {
        case let .tokens(remaining):
            _ = context.model(remaining[text: .newAxis], cache: cache, state: nil)
        case .logits:
            break
        }
        eval(cache)
        // State-space layers keep a running state and report offset 0; only attention layers count tokens.
        let counted = cache.map(\.offset).filter { $0 > 0 }
        guard !counted.isEmpty, counted.allSatisfy({ $0 == shared.count }) else {
            Log.error("editor: instruction cache holds \(counted) of \(shared.count) tokens; not used")
            return nil
        }
        Log.info("editor", ["instructions-cached": shared.count, "engine": label])
        return (shared, cache)
    }
}
