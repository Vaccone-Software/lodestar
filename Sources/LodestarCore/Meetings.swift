import CryptoKit
import Foundation

public enum Meetings {
    public enum Provider: String, CaseIterable {
        case zoom, meet, teams, webex, facetime

        var patterns: [String] {
            switch self {
            case .zoom:
                [#"https://(?:[\w-]+\.)?(?:zoom\.us|zoomgov\.com)/(?:j|s|w|my)/[\w?=&.\-]+"#]
            case .meet:
                [#"https://meet\.google\.com/(?:lookup/[\w\-]+|[a-z]{3}-[a-z]{4}-[a-z]{3})[\w?=&.\-]*"#]
            case .teams:
                [#"https://teams\.(?:microsoft|live)\.com/(?:l/meetup-join|meet)/[\w?=&.%\-/]+"#]
            case .webex:
                [#"https://(?:[\w-]+\.)?webex\.com/(?:meet|join|wbxmjs)/[\w?=&.\-/]+"#,
                 #"https://(?:[\w-]+\.)?webex\.com/(?:[\w.\-]+/)+j\.php\?[\w=&.%\-]+"#]
            case .facetime:
                [#"https://facetime\.apple\.com/join[\w?=&.#\-/]*"#]
            }
        }
    }

    public static let meetingHostSuffixes = [
        "meet.google.com", "zoom.us", "zoomgov.com", "teams.microsoft.com",
        "teams.live.com", "webex.com", "facetime.apple.com",
    ]

    public static func isMeetingHost(_ host: String) -> Bool {
        let lowered = host.lowercased()
        return meetingHostSuffixes.contains { lowered == $0 || lowered.hasSuffix("." + $0) }
    }

    public static let meetingApps: Set<String> = [
        "zoom.us", "microsoft teams", "webex", "cisco webex meetings", "facetime",
    ]

    public struct Link: Equatable {
        public let provider: Provider
        public let url: String

        public init(provider: Provider, url: String) {
            self.provider = provider
            self.url = url
        }
    }

    public static func sniff(url: String?, location: String?, notes: String?) -> Link? {
        for field in [url, location, notes] {
            guard let field, !field.isEmpty else { continue }
            var earliest: (at: String.Index, link: Link)?
            for provider in Provider.allCases {
                for pattern in provider.patterns {
                    guard let range = field.range(of: pattern, options: .regularExpression)
                    else { continue }
                    if earliest == nil || range.lowerBound < earliest!.at {
                        earliest = (range.lowerBound,
                                    Link(provider: provider, url: withoutFullStop(field[range])))
                    }
                }
            }
            if let earliest {
                return earliest.link
            }
        }
        return nil
    }

    private static func withoutFullStop(_ match: Substring) -> String {
        var url = match
        while url.last == "." {
            url.removeLast()
        }
        return String(url)
    }

    public struct NativeJoin: Equatable {
        public let url: String
        public let bundleIDs: [String]
    }

    public static func nativeJoin(for link: Link) -> NativeJoin? {
        switch link.provider {
        case .zoom:
            guard let components = URLComponents(string: link.url),
                  let host = components.host,
                  host == "zoom.us" || host.hasSuffix(".zoom.us") else { return nil }
            let parts = components.path.split(separator: "/").map(String.init)
            guard parts.count >= 2, ["j", "w", "s"].contains(parts[0]) else { return nil }
            var query = "confno=\(parts[1])"
            if let pwd = components.percentEncodedQueryItems?
                .first(where: { $0.name == "pwd" })?.value
            {
                query += "&pwd=\(pwd)"
            }
            return NativeJoin(url: "zoommtg://\(host)/join?\(query)",
                              bundleIDs: ["us.zoom.xos"])
        case .teams:
            guard link.url.contains("/l/meetup-join/") else { return nil }
            let stripped = link.url.replacingOccurrences(of: "https://", with: "")
            return NativeJoin(url: "msteams://\(stripped)",
                              bundleIDs: ["com.microsoft.teams2", "com.microsoft.teams"])
        case .meet, .webex, .facetime:
            return nil
        }
    }

    public enum Decider: Equatable {
        case calendar(String)
        case route
        case inherited
    }

    public static func mappedProfile(calendar: String?, account: String?,
                                     mappings: [String: String]) -> (profile: String, decider: Decider)?
    {
        let lowered = Dictionary(mappings.map { ($0.key.lowercased(), $0.value) },
                                 uniquingKeysWith: { first, _ in first })
        for name in [calendar, account] {
            guard let name, let profile = lowered[name.lowercased()] else { continue }
            return (profile, .calendar(name))
        }
        return nil
    }

    public struct Occurrence: Equatable {
        public let key: String
        public let eventID: String
        public let title: String
        public let start: Date
        public let end: Date
        public let link: Link
        public let calendar: String?
        public let account: String?
        public let people: Int?

        public init(eventID: String, title: String, start: Date, end: Date,
                    link: Link, calendar: String?, account: String?, people: Int? = nil)
        {
            key = "\(Meetings.identity(of: link))@\(Int(start.timeIntervalSinceReferenceDate))"
            self.eventID = eventID
            self.title = title
            self.start = start
            self.end = end
            self.link = link
            self.calendar = calendar
            self.account = account
            self.people = people
        }
    }

    public enum Phase: Equatable {
        case upcoming(minutes: Int)
        case soon(seconds: Int)
        case now
        case inProgress(minutes: Int)
    }

    public struct Candidate: Equatable {
        public let occurrence: Occurrence
        public let phase: Phase
        public init(occurrence: Occurrence, phase: Phase) {
            self.occurrence = occurrence
            self.phase = phase
        }
    }

    public static let leadMinutes = 5

    public static func candidate(occurrences: [Occurrence], now: Date,
                                 leadMinutes: Int, spent: Set<String>) -> Candidate?
    {
        let lead = TimeInterval(leadMinutes * 60)
        let live = occurrences.filter { occurrence in
            !spent.contains(occurrence.key)
                && now >= occurrence.start.addingTimeInterval(-lead)
                && now < occurrence.end
        }
        guard let soonest = live.min(by: { $0.start < $1.start }) else { return nil }
        let untilStart = soonest.start.timeIntervalSince(now)
        return Candidate(occurrence: soonest, phase: phase(untilStart: untilStart))
    }

    public static func phase(untilStart: TimeInterval) -> Phase {
        if untilStart > 60 {
            .upcoming(minutes: Int(untilStart / 60))
        } else if untilStart > 0 {
            .soon(seconds: max(1, Int(untilStart.rounded(.up))))
        } else if untilStart > -90 {
            .now
        } else {
            .inProgress(minutes: max(1, Int(-untilStart / 60)))
        }
    }

    public static func inProgress(occurrences: [Occurrence], now: Date) -> Bool {
        occurrences.contains { now >= $0.start && now < $0.end }
    }

    static func identity(of link: Link) -> String {
        var place = link.url
        if let components = URLComponents(string: link.url) {
            let host = (components.host ?? "").lowercased()
            let parts = components.path.split(separator: "/").map(String.init)
            if link.provider == .zoom, parts.count >= 2, ["j", "s", "w"].contains(parts[0]) {
                place = "zoom/" + parts[1]
            } else {
                place = host + "/" + parts.joined(separator: "/") + (components.fragment.map { "#" + $0 } ?? "")
                if let id = components.queryItems?.first(where: { $0.name.lowercased() == "mtid" })?.value {
                    place += "?" + id
                }
            }
        }
        return SHA256.hash(data: Data(place.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    public static func prune(spent: Set<String>, keeping occurrences: [Occurrence]) -> Set<String> {
        let alive = Set(occurrences.map(\.key))
        return spent.intersection(alive)
    }
}
