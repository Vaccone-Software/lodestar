import Stoic

/// Where select's session stands, as the machine its work belongs to.
///
/// A session is opened at one of select's doors and ends at exit. While it
/// reads the screen, the pixel sensor, the accessibility walk and (at the
/// click door) the tree's pressables are its work: they start with the
/// visit and end with it, so what they find lands only in the session that
/// asked. A session opened over another, a sticky rescan, a close: each is a
/// new visit, and the work of the one before is dropped whole.
///
/// What the sensors build is not the state. The world they read (nothing
/// yet, the tree, the recognizer's fast sketch, its accurate pass) and the
/// anchor that pins it change while one piece of work runs: the accurate
/// pass lands after the fast one, and the walk keeps grounding a copy after
/// the anchor has frozen the words. A move between them here would restart
/// the very sensors that are still to answer. They are the controller's
/// data, read inside the visit.
public enum SelectSession {
    public enum State: Hashable, Sendable, CaseIterable, CustomStringConvertible {
        /// No session.
        case closed
        /// A session at the anchor, click or aim door: the screen is read
        /// while it stands.
        case reading
        /// The editor's lens: its marks are lettered, and no screen is read.
        case lettering
        /// The sticky click door fired: a beat for the app to answer the
        /// click, then the next session over the glass this one leaves.
        case rescanning
        /// The lens fixed a mark: once the field settles its marks are read
        /// again and lettered afresh.
        case relooking

        public var description: String {
            switch self {
            case .closed: "closed"
            case .reading: "reading"
            case .lettering: "lettering"
            case .rescanning: "rescanning"
            case .relooking: "relooking"
            }
        }
    }

    public enum Event: Hashable, Sendable, CaseIterable, CustomStringConvertible {
        /// A session opens at a door that reads the screen.
        case read
        /// A session opens at the editor's door.
        case letter
        /// A pick fired and the session stays (sticky click, or the lens).
        case fired
        /// The lens has read its marks again.
        case looked
        /// The session ends.
        case close

        public var description: String {
            switch self {
            case .read: "read"
            case .letter: "letter"
            case .fired: "fired"
            case .looked: "looked"
            case .close: "close"
            }
        }
    }

    /// Pure: what `event` does to the session in `state`.
    ///
    /// Opening is always a new visit, from wherever the session stood, so
    /// nothing a session before it started can land in it. A fire waits a
    /// fresh beat each time, so the next session reads the app as the last
    /// click left it.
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
        case (.reading, .fired), (.rescanning, .fired):
            return .to(.rescanning)
        case (.lettering, .fired), (.relooking, .fired):
            return .to(.relooking)
        case (.closed, .fired):
            // A rescan asked for after the session ended: nothing to rescan.
            return .ignore
        case (.relooking, .looked):
            return .to(.lettering)
        case (_, .looked):
            // Only a relooking visit's work says it looked, and its sender
            // drops the word once that visit is over.
            return .invalid("a look is the relooking visit's own")
        }
    }
}
