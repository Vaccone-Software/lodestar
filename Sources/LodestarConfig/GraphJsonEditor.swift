import Foundation

public enum GraphJsonEditor {
    public enum EditError: Error, Equatable, CustomStringConvertible {
        case blockedByLeaf(String)
        case taken(String)
        case missing(String)

        public var description: String {
            switch self {
            case let .blockedByLeaf(path): "star \(path) is already a destination"
            case let .taken(path): "star \(path) is already bound"
            case let .missing(path): "star \(path) is not in the config"
            }
        }
    }

    public static func addingPath(_ letters: [String], target: String,
                                  in root: [String: ConfigValue]) throws -> [String: ConfigValue]
    {
        precondition(!letters.isEmpty)
        var graph = root["graph"]?.table ?? [:]
        graph = try adding(letters, target: target, in: graph, walked: [])
        var out = root
        out["graph"] = .table(graph)
        return out
    }

    public static func placing(_ letters: [String], target: String, freeing chains: [[String]],
                               in root: [String: ConfigValue]) throws -> [String: ConfigValue]
    {
        var freed: [[String]] = []
        for chain in chains where !freed.contains(chain) {
            freed.append(chain)
        }
        let cleared = try freed.reduce(root) { try deletingPath($1, in: $0) }
        return try addingPath(letters, target: target, in: cleared)
    }

    public static func deletingPath(_ letters: [String],
                                    in root: [String: ConfigValue]) throws -> [String: ConfigValue]
    {
        precondition(!letters.isEmpty)
        guard let graph = root["graph"]?.table,
              let updated = try deleting(letters, in: graph, walked: [])
        else {
            throw EditError.missing(describe(letters))
        }
        var out = root
        out["graph"] = .table(updated)
        return out
    }

    private static func adding(_ letters: [String], target: String,
                               in table: [String: ConfigValue],
                               walked: [String]) throws -> [String: ConfigValue]
    {
        let letter = letters[0].lowercased()
        let path = walked + [letter]
        let existing = table.first { $0.key.lowercased() == letter }
        if letters.count == 1 {
            guard existing == nil else { throw EditError.taken(describe(path)) }
            var out = table
            out[letter] = .string(target)
            return out
        }
        var child: [String: ConfigValue] = [:]
        var key = letter
        if let existing {
            guard let branch = existing.value.table else { throw EditError.blockedByLeaf(describe(path)) }
            child = branch
            key = existing.key
        }
        var out = table
        out[key] = try .table(adding(Array(letters.dropFirst()), target: target,
                                     in: child, walked: path))
        return out
    }

    private static func deleting(_ letters: [String],
                                 in table: [String: ConfigValue],
                                 walked: [String]) throws -> [String: ConfigValue]?
    {
        let letter = letters[0].lowercased()
        let path = walked + [letter]
        var nestedFailure: Error?
        if let existing = table.first(where: { $0.key.lowercased() == letter }) {
            var out = table
            if letters.count == 1 {
                guard existing.value.table == nil else {
                    throw EditError.missing(describe(path))
                }
                out.removeValue(forKey: existing.key)
                return out
            }
            if let branch = existing.value.table {
                do {
                    if let updated = try deleting(Array(letters.dropFirst()), in: branch, walked: path) {
                        if updated.isEmpty {
                            out.removeValue(forKey: existing.key)
                        } else {
                            out[existing.key] = .table(updated)
                        }
                        return out
                    }
                } catch {
                    nestedFailure = error
                }
            }
        }
        guard letters.count > 1 else {
            if let nestedFailure {
                throw nestedFailure
            }
            return nil
        }
        let sugar = letters.joined().lowercased()
        guard let existing = table.first(where: { $0.key.lowercased() == sugar }) else {
            if let nestedFailure {
                throw nestedFailure
            }
            return nil
        }
        guard existing.value.table == nil else {
            throw EditError.missing(describe(walked + letters))
        }
        var out = table
        out.removeValue(forKey: existing.key)
        return out
    }

    private static func describe(_ letters: [String]) -> String {
        letters.joined(separator: " ")
    }
}
