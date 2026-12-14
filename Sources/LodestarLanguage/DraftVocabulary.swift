import Foundation

public enum DraftVocabulary {
    public static let cap = 30

    public static func told(_ words: [String], recent: [String], cap: Int = DraftVocabulary.cap) -> [String] {
        guard words.count > cap else { return words }
        let known = Set(words)
        var chosen: [String] = []
        var seen = Set<String>()
        for word in recent where known.contains(word) && seen.insert(word).inserted {
            chosen.append(word)
            if chosen.count == cap {
                return chosen
            }
        }
        for word in words where seen.insert(word).inserted {
            chosen.append(word)
            if chosen.count == cap {
                break
            }
        }
        return chosen
    }
}

public struct RecentWords: Equatable, Sendable {
    public private(set) var order: [String] = []
    public static let kept = 100

    public init() {}

    public mutating func touch(_ words: [String]) {
        guard !words.isEmpty else { return }
        var seen = Set<String>()
        let fresh = words.reversed().filter { seen.insert($0).inserted }
        order = fresh + order.filter { !seen.contains($0) }
        if order.count > Self.kept {
            order.removeLast(order.count - Self.kept)
        }
    }
}
