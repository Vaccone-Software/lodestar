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

        public static func stillOwed(of landed: String, after heard: Heard) -> String? {
            func spoken(_ text: String) -> [Substring] {
                text.split(whereSeparator: \.isWhitespace).filter { !normalized($0).isEmpty }
            }
            let landed = spoken(landed), heard = spoken(heard.text)
            guard heard.count <= landed.count, zip(landed, heard).allSatisfy({ normalized($0) == normalized($1) }) else { return nil }
            return landed.dropFirst(heard.count).joined(separator: " ")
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
