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
            .to(.reading)
        case (_, .letter):
            .to(.lettering)
        case (.closed, .close):
            .ignore
        case (_, .close):
            .to(.closed)
        case (.reading, .fired), (.standing, .fired):
            .to(.rescanning)
        case (.rescanning, .fired):
            .stay
        case (.rescanning, .nothingToRead):
            .to(.standing)
        case (_, .nothingToRead):
            .invalid("nothing to read is the rescanning visit's own")
        case (.lettering, .fired), (.relooking, .fired):
            .to(.relooking)
        case (.closed, .fired):
            .ignore
        case (.relooking, .looked):
            .to(.lettering)
        case (_, .looked):
            .invalid("a look is the relooking visit's own")
        }
    }
}
