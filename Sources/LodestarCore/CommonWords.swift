import Foundation
import NaturalLanguage
import Synchronization

public enum CommonWords {
    private struct State {
        var frequentListURL: URL?
        var frequent: [String: Int]?
        var dictionary: Set<String>?
        var vectors: NLEmbedding??
    }

    private static let state = Mutex(State())

    public static var frequentListURL: URL? {
        get { state.withLock { $0.frequentListURL } }
        set { state.withLock { $0.frequentListURL = newValue } }
    }

    public static func warm() {
        _ = isCommon("the")
    }

    public static func isFrequent(_ word: String) -> Bool {
        let w = word.lowercased()
        let table = state.withLock { state -> [String: Int] in
            if state.frequent == nil {
                var table: [String: Int] = [:]
                if let url = state.frequentListURL, let text = try? String(contentsOf: url, encoding: .utf8) {
                    for (rank, line) in text.split(separator: "\n").enumerated() {
                        table[String(line)] = rank
                    }
                }
                state.frequent = table
            }
            return state.frequent ?? [:]
        }
        if table.isEmpty {
            return isCommon(w)
        }
        return table[w] != nil && isCommon(w)
    }

    public static func isCommon(_ word: String) -> Bool {
        let w = word.lowercased()
        guard !w.isEmpty else { return false }
        let (inDictionary, embedding) = state.withLock { state -> (Bool, NLEmbedding?) in
            if state.dictionary == nil {
                let text = (try? String(contentsOfFile: "/usr/share/dict/words", encoding: .utf8)) ?? ""
                state.dictionary = Set(text.split(separator: "\n").map(String.init))
            }
            if state.vectors == nil {
                state.vectors = .some(NLEmbedding.wordEmbedding(for: .english))
            }
            return (state.dictionary?.contains(w) ?? false, state.vectors ?? nil)
        }
        guard inDictionary else { return false }
        guard let embedding else { return true }
        return embedding.contains(w)
    }
}
