import Foundation
import LodestarCore
import Stoic
import StoicFoundation

public struct ConfigWriteFailure: Error, Presentable {
    public let underlying: any Error

    public init(underlying: any Error) {
        self.underlying = underlying
    }

    public var presentation: Presentation {
        Presentation(
            Wording("lodestar.config.write", default: "Lodestar could not save the config."),
            recovery: .tryAgain,
        )
    }
}

extension Config.EditError: Presentable {
    public var presentation: Presentation {
        switch self {
        case let .unreadable(file):
            Presentation(
                Wording("lodestar.config.unreadable", default: "Lodestar could not read {file}.",
                        arguments: ["file": .text(file)]),
                recovery: .tryAgain,
            )
        case let .unparsed(detail):
            Presentation(
                Wording("lodestar.config.unparsed", default: "The config has a problem at {detail}. Fix it, then try again.",
                        arguments: ["detail": .text(detail)]),
                recovery: .nothing,
            )
        case let .invalid(detail):
            Presentation(
                Wording("lodestar.config.invalid", default: "That would make the config invalid: {detail}.",
                        arguments: ["detail": .text(detail)]),
                recovery: .changeInput(fields: []),
            )
        case .newer:
            Presentation(
                Wording("lodestar.config.newer", default: "A newer Lodestar wrote the config."),
                recovery: .updateApp,
            )
        case .busy:
            Presentation(
                Wording("lodestar.config.busy", default: "Another copy of Lodestar is saving the config."),
                recovery: .wait(until: nil),
            )
        case .storage:
            Presentation(
                Wording("lodestar.config.write", default: "Lodestar could not save the config."),
                recovery: .tryAgain,
            )
        }
    }
}

extension GraphJsonEditor.EditError: Presentable {
    public var presentation: Presentation {
        switch self {
        case let .blockedByLeaf(path):
            Presentation(
                Wording("lodestar.graph.leaf", default: "star {path} is already a destination.",
                        arguments: ["path": .text(path)]),
                recovery: .nothing,
            )
        case let .taken(path):
            Presentation(
                Wording("lodestar.graph.taken", default: "star {path} is already bound.",
                        arguments: ["path": .text(path)]),
                recovery: .nothing,
            )
        case let .missing(path):
            Presentation(
                Wording("lodestar.graph.missing", default: "star {path} is not in the config.",
                        arguments: ["path": .text(path)]),
                recovery: .nothing,
            )
        }
    }
}

extension WebJsonEditor.EditError: Presentable {
    public var presentation: Presentation {
        switch self {
        case .emptyName:
            Presentation(Wording("lodestar.web.empty-name", default: "A link needs a name."), recovery: .nothing)
        case .emptyPattern:
            Presentation(Wording("lodestar.web.empty-pattern", default: "A route needs a pattern."), recovery: .nothing)
        case let .taken(name, target):
            Presentation(
                Wording("lodestar.web.taken", default: "{name} is already {target}.",
                        arguments: ["name": .text(name), "target": .text(target)]),
                recovery: .nothing,
            )
        case let .missing(name):
            Presentation(
                Wording("lodestar.web.missing", default: "{name} is not in the config.",
                        arguments: ["name": .text(name)]),
                recovery: .nothing,
            )
        case let .blocked(path):
            Presentation(
                Wording("lodestar.web.blocked", default: "{path} in the config is not a section.",
                        arguments: ["path": .text(path)]),
                recovery: .nothing,
            )
        case .noProfile:
            Presentation(Wording("lodestar.web.no-profile", default: "Pick a profile. A route has to name one."),
                         recovery: .nothing)
        }
    }
}

public enum FailureWords {
    public static func sentence(for error: any Error, doing: String) -> String {
        guard let presented = error.presented() else {
            Log.warning(doing, ["error": "\(error)", "presented": "nothing, it was cancelled"])
            return "Lodestar stopped before it finished."
        }
        Log.error(doing, ["reference": presented.reference.description, "error": "\(error)"])
        return words(of: presented)
    }

    public static func sentence(forEdit error: any Error, doing: String) -> String {
        switch error {
        case let error as Config.EditError:
            switch error {
            case .unreadable, .busy, .storage: sentence(for: error, doing: doing)
            case .unparsed, .invalid, .newer: refusal(error, doing: doing)
            }
        case let error as GraphJsonEditor.EditError: refusal(error, doing: doing)
        case let error as WebJsonEditor.EditError: refusal(error, doing: doing)
        default: sentence(for: ConfigWriteFailure(underlying: error), doing: doing)
        }
    }

    private static func refusal(_ error: any Presentable, doing: String) -> String {
        guard let presented = error.presented() else { return sentence(for: error, doing: doing) }
        Log.info(doing, ["reference": presented.reference.description, "refused": presented.message.key])
        return words(of: presented)
    }

    private static func words(of presented: Presented) -> String {
        [String(localized: presented.message), recovery(presented.recovery)]
            .filter { !$0.isEmpty }.joined(separator: " ")
    }

    static func recovery(_ recovery: Recovery) -> String {
        switch recovery {
        case .tryAgain: "Try again."
        case .wait: "Try again in a little while."
        case .signInAgain: "Sign in again."
        case .changeInput: "Check what you entered."
        case .checkFirst: "Check before you try again."
        case .updateApp: "Update Lodestar."
        case .contactSupport: "If it keeps happening, send feedback with the reference."
        case .nothing: ""
        }
    }
}
