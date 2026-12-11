import Foundation

public struct EditorGuards: Equatable {
    public var vocabulary: Set<String>

    public init(vocabulary: Set<String> = []) {
        self.vocabulary = Set(vocabulary.map { $0.lowercased() })
    }
}

public enum EditorDiff {
    public static let maxBlock = 3

    public static func isReading(text: NSString, sentence: NSRange, corrected: String) -> Bool {
        let a = EditorText.tokens(in: text, range: sentence).map { EditorText.normalized($0.0) }
        let cleaned = clean(corrected)
        let b = EditorText.tokens(in: cleaned as NSString, range: NSRange(location: 0, length: (cleaned as NSString).length))
            .map { EditorText.normalized($0.0) }
        return isReading(a, b)
    }

    static func isReading(_ na: [String], _ nb: [String]) -> Bool {
        readingOpcodes(na, nb) != nil
    }

    private static func readingOpcodes(_ na: [String], _ nb: [String]) -> [Opcode]? {
        guard !na.isEmpty, !nb.isEmpty, nb.count <= na.count * 3 / 2 + 3 else { return nil }
        let blocks = opcodes(na, nb)
        let changed = blocks.filter { $0.kind != .equal }
            .reduce(0) { $0 + max($1.i2 - $1.i1, $1.j2 - $1.j1) }
        return changed <= max(maxBlock, na.count * 2 / 5) ? blocks : nil
    }

    public static func issues(text: NSString, sentence: NSRange, corrected: String,
                              guards: EditorGuards, protected: [NSRange]) -> [EditorIssue]
    {
        readIssues(text: text, sentence: sentence, corrected: corrected,
                   guards: guards, protected: protected) ?? []
    }

    /// Returns `nil` when `corrected` is not a reading of `sentence`, otherwise the extracted issues in one diff pass.
    public static func readIssues(text: NSString, sentence: NSRange, corrected: String,
                                  guards: EditorGuards, protected: [NSRange]) -> [EditorIssue]?
    {
        let a = EditorText.tokens(in: text, range: sentence)
        let cleaned = clean(corrected)
        let b = EditorText.tokens(in: cleaned as NSString,
                                  range: NSRange(location: 0, length: (cleaned as NSString).length))
        let na = a.map { EditorText.normalized($0.0) }
        let nb = b.map { EditorText.normalized($0.0) }
        guard let blocks = readingOpcodes(na, nb) else { return nil }
        let firstWord = a.firstIndex { $0.0.contains(where: \.isLetter) } ?? 0
        var out: [EditorIssue] = []
        for block in blocks where block.kind == .equal {
            let (writer, model) = (a[block.i1], b[block.j1].0)
            guard let fixed = punctuationOrCaseFix(writer.0, model, first: block.i1 <= firstWord,
                                                   next: na.indices.contains(block.i1 + 1) ? na[block.i1 + 1] : nil,
                                                   afterNext: na.indices.contains(block.i1 + 2) ? na[block.i1 + 2] : "",
                                                   opens: block.i1 == firstWord) else { continue }
            if protected.contains(where: { NSIntersectionRange($0, writer.1).length > 0 }) {
                continue
            }
            out.append(EditorIssue(range: writer.1, original: writer.0, replacement: fixed.text,
                                   kind: .grammar, note: fixed.note))
        }
        for block in blocks where block.kind != .equal {
            let (i1, i2, j1, j2) = (block.i1, block.i2, block.j1, block.j2)
            guard max(i2 - i1, j2 - j1) <= maxBlock else { continue }
            let src = na[i1 ..< i2].filter { !$0.isEmpty }.joined(separator: " ")
            let dst = nb[j1 ..< j2].filter { !$0.isEmpty }.joined(separator: " ")
            guard src != dst else { continue }
            func doubled(_ k: Int) -> Bool {
                (k > 0 && na[k] == na[k - 1]) || (k + 1 < na.count && na[k] == na[k + 1])
            }
            if (i1 ..< i2).contains(where: { isName(a[$0].0, first: $0 <= firstWord) && !doubled($0) }) {
                continue
            }
            if block.kind == .delete, !(i1 ..< i2).allSatisfy(doubled) {
                continue
            }
            if (i1 ..< i2).contains(where: { EditorSpelling.casual.contains(na[$0]) }) {
                continue
            }
            let rawSrc = a[i1 ..< i2].map(\.0).joined(), rawDst = b[j1 ..< j2].map(\.0).joined()
            if rawSrc.contains("-") || rawDst.contains("-"),
               src.replacingOccurrences(of: " ", with: "") == dst.replacingOccurrences(of: " ", with: "")
            {
                continue
            }
            if (i1 ..< i2).contains(where: { guards.vocabulary.contains(na[$0]) }) {
                continue
            }
            if expandsContractions(Array(na[i1 ..< i2]), Array(nb[j1 ..< j2])) {
                continue
            }
            if sameNumber(Array(na[i1 ..< i2]), Array(nb[j1 ..< j2])) {
                continue
            }

            var from = i1, to = i2
            var tokens = b[j1 ..< j2].map(\.0)
            if block.kind == .insert || block.kind == .delete {
                if i2 < a.count {
                    to = i2 + 1
                    tokens = tokens + [a[i2].0]
                } else if i1 > 0 {
                    from = i1 - 1
                    tokens = [a[i1 - 1].0] + tokens
                } else {
                    continue
                }
            }
            let span = NSRange(location: a[from].1.location,
                               length: a[to - 1].1.location + a[to - 1].1.length - a[from].1.location)
            if protected.contains(where: { NSIntersectionRange($0, span).length > 0 }) {
                continue
            }
            var replacement = shaped(tokens, like: Array(a[from ..< to].map(\.0)))
            if curls(text, sentence) {
                replacement = replacement.replacingOccurrences(of: "'", with: "\u{2019}")
            }
            let original = text.substring(with: span)
            guard replacement != original else { continue }
            out.append(EditorIssue(range: span, original: original, replacement: replacement,
                                   kind: .grammar))
        }
        return out
    }

    static func curls(_ text: NSString, _ sentence: NSRange) -> Bool {
        let own = text.substring(with: sentence)
        if own.contains("\u{2019}") {
            return true
        }
        if own.contains("'") {
            return false
        }
        return text.range(of: "\u{2019}").location != NSNotFound
    }

    static let closedClass: Set<String> = [
        "a", "an", "the", "this", "that", "these", "those", "my", "your", "his", "her", "its", "our",
        "their", "is", "are", "was", "were", "be", "been", "am", "and", "or", "but", "of", "to", "in",
        "on", "at", "for", "with", "from", "by", "as", "it", "we", "you", "he", "she", "they", "me",
        "him", "us", "them", "so", "if", "then", "than", "not", "no", "do", "does", "did", "have", "has",
        "had", "would", "can", "could", "should", "just", "very", "some", "any", "all",
    ]

    static let clauseOpeners: Set<String> = [
        "and", "because", "when", "but", "or", "while", "though", "although", "since", "yet", "as",
    ]

    static let openingWords: Set<String> = [
        "however", "also", "so", "actually", "honestly", "well", "yes", "no", "okay", "please",
    ]

    static func isStyleComma(word: String, next: String?, afterNext: String, opens: Bool) -> Bool {
        if opens, openingWords.contains(EditorText.normalized(word)) {
            return true
        }
        guard let next else { return false }
        return clauseOpeners.contains(next) || (next == "so" && afterNext == "that")
    }

    static func expandsContractions(_ src: [String], _ dst: [String]) -> Bool {
        guard !src.isEmpty, src.contains(where: { $0.contains("'") }) else { return false }
        var options: [[String]] = [[]]
        for token in src {
            let forms = expansions(of: token)
            options = options.flatMap { head in forms.map { head + $0 } }
        }
        return options.contains { $0 == dst || $0.joined() == dst.joined() }
    }

    private static func expansions(of token: String) -> [[String]] {
        guard let apostrophe = token.lastIndex(of: "'") else { return [[token]] }
        let stem = String(token[..<apostrophe]), tail = String(token[token.index(after: apostrophe)...])
        switch tail {
        case "re": return [[stem, "are"]]
        case "ll": return [[stem, "will"]]
        case "ve": return [[stem, "have"]]
        case "m": return [[stem, "am"]]
        case "d": return [[stem, "would"], [stem, "had"]]
        case "s": return stem == "let" ? [[stem, "us"]] : [[stem, "is"], [stem, "has"]]
        case "t" where stem.hasSuffix("n"):
            let base = String(stem.dropLast())
            switch base {
            case "wo": return [["will", "not"]]
            case "ca": return [["can", "not"], ["cannot"]]
            case "sha": return [["shall", "not"]]
            case "ai": return [[token]]
            default: return [[base, "not"]]
            }
        default: return [[token]]
        }
    }

    static func sameNumber(_ src: [String], _ dst: [String]) -> Bool {
        guard let a = numberValue(src), let b = numberValue(dst), a == b else { return false }
        return src.allSatisfy { $0.allSatisfy(\.isNumber) } != dst.allSatisfy { $0.allSatisfy(\.isNumber) }
    }

    private static let units: [String: Int] = [
        "zero": 0, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8,
        "nine": 9, "ten": 10, "eleven": 11, "twelve": 12, "thirteen": 13, "fourteen": 14, "fifteen": 15,
        "sixteen": 16, "seventeen": 17, "eighteen": 18, "nineteen": 19,
    ]
    private static let tens: [String: Int] = [
        "twenty": 20, "thirty": 30, "forty": 40, "fifty": 50, "sixty": 60, "seventy": 70, "eighty": 80, "ninety": 90,
    ]

    private static func numberValue(_ tokens: [String]) -> Int? {
        if tokens.count == 1, let digits = Int(tokens[0]), tokens[0].allSatisfy(\.isNumber) {
            return digits
        }
        var total = 0, current = 0, any = false
        for token in tokens {
            if let n = units[token] {
                current += n
            } else if let n = tens[token] {
                current += n
            } else if let ten = tens.first(where: { token.hasPrefix($0.key) && units[String(token.dropFirst($0.key.count))] != nil }) {
                current += ten.value + units[String(token.dropFirst(ten.key.count))]!
            } else if token == "hundred" {
                current = max(current, 1) * 100
            } else if token == "and", any {
                continue
            } else {
                return nil
            }
            any = true
        }
        total += current
        return any ? total : nil
    }

    static func punctuationOrCaseFix(_ writer: String, _ model: String, first: Bool,
                                     next: String? = nil, afterNext: String = "",
                                     opens: Bool = false) -> (text: String, note: String)?
    {
        var text = writer
        var notes: [String] = []
        let writerTail = String(writer.reversed().prefix { !$0.isLetter && !$0.isNumber && $0 != "'" }.reversed())
        let modelTail = String(model.reversed().prefix { !$0.isLetter && !$0.isNumber && $0 != "'" }.reversed())
        let replaced = modelTail.contains { ".;:!?".contains($0) }
        let style = isStyleComma(word: writer, next: next, afterNext: afterNext, opens: opens)
        for mark in [",", ";"] where writerTail.contains(mark) && !modelTail.contains(mark) && !replaced
            && !(mark == "," && style)
        {
            if let at = text.lastIndex(of: Character(mark)) {
                text.remove(at: at)
            }
            notes.append(mark == "," ? "remove comma" : "remove semicolon")
        }
        if !first, let w = writer.first(where: \.isLetter), w.isUppercase,
           let m = model.first(where: \.isLetter), m.isLowercase,
           closedClass.contains(EditorText.normalized(writer)), writer.filter(\.isLetter).count > 1
        {
            if let index = text.firstIndex(where: \.isLetter) {
                text.replaceSubrange(index ... index, with: String(text[index]).lowercased())
            }
            notes.append("lowercase")
        }
        return notes.isEmpty || text == writer ? nil : (text, notes.joined(separator: ", "))
    }

    static func isName(_ token: String, first: Bool) -> Bool {
        guard !first, let letter = token.first(where: \.isLetter), letter.isUppercase else { return false }
        let bare = token.filter(\.isLetter)
        return !(bare == "I" || token.hasPrefix("I'") || token.hasPrefix("I\u{2019}"))
    }

    static func shaped(_ tokens: [String], like original: [String]) -> String {
        guard var words = Optional(tokens), !words.isEmpty, let first = original.first,
              let last = original.last else { return tokens.joined(separator: " ") }
        let lead = String(first.prefix { !$0.isLetter && !$0.isNumber })
        let tail = String(last.reversed().prefix { !$0.isLetter && !$0.isNumber && $0 != "'" }.reversed())
        words[0] = String(words[0].drop { !$0.isLetter && !$0.isNumber })
        let lastIndex = words.count - 1
        while let c = words[lastIndex].last, !c.isLetter, !c.isNumber, c != "'" {
            words[lastIndex].removeLast()
        }
        if let writerFirst = first.first(where: \.isLetter), let modelFirst = words[0].first,
           words[0] != words[0].uppercased() || words[0].count == 1
        {
            if writerFirst.isLowercase, modelFirst.isUppercase {
                words[0] = words[0].prefix(1).lowercased() + words[0].dropFirst()
            } else if writerFirst.isUppercase, modelFirst.isLowercase {
                words[0] = words[0].prefix(1).uppercased() + words[0].dropFirst()
            }
        }
        return lead + words.joined(separator: " ") + tail
    }

    static func clean(_ reply: String) -> String {
        var s = reply
        if let close = s.range(of: "</think>") {
            s = String(s[close.upperBound...])
        }
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["Corrected text:", "Corrected:", "Here is the corrected text:"] where s.hasPrefix(prefix) {
            s = String(s.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if s.count > 1, let f = s.first, let l = s.last, (f == "\"" && l == "\"") || (f == "\u{201C}" && l == "\u{201D}") {
            s = String(s.dropFirst().dropLast())
        }
        return s.components(separatedBy: .newlines).first ?? s
    }

    struct Opcode: Equatable {
        enum Kind { case equal, replace, delete, insert }
        let kind: Kind
        let i1: Int, i2: Int, j1: Int, j2: Int
    }

    static func opcodes(_ a: [String], _ b: [String]) -> [Opcode] {
        let n = a.count, m = b.count
        var lcs = Array(repeating: Array(repeating: 0, count: m + 1), count: n + 1)
        if n > 0, m > 0 {
            for i in stride(from: n - 1, through: 0, by: -1) {
                for j in stride(from: m - 1, through: 0, by: -1) {
                    lcs[i][j] = a[i] == b[j] ? lcs[i + 1][j + 1] + 1 : max(lcs[i + 1][j], lcs[i][j + 1])
                }
            }
        }
        var matches: [(Int, Int)] = []
        var i = 0, j = 0
        while i < n, j < m {
            if a[i] == b[j] {
                matches.append((i, j)); i += 1; j += 1
            } else if lcs[i + 1][j] >= lcs[i][j + 1] {
                i += 1
            } else {
                j += 1
            }
        }
        var out: [Opcode] = []
        var ai = 0, bj = 0
        for (mi, mj) in matches + [(n, m)] {
            if ai < mi || bj < mj {
                let kind: Opcode.Kind = ai < mi && bj < mj ? .replace : ai < mi ? .delete : .insert
                out.append(Opcode(kind: kind, i1: ai, i2: mi, j1: bj, j2: mj))
            }
            if mi < n, mj < m {
                out.append(Opcode(kind: .equal, i1: mi, i2: mi + 1, j1: mj, j2: mj + 1))
            }
            ai = mi + 1; bj = mj + 1
        }
        return out
    }
}
