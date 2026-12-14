import Foundation
import LodestarCore
import StoicJSON

public enum Json {
    public struct ParseError: Error, CustomStringConvertible {
        public let file: String
        public let line: Int?
        public let column: Int?
        public let message: String

        public init(file: String = Json.fileName, line: Int? = nil, column: Int? = nil, message: String) {
            self.file = file
            self.line = line
            self.column = column
            self.message = message
        }

        public var description: String {
            if let line, let column {
                return "\(file):\(line):\(column): \(message)"
            }
            return "\(file): \(message)"
        }
    }

    public static let fileName = "lodestar.json"

    public static var parseOptions: JSONParseOptions {
        ConfigStore.handEdited.parseOptions
    }

    public static func parse(_ text: String, file: String = Json.fileName) throws -> [String: ConfigValue] {
        var ignored: [String] = []
        return try parse(Array(text.utf8), file: file, problems: &ignored)
    }

    public static func parse(_ text: String, file: String = Json.fileName,
                             problems: inout [String]) throws -> [String: ConfigValue]
    {
        try parse(Array(text.utf8), file: file, problems: &problems)
    }

    public static func parse(_ bytes: [UInt8], file: String = Json.fileName,
                             problems: inout [String]) throws -> [String: ConfigValue]
    {
        let document: JSONDocument
        do {
            document = try JSONDocument(parsing: bytes, options: parseOptions)
        } catch {
            throw ParseError(file: file, line: error.location.line, column: error.location.column,
                             message: error.message)
        }
        guard case .object = document.value else {
            let start = document.range.start
            throw ParseError(file: file, line: start.line, column: start.column,
                             message: "the top level must be an object")
        }
        return tree(of: document.value, problems: &problems) ?? [:]
    }

    public static func tree(of value: JSONValue, problems: inout [String]) -> [String: ConfigValue]? {
        guard case let .object(object) = value else { return nil }
        return convertTable(object, at: [], problems: &problems)
    }

    public static func parseFragment(_ text: String) -> ConfigValue {
        var ignored: [String] = []
        if let document = try? JSONDocument(parsing: text, options: .strict),
           let value = convert(document.value, at: [], problems: &ignored)
        {
            return value
        }
        return .string(text)
    }

    static func value(_ value: JSONValue) -> ConfigValue? {
        var ignored: [String] = []
        return convert(value, at: [], problems: &ignored)
    }

    private static func convertTable(_ object: JSONObject, at path: [String],
                                     problems: inout [String]) -> [String: ConfigValue]
    {
        var out: [String: ConfigValue] = [:]
        for member in object {
            if let converted = convert(member.value, at: path + [member.key], problems: &problems) {
                out[member.key] = converted
            }
        }
        return out
    }

    private static func convert(_ value: JSONValue, at path: [String],
                                problems: inout [String]) -> ConfigValue?
    {
        let address = path.isEmpty ? "the value" : path.joined(separator: ".")
        switch value {
        case let .bool(bool):
            return .bool(bool)
        case let .number(number):
            guard let double = number.double, double.isFinite else {
                problems.append("\(address) is not a finite number — ignored")
                return nil
            }
            if double.rounded() == double, abs(double) < 1e15 {
                return .int(Int(double))
            }
            return .double(double)
        case let .string(string):
            return .string(string)
        case let .object(object):
            return .table(convertTable(object, at: path, problems: &problems))
        case .array:
            problems.append("\(address) is a list — this config has no lists, so it was ignored")
            return nil
        case .null:
            return nil
        }
    }

    private static let sectionOrder = ["$schema", "version"] + ConfigStore.sectionOrder

    public static func emit(_ root: [String: ConfigValue]) -> String {
        var lines = ["{"]
        let known = sectionOrder.filter { root[$0] != nil }
        let unknown = root.keys.filter { !sectionOrder.contains($0) }.sorted()
        let keys = known + unknown
        for (index, key) in keys.enumerated() {
            let comma = index == keys.count - 1 ? "" : ","
            lines.append(contentsOf: emitValue(root[key]!, key: key, indent: 1, comma: comma))
        }
        lines.append("}")
        return lines.joined(separator: "\n") + "\n"
    }

    private static func emitValue(_ value: ConfigValue, key: String?, indent: Int, comma: String) -> [String] {
        let pad = String(repeating: "  ", count: indent)
        let label = key.map { "\(escape($0)): " } ?? ""
        switch value {
        case let .table(table):
            if table.isEmpty {
                return ["\(pad)\(label){}\(comma)"]
            }
            var lines = ["\(pad)\(label){"]
            let keys = table.keys.sorted()
            for (index, child) in keys.enumerated() {
                let childComma = index == keys.count - 1 ? "" : ","
                lines.append(contentsOf: emitValue(table[child]!, key: child, indent: indent + 1, comma: childComma))
            }
            lines.append("\(pad)}\(comma)")
            return lines
        case let .string(string):
            return ["\(pad)\(label)\(escape(string))\(comma)"]
        case let .bool(bool):
            return ["\(pad)\(label)\(bool)\(comma)"]
        case let .int(int):
            return ["\(pad)\(label)\(int)\(comma)"]
        case let .double(double):
            guard double.isFinite else {
                Log.error("json: refusing to emit a non-finite number", ["key": key ?? "?"])
                return ["\(pad)\(label)null\(comma)"]
            }
            if double.rounded() == double, abs(double) < 1e15 {
                return ["\(pad)\(label)\(Int(double))\(comma)"]
            }
            return ["\(pad)\(label)\(double)\(comma)"]
        }
    }

    public static func emitFragment(_ value: ConfigValue) -> String {
        switch value {
        case .table:
            let lines = emitValue(value, key: nil, indent: 0, comma: "")
            return lines.joined(separator: "\n")
        case let .string(string): return escape(string)
        case let .bool(bool): return "\(bool)"
        case let .int(int): return "\(int)"
        case let .double(double):
            guard double.isFinite else { return "null" }
            if double.rounded() == double, abs(double) < 1e15 {
                return "\(Int(double))"
            }
            return "\(double)"
        }
    }

    private static func escape(_ string: String) -> String {
        var out = "\""
        for ch in string.unicodeScalars {
            switch ch {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\t": out += "\\t"
            case "\r": out += "\\r"
            default:
                if ch.value < 0x20 {
                    out += String(format: "\\u%04x", ch.value)
                } else {
                    out.unicodeScalars.append(ch)
                }
            }
        }
        return out + "\""
    }

    public static func merged(defaults: [String: ConfigValue],
                              overlay: [String: ConfigValue]) -> [String: ConfigValue]
    {
        var out = defaults
        for (key, value) in overlay {
            if case let .table(overlayTable) = value,
               case let .table(defaultTable)? = defaults[key]
            {
                out[key] = .table(merged(defaults: defaultTable, overlay: overlayTable))
            } else {
                out[key] = value
            }
        }
        return out
    }

    public static func setting(_ root: [String: ConfigValue], path: [String],
                               to value: ConfigValue) -> [String: ConfigValue]?
    {
        guard let head = path.first else { return nil }
        var out = root
        if path.count == 1 {
            out[head] = value
            return out
        }
        let child: [String: ConfigValue]
        switch root[head] {
        case let .table(table): child = table
        case nil: child = [:]
        default: return nil
        }
        guard let updated = setting(child, path: Array(path.dropFirst()), to: value) else { return nil }
        out[head] = .table(updated)
        return out
    }

    public enum Removal: Equatable {
        case removed([String: ConfigValue])
        case absent
        case blocked(String)
    }

    public static func removing(_ root: [String: ConfigValue], path: [String]) -> Removal {
        removing(root, path: path, walked: [])
    }

    public static func removingEntry(_ root: [String: ConfigValue],
                                     path: [String]) -> [String: ConfigValue]
    {
        guard let last = path.last?.lowercased() else { return root }
        let parentPath = Array(path.dropLast())
        guard let parent = root.value(at: parentPath)?.table else { return root }
        let doomed = parent.keys.filter { $0.lowercased() == last }
        guard !doomed.isEmpty else { return root }
        var updated = parent
        for key in doomed {
            updated.removeValue(forKey: key)
        }
        return setting(root, path: parentPath, to: .table(updated)) ?? root
    }

    public static func settingEntry(_ root: [String: ConfigValue], path: [String],
                                    to value: ConfigValue) -> [String: ConfigValue]?
    {
        setting(removingEntry(root, path: path), path: path, to: value)
    }

    private static func removing(_ root: [String: ConfigValue], path: [String],
                                 walked: [String]) -> Removal
    {
        guard let head = path.first, let existing = root[head] else { return .absent }
        var out = root
        if path.count == 1 {
            out.removeValue(forKey: head)
            return .removed(out)
        }
        guard case let .table(table) = existing else {
            return .blocked((walked + [head]).joined(separator: "."))
        }
        switch removing(table, path: Array(path.dropFirst()), walked: walked + [head]) {
        case let .removed(updated):
            if updated.isEmpty {
                out.removeValue(forKey: head)
            } else {
                out[head] = .table(updated)
            }
            return .removed(out)
        case .absent: return .absent
        case let .blocked(where_): return .blocked(where_)
        }
    }
}
