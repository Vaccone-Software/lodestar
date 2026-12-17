import Foundation
import LodestarCore
import Stoic
import StoicSealed
import StoicStore
import StoicTime
import Synchronization

public enum RecordFiles {
    public static let journalSuffix = ".sj"
    public static let archiveSealedSuffix = ".sealed"

    static let journalSidecars = [".snapshot", ".snapshot-lost", ".lock"]

    static func isJournalFile(_ name: String) -> Bool {
        name.hasSuffix(journalSuffix) || name.contains(journalSuffix + ".")
    }

    static func journalPath(ofFamilyMember name: String) -> String {
        guard let range = name.range(of: journalSuffix + ".") else { return name }
        return String(name[..<range.lowerBound]) + journalSuffix
    }

    package static func names(in directory: String, fileSystem: any FileSystem) -> [String] {
        (try? fileSystem.list(directory: directory)) ?? []
    }

    static func lineStems(base: String, in directory: URL, fileSystem: any FileSystem) -> [String] {
        var stems: Set<String> = []
        for name in names(in: directory.path, fileSystem: fileSystem) {
            guard name == base + journalSuffix || name == base + ".jsonl"
                || (name.hasPrefix(base + "-") && (name.hasSuffix(journalSuffix) || name.hasSuffix(".jsonl")))
            else { continue }
            let stem = name.hasSuffix(journalSuffix) ? String(name.dropLast(journalSuffix.count)) : String(name.dropLast(6))
            if stem == base || EventLog.shardMonth(of: directory.appendingPathComponent(stem + ".jsonl")) != nil {
                stems.insert(stem)
            }
        }
        return stems.filter { $0 != base }.sorted() + (stems.contains(base) ? [base] : [])
    }

    static func healthArchives(in directory: URL, fileSystem: any FileSystem) -> [String] {
        Set(names(in: directory.path, fileSystem: fileSystem).filter(isHealthArchive).map {
            $0.hasSuffix(archiveSealedSuffix) ? String($0.dropLast(archiveSealedSuffix.count)) : $0
        }).sorted()
    }

    static func isSealedFile(_ path: String, fileSystem: any FileSystem) -> Bool {
        guard let file = try? fileSystem.open(path, mode: .read) else { return false }
        defer { Log.attempt("records: could not close a file after reading its head") { try fileSystem.close(file) } }
        guard let head = try? fileSystem.read(file, at: 0, count: 4) else { return false }
        return Sealing.isSealed(head)
    }

    private static let healthDirectories = [KeyStore.subdirectory, PointerStore.subdirectory]
    public static let eraFile = "era.json"
    public static let blindFile = "blind.json"
    public static let observationsFile = "observations.json"
    public static let rollupsFile = "rollups.json"
    package static let healthWholeFiles = [eraFile, blindFile, Person.file]
    package static let logbookWholeFiles = [observationsFile, rollupsFile]

    public static let stateSealedName = Paths.stateSealedName
    public static let statePlaintextNames = ["state.json", "state.json.bak"]

    private static func isStateSealedName(_ name: String) -> Bool {
        name == stateSealedName || name.hasPrefix(stateSealedName + ".")
    }

    private static func isHealthLogName(_ name: String) -> Bool {
        name.hasPrefix(ObservationStore.healthLogBase + ".") || name.hasPrefix(ObservationStore.healthLogBase + "-")
    }

    private static func isLogbookLogName(_ name: String) -> Bool {
        name == "events" + journalSuffix || (name.hasPrefix("events-") && isJournalFile(name))
            || (name.hasPrefix("events.") && isJournalFile(name))
    }

    private static func isHealthArchive(_ name: String) -> Bool {
        name.hasPrefix("health-") && !isHealthLogName(name)
            && (name.hasSuffix(".jsonl.z") || name.hasSuffix(".jsonl.z" + archiveSealedSuffix))
    }

    public static func sealed(of ring: Vault.RingName, in directory: String, fileSystem: any FileSystem) -> [String] {
        var found: [String] = []
        let top = names(in: directory, fileSystem: fileSystem)
        switch ring {
        case .health:
            for sub in healthDirectories {
                for name in names(in: directory + "/" + sub, fileSystem: fileSystem) where isJournalFile(name) {
                    found.append(sub + "/" + name)
                }
            }
            for name in top {
                if isHealthLogName(name), isJournalFile(name) {
                    found.append(name)
                }
                if isHealthArchive(name), name.hasSuffix(archiveSealedSuffix) {
                    found.append(name)
                }
            }
            for name in healthWholeFiles where top.contains(name) {
                if isSealedFile(directory + "/" + name, fileSystem: fileSystem) {
                    found.append(name)
                }
            }
        case .logbook:
            for name in top where isLogbookLogName(name) {
                found.append(name)
            }
            for name in logbookWholeFiles where top.contains(name) {
                if isSealedFile(directory + "/" + name, fileSystem: fileSystem) {
                    found.append(name)
                }
            }
        case .state:
            for name in top where isStateSealedName(name) {
                if isSealedFile(directory + "/" + name, fileSystem: fileSystem) {
                    found.append(name)
                }
            }
        case .clipboard:
            break
        }
        return found.sorted()
    }

    public static func plaintext(of ring: Vault.RingName, in directory: String, fileSystem: any FileSystem) -> [String] {
        var found: [String] = []
        let top = names(in: directory, fileSystem: fileSystem)
        switch ring {
        case .health:
            for sub in healthDirectories {
                for name in names(in: directory + "/" + sub, fileSystem: fileSystem)
                    where name.hasSuffix(".bin") || name.hasSuffix(".bin.z")
                {
                    found.append(sub + "/" + name)
                }
            }
            for name in top {
                if isHealthLogName(name), name.hasSuffix(".jsonl") {
                    found.append(name)
                }
                if isHealthArchive(name), name.hasSuffix(".jsonl.z") {
                    found.append(name)
                }
            }
            for name in healthWholeFiles where top.contains(name) {
                if !isSealedFile(directory + "/" + name, fileSystem: fileSystem) {
                    found.append(name)
                }
            }
        case .logbook:
            for name in top where name.hasPrefix("events") && name.hasSuffix(".jsonl")
                && !isHealthLogName(name)
            {
                found.append(name)
            }
            for name in logbookWholeFiles where top.contains(name) {
                if !isSealedFile(directory + "/" + name, fileSystem: fileSystem) {
                    found.append(name)
                }
            }
        case .state:
            for name in statePlaintextNames where top.contains(name) {
                found.append(name)
            }
        case .clipboard:
            break
        }
        return found.sorted()
    }

    static func moveAside(
        _ relative: [String], in directory: String, folder: String, fileSystem: any FileSystem, now: Date = Moment.now.date,
    ) -> String? {
        let stamp = dateStamp(now)
        var name = "\(folder)-\(stamp)"
        var attempt = 1
        while (try? fileSystem.exists(directory + "/" + name)) == true {
            attempt += 1
            name = "\(folder)-\(stamp)-\(attempt)"
        }
        let target = directory + "/" + name
        do {
            try fileSystem.createDirectory(target)
            SealedDirectory.makePrivate(target)
            for path in relative {
                let destination = target + "/" + path
                let parent = SealedPath.directory(of: destination)
                if parent != target {
                    try fileSystem.createDirectory(parent)
                    SealedDirectory.makePrivate(parent)
                }
                try fileSystem.rename(from: directory + "/" + path, to: destination)
            }
            try fileSystem.syncDirectory(directory)
            return name
        } catch {
            Log.error("records: could not move files aside (\(error))", ["folder": name])
            return nil
        }
    }

    static func removeJournal(_ path: String, fileSystem: any FileSystem) {
        do {
            try SealedJournal.remove(at: path, fileSystem: fileSystem)
        } catch {
            Log.error("records: could not remove a journal (\(error))", ["file": SealedPath.name(of: path)])
        }
    }

    package static func dateStamp(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}

package enum SealedDirectory {
    private static let ensured = Mutex<Set<String>>([])

    package static func makePrivate(_ path: String) {
        Log.attemptUnlessAbsent("records: could not make a folder owner-only") {
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path)
        }
    }

    package static func ensure(_ path: String, fileSystem: any FileSystem) {
        let isRealFS = fileSystem is PosixFileSystem
        if isRealFS, ensured.withLock({ $0.contains(path) }),
           FileManager.default.fileExists(atPath: path)
        {
            return
        }
        Log.attempt("records: could not make a folder") { try fileSystem.createDirectory(path) }
        makePrivate(path)
        if isRealFS {
            ensured.withLock { _ = $0.insert(path) }
        }
    }
}

enum SealedPath {
    static func directory(of path: String) -> String {
        guard let slash = path.lastIndex(of: "/") else { return "." }
        if slash == path.startIndex {
            return "/"
        }
        return String(path[..<slash])
    }

    static func name(of path: String) -> String {
        guard let slash = path.lastIndex(of: "/") else { return path }
        return String(path[path.index(after: slash)...])
    }
}

public struct RecordMigration: Equatable, Sendable {
    public var files = 0
    public var bytes: Int64 = 0
    public var remaining = 0
    public var paused = false
    public var failed: [String] = []

    public init() {}

    public static func + (lhs: RecordMigration, rhs: RecordMigration) -> RecordMigration {
        var sum = RecordMigration()
        sum.files = lhs.files + rhs.files
        sum.bytes = lhs.bytes + rhs.bytes
        sum.remaining = lhs.remaining + rhs.remaining
        sum.paused = lhs.paused || rhs.paused
        sum.failed = lhs.failed + rhs.failed
        return sum
    }

    public static func += (lhs: inout RecordMigration, rhs: RecordMigration) {
        lhs = lhs + rhs
    }
}
