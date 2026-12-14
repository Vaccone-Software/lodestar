import Foundation
import LodestarCore
import Stoic
import StoicHTTP

public enum DailyCount {
    public static let path = "/api/count"
    public static let originHeader = ("x-lodestar-count", "1")

    public static let attemptTimeout = Duration.seconds(20)

    public static let maximumDelay: TimeInterval = 2 * 60 * 60

    public static let handWindow: TimeInterval = 5 * 60

    public enum Age: String, CaseIterable, Codable, Equatable, Sendable {
        case firstDay = "0"
        case firstWeek = "1-6"
        case firstMonth = "7-29"
        case firstQuarter = "30-89"
        case later = "90+"

        public init(days: Int) {
            switch days {
            case ..<1: self = .firstDay
            case 1 ... 6: self = .firstWeek
            case 7 ... 29: self = .firstMonth
            case 30 ... 89: self = .firstQuarter
            default: self = .later
            }
        }

        public init(installedAt: Date, now: Date) {
            self.init(days: Int((now.timeIntervalSince(installedAt) / 86400).rounded(.down)))
        }
    }

    public struct Payload: Equatable, Sendable {
        public var channel: Updater.Channel
        public var age: Age
        public var version: String

        public init(channel: Updater.Channel, age: Age, version: String = Lodestar.version) {
            self.channel = channel
            self.age = age
            self.version = version
        }

        public var body: Data {
            let object = ["channel": channel.rawValue, "age": age.rawValue, "version": version]
            return (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
        }

        public var httpRequest: HTTPRequest {
            .post(DailyCount.path, body: [UInt8](body), contentType: "application/json",
                  headers: [DailyCount.originHeader.0: DailyCount.originHeader.1])
        }
    }

    public static func client(transport: any HTTPTransport = URLSessionTransport()) -> HTTPClient {
        var policy = HTTPPolicy.singleAttempt
        policy.attemptTimeout = attemptTimeout
        return HTTPClient(base: Feedback.site, policy: policy, transport: transport, label: "daily-count")
    }

    public enum Outcome: Equatable, Sendable {
        case counted
        case refused
        case later
    }

    public static func classify(_ response: HTTPResponse) -> Outcome {
        response.status == 204 ? .counted : .later
    }

    public static func classify(_ error: any Error) -> Outcome {
        if case HTTPError.status(400, _, _, _, _)? = error as? HTTPError {
            return .refused
        }
        return .later
    }

    public static let retrySchedule: BoundedSchedule =
        Schedule.delays([.seconds(60), .seconds(300), .seconds(1800)]).jittered(.equal)

    public static func eligible(debug: Bool, testRun: Bool, development: Bool, installed: Bool) -> Bool {
        !debug && !testRun && !development && installed
    }

    public static func thisProcessIsEligible(bundle: Bundle = .main) -> Bool {
        #if DEBUG
            let debug = true
        #else
            let debug = false
        #endif
        return eligible(debug: debug, testRun: TestRun.active,
                        development: bundle.object(forInfoDictionaryKey: "LodestarDevelopment") as? Bool == true,
                        installed: Updater.isInstalled(bundlePath: bundle.bundlePath, home: Paths.userHome.path))
    }

    public struct Record: Codable, Equatable, Sendable {
        public var installedAt: Date?
        public var lastSentDay: String?
        public var pending: Pending?

        public init(installedAt: Date? = nil, lastSentDay: String? = nil, pending: Pending? = nil) {
            self.installedAt = installedAt
            self.lastSentDay = lastSentDay
            self.pending = pending
        }

        public func merging(newer: Record) -> Record {
            var out = Record()
            out.installedAt = [installedAt, newer.installedAt].compactMap(\.self).min()
            out.lastSentDay = [lastSentDay, newer.lastSentDay].compactMap(\.self).max()
            let pending = newer.pending ?? pending
            out.pending = pending.flatMap { $0.day == out.lastSentDay ? nil : $0 }
            return out
        }
    }

    public struct Pending: Codable, Equatable, Sendable {
        public var day: String
        public var due: Date

        public init(day: String, due: Date) {
            self.day = day
            self.due = due
        }
    }

    public static func day(of date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    public static func installedAt(evidence: [Date?], now: Date) -> Date {
        let known = evidence.compactMap(\.self).filter { $0 > Date(timeIntervalSince1970: 0) && $0 <= now }
        return known.min() ?? now
    }

    public enum Step: Equatable, Sendable {
        case nothing
        case schedule(Pending)
    }

    public static func use(_ record: Record, now: Date, enabled: Bool, delay: TimeInterval) -> Step {
        guard enabled else { return .nothing }
        let today = day(of: now)
        if record.lastSentDay == today || record.pending?.day == today {
            return .nothing
        }
        let wait = min(max(delay, 0), maximumDelay)
        return .schedule(Pending(day: today, due: now.addingTimeInterval(wait)))
    }

    public static func live(_ pending: Pending?, now: Date) -> Pending? {
        guard let pending, pending.day == day(of: now) else { return nil }
        return pending
    }

    public static func isDue(_ pending: Pending?, now: Date) -> Bool {
        guard let pending = live(pending, now: now) else { return false }
        return now >= pending.due
    }

    public static let welcomeNote =
        "Once a day Lodestar tells its site that this Mac used it, with no ID. Turn it off in Settings."

    public static let settingsTitle = "Daily count"
    public static let settingsDetail =
        "Once a day, tells the Lodestar site that this Mac used Lodestar, with its version, the update channel and how long ago it was installed. No ID and no tracker"
}
