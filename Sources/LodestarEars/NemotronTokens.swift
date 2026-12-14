import Foundation
import LodestarLanguage

// Ported from FluidAudio (Apache License 2.0, Copyright FluidInference).

public extension NemotronStream {
    struct Token: Equatable, Sendable {
        public let text: String
        public let start: Double
        public let end: Double

        public init(_ text: String, start: Double, end: Double) {
            self.text = text; self.start = start; self.end = end
        }
    }

    internal static let boundary = "\u{2581}"

    static func text(_ tokens: [Token]) -> String {
        tokens.map(\.text).joined()
            .replacingOccurrences(of: boundary, with: " ")
            .trimmingCharacters(in: .whitespaces)
    }

    static func words(_ tokens: [Token]) -> [Heard.Word] {
        var words: [Heard.Word] = []
        var current = ""
        var start = 0.0, end = 0.0
        func flush() {
            if !current.isEmpty {
                words.append(Heard.Word(current, start: start, end: end))
            }
            current = ""
        }
        for token in tokens {
            let parts = token.text.replacingOccurrences(of: boundary, with: " ")
                .split(separator: " ", omittingEmptySubsequences: false)
            for (n, part) in parts.enumerated() {
                if n > 0 {
                    flush()
                }
                guard !part.isEmpty else { continue }
                if current.isEmpty {
                    start = token.start
                }
                current += part
                end = token.end
            }
        }
        flush()
        return words
    }

    static func heard(_ tokens: [Token]) -> Heard {
        Heard(text(tokens), words: words(tokens))
    }
}

struct NemotronVocabulary: Sendable {
    let pieces: [Int: String]

    init(_ pieces: [Int: String]) {
        self.pieces = pieces
    }

    init(json data: Data) throws {
        guard let map = try JSONSerialization.jsonObject(with: data) as? [String: String] else {
            throw NemotronStream.Failure.badVocabulary
        }
        var pieces: [Int: String] = [:]
        for (key, piece) in map {
            if let id = Int(key) {
                pieces[id] = piece
            }
        }
        guard !pieces.isEmpty else { throw NemotronStream.Failure.badVocabulary }
        self.pieces = pieces
    }

    subscript(id: Int) -> String? {
        pieces[id]
    }
}
