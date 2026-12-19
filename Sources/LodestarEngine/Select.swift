import CoreGraphics
import Foundation
import LodestarCore

public enum SelectStep: Equatable {
    case pending
    case done
}

public struct SelectCore {
    public static func trimmedForCopy(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? text : trimmed
    }

    public static func trimmedRange(_ range: NSRange, in text: String) -> NSRange {
        edgeTrimmed(range, in: text) ?? range
    }

    public static func highlightRange(_ range: NSRange, in text: String) -> NSRange? {
        guard range.location != NSNotFound, NSMaxRange(range) <= (text as NSString).length,
              range.length > 0 else { return range }
        return edgeTrimmed(range, in: text)
    }

    private static func edgeTrimmed(_ range: NSRange, in text: String) -> NSRange? {
        let ns = text as NSString
        guard range.location != NSNotFound, NSMaxRange(range) <= ns.length, range.length > 0 else { return nil }
        let edges = CharacterSet.whitespacesAndNewlines
        var start = range.location
        var end = NSMaxRange(range)
        func isEdge(_ index: Int) -> Bool {
            guard let scalar = Unicode.Scalar(ns.character(at: index)) else { return false }
            return edges.contains(scalar)
        }
        while start < end, isEdge(start) {
            start += 1
        }
        while end > start, isEdge(end - 1) {
            end -= 1
        }
        return start == end ? nil : NSRange(location: start, length: end - start)
    }

    public static func appCopyStands(app: String, truth: String, flavors: [String]) -> Bool {
        trimmedForCopy(truth) == app && !carriesRichFlavor(flavors)
    }

    public static func carriesRichFlavor(_ flavors: [String]) -> Bool {
        flavors.contains { flavor in
            !plainFlavors.contains(flavor) && !flavor.hasPrefix("org.nspasteboard.")
        }
    }

    private static let plainFlavors: Set<String> = [
        "public.utf8-plain-text", "public.utf16-external-plain-text", "public.plain-text",
        "com.apple.traditional-mac-plain-text", "NSStringPboardType",
    ]

    public struct Element: Equatable {
        public let id: Int
        public let text: String
        public let frame: CGRect

        public init(id: Int, text: String, frame: CGRect = .null) {
            self.id = id
            self.text = text
            self.frame = frame
        }
    }

    public struct Match: Equatable {
        public let element: Int
        public let range: NSRange

        public init(element: Int, range: NSRange) {
            self.element = element
            self.range = range
        }
    }

    public enum Effect: Equatable {
        case updated
        case anchored
        case selected(pieces: [Match])
        case none
    }

    public static let displayCap = 30
    static let countCap = 200
    public static let autoMinimum = 2

    public struct Continuation: Equatable {
        private var rest: String

        init(text: NSString, matchEnd: Int, wordEnd: Int) {
            let range = NSRange(location: matchEnd, length: max(0, wordEnd - matchEnd))
            rest = SelectCore.confusionFolded(text.substring(with: range)).lowercased()
        }

        public mutating func consume(_ character: String) -> Bool {
            let folded = SelectCore.confusionFolded(character).lowercased()
            guard !folded.isEmpty, rest.hasPrefix(folded) else { return false }
            rest.removeFirst(folded.count)
            return true
        }

        public var exhausted: Bool {
            rest.isEmpty
        }

        public mutating func consumePlannedPick() -> Bool {
            guard !exhausted else { return false }
            rest = ""
            return true
        }
    }

    public private(set) var query = ""
    public private(set) var typedLabel = ""
    public private(set) var matches: [Match] = []
    public private(set) var labels: [String] = []
    public private(set) var anchor: Match?
    public private(set) var totalMatches = 0
    public var countCapped: Bool {
        totalMatches >= Self.countCap
    }

    private var continuation: Continuation?
    public private(set) var lastAutoContinuation: Continuation?
    public var anchorContinuation: Continuation? {
        continuation
    }

    let elements: [Element]
    let alphabet: String
    let autoAnchor: Bool
    private let order: [Int: Int]
    private let folded: [NSString]

    public init(elements: [Element], alphabet: String, autoAnchor: Bool = false) {
        self.elements = elements
        self.alphabet = alphabet
        self.autoAnchor = autoAnchor
        order = Dictionary(elements.enumerated().map { ($0.element.id, $0.offset) },
                           uniquingKeysWith: { first, _ in first })
        folded = elements.map { Self.confusionFolded($0.text) as NSString }
    }

    public static func confusionFolded(_ text: String) -> String {
        let source = text as NSString
        guard source.length > 0 else { return text }
        var units = [unichar](repeating: 0, count: source.length)
        source.getCharacters(&units)
        var changed = false
        for index in units.indices {
            switch units[index] {
            case 0x30, 0x4F: units[index] = 0x6F; changed = true
            case 0x31, 0x49, 0x69, 0x7C: units[index] = 0x6C; changed = true
            case 0x35, 0x53: units[index] = 0x73; changed = true
            case 0x38, 0x42: units[index] = 0x62; changed = true
            case 0x32, 0x5A: units[index] = 0x7A; changed = true
            default: break
            }
        }
        guard changed else { return text }
        return String(utf16CodeUnits: units, count: units.count)
    }

    public static func isSearchKey(_ key: String) -> Bool {
        character(for: key, shift: false) != nil
    }

    public static func searchCharacter(for key: String) -> String? {
        character(for: key, shift: false)
    }

    static func character(for key: String, shift: Bool) -> String? {
        if shift, key.count == 1, key.first?.isLetter == true {
            return nil
        }
        return Keys.character(for: key, shift: shift)
    }

    public mutating func key(_ key: String, shift: Bool) -> Effect {
        self.key(key, shift: shift, allowAutoAnchor: true)
    }

    public mutating func key(_ key: String, shift: Bool, allowAutoAnchor: Bool) -> Effect {
        let isLetter = key.count == 1 && (key.first?.isLetter ?? false)
        lastAutoContinuation = nil
        if shift, isLetter {
            continuation = nil
            return pick(letter: key)
        }
        if isLetter, !typedLabel.isEmpty {
            continuation = nil
            return pick(letter: key)
        }
        guard let character = Self.character(for: key, shift: shift) else { return .none }
        if continuation != nil {
            if continuation!.consume(character) {
                if continuation!.exhausted {
                    continuation = nil
                }
                return .updated
            }
            continuation = nil
        }
        query += character
        typedLabel = ""
        recompute()
        if allowAutoAnchor, let sole = uniquePick {
            return autoPick(sole)
        }
        return .updated
    }

    private var uniquePick: Match? {
        guard autoAnchor, totalMatches == 1,
              (query as NSString).length >= Self.autoMinimum else { return nil }
        return matches.first
    }

    @discardableResult
    public mutating func seed(query: String, settled: Bool = false) -> Effect {
        self.query = query
        typedLabel = ""
        continuation = nil
        recompute()
        if settled, anchor == nil, let sole = uniquePick {
            return autoPick(sole)
        }
        return .updated
    }

    public mutating func backspace() -> Effect {
        continuation = nil
        if !typedLabel.isEmpty {
            typedLabel.removeLast()
            return .updated
        }
        if !query.isEmpty {
            query.removeLast()
            recompute()
            return .updated
        }
        if anchor != nil {
            anchor = nil
            recompute()
            return .updated
        }
        return .none
    }

    private mutating func pick(letter: String) -> Effect {
        let candidate = typedLabel + letter.lowercased()
        switch HintLabels.match(typed: candidate, labels: labels) {
        case let .exact(index):
            return take(index)
        case .partial:
            typedLabel = candidate
            return .updated
        case .none:
            return .none
        }
    }

    public mutating func take(_ index: Int) -> Effect {
        guard matches.indices.contains(index) else { return .none }
        let match = matches[index]
        typedLabel = ""
        continuation = nil
        if let anchor {
            return .selected(pieces: span(from: anchor, to: match))
        }
        anchor = snapped(match)
        query = ""
        recompute()
        return .anchored
    }

    private mutating func autoPick(_ match: Match) -> Effect {
        typedLabel = ""
        let text = order[match.element].map { elements[$0].text as NSString }
        let word = text.map { Self.wordSnapped(match.range, in: $0) } ?? match.range
        func tail() -> Continuation? {
            guard let text else { return nil }
            let left = Continuation(text: text, matchEnd: NSMaxRange(match.range),
                                    wordEnd: NSMaxRange(word))
            return left.exhausted ? nil : left
        }
        if let anchor {
            lastAutoContinuation = tail()
            return .selected(pieces: span(from: anchor, to: match))
        }
        anchor = snapped(match)
        continuation = tail()
        query = ""
        recompute()
        return .anchored
    }

    private func snapped(_ match: Match) -> Match {
        guard let index = order[match.element] else { return match }
        return Match(element: match.element,
                     range: Self.wordSnapped(match.range,
                                             in: elements[index].text as NSString))
    }

    public static func bringRange(_ range: NSRange, in text: NSString, size: Int) -> NSRange {
        if size >= 1 {
            return trimmedRange(NSRange(location: 0, length: text.length), in: text as String)
        }
        var token = wordSnapped(range, in: text)
        let pairs: [unichar: unichar] = [41: 40, 93: 91, 125: 123, 62: 60]
        let quotes: Set<unichar> = [34, 39, 96, 0x201C, 0x201D, 0x2018, 0x2019]
        let openers: Set<unichar> = [40, 91, 123, 60]
        let trailing: Set<unichar> = [44, 46, 59, 58, 33, 63]
        func count(_ unit: unichar, in range: NSRange) -> Int {
            var n = 0
            for i in range.location ..< NSMaxRange(range) where text.character(at: i) == unit {
                n += 1
            }
            return n
        }
        var changed = true
        while changed, token.length > 1 {
            changed = false
            let first = text.character(at: token.location)
            let last = text.character(at: NSMaxRange(token) - 1)
            if token.length > 2, openers.contains(first), pairs[last] == first {
                token = NSRange(location: token.location + 1, length: token.length - 2); changed = true
            } else if trailing.contains(last) || quotes.contains(last) {
                token.length -= 1; changed = true
            } else if let opener = pairs[last], count(opener, in: token) < count(last, in: token) {
                token.length -= 1; changed = true
            } else if quotes.contains(first) {
                token = NSRange(location: token.location + 1, length: token.length - 1); changed = true
            } else if openers.contains(first),
                      let closer = pairs.first(where: { $0.value == first })?.key,
                      count(closer, in: token) < count(first, in: token)
            {
                token = NSRange(location: token.location + 1, length: token.length - 1); changed = true
            }
        }
        return token
    }

    func span(from a: Match, to b: Match) -> [Match] {
        guard let indexA = order[a.element], let indexB = order[b.element]
        else { return [] }
        let forward = indexA < indexB
            || (indexA == indexB && a.range.location <= b.range.location)
        let firstIndex = forward ? indexA : indexB
        let lastIndex = forward ? indexB : indexA
        let first = forward ? a : b
        let last = forward ? b : a
        let firstText = elements[firstIndex].text as NSString
        let lastText = elements[lastIndex].text as NSString

        if firstIndex == lastIndex {
            let start = min(first.range.location, last.range.location)
            let end = max(NSMaxRange(first.range), NSMaxRange(last.range))
            let snapped = Self.wordSnapped(
                NSRange(location: start, length: end - start), in: firstText,
            )
            return [Match(element: elements[firstIndex].id, range: snapped)]
        }

        let head = Self.wordSnapped(first.range, in: firstText).location
        let tail = NSMaxRange(Self.wordSnapped(last.range, in: lastText))
        let column = elements[firstIndex].frame.union(elements[lastIndex].frame)
        var pieces = [Match(element: elements[firstIndex].id,
                            range: NSRange(location: head,
                                           length: firstText.length - head))]
        for element in elements[(firstIndex + 1) ..< lastIndex] {
            let length = (element.text as NSString).length
            guard length > 0, Self.inColumn(element.frame, column) else { continue }
            pieces.append(Match(element: element.id,
                                range: NSRange(location: 0, length: length)))
        }
        pieces.append(Match(element: elements[lastIndex].id,
                            range: NSRange(location: 0, length: tail)))
        return pieces
    }

    static func inColumn(_ frame: CGRect, _ column: CGRect) -> Bool {
        if frame.isNull || column.isNull {
            return true
        }
        return SelectRuns.sharesColumn(frame, column)
    }

    private static let whitespace = CharacterSet.whitespacesAndNewlines

    static func wordSnapped(_ range: NSRange, in text: NSString) -> NSRange {
        let whitespace = Self.whitespace
        func isBreak(_ index: Int) -> Bool {
            guard index >= 0, index < text.length else { return true }
            guard let scalar = Unicode.Scalar(text.character(at: index)) else { return false }
            return whitespace.contains(scalar)
        }
        var start = range.location
        while !isBreak(start - 1) {
            start -= 1
        }
        var end = range.location + range.length
        while !isBreak(end) {
            end += 1
        }
        return NSRange(location: start, length: end - start)
    }

    mutating func recompute() {
        matches = []
        totalMatches = 0
        guard !query.isEmpty else {
            labels = []
            return
        }
        let wordExact = (query as NSString).length < 2
        let needle = Self.confusionFolded(query)
        var hits: [Match] = []
        for (index, element) in elements.enumerated() {
            let text = element.text as NSString
            let haystack = folded[index]
            var cursor = NSRange(location: 0, length: haystack.length)
            while totalMatches < Self.countCap {
                let found = haystack.range(of: needle, options: [.caseInsensitive], range: cursor)
                guard found.location != NSNotFound, found.length > 0 else { break }
                let standalone = !wordExact
                    || Self.wordSnapped(found, in: text) == found
                if standalone {
                    totalMatches += 1
                    hits.append(Match(element: element.id, range: found))
                }
                let next = found.location + found.length
                guard next < haystack.length else { break }
                cursor = NSRange(location: next, length: haystack.length - next)
            }
            if totalMatches >= Self.countCap {
                break
            }
        }
        matches = capped(hits)
        labels = HintLabels.labels(count: matches.count, alphabet: alphabet)
    }

    private func capped(_ hits: [Match]) -> [Match] {
        guard hits.count > Self.displayCap else { return hits }
        guard let anchor else { return Array(hits.prefix(Self.displayCap)) }
        let pivot = hits.firstIndex { !precedes($0, anchor) } ?? hits.count
        let start = min(max(0, pivot - Self.displayCap / 2), hits.count - Self.displayCap)
        return Array(hits[start ..< (start + Self.displayCap)])
    }

    public func followsAnchor(_ match: Match) -> Bool {
        anchor.map { !precedes(match, $0) } ?? false
    }

    private func precedes(_ a: Match, _ b: Match) -> Bool {
        guard let left = order[a.element], let right = order[b.element] else { return false }
        if left != right {
            return left < right
        }
        return a.range.location < b.range.location
    }
}
