import Foundation
import LodestarCore
import StoicStore

public enum RecordExport {
    public struct Report: Equatable {
        public var written: [(path: String, bytes: Int)] = []
        public var problems: [String] = []
        public var ok: Bool {
            problems.isEmpty
        }

        public static func == (lhs: Report, rhs: Report) -> Bool {
            lhs.problems == rhs.problems && lhs.written.map(\.path) == rhs.written.map(\.path)
                && lhs.written.map(\.bytes) == rhs.written.map(\.bytes)
        }
    }

    public enum Refusal: Error, CustomStringConvertible {
        case notEmpty(String)
        case cannotCreate(String)

        public var description: String {
            switch self {
            case let .notEmpty(path): "\(path) is not empty: export writes into a new or empty folder"
            case let .cannotCreate(path): "could not create \(path)"
            }
        }
    }

    public static func export(logbook: Bool, from data: URL, to destination: URL, vault: Vault,
                              fileSystem: any FileSystem = PosixFileSystem()) throws -> Report
    {
        let fm = FileManager.default
        if fm.fileExists(atPath: destination.path) {
            guard ((try? fm.contentsOfDirectory(atPath: destination.path)) ?? ["?"]).isEmpty else {
                throw Refusal.notEmpty(destination.path)
            }
        } else {
            do {
                try fm.createDirectory(at: destination, withIntermediateDirectories: true,
                                       attributes: [.posixPermissions: 0o700])
            } catch { throw Refusal.cannotCreate(destination.path) }
        }
        var report = Report()
        func put(_ bytes: [UInt8], _ relative: String) {
            let target = destination.appendingPathComponent(relative)
            let folder = target.deletingLastPathComponent()
            Log.attempt("export: could not make a folder in the destination") {
                try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            }
            if fm.createFile(atPath: target.path, contents: Data(bytes), attributes: [.posixPermissions: 0o600]) {
                report.written.append((relative, bytes.count))
            } else {
                report.problems.append("could not write \(relative)")
            }
        }
        if logbook {
            let ring = vault.ring(.logbook)
            lines(base: "events", in: data, ring: ring, fileSystem: fileSystem, put: put, problem: { report.problems.append($0) })
            for name in ["observations.json", "rollups.json"] {
                whole(name, in: data, ring: ring, fileSystem: fileSystem, put: put, problem: { report.problems.append($0) })
            }
        } else {
            let ring = vault.ring(.health)
            days(prefix: KeyStore.subdirectory, sub: KeyStore.subdirectory, in: data, ring: ring, fileSystem: fileSystem,
                 put: put, problem: { report.problems.append($0) })
            days(prefix: PointerStore.subdirectory, sub: PointerStore.subdirectory, in: data, ring: ring, fileSystem: fileSystem,
                 put: put, problem: { report.problems.append($0) })
            lines(base: ObservationStore.healthLogBase, in: data, ring: ring, fileSystem: fileSystem, put: put,
                  problem: { report.problems.append($0) })
            archives(in: data, ring: ring, fileSystem: fileSystem, put: put, problem: { report.problems.append($0) })
            for name in ["era.json", "blind.json", Person.file] {
                whole(name, in: data, ring: ring, fileSystem: fileSystem, put: put, problem: { report.problems.append($0) })
            }
        }
        return report
    }

    private typealias Put = ([UInt8], String) -> Void
    private typealias Problem = (String) -> Void

    private static func days(prefix: String, sub: String, in data: URL, ring: Vault.Ring, fileSystem: any FileSystem,
                             put: Put, problem: Problem)
    {
        let directory = data.appendingPathComponent(sub, isDirectory: true)
        for day in DayStore.days(prefix: prefix, in: directory, fileSystem: fileSystem) {
            let contents = DayStore.read(prefix: prefix, purpose: DayStore.purpose, day: day, in: directory,
                                         ring: ring, fileSystem: fileSystem)
            if contents.unavailable || contents.failures > 0 {
                problem("\(prefix) \(day): \(contents.unavailable ? "the key is unavailable" : "\(contents.failures) values did not open") — not exported")
                continue
            }
            for (index, segment) in contents.segments.enumerated() {
                let stem = index == 0 ? "\(prefix)-\(day)" : "\(prefix)-\(day).\(index)"
                if index < contents.closed.count {
                    put(contents.closed[index], "\(sub)/\(stem).bin.z")
                } else {
                    put(segment, "\(sub)/\(stem).bin")
                }
            }
        }
    }

    private static func lines(base: String, in data: URL, ring: Vault.Ring, fileSystem: any FileSystem,
                              put: Put, problem: Problem)
    {
        for stem in RecordFiles.lineStems(base: base, in: data, fileSystem: fileSystem) {
            let contents = LineStore.read(plaintext: data.appendingPathComponent(stem + ".jsonl"), ring: ring,
                                          fileSystem: fileSystem)
            guard contents.whole else {
                problem("\(stem): \(contents.unavailable ? "the key is unavailable" : "\(contents.failures) values did not open") — not exported")
                continue
            }
            put([UInt8](contents.bytes), "\(stem).jsonl")
        }
    }

    private static func archives(in data: URL, ring: Vault.Ring, fileSystem: any FileSystem, put: Put, problem: Problem) {
        for name in RecordFiles.names(in: data.path, fileSystem: fileSystem).sorted()
            where name.hasPrefix("health-") && name.hasSuffix(".jsonl.z" + RecordFiles.archiveSealedSuffix)
        {
            let plain = String(name.dropLast(RecordFiles.archiveSealedSuffix.count))
            switch SealedValueFile(url: data.appendingPathComponent(name), ring: ring, fileSystem: fileSystem).read() {
            case let .value(packed, _): put(packed, plain)
            case .absent: break
            case .unavailable: problem("\(name): the key is unavailable — not exported")
            case let .unreadable(why): problem("\(name): did not open (\(why)) — not exported")
            }
        }
    }

    private static func whole(_ name: String, in data: URL, ring: Vault.Ring, fileSystem: any FileSystem,
                              put: Put, problem: Problem)
    {
        switch SealedValueFile(url: data.appendingPathComponent(name), ring: ring, fileSystem: fileSystem).read() {
        case let .value(bytes, _): put(bytes, name)
        case .absent: break
        case .unavailable: problem("\(name): the key is unavailable — not exported")
        case let .unreadable(why): problem("\(name): did not open (\(why)) — not exported")
        }
    }
}
