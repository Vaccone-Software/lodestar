import Foundation
import LodestarCore

public enum GraphTarget: Equatable {
    case app(String)
    case browserProfile(BrowserProfile)

    public var label: String {
        switch self {
        case let .app(name): name
        case let .browserProfile(profile):
            "\(profile.browser.label) (\(profile.display))"
        }
    }

    public var configValue: String {
        switch self {
        case let .app(name): name
        case let .browserProfile(profile): profile.reference
        }
    }
}

public final class GraphNode {
    public var children: [String: GraphNode] = [:]

    public init() {}
    public var target: GraphTarget?

    public static func build(from table: [String: ConfigValue], path: String,
                             problems: inout [String]) -> GraphNode
    {
        let node = GraphNode()
        let ordered = table.keys.sorted { ($0.count, $0) < ($1.count, $1) }
        for key in ordered {
            let value = table[key]!
            let lowered = key.lowercased()
            guard !lowered.isEmpty, lowered.allSatisfy(\.isLetter) else {
                problems.append("graph key '\(path)\(key)' must be letters — ignored")
                continue
            }
            if lowered.count == 1 {
                switch value {
                case let .string(raw):
                    let child = GraphNode()
                    child.target = parseTarget(raw, at: path + lowered, problems: &problems)
                    if child.target == nil {
                        continue
                    }
                    if node.children[lowered] != nil {
                        problems.append("graph '\(path)\(lowered)' is bound twice — keeping the first")
                        continue
                    }
                    node.children[lowered] = child
                case let .table(sub):
                    if node.children[lowered] != nil {
                        problems.append("graph '\(path)\(lowered)' is bound twice — keeping the first")
                        continue
                    }
                    let child = GraphNode.build(from: sub, path: path + lowered + ".",
                                                problems: &problems)
                    node.children[lowered] = child
                default:
                    problems.append("graph '\(path)\(lowered)' must be a string or a table — ignored")
                }
                continue
            }
            guard case let .string(raw) = value else {
                problems.append("graph '\(path)\(lowered)' — multi-letter keys take a target, not a table")
                continue
            }
            var cursor = node
            var walked = ""
            var blocked = false
            for ch in lowered.dropLast() {
                walked.append(ch)
                let next = cursor.children[String(ch)] ?? {
                    let made = GraphNode()
                    cursor.children[String(ch)] = made
                    return made
                }()
                if next.target != nil {
                    problems.append("graph '\(path)\(lowered)' is shadowed by leaf '\(path)\(walked)' — ignored")
                    blocked = true
                    break
                }
                cursor = next
            }
            if blocked {
                continue
            }
            let last = String(lowered.last!)
            if cursor.children[last] != nil {
                problems.append("graph '\(path)\(lowered)' is already bound by an earlier entry — ignored")
                continue
            }
            let child = GraphNode()
            child.target = parseTarget(raw, at: path + lowered, problems: &problems)
            if child.target != nil {
                cursor.children[last] = child
            }
        }
        node.prune()
        return node
    }

    func prune() {
        for (letter, child) in children {
            child.prune()
            if child.target == nil, child.children.isEmpty {
                children.removeValue(forKey: letter)
            }
        }
    }

    private static func parseTarget(_ raw: String, at path: String,
                                    problems: inout [String]) -> GraphTarget?
    {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else {
            problems.append("graph '\(path)' has an empty target — ignored")
            return nil
        }
        if let profile = BrowserProfile.parse(reference: trimmed) {
            return .browserProfile(profile)
        }
        for browser in Browser.allCases
            where trimmed.lowercased().hasPrefix("\(browser.rawValue):")
        {
            problems.append("graph '\(path)' names \(browser.label) but no profile — write \(browser.rawValue):Name")
            return nil
        }
        if trimmed.lowercased().hasPrefix("app:") {
            let name = String(trimmed.dropFirst("app:".count)).trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else {
                problems.append("graph '\(path)' has an empty target — ignored")
                return nil
            }
            return .app(name)
        }
        return .app(trimmed)
    }

    public enum Resolution {
        case leaf(GraphTarget)
        case deeper(GraphNode)
        case miss
    }

    public func resolve(_ letters: [String]) -> Resolution {
        var node = self
        for letter in letters {
            guard let next = node.children[letter.lowercased()] else { return .miss }
            node = next
        }
        if let target = node.target, node.children.isEmpty {
            return .leaf(target)
        }
        if node.children.isEmpty {
            return .miss
        }
        return .deeper(node)
    }

    public func leaves() -> [(chain: [String], target: GraphTarget)] {
        var found: [(chain: [String], target: GraphTarget)] = []
        func walk(_ node: GraphNode, path: [String]) {
            for letter in node.children.keys.sorted() {
                let child = node.children[letter]!
                let deeper = path + [letter]
                if let target = child.target, child.children.isEmpty {
                    found.append((deeper, target))
                } else {
                    walk(child, path: deeper)
                }
            }
        }
        walk(self, path: [])
        return found
    }

    public func chains(toAppNamed name: String) -> [[String]] {
        let lowered = name.lowercased()
        return leaves()
            .filter {
                if case let .app(app) = $0.target {
                    return app.lowercased() == lowered
                }; return false
            }
            .map(\.chain)
            .sorted { ($0.count, $0.joined()) < ($1.count, $1.joined()) }
    }

    public func chains(to target: GraphTarget) -> [[String]] {
        switch target {
        case let .app(name):
            chains(toAppNamed: name)
        case let .browserProfile(profile):
            leaves().filter {
                if case let .browserProfile(found) = $0.target {
                    return found.canonical == profile.canonical
                }
                return false
            }.map(\.chain)
        }
    }

    public func target(at letters: [String]) -> GraphTarget? {
        guard !letters.isEmpty, case let .leaf(target) = resolve(letters) else { return nil }
        return target
    }

    public func placeProblem(_ letters: [String]) -> String? {
        guard !letters.isEmpty else { return nil }
        for depth in 1 ... letters.count {
            let prefix = Array(letters[0 ..< depth])
            let shown = prefix.map { "[\($0)]" }.joined()
            switch resolve(prefix) {
            case let .leaf(target) where depth < letters.count:
                return "\(shown) opens \(target.label), so nothing can follow it"
            case .deeper where depth == letters.count:
                return "\(shown) leads to more letters, so add one"
            case .miss:
                return nil
            case .leaf, .deeper:
                continue
            }
        }
        return nil
    }

    public func chains(toBrowser browser: Browser, appNamed name: String,
                       aliasResolves: (String) -> Bool = { _ in false })
        -> [(chain: [String], target: GraphTarget)]
    {
        let lowered = name.lowercased()
        return leaves()
            .filter {
                switch $0.target {
                case let .app(app):
                    app.lowercased() == lowered || aliasResolves(app)
                case let .browserProfile(profile): profile.browser == browser
                }
            }
            .sorted { ($0.chain.count, $0.chain.joined()) < ($1.chain.count, $1.chain.joined()) }
    }

    public func guideRows() -> [(String, String)] {
        children.keys.sorted().map { key in
            let child = children[key]!
            if let target = child.target, child.children.isEmpty {
                return (key, target.label)
            }
            let letters = child.children.keys.sorted().joined(separator: " ")
            return (key, "→ \(letters)")
        }
    }
}
