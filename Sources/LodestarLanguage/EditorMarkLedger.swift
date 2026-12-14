import Foundation
import LodestarCore

public struct EditorMarkLedger {
    public static let stand: TimeInterval = 1.0
    public static let absence: TimeInterval = 3.0

    public enum Outcome: Equatable {
        case fixed(via: String)
        case answered(learned: Bool, via: String)
        case byHand
        case edited
        case withdrawn
        case replaced
        case away
    }

    public struct Ending: Equatable {
        public let kind: EditorIssue.Kind
        public let outcome: Outcome
        public let stood: TimeInterval
        public var sort: String?

        public var shown: Bool {
            outcome != .withdrawn
        }
    }

    public struct Sync {
        public var endings: [Ending] = []
        public var appeared = 0
    }

    private struct Standing {
        let kind: EditorIssue.Kind
        let original: String
        let replacement: String
        var range: NSRange
        let born: TimeInterval
        var absentSince: Date?
        var absentReading: TimeInterval = 0
        var touched: Date?
        var touchedReading: TimeInterval = 0

        func reads(as issue: EditorIssue) -> Bool {
            kind == issue.kind && original == issue.original && replacement == issue.replacement
        }
    }

    private var standing: [Standing] = []

    private var clock: TimeInterval = 0
    private var ticked: Date?
    private var visible = true

    public init() {}

    public var count: Int {
        standing.count
    }

    private mutating func advance(to now: Date) -> TimeInterval {
        if let last = ticked {
            if visible {
                clock += max(0, now.timeIntervalSince(last))
            }
            ticked = max(last, now)
        } else {
            ticked = now
        }
        return clock
    }

    public mutating func hide(at now: Date) {
        _ = advance(to: now)
        visible = false
    }

    public mutating func show(at now: Date) {
        _ = advance(to: now)
        visible = true
    }

    private mutating func stop(at until: Date, now: Date) {
        guard until < now else { return }
        if visible, let last = ticked, until < last {
            clock = max(0, clock - last.timeIntervalSince(until))
            ticked = until
            visible = false
        } else {
            hide(at: until)
        }
    }

    public mutating func edit(from old: String, to new: String, at now: Date) {
        guard old != new, !standing.isEmpty else { return }
        let o = Array(old.utf16), n = Array(new.utf16)
        var p = 0
        while p < o.count, p < n.count, o[p] == n[p] {
            p += 1
        }
        var s = 0
        while s < o.count - p, s < n.count - p, o[o.count - 1 - s] == n[n.count - 1 - s] {
            s += 1
        }
        let oldEnd = o.count - s, newEnd = n.count - s, delta = n.count - o.count
        let inserted = n[p ..< newEnd]
        let reading = advance(to: now)
        for i in standing.indices {
            let a = standing[i].range.location, b = a + standing[i].range.length
            var touches = p < b && oldEnd > a
            if !touches, p == b, let first = inserted.first, Self.isWordUnit(first) {
                touches = true
            }
            if !touches, oldEnd == a, let last = inserted.last, Self.isWordUnit(last) {
                touches = true
            }
            if touches {
                let start = min(a, p)
                let end = max(b, oldEnd) + delta
                standing[i].range = NSRange(location: start, length: max(0, end - start))
                if standing[i].touched == nil {
                    standing[i].touched = now
                    standing[i].touchedReading = reading
                }
            } else if oldEnd <= a {
                standing[i].range.location += delta
            }
        }
    }

    private static func isWordUnit(_ unit: UInt16) -> Bool {
        guard let scalar = Unicode.Scalar(unit) else { return false }
        return CharacterSet.alphanumerics.contains(scalar) || unit == 0x27 || unit == 0x2019
    }

    public mutating func sync(drawn: [EditorIssue], all: [EditorIssue], text: String, caret: Int?,
                              quiet: Bool, at now: Date) -> Sync
    {
        var result = Sync()
        let reading = advance(to: now)
        var claimed = Set<EditorIssue>()
        var live = Array(standing.indices)
        for exact in [true, false] {
            for i in live {
                guard let issue = all.first(where: { candidate in
                    !claimed.contains(candidate) && standing[i].reads(as: candidate)
                        && (exact ? candidate.range == standing[i].range
                            : standing[i].touched != nil
                            && NSIntersectionRange(standing[i].range, candidate.range).length == candidate.range.length)
                }) else { continue }
                claimed.insert(issue)
                standing[i].range = issue.range
                standing[i].touched = nil
                standing[i].absentSince = nil
                live.removeAll { $0 == i }
            }
        }
        var ended: [Int] = []
        for i in live {
            let mark = standing[i]
            let inside = caret.map { $0 >= mark.range.location && $0 <= mark.range.location + mark.range.length } ?? false
            if let touched = mark.touched {
                guard quiet, !inside || Self.current(mark, in: text) == mark.replacement else { continue }
                if let ending = Self.ending(mark, Self.judge(mark, text: text, all: all), stood: mark.touchedReading - mark.born) {
                    result.endings.append(ending)
                }
                ended.append(i)
            } else if inside {
                standing[i].absentSince = nil
            } else {
                let since = standing[i].absentSince ?? now
                if standing[i].absentSince == nil {
                    standing[i].absentReading = reading
                }
                standing[i].absentSince = since
                guard now.timeIntervalSince(since) >= Self.absence else { continue }
                let outcome: Outcome = Self.reads(mark, in: text) ? .withdrawn : .edited
                if let ending = Self.ending(mark, outcome, stood: standing[i].absentReading - mark.born) {
                    result.endings.append(ending)
                }
                ended.append(i)
            }
        }
        for index in ended.sorted(by: >) {
            standing.remove(at: index)
        }
        for issue in drawn where !claimed.contains(issue) {
            standing.append(Standing(kind: issue.kind, original: issue.original, replacement: issue.replacement,
                                     range: issue.range, born: reading))
            result.appeared += 1
        }
        return result
    }

    public mutating func answer(_ issue: EditorIssue, _ outcome: Outcome, at now: Date) -> Ending {
        let reading = advance(to: now)
        let found = standing.firstIndex { $0.reads(as: issue) && $0.range == issue.range }
            ?? standing.firstIndex { $0.reads(as: issue) }
        var stood: TimeInterval = 0
        if let found {
            stood = max(0, reading - standing[found].born)
            standing.remove(at: found)
        }
        return Ending(kind: issue.kind, outcome: outcome, stood: stood, sort: issue.sort)
    }

    public mutating func clear(text: String, all: [EditorIssue], at now: Date, until: Date? = nil,
                               how: Outcome = .away) -> [Ending]
    {
        if let until {
            stop(at: until, now: now)
        }
        let reading = advance(to: now)
        defer { standing = [] }
        return standing.compactMap { mark in
            if mark.touched != nil {
                return Self.ending(mark, Self.judge(mark, text: text, all: all), stood: mark.touchedReading - mark.born)
            }
            if mark.absentSince != nil {
                return Self.ending(mark, Self.reads(mark, in: text) ? .withdrawn : .edited, stood: mark.absentReading - mark.born)
            }
            return Self.ending(mark, how, stood: reading - mark.born)
        }
    }

    private static func judge(_ mark: Standing, text: String, all: [EditorIssue]) -> Outcome {
        let range = NSIntersectionRange(mark.range, NSRange(location: 0, length: (text as NSString).length))
        if current(mark, in: text) == mark.replacement {
            return .byHand
        }
        if mark.kind == .spelling,
           !all.contains(where: { $0.kind == .spelling && NSIntersectionRange($0.range, range).length > 0 })
        {
            return .byHand
        }
        return .edited
    }

    private static func current(_ mark: Standing, in text: String) -> String {
        let ns = text as NSString
        return ns.substring(with: NSIntersectionRange(mark.range, NSRange(location: 0, length: ns.length)))
    }

    private static func reads(_ mark: Standing, in text: String) -> Bool {
        current(mark, in: text) == mark.original
    }

    private static func ending(_ mark: Standing, _ outcome: Outcome, stood: TimeInterval) -> Ending? {
        guard stood >= stand else { return nil }
        return Ending(kind: mark.kind, outcome: outcome, stood: stood,
                      sort: EditorIssue.sort(kind: mark.kind, original: mark.original, replacement: mark.replacement))
    }
}
