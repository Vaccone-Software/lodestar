import Foundation
@testable import lodestar
@testable import LodestarConfig
@testable import LodestarNavigator
@testable import LodestarRecords
import StoicSealed
import StoicStore
import Synchronization
import XCTest

enum SealedFixture {
    private static let vaults = Mutex<[String: Vault]>([:])

    static func vault(_ directory: URL) -> Vault {
        vaults.withLock { table in
            if let known = table[directory.path] {
                return known
            }
            let made = Vault(custody: InMemoryKeyCustody(), directory: directory)
            table[directory.path] = made
            return made
        }
    }

    static func vault(_ directory: URL, custody: any KeyCustody) -> Vault {
        let made = Vault(custody: custody, directory: directory)
        vaults.withLock { $0[directory.path] = made }
        return made
    }

    static func stateStore(_ file: URL, vault custom: Vault? = nil, load: Bool = true) -> StateStore {
        let store = StateStore(file: file, vault: custom ?? vault(file.deletingLastPathComponent()))
        if load {
            store.load()
        }
        return store
    }

    static func eventLog(_ file: URL, ring: Vault.RingName = .logbook) -> EventLog {
        let vault = vault(file.deletingLastPathComponent())
        return EventLog(file: file, ring: vault.ring(ring), archiveRing: vault.ring(.health))
    }

    static func text(of file: URL, ring: Vault.RingName = .logbook) -> String {
        let vault = vault(file.deletingLastPathComponent())
        return String(decoding: LineStore.read(plaintext: file, ring: vault.ring(ring), fileSystem: PosixFileSystem()).bytes,
                      as: UTF8.self)
    }
}

final class LockedCustody: KeyCustody {
    private let base: InMemoryKeyCustody
    private let locked = Mutex(true)

    init(copying custody: InMemoryKeyCustody) {
        var items: [String: [UInt8]] = [:]
        for name in custody.names {
            items[name] = custody.contents(of: name)
        }
        base = InMemoryKeyCustody(items)
    }

    func unlock() {
        locked.withLock { $0 = false }
    }

    private func check() throws(CustodyError) {
        if locked.withLock({ $0 }) {
            throw .unavailable(.locked)
        }
    }

    func load(name: String) throws(CustodyError) -> [UInt8]? {
        try check(); return try base.load(name: name)
    }

    func store(_ bytes: [UInt8], name: String) throws(CustodyError) {
        try check(); try base.store(bytes, name: name)
    }

    func delete(name: String) throws(CustodyError) {
        try check(); try base.delete(name: name)
    }
}

extension SealedFixture {
    static func clipboardStore(_ root: URL, vault custom: Vault? = nil) -> ClipboardStore {
        let store = ClipboardStore(root: root, vault: custom ?? vault(root))
        XCTAssertNotEqual(store.waitUntilOpen(), .opening,
                          "the store never opened: called inside a main-queue block, its open cannot land until the block ends")
        return store
    }

    static func v2(_ root: URL) -> URL {
        root.appendingPathComponent("v2", isDirectory: true)
    }
}
