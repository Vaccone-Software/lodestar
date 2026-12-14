import Foundation
import LodestarText
import Stoic

public extension Draft {
    enum Lifecycle {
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
                        silent: Bool = false)
            {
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
                case let .off(last, _): last
                case let .asking(take, _), let .stalled(take, _), let .listening(take), let .failed(take, _),
                     let .wedged(take, _), let .resting(take, _), let .restarting(take, _, _): take
                }
            }

            public var attempt: Int {
                switch self {
                case .listening: 0
                case let .off(_, attempt), let .asking(_, attempt), let .stalled(_, attempt),
                     let .failed(_, attempt), let .wedged(_, attempt), let .resting(_, attempt),
                     let .restarting(_, _, attempt): attempt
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
                case let .off(_, attempt): .off(last: take, attempt: attempt)
                case let .asking(_, attempt): .asking(take, attempt: attempt)
                case let .stalled(_, attempt): .stalled(take, attempt: attempt)
                case .listening: .listening(take)
                case let .failed(_, attempt): .failed(take, attempt: attempt)
                case let .wedged(_, attempt): .wedged(take, attempt: attempt)
                case let .resting(_, attempt): .resting(take, attempt: attempt)
                case let .restarting(_, evenMuted, attempt): .restarting(take, evenMuted: evenMuted, attempt: attempt)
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

        static func next(_ attempt: Int) -> Int {
            min(attempt + 1, retrySeconds.count)
        }

        public static func wait(of mic: Mic) -> StateTimeout<Event>? {
            switch mic {
            case let .asking(take, _):
                StateTimeout(after: duration(listenSeconds), send: .unanswered(session: take.session))
            case let .failed(take, attempt), let .resting(take, attempt):
                StateTimeout(after: duration(retryWait(attempt: attempt)), send: .retryDue(session: take.session))
            case let .restarting(take, _, _):
                StateTimeout(after: duration(stopSeconds), send: .restarted(session: take.session))
            case let .listening(take) where !take.heard && !take.silent:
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
            guard case let .open(_, before, was) = from, case let .open(_, after, now) = to, before == after,
                  let running = wait(of: was), let next = wait(of: now) else { return false }
            return running.event == next.event && running.after == next.after
        }

        static func duration(_ seconds: TimeInterval) -> Duration {
            .milliseconds(Int((seconds * 1000).rounded()))
        }

        static func enter(_ stage: Stage, draft: Int, mic: Mic) -> Transition<State, Event> {
            let timeout = seconds(of: stage).map {
                StateTimeout(after: duration($0), send: Event.timedOut(stage, draft: draft))
            }
            return .to(.landing(stage, draft: draft, mic: mic), timeout: timeout)
        }

        public static func transition(from state: State, on event: Event) -> Transition<State, Event> {
            switch (state, event) {
            case let (.closed, .opened(door, draft)):
                return .to(.open(door, draft: draft, mic: .off(last: nil, attempt: 0)))
            case (.closed, _):
                return .ignore
            case (.open, .opened):
                return .ignore
            case let (.open(_, mine, mic), .commit(draft)) where draft == mine:
                return enter(.stopping, draft: mine, mic: mic)
            case let (.open(_, mine, mic), .end(draft)) where draft == mine:
                return enter(.closing, draft: mine, mic: mic)
            case (.open, .closed), (.landing, .closed):
                return .to(.closed)
            case let (.open(door, mine, mic), _):
                guard let next = step(mic, on: event) else { return .ignore }
                return .to(.open(door, draft: mine, mic: next), timeout: wait(of: next))
            case let (.landing(stage, mine, mic), _):
                return landing(stage, mine, mic, on: event)
            }
        }

        static func step(_ mic: Mic, on event: Event) -> Mic? {
            switch (mic, event) {
            case let (.off(_, attempt), .asked(session)), let (.resting(_, attempt), .asked(session)):
                return .asking(Take(session: session), attempt: attempt)
            case let (.resting(take, attempt), .retryDue(session)) where session == take.session:
                return .off(last: take, attempt: attempt)
            case let (.restarting(take, _, attempt), .restarted(session)) where session == take.session:
                return .off(last: take, attempt: attempt)
            case let (.asking(take, attempt), .unanswered(session)) where session == take.session:
                return .resting(take, attempt: next(attempt))
            case (.listening(var take), let .unheard(session)) where session == take.session && !take.heard:
                take.silent = true
                return .listening(take)
            case let (.failed(take, attempt), .retryDue(session)) where session == take.session:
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
            case let .restart(_, evenMuted):
                return .restarting(take, evenMuted: evenMuted, attempt: attempt)
            case .alive:
                now.heard = true
                now.owes = true
                now.silent = false
                return now == take ? nil : mic.with(now)
            case .delivered:
                now.owes = true
                return now == take ? nil : mic.with(now)
            case let .said(said, _):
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
            case let .restart(session, _), let .restarted(session), let .asked(session), let .said(_, session),
                 let .alive(session), let .delivered(session), let .unanswered(session), let .unheard(session),
                 let .retryDue(session):
                session
            case .opened, .commit, .end, .stopped, .earsHeard, .intentAnswered, .probed, .landNow, .timedOut, .closed:
                nil
            }
        }

        private static func landing(_ stage: Stage, _ mine: Int, _ mic: Mic, on event: Event) -> Transition<State, Event> {
            switch event {
            case .stopped(mine) where stage == .stopping,
                 .timedOut(.stopping, mine) where stage == .stopping:
                enter(.ears, draft: mine, mic: mic)
            case .earsHeard(mine) where stage == .ears,
                 .timedOut(.ears, mine) where stage == .ears:
                enter(.intent, draft: mine, mic: mic)
            case .intentAnswered(mine) where stage == .intent,
                 .timedOut(.intent, mine) where stage == .intent:
                enter(.probing, draft: mine, mic: mic)
            case .probed(_, mine) where stage == .probing,
                 .timedOut(.probing, mine) where stage == .probing:
                enter(.closing, draft: mine, mic: mic)
            case .landNow(mine) where stage == .stopping || stage == .ears || stage == .intent:
                enter(.probing, draft: mine, mic: mic)
            default:
                .ignore
            }
        }
    }
}
