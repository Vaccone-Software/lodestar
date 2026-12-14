import Foundation
import LodestarCore
import Stoic
import StoicTime

// stoic:allow(unchecked-sendable): `current` and `events` (dictionaries of Any, which Mutex cannot hand across threads as Sendable) are read and written only between `lock.lock()` and `lock.unlock()` in `begin`, `finish` and `add`, and `folder` and `days` are `let`
public final class DictationJournal: @unchecked Sendable {
    public let folder: URL
    public let days: Int
    private let lock = NSLock()
    private var current: [String: Any]?
    private var events: [[String: Any]] = []

    public static func forThisBuild(bundle: Bundle = .main,
                                    environment: [String: String] = ProcessInfo.processInfo.environment) -> DictationJournal?
    {
        if let days = environment["LODESTAR_JOURNAL_DAYS"].flatMap(Int.init) {
            return days > 0 ? DictationJournal(days: days) : nil
        }
        guard bundle.object(forInfoDictionaryKey: "LodestarDevelopment") as? Bool == true else { return nil }
        return DictationJournal(days: 14)
    }

    public init(folder: URL = Paths.data.appendingPathComponent("dictation-journal", isDirectory: true), days: Int) {
        self.folder = folder
        self.days = days
        prune(now: Moment.now.date)
    }

    public func begin(app: String?, at now: Date) {
        lock.lock()
        defer { lock.unlock() }
        current = ["began": Self.stamp(now), "app": app ?? NSNull()]
        events = []
    }

    public func heard(_ heard: Heard, landed: String, at now: Date) {
        add(["kind": "heard", "at": Self.stamp(now), "text": heard.text, "landed": landed,
             "start": heard.start ?? NSNull(), "end": heard.end ?? NSNull()])
    }

    public func earHeard(_ ear: String, heard: String, stood: String, placed: String?, seconds: Double, at now: Date) {
        add(["kind": "ear", "at": Self.stamp(now), "ear": ear, "heard": heard, "stood": stood,
             "placed": placed ?? NSNull(), "ms": Int(seconds * 1000)])
    }

    public func intent(sent: String, answer: String?, placed: String?, refused: String?, seconds: Double, at now: Date) {
        add(["kind": "intent", "at": Self.stamp(now), "sent": sent, "answer": answer ?? NSNull(),
             "placed": placed ?? NSNull(), "refused": refused ?? NSNull(), "ms": Int(seconds * 1000)])
    }

    public func note(_ kind: String, before: String, after: String, at now: Date) {
        add(["kind": kind, "at": Self.stamp(now), "before": before, "after": after])
    }

    public func finish(_ outcome: String, text: String, at now: Date) {
        lock.lock()
        guard var entry = current else { lock.unlock(); return }
        entry["ended"] = Self.stamp(now)
        entry["outcome"] = outcome
        entry["text"] = text
        entry["events"] = events
        current = nil
        events = []
        lock.unlock()
        guard (entry["events"] as? [Any])?.isEmpty == false else { return }
        write(entry, now: now)
    }

    private func add(_ event: [String: Any]) {
        lock.lock()
        if current != nil {
            events.append(event)
        }
        lock.unlock()
    }

    private func write(_ entry: [String: Any], now: Date) {
        guard let data = try? JSONSerialization.data(withJSONObject: entry, options: [.sortedKeys]) else { return }
        let fm = FileManager.default
        Log.attempt("dictation journal: could not make its folder") {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        Paths.excludeFromBackup(folder)
        let file = folder.appendingPathComponent(Self.day(now) + ".jsonl")
        let line = data + Data("\n".utf8)
        do {
            try DurableFile.append(line, to: file)
        } catch {
            Log.error("dictation journal: could not append to \(file.lastPathComponent)",
                      ["error": "\(error)"])
        }
        prune(now: now)
    }

    public func prune(now: Date) {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: folder.path) else { return }
        let oldest = Self.day(now.addingTimeInterval(-Double(max(0, days)) * 86400))
        for name in names where name.hasSuffix(".jsonl") && String(name.dropLast(6)) < oldest {
            Log.attemptUnlessAbsent("dictation journal: could not remove an old day") {
                try fm.removeItem(at: folder.appendingPathComponent(name))
            }
        }
    }

    static func stamp(_ date: Date) -> String {
        ISO8601DateFormatter().string(from: date)
    }

    static func day(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }
}
