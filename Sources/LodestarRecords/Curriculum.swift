import Foundation

public enum Curriculum {
    public enum Lesson: String, CaseIterable, Codable, Equatable, Sendable {
        case launcher, editor, inside, web, clipboard, sheet, draft, select, commands, scroll, beside, places, letters, layouts
    }

    public struct Record: Codable, Equatable, Sendable {
        public var offers: Int
        public var lastOfferedAt: Date?
        public var completedAt: Date?

        public init(offers: Int = 0, lastOfferedAt: Date? = nil, completedAt: Date? = nil) {
            self.offers = offers
            self.lastOfferedAt = lastOfferedAt
            self.completedAt = completedAt
        }
    }

    public struct Entry: Sendable {
        public let lesson: Lesson
        public let verb: String?
        public let day: Int
    }

    public static let order: [Entry] = [
        Entry(lesson: .launcher, verb: "launcher", day: 1),
        Entry(lesson: .inside, verb: "hints", day: 2),
        Entry(lesson: .beside, verb: "beside", day: 3),
        Entry(lesson: .web, verb: "web", day: 4),
        Entry(lesson: .places, verb: "index", day: 5),
        Entry(lesson: .draft, verb: "draft", day: 6),
        Entry(lesson: .editor, verb: nil, day: 7),
        Entry(lesson: .select, verb: "select", day: 8),
        Entry(lesson: .commands, verb: "menu", day: 11),
        Entry(lesson: .letters, verb: "letters", day: 13),
        Entry(lesson: .scroll, verb: "scroll", day: 15),
        Entry(lesson: .layouts, verb: "layouts", day: 18),
    ]

    public static let spacingDays = 2
    public static let retryDays = 5
    public static let maxOffers = 2

    public static func position(of lesson: Lesson) -> (Int, Int) {
        let index = order.firstIndex { $0.lesson == lesson } ?? 0
        return (index + 1, order.count)
    }

    public static func next(now: Date, since: Date, verbsLastUsed: [String: Date],
                            records: [Lesson: Record], walkDone: Bool,
                            settled: Set<Lesson> = [], lastCoachOffer: Date? = nil) -> Lesson?
    {
        guard walkDone, since != .distantPast else { return nil }
        let lastOffer = (records.values.compactMap(\.lastOfferedAt) + [lastCoachOffer].compactMap(\.self)).max()
        if let lastOffer, now.timeIntervalSince(lastOffer) < Double(spacingDays) * 86400 {
            return nil
        }
        for entry in order {
            let record = records[entry.lesson] ?? Record()
            if record.completedAt != nil || settled.contains(entry.lesson) {
                continue
            }
            if let verb = entry.verb, verbsLastUsed[verb] != nil {
                continue
            }
            if record.offers >= maxOffers {
                continue
            }
            if now.timeIntervalSince(since) < Double(entry.day) * 86400 {
                continue
            }
            if let offered = record.lastOfferedAt,
               now.timeIntervalSince(offered) < Double(retryDays) * 86400
            {
                continue
            }
            return entry.lesson
        }
        return nil
    }

    public static func offered(_ record: Record?, at now: Date) -> Record {
        var out = record ?? Record()
        out.offers += 1
        out.lastOfferedAt = now
        return out
    }

    public static func completed(_ record: Record?, at now: Date) -> Record {
        var out = record ?? Record()
        out.completedAt = now
        return out
    }
}
