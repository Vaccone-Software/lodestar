import Foundation
import LodestarText

public extension Draft {
    enum Reserved {
        public static func remainder(of heard: Heard, after reserved: String) -> Heard? {
            let wanted = reserved.split(whereSeparator: \.isWhitespace).map(normalized).filter { !$0.isEmpty }
            guard !wanted.isEmpty else { return nil }
            let characters = Array(heard.text)
            var matched = 0
            var cut: Int?
            var index = 0
            while index < characters.count, cut == nil {
                while index < characters.count, characters[index].isWhitespace {
                    index += 1
                }
                let start = index
                while index < characters.count, !characters[index].isWhitespace {
                    index += 1
                }
                guard index > start else { break }
                let token = normalized(characters[start ..< index])
                if token.isEmpty {
                    continue
                }
                guard token == wanted[matched] else { return nil }
                matched += 1
                if matched == wanted.count {
                    cut = index
                }
            }
            guard let cut else { return nil }
            let rest = String(characters[cut...]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rest.isEmpty else { return nil }
            var words: [Heard.Word] = []
            if heard.words.map(\.text).joined() == heard.text {
                var position = 0
                for word in heard.words {
                    if position >= cut, !word.text.allSatisfy(\.isWhitespace) {
                        words.append(word)
                    }
                    position += word.text.count
                }
            }
            return Heard(rest, words: words)
        }

        public static func stillOwed(of landed: String, after heard: Heard) -> String {
            let landed = spoken(SpokenNumbers.written(landed))
            let final = spoken(SpokenNumbers.written(heard.text))
            let owed = landed.dropFirst(covered(of: landed, by: final))
            let signs = Set(final.suffix(2).joined())
            return owed.drop { word in signsAfterTheirNumber[normalized(word)].map { !signs.isDisjoint(with: $0) } ?? false }
                .joined(separator: " ")
        }

        public static func added(by heard: Heard, to landed: String) -> Heard? {
            guard stillOwed(of: landed, after: heard).isEmpty else { return nil }
            let words = spoken(heard.text)
            let seen = heard.text.contains(where: \.isNumber) ? SpokenNumbers.written(landed) : landed
            let known = covered(of: words, by: spoken(seen))
            return known == 0 ? heard : remainder(of: heard, after: words.prefix(known).joined(separator: " "))
        }

        private static func spoken(_ text: String) -> [Substring] {
            text.split(whereSeparator: \.isWhitespace).filter { !normalized($0).isEmpty }
        }

        private static let heardAsOne = 0.34
        private static let mostWordsInOne = 12
        private static let signsAfterTheirNumber: [String: Set<Character>] = [
            "percent": ["%"], "dollar": ["$"], "dollars": ["$"], "cent": ["$", "¢"], "cents": ["$", "¢"],
            "euro": ["€"], "euros": ["€"], "pound": ["£"], "pounds": ["£"], "degree": ["°"], "degrees": ["°"],
        ]
        private static let signsBetweenWords: [String: Set<Character>] = [
            "at": ["@"], "dot": ["."], "point": ["."], "and": ["$", "€", "£"], "dash": ["-"], "hyphen": ["-"],
            "slash": ["/"], "colon": [":"], "underscore": ["_"], "plus": ["+"],
        ]

        private static func writesAsOne(_ words: ArraySlice<Substring>, _ token: Substring) -> Bool {
            let written = String(token).trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?\"“”()"))
            guard written.contains(where: { !$0.isLetter && $0 != "'" && $0 != "’" }) else { return false }
            let words = words.map(normalized), signs = Set(written)
            guard let first = words.first, let last = words.last,
                  signsBetweenWords[first] == nil, signsAfterTheirNumber[first] == nil, signsBetweenWords[last] == nil
            else { return false }
            var said = ""
            var index = 0
            while index < words.count {
                let word = words[index]
                index += 1
                if let sign = signsBetweenWords[word] ?? signsAfterTheirNumber[word], !signs.isDisjoint(with: sign) {
                    continue
                }
                if let ten = SpokenNumbers.tens[word] {
                    let unit = index < words.count ? SpokenNumbers.units[words[index]].flatMap { 1 ... 9 ~= $0 ? $0 : nil } : nil
                    said += String(ten + (unit ?? 0))
                    index += unit == nil ? 0 : 1
                } else {
                    said += SpokenNumbers.units[word].map(String.init) ?? word
                }
            }
            return said.drop { $0 == "0" } == normalized(written).drop { $0 == "0" }
        }

        private static func covered(of tokens: [Substring], by otherTokens: [Substring]) -> Int {
            let words = tokens.map(normalized), others = otherTokens.map(normalized)
            var table = Array(repeating: Array(repeating: Double.infinity, count: others.count + 1), count: words.count + 1)
            table[0][0] = 0
            for row in table.indices {
                for column in table[row].indices {
                    let here = table[row][column]
                    guard here < .infinity else { continue }
                    for size in 2 ... mostWordsInOne {
                        if row + size <= words.count, column < others.count,
                           here < table[row + size][column + 1], writesAsOne(tokens[row ..< row + size], otherTokens[column])
                        {
                            table[row + size][column + 1] = here
                        }
                        if row < words.count, column + size <= others.count,
                           here < table[row + 1][column + size], writesAsOne(otherTokens[column ..< column + size], tokens[row])
                        {
                            table[row + 1][column + size] = here
                        }
                    }
                    for (rows, columns) in [(1, 0), (0, 1), (1, 1), (2, 1), (1, 2)]
                        where row + rows <= words.count && column + columns <= others.count
                    {
                        let cost = rows * columns == 0 ? 1 : difference(words[row ..< row + rows].joined(),
                                                                        others[column ..< column + columns].joined())
                        guard rows * columns != 2 || cost < heardAsOne else { continue }
                        let reached = here + cost
                        if reached < table[row + rows][column + columns] {
                            table[row + rows][column + columns] = reached
                        }
                    }
                }
            }
            let ends = table.map { $0[others.count] }
            let least = ends.min() ?? 0
            return ends.lastIndex { $0 <= least + 0.001 } ?? 0
        }

        private static func difference(_ one: String, _ other: String) -> Double {
            let one = Array(one), other = Array(other)
            var row = Array(0 ... other.count)
            for character in one {
                var diagonal = row[0]
                row[0] += 1
                for column in other.indices {
                    let step = min(row[column + 1] + 1, row[column] + 1, diagonal + (other[column] == character ? 0 : 1))
                    diagonal = row[column + 1]
                    row[column + 1] = step
                }
            }
            return Double(row[other.count]) / Double(max(one.count, other.count, 1))
        }

        public static func end(of range: Range<Int>, was before: [Character], now after: [Character]) -> Int {
            var prefix = 0
            let shorter = min(before.count, after.count)
            while prefix < shorter, before[prefix] == after[prefix] {
                prefix += 1
            }
            var suffix = 0
            while suffix < shorter - prefix, before[before.count - 1 - suffix] == after[after.count - 1 - suffix] {
                suffix += 1
            }
            let end = range.upperBound
            let moved: Int = if end <= prefix {
                end
            } else if end >= before.count - suffix {
                end + (after.count - before.count)
            } else {
                after.count - suffix
            }
            return max(0, min(after.count, moved))
        }

        private static func normalized(_ token: some Sequence<Character>) -> String {
            String(token.filter { $0.isLetter || $0.isNumber }).lowercased()
        }
    }
}
