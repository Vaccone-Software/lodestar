import Foundation

public enum Corrections {
    static let maxOld = 4
    static let maxNew = 3

    public static func learned(before: String, after: String, known: Set<String>, pronouncer: Pronouncer,
                               isCommon: @escaping @Sendable (String) -> Bool,
                               isFrequent: (@Sendable (String) -> Bool)? = nil) -> [String]
    {
        let known = Set(known.map { $0.lowercased() })
        var out: [String] = []
        for hunk in replacements(from: tokens(before), to: tokens(after)) {
            guard hunk.old.count <= maxOld, hunk.new.count <= maxNew else { continue }
            let term = trim(hunk.new.joined(separator: " "))
            let said = trim(hunk.old.joined(separator: " "))
            guard !term.isEmpty, !said.isEmpty, term.contains(where: \.isLetter) else { continue }
            func folded(_ s: String) -> String {
                s.lowercased().filter { !$0.isWhitespace }
            }
            guard folded(term) != folded(said) else { continue }
            let words = term.split(separator: " ").map { $0.lowercased() }
            guard !words.allSatisfy({ isCommon($0) }), !known.contains(term.lowercased()), !out.contains(term) else { continue }
            let matcher = NameMatcher(terms: [NameMatcher.Term(term)], pronouncer: pronouncer,
                                      isCommon: isCommon, isFrequent: isFrequent)
            let repaired = matcher.apply(said)
            guard !repaired.edits.isEmpty, repaired.text.contains(term) else { continue }
            out.append(term)
        }
        return out
    }

    static func tokens(_ text: String) -> [String] {
        text.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    static func trim(_ text: String) -> String {
        text.trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?\"'()[]{}“”‘’…").union(.whitespaces))
    }

    static func replacements(from old: [String], to new: [String]) -> [(old: [String], new: [String])] {
        let a = old.map { trim($0).lowercased() }, b = new.map { trim($0).lowercased() }
        var start = 0
        while start < a.count, start < b.count, a[start] == b[start] {
            start += 1
        }
        var endA = a.count, endB = b.count
        while endA > start, endB > start, a[endA - 1] == b[endB - 1] {
            endA -= 1; endB -= 1
        }
        let midA = Array(a[start ..< endA]), midB = Array(b[start ..< endB])
        guard midA.count * midB.count <= 250_000 else { return [] }
        var table = Array(repeating: Array(repeating: 0, count: midB.count + 1), count: midA.count + 1)
        for i in stride(from: midA.count - 1, through: 0, by: -1) {
            for j in stride(from: midB.count - 1, through: 0, by: -1) {
                table[i][j] = midA[i] == midB[j] ? table[i + 1][j + 1] + 1 : max(table[i + 1][j], table[i][j + 1])
            }
        }
        var hunks: [(old: [String], new: [String])] = []
        var i = 0, j = 0
        var pendingOld: [String] = [], pendingNew: [String] = []
        func flush() {
            if !pendingOld.isEmpty, !pendingNew.isEmpty {
                hunks.append((pendingOld, pendingNew))
            }
            pendingOld = []; pendingNew = []
        }
        while i < midA.count || j < midB.count {
            if i < midA.count, j < midB.count, midA[i] == midB[j] {
                flush(); i += 1; j += 1
            } else if j < midB.count, i == midA.count || table[i][j + 1] >= table[i + 1][j] {
                pendingNew.append(new[start + j]); j += 1
            } else {
                pendingOld.append(old[start + i]); i += 1
            }
        }
        flush()
        return hunks
    }
}
