import Stoic

enum MeetingAccess: Lifecycle {
    static let name = "lodestar.meetings"

    enum Principal: Hashable, Sendable, Codable { case lodestar }

    struct State: Hashable, Sendable, Codable {
        enum Phase: String, Hashable, Sendable, Codable {
            case off
            case undecided
            case refused
            case open
        }

        var phase = Phase.off
        var primed = false
        var told = false
    }

    enum Event: String, Hashable, Sendable, Codable, CaseIterable {
        case switchedOff, undecided, refused, granted
    }

    enum Effect: String, Hashable, Sendable, Codable {
        case start, stop
        case watch
        case prime
        case tell
    }

    static func transition(from state: State, on event: Event) -> Step {
        var next = state
        var effects: [Effect] = []
        switch event {
        case .switchedOff:
            next.phase = .off
            next.primed = false
            next.told = false
            if state.phase != .off {
                effects.append(.stop)
            }
        case .undecided:
            next.phase = .undecided
            effects.append(.watch)
            if !state.primed {
                next.primed = true
                effects.append(.prime)
            }
        case .refused:
            next.phase = .refused
            if state.phase != .refused {
                effects.append(.stop)
            }
            effects.append(.watch)
            if !state.told {
                next.told = true
                effects.append(.tell)
            }
        case .granted:
            next.phase = .open
            next.told = false
            if state.phase != .open {
                effects.append(.start)
            }
        }
        return next == state ? .stay(effects: effects) : .to(next, effects: effects)
    }
}
