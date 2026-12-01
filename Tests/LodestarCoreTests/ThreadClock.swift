import Foundation

enum ThreadClock {
    static func now() -> TimeInterval {
        var spec = timespec()
        clock_gettime(CLOCK_THREAD_CPUTIME_ID, &spec)
        return TimeInterval(spec.tv_sec) + TimeInterval(spec.tv_nsec) / 1e9
    }

    static func measure<T>(_ work: () throws -> T) rethrows -> (T, TimeInterval) {
        let started = now()
        let result = try work()
        return (result, now() - started)
    }
}
