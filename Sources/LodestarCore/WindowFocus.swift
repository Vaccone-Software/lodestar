import CoreGraphics
import Stoic

extension WindowModel {
    /// Which window has the focus, as the model last heard it: a window it
    /// knows, or only the app in front when that app named none (Finder
    /// over the desktop, an app between windows) or has not answered yet.
    ///
    /// The model used to keep a bare optional id and change it only when a
    /// window was named, so an app that named none left the focus on the
    /// window of the app before it: lenses opened on the wrong app and the
    /// focus outline stayed where the hand had left.
    public enum Focus: Hashable, Sendable {
        /// No window known to be focused. The pid is the app in front when
        /// one has been heard of, nil before anything has.
        case unknown(pid: pid_t?)
        /// This window, of this app, has the focus.
        case known(CGWindowID, pid: pid_t)

        public enum Event: Hashable, Sendable {
            /// An app came to the front. Its own focused window, if any, is
            /// being asked for.
            case activated(pid_t)
            /// The app in front named this window as its focused one, and no
            /// later notice has spoken since. (The model checks both before
            /// it sends this.)
            case focused(CGWindowID, pid: pid_t)
            /// The app in front answered, and named no focused window.
            case namesNone(pid_t)
            /// The window died.
            case buried(CGWindowID)
        }

        /// The focused window's id, when one is known.
        public var id: CGWindowID? {
            if case .known(let id, _) = self { return id }
            return nil
        }

        /// Whether the model takes an app's word: a focused window, or none,
        /// is the focus only when the app saying it is the one in front. A
        /// background app's focus notice tracks its window and moves nothing.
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
            // The app whose window is focused coming to the front again
            // leaves its window focused.
            case (.known(_, let pid), .activated(let front)) where pid == front:
                return .stay
            case (.unknown(let pid), .activated(let front)) where pid == front:
                return .stay
            // Any other app in front: its window is not known until it says.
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
