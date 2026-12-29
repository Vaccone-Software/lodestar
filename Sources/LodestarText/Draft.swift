import Foundation

public enum Draft {
    public enum Door: String, Equatable, Codable, Sendable {
        case speak, edit, clip
    }

    public enum Mode: Equatable, Sendable {
        case insert, normal
    }

    public enum EditingStyle: String, CaseIterable, Equatable, Sendable {
        case standard, vim

        public var label: String {
            self == .vim ? "Vim" : "Standard"
        }
    }

    public enum Grain: Equatable, Sendable {
        case typed, spoken
    }

    public static func lines(_ text: String) -> [Character] {
        text.map { $0 == "\r\n" || $0 == "\r" ? "\n" : $0 }
    }

    public struct Rewrite: Equatable, Sendable {
        private let range: Range<Int>
        private let was: [Character]
        private let now: [Character]

        public init(_ range: Range<Int>, was: [Character], now: [Character]) {
            self.range = range
            self.was = was
            self.now = now
        }

        public func moved(_ index: Int) -> Int {
            if index <= range.lowerBound {
                return index
            }
            if index >= range.upperBound {
                return index + now.count - was.count
            }
            let inside = index - range.lowerBound
            let head = zip(was, now).prefix { $0 == $1 }.count
            if inside <= head {
                return index
            }
            let tail = min(zip(was.reversed(), now.reversed()).prefix { $0 == $1 }.count, min(was.count, now.count) - head)
            if inside >= was.count - tail {
                return index + now.count - was.count
            }
            let old = Self.words(was), new = Self.words(now)
            guard old.count == new.count, let word = old.lastIndex(where: { $0.lowerBound <= inside }) else {
                return range.lowerBound + now.count - tail
            }
            if inside >= old[word].upperBound {
                return range.lowerBound + min(now.count, new[word].upperBound + inside - old[word].upperBound)
            }
            return range.lowerBound + min(new[word].upperBound, new[word].lowerBound + inside - old[word].lowerBound)
        }

        private static func words(_ characters: [Character]) -> [Range<Int>] {
            characters.indices.split { characters[$0].isWhitespace }.map { $0.startIndex ..< $0.endIndex }
        }
    }

    public struct Buffer: Equatable, Sendable {
        public private(set) var characters: [Character] = []
        public private(set) var cursor: Int = 0
        public private(set) var anchor: Int?
        public private(set) var ghost: String = ""
        public private(set) var lastGrain: Grain?

        public init() {}

        public init(text: String, cursor: Int? = nil) {
            characters = Draft.lines(text)
            self.cursor = min(max(cursor ?? characters.count, 0), characters.count)
        }

        public var text: String {
            String(characters)
        }

        public var isEmpty: Bool {
            characters.isEmpty
        }

        public var count: Int {
            characters.count
        }

        public var selection: Range<Int>? {
            guard let anchor, anchor != cursor else { return nil }
            return min(anchor, cursor) ..< max(anchor, cursor)
        }

        @discardableResult
        public mutating func type(_ typed: String, joining: Bool = false) -> String {
            guard !typed.isEmpty else { return "" }
            deleteSelection()
            var text = String(Draft.lines(typed))
            if joining, lastGrain == .spoken, !(typed.first?.isWhitespace ?? true) {
                text = Draft.separator(after: characters[..<cursor], before: typed) + typed
            }
            let incoming = Array(text)
            characters.insert(contentsOf: incoming, at: cursor)
            cursor += incoming.count
            lastGrain = .typed
            return text
        }

        public mutating func settle(_ spoken: String, isOrdinary: ((String) -> Bool)? = nil) {
            ghost = ""
            let heard = spoken.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !heard.isEmpty else { return }
            deleteSelection()
            let trimmed = Draft.cased(heard, after: characters[..<cursor], isOrdinary: isOrdinary)
            let joined = Draft.separator(after: characters[..<cursor], before: trimmed) + trimmed
            let incoming = Array(joined)
            characters.insert(contentsOf: incoming, at: cursor)
            cursor += incoming.count
            lastGrain = .spoken
        }

        public mutating func showGhost(_ volatile: String) {
            ghost = volatile.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        public mutating func clearGhost() {
            ghost = ""
        }

        public mutating func newline() {
            deleteSelection()
            characters.insert("\n", at: cursor)
            cursor += 1
            lastGrain = .typed
        }

        public mutating func backspace() {
            guard !deleteSelection() else { return }
            if lastGrain == .spoken {
                deleteSpokenWord()
            } else {
                deleteBackward()
            }
        }

        public mutating func deleteSpokenWord() {
            deleteWordBackward()
            while cursor > 0, characters[cursor - 1] == " " {
                characters.remove(at: cursor - 1)
                cursor -= 1
            }
        }

        public mutating func deleteBackward() {
            guard !deleteSelection(), cursor > 0 else { return }
            characters.remove(at: cursor - 1)
            cursor -= 1
        }

        public mutating func deleteWordBackward() {
            guard !deleteSelection(), cursor > 0 else { return }
            var start = cursor
            while start > 0, characters[start - 1].isWhitespace {
                start -= 1
            }
            while start > 0, !characters[start - 1].isWhitespace {
                start -= 1
            }
            characters.removeSubrange(start ..< cursor)
            cursor = start
        }

        public mutating func deleteForward() {
            guard !deleteSelection(), cursor < characters.count else { return }
            characters.remove(at: cursor)
        }

        public mutating func deleteToLineEnd() {
            guard !deleteSelection() else { return }
            let end = lineEnd(from: cursor)
            guard end > cursor else { return }
            characters.removeSubrange(cursor ..< end)
            lastGrain = .typed
        }

        public mutating func deleteToLineStart() {
            guard !deleteSelection() else { return }
            let start = lineStart(from: cursor)
            guard start < cursor else { return }
            characters.removeSubrange(start ..< cursor)
            cursor = start
        }

        @discardableResult
        public mutating func deleteSelection() -> Bool {
            defer { anchor = nil }
            guard let range = selection else { return false }
            characters.removeSubrange(range)
            cursor = range.lowerBound
            return true
        }

        private mutating func collapse(toEnd: Bool) {
            if let range = selection {
                cursor = toEnd ? range.upperBound : range.lowerBound
            }
            anchor = nil
        }

        public mutating func moveLeft() {
            let selected = selection != nil
            collapse(toEnd: false)
            if !selected {
                cursor = max(0, cursor - 1)
            }
            lastGrain = nil
        }

        public mutating func moveRight() {
            let selected = selection != nil
            collapse(toEnd: true)
            if !selected {
                cursor = min(characters.count, cursor + 1)
            }
            lastGrain = nil
        }

        public mutating func moveLineStart() {
            collapse(toEnd: false)
            cursor = lineStart(from: cursor)
            lastGrain = nil
        }

        public mutating func moveLineEnd() {
            collapse(toEnd: true)
            cursor = lineEnd(from: cursor)
            lastGrain = nil
        }

        public mutating func moveStart() {
            cursor = 0; anchor = nil; lastGrain = nil
        }

        public mutating func moveEnd() {
            cursor = characters.count; anchor = nil; lastGrain = nil
        }

        public mutating func moveWordLeft() {
            collapse(toEnd: false)
            var i = cursor
            while i > 0, characters[i - 1].isWhitespace {
                i -= 1
            }
            while i > 0, !characters[i - 1].isWhitespace {
                i -= 1
            }
            cursor = i
            anchor = nil
            lastGrain = nil
        }

        public mutating func moveWordRight() {
            collapse(toEnd: true)
            var i = cursor
            while i < characters.count, characters[i].isWhitespace {
                i += 1
            }
            while i < characters.count, !characters[i].isWhitespace {
                i += 1
            }
            cursor = i
            anchor = nil
            lastGrain = nil
        }

        public mutating func moveUp() {
            collapse(toEnd: false)
            let start = lineStart(from: cursor)
            guard start > 0 else { cursor = 0; anchor = nil; return }
            let column = cursor - start
            let previousStart = lineStart(from: start - 1)
            let previousEnd = start - 1
            cursor = min(previousStart + column, previousEnd)
            anchor = nil
            lastGrain = nil
        }

        public mutating func moveDown() {
            collapse(toEnd: true)
            let end = lineEnd(from: cursor)
            guard end < characters.count else { cursor = characters.count; anchor = nil; return }
            let column = cursor - lineStart(from: cursor)
            let nextStart = end + 1
            let nextEnd = lineEnd(from: nextStart)
            cursor = min(nextStart + column, nextEnd)
            anchor = nil
            lastGrain = nil
        }

        public mutating func moveVisualUp(_ lines: Lines?) {
            collapse(toEnd: false)
            guard let lines, let line = lines.bounds(self, cursor) else { moveUp(); return }
            if line.lowerBound == 0 {
                cursor = 0; anchor = nil; lastGrain = nil; return
            }
            guard let landed = lines.move(self, cursor, false) else { moveUp(); return }
            cursor = max(0, min(landed, characters.count))
            anchor = nil
            lastGrain = nil
        }

        public mutating func moveVisualDown(_ lines: Lines?) {
            collapse(toEnd: true)
            guard let lines, let line = lines.bounds(self, cursor) else { moveDown(); return }
            if line.upperBound >= characters.count {
                cursor = characters.count; anchor = nil; lastGrain = nil; return
            }
            guard let landed = lines.move(self, cursor, true) else { moveDown(); return }
            cursor = max(0, min(landed, characters.count))
            anchor = nil
            lastGrain = nil
        }

        public mutating func moveVisualLineStart(_ lines: Lines?) {
            collapse(toEnd: false)
            guard let lines, let line = lines.bounds(self, cursor) else { moveLineStart(); return }
            cursor = line.lowerBound
            lastGrain = nil
        }

        public mutating func moveVisualLineEnd(_ lines: Lines?) {
            collapse(toEnd: true)
            guard let lines, let line = lines.bounds(self, cursor) else { moveLineEnd(); return }
            cursor = line.upperBound
            lastGrain = nil
        }

        public mutating func deleteToVisualLineStart(_ lines: Lines?) {
            guard !deleteSelection() else { return }
            guard let lines, let line = lines.bounds(self, cursor) else { deleteToLineStart(); return }
            var start = max(line.lowerBound, lineStart(from: cursor))
            if start == cursor, cursor > lineStart(from: cursor),
               let before = lines.bounds(self, cursor - 1)
            {
                start = max(before.lowerBound, lineStart(from: cursor))
            }
            guard start < cursor else { return }
            characters.removeSubrange(start ..< cursor)
            cursor = start
        }

        public mutating func select(_ move: (inout Buffer) -> Void) {
            let held = anchor ?? cursor
            anchor = nil
            move(&self)
            anchor = held
        }

        public mutating func select(anchor newAnchor: Int, cursor newCursor: Int) {
            let head = max(0, min(newCursor, characters.count))
            let tail = max(0, min(newAnchor, characters.count))
            cursor = head
            anchor = tail == head ? nil : tail
            lastGrain = nil
        }

        public mutating func selectAll() {
            anchor = 0
            cursor = characters.count
            lastGrain = nil
        }

        public func lineStart(from index: Int) -> Int {
            var i = min(index, characters.count)
            while i > 0, characters[i - 1] != "\n" {
                i -= 1
            }
            return i
        }

        public func lineEnd(from index: Int) -> Int {
            var i = min(index, characters.count)
            while i < characters.count, characters[i] != "\n" {
                i += 1
            }
            return i
        }

        public var display: String {
            text + ghost
        }

        public mutating func replace(_ range: Range<Int>, with text: String) {
            let lower = max(0, min(range.lowerBound, characters.count))
            let upper = max(lower, min(range.upperBound, characters.count))
            let incoming = Draft.lines(text)
            characters.replaceSubrange(lower ..< upper, with: incoming)
            cursor = lower + incoming.count
            anchor = nil
            lastGrain = .typed
        }

        @discardableResult
        public mutating func rewrite(_ range: Range<Int>, with text: String) -> Rewrite {
            let target = min(max(0, range.lowerBound), count) ..< min(max(0, range.upperBound), count)
            let rewrite = Rewrite(target, was: Array(characters[target]), now: Draft.lines(text))
            let held = (cursor: rewrite.moved(cursor), anchor: anchor.map(rewrite.moved))
            replace(target, with: text)
            setCursor(held.cursor)
            anchor = held.anchor
            return rewrite
        }

        public mutating func setCursor(_ index: Int) {
            cursor = max(0, min(index, characters.count))
            anchor = nil
            lastGrain = nil
        }

        public mutating func restore(characters: [Character], cursor: Int) {
            self.characters = characters
            self.cursor = max(0, min(cursor, characters.count))
            anchor = nil
            ghost = ""
        }

        public func slice(_ range: Range<Int>) -> String {
            let lower = max(0, min(range.lowerBound, characters.count))
            let upper = max(lower, min(range.upperBound, characters.count))
            return String(characters[lower ..< upper])
        }
    }

    public struct Lines {
        public var move: (Buffer, Int, Bool) -> Int?
        public var bounds: (Buffer, Int) -> Range<Int>?

        public init(move: @escaping (Buffer, Int, Bool) -> Int?,
                    bounds: @escaping (Buffer, Int) -> Range<Int>?)
        {
            self.move = move
            self.bounds = bounds
        }
    }

    public static func ended(_ text: String, endedBySpeech: Bool) -> String {
        guard endedBySpeech else { return text }
        let body = text.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
        guard let last = body.last, last.isLetter || last.isNumber else { return text }
        return body + "." + text.dropFirst(body.count)
    }

    public static func separator<C: BidirectionalCollection>(after existing: C, before incoming: String) -> String
        where C.Element == Character
    {
        guard let last = existing.last, let first = incoming.first else { return "" }
        if last.isWhitespace || last.isNewline {
            return ""
        }
        if attaching.contains(first) {
            return ""
        }
        if last == "(" || last == "[" || last == "{" || last == "“" || last == "‘" {
            return ""
        }
        if last == "\"" || last == "'", opens(last, in: existing) {
            return ""
        }
        return " "
    }

    private static let attaching: Set<Character> = [".", ",", ";", ":", "!", "?", ")", "]", "}", "”", "’", "…", "%"]

    private static func opens<C: BidirectionalCollection>(_ quote: Character, in existing: C) -> Bool
        where C.Element == Character
    {
        var count = 0
        var i = existing.index(before: existing.endIndex)
        while i > existing.startIndex {
            i = existing.index(before: i)
            guard existing[i] == quote else { continue }
            if quote == "'" {
                let after = existing[existing.index(after: i)]
                if after.isLetter, i > existing.startIndex, existing[existing.index(before: i)].isLetter {
                    continue
                }
            }
            count += 1
        }
        return count % 2 == 0
    }

    public static func cased<C: BidirectionalCollection>(_ incoming: String, after existing: C,
                                                         isOrdinary: ((String) -> Bool)? = nil) -> String
        where C.Element == Character
    {
        guard let first = incoming.first, first.isUppercase else { return incoming }
        var i = existing.endIndex
        var last: Character?
        while i > existing.startIndex {
            i = existing.index(before: i)
            if !existing[i].isWhitespace {
                last = existing[i]; break
            }
            if existing[i].isNewline {
                return incoming
            }
        }
        guard let last else { return incoming }
        if ".!?".contains(last) {
            return incoming
        }
        let word = incoming.prefix { $0.isLetter || $0.isNumber || $0 == "'" || $0 == "’" }
        if word.count == 1 {
            return incoming
        }
        if word.dropFirst().contains(where: \.isUppercase) {
            return incoming
        }
        let lower = word.lowercased()
        if lower.hasPrefix("i'") || lower.hasPrefix("i’") {
            return incoming
        }
        if let isOrdinary, !isOrdinary(lower) {
            return incoming
        }
        return first.lowercased() + incoming.dropFirst()
    }

    public enum Ending: Equatable, Sendable {
        case paste
        case replace
        case clipboard
    }

    public static func ending(hasDestination: Bool, destinationIsOrigin: Bool,
                              pulledFromOrigin: Bool) -> Ending
    {
        guard hasDestination else { return .clipboard }
        return destinationIsOrigin && pulledFromOrigin ? .replace : .paste
    }

    public enum ClipOutcome: String, Equatable, Sendable {
        case unchanged
        case saved
        case kept
        case empty
    }

    public static func clipOutcome(original: String, current: String, commit: Bool) -> ClipOutcome {
        if current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return original.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .unchanged : .empty
        }
        if current == original {
            return .unchanged
        }
        return commit ? .saved : .kept
    }

    public struct UTF16Offsets: Sendable {
        private let prefix: [Int]

        public init(_ characters: some Collection<Character>) {
            var prefix = [0]
            prefix.reserveCapacity(characters.count + 1)
            var total = 0
            for character in characters {
                total += character.utf16.count
                prefix.append(total)
            }
            self.prefix = prefix
        }

        public subscript(index: Int) -> Int {
            prefix[min(max(index, 0), prefix.count - 1)]
        }

        public var total: Int {
            prefix[prefix.count - 1]
        }

        public func range(_ range: Range<Int>) -> NSRange {
            let lower = self[range.lowerBound]
            return NSRange(location: lower, length: max(0, self[range.upperBound] - lower))
        }

        public func character(atUTF16 offset: Int) -> Int {
            var low = 0
            var high = prefix.count - 1
            while low < high {
                let middle = (low + high) / 2
                if prefix[middle] < offset {
                    low = middle + 1
                } else {
                    high = middle
                }
            }
            return low
        }
    }
}
