import Foundation
import Stoic

public struct StoicLog: Instrumentation {
    private let infoPrefixes: [String]

    public init(alsoInfoFor infoPrefixes: [String] = []) {
        self.infoPrefixes = infoPrefixes
    }

    public func isEnabled(_ level: Event.Level) -> Bool {
        level >= .warning || (level >= .info && !infoPrefixes.isEmpty)
    }

    public func record(_ event: Event) {
        guard isEnabled(event.level) else { return }
        if event.level < .warning {
            let name = "\(event.name)"
            guard event.level == .info, infoPrefixes.contains(where: { name.hasPrefix($0) }) else { return }
        }
        let line = Self.format(event)
        if event.level >= .error {
            Log.error(line.event, fields: line.fields)
        } else if event.level >= .warning {
            Log.warning(line.event, fields: line.fields)
        } else {
            Log.info(line.event, fields: line.fields)
        }
    }

    static func format(_ event: Event) -> (event: String, fields: [(key: String, value: Any)]) {
        var fields: [(key: String, value: Any)] = []
        if let label = event.label {
            fields.append(("label", label))
        }
        for field in event.fields {
            fields.append((field.key, field.privacy == .private ? "<private>" : field.value))
        }
        return ("stoic.\(event.name)", fields)
    }
}
