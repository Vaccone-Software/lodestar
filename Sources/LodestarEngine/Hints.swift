import Foundation

public enum HintLabels {
    public static let homeRow = "jklfdsahg"

    public static func sanitize(_ alphabet: String) -> [Character] {
        var seen = Set<Character>()
        var letters: [Character] = []
        for ch in alphabet.lowercased() where ch.isLetter && !seen.contains(ch) {
            seen.insert(ch)
            letters.append(ch)
        }
        return letters.count >= 4 ? letters : Array(homeRow)
    }

    public static func labels(count: Int, alphabet: String) -> [String] {
        let letters = sanitize(alphabet)
        guard count > 0 else { return [] }
        if count <= letters.count {
            return letters.prefix(count).map(String.init)
        }
        var pairs: [String] = []
        outer: for first in letters {
            for second in letters {
                pairs.append("\(first)\(second)")
                if pairs.count >= count {
                    break outer
                }
            }
        }
        return pairs
    }

    public static func capacity(alphabet: String) -> Int {
        let n = sanitize(alphabet).count
        return n * n
    }

    public static func chipped(unreachable: [Bool], alphabet: String) -> [Int] {
        let letters = sanitize(alphabet)
        let indices = Array(unreachable.indices)
        let chosen = unreachable.count <= letters.count
            ? indices
            : indices.filter { unreachable[$0] }
        return Array(chosen.prefix(letters.count * letters.count))
    }

    public static func paintsWord(target: CGRect, words: [CGRect],
                                  inside share: CGFloat = 0.7) -> Bool
    {
        guard !target.isNull, !target.isEmpty else { return false }
        return words.contains { word in
            guard !word.isNull, !word.isEmpty, word.intersects(target) else { return false }
            let shared = word.intersection(target)
            guard !shared.isNull else { return false }
            return shared.width * shared.height >= word.width * word.height * share
        }
    }

    public struct Candidate: Equatable {
        public let visible: Bool
        public let pressable: Bool
        public let startsWord: Bool

        public init(visible: Bool, pressable: Bool, startsWord: Bool) {
            self.visible = visible
            self.pressable = pressable
            self.startsWord = startsWord
        }

        fileprivate var rank: Int {
            (pressable ? 2 : 0) + (startsWord ? 1 : 0)
        }
    }

    public static func best(among candidates: [Candidate]) -> Int? {
        var best: Int?
        for (index, candidate) in candidates.enumerated() where candidate.visible {
            if let standing = best, candidates[standing].rank >= candidate.rank {
                continue
            }
            best = index
        }
        return best
    }

    public static func startsWord(_ range: NSRange, in text: NSString) -> Bool {
        guard range.location > 0, range.location <= text.length else { return range.location == 0 }
        guard let before = Unicode.Scalar(text.character(at: range.location - 1)) else { return false }
        return !CharacterSet.alphanumerics.contains(before)
    }

    public static func spendChipsNow(harvested: Int?, alphabet: Int,
                                     words: Int, forced: Bool) -> Bool
    {
        guard let harvested else { return false }
        return harvested <= alphabet || words > 0 || forced
    }

    public enum Match: Equatable {
        case none
        case partial
        case exact(Int)
    }

    public static func match(typed: String, labels: [String]) -> Match {
        guard !typed.isEmpty else { return labels.isEmpty ? .none : .partial }
        if let index = labels.firstIndex(of: typed) {
            return .exact(index)
        }
        return labels.contains { $0.hasPrefix(typed) } ? .partial : .none
    }
}

public enum HintStep: Equatable {
    case pending
    case fired
    case firedStaying
    case firedFocus
    case ignored
    case handBack
}
