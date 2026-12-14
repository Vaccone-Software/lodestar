import CryptoKit
import Foundation
import LodestarCore
import StoicSealed
import StoicStore
import Synchronization

enum Digest {
    static func sha256(_ bytes: [UInt8]) -> [UInt8] {
        Array(SHA256.hash(data: bytes))
    }
}

public enum SealedFailures {
    public struct Tally: Sendable, Equatable {
        public var tampered = 0
        public var unknownKey = 0
        public var other = 0
        public var files = 0
        public var total: Int {
            tampered + unknownKey + other + files
        }
    }

    private struct State {
        var tally = Tally()
        var logged: Set<String> = []
    }

    private static let state = Mutex(State())

    public static var tally: Tally {
        state.withLock { $0.tally }
    }

    public static func reset() {
        state.withLock { $0 = State() }
    }

    package static func note(_ failures: [SealedJournal.Replay.Failure], file: String) {
        guard !failures.isEmpty else { return }
        var tampered = 0, unknown = 0, other = 0
        for failure in failures {
            switch failure.error {
            case .tampered: tampered += 1
            case .unknownKey: unknown += 1
            default: other += 1
            }
        }
        let first = state.withLock { state -> Bool in
            state.tally.tampered += tampered
            state.tally.unknownKey += unknown
            state.tally.other += other
            return state.logged.insert(file + "#values").inserted
        }
        if first {
            Log.error("sealed: \(failures.count) values in \(file) did not open and were left as they are",
                      ["tampered": tampered, "unknownKey": unknown, "other": other])
        }
    }

    package static func note(file path: String, why: String) {
        let first = state.withLock { state -> Bool in
            state.tally.files += 1
            return state.logged.insert(path + "#file").inserted
        }
        if first {
            Log.error("sealed: \(path) could not be read (\(why)) and was left as it is")
        }
    }
}

/// Readers use readOnlyReplay, never open: open repairs the tail and would cut another process's append in flight.
package enum SealedRead {
    package enum Outcome {
        case absent
        case unavailable
        case opened(SealedJournal.Replay)
        case failed(String)
    }

    package static func replay(
        at path: String, context: SealContext, ring: Vault.Ring?, fileSystem: any FileSystem,
        options: Journal.Options,
    ) -> Outcome {
        guard (try? fileSystem.exists(path)) == true else { return .absent }
        guard let keyring = ring?.existing() else { return .unavailable }
        func look() -> Result<SealedJournal.Replay, SealedStoreError> {
            do {
                return try .success(SealedJournal.readOnlyReplay(
                    at: path, context: context, keyring: keyring, fileSystem: fileSystem, options: options,
                ))
            } catch {
                return .failure(error)
            }
        }
        var seen = look()
        if case let .success(replay) = seen, replay.failures.contains(where: {
            if case .unknownKey = $0.error {
                true
            } else {
                false
            }
        }) {
            if (try? keyring.reload()) != nil {
                seen = look()
            }
        }
        switch seen {
        case let .success(replay):
            SealedFailures.note(replay.failures, file: SealedPath.name(of: path))
            return .opened(replay)
        case let .failure(error):
            SealedFailures.note(file: SealedPath.name(of: path), why: "\(error)")
            return .failed("\(error)")
        }
    }
}
