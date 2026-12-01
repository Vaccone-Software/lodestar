import CoreGraphics
import Stoic

extension WindowModel {
    public enum Focus: Hashable, Sendable {
        case unknown(pid: pid_t?)
        case known(CGWindowID, pid: pid_t)

        public enum Event: Hashable, Sendable {
            case activated(pid_t)
            case focused(CGWindowID, pid: pid_t)
            case namesNone(pid_t)
            case buried(CGWindowID)
        }

        public var id: CGWindowID? {
            if case .known(let id, _) = self { return id }
            return nil
        }

        public static func admits(_ event: Event, front: pid_t?) -> Bool {
            switch event {
            case .focused(_, let pid), .namesNone(let pid):
                return front == pid
            case .activated, .buried:
                return true
            }
        }

        public static func transition(from state: Focus, on event: Event) -> Transition<Focus, Event> {
            switch (state, event) {
            case (.known(_, let pid), .activated(let front)) where pid == front:
                return .stay
            case (.unknown(let pid), .activated(let front)) where pid == front:
                return .stay
            case (_, .activated(let front)):
                return .to(.unknown(pid: front))
            case (_, .focused(let id, let pid)):
                return state == .known(id, pid: pid) ? .stay : .to(.known(id, pid: pid))
            case (_, .namesNone(let pid)):
                return state == .unknown(pid: pid) ? .stay : .to(.unknown(pid: pid))
            case (.known(let focused, let pid), .buried(let id)) where focused == id:
                return .to(.unknown(pid: pid))
            case (_, .buried):
                return .stay
            }
        }
    }
}
