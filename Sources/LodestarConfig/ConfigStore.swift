import Foundation
import LodestarCore
import StoicJSON
import StoicSchema
import StoicSettings
import StoicStore
import Synchronization

public enum ConfigStore {
    public typealias Store = SettingsStore<ConfigFile>

    public static let sectionOrder = [
        "lode", "app", "gestures", "web", "scroll",
        "meetings", "clipboard", "editor", "observations", "coach", "keys", "graph",
    ]

    public static var header: SettingsFileHeader {
        ["$schema": "lodestar-schema.json", "version": .string(Lodestar.version)]
    }

    public static let handEdited = HandEditedOptions(
        fileHeader: header,
        comments: .refused,
        duplicateKeys: .lastWins,
        lockTimeout: .seconds(2),
    )

    public static func options() -> Store.Options {
        Store.Options(handEdited: handEdited)
    }

    static let schema: Schema<ConfigFile> = ConfigFile.schema

    public struct Snapshot: Equatable, Sendable {
        public var value: ConfigFile
        public var problem: SettingsFileProblem?
    }

    private final class Registry: Sendable {
        private let stores = Mutex<[String: Store]>([:])

        func store(at path: String, open: () throws(StoreError) -> Store) throws(StoreError) -> Store {
            try stores.withLock { (stores: inout [String: Store]) throws(StoreError) -> Store in
                if let existing = stores[path] {
                    return existing
                }
                let opened = try open()
                stores[path] = opened
                return opened
            }
        }
    }

    private static let registry = Registry()

    public static func store(at url: URL = Config.file) throws(StoreError) -> Store {
        let path = url.standardizedFileURL.path
        return try registry.store(at: path) { () throws(StoreError) -> Store in
            Log.attempt("config: could not make the config folder") {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                        withIntermediateDirectories: true)
            }
            return try Store.open(at: path, schema: schema, format: .handEdited, options: options())
        }
    }

    public static func tree(of file: ConfigFile) -> [String: ConfigValue] {
        var ignored: [String] = []
        return Json.tree(of: schema.encode(file, style: .sparse), problems: &ignored) ?? [:]
    }

    static func file(from tree: [String: ConfigValue]) throws -> ConfigFile {
        let decoded = schema.decode(json(tree), options: .strict)
        guard let file = decoded.value else {
            throw Config.EditError.invalid(decoded.errors.map(ConfigFile.sentence(for:)).joined(separator: ", "))
        }
        return file
    }

    public static func json(_ tree: [String: ConfigValue]) -> JSONValue {
        var object = JSONObject()
        for key in tree.keys.sorted() {
            if let value = json(tree[key]!, key: key) {
                object[key] = value
            }
        }
        return .object(object)
    }

    static func json(_ value: ConfigValue, key: String = "value") -> JSONValue? {
        switch value {
        case let .string(string): return .string(string)
        case let .bool(bool): return .bool(bool)
        case let .int(int): return .number(JSONNumber(int))
        case let .double(double):
            if double.rounded() == double, abs(double) < 1e15 {
                return .number(JSONNumber(Int(double)))
            }
            guard let number = JSONNumber(double) else {
                Log.error("config: refusing to write a non-finite number", ["key": key])
                return nil
            }
            return .number(number)
        case let .table(table):
            return json(table)
        }
    }

    @discardableResult
    static func materialize(at url: URL) throws -> Bool {
        let name = url.lastPathComponent
        let store: Store
        do {
            store = try self.store(at: url)
        } catch {
            throw Config.EditError.unreadable(name)
        }
        do {
            return try store.blockingMaterialize(waitingUpTo: .seconds(2))
        } catch let error as Store.UpdateError {
            if case let .durabilityUnknown(failure) = error {
                Log.error("config: written, but not known to be durable", ["error": "\(failure)"])
                return true
            }
            if case .busy = error {
                return false
            }
            throw editError(error, file: name, waited: 2)
        }
    }

    static func editError(_ error: Store.UpdateError, file: String, waited: TimeInterval) -> Config.EditError {
        switch error {
        case .busy:
            return .busy("waited \(Int(waited)) s for the lock on \(file)")
        case let .fileUnusable(problem):
            if problem.isNotUTF8 {
                return .unreadable(file)
            }
            if case .unreadable = problem {
                return .unreadable(file)
            }
            return .unparsed(describe(problem, file: file))
        case let .storage(failure):
            return .storage("\(failure)")
        case let .durabilityUnknown(failure):
            return .storage("\(failure)")
        case let .invalid(issues):
            return .invalid(issues.map(ConfigFile.sentence(for:)).joined(separator: ", "))
        case .newerFormat:
            return .newer(file)
        }
    }

    static func sentence(for problem: SettingsFileProblem, file: String, keepingLastGood: Bool) -> String {
        "config parse failed (\(describe(problem, file: file))); "
            + (keepingLastGood ? "keeping the last good config" : "using defaults")
            + " — \(file) left untouched"
    }

    static func describe(_ issue: Issue, file: String) -> String {
        let position = issue.source.map { "\($0.start.line):\($0.start.column)" }
        var message = issue.message
        if issue.code == .parseError, message.hasPrefix("invalid JSON: ") {
            message = String(message.dropFirst("invalid JSON: ".count))
        }
        guard let position else { return "\(file): \(message)" }
        return "\(file):\(position): \(message)"
    }

    static func repeatedKeys(in issues: [Issue], file: String) -> [String] {
        issues.filter { $0.code == .repeatedKey }.map {
            "config warning: " + describe($0, file: file) + ($0.parameters["note"]?.string.map { " — \($0)" } ?? "")
        }
    }

    static func describe(_ problem: SettingsFileProblem, file: String) -> String {
        switch problem {
        case let .unparsable(issues):
            let first = issues.first(where: { $0.severity == .error }) ?? issues.first
            return first.map { describe($0, file: file) } ?? "\(file): could not be read"
        case let .unreadable(error):
            return "\(file): could not be read (\(error))"
        }
    }

    public static func location(of problem: SettingsFileProblem) -> (line: Int, column: Int)? {
        problem.location.map { ($0.line, $0.column) }
    }
}

public extension Config {
    enum ResetError: Error, CustomStringConvertible {
        case backupFailed(file: String, reason: String)
        case writeFailed(reason: String, backup: URL?)

        public var description: String {
            switch self {
            case let .backupFailed(file, reason):
                "could not back up \(file) (\(reason)) — aborting, nothing changed"
            case let .writeFailed(reason, _):
                "could not write the default config: \(reason)"
            }
        }
    }

    @discardableResult
    static func reset(at target: URL = Config.file, backingUpTo backup: URL) throws -> URL? {
        let name = target.lastPathComponent
        let store: ConfigStore.Store
        do {
            store = try ConfigStore.store(at: target)
        } catch {
            throw ResetError.writeFailed(reason: "\(error)", backup: nil)
        }
        let fm = FileManager.default
        guard fm.fileExists(atPath: target.path) else {
            do { try ConfigStore.materialize(at: target) } catch {
                throw ResetError.writeFailed(reason: "\(error)", backup: nil)
            }
            return nil
        }
        let fresh = ConfigFile()
        do {
            let copy = try store.blockingReplaceUnusableFile(
                with: fresh, keepingCopyAt: backup.path, waitingUpTo: .seconds(2), source: "lodestar reset-config",
            )
            return URL(fileURLWithPath: copy)
        } catch let error as ConfigStore.Store.ReplaceError {
            switch error {
            case .fileIsUsable:
                break
            case let .copyFailed(failure):
                throw ResetError.backupFailed(file: name, reason: "\(failure)")
            case let .backupExists(path):
                throw ResetError.backupFailed(file: name, reason: "\(path) already exists")
            case let .storage(failure, copy):
                throw ResetError.writeFailed(reason: "\(failure)", backup: URL(fileURLWithPath: copy))
            case let .durabilityUnknown(_, copy):
                Log.error("config: reset, but not known to be durable")
                return URL(fileURLWithPath: copy)
            default:
                throw ResetError.writeFailed(reason: "\(error)", backup: nil)
            }
        } catch {
            throw ResetError.writeFailed(reason: "\(error)", backup: nil)
        }
        do {
            try fm.copyItem(at: target, to: backup)
        } catch {
            // stoic:allow(error-text-shown): ResetError is printed only by `lodestar reset-config` to the person's own terminal, where the Foundation sentence is what they should read, and no panel shows it.
            throw ResetError.backupFailed(file: name, reason: error.localizedDescription)
        }
        do {
            try store.blockingUpdate(waitingUpTo: .seconds(2), source: "lodestar reset-config") { $0 = fresh }
        } catch let error as ConfigStore.Store.UpdateError {
            if case .durabilityUnknown = error {
                return backup
            }
            throw ResetError.writeFailed(reason: "\(ConfigStore.editError(error, file: name, waited: 2))", backup: backup)
        } catch {
            throw ResetError.writeFailed(reason: "\(error)", backup: backup)
        }
        return backup
    }
}
