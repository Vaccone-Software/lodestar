import Foundation
import Stoic
import Synchronization

public final class MLXGate: Sendable {
    public static let shared = MLXGate()

    public struct Permit: Sendable, Hashable {
        let id: UInt64
    }

    private struct Waiter {
        let id: UInt64
        let resume: @Sendable (Permit?) -> Void
    }

    private struct State {
        var nextID: UInt64 = 0
        var holder: UInt64?
        var queue: [Waiter] = []
        var pending: Set<UInt64> = []
        var leftEarly: Set<UInt64> = []
    }

    private final class Granted: Sendable {
        let permit = Mutex<Permit?>(nil)
    }

    private let state = Mutex(State())

    public init() {}

    public var isHeld: Bool {
        state.withLock { $0.holder != nil }
    }

    public var waiting: Int {
        state.withLock { $0.queue.count }
    }

    public func acquire(within wait: Duration? = nil) async -> Permit? {
        if !Task.isCancelled, let permit = takeIfFree() {
            return permit
        }
        let id = state.withLock { state -> UInt64 in
            state.nextID += 1
            state.pending.insert(state.nextID)
            return state.nextID
        }
        let timer = wait.map { wait in
            Task { [self] in
                do { try await Ambient.sleep(for: wait) } catch { return }
                leave(id)
            }
        }
        defer { timer?.cancel() }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Permit?, Never>) in
                enqueue(id) { continuation.resume(returning: $0) }
            }
        } onCancel: {
            leave(id)
        }
    }

    public func acquireBlocking() -> Permit {
        let id = state.withLock { state -> UInt64 in
            state.nextID += 1
            state.pending.insert(state.nextID)
            return state.nextID
        }
        let semaphore = DispatchSemaphore(value: 0)
        let granted = Granted()
        enqueue(id) { permit in
            granted.permit.withLock { $0 = permit }
            semaphore.signal()
        }
        semaphore.wait()
        return granted.permit.withLock { $0 }!
    }

    public func release(_ permit: Permit) {
        let next: (Waiter, Permit)? = state.withLock { state in
            guard state.holder == permit.id else { return nil }
            return handOver(&state)
        }
        if let (waiter, granted) = next {
            waiter.resume(granted)
        }
    }

    public func run<T: Sendable>(within wait: Duration? = nil,
                                 _ work: @Sendable () async throws -> T) async rethrows -> T?
    {
        guard let permit = await acquire(within: wait) else { return nil }
        defer { release(permit) }
        return try await work()
    }

    public func runBlocking<T>(_ work: () throws -> T) rethrows -> T {
        let permit = acquireBlocking()
        defer { release(permit) }
        return try work()
    }

    private func takeIfFree() -> Permit? {
        state.withLock { state in
            guard state.holder == nil, state.queue.isEmpty else { return nil }
            state.nextID += 1
            state.holder = state.nextID
            return Permit(id: state.nextID)
        }
    }

    private func enqueue(_ id: UInt64, _ resume: @escaping @Sendable (Permit?) -> Void) {
        enum Outcome { case granted, left, queued }
        let outcome = state.withLock { state -> Outcome in
            if state.leftEarly.remove(id) != nil {
                state.pending.remove(id)
                return .left
            }
            if state.holder == nil, state.queue.isEmpty {
                state.holder = id
                state.pending.remove(id)
                return .granted
            }
            state.queue.append(Waiter(id: id, resume: resume))
            return .queued
        }
        switch outcome {
        case .granted: resume(Permit(id: id))
        case .left: resume(nil)
        case .queued: break
        }
    }

    private func leave(_ id: UInt64) {
        let gone: Waiter? = state.withLock { state in
            guard state.pending.contains(id) else { return nil }
            if let index = state.queue.firstIndex(where: { $0.id == id }) {
                state.pending.remove(id)
                return state.queue.remove(at: index)
            }
            state.leftEarly.insert(id)
            return nil
        }
        gone?.resume(nil)
    }

    private func handOver(_ state: inout State) -> (Waiter, Permit)? {
        guard !state.queue.isEmpty else {
            state.holder = nil
            return nil
        }
        let next = state.queue.removeFirst()
        state.holder = next.id
        state.pending.remove(next.id)
        return (next, Permit(id: next.id))
    }
}
