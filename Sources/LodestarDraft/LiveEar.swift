import Foundation
import LodestarCore
import LodestarEars
import LodestarLanguage

protocol LiveRecognizer: Actor {
    func load() async throws
    func warm() async throws
    func unload()
    func reset() throws -> Int
    func feed(_ samples: [Float], take: Int) async throws -> (tokens: [NemotronStream.Token], chunks: Int)?
    func finish(take: Int) async throws -> [NemotronStream.Token]?
}

extension NemotronStream: LiveRecognizer {}

package actor LiveEar {
    let stream: any LiveRecognizer
    private(set) var isWarm = false

    init(folder: URL) {
        stream = NemotronStream(folder: NemotronStream.folder(inDownload: folder))
    }

    init(stream: any LiveRecognizer) {
        self.stream = stream
    }

    func prepare() async {
        guard !isWarm else { return }
        let began = ContinuousClock.now
        do {
            try await stream.load()
            try await stream.warm()
            isWarm = true
            Log.info("draft", ["live": "nemotron", "warm ms": Int(began.secondsElapsed * 1000)])
        } catch {
            Log.info("draft", ["live": "nemotron", "load failed": "\(error)"])
        }
    }

    func unload() async {
        isWarm = false
        await stream.unload()
    }

    func begin() async -> Int? {
        guard isWarm else { return nil }
        return try? await stream.reset()
    }

    enum Fed {
        case heard(pieces: [LivePhrases.Piece], chunks: Int)
        case notCurrent
        case gone
        case failed(String)
    }

    func feed(_ id: Int, _ samples: [Float]) async -> Fed {
        guard isWarm else { return .gone }
        do {
            guard let fed = try await stream.feed(samples, take: id) else { return .notCurrent }
            return .heard(pieces: fed.tokens.map(Self.piece), chunks: fed.chunks)
        } catch {
            return isWarm ? .failed("\(error)") : .gone
        }
    }

    func finish(_ id: Int) async -> Fed {
        guard isWarm else { return .gone }
        do {
            guard let tokens = try await stream.finish(take: id) else { return .notCurrent }
            return .heard(pieces: tokens.map(Self.piece), chunks: 0)
        } catch {
            return isWarm ? .failed("\(error)") : .gone
        }
    }

    private static func piece(_ token: NemotronStream.Token) -> LivePhrases.Piece {
        LivePhrases.Piece(token.text, start: token.start, end: token.end)
    }

    nonisolated func hear(_ id: Int, from stream: AsyncStream<[Float]>,
                          onVolatile: @escaping (String) -> Void,
                          onSettled: @escaping (Heard) -> Void,
                          onLost: @escaping () -> Void) async
    {
        var phrases = LivePhrases()
        var tally = LiveTally()
        func deliver(_ events: [LivePhrases.Event]) async {
            for event in events {
                switch event {
                case let .volatile(text): await MainActor.run { onVolatile(text) }
                case let .settled(heard):
                    tally.settled()
                    await MainActor.run { onSettled(heard) }
                }
            }
        }
        for await samples in stream where !samples.isEmpty {
            tally.gave(samples)
            switch await feed(id, samples) {
            case .notCurrent: tally.notCurrent()
            case .gone:
                tally.failed("the live ear was let go")
                await deliver(phrases.finish([]))
                Log.info("draft", fields: [("live", "nemotron")] + tally.fields)
                await MainActor.run { onLost() }
                return
            case let .failed(error): tally.failed(error)
            case let .heard(pieces, chunks):
                tally.heard(chunks: chunks, pieces: pieces.count)
                guard chunks > 0 else { continue }
                await deliver(phrases.take(pieces))
                for _ in 1 ..< chunks {
                    await deliver(phrases.take([]))
                }
            }
        }
        var last: [LivePhrases.Piece] = []
        switch await finish(id) {
        case .notCurrent, .gone: tally.notCurrent()
        case let .failed(error): tally.failed(error)
        case let .heard(pieces, _):
            tally.heard(chunks: 0, pieces: pieces.count)
            last = pieces
        }
        await deliver(phrases.finish(last))
        Log.info("draft", fields: [("live", "nemotron")] + tally.fields)
    }
}
