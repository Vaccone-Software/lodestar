import Foundation
import LodestarCore
import StoicStore

// stoic:allow(unchecked-sendable): every method is called on one serial queue (`stashQueue` in main.swift: the draft's write and clear, the history's reseal, the key's return and the launch recovery all run inside `stashQueue.async`), so the mutable fields are never touched from two threads
public final class DraftStash: @unchecked Sendable {
    public static let name = "draft-in-flight"

    private let file: SealedValueFile
    private let allowed: @Sendable () -> Bool
    private let handOver: @Sendable (String) -> Void
    private var last: String?
    private var stranded = false
    private var saidStranded = false

    public init(directory: URL, ring: Vault.Ring, fileSystem: any FileSystem = OwnerOnly.fileSystem,
                allowed: @escaping @Sendable () -> Bool, handOver: @escaping @Sendable (String) -> Void = { _ in })
    {
        file = SealedValueFile(url: directory.appendingPathComponent(Self.name), name: Self.name, ring: ring, fileSystem: fileSystem)
        self.allowed = allowed
        self.handOver = handOver
    }

    public var url: URL {
        file.url
    }

    public func write(_ text: String) {
        last = text
        if stranded {
            retryStranded()
            if stranded {
                if !saidStranded {
                    saidStranded = true
                    Log.warning("draft: words from a crashed run are still sealed, so this draft is not stashed until they can be read")
                }
                return
            }
        }
        guard allowed() else { return }
        if case let .failed(why) = file.write(Array(text.utf8)) {
            Log.warning("draft: the in-flight stash could not be written (\(why))")
        } else {
            Paths.excludeFromBackup(file.url)
        }
    }

    public func reseal() {
        if stranded {
            retryStranded()
        }
        guard !stranded, let last, !last.isEmpty else { return }
        write(last)
    }

    public func clear() {
        last = nil
        guard !stranded else { return }
        Log.attemptUnlessAbsent("draft stash: could not remove the stash after a clean close") {
            try file.fileSystem.remove(file.url.path)
        }
    }

    public func keyMayHaveReturned() {
        guard stranded else { return }
        retryStranded()
    }

    private func retryStranded() {
        switch file.read() {
        case .unavailable:
            return
        case .absent, .unreadable:
            break
        case let .value(bytes, _):
            if let text = String(bytes: bytes, encoding: .utf8), !text.isEmpty {
                handOver(text)
            }
        }
        stranded = false
        saidStranded = false
        Log.attemptUnlessAbsent("draft stash: could not remove the stash after handing its words over") {
            try file.fileSystem.remove(file.url.path)
        }
    }

    public enum Recovered: Equatable {
        case text(String)
        case none
        case unavailable
        case unreadable
    }

    public func recover() -> Recovered {
        let found = read()
        stranded = found == .unavailable
        return found
    }

    private func read() -> Recovered {
        switch file.read() {
        case .absent: return .none
        case .unavailable: return .unavailable
        case .unreadable: return .unreadable
        case let .value(bytes, _):
            guard let text = String(bytes: bytes, encoding: .utf8), !text.isEmpty else { return .none }
            return .text(text)
        }
    }
}
