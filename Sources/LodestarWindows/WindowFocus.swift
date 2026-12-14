import CoreGraphics
import Stoic

public extension WindowModel {
    enum Focus: Hashable, Sendable {
        case unknown(pid: pid_t?)
        case known(CGWindowID, pid: pid_t)

        public enum Event: Hashable, Sendable {
            case activated(pid_t)
            case focused(CGWindowID, pid: pid_t)
            case namesNone(pid_t)
            case buried(CGWindowID)
        }

        public var id: CGWindowID? {
            if case let .known(id, _) = self {
                return id
            }
            return nil
        }

        public static func admits(_ event: Event, front: pid_t?) -> Bool {
            switch event {
            case let .focused(_, pid), let .namesNone(pid):
                front == pid
            case .activated, .buried:
                true
            }
        }

        public static func transition(from state: Focus, on event: Event) -> Transition<Focus, Event> {
            switch (state, event) {
            case let (.known(_, pid), .activated(front)) where pid == front:
                .stay
            case let (.unknown(pid), .activated(front)) where pid == front:
                .stay
            case let (_, .activated(front)):
                .to(.unknown(pid: front))
            case let (_, .focused(id, pid)):
                state == .known(id, pid: pid) ? .stay : .to(.known(id, pid: pid))
            case let (_, .namesNone(pid)):
                state == .unknown(pid: pid) ? .stay : .to(.unknown(pid: pid))
            case let (.known(focused, pid), .buried(id)) where focused == id:
                .to(.unknown(pid: pid))
            case (_, .buried):
                .stay
            }
        }
    }
}
