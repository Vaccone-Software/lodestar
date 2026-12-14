import Foundation

public enum Bring {
    public struct Source: Equatable {
        public let app: String
        public let window: String
        public let rank: Int
        public init(app: String, window: String, rank: Int) {
            self.app = app
            self.window = window
            self.rank = rank
        }
    }

    public struct Line: Equatable {
        public let source: Int
        public let text: String
        public let folded: String
        public init(source: Int, text: String, folded: String? = nil) {
            self.source = source
            self.text = text
            self.folded = folded ?? Bring.fold(text)
        }
    }

    public static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    public struct Match: Equatable {
        public let source: Int
        public let line: String
        public let hit: NSRange
        public let token: NSRange

        public var tokenText: String {
            (line as NSString).substring(with: token)
        }

        public var lineText: String {
            line.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    public static let minimumQuery = 2
    public static let longestLine = 400

    public static func lines(of text: String) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for raw in text.split(omittingEmptySubsequences: true, whereSeparator: \.isNewline) {
            let line = String(raw.prefix(longestLine)).trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, seen.insert(line).inserted else { continue }
            out.append(line)
        }
        return out
    }

    public static func search(_ lines: [Line], sources: [Source], query: String,
                              limit: Int = 64) -> (matches: [Match], total: Int)
    {
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard (needle as NSString).length >= minimumQuery else { return ([], 0) }
        var scored: [(match: Match, rank: Int, inside: Int, order: Int)] = []
        var seen = Set<String>()
        let foldedNeedle = fold(needle)
        for (order, line) in lines.enumerated() {
            let text = line.text as NSString
            let folded = line.folded as NSString
            var hit = folded.range(of: foldedNeedle, options: .literal)
            guard hit.location != NSNotFound else { continue }
            if folded.length != text.length {
                hit = text.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive])
                guard hit.location != NSNotFound else { continue }
            }
            let token = SelectCore.bringRange(hit, in: text, size: 0)
            let inside = hit.location > 0
                && (CharacterSet.alphanumerics.contains(UnicodeScalar(text.character(at: hit.location - 1)) ?? " ")) ? 1 : 0
            let rank = sources.indices.contains(line.source) ? sources[line.source].rank : Int.max
            scored.append((Match(source: line.source, line: line.text, hit: hit, token: token), rank, inside, order))
        }
        scored.sort { a, b in
            if a.rank != b.rank {
                return a.rank < b.rank
            }
            if a.inside != b.inside {
                return a.inside < b.inside
            }
            return a.order < b.order
        }
        var out: [Match] = []
        for entry in scored where seen.insert(entry.match.line).inserted {
            out.append(entry.match)
        }
        return (Array(out.prefix(limit)), out.count)
    }
}
