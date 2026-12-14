import Foundation
import LodestarCore

public enum WebJsonEditor {
    public enum EditError: Error, Equatable, CustomStringConvertible {
        case emptyName
        case emptyPattern
        case taken(name: String, target: String)
        case missing(String)
        case blocked(String)
        case noProfile

        public var description: String {
            switch self {
            case .emptyName: "a link needs a name"
            case .emptyPattern: "a route needs a pattern"
            case let .taken(name, target): "\(name) is already \(target)"
            case let .missing(name): "\(name) is not in the config"
            case let .blocked(path): "\(path) in the config is not a section"
            case .noProfile: "pick a profile — a route has to name one"
            }
        }
    }

    public static func normalizeName(_ raw: String) -> String {
        String(raw.lowercased().filter {
            ($0.isASCII && ($0.isLetter || $0.isNumber)) || $0 == "-"
        })
    }

    public static func normalizePattern(_ raw: String) -> String {
        raw.lowercased().split(separator: " ", omittingEmptySubsequences: true)
            .joined(separator: " ")
    }

    public static func suggestedName(for url: String) -> String {
        normalizeName(String(host(of: url).split(separator: ".").first ?? ""))
    }

    public static func suggestedPattern(for url: String) -> String {
        normalizePattern(host(of: url))
    }

    public static func suggestedPattern(forSearch query: String) -> String {
        normalizePattern(String(query.split(separator: " ").first ?? ""))
    }

    private static func host(of url: String) -> String {
        var host = url.trimmingCharacters(in: .whitespaces).lowercased()
        for scheme in ["https://", "http://"] where host.hasPrefix(scheme) {
            host = String(host.dropFirst(scheme.count))
        }
        host = String(host.split(separator: "/").first ?? "")
        host = String(host.split(separator: ":").first ?? "")
        if host.hasPrefix("www.") {
            host = String(host.dropFirst(4))
        }
        return host
    }

    public static func nameProblem(_ name: String, url: String,
                                   existing: [Config.WebLink]) -> String?
    {
        let key = normalizeName(name)
        if key.isEmpty {
            return EditError.emptyName.description
        }
        guard let clash = existing.first(where: { $0.name == key }) else { return nil }
        if WebRouting.normalize(clash.url) == WebRouting.normalize(url) {
            return "\(key) already points here"
        }
        return EditError.taken(name: key, target: clash.url).description
    }

    public static func patternProblem(_ pattern: String, profileKey: String?,
                                      existing: [String: String]) -> String?
    {
        let key = normalizePattern(pattern)
        if key.isEmpty {
            return EditError.emptyPattern.description
        }
        guard let profileKey, !profileKey.isEmpty else { return EditError.noProfile.description }
        if let clash = existing[key] {
            return clash == profileKey
                ? "\(key) already goes to \(profileKey)"
                : EditError.taken(name: key, target: clash).description
        }
        return nil
    }

    public static func addingLink(name: String, url: String, profileKey: String?,
                                  in root: [String: ConfigValue]) throws -> [String: ConfigValue]
    {
        let key = normalizeName(name)
        guard !key.isEmpty else { throw EditError.emptyName }
        var links = try table(at: "links", in: root)
        if let clash = links.first(where: { $0.key.lowercased() == key }) {
            throw EditError.taken(name: key,
                                  target: clash.value.table?["url"]?.string ?? "bound")
        }
        var entry: [String: ConfigValue] = [
            "url": .string(url.trimmingCharacters(in: .whitespaces)),
        ]
        if let profileKey, !profileKey.isEmpty {
            entry["profile"] = .string(profileKey)
        }
        links[key] = .table(entry)
        return try writing(links, to: "links", in: root)
    }

    public static func removingLink(name: String,
                                    in root: [String: ConfigValue]) throws -> [String: ConfigValue]
    {
        let key = normalizeName(name)
        var links = try table(at: "links", in: root)
        guard let existing = links.first(where: { $0.key.lowercased() == key }) else {
            throw EditError.missing(key)
        }
        links.removeValue(forKey: existing.key)
        return try writing(links, to: "links", in: root)
    }

    public static func addingRoute(pattern: String, profileKey: String,
                                   in root: [String: ConfigValue]) throws -> [String: ConfigValue]
    {
        let key = normalizePattern(pattern)
        guard !key.isEmpty else { throw EditError.emptyPattern }
        guard !profileKey.isEmpty else { throw EditError.noProfile }
        var routes = try table(at: "routes", in: root)
        if let clash = routes.first(where: { $0.key.lowercased() == key }) {
            throw EditError.taken(name: key, target: clash.value.string ?? "bound")
        }
        routes[key] = .string(profileKey)
        return try writing(routes, to: "routes", in: root)
    }

    public static func removingRoute(pattern: String,
                                     in root: [String: ConfigValue]) throws -> [String: ConfigValue]
    {
        let key = normalizePattern(pattern)
        var routes = try table(at: "routes", in: root)
        guard let existing = routes.first(where: { $0.key.lowercased() == key }) else {
            throw EditError.missing(key)
        }
        routes.removeValue(forKey: existing.key)
        return try writing(routes, to: "routes", in: root)
    }

    private static func table(at key: String,
                              in root: [String: ConfigValue]) throws -> [String: ConfigValue]
    {
        guard let existing = root["web"]?.table?[key] else { return [:] }
        guard let table = existing.table else { throw EditError.blocked("web.\(key)") }
        return table
    }

    private static func writing(_ table: [String: ConfigValue], to key: String,
                                in root: [String: ConfigValue]) throws -> [String: ConfigValue]
    {
        let path = ["web", key]
        let updated: [String: ConfigValue]? = if table.isEmpty {
            switch Json.removing(root, path: path) {
            case let .removed(pruned): pruned
            case .absent: root
            case .blocked: nil
            }
        } else {
            Json.setting(root, path: path, to: .table(table))
        }
        guard let updated else { throw EditError.blocked("web") }
        return updated
    }
}
