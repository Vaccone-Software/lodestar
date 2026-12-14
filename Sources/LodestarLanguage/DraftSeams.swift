import Foundation
import LodestarText

public struct Heard: Equatable, Sendable, Codable {
    public struct Word: Equatable, Sendable, Codable {
        public let text: String
        public let start: Double?
        public let end: Double?
        public let confidence: Double?

        public init(_ text: String, start: Double? = nil, end: Double? = nil, confidence: Double? = nil) {
            self.text = text
            self.start = start
            self.end = end
            self.confidence = confidence
        }
    }

    public let text: String
    public let words: [Word]

    public init(_ text: String, words: [Word] = []) {
        self.text = text
        self.words = words
    }

    public var start: Double? {
        words.first(where: { $0.start != nil })?.start
    }

    public var end: Double? {
        words.last(where: { $0.end != nil })?.end
    }
}

public extension Draft {
    enum Seams {
        static let dangling: Set<String> = Set("""
        a an the and but or nor because if than whether although though
        to of in on at for with by from into onto about over under between through via without within across against
        toward towards per
        i we they he she my your our their his her its
        very just really also
        """.split(whereSeparator: \.isWhitespace).map(String.init))

        static let endable: Set<String> = Set("""
        i her his
        to of in on at for with by from over about under through
        """.split(whereSeparator: \.isWhitespace).map(String.init))

        static let opens: Set<String> = Set("""
        i we you he she they it there
        but and however so then now okay ok well yes no also actually maybe
        """.split(whereSeparator: \.isWhitespace).map(String.init))

        public static func smoothed(_ text: String, isOrdinary: (String) -> Bool) -> (text: String, trailedOff: Bool) {
            var parts = pieces(text)
            guard parts.count > 1 || hasEllipsis(text) else { return (text, false) }
            if let first = parts.first {
                parts[0] = stripLeading(first)
            }
            var out = ""
            var trailedOff = false
            for (index, part) in parts.enumerated() {
                var piece = part.trimmingCharacters(in: .whitespaces)
                let isLast = index == parts.count - 1
                let trails = hasTrailingEllipsis(piece)
                if trails {
                    piece = stripTrailing(piece)
                }
                if out.isEmpty {
                    out = piece
                } else {
                    let decision = join(before: out, incoming: piece, pause: true, trailedOff: true,
                                        isOrdinary: isOrdinary)
                    out = decision.before + " " + decision.incoming
                }
                if isLast {
                    trailedOff = trails
                }
            }
            return (out.trimmingCharacters(in: .whitespaces), trailedOff)
        }

        public static func join(before: String, incoming: String, pause: Bool, trailedOff: Bool,
                                typedBetween: Bool = false,
                                isOrdinary: (String) -> Bool) -> (before: String, incoming: String)
        {
            guard !typedBetween, !incoming.isEmpty else { return (before, incoming) }
            let trimmed = before.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
            guard !trimmed.isEmpty else { return (before, incoming) }
            let endsWithPeriod = trimmed.hasSuffix(".") && !trimmed.hasSuffix("..")
            let candidate = (endsWithPeriod && pause) || trailedOff
            guard candidate else { return (before, incoming) }
            let last = lastWord(trimmed).lowercased()
            if dangling.contains(last), !(endable.contains(last) && opens.contains(firstWord(of: incoming))) {
                let kept = endsWithPeriod ? String(trimmed.dropLast()) : trimmed
                return (kept, lowered(incoming, isOrdinary: isOrdinary))
            }
            if trailedOff, !endsWithPeriod, let tail = trimmed.last, !".!?,;:".contains(tail) {
                return (trimmed + ".", raised(incoming))
            }
            return (before, incoming)
        }

        public static func lowered(_ text: String, isOrdinary: (String) -> Bool) -> String {
            guard let first = text.first, first.isUppercase else { return text }
            let word = String(text.prefix { $0.isLetter || $0.isNumber || $0 == "'" || $0 == "’" })
            guard canLower(word, isOrdinary: isOrdinary) else { return text }
            return first.lowercased() + text.dropFirst()
        }

        static func canLower(_ word: String, isOrdinary: (String) -> Bool) -> Bool {
            guard word.count > 1 else { return false }
            let lower = word.lowercased()
            if lower.hasPrefix("i'") || lower.hasPrefix("i’") {
                return false
            }
            if word.dropFirst().contains(where: \.isUppercase) {
                return false
            }
            return isOrdinary(lower)
        }

        static func raised(_ text: String) -> String {
            guard let first = text.first, first.isLowercase else { return text }
            return first.uppercased() + text.dropFirst()
        }

        static func firstWord(of text: String) -> String {
            let word = text.prefix { $0.isLetter || $0.isNumber }
            return word.lowercased()
        }

        static func lastWord(_ text: String) -> String {
            var word = ""
            for character in text.reversed() {
                if character.isLetter || character.isNumber || character == "'" || character == "’" {
                    word.insert(character, at: word.startIndex)
                } else if !word.isEmpty {
                    break
                }
            }
            return word
        }

        static func hasEllipsis(_ text: String) -> Bool {
            text.contains("…") || text.contains("...")
        }

        static func hasTrailingEllipsis(_ text: String) -> Bool {
            let t = text.trimmingCharacters(in: .whitespaces)
            return t.hasSuffix("…") || t.hasSuffix("...")
        }

        static func stripTrailing(_ text: String) -> String {
            var t = text.trimmingCharacters(in: .whitespaces)
            while t.hasSuffix("…") || t.hasSuffix(".") {
                t.removeLast()
            }
            return t.trimmingCharacters(in: .whitespaces)
        }

        static func stripLeading(_ text: String) -> String {
            var t = text.trimmingCharacters(in: .whitespaces)
            while t.hasPrefix("…") || t.hasPrefix(".") {
                t.removeFirst()
            }
            return t.trimmingCharacters(in: .whitespaces)
        }

        static func pieces(_ text: String) -> [String] {
            var out: [String] = []
            var current = ""
            let chars = Array(text)
            var i = 0
            while i < chars.count {
                current.append(chars[i])
                let isEllipsis = chars[i] == "…" || (chars[i] == "." && i >= 2 && chars[i - 1] == "." && chars[i - 2] == "."
                    && (i + 1 >= chars.count || chars[i + 1] != "."))
                if isEllipsis, i + 1 < chars.count,
                   chars[(i + 1)...].contains(where: { $0.isLetter || $0.isNumber })
                {
                    out.append(current)
                    current = ""
                }
                i += 1
            }
            if !current.isEmpty {
                out.append(current)
            }
            return out
        }
    }
}
