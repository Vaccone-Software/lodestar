import Foundation
import LodestarCore
import LodestarRecords
import StoicSealed
import StoicStore

struct StateFiles: Sendable {
    let plain: URL
    let ring: Vault.Ring
    let fileSystem: any FileSystem

    static let name = "state"

    var sealedURL: URL {
        plain.deletingPathExtension().appendingPathExtension("sealed")
    }

    var plainBackup: URL {
        plain.appendingPathExtension("bak")
    }

    private var sealedBackupURL: URL {
        sealedURL.appendingPathExtension("bak")
    }

    private var sealed: SealedValueFile {
        SealedValueFile(url: sealedURL, name: Self.name, ring: ring, fileSystem: fileSystem)
    }

    private var sealedBackup: SealedValueFile {
        SealedValueFile(url: sealedBackupURL, name: Self.name, ring: ring, fileSystem: fileSystem)
    }

    func readSaved() -> PersistedState? {
        guard case let .value(bytes, _) = sealed.read() else { return nil }
        return Self.decode(bytes)
    }

    static func decode(_ bytes: [UInt8]) -> PersistedState? {
        try? JSONDecoder().decode(PersistedState.self, from: StateMigrations.lift(Data(bytes)))
    }

    static func encode(_ state: PersistedState) -> [UInt8]? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(state)).map { [UInt8]($0) }
    }

    struct Opened: Sendable {
        enum Outcome: Sendable {
            case ready(PersistedState)
            case paused(String)
        }

        var outcome: Outcome
        var warning: String?
    }

    func pauseReason() -> String {
        if case let .paused(why) = ring.availability {
            return why.words
        }
        return "its key cannot be asked for"
    }

    private func exists(_ url: URL) -> Bool {
        (try? fileSystem.exists(url.path)) == true
    }

    func open() -> Opened {
        ring.settle()
        switch ring.availability {
        case let .paused(why): return Opened(outcome: .paused(why.words))
        case .keyLost: return Opened(outcome: .paused("the state key is gone and its files could not be moved aside"))
        case .ready, .unopened: break
        }
        var warning = ring.movedAside.map {
            "the key to your saved state was gone: it is kept in \($0), and Lodestar started a new one (your layouts are in that folder, sealed)"
        }

        var loaded: PersistedState?
        var cleanBytes: [UInt8]?
        var needsWrite = false

        var corrupt = false
        switch sealed.read() {
        case .unavailable:
            return Opened(outcome: .paused(pauseReason()))
        case let .value(bytes, isSealed):
            if let state = Self.decode(bytes) {
                loaded = state
                cleanBytes = bytes
                needsWrite = !isSealed
            } else {
                corrupt = true
            }
        case .unreadable:
            corrupt = true
        case .absent:
            break
        }

        if corrupt {
            let evidence = Quarantine.setAside(sealedURL, keepOriginal: true)
            Log.error("state: corrupt, quarantined", ["at": evidence.lastPathComponent])
            if case let .value(bytes, _) = sealedBackup.read(), let recovered = Self.decode(bytes) {
                loaded = recovered
                needsWrite = true
                warning = "state was corrupted — restored from backup (\(recovered.breaths.count) layouts)"
                Log.error("state: restored from backup", ["breaths": recovered.breaths.count])
            } else {
                warning = "state was corrupted and no backup existed — starting fresh (kept \(evidence.lastPathComponent))"
                Log.error("state: no usable backup — starting fresh")
            }
        } else if loaded == nil, case let .value(bytes, _) = sealedBackup.read(), let recovered = Self.decode(bytes) {
            loaded = recovered
            needsWrite = true
            warning = "state was missing — restored from backup (\(recovered.breaths.count) layouts)"
            Log.error("state: missing, restored from backup", ["breaths": recovered.breaths.count])
        }

        var damaged: String?
        var plaintextToRemove: [URL] = []
        var tookMain = false
        if exists(plain) {
            switch takeInPlain(plain, into: &loaded) {
            case .taken:
                tookMain = true
                plaintextToRemove.append(plain)
                needsWrite = true
            case .unreadable:
                return Opened(outcome: .paused("the state file an earlier build wrote could not be read"))
            case let .undecodable(evidence):
                damaged = evidence
            }
        }
        if exists(plainBackup) {
            if tookMain {
                plaintextToRemove.append(plainBackup)
            } else if let recovered = Self.read(plainBackup, fileSystem) {
                loaded = loaded.map { $0.merging(newer: recovered) } ?? recovered
                needsWrite = true
                plaintextToRemove.append(plainBackup)
                if let evidence = damaged {
                    warning = "state was corrupted — restored from backup (\(recovered.breaths.count) layouts; the damaged file is kept as \(evidence))"
                    Log.error("state: restored from the plaintext backup", ["breaths": recovered.breaths.count])
                }
                damaged = nil
            }
        }
        if let evidence = damaged {
            warning = "state was corrupted and no backup existed — starting fresh (kept \(evidence))"
        }

        var state = loaded ?? PersistedState()
        state.version = Lodestar.stateVersion
        if needsWrite, let bytes = Self.encode(state) {
            switch sealed.write(bytes) {
            case .paused:
                return Opened(outcome: .paused(pauseReason()))
            case let .failed(why):
                Log.error("state: the sealed state could not be written — breaths stay as they were on disk", ["error": why])
            case .written:
                if case .value(let back, sealed: true) = sealed.read(), back == bytes, Self.decode(back) != nil {
                    Log.info("state: sealed", ["bytes": bytes.count, "tookInPlaintext": !plaintextToRemove.isEmpty])
                    writeBackup(bytes)
                    for url in plaintextToRemove {
                        remove(url)
                    }
                } else {
                    Log.error("state: the sealed state did not read back as written — the plaintext is kept")
                }
            }
        } else if let bytes = cleanBytes {
            writeBackup(bytes)
        }
        return Opened(outcome: .ready(state), warning: warning)
    }

    private enum PlainOutcome {
        case taken
        case unreadable
        case undecodable(String)
    }

    private func takeInPlain(_ url: URL, into loaded: inout PersistedState?) -> PlainOutcome {
        let raw: [UInt8]
        do {
            raw = try fileSystem.readAll(url.path)
        } catch {
            Log.error("state: the earlier state file could not be read (\(error)) — left as it is")
            return .unreadable
        }
        guard let state = Self.decode(raw) else {
            let evidence = Quarantine.setAside(url)
            Log.error("state: the earlier state file is corrupt, set aside", ["at": evidence.lastPathComponent])
            return .undecodable(evidence.lastPathComponent)
        }
        loaded = loaded.map { $0.merging(newer: state) } ?? state
        return .taken
    }

    private static func read(_ url: URL, _ fileSystem: any FileSystem) -> PersistedState? {
        (try? fileSystem.readAll(url.path)).flatMap(decode)
    }

    private func writeBackup(_ bytes: [UInt8]) {
        switch sealedBackup.write(bytes) {
        case .written: Paths.excludeFromBackup(sealedBackupURL)
        case .paused, .failed: Log.error("state: the backup could not be written")
        }
        Paths.excludeFromBackup(sealedURL)
    }

    private func remove(_ url: URL) {
        do {
            try fileSystem.remove(url.path)
        } catch {
            Log.error("state: could not remove the earlier plaintext \(url.lastPathComponent) (\(error)) — setting it aside")
            if !FileManager.default.fileExists(atPath: Quarantine.setAside(url).path) {
                Log.error("state: the earlier plaintext \(url.lastPathComponent) is still in place")
            }
        }
    }

    func write(_ bytes: [UInt8]) -> SealedValueFile.Written {
        sealed.write(bytes)
    }

    func peek() -> StateStore.Reading {
        switch sealed.read() {
        case let .value(bytes, isSealed):
            return Self.decode(bytes).map { .state($0, sealed: isSealed) } ?? .unreadable
        case .unavailable: return .unavailable
        case .unreadable: return .unreadable
        case .absent:
            guard exists(plain) else { return .absent }
            return Self.read(plain, fileSystem).map { .state($0, sealed: false) } ?? .unreadable
        }
    }
}

public extension StateStore {
    enum Reading {
        case absent
        case state(PersistedState, sealed: Bool)
        case unavailable
        case unreadable

        public var state: PersistedState? {
            if case let .state(state, _) = self {
                state
            } else {
                nil
            }
        }
    }

    static func read(file: URL = StateStore.defaultFile, vault: Vault,
                     fileSystem: any FileSystem = OwnerOnly.fileSystem) -> Reading
    {
        let files = StateFiles(plain: file, ring: vault.ring(.state), fileSystem: fileSystem)
        return writes.sync { files.peek() }
    }
}

extension PersistedState {
    func merging(newer: PersistedState) -> PersistedState {
        var out = self
        out.version = max(version ?? 0, newer.version ?? 0)

        let replaced = Set(newer.breaths.map(\.path))
        out.breaths = breaths.filter { !replaced.contains($0.path) } + newer.breaths
        if let latest = newer.latestBreath, out.breaths.contains(where: { $0.path == latest }) {
            out.latestBreath = latest
        }

        if !newer.parked.isEmpty {
            out.parked = newer.parked
            out.parkedSession = newer.parkedSession
        }

        var usage = usage ?? [:]
        for (bundle, record) in newer.usage ?? [:] {
            if let known = usage[bundle] {
                usage[bundle] = UsageRecord(count: max(known.count, record.count), last: max(known.last, record.last))
            } else {
                usage[bundle] = record
            }
        }
        out.usage = usage.isEmpty ? self.usage : usage

        out.walkStep = newer.walkStep ?? walkStep
        out.walkCompletedVersion = newer.walkCompletedVersion ?? walkCompletedVersion
        out.walkDoor = newer.walkDoor ?? walkDoor
        out.editingStyleSettled = newer.editingStyleSettled ?? editingStyleSettled
        out.editorConsentAt = [editorConsentAt, newer.editorConsentAt].compactMap(\.self).min()
        out.draftModelsConsentAt = [draftModelsConsentAt, newer.draftModelsConsentAt].compactMap(\.self).min()
        switch (dailyCount, newer.dailyCount) {
        case let (older?, newer?): out.dailyCount = older.merging(newer: newer)
        case let (older, newer): out.dailyCount = newer ?? older
        }

        let openings = Set(openingsShown ?? []).union(newer.openingsShown ?? [])
        out.openingsShown = openings.isEmpty ? openingsShown : openings.sorted()

        let spent = Set(meetingSpent ?? []).union(newer.meetingSpent ?? [])
        out.meetingSpent = spent.isEmpty ? meetingSpent : spent.sorted()

        var standing = coachStandingSince ?? [:]
        for (key, date) in newer.coachStandingSince ?? [:] {
            standing[key] = min(standing[key] ?? date, date)
        }
        out.coachStandingSince = standing.isEmpty ? coachStandingSince : standing

        var lessons = curriculum ?? [:]
        for (key, record) in newer.curriculum ?? [:] {
            if let known = lessons[key], known.completedAt != nil, record.completedAt == nil {
                continue
            }
            lessons[key] = record
        }
        out.curriculum = lessons.isEmpty ? curriculum : lessons
        return out
    }
}
