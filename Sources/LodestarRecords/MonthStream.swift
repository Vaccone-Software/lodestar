import Foundation

final class MonthStream {
    private let logs: [EventLog]
    private var manifests: [EventLog.MonthManifest] = []

    init(_ logs: [EventLog]) {
        self.logs = logs
    }

    func months() throws -> [String] {
        manifests = try logs.map { try $0.monthManifest() }
        return Set(manifests.flatMap(\.months)).sorted()
    }

    func visit(_ month: String, kinds: Set<ObservationEvent.Kind>?,
               _ body: (ObservationEvent) -> Void) throws
    {
        var held: [EventLog.MonthLines] = []
        for (log, manifest) in zip(logs, manifests) {
            try held.append(log.monthLines(month, manifest: manifest, kinds: kinds))
        }
        struct Place {
            var t: Date
            var log: Int
            var segment: UInt8
            var position: Int
            var index: Int
        }
        var order: [Place] = []
        order.reserveCapacity(held.reduce(0) { $0 + $1.entries.count })
        for (log, lines) in held.enumerated() {
            for (index, entry) in lines.entries.enumerated() {
                order.append(Place(t: entry.t, log: log, segment: entry.segment, position: entry.lo, index: index))
            }
        }
        order.sort {
            if $0.t != $1.t {
                return $0.t < $1.t
            }
            if $0.log != $1.log {
                return $0.log < $1.log
            }
            if $0.segment != $1.segment {
                return $0.segment < $1.segment
            }
            return $0.position < $1.position
        }
        let decoder = EventLog.makeDecoder()
        for place in order {
            let lines = held[place.log]
            if let event = lines.event(lines.entries[place.index], decoder: decoder) {
                body(event)
            }
        }
    }
}
