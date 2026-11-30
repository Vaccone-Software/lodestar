import Foundation
import Stoic

extension Draft {
    /// Where the next final belongs when the hand cut in while words were
    /// still in flight: one value, never two half-states.
    ///
    /// The recognizer runs seconds behind the voice. A key that comes down
    /// while a ghost stands settles the ghost as seen and reserves it
    /// (`reserved`): the final for those words replaces exactly that text.
    /// A key that comes down while nothing is drawn yet but the microphone
    /// was hearing a voice holds the place (`anchor`): whatever the
    /// recognizer is still working on was said first and lands there.
    ///
    /// Both belong to the recognizer session that owes the final, by
    /// number: a new session never consumes an old session's reservation,
    /// and a session's start lets every older one go. Every rewrite of the
    /// buffer that is not the hand's (the settling ears, the intent pass,
    /// the editor's fixes) moves them with it (`Event.rewrote`).
    ///
    /// It used to be two optionals in the draft and a copy of both in the
    /// departing draft: two keys over a volatile left both set, so the next
    /// utterance's final landed at the stale anchor ahead of the first; a
    /// restarted session's first final overwrote the old session's reserved
    /// words; and an ear's rewrite before them left their range pointing at
    /// other text, so their final was dropped as if the hand had edited them.
    public enum Reservation: Hashable, Sendable {
        case none
        /// The place words said before the hand cut in belong, held from
        /// `since` for `session`'s next final.
        case anchor(at: Int, since: Date, session: Int)
        /// Words drawn as a ghost and settled as seen, awaiting `session`'s
        /// final. `base` is the page as it stood when they were reserved,
        /// so the end of the reservation can be found again after the hand
        /// has edited it (`Draft.Reserved.end`); a pass's rewrite is applied
        /// to it too, so only the hand's edits differ between the two.
        case reserved(range: Range<Int>, text: String, base: [Character], session: Int)

        /// How long an anchor waits for the words it is holding a place for.
        public static let anchorSeconds: TimeInterval = 4

        public enum Event: Hashable, Sendable {
            /// The hand cut in with nothing drawn while the voice was recent:
            /// hold the cursor for `session`'s next final. Never over a
            /// reservation or an anchor already standing: those were made
            /// for words said earlier still.
            case cutIn(at: Int, now: Date, session: Int)
            /// The ghost was settled as seen. It supersedes an anchor: the
            /// words the anchor waited for are the ones now drawn.
            case reserve(range: Range<Int>, text: String, base: [Character], session: Int)
            /// Reserved words the hand had edited: their final's remainder
            /// lands after the edit, at `at`.
            case pastEdit(at: Int, now: Date, session: Int)
            /// A pass replaced `range` with `with`: what stands after it moves.
            case rewrote(Range<Int>, with: [Character])
            /// `session`'s final was placed: the reservation it was for is spent.
            case landed(session: Int)
            /// Session `n` began: every reservation of an older one is let go.
            case sessionBegan(Int)
            /// The draft closed.
            case closed
        }

        /// The session the reservation is for, if any.
        public var session: Int? {
            switch self {
            case .none: nil
            case .anchor(_, _, let session), .reserved(_, _, _, let session): session
            }
        }

        public var isNone: Bool { self == .none }
        public var isReserved: Bool {
            if case .reserved = self { return true }
            return false
        }

        public static func transition(from state: Reservation, on event: Event) -> Transition<Reservation, Event> {
            switch (state, event) {
            case (.none, .cutIn(let at, let now, let session)):
                return .to(.anchor(at: at, since: now, session: session))
            case (.anchor, .cutIn), (.reserved, .cutIn):
                return .ignore
            case (_, .reserve(let range, let text, let base, let session)):
                return .to(.reserved(range: range, text: text, base: base, session: session))
            case (_, .pastEdit(let at, let now, let session)):
                return .to(.anchor(at: at, since: now, session: session))
            case (.none, .rewrote):
                return .ignore
            case (_, .rewrote(let edit, let replacement)):
                let moved = state.shifted(by: edit, with: replacement)
                return moved == state ? .stay : .to(moved)
            case (.none, .landed), (.none, .sessionBegan), (.none, .closed):
                return .ignore
            case (_, .landed(let session)):
                // A final of another session never meets this reservation
                // (a session's start lets the older go), but if one did it
                // would not be the final this was waiting for.
                return state.session == session ? .to(.none) : .ignore
            case (_, .sessionBegan(let session)):
                return (state.session ?? session) < session ? .to(.none) : .ignore
            case (_, .closed):
                return .to(.none)
            }
        }

        /// Apply `event` where nothing is watching: the state it leads to.
        public func after(_ event: Event) -> Reservation {
            if case .to(let next, _) = Self.transition(from: self, on: event) { return next }
            return self
        }

        /// The reservation after a pass replaced `edit` with `replacement`.
        /// A rewrite before it moves it by the change in length; one after
        /// it leaves it where it is. One that reaches into reserved words
        /// changes them as an edit would, and leaves the range to find them
        /// by (`Draft.Reserved.end`), as it does for the hand's edits.
        public func shifted(by edit: Range<Int>, with replacement: [Character]) -> Reservation {
            let delta = replacement.count - edit.count
            switch self {
            case .none:
                return .none
            case .anchor(let at, let since, let session):
                if edit.upperBound <= at {
                    return .anchor(at: max(0, at + delta), since: since, session: session)
                }
                if edit.lowerBound < at {
                    // The place was inside the rewritten words: it is where they end now.
                    return .anchor(at: edit.lowerBound + replacement.count, since: since, session: session)
                }
                return self
            case .reserved(let range, let text, let base, let session):
                guard edit.upperBound <= range.lowerBound else {
                    // After the reserved words, or into them: the hand's rule.
                    return self
                }
                var page = base
                if edit.upperBound <= page.count { page.replaceSubrange(edit, with: replacement) }
                let moved = (range.lowerBound + delta)..<(range.upperBound + delta)
                return .reserved(range: moved, text: text, base: page, session: session)
            }
        }

        /// The anchor `session`'s final lands at, while it is fresh and
        /// still inside a page `count` characters long; nil otherwise.
        public func anchor(for session: Int, now: Date, count: Int) -> Int? {
            guard case .anchor(let at, let since, let mine) = self, mine == session,
                  now.timeIntervalSince(since) <= Self.anchorSeconds, at <= count else { return nil }
            return at
        }

        /// The reserved words `session`'s final is for, if any.
        public func reserved(for session: Int) -> (range: Range<Int>, text: String, base: [Character])? {
            guard case .reserved(let range, let text, let base, let mine) = self, mine == session else { return nil }
            return (range, text, base)
        }
    }
}
