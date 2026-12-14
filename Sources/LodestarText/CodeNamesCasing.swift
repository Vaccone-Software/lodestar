import Foundation

public enum CodeNames {
    public enum Style: CaseIterable, Sendable {
        case words, pascal, camel, snake, kebab, upperSnake
    }

    public static func style(of text: String) -> Style {
        if text.contains(" ") {
            return .words
        }
        if text.contains("_") {
            return text.contains(where: \.isLowercase) ? .snake : .upperSnake
        }
        if text.contains("-") {
            return .kebab
        }
        if let first = text.first, first.isUppercase, text.dropFirst().contains(where: \.isUppercase) {
            return .pascal
        }
        if text.dropFirst().contains(where: \.isUppercase) {
            return .camel
        }
        return .words
    }

    public static func restyled(_ text: String, as style: Style, isWord: (String) -> Bool) -> String {
        let (words, ext) = parts(of: text, isWord: isWord)
        guard !words.isEmpty else { return text }
        return written(words, as: style) + ext
    }

    public static func written(_ words: [String], as style: Style) -> String {
        let lower = words.map { $0.lowercased() }
        switch style {
        case .words: return lower.joined(separator: " ")
        case .pascal: return lower.map(capitalized).joined()
        case .camel: return (lower.first ?? "") + lower.dropFirst().map(capitalized).joined()
        case .snake: return lower.joined(separator: "_")
        case .kebab: return lower.joined(separator: "-")
        case .upperSnake: return lower.map { $0.uppercased() }.joined(separator: "_")
        }
    }

    static func capitalized(_ word: String) -> String {
        guard let first = word.first else { return word }
        return first.uppercased() + word.dropFirst()
    }

    static func parts(of text: String, isWord: (String) -> Bool) -> (words: [String], ext: String) {
        var body = text.trimmingCharacters(in: .whitespaces)
        var ext = ""
        let spoken = body.components(separatedBy: " dot ")
        if spoken.count == 2, !spoken[1].contains(" ") {
            body = spoken[0]
            ext = "." + spoken[1].lowercased()
        } else if let dot = body.lastIndex(of: "."), !body[body.index(after: dot)...].contains(where: { !$0.isLetter && !$0.isNumber }),
                  dot != body.startIndex
        {
            ext = String(body[dot...]).lowercased()
            body = String(body[..<dot])
        }
        var words: [String] = []
        for chunk in body.split(whereSeparator: { $0 == " " || $0 == "_" || $0 == "-" }) {
            words += camelWords(String(chunk))
        }
        if words.count == 1, let only = words.first, only == only.lowercased(),
           let split = segment(only, isWord: isWord), split.count > 1
        {
            words = split
        }
        return (words.map { $0.lowercased() }, ext)
    }

    package static func camelWords(_ word: String) -> [String] {
        var out: [String] = []
        var current = ""
        let chars = Array(word)
        for (i, c) in chars.enumerated() {
            if !current.isEmpty {
                let prev = current.last!
                let next = i + 1 < chars.count ? chars[i + 1] : nil
                if (c.isUppercase && prev.isLowercase) || (c.isUppercase && prev.isUppercase && (next?.isLowercase ?? false))
                    || (c.isNumber != prev.isNumber)
                {
                    out.append(current)
                    current = ""
                }
            }
            current.append(c)
        }
        if !current.isEmpty {
            out.append(current)
        }
        return out
    }

    static func segment(_ word: String, isWord: (String) -> Bool) -> [String]? {
        let chars = Array(word)
        let n = chars.count
        guard n >= 4, n <= 40 else { return nil }
        var best: [[String]?] = Array(repeating: nil, count: n + 1)
        best[0] = []
        for end in 1 ... n {
            for start in stride(from: end - 1, through: 0, by: -1) {
                guard let head = best[start], end - start >= 2 || (end - start == 1 && "ai".contains(chars[start])) else { continue }
                let piece = String(chars[start ..< end])
                guard isWord(piece) else { continue }
                let candidate = head + [piece]
                if best[end] == nil || candidate.count < best[end]!.count {
                    best[end] = candidate
                }
            }
        }
        return best[n]
    }
}
