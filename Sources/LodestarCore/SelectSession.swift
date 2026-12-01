import Stoic

public enum SelectSession {
    public enum State: Hashable, Sendable, CaseIterable, CustomStringConvertible {
        case closed
        case reading
        case lettering
        case rescanning
        case standing
        case relooking

        public var description: String {
            switch self {
            case .closed: "closed"
            case .reading: "reading"
            case .lettering: "lettering"
            case .rescanning: "rescanning"
            case .standing: "standing"
            case .relooking: "relooking"
            }
        }
    }

    public enum Event: Hashable, Sendable, CaseIterable, CustomStringConvertible {
        case read
        case letter
        case fired
        case looked
        case nothingToRead
        case close

        public var description: String {
            switch self {
            case .read: "read"
            case .letter: "letter"
            case .fired: "fired"
            case .looked: "looked"
            case .nothingToRead: "nothing to read"
            case .close: "close"
            }
        }
    }

    public static func transition(from state: State, on event: Event) -> Transition<State, Event> {
        switch (state, event) {
        case (_, .read):
            return .to(.reading)
        case (_, .letter):
            return .to(.lettering)
        case (.closed, .close):
            return .ignore
        case (_, .close):
            return .to(.closed)
        case (.reading, .fired), (.standing, .fired):
            return .to(.rescanning)
        case (.rescanning, .fired):
            return .stay
        case (.rescanning, .nothingToRead):
            return .to(.standing)
        case (_, .nothingToRead):
            return .invalid("nothing to read is the rescanning visit's own")
        case (.lettering, .fired), (.relooking, .fired):
            return .to(.relooking)
        case (.closed, .fired):
            return .ignore
        case (.relooking, .looked):
            return .to(.lettering)
        case (_, .looked):
            return .invalid("a look is the relooking visit's own")
        }
    }
}
