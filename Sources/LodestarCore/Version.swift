import Foundation

public enum Lodestar {
    public static let version = "0.61.0"

    public static let repository = "https://github.com/Vaccone-Software/lodestar"

    public static let teamID = "2PZMN57974"

    /// A constant: Bundle.main.bundleIdentifier is nil outside a .app, and a != nil comparison then passes.
    public static let bundleID = "com.vaccone.lodestar"

    public static let stateVersion = 1

    /// Window ids restart each login session; boot time also matches a self-update successor, which keeps the parks.
    public static let bootSession: String = {
        var boot = timeval()
        var size = MemoryLayout<timeval>.size
        guard sysctlbyname("kern.boottime", &boot, &size, nil, 0) == 0 else {
            return "unknown"
        }
        return "\(boot.tv_sec)"
    }()

    /// Compared with slack: NTP clock steps nudge kern.boottime by seconds within one session.
    public static func isCurrentBootSession(_ recorded: String?) -> Bool {
        guard let recorded, recorded != "unknown", bootSession != "unknown" else { return false }
        guard let then = Double(recorded), let now = Double(bootSession) else {
            return recorded == bootSession
        }
        return abs(now - then) < 120
    }
}

public enum StateMigrations {
    static let steps: [Int: @Sendable (inout [String: Any]) -> Void] = [:]

    public static func lift(_ data: Data) -> Data {
        lift(data, through: steps, to: Lodestar.stateVersion)
    }

    static func lift(_ data: Data, through steps: [Int: (inout [String: Any]) -> Void],
                     to target: Int) -> Data
    {
        guard var object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return data
        }
        var version = object["version"] as? Int ?? 0
        guard version < target else { return data }
        while version < target {
            steps[version]?(&object)
            version += 1
        }
        object["version"] = target
        return (try? JSONSerialization.data(withJSONObject: object)) ?? data
    }
}
