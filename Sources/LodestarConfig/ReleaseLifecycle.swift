import Foundation
import LodestarCore
import Stoic

public enum ReleaseOnThisMac: Lifecycle {
    public static let name = "lodestar.release"
    public static let version = 1

    public enum Principal: Hashable, Sendable, Codable {
        case updater
        case successor(pid: Int32)
        case watchdog
        case importer
        case launch
    }

    public enum State: String, Hashable, Sendable, Codable, CaseIterable {
        case offered, downloading, staged, applying, running, rolledBack, refused
    }

    public enum Event: String, Hashable, Sendable, Codable, CaseIterable {
        case download, verified, failed, incompatible, apply, confirm, rollBack, unchanged, stall, abandon
    }

    public enum Announcement: String, Hashable, Sendable, Codable, CaseIterable {
        case running, rolledBack
    }

    public enum Effect: Hashable, Sendable, Codable {
        case announce(Announcement)
    }

    public static let failedOnce = "this release failed its handover on this Mac once"

    public static func transition(from state: State, on event: Event) -> Self.Step {
        switch (state, event) {
        case (.offered, .download):
            .to(.downloading)
        case (.running, .download):
            .to(.downloading)
        case (.downloading, .verified):
            .to(.staged)
        case (.downloading, .failed), (.downloading, .stall), (.downloading, .abandon):
            .to(.offered)
        case (.downloading, .incompatible):
            .to(.refused)
        case (.staged, .apply):
            .to(.applying)
        case (.staged, .failed), (.staged, .stall), (.staged, .abandon):
            .to(.offered)
        case (.applying, .confirm):
            .to(.running, effects: [.announce(.running)])
        case (.applying, .rollBack), (.running, .rollBack):
            .to(.rolledBack, effects: [.announce(.rolledBack)])
        case (.applying, .unchanged):
            .to(.refused)
        case (.applying, .stall):
            .to(.refused)
        case (.running, .confirm), (.rolledBack, .rollBack):
            .ignore
        case (.rolledBack, .download), (.rolledBack, .confirm), (.rolledBack, .apply),
             (.refused, .download), (.refused, .confirm), (.refused, .apply):
            .refuse(failedOnce)
        default:
            .ignore
        }
    }

    public static func timeout(in state: State) -> Self.Timeout? {
        switch state {
        case .downloading: .after(.seconds(6 * 3600), send: .stall)
        case .staged: .after(.seconds(7 * 24 * 3600), send: .stall)
        case .applying: .after(.seconds(24 * 3600), send: .stall)
        case .offered, .running, .rolledBack, .refused: nil
        }
    }

    public static func isFinal(_ state: State) -> Bool {
        state == .rolledBack || state == .refused
    }

    public static func id(for version: String) -> String? {
        guard var places = Updater.parseVersion(version) else { return nil }
        while places.count > 3, places.last == 0 {
            places.removeLast()
        }
        while places.count < 3 {
            places.append(0)
        }
        return places.map(String.init).joined(separator: ".")
    }
}

public extension ReleaseOnThisMac.State {
    var holdsTheOffer: Bool {
        switch self {
        case .applying, .rolledBack, .refused: true
        case .offered, .downloading, .staged, .running: false
        }
    }
}
