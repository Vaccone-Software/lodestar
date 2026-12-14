import Foundation

/// An engine built while a headset flips to hands-free is refused (-10868) or hears nothing.
enum RateSettle {
    static let quiet: TimeInterval = 0.3
    static let deadline: TimeInterval = 3.5
    static let poll: TimeInterval = 0.05
    static let phoneRate: Double = 24000

    enum Outcome: Equatable {
        case settled(rate: Double, seconds: TimeInterval)
        case timedOut(rate: Double?, seconds: TimeInterval)
        case unreadable
        case alreadyThere(rate: Double)
        case superseded
    }

    static func flipComing(from stale: Double?, rate: Double?) -> Bool {
        guard let stale, let rate else { return true }
        return !(stale == rate && rate <= phoneRate)
    }

    static func wait(from stale: Double?, quiet: TimeInterval = RateSettle.quiet,
                     deadline: TimeInterval = RateSettle.deadline,
                     rate: () -> Double?, superseded: () -> Bool = { false },
                     clock: () -> TimeInterval, pause: (TimeInterval) -> Void) -> Outcome
    {
        let began = clock()
        guard var last = rate() else { return .unreadable }
        guard flipComing(from: stale, rate: last) else { return .alreadyThere(rate: last) }
        var since = began
        while true {
            let now = clock()
            if superseded() {
                return .superseded
            }
            let elapsed = now - began
            if let current = rate() {
                if current != last {
                    last = current; since = now
                }
                let left = stale.map { current != $0 } ?? true
                if left, now - since >= quiet {
                    return .settled(rate: current, seconds: elapsed)
                }
            }
            if elapsed >= deadline {
                return .timedOut(rate: last, seconds: elapsed)
            }
            pause(min(poll, deadline - elapsed))
        }
    }
}
