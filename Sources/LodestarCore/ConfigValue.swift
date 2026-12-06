import Foundation

public enum ConfigValue: Equatable, Sendable {
    case string(String)
    case int(Int)
    case double(Double)
    case bool(Bool)
    case table([String: ConfigValue])

    public var string: String? {
        if case let .string(v) = self {
            return v
        }; return nil
    }

    public var int: Int? {
        if case let .int(v) = self {
            return v
        }; return nil
    }

    public var bool: Bool? {
        if case let .bool(v) = self {
            return v
        }; return nil
    }

    public var table: [String: ConfigValue]? {
        if case let .table(v) = self {
            return v
        }; return nil
    }

    public var double: Double? {
        switch self {
        case let .double(v): v
        case let .int(v): Double(v)
        default: nil
        }
    }
}

public extension [String: ConfigValue] {
    func value(at path: [String]) -> ConfigValue? {
        var current: ConfigValue = .table(self)
        for hop in path {
            guard let table = current.table, let next = table[hop] else { return nil }
            current = next
        }
        return current
    }
}
