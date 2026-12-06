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
            case let .opens(id), let .joins(id): id
            }
        }

        public var joins: Bool {
            if case .joins = self {
                return true
            }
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
            .to(.down)
        case (.down, .held(true)), (.phrase, .held(true)):
            .stay
        case (.up, .held(false)):
            .stay
        case let (.unsure, .held(held)):
            .to(held ? .down : .up)
        case (.down, .held(false)), (.phrase, .held(false)):
            .to(.up)
        case let (.down, .summon(fresh)):
            .to(.phrase(fresh))
        case (.phrase, .summon), (.up, .summon), (.unsure, .summon):
            .stay
        case (.phrase, .grammarReset):
            .to(.down)
        case (.down, .grammarReset), (.up, .grammarReset), (.unsure, .grammarReset):
            .stay
        case (.down, .lost), (.phrase, .lost), (.up, .lost):
            .to(.unsure)
        case (.unsure, .lost):
            .stay
        }
    }

    public static func phrase(summoningIn state: LodePhase, fresh: Int) -> Phrase {
        if case let .phrase(id) = state {
            return .joins(id)
        }
        return .opens(fresh)
    }

    public func after(_ event: Event) -> LodePhase {
        if case let .to(next, _) = Self.transition(from: self, on: event) {
            return next
        }
        return self
    }
}
