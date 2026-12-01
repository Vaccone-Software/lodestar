import Foundation
import Stoic

extension Draft {
    /// The draft's life from the door to the panel closing, as one value.
    ///
    /// `⏎` does not land at once: the recognizer's stop drains the finals it
    /// still owes, the settling ear may still be hearing the last phrase
    /// again, the intent pass may still be rewriting it, and a paste into
    /// another app first asks that app what has the focus. Each of those is
    /// a stage of `landing`, with its bound as data: a stop that never
    /// completes, an ear or a model that never answers, an app that never
    /// says, each lets the landing go on after its stated wait. A second `⏎`
    /// skips the waits. While the draft is landing every key is swallowed,
    /// so a held `⏎` never reaches the app ahead of the paste.
    ///
    /// Every event that a callback or a timer sends carries the number of
    /// the draft it is for (`draft`, the count of drafts that had ended when
    /// it opened): an answer that comes for a draft that has gone is
    /// ignored here, by the transition, rather than by a latch in each
    /// callback. It replaces `closing`, `landNow`, `landBackstop`, the
    /// once-latches in the commit and the probe, and the waiter lists of
    /// the ear and the intent pass.
    public enum Lifecycle {
        public enum State: Hashable, Sendable {
            case closed
            case open(Door, draft: Int, mic: Mic)
            case landing(Stage, draft: Int)
        }

        /// The open draft's recognizer session, as far as its ending cares:
        /// one being let go for the next (a new input, a retry) still owes
        /// the words it was settling, so nothing starts a session over it,
        /// and `⏎` and `esc` wait for its stop as they wait for their own.
        public enum Mic: Hashable, Sendable {
            case idle
            /// Session `session` is stopping; the next starts when it has
            /// (`evenMuted`: whether or not the mic is wanted then).
            case restarting(session: Int, evenMuted: Bool)
        }

        public enum Stage: Hashable, Sendable, CaseIterable {
            /// `⏎` asked the listening recognizer to stop; its finals are
            /// still draining.
            case stopping
            /// Waiting for the settling ear to finish hearing the last phrase.
            case ears
            /// Waiting for a rewrite already under way.
            case intent
            /// Asking the app in front whether anything there takes a paste.
            case probing
            /// The text is going where it goes and the panel is closing,
            /// now: `⏎` at the end of the waits, `esc`, a quit, the clip
            /// door's ending.
            case closing
        }

        public enum Event: Hashable, Sendable {
            case opened(Door, draft: Int)
            /// `⏎`: the recognizer is asked to stop, and a listening one
            /// drains the finals it still owes (`stopped` comes at once when
            /// there is nothing to drain).
            case commit(draft: Int)
            /// Any ending that does not wait: `esc`, a quit, the clip door.
            case end(draft: Int)
            /// The session is let go for a new one.
            case restart(session: Int, evenMuted: Bool)
            /// The session let go has stopped, or its stop's wait ran out.
            case restarted(session: Int)
            /// The recognizer's stop completed.
            case stopped(draft: Int)
            /// No phrase is left being heard again.
            case earsHeard(draft: Int)
            /// No rewrite is left under way.
            case intentAnswered(draft: Int)
            /// The app in front said what has the focus, or nothing had to be asked.
            case probed(Target?, draft: Int)
            /// A second `⏎`, struck afresh: land with what stands.
            case landNow(draft: Int)
            /// A stage's wait ran out.
            case timedOut(Stage, draft: Int)
            /// The panel closed.
            case closed
        }

        /// How long each stage waits before the landing goes on without it.
        public static let stopSeconds: TimeInterval = 2.0
        public static let earSeconds: TimeInterval = 1.0
        public static let intentSeconds: TimeInterval = 0.6
        public static let probeSeconds: TimeInterval = 0.5

        public static func seconds(of stage: Stage) -> TimeInterval? {
            switch stage {
            case .stopping: stopSeconds
            case .ears: earSeconds
            case .intent: intentSeconds
            case .probing: probeSeconds
            case .closing: nil
            }
        }

        /// The state a stage is entered as, with its wait.
        static func duration(_ seconds: TimeInterval) -> Duration { .milliseconds(Int((seconds * 1000).rounded())) }

        static func enter(_ stage: Stage, draft: Int) -> Transition<State, Event> {
            let timeout = seconds(of: stage).map {
                StateTimeout(after: duration($0), send: Event.timedOut(stage, draft: draft))
            }
            return .to(.landing(stage, draft: draft), timeout: timeout)
        }

        public static func transition(from state: State, on event: Event) -> Transition<State, Event> {
            switch (state, event) {
            case (.closed, .opened(let door, let draft)):
                return .to(.open(door, draft: draft, mic: .idle))
            case (.closed, _):
                return .ignore
            case (.open, .opened):
                // The door keys inside an open draft set its posture.
                return .ignore
            case (.open(_, let mine, _), .commit(let draft)) where draft == mine:
                return enter(.stopping, draft: mine)
            case (.open(_, let mine, _), .end(let draft)) where draft == mine:
                return enter(.closing, draft: mine)
            case (.open(let door, let mine, .idle), .restart(let session, let evenMuted)):
                return .to(.open(door, draft: mine, mic: .restarting(session: session, evenMuted: evenMuted)),
                           timeout: StateTimeout(after: duration(stopSeconds), send: .restarted(session: session)))
            case (.open(let door, let mine, .restarting(let session, _)), .restarted(let stopped)) where stopped == session:
                return .to(.open(door, draft: mine, mic: .idle))
            case (.open, .closed), (.landing, .closed):
                return .to(.closed)
            case (.open, _):
                // Answers for a draft that has already landed; an ending
                // stamped for another draft.
                return .ignore
            case (.landing(let stage, let mine), _):
                return landing(stage, mine, on: event)
            }
        }

        private static func landing(_ stage: Stage, _ mine: Int, on event: Event) -> Transition<State, Event> {
            switch event {
            case .stopped(mine) where stage == .stopping,
                 .timedOut(.stopping, mine) where stage == .stopping:
                return enter(.ears, draft: mine)
            case .earsHeard(mine) where stage == .ears,
                 .timedOut(.ears, mine) where stage == .ears:
                return enter(.intent, draft: mine)
            case .intentAnswered(mine) where stage == .intent,
                 .timedOut(.intent, mine) where stage == .intent:
                return enter(.probing, draft: mine)
            case .probed(_, mine) where stage == .probing,
                 .timedOut(.probing, mine) where stage == .probing:
                return enter(.closing, draft: mine)
            case .landNow(mine) where stage == .stopping || stage == .ears || stage == .intent:
                return enter(.probing, draft: mine)
            default:
                // A door key, another ⏎ or esc while landing; an answer for
                // a stage already left, or for another draft.
                return .ignore
            }
        }
    }
}
