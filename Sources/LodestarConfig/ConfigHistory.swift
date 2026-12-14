import Foundation
import LodestarCore
import LodestarRecords
import StoicJSON

public enum ConfigHistory {
    public struct Entry: Equatable, Sendable {
        public let id: String
        public let group: Int
        public let at: Date
        public let path: [String]
        public let old: ConfigValue?
        public let new: ConfigValue?
        public let source: String

        public init(group: Int, index: Int, at: Date, path: [String],
                    old: ConfigValue?, new: ConfigValue?, source: String)
        {
            id = "\(group)-\(index)"
            self.group = group
            self.at = at
            self.path = path
            self.old = old
            self.new = new
            self.source = source
        }
    }

    public static let defaultFile = Paths.data.appendingPathComponent("config-history.jsonl")
    public static let keep = 500

    public static func changes(from old: [String: ConfigValue], to new: [String: ConfigValue])
        -> [(path: [String], old: ConfigValue?, new: ConfigValue?)]
    {
        JSONChange.between(ConfigStore.json(old), ConfigStore.json(new)).compactMap { change in
            let path = change.path.components.compactMap { component -> String? in
                if case let .key(key) = component {
                    return key
                }
                return nil
            }
            guard !path.isEmpty, !(path.count == 1 && (path[0] == "$schema" || path[0] == "version")), !isPersonal(path) else { return nil }
            let old = change.old.flatMap(Json.value).flatMap { withoutPersonal($0, at: path) }
            let new = change.new.flatMap(Json.value).flatMap { withoutPersonal($0, at: path) }
            guard old != nil || new != nil, old != new else { return nil }
            return (path, old, new)
        }
    }

    static func isPersonal(_ path: [String]) -> Bool {
        Person.configPaths.contains { path.starts(with: $0) }
    }

    static func withoutPersonal(_ value: ConfigValue, at path: [String]) -> ConfigValue? {
        guard case var .table(table) = value else { return value }
        for personal in Person.configPaths where personal.count > path.count && personal.starts(with: path) {
            let rest = Array(personal.dropFirst(path.count))
            if rest.count == 1 {
                table[rest[0]] = nil
            } else if let inner = table[rest[0]] {
                table[rest[0]] = withoutPersonal(inner, at: path + [rest[0]])
            }
        }
        return table.isEmpty ? nil : .table(table)
    }

    @discardableResult
    public static func scrubPersonal(in file: URL = defaultFile) -> Int {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return 0 }
        var kept: [Substring] = []
        var removed = 0
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            if let data = line.data(using: .utf8),
               let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let path = object["p"] as? [String], isPersonal(path) || touchesPersonal(object, at: path)
            {
                removed += 1
            } else {
                kept.append(line)
            }
        }
        guard removed > 0 else { return 0 }
        let rewritten = kept.isEmpty ? "" : kept.joined(separator: "\n") + "\n"
        DurableFile.save(Data(rewritten.utf8), to: file, as: "config history", newFileMode: 0o600)
        Paths.restrict(file)
        return removed
    }

    private static func touchesPersonal(_ object: [String: Any], at path: [String]) -> Bool {
        guard Person.configPaths.contains(where: { $0.count > path.count && $0.starts(with: path) }) else { return false }
        for side in ["o", "n"] {
            guard let fragment = object[side] as? String else { continue }
            let value = Json.parseFragment(fragment)
            if withoutPersonal(value, at: path) != value {
                return true
            }
        }
        return false
    }

    public static func applying(_ value: ConfigValue?, at path: [String],
                                to tree: [String: ConfigValue]) -> [String: ConfigValue]
    {
        guard !path.isEmpty else { return tree }
        var json = ConfigStore.json(tree)
        let change = JSONChange(path: JSONPath(path.map { .key($0) }), old: nil,
                                new: value.flatMap { ConfigStore.json($0) })
        for _ in 0 ... path.count {
            do {
                json = try json.applying(change, overwriting: true)
                break
            } catch let JSONChange.ApplyError.blocked(step) {
                let blocking = JSONPath(Array(step.components.dropLast()))
                guard let cleared = try? json.setting(.object(JSONObject()), at: blocking) else { break }
                json = cleared
            } catch {
                break
            }
        }
        var ignored: [String] = []
        return Json.tree(of: json, problems: &ignored) ?? tree
    }

    public enum Side { case old, new }

    public static func restoring(_ entries: [Entry], to side: Side, in tree: [String: ConfigValue])
        -> [String: ConfigValue]
    {
        let ordered = side == .old ? Array(entries.reversed()) : entries
        return ordered.reduce(tree) { applying(side == .old ? $1.old : $1.new, at: $1.path, to: $0) }
    }

    public static func append(_ entries: [Entry], to file: URL = defaultFile) {
        guard !entries.isEmpty else { return }
        var lines = ""
        for entry in entries {
            var object: [String: Any] = [
                "t": entry.at.timeIntervalSince1970, "g": entry.group,
                "p": entry.path, "s": entry.source,
            ]
            if let old = entry.old {
                object["o"] = Json.emitFragment(old)
            }
            if let new = entry.new {
                object["n"] = Json.emitFragment(new)
            }
            guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
                  let line = String(data: data, encoding: .utf8) else { continue }
            lines += line + "\n"
        }
        let fm = FileManager.default
        Log.attempt("config history: could not make the history folder") {
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        do {
            try DurableFile.append(Data(lines.utf8), to: file)
        } catch {
            Log.error("config history: could not append to \(file.lastPathComponent)",
                      ["error": "\(error)"])
            return
        }
        trim(file)
    }

    public static func read(from file: URL = defaultFile) -> [Entry] {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return [] }
        var entries: [Entry] = []
        var indexInGroup: [Int: Int] = [:]
        for line in text.split(separator: "\n") {
            guard let data = line.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let t = object["t"] as? Double, let group = object["g"] as? Int,
                  let path = object["p"] as? [String], let source = object["s"] as? String else { continue }
            let index = indexInGroup[group, default: 0]
            indexInGroup[group] = index + 1
            entries.append(Entry(group: group, index: index, at: Date(timeIntervalSince1970: t), path: path,
                                 old: (object["o"] as? String).map(Json.parseFragment),
                                 new: (object["n"] as? String).map(Json.parseFragment),
                                 source: source))
        }
        return entries
    }

    private static func trim(_ file: URL) {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: true)
        guard lines.count > keep * 2 else { return }
        let kept = lines.suffix(keep).joined(separator: "\n") + "\n"
        DurableFile.save(Data(kept.utf8), to: file, as: "config history", newFileMode: 0o600)
        Paths.restrict(file)
    }
}
