import Foundation
import LodestarText

public enum ControlVerb: Equatable {
    case go(query: [String], beside: Bool)
    case web(url: String, profile: String?)
    case layout(LayoutVerb)
    case breath(BreathVerb)
    case state
    case draft(DraftVerb)
    case transcribe(path: String, names: [String])
}

public enum DraftVerb: Equatable {
    case open(Draft.Door)
    case close
    case commit
    case state
    case type(String)
    case key(String, shift: Bool)
    case audio(String)
}

public enum LayoutVerb: Equatable {
    case undo, redo, flip
    case fill(beside: Bool)
    case index(Int)
}

public enum BreathVerb: Equatable {
    case go([String])
    case save([String])
    case delete([String])
}

public struct ControlError: Error, Equatable, CustomStringConvertible {
    public let message: String
    public init(_ message: String) {
        self.message = message
    }

    public var description: String {
        message
    }
}

public enum ControlParse {
    public static let maxIndex = 9

    public static func parse(_ arguments: [String]) -> Result<ControlVerb, ControlError> {
        var args = arguments
        guard let verb = args.first else { return .failure(ControlError("no verb")) }
        args.removeFirst()

        let beside = args.contains("--beside")
        args.removeAll { $0 == "--beside" }

        switch verb {
        case "go":
            let query = args.filter { !$0.hasPrefix("--") }
            guard !query.isEmpty else { return .failure(ControlError("go needs a chain or an app name")) }
            if let unknown = args.first(where: { $0.hasPrefix("--") }) {
                return .failure(ControlError("unknown option \(unknown)"))
            }
            return .success(.go(query: query, beside: beside))

        case "web":
            var profile: String?
            if let flag = args.firstIndex(of: "--profile") {
                guard flag + 1 < args.count else { return .failure(ControlError("--profile needs a value")) }
                profile = args[flag + 1]
                args.removeSubrange(flag ... (flag + 1))
            }
            guard let url = args.first(where: { !$0.hasPrefix("--") }) else {
                return .failure(ControlError("web needs a url"))
            }
            return .success(.web(url: url, profile: profile))

        case "layout":
            guard let which = args.first else {
                return .failure(ControlError("layout needs undo, redo, flip, fill, or index"))
            }
            switch which {
            case "undo": return .success(.layout(.undo))
            case "redo": return .success(.layout(.redo))
            case "flip": return .success(.layout(.flip))
            case "fill": return .success(.layout(.fill(beside: beside)))
            case "index":
                guard args.count > 1, let digit = Int(args[1]) else {
                    return .failure(ControlError("index needs a number 1…\(maxIndex)"))
                }
                guard digit >= 1, digit <= maxIndex else {
                    return .failure(ControlError("index must be 1…\(maxIndex)"))
                }
                return .success(.layout(.index(digit)))
            default: return .failure(ControlError("unknown layout verb '\(which)'"))
            }

        case "breath":
            if let unknown = args.first(where: { $0.hasPrefix("-") }) {
                return .failure(ControlError("unknown option \(unknown)"))
            }
            guard let head = args.first else { return .failure(ControlError("breath needs an address")) }
            switch head {
            case "save", "delete":
                let rest = Array(args.dropFirst())
                guard let chain = address(rest) else {
                    return .failure(ControlError("breath \(head) needs an address"))
                }
                return .success(.breath(head == "save" ? .save(chain) : .delete(chain)))
            default:
                guard let chain = address(args) else {
                    return .failure(ControlError("breath needs an address"))
                }
                return .success(.breath(.go(chain)))
            }

        case "state":
            return .success(.state)

        case "draft":
            guard let head = args.first else {
                return .failure(ControlError("draft needs speak, revise, close, commit, state, type, key, or audio"))
            }
            let rest = Array(args.dropFirst())
            switch head {
            case "speak": return .success(.draft(.open(.speak)))
            case "revise", "edit": return .success(.draft(.open(.edit)))
            case "close": return .success(.draft(.close))
            case "commit": return .success(.draft(.commit))
            case "state": return .success(.draft(.state))
            case "type":
                guard !rest.isEmpty else { return .failure(ControlError("draft type needs text")) }
                return .success(.draft(.type(rest.joined(separator: " "))))
            case "key":
                let shift = rest.contains("--shift")
                guard let name = rest.first(where: { !$0.hasPrefix("--") }) else {
                    return .failure(ControlError("draft key needs a key name"))
                }
                return .success(.draft(.key(name, shift: shift)))
            case "audio":
                guard let path = rest.first else { return .failure(ControlError("draft audio needs a file")) }
                return .success(.draft(.audio(path)))
            default:
                return .failure(ControlError("unknown draft verb '\(head)'"))
            }

        case "transcribe":
            var names: [String] = []
            while let flag = args.firstIndex(of: "--name") {
                guard flag + 1 < args.count, !args[flag + 1].hasPrefix("--") else {
                    return .failure(ControlError("--name needs a term"))
                }
                names.append(args[flag + 1])
                args.removeSubrange(flag ... (flag + 1))
            }
            if let unknown = args.first(where: { $0.hasPrefix("--") }) {
                return .failure(ControlError("unknown option \(unknown)"))
            }
            guard let path = args.first else { return .failure(ControlError("transcribe needs an audio file")) }
            guard args.count == 1 else { return .failure(ControlError("transcribe takes one file")) }
            return .success(.transcribe(path: path, names: names))

        default:
            return .failure(ControlError("unknown verb '\(verb)'"))
        }
    }

    public static func address(_ tokens: [String]) -> [String]? {
        let letters = tokens.filter { !$0.hasPrefix("--") }
            .flatMap { $0.map(String.init) }
            .map { $0.lowercased() }
        guard !letters.isEmpty else { return nil }
        return letters
    }
}
