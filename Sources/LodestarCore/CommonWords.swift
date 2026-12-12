import Foundation
import NaturalLanguage
import Synchronization

public enum CommonWords {
    private struct State {
        var frequentListURL: URL?
        var frequent: [String: Int]?
        var embedding: NLEmbedding??
    }

    private static let state = Mutex(State())

    /// Lock-free once initialized via Swift's `dispatch_once`.
    private static let systemDictionary: Set<String> = {
        let text = (try? String(contentsOfFile: "/usr/share/dict/words", encoding: .utf8)) ?? ""
        return Set(text.split(separator: "\n").map(String.init))
    }()

    public static var frequentListURL: URL? {
        get { state.withLock { $0.frequentListURL } }
        set {
            state.withLock {
                if $0.frequentListURL != newValue {
                    $0.frequentListURL = newValue
                    $0.frequent = nil
                }
            }
        }
    }

    public static func warm() {
        _ = isCommon("the")
    }

    public static func isFrequent(_ word: String) -> Bool {
        let w = word.lowercased()
        let result = state.withLock { state -> Bool? in
            if state.frequent == nil {
                var table: [String: Int] = [:]
                if let url = state.frequentListURL, let text = try? String(contentsOf: url, encoding: .utf8) {
                    for (rank, line) in text.split(separator: "\n").enumerated() {
                        table[String(line)] = rank
                    }
                }
                state.frequent = table
            }
            guard let table = state.frequent, !table.isEmpty else { return nil }
            return table[w] != nil
        }
        guard let inTable = result else {
            return isCommon(w)
        }
        return inTable && isCommon(w)
    }

    public static func isCommon(_ word: String) -> Bool {
        let w = word.lowercased()
        guard !w.isEmpty, systemDictionary.contains(w) else { return false }
        return state.withLock { state in
            let embedding: NLEmbedding?
            if let cached = state.embedding {
                embedding = cached
            } else {
                let loaded = NLEmbedding.wordEmbedding(for: .english)
                state.embedding = loaded
                embedding = loaded
            }
            guard let embedding else { return true }
            return embedding.contains(w)
        }
    }
}
