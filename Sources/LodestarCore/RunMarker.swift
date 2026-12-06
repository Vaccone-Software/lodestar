import Foundation
import StoicStore

public enum RunMarker {
    public static func alive(pid: Int32) -> String {
        "\(pid)"
    }

    public static func quitting(pid: Int32) -> String {
        "quit \(pid)"
    }

    public static func pid(in contents: String) -> Int32? {
        let trimmed = contents.trimmingCharacters(in: .whitespacesAndNewlines)
        let last = trimmed.split(separator: " ").last.map(String.init) ?? trimmed
        return Int32(last)
    }

    public static func isQuitting(_ contents: String) -> Bool {
        contents.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("quit ")
    }

    public static func diedUncleanly(contents: String, isAlive: (Int32) -> Bool) -> Bool {
        guard !isQuitting(contents), let pid = pid(in: contents) else { return false }
        return !isAlive(pid)
    }
}

public extension RunMarker {
    static let launchGuardFile = "launch-guard"

    static let stableAfter: Duration = .seconds(30)

    enum Mode: Equatable {
        case normal
        case safe(uncleanLaunches: Int)

        public init(_ verdict: LaunchGuard.Verdict) {
            switch verdict {
            case .normal: self = .normal
            case let .safeMode(unclean): self = .safe(uncleanLaunches: unclean)
            }
        }
    }

    static func launchGuard(in directory: URL, build: String,
                            bootSession: String? = LaunchGuard.currentBootSession) -> LaunchGuard
    {
        LaunchGuard(path: directory.appendingPathComponent(launchGuardFile).path,
                    build: build.replacingOccurrences(of: " ", with: "_"),
                    bootSession: bootSession)
    }
}
