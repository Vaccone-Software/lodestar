import Foundation

public struct Walk: Equatable {
    public enum Door: String, CaseIterable, Codable, Equatable {
        case write
        case switcher = "switch"
        case keep
        case speak

        public var name: String {
            switch self {
            case .write: "Write"
            case .switcher: "Switch"
            case .keep: "Keep"
            case .speak: "Speak"
            }
        }
    }

    public struct GraphChoice: Equatable {
        public let path: String
        public let label: String

        public init(path: String, label: String) {
            self.path = path
            self.label = label
        }
    }

    public enum Step: Equatable {
        case launcher
        case graphOffer([StarterGraph.Proposal])
        case graphGo(options: [GraphChoice])
        case typo
        case fix
        case grammar(engine: String)
        case copy
        case strip
        case draft
        case land
        case done
    }

    public enum Signal: Equatable {
        case launcherPick
        case assent
        case pass
        case graphSummon
        case editorMarked
        case editorFixed
        case clipCopied
        case draftLanded
        case hintsEnded
        case webBarOpened
        case clipboardOpened
        case cheatOpened
        case draftOpened
        case selectEnded
        case commandsOpened
        case scrollEnded
        case besideSummon
        case placeJumped
        case lettersOpened
        case layoutsOpened
    }

    public enum Effect: Equatable {
        case acceptProposals([StarterGraph.Proposal])
        case chooseEngine(String)
        case stepChanged
        case completed
    }

    public let door: Door
    public private(set) var step: Step
    private let proposals: [StarterGraph.Proposal]
    private let existing: [GraphChoice]
    private let grammar: String?

    private var plan: [Step] {
        switch door {
        case .switcher:
            var steps: [Step] = [.launcher]
            if !proposals.isEmpty {
                steps.append(.graphOffer(proposals))
            }
            let options = existing.isEmpty ? Self.choices(from: proposals) : existing
            if !options.isEmpty {
                steps.append(.graphGo(options: options))
            }
            return steps
        case .write:
            return [.typo, .fix] + (grammar.map { [.grammar(engine: $0)] } ?? [])
        case .keep:
            return [.copy, .strip]
        case .speak:
            return [.draft, .land]
        }
    }

    public var stepIndex: Int {
        if step == .done {
            return plan.count
        }
        return plan.firstIndex { Self.sameKind($0, step) } ?? 0
    }

    public var progress: (position: Int, total: Int) {
        (min(stepIndex + 1, plan.count), plan.count)
    }

    public var isDone: Bool {
        step == .done
    }

    public init(door: Door, proposals: [StarterGraph.Proposal] = [], existing: [GraphChoice] = [],
                grammar: String? = nil, resumeAt index: Int = 0)
    {
        self.door = door
        self.proposals = proposals
        self.existing = existing
        self.grammar = grammar
        step = .done
        let plan = plan
        step = index < plan.count ? plan[max(0, index)] : .done
    }

    public var owedOnResume: [Effect] {
        isDone ? [.completed] : []
    }

    private static func sameKind(_ a: Step, _ b: Step) -> Bool {
        switch (a, b) {
        case (.graphOffer, .graphOffer), (.graphGo, .graphGo), (.grammar, .grammar): true
        default: a == b
        }
    }

    private static func choices(from proposals: [StarterGraph.Proposal]) -> [GraphChoice] {
        proposals.map { GraphChoice(path: $0.letter, label: $0.app) }
    }

    public mutating func handle(_ signal: Signal) -> [Effect] {
        if signal == .pass {
            return pass()
        }
        switch (step, signal) {
        case (.launcher, .launcherPick),
             (.graphGo, .graphSummon),
             (.typo, .editorMarked),
             (.fix, .editorFixed),
             (.copy, .clipCopied),
             (.strip, .clipboardOpened),
             (.draft, .draftOpened),
             (.land, .draftLanded):
            return advance()
        case let (.graphOffer(offered), .assent):
            step = .graphGo(options: Self.choices(from: offered))
            return [.acceptProposals(offered), .stepChanged]
        case let (.grammar(engine), .assent):
            return [.chooseEngine(engine)] + advance()
        default:
            return []
        }
    }

    private mutating func pass() -> [Effect] {
        if case .graphOffer = step, existing.isEmpty {
            step = .done
            return [.stepChanged, .completed]
        }
        if case .graphOffer = step {
            step = .graphGo(options: existing)
            return [.stepChanged]
        }
        return advance()
    }

    private mutating func advance() -> [Effect] {
        guard step != .done else { return [] }
        let next = stepIndex + 1
        let plan = plan
        if next < plan.count {
            step = plan[next]
            return [.stepChanged]
        }
        step = .done
        return [.stepChanged, .completed]
    }
}
