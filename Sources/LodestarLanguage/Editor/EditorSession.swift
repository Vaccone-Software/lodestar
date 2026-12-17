import AppKit
import Stoic
import StoicTime
import Synchronization

public enum EditorSpelling {
    private static let tag = NSSpellChecker.uniqueSpellDocumentTag()
    private static let lastVocabulary = Mutex<Set<String>?>(nil)

    struct Answer {
        let correction: String?
        let guesses: [String]
    }

    struct Answers {
        var known: [String: Answer] = [:]
        var order: [String] = []
        var asked = 0
    }

    /// macOS answers a word from its own sentence, so the answer is kept while that sentence stands.
    static let answers = Mutex(Answers())
    private static let answersCapacity = 1024

    public static func issues(in text: String, caret: Int?, language: String,
                              guards: EditorGuards, protected: [NSRange],
                              sentences precomputedSentences: [NSRange]? = nil) -> [EditorIssue]
    {
        let checker = NSSpellChecker.shared
        let needsUpdate = lastVocabulary.withLock { previous -> Bool in
            guard previous != guards.vocabulary else { return false }
            previous = guards.vocabulary
            return true
        }
        if needsUpdate {
            checker.setIgnoredWords(ignorable(guards.vocabulary), inSpellDocumentWithTag: tag)
            answers.withLock { $0.known.removeAll(); $0.order.removeAll() }
        }
        let ns = text as NSString
        let sentences = precomputedSentences ?? EditorText.sentences(in: text)
        var out: [EditorIssue] = []
        var start = 0
        while start < ns.length {
            let range = checker.checkSpelling(of: text, startingAt: start, language: language, wrap: false,
                                              inSpellDocumentWithTag: tag, wordCount: nil)
            guard range.location != NSNotFound, range.length > 0 else { break }
            start = range.location + range.length
            let word = ns.substring(with: range)
            if let caret, caret >= range.location, caret <= range.location + range.length {
                continue
            }
            if protected.contains(where: { NSIntersectionRange($0, range).length > 0 }) {
                continue
            }
            if skips(word) || opens(at: range.location, in: ns) {
                continue
            }
            let sentenceStart = sentences.contains { sentence in
                NSLocationInRange(range.location, sentence)
                    && !ns.substring(with: NSRange(location: sentence.location, length: range.location - sentence.location))
                    .contains(where: \.isLetter)
            }
            if EditorDiff.isName(word, first: sentenceStart) {
                continue
            }
            if word.first?.isUppercase == true,
               let line = sentences.first(where: { NSLocationInRange(range.location, $0) }),
               ns.substring(with: line).split(whereSeparator: \.isWhitespace).count <= 2
            {
                continue
            }
            let answer = answer(for: range, in: ns, sentences: sentences, language: language) {
                Answer(correction: checker.correction(forWordRange: range, in: text, language: language,
                                                      inSpellDocumentWithTag: tag),
                       guesses: checker.guesses(forWordRange: range, in: text, language: language,
                                                inSpellDocumentWithTag: tag) ?? [])
            }
            guard let suggestion = fix(for: word, correction: answer.correction, guesses: answer.guesses) else { continue }
            out.append(EditorIssue(range: range, original: word, replacement: suggestion, kind: .spelling))
        }
        return out
    }

    static func answer(for range: NSRange, in text: NSString, sentences: [NSRange], language: String,
                       ask: () -> Answer) -> Answer
    {
        guard let sentence = sentences.first(where: {
            NSLocationInRange(range.location, $0) && NSMaxRange(range) <= NSMaxRange($0)
        }) else {
            answers.withLock { $0.asked += 1 }
            return ask()
        }
        let key = "\(language) \(range.location - sentence.location) \(range.length) " + text.substring(with: sentence)
        if let known = answers.withLock({ $0.known[key] }) {
            return known
        }
        let answer = ask()
        answers.withLock {
            $0.asked += 1
            if $0.known.updateValue(answer, forKey: key) == nil {
                $0.order.append(key)
            }
            if $0.order.count > answersCapacity {
                $0.known[$0.order.removeFirst()] = nil
            }
        }
        return answer
    }

    public static func isSlip(_ issue: EditorIssue) -> Bool {
        issue.kind == .spelling
            && distance(Array(issue.original.lowercased()), Array(issue.replacement.lowercased())) == 1
    }

    public static func isMisspelled(_ word: String, language: String) -> Bool {
        let range = NSSpellChecker.shared.checkSpelling(of: word, startingAt: 0, language: language, wrap: false,
                                                        inSpellDocumentWithTag: tag, wordCount: nil)
        return range.location != NSNotFound
    }

    static func fix(for word: String, correction: String?, guesses: [String]) -> String? {
        guard let best = correction ?? guesses.first, best != word else { return nil }
        let letters = folded(word)
        if ([best] + guesses).contains(where: { folded($0) == letters }) {
            return nil
        }
        if best.first?.isUppercase == true, word.first?.isUppercase != true {
            return nil
        }
        let distance = EditorSpelling.distance(Array(word.lowercased()), Array(best.lowercased()))
        return distance <= allowance(forLength: word.count) ? best : nil
    }

    static func allowance(forLength length: Int) -> Int {
        min(2, max(1, length / 3))
    }

    static func folded(_ word: String) -> String {
        word.lowercased().filter { $0 != "'" && $0 != "\u{2019}" }
    }

    static func distance(_ a: [Character], _ b: [Character]) -> Int {
        if a.isEmpty {
            return b.count
        }
        if b.isEmpty {
            return a.count
        }
        var rows = [[Int]](repeating: [Int](repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in 0 ... a.count {
            rows[i][0] = i
        }
        for j in 0 ... b.count {
            rows[0][j] = j
        }
        for i in 1 ... a.count {
            for j in 1 ... b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                rows[i][j] = min(rows[i - 1][j] + 1, rows[i][j - 1] + 1, rows[i - 1][j - 1] + cost)
                if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1] {
                    rows[i][j] = min(rows[i][j], rows[i - 2][j - 2] + 1)
                }
            }
        }
        return rows[a.count][b.count]
    }

    static func ignorable(_ vocabulary: Set<String>) -> [String] {
        var words = vocabulary
        for entry in vocabulary {
            let parts = entry.split(whereSeparator: \.isWhitespace)
            if parts.count > 1 {
                words.formUnion(parts.map(String.init))
            }
        }
        return Array(words)
    }

    static func opens(at location: Int, in text: NSString) -> Bool {
        guard location > 0, let scalar = UnicodeScalar(text.character(at: location - 1)) else { return false }
        return "#@/$~:".contains(Character(scalar))
    }

    static let casual: Set<String> = [
        "lol", "lmao", "np", "ok", "okay", "ty", "thx", "idk", "imo", "imho", "tbh", "btw", "brb", "lmk",
        "fyi", "asap", "omg", "nvm", "wfh", "eod", "eta", "pr", "prs", "lgtm", "afaik", "iirc", "tldr",
        "u", "ur", "pls", "plz", "dm", "dms", "gonna", "wanna", "gotta", "kinda", "sorta", "yeah", "yep",
        "nope", "hmm", "haha", "hahaha", "ya", "yup", "ugh", "rn", "tmrw", "tmr", "sgtm", "wip", "nit", "ack",
        "ptal", "irl", "ooo", "eow", "cc", "fwiw", "ic", "k", "kk",
        "ngl", "tfw", "smh", "ikr", "iykyk", "fomo", "ftw", "yolo", "bc", "cuz", "cus", "tho", "thru",
        "gg", "wtf", "wth", "bruh", "yall", "lemme", "gimme", "dunno", "nah", "meh", "yay", "oof", "aight",
    ]

    static func skips(_ word: String) -> Bool {
        if word.count < 2 {
            return true
        }
        if !word.lowercased().contains(where: { "aeiou".contains($0) }) {
            return true
        }
        if casual.contains(word.lowercased()) {
            return true
        }
        if word.contains(where: \.isNumber) {
            return true
        }
        if word == word.uppercased(), word.contains(where: \.isLetter) {
            return true
        }
        let inner = word.dropFirst()
        return inner.contains(where: \.isUppercase)
    }
}

public final class EditorSession {
    public var language = "en_US"
    public var guards = EditorGuards()
    private var answers: [String: String?] = [:]
    private var unanswered: [String: (count: Int, retryAt: Date)] = [:]
    static let retryAfter: [TimeInterval] = [10, 60]
    private let now: () -> Date
    private var order: [String] = []
    private let capacity = 600
    private var dismissedOnce: Set<String> = []
    private var dismissedOrder: [String] = []

    public init(now: @escaping () -> Date = { Moment.now.date }) {
        self.now = now
    }

    public func record(sentence: String, corrected: String?) {
        if answers[sentence] == nil {
            order.append(sentence)
            if order.count > capacity {
                let old = order.removeFirst()
                answers[old] = nil
                unanswered[old] = nil
            }
        }
        answers[sentence] = .some(corrected)
        guard corrected == nil else { unanswered[sentence] = nil; return }
        let count = (unanswered[sentence]?.count ?? 0) + 1
        let wait = Self.retryAfter.indices.contains(count - 1) ? Self.retryAfter[count - 1] : nil
        unanswered[sentence] = (count, wait.map { now().addingTimeInterval($0) } ?? .distantFuture)
    }

    private func wantsAnswer(_ sentence: String) -> Bool {
        guard answers[sentence] != nil else { return true }
        guard let failed = unanswered[sentence] else { return false }
        return failed.retryAt <= now()
    }

    public func hasAnswer(for sentence: String) -> Bool {
        answers[sentence] != nil
    }

    public func sentencesToCheck(text: String, caret: Int?, paused: Bool) -> [String] {
        let ns = text as NSString
        let protected = EditorText.protectedRanges(in: text)
        let wanted: [(sentence: String, range: NSRange)] = EditorText.sentences(in: text).compactMap { range in
            let sentence = ns.substring(with: range)
            if EditorText.isForeign(sentence) {
                return nil
            }
            guard wantsAnswer(sentence), sentence.split(whereSeparator: \.isWhitespace).count >= 2 else { return nil }
            if protected.contains(where: { NSIntersectionRange($0, range).length == range.length }) {
                return nil
            }
            guard let caret else { return (sentence, range) }
            let end = range.location + range.length
            if caret < range.location || caret > end {
                return (sentence, range)
            }
            if paused {
                return (sentence, range)
            }
            let last = ns.character(at: end - 1)
            let finished = [".", "!", "?"].contains(Character(UnicodeScalar(last) ?? " "))
            return finished && caret >= end ? (sentence, range) : nil
        }
        guard let caret else { return wanted.map(\.sentence) }
        return Self.nearestFirst(wanted, caret: caret).map(\.sentence)
    }

    static func nearestFirst<T>(_ items: [(sentence: T, range: NSRange)], caret: Int) -> [(sentence: T, range: NSRange)] {
        func distance(_ range: NSRange) -> (Int, Int) {
            let end = range.location + range.length
            if caret >= range.location, caret <= end {
                return (0, 0)
            }
            return caret > end ? (caret - end, 0) : (range.location - caret, 1)
        }
        return items.enumerated().sorted { a, b in
            let (da, db) = (distance(a.element.range), distance(b.element.range))
            return da != db ? da < db : a.offset < b.offset
        }.map(\.element)
    }

    public func issues(text: String, caret: Int?) -> [EditorIssue] {
        if text.isEmpty {
            dismissedOnce.removeAll()
            dismissedOrder.removeAll()
            readings.removeAll()
            return []
        }
        let ns = text as NSString
        let sentences = EditorText.sentences(in: text)
        let protected = EditorText.protectedRanges(in: text)
            + sentences.filter { EditorText.isForeign(ns.substring(with: $0)) }
        var modelIssues: [EditorIssue] = []
        var read: [NSRange] = []
        for (position, range) in sentences.enumerated() {
            let sentence = ns.substring(with: range)
            var found: [EditorIssue] = []
            if let answer = answers[sentence], let corrected = answer,
               let diffIssues = EditorDiff.readIssues(text: ns, sentence: range, corrected: corrected,
                                                      guards: guards, protected: protected)
            {
                read.append(range)
                for var issue in diffIssues {
                    if issue.original.split(whereSeparator: \.isWhitespace).count == 1,
                       issue.replacement.split(whereSeparator: \.isWhitespace).count == 1,
                       EditorSpelling.isMisspelled(issue.original, language: language)
                    {
                        issue.kind = .spelling
                    }
                    found.append(issue)
                }
                remember(Reading(sentence: sentence, issues: found.map { $0.shifted(by: -range.location) }), at: position)
            } else if let last = readings[position], last.sentence != sentence {
                let carried = Self.carry(last, into: sentence)
                found = carried.issues.map { $0.shifted(by: range.location) }
                if carried.read > 0 {
                    read.append(NSRange(location: range.location, length: carried.read))
                }
            }
            for issue in found {
                if Self.unfinished(issue, caret: caret) {
                    continue
                }
                if !dismissedOnce.contains(Self.onceKey(text: ns, sentences: sentences, at: position, issue: issue)) {
                    modelIssues.append(issue)
                }
            }
        }
        func dismissed(_ issue: EditorIssue) -> Bool {
            guard let position = sentences.firstIndex(where: { NSLocationInRange(issue.range.location, $0) }) else { return false }
            return dismissedOnce.contains(Self.onceKey(text: ns, sentences: sentences, at: position, issue: issue))
        }
        let rules = EditorRules.issues(in: text, caret: caret, protected: protected)
            .filter { issue in !modelIssues.contains { NSIntersectionRange($0.range, issue.range).length > 0 } }
            .filter { !dismissed($0) }
        let spelling = EditorSpelling.issues(in: text, caret: caret, language: language,
                                             guards: guards, protected: protected, sentences: sentences)
            .filter { issue in !(modelIssues + rules).contains { NSIntersectionRange($0.range, issue.range).length > 0 } }
            .filter { issue in
                EditorSpelling.isSlip(issue) || !read.contains { NSIntersectionRange($0, issue.range).length > 0 }
            }
            .filter { !dismissed($0) }
        return (modelIssues + rules + spelling).sorted { $0.range.location < $1.range.location }
    }

    static func unfinished(_ issue: EditorIssue, caret: Int?) -> Bool {
        guard let caret else { return false }
        let closing = issue.original.reversed().prefix { !$0.isLetter && !$0.isNumber }.map(\.utf16.count).reduce(0, +)
        return caret >= issue.range.location && caret <= issue.range.location + issue.range.length - closing
    }

    struct Reading {
        let sentence: String
        let issues: [EditorIssue]
    }

    private var readings: [Int: Reading] = [:]

    private func remember(_ reading: Reading, at position: Int) {
        readings[position] = reading
        if readings.count > capacity, let far = readings.keys.max() {
            readings[far] = nil
        }
    }

    static func carry(_ last: Reading, into sentence: String) -> (issues: [EditorIssue], read: Int) {
        let old = Array(last.sentence.utf16), new = Array(sentence.utf16)
        var shared = 0
        while shared < old.count, shared < new.count, old[shared] == new[shared] {
            shared += 1
        }
        func wordy(_ unit: UInt16) -> Bool {
            guard let scalar = UnicodeScalar(unit) else { return true }
            return CharacterSet.alphanumerics.contains(scalar) || scalar == "'" || scalar == "\u{2019}"
        }
        func boundary(_ k: Int) -> Bool {
            if k == 0 || !wordy(new[k - 1]) {
                return true
            }
            return (k == old.count || !wordy(old[k])) && (k == new.count || !wordy(new[k]))
        }
        var read = shared
        while read > 0, !boundary(read) {
            read -= 1
        }
        let issues = last.issues.filter { $0.range.location + $0.range.length <= read }
        return (issues, read)
    }

    public func dismissOnce(_ issue: EditorIssue, in text: String) {
        let ns = text as NSString
        let sentences = EditorText.sentences(in: text)
        guard let position = sentences.firstIndex(where: { NSLocationInRange(issue.range.location, $0) }) else { return }
        let key = Self.onceKey(text: ns, sentences: sentences, at: position, issue: issue)
        if dismissedOnce.insert(key).inserted {
            dismissedOrder.append(key)
            if dismissedOrder.count > capacity {
                dismissedOnce.remove(dismissedOrder.removeFirst())
            }
        }
    }

    static func onceKey(text: NSString, sentences: [NSRange], at position: Int, issue: EditorIssue) -> String {
        let start = sentences[position].location
        let lead = NSRange(location: start, length: max(0, issue.range.location - start))
        return "\(position)\u{1}\(text.substring(with: lead))\u{1}\(issue.original)\u{1}\(issue.replacement)"
    }
}
