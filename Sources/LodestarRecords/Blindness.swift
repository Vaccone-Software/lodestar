import Foundation
import LodestarCore
import Stoic
import StoicStore
import StoicTime

public enum BlindKind: String, Codable, CaseIterable, Sendable {
    case secureInput
    case tapOff
    case untrusted
    case healthOff
    case notRunning
    case asleep
    case keyUnavailable

    public var words: String {
        switch self {
        case .secureInput: "secure input"
        case .tapOff: "tap off"
        case .untrusted: "no accessibility"
        case .healthOff: "health off"
        case .notRunning: "not running"
        case .asleep: "asleep"
        case .keyUnavailable: "key unavailable"
        }
    }
}

public struct BlindSpan: Codable, Equatable, Sendable {
    // A String, not BlindKind, so an older build still reads a kind a newer build added.
    public var kind: String
    public var end: Date
    public var startBound: Bool?
    public var endBound: Bool?
    public var resolution: Double?

    public init(kind: BlindKind, end: Date, startBound: Bool? = nil, endBound: Bool? = nil,
                resolution: Double? = nil)
    {
        self.kind = kind.rawValue
        self.end = end
        self.startBound = startBound
        self.endBound = endBound
        self.resolution = resolution
    }

    public var blindKind: BlindKind? {
        BlindKind(rawValue: kind)
    }

    public static func event(_ kind: BlindKind, from start: Date, to end: Date, startBound: Bool = false,
                             endBound: Bool = false, resolution: Double? = nil) -> ObservationEvent
    {
        var event = ObservationEvent(t: start, kind: .blind)
        event.blind = BlindSpan(kind: kind, end: max(start, end), startBound: startBound ? true : nil,
                                endBound: endBound ? true : nil, resolution: resolution)
        return event
    }
}

public struct BlindLedger: Codable, Equatable {
    public struct Open: Codable, Equatable {
        public var start: Date
        public var startBound: Bool
        public var resolution: Double?
    }

    public struct Stop: Codable, Equatable {
        public var at: Date
        public var kind: String
    }

    public private(set) var open: [String: Open] = [:]
    public private(set) var lastSeen: Date?
    public private(set) var stopped: Stop?

    public init() {}

    @discardableResult
    public mutating func begin(_ kind: BlindKind, at start: Date, startBound: Bool = false,
                               resolution: Double? = nil) -> Bool
    {
        guard open[kind.rawValue] == nil else { return false }
        open[kind.rawValue] = Open(start: start, startBound: startBound, resolution: resolution)
        return true
    }

    public mutating func end(_ kind: BlindKind, at end: Date) -> ObservationEvent? {
        guard let span = open.removeValue(forKey: kind.rawValue) else { return nil }
        return BlindSpan.event(kind, from: span.start, to: end, startBound: span.startBound,
                               resolution: span.resolution)
    }

    public func isOpen(_ kind: BlindKind) -> Bool {
        open[kind.rawValue] != nil
    }

    public mutating func heartbeat(at now: Date) {
        lastSeen = now
    }

    public mutating func stop(_ kind: BlindKind, at now: Date) {
        stopped = Stop(at: now, kind: kind.rawValue)
        lastSeen = now
    }

    public mutating func start(at now: Date) -> [ObservationEvent] {
        var events: [ObservationEvent] = []
        if let stop = stopped {
            for (raw, span) in open.sorted(by: { $0.key < $1.key }) {
                guard let kind = BlindKind(rawValue: raw) else { continue }
                events.append(BlindSpan.event(kind, from: span.start, to: max(span.start, stop.at),
                                              startBound: span.startBound, resolution: span.resolution))
            }
            let kind = BlindKind(rawValue: stop.kind) ?? .notRunning
            if now > stop.at {
                events.append(BlindSpan.event(kind, from: stop.at, to: now))
            }
        } else if let seen = lastSeen {
            for (raw, span) in open.sorted(by: { $0.key < $1.key }) {
                guard let kind = BlindKind(rawValue: raw) else { continue }
                events.append(BlindSpan.event(kind, from: span.start, to: max(span.start, seen),
                                              startBound: span.startBound, endBound: true,
                                              resolution: span.resolution))
            }
            if now > seen {
                events.append(BlindSpan.event(.notRunning, from: seen, to: now, startBound: true))
            }
        }
        open = [:]
        stopped = nil
        lastSeen = now
        return events
    }
}

public enum BlindSummary {
    public struct Row: Equatable {
        public let kind: String
        public let spans: Int
        public let seconds: Double
    }

    public static func rows(events: [ObservationEvent], days: Int, now: Date = Moment.now.date) -> [Row] {
        rows(events: events, from: now.addingTimeInterval(-Double(days) * 86400), to: now)
    }

    public static func rows(events: [ObservationEvent], from: Date, to: Date) -> [Row] {
        var spans: [String: Int] = [:]
        var seconds: [String: Double] = [:]
        for event in events where event.kind == .blind {
            guard let span = event.blind else { continue }
            let inside = min(span.end, to).timeIntervalSince(max(event.t, from))
            guard inside > 0 || (event.t >= from && event.t < to) else { continue }
            spans[span.kind, default: 0] += 1
            seconds[span.kind, default: 0] += max(0, inside)
        }
        return spans.keys.map { Row(kind: $0, spans: spans[$0] ?? 0, seconds: seconds[$0] ?? 0) }
            .sorted { $0.seconds != $1.seconds ? $0.seconds > $1.seconds : $0.kind < $1.kind }
    }

    public static func duration(_ seconds: Double) -> String {
        let minutes = Int((seconds / 60).rounded())
        if minutes < 1 {
            return "under a minute"
        }
        if minutes < 60 {
            return "\(minutes)m"
        }
        return String(format: "%dh %02dm", minutes / 60, minutes % 60)
    }

    public static func line(_ rows: [Row]) -> String? {
        guard !rows.isEmpty else { return nil }
        let total = rows.reduce(0) { $0 + $1.seconds }
        let parts = rows.map { row in
            let name = BlindKind(rawValue: row.kind)?.words ?? row.kind
            return "\(name) \(duration(row.seconds)) (\(row.spans))"
        }
        return "\(duration(total)) unseen · " + parts.joined(separator: " · ")
    }
}

public struct BlindLedgerFile: Sendable {
    public let file: SealedValueFile

    public init(url: URL, ring: Vault.Ring, fileSystem: any FileSystem = OwnerOnly.fileSystem) {
        file = SealedValueFile(url: url, ring: ring, fileSystem: fileSystem, durability: .standard)
    }

    public enum Loaded {
        case ledger(BlindLedger)
        case unavailable
    }

    public func load() -> Loaded {
        switch file.read() {
        case .absent:
            return .ledger(BlindLedger())
        case let .value(data, _):
            return .ledger((try? JSONDecoder().decode(BlindLedger.self, from: Data(data))) ?? BlindLedger())
        case .unavailable:
            return .unavailable
        case let .unreadable(why):
            let aside = Quarantine.setAside(file.url)
            Log.error("health: blind.json did not open (\(why)) — set aside at \(aside.lastPathComponent), starting a new ledger")
            return .ledger(BlindLedger())
        }
    }

    @discardableResult
    public func save(_ ledger: BlindLedger) -> Bool {
        guard let data = try? JSONEncoder().encode(ledger) else { return false }
        return file.write([UInt8](data)) == .written
    }
}
