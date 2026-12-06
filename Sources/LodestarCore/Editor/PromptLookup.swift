import Foundation

public enum PromptLookup {
    public static let longestMatch = 3

    public static func draft(after written: [Int], in source: [Int], limit: Int) -> [Int] {
        guard limit > 0, !source.isEmpty else { return [] }
        guard !written.isEmpty else { return Array(source.prefix(limit)) }
        for n in stride(from: min(longestMatch, written.count), through: 1, by: -1) {
            let tail = Array(written.suffix(n))
            var best: Int?
            var i = 0
            while i + n < source.count {
                if source[i] == tail[0], Array(source[i ..< (i + n)]) == tail {
                    let end = i + n
                    if best.map({ abs(end - written.count) < abs($0 - written.count) }) ?? true {
                        best = end
                    }
                }
                i += 1
            }
            if let best {
                return Array(source[best ..< min(source.count, best + limit)])
            }
        }
        return []
    }

    public static func accepted(_ guess: [Int], predicted: [Int]) -> Int {
        var count = 0
        while count < guess.count, count < predicted.count, predicted[count] == guess[count] {
            count += 1
        }
        return count
    }
}
