import Foundation
import LodestarLanguage

// Ported from FluidAudio (Apache License 2.0, Copyright FluidInference).

struct ParakeetToken: Equatable, Sendable {
    var id: Int
    var frame: Int
    var confidence: Float
    var duration: Int

    init(_ id: Int, frame: Int, confidence: Float = 1, duration: Int = 0) {
        self.id = id
        self.frame = frame
        self.confidence = confidence
        self.duration = duration
    }
}

struct ParakeetVocabulary: Sendable {
    static let boundary = "\u{2581}"

    let pieces: [Int: String]

    init(_ pieces: [Int: String]) {
        self.pieces = pieces
    }

    init(json data: Data) throws {
        let object = try JSONSerialization.jsonObject(with: data)
        var pieces: [Int: String] = [:]
        if let array = object as? [String] {
            for (id, piece) in array.enumerated() {
                pieces[id] = piece
            }
        } else if let map = object as? [String: String] {
            for (key, piece) in map {
                if let id = Int(key) {
                    pieces[id] = piece
                }
            }
        } else {
            throw ParakeetEar.Failure.badVocabulary
        }
        guard !pieces.isEmpty else { throw ParakeetEar.Failure.badVocabulary }
        self.pieces = pieces
    }

    subscript(id: Int) -> String? {
        pieces[id]
    }

    func text(_ ids: [Int]) -> String {
        ids.compactMap { pieces[$0] }.filter { !$0.isEmpty }.joined()
            .replacingOccurrences(of: Self.boundary, with: " ")
            .trimmingCharacters(in: .whitespaces)
    }

    static func startsWord(_ piece: String) -> Bool {
        piece.hasPrefix(boundary) || piece.hasPrefix(" ")
    }

    static func isPunctuation(_ piece: String) -> Bool {
        !piece.isEmpty && piece.unicodeScalars.allSatisfy {
            CharacterSet.punctuationCharacters.contains($0) || CharacterSet.symbols.contains($0)
        }
    }
}

enum ParakeetTiming {
    static let sampleRate = 16000
    static let samplesPerFrame = 1280
    static let secondsPerFrame = Double(samplesPerFrame) / Double(sampleRate)
    static let emissionDelayFrames = 1

    static func times(_ tokens: [ParakeetToken]) -> [(start: Double, end: Double)] {
        var result: [(start: Double, end: Double)] = []
        result.reserveCapacity(tokens.count)
        for (i, token) in tokens.enumerated() {
            let frame = max(0, token.frame - emissionDelayFrames)
            let start = Double(frame) * secondsPerFrame
            let end: Double
            if token.duration > 0 {
                end = start + max(Double(token.duration) * secondsPerFrame, secondsPerFrame)
            } else if i + 1 < tokens.count {
                let next = Double(max(0, tokens[i + 1].frame - emissionDelayFrames)) * secondsPerFrame
                end = max(next, start + secondsPerFrame)
            } else {
                end = start + secondsPerFrame
            }
            result.append((start, max(end, start + 0.001)))
        }
        return result
    }

    static func heard(_ tokens: [ParakeetToken], vocabulary: ParakeetVocabulary) -> Heard {
        let text = vocabulary.text(tokens.map(\.id))
        let times = times(tokens)
        var words: [Heard.Word] = []
        var current = ""
        var start = 0.0, end = 0.0
        var confidences: [Float] = []
        func flush() {
            let word = current.trimmingCharacters(in: .whitespaces)
            if !word.isEmpty {
                let mean = confidences.isEmpty ? nil : Double(confidences.reduce(0, +) / Float(confidences.count))
                words.append(Heard.Word(word, start: start, end: end, confidence: mean))
            }
            current = ""
            confidences = []
        }
        for (token, time) in zip(tokens, times) {
            guard let piece = vocabulary[token.id], !piece.isEmpty else { continue }
            if ParakeetVocabulary.startsWord(piece) || current.isEmpty {
                flush()
                current = piece.replacingOccurrences(of: ParakeetVocabulary.boundary, with: "")
                    .trimmingCharacters(in: .whitespaces)
                start = time.start
            } else {
                current += piece
            }
            end = time.end
            confidences.append(token.confidence)
        }
        flush()
        return Heard(text, words: words)
    }
}
