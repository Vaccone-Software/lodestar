import Stoic

public enum LodePhase: Hashable, Sendable {
    case up
    case down
    case phrase(Int)
    case unsure

    public enum Event: Hashable, Sendable {
        case held(Bool)
        case summon(fresh: Int)
        case grammarReset
        case lost
    }

    public enum Phrase: Hashable, Sendable {
        case opens(Int)
        case joins(Int)

        public var id: Int {
            switch self {
            case .opens(let id), .joins(let id): return id
            }
        }

        public var joins: Bool {
            if case .joins = self { return true }
            return false
        }
    }

    public static func isFreshHold(from state: LodePhase, held: Bool, shiftChanged: Bool) -> Bool {
        guard held else { return false }
        switch state {
        case .up: return true
        case .unsure: return !shiftChanged
        case .down, .phrase: return false
        }
    }

    public static func transition(from state: LodePhase, on event: Event) -> Transition<LodePhase, Event> {
        switch (state, event) {
        case (.up, .held(true)):
            return .to(.down)
        case (.down, .held(true)), (.phrase, .held(true)):
            return .stay
        case (.up, .held(false)):
            return .stay
        case (.unsure, .held(let held)):
            return .to(held ? .down : .up)
        case (.down, .held(false)), (.phrase, .held(false)):
            return .to(.up)
        case (.down, .summon(let fresh)):
            return .to(.phrase(fresh))
        case (.phrase, .summon), (.up, .summon), (.unsure, .summon):
            return .stay
        case (.phrase, .grammarReset):
            return .to(.down)
        case (.down, .grammarReset), (.up, .grammarReset), (.unsure, .grammarReset):
            return .stay
        case (.down, .lost), (.phrase, .lost), (.up, .lost):
            return .to(.unsure)
        case (.unsure, .lost):
            return .stay
        }
    }

    public static func phrase(summoningIn state: LodePhase, fresh: Int) -> Phrase {
        if case .phrase(let id) = state { return .joins(id) }
        return .opens(fresh)
    }

    public func after(_ event: Event) -> LodePhase {
        if case .to(let next, _) = Self.transition(from: self, on: event) { return next }
        return self
    }
}
