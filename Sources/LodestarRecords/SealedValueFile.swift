import Foundation
import LodestarCore
import StoicSealed
import StoicStore

public struct SealedValueFile: Sendable {
    public static let purpose = "lodestar.file"

    public let url: URL
    public let name: String
    public let ring: Vault.Ring
    public let fileSystem: any FileSystem
    public let durability: AtomicFile.Options.Durability

    public init(url: URL, name: String? = nil, ring: Vault.Ring,
                fileSystem: any FileSystem = OwnerOnly.fileSystem,
                durability: AtomicFile.Options.Durability = .full)
    {
        self.url = url
        self.name = name ?? url.lastPathComponent
        self.ring = ring
        self.fileSystem = fileSystem
        self.durability = durability
    }

    private var context: SealContext {
        SealContext(Self.purpose, name)
    }

    public enum Contents: Equatable {
        case absent
        case value([UInt8], sealed: Bool)
        case unavailable
        case unreadable(String)

        public var bytes: [UInt8]? {
            if case let .value(bytes, _) = self {
                bytes
            } else {
                nil
            }
        }

        public var blocksWriting: Bool {
            switch self {
            case .unavailable, .unreadable: true
            case .absent, .value: false
            }
        }
    }

    public func read() -> Contents {
        guard (try? fileSystem.exists(url.path)) == true else { return .absent }
        let bytes: [UInt8]
        do {
            bytes = try fileSystem.readAll(url.path)
        } catch {
            SealedFailures.note(file: name, why: "\(error)")
            return .unreadable("\(error)")
        }
        guard Sealing.isSealed(bytes) else { return .value(bytes, sealed: false) }
        guard let keyring = ring.existing() else { return .unavailable }
        func open() -> Result<[UInt8], SealError> {
            do { return try .success(Sealing.open(bytes, context: context, keyring: keyring)) } catch { return .failure(error) }
        }
        var opened = open()
        if case .failure(.unknownKey) = opened, (try? keyring.reload()) != nil {
            opened = open()
        }
        switch opened {
        case let .success(plain):
            return .value(plain, sealed: true)
        case let .failure(error):
            SealedFailures.note(file: name, why: "\(error)")
            return .unreadable("\(error)")
        }
    }

    public enum Written: Equatable, Sendable {
        case written
        case paused
        case failed(String)
    }

    public func write(_ bytes: [UInt8]) -> Written {
        guard let keyring = ring.keyring() else { return .paused }
        SealedDirectory.ensure(SealedPath.directory(of: url.path), fileSystem: fileSystem)
        let sealed = SealedFile(keyring: keyring, fileSystem: fileSystem,
                                options: .init(durability: durability))
        do {
            try DurableFile.acceptingUnknownDurability(of: name) {
                do { try sealed.write(bytes, to: url.path, context: context) } catch let SealedStoreError.store(error) { throw error }
            }
            return .written
        } catch {
            return .failed("\(error)")
        }
    }

    public enum Migrated: Equatable {
        case nothing
        case sealed(bytes: Int)
        case paused
        case failed(String)
    }

    public func migrate() -> Migrated {
        guard (try? fileSystem.exists(url.path)) == true else { return .nothing }
        let plain: [UInt8]
        do {
            plain = try fileSystem.readAll(url.path)
        } catch {
            return .failed("\(error)")
        }
        if Sealing.isSealed(plain) {
            return .nothing
        }
        guard let keyring = ring.keyring() else { return .paused }
        let staged = url.path + ".sealing"
        let stagedURL = URL(fileURLWithPath: staged)
        let beside = SealedValueFile(url: stagedURL, name: name, ring: ring, fileSystem: fileSystem)
        do {
            for leftover in [staged, staged + ".tmp"] where (try? fileSystem.exists(leftover)) == true {
                try fileSystem.remove(leftover)
            }
            try SealedFile(keyring: keyring, fileSystem: fileSystem).write(plain, to: staged, context: context)
            guard case .value(let back, sealed: true) = beside.read(), back == plain else {
                Log.attemptUnlessAbsent("sealed file: could not remove the staged copy that failed its check") {
                    try fileSystem.remove(staged)
                }
                return .failed("the sealed copy did not read back as the plaintext")
            }
            try fileSystem.rename(from: staged, to: url.path)
            try fileSystem.syncDirectory(SealedPath.directory(of: url.path))
            return .sealed(bytes: plain.count)
        } catch {
            return .failed("\(error)")
        }
    }
}
