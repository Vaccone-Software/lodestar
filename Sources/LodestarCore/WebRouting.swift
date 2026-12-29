import Foundation

public enum WebRouting {
    public static func isDomainLike(_ input: String) -> Bool {
        let trimmed = input.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, !trimmed.contains(" ") else { return false }
        if hasScheme(trimmed) {
            return true
        }
        guard let host = trimmed.split(separator: "/").first else { return false }
        if let port = host.split(separator: ":").dropFirst().first,
           !port.isEmpty, port.allSatisfy(\.isNumber)
        {
            return true
        }
        if isLocal(host: String(host)) {
            return true
        }
        return host.contains(".") && !host.hasPrefix(".") && !host.hasSuffix(".")
    }

    public static func normalize(_ input: String) -> String {
        let trimmed = input.trimmingCharacters(in: .whitespaces)
        if hasScheme(trimmed) {
            return trimmed
        }
        let host = bareHost(of: trimmed)
        let local = isLocal(host: host) || !host.contains(".")
        return (local ? "http://" : "https://") + trimmed
    }

    private static func hasScheme(_ text: String) -> Bool {
        let lowered = text.lowercased()
        return lowered.hasPrefix("http://") || lowered.hasPrefix("https://")
    }

    public static func host(of input: String) -> String? {
        let normalized = normalize(input)
        if let url = URL(string: normalized), let host = url.host?.lowercased(), !host.isEmpty {
            return host
        }
        var stripped = input.trimmingCharacters(in: .whitespaces)
        for scheme in ["https://", "http://"] where stripped.lowercased().hasPrefix(scheme) {
            stripped = String(stripped.dropFirst(scheme.count))
        }
        let bare = bareHost(of: stripped)
        return bare.isEmpty ? nil : bare
    }

    private static func bareHost(of input: String) -> String {
        let head = String(input.split(separator: "/").first ?? "")
        return String(head.split(separator: ":").first ?? "").lowercased()
    }

    static func isLocal(host: String) -> Bool {
        let bare = bareHost(of: host)
        if ["localhost", "127.0.0.1", "0.0.0.0", "::1", "[::1]"].contains(bare) {
            return true
        }
        for suffix in [".local", ".localhost", ".test"] where bare.hasSuffix(suffix) {
            return true
        }
        return isPrivateIPv4(bare)
    }

    private static func isPrivateIPv4(_ host: String) -> Bool {
        let parts = host.split(separator: ".").map(String.init)
        guard parts.count == 4, parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) }),
              let first = Int(parts[0]), let second = Int(parts[1]) else { return false }
        switch first {
        case 10: return true
        case 172: return (16 ... 31).contains(second)
        case 192: return second == 168
        default: return false
        }
    }

    public static func route(_ input: String, routes: [String: String]) -> String? {
        routePattern(input, routes: routes).flatMap { routes[$0] }
    }

    public static func routePattern(_ input: String, routes: [String: String]) -> String? {
        let lowered = input.lowercased()
        var best: String?
        for pattern in routes.keys {
            guard matches(pattern.lowercased(), in: lowered) else { continue }
            if let current = best,
               pattern.count < current.count || (pattern.count == current.count && pattern >= current)
            {
                continue
            }
            best = pattern
        }
        return best
    }

    private static func matches(_ pattern: String, in input: String) -> Bool {
        guard input.contains(pattern) else { return false }
        let wanted = withoutScheme(pattern)
        guard !wanted.hasPrefix("/"), wanted.split(separator: "/").first?.contains(".") == true else { return true }
        let places = input.split(whereSeparator: \.isWhitespace).map(String.init).filter(isDomainLike)
        return places.isEmpty || places.contains { isSite(wanted.drop { $0 == "." }, of: withoutScheme($0)) }
    }

    private static func isSite(_ site: Substring, of address: String) -> Bool {
        let authorityEnd = address.firstIndex { "/?#".contains($0) } ?? address.endIndex
        let place = address[..<authorityEnd].lastIndex(of: "@").map { address[address.index(after: $0)...] } ?? address[...]
        let hostEnd = authorityEnd
        var from = place.startIndex
        while let found = place.range(of: site, range: from ..< place.endIndex), found.lowerBound < hostEnd {
            let startsLabel = found.lowerBound == place.startIndex || place[place.index(before: found.lowerBound)] == "."
            let cutsLabel = found.upperBound < hostEnd && isInLabel(place[found.upperBound]) && site.last.map(isInLabel) == true
            if startsLabel, !cutsLabel {
                return true
            }
            from = place.index(after: found.lowerBound)
        }
        return false
    }

    private static func isInLabel(_ character: Character) -> Bool {
        character.isLetter || character.isNumber || character == "-"
    }

    private static func withoutScheme(_ text: String) -> String {
        for scheme in ["https://", "http://"] where text.hasPrefix(scheme) {
            return String(text.dropFirst(scheme.count))
        }
        return text
    }

    public static func searchURL(template: String, query: String) -> String {
        let encoded = query.trimmingCharacters(in: .whitespaces)
            .addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)?
            .replacingOccurrences(of: "&", with: "%26")
            .replacingOccurrences(of: "+", with: "%2B") ?? ""
        if template.contains("%s") {
            return template.replacingOccurrences(of: "%s", with: encoded)
        }
        return template + encoded
    }
}
