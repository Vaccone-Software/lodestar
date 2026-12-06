import Foundation
import NaturalLanguage
import Synchronization

public struct EditorIssue: Equatable, Hashable {
    public enum Kind: String, Codable { case spelling, grammar }

    public var range: NSRange
    public var original: String
    public var replacement: String
    public var kind: Kind
    public var note: String?

    public init(range: NSRange, original: String, replacement: String, kind: Kind, note: String? = nil) {
        self.range = range
        self.original = original
        self.replacement = replacement
        self.kind = kind
        self.note = note
    }

    public var sort: String? {
        Self.sort(kind: kind, original: original, replacement: replacement)
    }

    public static func sort(kind: Kind, original: String, replacement: String) -> String? {
        guard kind == .grammar else { return nil }
        func words(_ text: String) -> [String] {
            text.split(whereSeparator: \.isWhitespace)
                .map { String($0.filter { $0.isLetter || $0.isNumber || $0 == "'" || $0 == "\u{2019}" }) }
                .filter { !$0.isEmpty }
        }
        let a = words(original), b = words(replacement)
        if a == b {
            return "punctuation"
        }
        if a.map({ $0.lowercased() }) == b.map({ $0.lowercased() }) {
            return "capital"
        }
        if b.count > a.count {
            return "added"
        }
        if b.count < a.count {
            return "removed"
        }
        return "word"
    }

    public func shifted(by offset: Int) -> EditorIssue {
        var moved = self
        moved.range.location += offset
        return moved
    }

    public var shown: String {
        note ?? replacement
    }

    public var label: String {
        if replacement.isEmpty {
            return "remove"
        }
        return kind == .spelling ? "spelling" : "grammar"
    }
}

public enum EditorText {
    public static func sentences(in text: String) -> [NSRange] {
        guard !text.isEmpty else { return [] }
        let ns = text as NSString
        var out: [NSRange] = []
        var lineStart = 0
        while lineStart <= ns.length {
            let lineRange = ns.lineRange(for: NSRange(location: lineStart, length: 0))
            let line = trimmed(lineRange, in: ns)
            if line.length > 0 {
                let piece = ns.substring(with: line)
                let tokenizer = NLTokenizer(unit: .sentence)
                tokenizer.string = piece
                tokenizer.enumerateTokens(in: piece.startIndex ..< piece.endIndex) { range, _ in
                    let local = NSRange(range, in: piece)
                    let sentence = trimmed(NSRange(location: line.location + local.location, length: local.length), in: ns)
                    if sentence.length > 0 {
                        out.append(sentence)
                    }
                    return true
                }
            }
            guard lineRange.length > 0, lineRange.location + lineRange.length > lineStart else { break }
            lineStart = lineRange.location + lineRange.length
            if lineStart >= ns.length {
                break
            }
        }
        return out
    }

    public static func quoteStart(in text: String) -> Int? {
        let ns = text as NSString
        let patterns = [
            "(?m)^On .{3,200}wrote:\\s*$",
            "(?m)^-{2,}\\s*Original Message\\s*-{2,}",
            "(?m)^_{10,}\\s*$",
            "(?m)^From: .+\\n(?:.*\\n){0,3}?(?:Sent|Date): ",
            "(?m)^>",
        ]
        var earliest: Int?
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { continue }
            earliest = min(earliest ?? match.range.location, match.range.location)
        }
        return earliest
    }

    /// Cached per sentence: the recognizer costs about 2 ms a sentence on the tap's thread, and macOS disables a slow tap.
    public static func isForeign(_ sentence: String) -> Bool {
        if let known = foreign.withLock({ $0.known[sentence] }) {
            return known
        }
        let answer = recognizesForeign(sentence)
        foreign.withLock {
            if $0.known.updateValue(answer, forKey: sentence) == nil {
                $0.order.append(sentence)
            }
            if $0.order.count > foreignCapacity {
                $0.known[$0.order.removeFirst()] = nil
            }
        }
        return answer
    }

    private struct ForeignAnswers {
        var known: [String: Bool] = [:]
        var order: [String] = []
    }

    private static let foreign = Mutex(ForeignAnswers())
    private static let foreignCapacity = 2048

    private static func recognizesForeign(_ sentence: String) -> Bool {
        guard sentence.split(whereSeparator: \.isWhitespace).count >= 3 else { return false }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(sentence)
        guard let language = recognizer.dominantLanguage, language != .english else { return false }
        return (recognizer.languageHypotheses(withMaximum: 1)[language] ?? 0) > 0.8
    }

    static func trimmed(_ range: NSRange, in text: NSString) -> NSRange {
        var start = range.location, end = range.location + range.length
        let space = CharacterSet.whitespacesAndNewlines
        while start < end, let scalar = UnicodeScalar(text.character(at: start)), space.contains(scalar) {
            start += 1
        }
        while end > start, let scalar = UnicodeScalar(text.character(at: end - 1)), space.contains(scalar) {
            end -= 1
        }
        return NSRange(location: start, length: end - start)
    }

    public static func protectedRanges(in text: String) -> [NSRange] {
        let ns = text as NSString
        var out: [NSRange] = []
        if let fence = try? NSRegularExpression(pattern: "```[\\s\\S]*?(```|$)") {
            out += fence.matches(in: text, range: NSRange(location: 0, length: ns.length)).map(\.range)
        }
        if let inline = try? NSRegularExpression(pattern: "`[^`\\n]+`") {
            out += inline.matches(in: text, range: NSRange(location: 0, length: ns.length)).map(\.range)
                .filter { range in !out.contains { NSIntersectionRange($0, range).length > 0 } }
        }
        if let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) {
            out += detector.matches(in: text, range: NSRange(location: 0, length: ns.length)).map(\.range)
        }
        if let shortcode = try? NSRegularExpression(pattern: ":[a-z0-9_+-]+:") {
            out += shortcode.matches(in: text, range: NSRange(location: 0, length: ns.length)).map(\.range)
        }
        if let quote = quoteStart(in: text) {
            out.append(NSRange(location: quote, length: ns.length - quote))
        }
        if let technical = try? NSRegularExpression(pattern: "(?<![\\w])(~|\\.{1,2})?/[\\w./~-]+|\\b[\\w.-]+(?:/[\\w.-]+)+|\\b\\w+_\\w+\\b|\\b\\w+\\.\\w+\\.\\w+\\b") {
            out += technical.matches(in: text, range: NSRange(location: 0, length: ns.length)).map(\.range)
        }
        return out
    }

    static func tokens(in text: NSString, range: NSRange) -> [(String, NSRange)] {
        var out: [(String, NSRange)] = []
        var index = range.location
        let end = range.location + range.length
        let space = CharacterSet.whitespacesAndNewlines
        func isSpace(_ i: Int) -> Bool {
            guard let scalar = UnicodeScalar(text.character(at: i)) else { return false }
            return space.contains(scalar)
        }
        while index < end {
            while index < end, isSpace(index) {
                index += 1
            }
            let start = index
            while index < end, !isSpace(index) {
                index += 1
            }
            if index > start {
                let r = NSRange(location: start, length: index - start)
                out.append((text.substring(with: r), r))
            }
        }
        return out
    }

    static func normalized(_ token: String) -> String {
        String(token.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
            .filter { $0.isLetter || $0.isNumber || $0 == "'" })
    }
}
