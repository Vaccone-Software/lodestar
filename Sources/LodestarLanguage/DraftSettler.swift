import Foundation
import LodestarText

public extension Draft {
    struct Settler {
        public var matcher: NameMatcher?
        public var codeNames: CodeNames.Index?
        public var isOrdinary: (String) -> Bool
        public var removesFillers: Bool

        private var lastEnd: Double?
        private var trailedOff = false
        public private(set) var lastLanded: String?

        public static let pause = 0.3

        public init(matcher: NameMatcher? = nil, isOrdinary: @escaping (String) -> Bool = { _ in true },
                    removesFillers: Bool = true)
        {
            self.matcher = matcher
            self.isOrdinary = isOrdinary
            self.removesFillers = removesFillers
        }

        public struct Landing: Equatable {
            public var text: String
            public var before: Before
            public var replacesLast = false
            public var names = 0
            public var terms: [String] = []
            public var codeNames = 0
            public var ellipses = 0
            public var joins = 0
            public var fillers = 0
            public var corrections = 0

            public enum Before: Equatable { case unchanged, dropPeriod, add(Character) }
        }

        public func resettled(_ heard: Heard, landed: String, after before: String, context: [String]) -> String? {
            var text = heard.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard text.contains(where: { $0.isLetter || $0.isNumber }) else { return nil }
            let echoed = context.filter { term in
                text.range(of: term, options: .caseInsensitive) != nil
                    && landed.range(of: term, options: .caseInsensitive) == nil
                    && heard.text.range(of: term, options: .caseInsensitive) != nil
            }
            if echoed.count >= 3 {
                return nil
            }
            if let matcher, !matcher.isEmpty {
                text = matcher.apply(text).text
            }
            if let codeNames {
                text = codeNames.apply(text, isCommon: isOrdinary).text
            }
            text = CodeNames.joinedExtensions(SpokenNumbers.written(text))
            text = Seams.smoothed(text, isOrdinary: isOrdinary).text
            if removesFillers {
                text = SelfCorrection.withoutFillers(text).0
            }
            let corrected = SelfCorrection.apply(text)
            if corrected.corrections > 0 {
                text = corrected.text
            }
            return reshaped(text, like: landed, after: before)
        }

        public func reshaped(_ text: String, like landed: String, after before: String) -> String {
            var text = text
            let landedEnd = landed.trimmingCharacters(in: .whitespaces).last
            let ends: Set<Character> = [".", "!", "?"]
            if let landedEnd, ends.contains(landedEnd), let last = text.last, !ends.contains(last) {
                text.append(landedEnd)
            }
            return Draft.cased(text, after: before, isOrdinary: isOrdinary)
        }

        static func strongest(_ marks: some Sequence<Character>) -> Character? {
            let found = marks.filter { !$0.isWhitespace }
            return found.last { ".!?".contains($0) } ?? found.last
        }

        public mutating func reset() {
            lastEnd = nil
            trailedOff = false
            lastLanded = nil
        }

        public mutating func relanded(_ text: String) {
            lastLanded = String(text.drop { $0.isWhitespace })
        }

        public mutating func handInterrupted() {
            trailedOff = false
            lastLanded = nil
        }

        public mutating func land(_ heard: Heard, after before: String, typedBetween: Bool = false,
                                  canReachBack: Bool = true) -> Landing
        {
            var landing = Landing(text: "", before: .unchanged)
            var text = heard.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let head = text.prefix { ".,;:!?".contains($0) || $0.isWhitespace }
            let lateMark = Self.strongest(head)
            if !head.isEmpty {
                text = String(text.dropFirst(head.count))
            }
            if let matcher, !matcher.isEmpty {
                let tokens: [NameMatcher.Token] = if !heard.words.isEmpty,
                                                     heard.words.map({ $0.text.trimmingCharacters(in: .whitespaces) }).joined(separator: " ")
                                                         .split(separator: " ").joined(separator: " ") == text.split(separator: " ").joined(separator: " ")
                {
                    heard.words.flatMap { word in
                        word.text.split(separator: " ").map { NameMatcher.Token(String($0), confidence: word.confidence) }
                    }
                } else {
                    text.split(separator: " ").map { NameMatcher.Token(String($0)) }
                }
                let matched = matcher.apply(tokens: tokens)
                text = matched.text
                landing.names = matched.edits.count
                landing.terms = matched.edits.map(\.term)
            }
            if let codeNames {
                let named = codeNames.apply(text, isCommon: isOrdinary)
                text = named.text
                landing.codeNames = named.edits
            }
            text = CodeNames.joinedExtensions(SpokenNumbers.written(text))
            let ellipsisCount = text.components(separatedBy: "…").count - 1 + text.components(separatedBy: "...").count - 1
            let smoothed = Seams.smoothed(text, isOrdinary: isOrdinary)
            text = smoothed.text
            landing.ellipses = ellipsisCount
            let pause: Bool = {
                guard let start = heard.start, let end = lastEnd else { return true }
                return start - end >= Self.pause
            }()
            let tail = String(before.suffix(200))
            let trimmedTail = tail.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
            var joinTail = tail
            if let lateMark, let last = trimmedTail.last, !".,;:!?".contains(last) {
                joinTail = trimmedTail + String(lateMark)
            }
            let joined = Seams.join(before: joinTail, incoming: text, pause: pause, trailedOff: trailedOff,
                                    typedBetween: typedBetween, isOrdinary: isOrdinary)
            let endsAs = joined.before.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
            if endsAs.count == trimmedTail.count - 1, trimmedTail.hasPrefix(endsAs) {
                landing.before = .dropPeriod
                landing.joins += 1
            } else if endsAs.count == trimmedTail.count + 1, endsAs.hasPrefix(trimmedTail), let mark = endsAs.last {
                landing.before = .add(mark)
            } else if endsAs.count < joinTail.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression).count {
                landing.joins += 1
            }
            text = joined.incoming
            if removesFillers {
                let unfilled = SelfCorrection.withoutFillers(text)
                text = unfilled.0
                landing.fillers = unfilled.1
            }
            var reached = false
            if canReachBack, let last = lastLanded, !typedBetween, landing.before == .unchanged {
                let together = SelfCorrection.apply(last + " " + text)
                if together.corrections > 0, !together.text.hasPrefix(last) {
                    landing.replacesLast = true
                    landing.corrections = together.corrections
                    text = together.text
                    reached = true
                }
            }
            if !reached {
                let corrected = SelfCorrection.apply(text)
                if corrected.corrections > 0 {
                    text = corrected.text
                    landing.corrections = corrected.corrections
                }
            }
            if !landing.replacesLast {
                var context = tail
                if landing.before == .dropPeriod {
                    context = String(trimmedTail.dropLast())
                }
                if case let .add(mark) = landing.before {
                    context = trimmedTail + String(mark)
                }
                text = Draft.cased(text, after: context, isOrdinary: isOrdinary)
            }
            landing.text = text
            lastEnd = heard.end ?? lastEnd
            trailedOff = smoothed.trailedOff
            lastLanded = text
            return landing
        }
    }
}
