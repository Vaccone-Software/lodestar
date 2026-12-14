import Foundation
import LodestarCore
import Stoic
import Synchronization

/// An ordinary Task, not detached: Stoic's ambient context is task-local and a detached task loses it.
/// The cooperative pool may have no thread to start the task, so the caller waits at most backstop past it.
package enum BoundedCall {
    package typealias Start = (@escaping @Sendable () async -> Void) -> Void
    static let task: Start = { work in Task { await work() } }

    package static func blocking<T: Sendable>(_ seconds: TimeInterval, label: String, limit: Int, clock: AnyClock?,
                                              qos: DispatchQoS.QoSClass = .utility, backstop: TimeInterval = 1,
                                              start: Start = task, _ work: @escaping @Sendable () -> T?) -> T?
    {
        bridge(seconds, label: label, clock: clock, backstop: backstop, start: start) { clock in
            do throws(PolicyError<Never>) {
                return try await abandoningAfter(.seconds(seconds), label: label, limit: limit, clock: clock,
                                                 qos: qos, operation: work)
            } catch {
                return nil
            }
        }
    }

    package static func awaiting<T: Sendable>(_ seconds: TimeInterval, label: String, limit: Int, clock: AnyClock?,
                                              backstop: TimeInterval = 1, start: Start = task,
                                              _ work: @escaping @concurrent @Sendable () async -> T?) -> T?
    {
        bridge(seconds, label: label, clock: clock, backstop: backstop, start: start) { clock in
            do throws(PolicyError<Never>) {
                return try await abandoningAsyncAfter(.seconds(seconds), label: label, limit: limit, clock: clock,
                                                      operation: work)
            } catch {
                return nil
            }
        }
    }

    private static func bridge<T: Sendable>(_ seconds: TimeInterval, label: String, clock: AnyClock?,
                                            backstop: TimeInterval, start: Start,
                                            _ ask: @escaping @Sendable (AnyClock?) async -> T?) -> T?
    {
        let handoff = Handoff<T>()
        start { await handoff.finish(ask(clock)) }
        guard clock == nil else { return handoff.wait() }
        guard let answer = handoff.wait(for: seconds + backstop) else {
            Log.error("\(label): the call was not begun or answered \(backstop) s past its deadline, so its caller went on without it")
            return nil
        }
        return answer
    }

    private final class Handoff<T: Sendable>: Sendable {
        private let stored = Mutex<T?>(nil)
        private let done = DispatchSemaphore(value: 0)
        func finish(_ value: T?) {
            stored.withLock { $0 = value }; done.signal()
        }

        func wait() -> T? {
            done.wait(); return stored.withLock { $0 }
        }

        func wait(for seconds: TimeInterval) -> T?? {
            guard done.wait(timeout: .now() + seconds) == .success else { return nil }
            return .some(stored.withLock { $0 })
        }
    }
}
