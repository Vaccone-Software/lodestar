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
            let known = covered(of: landed, by: final)
            let owed = landed.dropFirst(known)
            let signs = Set(final.suffix(2).joined())
            let signOwed = owed.first.flatMap { signsAfterTheirNumber[normalized($0)] }.map { !signs.isDisjoint(with: $0) } ?? false
            let signTaken = known > 0 && signsAfterTheirNumber[normalized(landed[known - 1])] != nil
            return owed.dropFirst(signOwed && !signTaken ? 1 : 0).joined(separator: " ")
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
            "slash": ["/"], "colon": [":"], "underscore": ["_"], "plus": ["+"], "to": ["-", "–", ":"],
        ]
        private static let ordinals: [String: Int] = [
            "first": 1, "second": 2, "third": 3, "fourth": 4, "fifth": 5, "sixth": 6, "seventh": 7, "eighth": 8, "ninth": 9,
        ]

        private struct Compact {
            let signs: Set<Character>
            let characters: String

            init?(_ token: Substring) {
                let written = String(token).trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?\"“”()"))
                guard written.contains(where: { !$0.isLetter && $0 != "'" && $0 != "’" }) else { return nil }
                signs = Set(written)
                characters = Self.bare(normalized(written).replacing(/([0-9])(st|nd|rd|th)$/) { $0.1 })
            }

            static func bare(_ text: String) -> String {
                String(text.drop { $0 == "0" })
            }

            func writes(_ words: ArraySlice<String>) -> Bool {
                guard let first = words.first, let last = words.last,
                      signsBetweenWords[first] == nil, signsAfterTheirNumber[first] == nil, signsBetweenWords[last] == nil
                else { return false }
                var said = ""
                var rest = words
                var afterSign = false
                while let word = rest.popFirst() {
                    let isSign = signsAfterTheirNumber[word] != nil
                    guard !(isSign && afterSign) else { return false }
                    afterSign = isSign
                    if signs.contains("."), word == "and", rest.starts(with: ["a", "half"]) {
                        rest = rest.dropFirst(2)
                        said += "5"
                    } else if let sign = signsBetweenWords[word] ?? signsAfterTheirNumber[word], !signs.isDisjoint(with: sign) {
                        continue
                    } else if word == "a", rest.first == "hundred" {
                        rest = rest.dropFirst()
                        said += "100"
                    } else if let ten = SpokenNumbers.tens[word] ?? Int(word).flatMap({ SpokenNumbers.tens.values.contains($0) ? $0 : nil }) {
                        let unit = rest.first.flatMap { SpokenNumbers.units[$0] ?? ordinals[$0] }.flatMap { 1 ... 9 ~= $0 ? $0 : nil }
                        rest = rest.dropFirst(unit == nil ? 0 : 1)
                        said += String(ten + (unit ?? 0))
                    } else if let unit = SpokenNumbers.units[word] ?? Int(word) {
                        let cents = unit < 10 && !said.isEmpty && (rest.first == "cents" || rest.first == "cent")
                        said += cents ? "0\(unit)" : String(unit)
                        if rest.first == "hundred" {
                            rest = rest.dropFirst()
                            said += "00"
                        }
                    } else if signs.contains("°"), word == "celsius" || word == "fahrenheit" {
                        said += word.prefix(1)
                    } else {
                        said += word == "oh" ? "0" : word
                    }
                    guard characters.hasPrefix(Self.bare(said)) else { return false }
                }
                return Self.bare(said) == characters
            }
        }

        private static func covered(of tokens: [Substring], by otherTokens: [Substring]) -> Int {
            let words = tokens.map(normalized), others = otherTokens.map(normalized)
            let lengths = words.map(\.count), otherLengths = others.map(\.count)
            let kinds = words.map { words.firstIndex(of: $0) ?? 0 }, otherKinds = others.map { others.firstIndex(of: $0) ?? 0 }
            var compared = [Double?](repeating: nil, count: words.count * others.count)
            let compactWords = tokens.map(Compact.init), compactOthers = otherTokens.map(Compact.init)
            var table = Array(repeating: Array(repeating: Double.infinity, count: others.count + 1), count: words.count + 1)
            table[0][0] = 0
            for row in table.indices {
                for column in table[row].indices {
                    let here = table[row][column]
                    guard here < .infinity else { continue }
                    if column < others.count, let compact = compactOthers[column] {
                        for size in 2 ... mostWordsInOne where row + size <= words.count {
                            if here < table[row + size][column + 1], compact.writes(words[row ..< row + size]) {
                                table[row + size][column + 1] = here
                            }
                        }
                    }
                    if row < words.count, let compact = compactWords[row] {
                        for size in 2 ... mostWordsInOne where column + size <= others.count {
                            if here < table[row + 1][column + size], compact.writes(others[column ..< column + size]) {
                                table[row + 1][column + size] = here
                            }
                        }
                    }
                    for (rows, columns) in [(1, 0), (0, 1), (1, 1), (2, 1), (1, 2)]
                        where row + rows <= words.count && column + columns <= others.count
                    {
                        let cost: Double
                        if rows * columns == 0 {
                            cost = 1
                        } else if rows * columns == 1 {
                            let pair = kinds[row] * others.count + otherKinds[column]
                            cost = compared[pair] ?? difference(words[row], others[column])
                            compared[pair] = cost
                        } else {
                            let length = lengths[row ..< row + rows].reduce(0, +)
                            let otherLength = otherLengths[column ..< column + columns].reduce(0, +)
                            guard Double(abs(length - otherLength)) < heardAsOne * Double(max(length, otherLength)) else { continue }
                            cost = difference(words[row ..< row + rows].joined(), others[column ..< column + columns].joined())
                            guard cost < heardAsOne else { continue }
                        }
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
