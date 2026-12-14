import Foundation
import LodestarText

public extension Draft {
    enum Pointer {
        public enum Grain: Equatable, Sendable {
            case character, word, line

            public init(clicks: Int) {
                self = clicks >= 3 ? .line : clicks == 2 ? .word : .character
            }
        }

        public struct Hit: Equatable, Sendable {
            public var insertion: Int
            public var character: Int

            public init(insertion: Int, character: Int) {
                self.insertion = insertion
                self.character = character
            }

            public init(at index: Int) {
                self.init(insertion: index, character: index)
            }
        }

        public static func wordRange(at index: Int, in buffer: Buffer) -> Range<Int> {
            let text = buffer.characters
            var i = min(max(index, 0), text.count)
            if i == text.count || text[i] == "\n" {
                guard i > 0, text[i - 1] != "\n" else { return i ..< i }
                i -= 1
            }
            let wordy = { (j: Int) -> Bool in isWordCharacter(text, at: j) }
            let spacey = { (j: Int) -> Bool in text[j] == " " || text[j] == "\t" }
            let member: (Int) -> Bool
            if wordy(i) {
                member = wordy
            } else if spacey(i) {
                member = spacey
            } else {
                return i ..< i + 1
            }
            var lower = i, upper = i + 1
            while lower > 0, member(lower - 1) {
                lower -= 1
            }
            while upper < text.count, member(upper) {
                upper += 1
            }
            return lower ..< upper
        }

        private static func isWordCharacter(_ text: [Character], at j: Int) -> Bool {
            let c = text[j]
            if c.isLetter || c.isNumber || c == "_" {
                return true
            }
            guard c == "'" || c == "\u{2019}", j > 0, j + 1 < text.count else { return false }
            return text[j - 1].isLetter && text[j + 1].isLetter
        }

        public static func lineRange(at index: Int, in buffer: Buffer) -> Range<Int> {
            let i = min(max(index, 0), buffer.count)
            let start = buffer.lineStart(from: i)
            let end = buffer.lineEnd(from: i)
            return start ..< (end < buffer.count ? end + 1 : end)
        }

        public static func range(at hit: Hit, grain: Grain, in buffer: Buffer) -> Range<Int> {
            switch grain {
            case .character: hit.insertion ..< hit.insertion
            case .word: wordRange(at: hit.character, in: buffer)
            case .line: lineRange(at: hit.character, in: buffer)
            }
        }

        public static func selection(press: Range<Int>, to hit: Hit, grain: Grain,
                                     in buffer: Buffer) -> (anchor: Int, head: Int)
        {
            let unit = range(at: hit, grain: grain, in: buffer)
            if grain == .character {
                return (press.lowerBound, unit.lowerBound)
            }
            if unit.lowerBound < press.lowerBound {
                return (press.upperBound, unit.lowerBound)
            }
            if unit.upperBound > press.upperBound {
                return (press.lowerBound, unit.upperBound)
            }
            return (press.lowerBound, press.upperBound)
        }

        public static func visualSpan(anchor: Int, head: Int) -> (anchor: Int, cursor: Int)? {
            if head > anchor {
                return (anchor, head - 1)
            }
            if head < anchor {
                return (anchor - 1, head)
            }
            return nil
        }
    }
}
