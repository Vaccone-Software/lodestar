import Foundation
import LodestarCore
import LodestarLanguage

struct EditorMarkShelf {
    static let keep: TimeInterval = 600
    static let capacity = 8

    struct Parked {
        var ledger: EditorMarkLedger
        let field: EditorField
        let issues: [EditorIssue]
        let hiddenAt: Date
        let parkedAt: Date
    }

    struct Ended {
        let app: String
        let endings: [EditorMarkLedger.Ending]
    }

    struct Resumed {
        var parked: Parked?
        var ended: [Ended] = []
    }

    private(set) var parked: [Parked] = []

    var count: Int {
        parked.count
    }

    private static func matches(_ held: EditorField, _ read: EditorField) -> Bool {
        held.pid == read.pid && held.bundleID == read.bundleID && EditorController.similar(held.text, read.text)
    }

    mutating func park(_ ledger: EditorMarkLedger, of field: EditorField, issues: [EditorIssue],
                       hiddenAt: Date, at now: Date) -> [Ended]
    {
        guard ledger.count > 0 else { return [] }
        var held = ledger
        held.hide(at: hiddenAt)
        parked.append(Parked(ledger: held, field: field, issues: issues, hiddenAt: hiddenAt, parkedAt: now))
        var ended = expire(at: now)
        while parked.count > Self.capacity {
            ended.append(finish(parked.removeFirst(), at: now))
        }
        return ended
    }

    mutating func resume(for read: EditorField, at now: Date) -> Resumed {
        var result = Resumed()
        func rank(_ held: Parked) -> Int {
            (held.field.text == read.text ? 2 : 0) + (held.field.isSame(as: read) ? 1 : 0)
        }
        let best = parked.indices.filter { Self.matches(parked[$0].field, read) }
            .max { (rank(parked[$0]), $0) < (rank(parked[$1]), $1) }
        if let best {
            result.parked = parked.remove(at: best)
        }
        for index in parked.indices.reversed()
            where parked[index].field.isSame(as: read) && !Self.matches(parked[index].field, read)
        {
            result.ended.append(finish(parked.remove(at: index), at: now, how: .replaced))
        }
        return result
    }

    mutating func expire(at now: Date) -> [Ended] {
        var ended: [Ended] = []
        for index in parked.indices.reversed() where now.timeIntervalSince(parked[index].parkedAt) >= Self.keep {
            ended.append(finish(parked.remove(at: index), at: now))
        }
        return ended
    }

    mutating func drain(at now: Date) -> [Ended] {
        defer { parked = [] }
        return parked.map { finish($0, at: now) }
    }

    private func finish(_ held: Parked, at now: Date, how: EditorMarkLedger.Outcome = .away) -> Ended {
        var ledger = held.ledger
        return Ended(app: held.field.appName,
                     endings: ledger.clear(text: held.field.text, all: held.issues, at: now, until: held.hiddenAt, how: how))
    }
}
