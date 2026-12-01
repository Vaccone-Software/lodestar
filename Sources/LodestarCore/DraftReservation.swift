import Foundation
import Stoic

extension Draft {
    public enum Reservation: Hashable, Sendable {
        case none
        case anchor(at: Int, since: Date, session: Int)
        case reserved(range: Range<Int>, text: String, base: [Character], session: Int)

        public static let anchorSeconds: TimeInterval = 4

        public enum Event: Hashable, Sendable {
            case cutIn(at: Int, now: Date, session: Int)
            case reserve(range: Range<Int>, text: String, base: [Character], session: Int)
            case pastEdit(at: Int, now: Date, session: Int)
            case rewrote(Range<Int>, with: [Character])
            case landed(session: Int)
            case sessionBegan(Int)
            case closed
        }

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
                return state.session == session ? .to(.none) : .ignore
            case (_, .sessionBegan(let session)):
                return (state.session ?? session) < session ? .to(.none) : .ignore
            case (_, .closed):
                return .to(.none)
            }
        }

        public func after(_ event: Event) -> Reservation {
            if case .to(let next, _) = Self.transition(from: self, on: event) { return next }
            return self
        }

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
                    return .anchor(at: edit.lowerBound + replacement.count, since: since, session: session)
                }
                return self
            case .reserved(let range, let text, let base, let session):
                guard edit.upperBound <= range.lowerBound else {
                    return self
                }
                var page = base
                if edit.upperBound <= page.count { page.replaceSubrange(edit, with: replacement) }
                let moved = (range.lowerBound + delta)..<(range.upperBound + delta)
                return .reserved(range: moved, text: text, base: page, session: session)
            }
        }

        public func anchor(for session: Int, now: Date, count: Int) -> Int? {
            guard case .anchor(let at, let since, let mine) = self, mine == session,
                  now.timeIntervalSince(since) <= Self.anchorSeconds, at <= count else { return nil }
            return at
        }

        public func reserved(for session: Int) -> (range: Range<Int>, text: String, base: [Character])? {
            guard case .reserved(let range, let text, let base, let mine) = self, mine == session else { return nil }
            return (range, text, base)
        }
    }
}
