import Foundation

public struct StandCue: Sendable {
    public enum Boundary: String, Sendable {
        case appSwitch
        case draft
        case pause
    }

    public struct Cue: Equatable, Sendable {
        public let minutes: Int
        public let share: Double
        public let via: Boundary
        public let index: Int
    }

    public struct Settings: Equatable, Sendable {
        public var after: TimeInterval = 30 * 60
        public var breakGap: TimeInterval = 120
        public var dwell: TimeInterval = 120
        public var fallback: TimeInterval = 15 * 60
        public var pause: TimeInterval = 15
        public var maximum = 2
        public init() {}
    }

    public let settings: Settings
    public private(set) var stretchStart: Date?
    public private(set) var lastInput: Date?
    public private(set) var given = 0
    public private(set) var lastCueAt: Date?

    public init(settings: Settings = Settings()) {
        self.settings = settings
    }

    @discardableResult
    public mutating func input(at time: Date) -> Bool {
        guard let last = lastInput, stretchStart != nil else {
            lastInput = time
            stretchStart = time
            return false
        }
        guard time > last else { return false }
        lastInput = time
        if time.timeIntervalSince(last) >= settings.breakGap {
            stretchStart = time
            given = 0
            return true
        }
        return false
    }

    public func elapsed(at now: Date) -> TimeInterval {
        guard let start = stretchStart, let last = lastInput,
              now.timeIntervalSince(last) < settings.breakGap else { return 0 }
        return now.timeIntervalSince(start)
    }

    public func dueAt() -> Date? {
        guard given < settings.maximum, let start = stretchStart else { return nil }
        return start.addingTimeInterval(settings.after * Double(given + 1))
    }

    public mutating func boundary(_ kind: Boundary, at now: Date) -> Cue? {
        guard let due = dueAt(), now >= due, elapsed(at: now) > 0 else { return nil }
        return give(via: kind, at: now)
    }

    public func isDueForFallback(at now: Date) -> Bool {
        guard let due = dueAt(), elapsed(at: now) > 0,
              now.timeIntervalSince(due) >= settings.fallback,
              let last = lastInput, now.timeIntervalSince(last) >= settings.pause else { return false }
        return true
    }

    public mutating func check(at now: Date) -> Cue? {
        guard isDueForFallback(at: now) else { return nil }
        return give(via: .pause, at: now)
    }

    private mutating func give(via kind: Boundary, at now: Date) -> Cue {
        given += 1
        lastCueAt = now
        let minutes = Int((settings.after * Double(given) / 60).rounded())
        return Cue(minutes: minutes, share: min(1, Double(given) / Double(settings.maximum)),
                   via: kind, index: given)
    }

    public static func sentence(minutes: Int) -> String {
        "\(spelled(minutes).prefix(1).uppercased())\(spelled(minutes).dropFirst()) minutes without a break"
    }

    public static let instruction = "Walk for two minutes"

    static func spelled(_ minutes: Int) -> String {
        let names = [15: "fifteen", 20: "twenty", 25: "twenty five", 30: "thirty", 40: "forty", 45: "forty five",
                     50: "fifty", 60: "sixty", 80: "eighty", 90: "ninety", 100: "one hundred", 120: "one hundred twenty"]
        return names[minutes] ?? String(minutes)
    }
}
