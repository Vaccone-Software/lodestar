import Foundation

public enum Retention {
    public static let behavioralBytes: Int64 = 256 << 20
    public static let healthBytes: Int64 = 1 << 30
    public static let logbookMinimumMB = 64
    public static let healthMinimumMB = 256
    public static let warnFraction = 0.8

    public struct Usage: Equatable {
        public var bytes: Int64
        public var bound: Int64
        public var fraction: Double {
            bound > 0 ? Double(bytes) / Double(bound) : 0
        }

        public var nearBound: Bool {
            fraction >= Retention.warnFraction
        }

        public init(bytes: Int64, bound: Int64) {
            self.bytes = bytes
            self.bound = bound
        }
    }

    public static func behavioralUsage(in directory: URL, base: String = "events") -> Usage {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        let bytes = names
            .filter { name in
                if name == "\(base).jsonl" {
                    return true
                }
                if name.hasPrefix("\(base).") {
                    return RecordFiles.isJournalFile(name)
                }
                return name.hasPrefix("\(base)-") && (name.hasSuffix(".jsonl") || RecordFiles.isJournalFile(name))
            }
            .reduce(Int64(0)) { $0 + size(directory.appendingPathComponent($1)) }
        return Usage(bytes: bytes, bound: behavioralBytes)
    }

    public static func healthUsage(in directory: URL) -> Usage {
        var bytes: Int64 = 0
        for sub in [KeyStore.subdirectory, PointerStore.subdirectory] {
            bytes += directorySize(directory.appendingPathComponent(sub, isDirectory: true))
        }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        bytes += names
            .filter { name in
                name.hasPrefix("health-") && (name.hasSuffix(".jsonl.z") || name.hasSuffix(".jsonl")
                    || name.hasSuffix(".jsonl.z" + RecordFiles.archiveSealedSuffix) || RecordFiles.isJournalFile(name))
            }
            .reduce(Int64(0)) { $0 + size(directory.appendingPathComponent($1)) }
        return Usage(bytes: bytes, bound: healthBytes)
    }

    public static func healthWarning(in directory: URL, bound: Int64 = healthBytes) -> String? {
        var usage = healthUsage(in: directory)
        usage.bound = bound
        return warning(for: usage)
    }

    static func warning(for usage: Usage) -> String? {
        guard usage.nearBound else { return nil }
        let held = Int((Double(usage.bytes) / 1_048_576).rounded())
        let planned = Int((Double(usage.bound) / 1_048_576).rounded())
        return "The health record holds \(held) MB of the \(planned) MB planned for it. "
            + "Nothing is trimmed on its own"
    }

    static func size(_ url: URL) -> Int64 {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes?[.size] as? NSNumber)?.int64Value ?? 0
    }

    static func directorySize(_ url: URL) -> Int64 {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []
        return names.reduce(Int64(0)) { $0 + size(url.appendingPathComponent($1)) }
    }
}
