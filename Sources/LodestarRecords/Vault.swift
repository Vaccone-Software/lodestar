import Foundation
import LodestarCore
import Stoic
import StoicApple
import StoicSealed
import StoicSealedKeychain
import StoicStore
import StoicTime
import Synchronization

/// Login keychain, not data-protection: a Developer ID app without an application identifier gets missingEntitlement.
public final class Vault: Sendable {
    public enum RingName: String, CaseIterable, Sendable {
        case health
        case logbook
        case clipboard
        case state

        public var custodyName: String {
            "lodestar.ring.\(rawValue)"
        }
    }

    public static let keychainService = "com.vaccone.lodestar"

    public let directory: URL
    public let fileSystem: any FileSystem
    private let rings: [RingName: Ring]

    public init(custody: any KeyCustody, directory: URL, fileSystem: any FileSystem = OwnerOnly.fileSystem) {
        self.directory = directory
        self.fileSystem = fileSystem
        var made: [RingName: Ring] = [:]
        for name in RingName.allCases {
            made[name] = Ring(name: name, custody: custody, directory: directory.path, fileSystem: fileSystem)
        }
        rings = made
    }

    public static func system(directory: URL = Paths.data) throws -> Vault {
        guard !TestRun.active else { throw VaultError.realKeychainUnderTest }
        let secrets = KeychainSecretStore(loginKeychainService: keychainService)
        return Vault(custody: SecretStoreCustody(TestGuardedSecrets(secrets)), directory: directory)
    }

    public func ring(_ name: RingName) -> Ring {
        rings[name]!
    }

    public struct Erasure: Sendable, Equatable {
        public let ring: RingName
        public let failure: String?

        public var erased: Bool {
            failure == nil
        }
    }

    public func eraseAllKeys() -> [Erasure] {
        RingName.allCases.map { Erasure(ring: $0, failure: ring($0).erase()) }
    }

    @discardableResult
    public func retry(_ names: [RingName]) -> Bool {
        names.map { ring($0).retry() }.contains(true)
    }

    public func settle() {
        for name in RingName.allCases where name != .clipboard {
            ring(name).settle()
        }
    }

    public final class Ring: Sendable {
        public enum Availability: Sendable, Equatable {
            case unopened
            case ready
            case paused(Pause)
            case keyLost
        }

        public enum Pause: Sendable, Equatable {
            case custody(CustodyError)
            case unusableRing(String)

            public var retryable: Bool {
                switch self {
                case let .custody(error): error.retryDecision == .retry
                case .unusableRing: false
                }
            }

            public var words: String {
                switch self {
                case .custody(.unavailable(.locked)): "the login keychain is locked"
                case .custody(.unavailable(.accessDenied)): "the login keychain refused access"
                case .custody(.unavailable(.userCancelled)): "the keychain prompt was cancelled"
                case .custody(.unavailable(.interactionNotAllowed)): "the keychain cannot ask right now"
                case .custody(.unavailable(.serviceUnavailable)): "the keychain did not answer"
                case let .custody(other): "the keychain failed (\(other))"
                case let .unusableRing(why): why
                }
            }
        }

        public let name: RingName
        private let custody: any KeyCustody
        private let directory: String
        private let fileSystem: any FileSystem

        private struct State {
            var availability = Availability.unopened
            var keyring: Keyring?
            var movedAside: String?
            var loggedPause = false
        }

        private let state = Mutex(State())
        private let opening = Mutex<Void>(())

        fileprivate init(name: RingName, custody: any KeyCustody, directory: String, fileSystem: any FileSystem) {
            self.name = name
            self.custody = custody
            self.directory = directory
            self.fileSystem = fileSystem
        }

        public var availability: Availability {
            state.withLock { $0.availability }
        }

        public var movedAside: String? {
            state.withLock { $0.movedAside }
        }

        public func keyring() -> Keyring? {
            open(.write)
        }

        public func existing() -> Keyring? {
            open(.read)
        }

        public func settle() {
            _ = open(.settle)
        }

        public var held: Keyring? {
            state.withLock { $0.keyring }
        }

        private enum Mode { case read, settle, write }

        private func open(_ mode: Mode) -> Keyring? {
            if let held {
                return held
            }
            return opening.withLock { _ -> Keyring? in
                switch availability {
                case .ready: return held
                case .paused, .keyLost: return nil
                case .unopened: break
                }
                do throws(KeyringError) {
                    let opened = try Keyring.open(name: name.custodyName, custody: custody, ifMissing: .fail)
                    become(.ready, keyring: opened.keyring)
                    return opened.keyring
                } catch {
                    switch error {
                    case .missing:
                        guard mode != .read else { return nil }
                        return missing(creatingIfEmpty: mode == .write)
                    case let .custody(reason):
                        pause(.custody(reason))
                    case .corrupt:
                        pause(.unusableRing("the \(name.rawValue) key ring in the keychain is damaged and was left as it is"))
                    case .unsupportedVersion:
                        pause(.unusableRing("the \(name.rawValue) key ring in the keychain is from a newer Lodestar and was left as it is"))
                    default:
                        pause(.unusableRing("the \(name.rawValue) key ring could not be opened (\(error))"))
                    }
                    return nil
                }
            }
        }

        private func missing(creatingIfEmpty: Bool) -> Keyring? {
            let sealed = RecordFiles.sealed(of: name, in: directory, fileSystem: fileSystem)
            if sealed.isEmpty {
                return creatingIfEmpty ? created() : nil
            }
            switch name {
            case .health, .clipboard:
                become(.keyLost, keyring: nil)
                Log.error("vault: the \(name.rawValue) key is gone and \(sealed.count) sealed files need it — paused, nothing deleted",
                          ["ring": name.rawValue, "files": sealed.count])
                return nil
            case .logbook, .state:
                let folder = "\(name.rawValue)-unreadable"
                let moved = RecordFiles.moveAside(sealed, in: directory, folder: folder, fileSystem: fileSystem)
                state.withLock { $0.movedAside = moved }
                Log.error("vault: the \(name.rawValue) key is gone — \(sealed.count) sealed files moved aside, starting a new \(name == .state ? "state" : "logbook")",
                          ["ring": name.rawValue, "files": sealed.count, "folder": moved ?? "(could not move)"])
                guard moved != nil else {
                    become(.keyLost, keyring: nil)
                    return nil
                }
                return created()
            }
        }

        private func created() -> Keyring? {
            do throws(KeyringError) {
                let opened = try Keyring.open(name: name.custodyName, custody: custody, ifMissing: .create)
                become(.ready, keyring: opened.keyring)
                return opened.keyring
            } catch {
                if case let .custody(reason) = error {
                    pause(.custody(reason))
                } else {
                    pause(.unusableRing("a \(name.rawValue) key ring could not be made (\(error))"))
                }
                return nil
            }
        }

        private func become(_ availability: Availability, keyring: Keyring?) {
            state.withLock {
                $0.availability = availability
                $0.keyring = keyring
            }
        }

        private func pause(_ reason: Pause) {
            let first = state.withLock { state -> Bool in
                state.availability = .paused(reason)
                state.keyring = nil
                defer { state.loggedPause = true }
                return !state.loggedPause
            }
            if first {
                Log.error("vault: the \(name.rawValue) record is paused for this launch — \(reason.words); nothing is read, written or deleted",
                          ["ring": name.rawValue])
            }
        }

        @discardableResult
        public func retry() -> Bool {
            state.withLock { state in
                guard case let .paused(reason) = state.availability, reason.retryable else { return false }
                state.availability = .unopened
                state.loggedPause = false
                return true
            }
        }

        @discardableResult
        public func destroy() -> Bool {
            opening.withLock { _ -> Bool in
                let ring = held
                state.withLock { $0 = State(availability: .unopened, keyring: nil, movedAside: nil, loggedPause: false) }
                if let ring {
                    do throws(KeyringError) {
                        try ring.destroy()
                        return true
                    } catch {
                        Log.warning("vault: the \(name.rawValue) key could not be destroyed (\(error)) — left in the keychain",
                                    ["ring": name.rawValue])
                        return false
                    }
                }
                do throws(KeyringError) {
                    let opened = try Keyring.open(name: name.custodyName, custody: custody, ifMissing: .fail)
                    try opened.keyring.destroy()
                    return true
                } catch {
                    if case .missing = error {
                        return true
                    }
                    Log.warning("vault: the \(name.rawValue) key could not be destroyed (\(error)) — left in the keychain",
                                ["ring": name.rawValue])
                    return false
                }
            }
        }

        func erase() -> String? {
            opening.withLock { _ -> String? in
                do throws(CustodyError) {
                    try custody.delete(name: name.custodyName)
                } catch {
                    Log.warning("vault: the \(name.rawValue) key could not be deleted (\(error)) — left in the keychain",
                                ["ring": name.rawValue])
                    return "\(Pause.custody(error).words)"
                }
                state.withLock { $0 = State(availability: .unopened, keyring: nil, movedAside: nil, loggedPause: false) }
                return nil
            }
        }

        @discardableResult
        public func startNewRecord(now: Date = Moment.now.date) -> String? {
            opening.withLock { _ -> String? in
                guard case .keyLost = availability else { return nil }
                let sealed = RecordFiles.sealed(of: name, in: directory, fileSystem: fileSystem)
                guard let folder = RecordFiles.moveAside(sealed, in: directory, folder: "\(name.rawValue)-unreadable",
                                                         fileSystem: fileSystem, now: now)
                else {
                    Log.error("vault: could not move the unreadable \(name.rawValue) files aside — nothing changed",
                              ["ring": name.rawValue])
                    return nil
                }
                state.withLock { $0 = State(availability: .unopened, keyring: nil, movedAside: nil, loggedPause: false) }
                Log.info("vault: a new \(name.rawValue) record was started; the unreadable files are in \(folder)",
                         ["ring": name.rawValue, "files": sealed.count])
                return folder
            }
        }
    }
}

public enum VaultError: Error, Sendable, CustomStringConvertible {
    case realKeychainUnderTest

    public var description: String {
        switch self {
        case .realKeychainUnderTest:
            "a test run may not use the real keychain: build the Vault with InMemoryKeyCustody"
        }
    }
}

struct TestGuardedSecrets: SecretStore {
    let secrets: any SecretStore

    init(_ secrets: any SecretStore) {
        self.secrets = secrets
    }

    func get(_ key: String) throws(SecretStoreError) -> Data? {
        try refuseUnderTests()
        return try secrets.get(key)
    }

    func set(_ value: Data, for key: String) throws(SecretStoreError) {
        try refuseUnderTests()
        try secrets.set(value, for: key)
    }

    func delete(_ key: String) throws(SecretStoreError) {
        try refuseUnderTests()
        try secrets.delete(key)
    }

    private func refuseUnderTests() throws(SecretStoreError) {
        if TestRun.active {
            throw .authenticationFailed
        }
    }
}
