import Foundation

public enum Fuzzy {
    public static func score(query: String, candidate: String,
                             lengthPenalty: Double = 0.01) -> Double?
    {
        if query.isEmpty {
            return 0
        }
        let q = Array(query.lowercased())
        let lower = Array(candidate.lowercased())
        var qi = 0
        var score = 0.0
        var lastMatch = -10

        var i = 0
        var previousOriginal: Character?
        for original in candidate {
            defer { previousOriginal = original; i += 1 }
            guard qi < q.count, i < lower.count, lower[i] == q[qi] else { continue }
            var gain = 1.0
            if i == 0 {
                gain += 3
            } else {
                let previous = lower[i - 1]
                if previous == " " || previous == "-" || previous == "." || previous == "_" {
                    gain += 2.5
                } else if original.isUppercase, previousOriginal?.isLowercase == true {
                    gain += 2
                }
            }
            if i == lastMatch + 1 {
                gain += 1.5
            }
            score += gain
            lastMatch = i
            qi += 1
        }

        guard qi == q.count else { return nil }
        score -= Double(lower.count) * lengthPenalty
        if lower.starts(with: q) {
            score += 2
        }
        return score
    }

    public static func rank<T>(query: String, candidates: [T], key: (T) -> String) -> [T] {
        candidates
            .compactMap { item -> (T, Double)? in
                guard let s = score(query: query, candidate: key(item)) else { return nil }
                return (item, s)
            }
            .sorted { $0.1 > $1.1 }
            .map(\.0)
    }

    public static func titleAffinity(of candidate: String, against target: String) -> Int {
        let floor = 4
        let band = 1000
        let c = candidate.lowercased()
        let t = target.lowercased()
        guard !c.isEmpty, !t.isEmpty else { return 0 }
        if c == t {
            return 3 * band
        }
        let overlap = min(c.count, t.count)
        if overlap >= floor, c.contains(t) || t.contains(c) {
            return 2 * band + min(overlap, band - 1)
        }
        let shared = zip(c, t).prefix { $0 == $1 }.count
        return shared >= floor ? band + min(shared, band - 1) : 0
    }
}
