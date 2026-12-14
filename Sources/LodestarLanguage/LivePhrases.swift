import Foundation

public struct LivePhrases: Sendable {
    public struct Piece: Equatable, Sendable {
        public let text: String
        public let start: Double
        public let end: Double
        public init(_ text: String, start: Double, end: Double) {
            self.text = text
            self.start = start
            self.end = end
        }
    }

    public enum Event: Equatable, Sendable {
        case volatile(String)
        case settled(Heard)
    }

    public static let quietAfterSentence = 1
    public static let quietAfterWord = 2

    private var open: [Piece] = []
    private var quiet = 0

    public init() {}

    public mutating func take(_ pieces: [Piece]) -> [Event] {
        guard pieces.isEmpty else {
            open += pieces
            quiet = 0
            let text = Self.heard(open).text
            return text.isEmpty ? [] : [.volatile(text)]
        }
        guard !open.isEmpty else { return [] }
        quiet += 1
        let heard = Self.heard(open)
        let ended = heard.text.last.map { ".?!".contains($0) } ?? false
        guard quiet >= (ended ? Self.quietAfterSentence : Self.quietAfterWord) else { return [] }
        open = []
        quiet = 0
        return heard.text.isEmpty ? [] : [.settled(heard)]
    }

    public mutating func finish(_ pieces: [Piece] = []) -> [Event] {
        open += pieces
        defer { open = []; quiet = 0 }
        let heard = Self.heard(open)
        return heard.text.isEmpty ? [] : [.settled(heard)]
    }

    public static func heard(_ pieces: [Piece]) -> Heard {
        var words: [(text: String, start: Double, end: Double)] = []
        for piece in pieces {
            let starts = piece.text.hasPrefix("▁")
            let body = starts ? String(piece.text.dropFirst()) : piece.text
            if starts || words.isEmpty {
                guard !body.isEmpty || !words.isEmpty || starts else { continue }
                words.append((body, piece.start, piece.end))
            } else {
                words[words.count - 1].text += body
                words[words.count - 1].end = piece.end
            }
        }
        words = words.filter { !$0.text.isEmpty }
        let made = words.enumerated().map { i, word in
            Heard.Word(i == 0 ? word.text : " " + word.text, start: word.start, end: word.end)
        }
        return Heard(made.map(\.text).joined(), words: made)
    }
}
