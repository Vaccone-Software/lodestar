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
    ///
    /// While open, the draft's recognizer session is a phase of its own
    /// (`Mic`): asking, listening, failed, wedged, resting, restarting. The
    /// recognizer's callbacks are events stamped with the session's number,
    /// so one for a session already let go never moves it, and the listen
    /// watchdog and the retry schedule are the phases' waits. A wait is
    /// armed on every entry to its phase, except where only the take's
    /// marks change (`keepsWait`): a session that comes alive or gives its
    /// first word while asking, or after a failure, keeps the wait it was
    /// running. A listening session that hears nothing but zeros is said
    /// silent after its own wait.
    public enum Lifecycle {
        public enum State: Hashable, Sendable {
            case closed
            case open(Door, draft: Int, mic: Mic)
            /// The mic as it stood at `⏎` or `esc`: the landing's waits are
            /// the only clock now, so nothing the recognizer says moves it.
            case landing(Stage, draft: Int, mic: Mic)
        }

        /// What one recognizer session has done so far. Its number is the
        /// controller's count of sessions; every callback and wait carries
        /// it, and one for another session never moves the mic.
        public struct Take: Hashable, Sendable {
            public let session: Int
            /// The microphone delivered signal: the listening note has
            /// played, and the landing note will.
            public var heard: Bool
            /// It said it was listening, came alive, or gave a word: when
            /// it stops it may still owe words, so `⏎` and `esc` wait for
            /// its stop, even after a failure, and even before it says it
            /// is listening (a headset whose start ran out its budget after
            /// the engine came alive). One that did none of these owes
            /// nothing.
            public var owes: Bool
            /// It said it was listening at some point: the wait the hand
            /// felt is recorded once per session.
            public var listened: Bool
            /// It has listened `silenceSeconds` with nothing but zeros: the
            /// line says it hears nothing, until the first signal.
            public var silent: Bool

            public init(session: Int, heard: Bool = false, owes: Bool = false, listened: Bool = false,
                        silent: Bool = false) {
                self.session = session
                self.heard = heard
                self.owes = owes
                self.listened = listened
                self.silent = silent
            }
        }

        /// The open draft's recognizer session, phase by phase. `attempt` is
        /// how many times the draft has asked again on its own since a
        /// session last listened (`retrySeconds` picks the wait by it); it
        /// stops counting at the schedule's length, where the wait does.
        public enum Mic: Hashable, Sendable {
            /// No session: none asked for yet (a silent door), or the last
            /// one stopped with no next started (muted meanwhile, or the
            /// recognizer unavailable). `last` is the one before, if any.
            case off(last: Take?, attempt: Int)
            /// Started and said nothing yet. A session that never says
            /// anything is stopped at `listenSeconds` and asked for again.
            case asking(Take, attempt: Int)
            /// Said something that is neither listening nor a failure the
            /// draft asks again for: a model still preparing, a refused
            /// grant, no recognizer, a model that would not install, or a
            /// failure whose retry came while the mic was muted. Nothing
            /// asks again on its own; the door does.
            case stalled(Take, attempt: Int)
            case listening(Take)
            /// Failed in a way asking again may cure: the draft asks again
            /// after the schedule's wait.
            case failed(Take, attempt: Int)
            /// The audio stack has stopped answering: not asked again on a
            /// timer (it rebuilt the recognizer against the wedge every few
            /// seconds), only by the door.
            case wedged(Take, attempt: Int)
            /// Stopped at `listenSeconds` having said nothing: the next is
            /// asked for after the schedule's wait.
            case resting(Take, attempt: Int)
            /// Being let go for the next (a new input, a retry): it still
            /// owes the words it was settling, so nothing starts a session
            /// over it, and `⏎` and `esc` wait for its stop as they wait
            /// for their own. The next starts when it has stopped
            /// (`evenMuted`: whether or not the mic is wanted then).
            case restarting(Take, evenMuted: Bool, attempt: Int)

            /// The session this phase is about, if any.
            public var take: Take? {
                switch self {
                case .off(let last, _): last
                case .asking(let take, _), .stalled(let take, _), .listening(let take), .failed(let take, _),
                     .wedged(let take, _), .resting(let take, _), .restarting(let take, _, _): take
                }
            }

            public var attempt: Int {
                switch self {
                case .listening: 0
                case .off(_, let attempt), .asking(_, let attempt), .stalled(_, let attempt),
                     .failed(_, let attempt), .wedged(_, let attempt), .resting(_, let attempt),
                     .restarting(_, _, let attempt): attempt
                }
            }

            /// A session is running and must be stopped, whatever it said:
            /// a draft closed mid-preparation would otherwise leave the
            /// microphone on with nothing on screen.
            public var started: Bool {
                switch self {
                case .asking, .stalled, .listening, .failed, .wedged: true
                case .off, .resting, .restarting: false
                }
            }

            /// The same phase, about `take`.
            func with(_ take: Take) -> Mic {
                switch self {
                case .off(_, let attempt): .off(last: take, attempt: attempt)
                case .asking(_, let attempt): .asking(take, attempt: attempt)
                case .stalled(_, let attempt): .stalled(take, attempt: attempt)
                case .listening: .listening(take)
                case .failed(_, let attempt): .failed(take, attempt: attempt)
                case .wedged(_, let attempt): .wedged(take, attempt: attempt)
                case .resting(_, let attempt): .resting(take, attempt: attempt)
                case .restarting(_, let evenMuted, let attempt): .restarting(take, evenMuted: evenMuted, attempt: attempt)
                }
            }
        }

        /// What a session said about itself, as far as its phase cares.
        public enum Said: Hashable, Sendable, CaseIterable {
            case listening
            /// A failure the draft asks again for.
            case failed
            case wedged
            /// A refused grant, no recognizer, a model that would not
            /// install: not listening, and not asked again on a timer.
            case refused
            /// Anything else (a model preparing, a pause): not listening
            /// yet if it was not, still listening if it was.
            case other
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
            /// The controller started session `session`.
            case asked(session: Int)
            /// The session said something about itself.
            case said(Said, session: Int)
            /// The session's microphone delivered its first signal.
            case alive(session: Int)
            /// The session gave a word, volatile or settled.
            case delivered(session: Int)
            /// The session said nothing for `listenSeconds`.
            case unanswered(session: Int)
            /// The session listened `silenceSeconds` and heard only zeros.
            case unheard(session: Int)
            /// The schedule's wait after a failure ran out.
            case retryDue(session: Int)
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
        /// A backstop, and only that.
        ///
        /// Every step of the start reports its own failure on its own
        /// deadline — the recognizer's preparation, its start, and each
        /// attempt at the microphone — so a wedge is named in three to nine
        /// seconds by the step that wedged. This has to outlast all of them
        /// put together or it would kill a start that was going to land:
        /// two preparation deadlines and three bounded microphone attempts
        /// with their settles come to 11.8 seconds. `SpeechStartBudgetTests`
        /// holds the arithmetic.
        public static let listenSeconds: TimeInterval = 13
        /// A microphone that would not start, or stopped, is asked for
        /// again while the draft wants it, without a hand doing anything:
        /// soon at first, since most failures are a radio changing profile,
        /// then every few seconds for as long as the draft stays open.
        public static let retrySeconds: [TimeInterval] = [1, 2, 4, 5]
        /// Listening this long with nothing but zeros is said on the
        /// register line: "hearing nothing on <input>". A deaf device
        /// reports listening as happily as a live one, and the meter not
        /// moving is what a quiet room looks like too. Three seconds is
        /// past the engine's own watch on a wired input and inside a hand's
        /// patience; the sessions that ended in nothing waited five at the
        /// median.
        public static let silenceSeconds: TimeInterval = 3

        /// The wait the `attempt`th ask on the draft's own runs after.
        public static func retryWait(attempt: Int) -> TimeInterval {
            retrySeconds[min(max(attempt - 1, 0), retrySeconds.count - 1)]
        }

        /// One more ask; the count stops where the schedule does.
        static func next(_ attempt: Int) -> Int { min(attempt + 1, retrySeconds.count) }

        /// The wait a mic phase runs, armed on every entry to it.
        public static func wait(of mic: Mic) -> StateTimeout<Event>? {
            switch mic {
            case .asking(let take, _):
                StateTimeout(after: duration(listenSeconds), send: .unanswered(session: take.session))
            case .failed(let take, let attempt), .resting(let take, let attempt):
                StateTimeout(after: duration(retryWait(attempt: attempt)), send: .retryDue(session: take.session))
            case .restarting(let take, _, _):
                StateTimeout(after: duration(stopSeconds), send: .restarted(session: take.session))
            case .listening(let take) where !take.heard && !take.silent:
                StateTimeout(after: duration(silenceSeconds), send: .unheard(session: take.session))
            case .off, .stalled, .listening, .wedged:
                nil
            }
        }

        public static func seconds(of stage: Stage) -> TimeInterval? {
            switch stage {
            case .stopping: stopSeconds
            case .ears: earSeconds
            case .intent: intentSeconds
            case .probing: probeSeconds
            case .closing: nil
            }
        }

        /// Whether the wait already running goes on across this move rather
        /// than starting over: a session's first signal or first word only
        /// marks its take, inside the same phase, session and attempt, and
        /// must not put off the watchdog or the retry that phase is running.
        /// Anything else that moves the state starts its wait afresh (a
        /// new input saying it is listening is given the whole silence wait).
        public static func keepsWait(from: State, to: State, on event: Event) -> Bool {
            switch event {
            case .alive, .delivered: break
            default: return false
            }
            guard case .open(_, let before, let was) = from, case .open(_, let after, let now) = to, before == after,
                  let running = wait(of: was), let next = wait(of: now) else { return false }
            return running.event == next.event && running.after == next.after
        }

        /// The state a stage is entered as, with its wait.
        static func duration(_ seconds: TimeInterval) -> Duration { .milliseconds(Int((seconds * 1000).rounded())) }

        static func enter(_ stage: Stage, draft: Int, mic: Mic) -> Transition<State, Event> {
            let timeout = seconds(of: stage).map {
                StateTimeout(after: duration($0), send: Event.timedOut(stage, draft: draft))
            }
            return .to(.landing(stage, draft: draft, mic: mic), timeout: timeout)
        }

        public static func transition(from state: State, on event: Event) -> Transition<State, Event> {
            switch (state, event) {
            case (.closed, .opened(let door, let draft)):
                return .to(.open(door, draft: draft, mic: .off(last: nil, attempt: 0)))
            case (.closed, _):
                return .ignore
            case (.open, .opened):
                // The door keys inside an open draft set its posture.
                return .ignore
            case (.open(_, let mine, let mic), .commit(let draft)) where draft == mine:
                return enter(.stopping, draft: mine, mic: mic)
            case (.open(_, let mine, let mic), .end(let draft)) where draft == mine:
                return enter(.closing, draft: mine, mic: mic)
            case (.open, .closed), (.landing, .closed):
                return .to(.closed)
            case (.open(let door, let mine, let mic), _):
                // A mic event; or an answer for a draft that has already
                // landed, an ending stamped for another draft.
                guard let next = step(mic, on: event) else { return .ignore }
                return .to(.open(door, draft: mine, mic: next), timeout: wait(of: next))
            case (.landing(let stage, let mine, let mic), _):
                return landing(stage, mine, mic, on: event)
            }
        }

        /// The mic's own step, or nil when the event does not move it.
        /// Everything a session says or delivers carries its number, and
        /// one for another session (a stopped one's late answer, a wait
        /// armed for the session before) is ignored here.
        static func step(_ mic: Mic, on event: Event) -> Mic? {
            switch (mic, event) {
            case (.off(_, let attempt), .asked(let session)), (.resting(_, let attempt), .asked(let session)):
                return .asking(Take(session: session), attempt: attempt)
            case (.resting(let take, let attempt), .retryDue(let session)) where session == take.session:
                return .off(last: take, attempt: attempt)
            case (.restarting(let take, _, let attempt), .restarted(let session)) where session == take.session:
                return .off(last: take, attempt: attempt)
            case (.asking(let take, let attempt), .unanswered(let session)) where session == take.session:
                return .resting(take, attempt: next(attempt))
            case (.listening(var take), .unheard(let session)) where session == take.session && !take.heard:
                take.silent = true
                return .listening(take)
            case (.failed(let take, let attempt), .retryDue(let session)) where session == take.session:
                // The draft asks again if it still wants the mic; muted,
                // the failure stands and the door asks.
                return .stalled(take, attempt: attempt)
            default:
                break
            }
            guard mic.started, let take = mic.take, let session = sessionOf(event), session == take.session else {
                return nil
            }
            let attempt = mic.attempt
            var now = take
            switch event {
            case .restart(_, let evenMuted):
                return .restarting(take, evenMuted: evenMuted, attempt: attempt)
            case .alive:
                now.heard = true
                now.owes = true
                now.silent = false
                return now == take ? nil : mic.with(now)
            case .delivered:
                now.owes = true
                return now == take ? nil : mic.with(now)
            case .said(let said, _):
                switch (said, mic) {
                case (.listening, .listening):
                    // Said again (a bridge handing over to the headset): a
                    // new input is given the whole wait for its signal.
                    return Self.wait(of: mic) == nil ? nil : mic
                case (.listening, _):
                    now.owes = true
                    now.listened = true
                    return .listening(now)
                case (.failed, .failed):
                    // A retry is already waiting.
                    return nil
                case (.failed, _):
                    return .failed(take, attempt: next(attempt))
                case (.wedged, .wedged):
                    return nil
                case (.wedged, _):
                    // A retry already waiting is let go with it.
                    return .wedged(take, attempt: attempt)
                case (.refused, .asking), (.refused, .listening), (.other, .asking):
                    return .stalled(take, attempt: attempt)
                case (.refused, _), (.other, _):
                    return nil
                }
            default:
                return nil
            }
        }

        /// The session a mic event is stamped with.
        static func sessionOf(_ event: Event) -> Int? {
            switch event {
            case .restart(let session, _), .restarted(let session), .asked(let session), .said(_, let session),
                 .alive(let session), .delivered(let session), .unanswered(let session), .unheard(let session),
                 .retryDue(let session):
                session
            case .opened, .commit, .end, .stopped, .earsHeard, .intentAnswered, .probed, .landNow, .timedOut, .closed:
                nil
            }
        }

        private static func landing(_ stage: Stage, _ mine: Int, _ mic: Mic, on event: Event) -> Transition<State, Event> {
            switch event {
            case .stopped(mine) where stage == .stopping,
                 .timedOut(.stopping, mine) where stage == .stopping:
                return enter(.ears, draft: mine, mic: mic)
            case .earsHeard(mine) where stage == .ears,
                 .timedOut(.ears, mine) where stage == .ears:
                return enter(.intent, draft: mine, mic: mic)
            case .intentAnswered(mine) where stage == .intent,
                 .timedOut(.intent, mine) where stage == .intent:
                return enter(.probing, draft: mine, mic: mic)
            case .probed(_, mine) where stage == .probing,
                 .timedOut(.probing, mine) where stage == .probing:
                return enter(.closing, draft: mine, mic: mic)
            case .landNow(mine) where stage == .stopping || stage == .ears || stage == .intent:
                return enter(.probing, draft: mine, mic: mic)
            default:
                // A door key, another ⏎ or esc while landing; an answer for
                // a stage already left, or for another draft; anything the
                // recognizer says (the mic stands as it was at ⏎).
                return .ignore
            }
        }
    }
}
