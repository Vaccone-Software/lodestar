import Foundation
import Stoic
import StoicTime
import Synchronization

public struct ClipTime: Equatable {
    public enum Kind: Equatable {
        case unix(Unit)
        case written
        case day
    }

    public enum Unit: String, Equatable {
        case seconds, milliseconds, microseconds, nanoseconds
    }

    public let date: Date
    public let kind: Kind
    public let writtenOffset: Int?

    init(date: Date, kind: Kind, writtenOffset: Int? = nil) {
        self.date = date
        self.kind = kind
        self.writtenOffset = writtenOffset
    }

    public static func parse(_ text: String) -> ClipTime? {
        let s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, s.count <= 40, !s.contains("\n") else { return nil }
        if let unix = unix(s) {
            return unix
        }
        if let day = day(s) {
            return day
        }
        if let written = iso(s) ?? rfc2822(s) {
            return ClipTime(date: written, kind: .written, writtenOffset: offset(s))
        }
        return nil
    }

    private static func unix(_ s: String) -> ClipTime? {
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count <= 2, let whole = parts.first, whole.allSatisfy(\.isNumber), !whole.isEmpty else { return nil }
        if parts.count == 2, !parts[1].allSatisfy(\.isNumber) || parts[1].isEmpty {
            return nil
        }
        guard let value = Double(s) else { return nil }
        let units: [(Int, Unit, Double)] = [(10, .seconds, 1), (13, .milliseconds, 1e3),
                                            (16, .microseconds, 1e6), (19, .nanoseconds, 1e9)]
        guard let (_, unit, scale) = units.first(where: { $0.0 == whole.count }) else { return nil }
        if parts.count == 2, unit != .seconds {
            return nil
        }
        let seconds = value / scale
        guard seconds >= 1_000_000_000, seconds < 2_000_000_000 else { return nil }
        return ClipTime(date: Date(timeIntervalSince1970: seconds), kind: .unix(unit))
    }

    private static func digits(_ bytes: ArraySlice<UInt8>) -> Bool {
        bytes.allSatisfy { (0x30 ... 0x39).contains($0) }
    }

    private static func day(_ s: String) -> ClipTime? {
        let b = Array(s.utf8)
        guard b.count == 10, b[4] == 0x2D, b[7] == 0x2D, digits(b[0 ..< 4]), digits(b[5 ..< 7]), digits(b[8 ..< 10])
        else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let numbers = s.split(separator: "-").compactMap { Int($0) }
        guard let date = calendar.date(from: DateComponents(year: numbers[0], month: numbers[1], day: numbers[2])),
              calendar.component(.day, from: date) == numbers[2] else { return nil }
        return ClipTime(date: date, kind: .day)
    }

    private static let isoFractional: Mutex<ISO8601DateFormatter> = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return Mutex(formatter)
    }()

    private static let isoWhole = Mutex(ISO8601DateFormatter())
    private static func fixed(_ format: String, zone: TimeZone? = nil) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        if let zone {
            formatter.timeZone = zone
        }
        formatter.dateFormat = format
        return formatter
    }

    private static let isoLocal = ["yyyy-MM-dd'T'HH:mm:ss.SSS", "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm"]
        .map { fixed($0, zone: .autoupdatingCurrent) }
    private static let mail = ["EEE, dd MMM yyyy HH:mm:ss Z", "EEE, dd MMM yyyy HH:mm:ss zzz", "dd MMM yyyy HH:mm:ss Z"]
        .map { fixed($0) }

    private static func iso(_ s: String) -> Date? {
        let b = Array(s.utf8)
        guard b.count >= 16, b[4] == 0x2D, b[7] == 0x2D, b[10] == 0x54 || b[10] == 0x20, b[13] == 0x3A,
              digits(b[0 ..< 4]), digits(b[11 ..< 13]) else { return nil }
        let normalized = s.replacingOccurrences(of: " ", with: "T")
        if let date = isoFractional.withLock({ $0.date(from: normalized) }) ?? isoWhole.withLock({ $0.date(from: normalized) }) {
            return date
        }
        for formatter in isoLocal {
            if let date = formatter.date(from: normalized) {
                return date
            }
        }
        return nil
    }

    private static func rfc2822(_ s: String) -> Date? {
        let b = Array(s.utf8)
        guard b.count >= 20, b.filter({ $0 == 0x3A }).count == 2, b.contains(0x20),
              b.contains(where: { (0x41 ... 0x5A).contains($0) }) else { return nil }
        for formatter in mail {
            if let date = formatter.date(from: s) {
                return date
            }
        }
        return nil
    }

    private static func offset(_ s: String) -> Int? {
        let upper = s.uppercased()
        if upper.hasSuffix("Z") || upper.hasSuffix(" GMT") || upper.hasSuffix(" UTC") || upper.hasSuffix(" UT") {
            return 0
        }
        guard let match = s.range(of: #"[+-]\d{2}:?\d{2}$"#, options: .regularExpression) else { return nil }
        let token = s[match].replacingOccurrences(of: ":", with: "")
        guard let hours = Int(token.dropFirst().prefix(2)), let minutes = Int(token.suffix(2)) else { return nil }
        return (token.hasPrefix("-") ? -1 : 1) * (hours * 3600 + minutes * 60)
    }

    public struct Note: Equatable {
        public let voice: String
        public let local: String
        public let zones: [String]
    }

    public func note(local: TimeZone = .current, now: Date = Moment.now.date,
                     locale: Locale = .current, compact: Bool = false) -> Note
    {
        let calendar = Calendar(identifier: .gregorian)
        let sameYear = calendar.dateComponents(in: local, from: date).year == calendar.dateComponents(in: local, from: now).year
        let full = DateFormatter()
        full.locale = locale
        full.timeZone = local
        let voice = felt(now: now, zone: local, locale: locale)
        if kind == .day {
            full.setLocalizedDateFormatFromTemplate(compact ? (sameYear ? "dMMMM" : "dMMMMy")
                : (sameYear ? "EEEEdMMMM" : "EEEEdMMMMy"))
            return Note(voice: voice, local: full.string(from: date), zones: [])
        }
        var dayCalendar = Calendar(identifier: .gregorian)
        dayCalendar.timeZone = local
        let days = dayCalendar.dateComponents([.day], from: dayCalendar.startOfDay(for: now),
                                              to: dayCalendar.startOfDay(for: date)).day ?? 0
        full.setLocalizedDateFormatFromTemplate(abs(days) < 7 ? "jmm"
            : compact ? (sameYear ? "dMMMjmm" : "dMMMyjmm")
            : (sameYear ? "EEEdMMMjmm" : "EEEdMMMyjmm"))
        var shown: Set<Int> = [local.secondsFromGMT(for: date)]
        if let writtenOffset {
            shown.insert(writtenOffset)
        }
        var lines: [String] = []
        for zone in [TimeZone(identifier: "UTC")!] where shown.insert(zone.secondsFromGMT(for: date)).inserted {
            let short = DateFormatter()
            short.locale = locale
            short.timeZone = zone
            let sameDay = calendar.dateComponents(in: zone, from: date).day == calendar.dateComponents(in: local, from: date).day
            short.setLocalizedDateFormatFromTemplate(sameDay ? "jmm" : "EEEjmm")
            let line = "\(short.string(from: date)) \(Self.place(zone))"
            lines.append(line)
        }
        return Note(voice: voice, local: full.string(from: date), zones: lines)
    }

    func felt(now: Date, zone: TimeZone, locale: Locale) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        calendar.locale = locale
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now),
                                           to: calendar.startOfDay(for: date)).day ?? 0
        let past = date < now
        func format(_ template: String) -> String {
            let formatter = DateFormatter()
            formatter.locale = locale
            formatter.timeZone = zone
            formatter.setLocalizedDateFormatFromTemplate(template)
            return formatter.string(from: date)
        }
        func span(_ count: Int, _ unit: String) -> String {
            if count == 1 {
                let one = unit == "hour" ? "an hour" : "a \(unit)"
                return past ? one.prefix(1).uppercased() + one.dropFirst() + " ago" : "In \(one)"
            }
            return past ? "\(count) \(unit)s ago" : "In \(count) \(unit)s"
        }
        func far() -> String {
            let count = abs(days)
            if count == 7 {
                return past ? "A week ago" : "A week from today"
            }
            if count < 14 {
                return span(count, "day")
            }
            if count < 60 {
                return span(count / 7, "week")
            }
            if count < 365 {
                let months = abs(calendar.dateComponents([.month], from: now, to: date).month ?? 2)
                return span(max(2, months), "month")
            }
            return format("MMMMy")
        }
        if kind == .day {
            switch days {
            case 0: return "Today"
            case -1: return "Yesterday"
            case 1: return "Tomorrow"
            case -6 ... -2: return "Last \(format("EEEE"))"
            case 2 ... 6: return "This \(format("EEEE"))"
            default: return far()
            }
        }
        let seconds = abs(date.timeIntervalSince(now))
        if seconds < 60 {
            return past ? "Just now" : "In a moment"
        }
        if seconds < 3600 {
            return span(Int(seconds / 60), "minute")
        }
        if seconds < 6 * 3600 || days == 0 {
            return span(Int(seconds / 3600), "hour")
        }
        let part = switch calendar.component(.hour, from: date) {
        case 5 ..< 12: "morning"
        case 12 ..< 17: "afternoon"
        case 17 ..< 21: "evening"
        default: "night"
        }
        if days == -1 {
            return part == "night" ? "Last night" : "Yesterday \(part)"
        }
        if days == 1 {
            return "Tomorrow \(part)"
        }
        if abs(days) < 7 {
            return "\(format("EEEE")) \(part)"
        }
        return far()
    }

    public static func place(_ zone: TimeZone) -> String {
        if ["UTC", "GMT", "Etc/UTC", "Etc/GMT"].contains(zone.identifier) {
            return "UTC"
        }
        let city = zone.identifier.split(separator: "/").last.map(String.init) ?? zone.identifier
        return city.replacingOccurrences(of: "_", with: " ")
    }
}

public extension Clipboard.Clip {
    var time: ClipTime? {
        kind == .text ? ClipTime.parse(preview) : nil
    }
}
