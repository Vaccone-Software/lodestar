import Foundation
import Stoic

extension Draft {
    public enum Lifecycle {
        public enum State: Hashable, Sendable {
            case closed
            case open(Door, draft: Int, mic: Mic)
            case landing(Stage, draft: Int, mic: Mic)
        }

        public struct Take: Hashable, Sendable {
            public let session: Int
            public var heard: Bool
            public var owes: Bool
            public var listened: Bool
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

        public enum Mic: Hashable, Sendable {
            case off(last: Take?, attempt: Int)
            case asking(Take, attempt: Int)
            case stalled(Take, attempt: Int)
            case listening(Take)
            case failed(Take, attempt: Int)
            case wedged(Take, attempt: Int)
            case resting(Take, attempt: Int)
            case restarting(Take, evenMuted: Bool, attempt: Int)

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

            public var started: Bool {
                switch self {
                case .asking, .stalled, .listening, .failed, .wedged: true
                case .off, .resting, .restarting: false
                }
            }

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

        public enum Said: Hashable, Sendable, CaseIterable {
            case listening
            case failed
            case wedged
            case refused
            case other
        }

        public enum Stage: Hashable, Sendable, CaseIterable {
            case stopping
            case ears
            case intent
            case probing
            case closing
        }

        public enum Event: Hashable, Sendable {
            case opened(Door, draft: Int)
            case commit(draft: Int)
            case end(draft: Int)
            case restart(session: Int, evenMuted: Bool)
            case restarted(session: Int)
            case asked(session: Int)
            case said(Said, session: Int)
            case alive(session: Int)
            case delivered(session: Int)
            case unanswered(session: Int)
            case unheard(session: Int)
            case retryDue(session: Int)
            case stopped(draft: Int)
            case earsHeard(draft: Int)
            case intentAnswered(draft: Int)
            case probed(Target?, draft: Int)
            case landNow(draft: Int)
            case timedOut(Stage, draft: Int)
            case closed
        }

        public static let stopSeconds: TimeInterval = 2.0
        public static let earSeconds: TimeInterval = 1.0
        public static let intentSeconds: TimeInterval = 0.6
        public static let probeSeconds: TimeInterval = 0.5
        public static let listenSeconds: TimeInterval = 13
        public static let retrySeconds: [TimeInterval] = [1, 2, 4, 5]
        public static let silenceSeconds: TimeInterval = 3

        public static func retryWait(attempt: Int) -> TimeInterval {
            retrySeconds[min(max(attempt - 1, 0), retrySeconds.count - 1)]
        }

        static func next(_ attempt: Int) -> Int { min(attempt + 1, retrySeconds.count) }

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

        public static func keepsWait(from: State, to: State, on event: Event) -> Bool {
            switch event {
            case .alive, .delivered: break
            default: return false
            }
            guard case .open(_, let before, let was) = from, case .open(_, let after, let now) = to, before == after,
                  let running = wait(of: was), let next = wait(of: now) else { return false }
            return running.event == next.event && running.after == next.after
        }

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
                return .ignore
            case (.open(_, let mine, let mic), .commit(let draft)) where draft == mine:
                return enter(.stopping, draft: mine, mic: mic)
            case (.open(_, let mine, let mic), .end(let draft)) where draft == mine:
                return enter(.closing, draft: mine, mic: mic)
            case (.open, .closed), (.landing, .closed):
                return .to(.closed)
            case (.open(let door, let mine, let mic), _):
                guard let next = step(mic, on: event) else { return .ignore }
                return .to(.open(door, draft: mine, mic: next), timeout: wait(of: next))
            case (.landing(let stage, let mine, let mic), _):
                return landing(stage, mine, mic, on: event)
            }
        }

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
                    return Self.wait(of: mic) == nil ? nil : mic
                case (.listening, _):
                    now.owes = true
                    now.listened = true
                    return .listening(now)
                case (.failed, .failed):
                    return nil
                case (.failed, _):
                    return .failed(take, attempt: next(attempt))
                case (.wedged, .wedged):
                    return nil
                case (.wedged, _):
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
                return .ignore
            }
        }
    }
}
