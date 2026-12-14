import AppKit
import ApplicationServices
import LodestarCore
import Stoic
import Synchronization

/// A hung app answers .cannotComplete only after the whole AX timeout, and main hosts the keyboard tap.
public final class HungApps: Sendable {
    public static let shared = HungApps()

    private struct Mark {
        let generation: Int
        let probe: Task<Void, Never>
    }

    private struct State {
        var hung: [pid_t: Mark] = [:]
        var generation = 0
    }

    private let state = Mutex(State())
    private let ask: @Sendable (pid_t) -> AXError
    private let alive: @Sendable (pid_t) -> Bool
    private let isMain: @Sendable () -> Bool
    private let probeInterval: Duration

    public init(ask: @escaping @Sendable (pid_t) -> AXError = HungApps.askRole,
                alive: @escaping @Sendable (pid_t) -> Bool = HungApps.isRunning,
                isMain: @escaping @Sendable () -> Bool = { Thread.isMainThread },
                probeInterval: Duration = .milliseconds(500))
    {
        self.ask = ask
        self.alive = alive
        self.isMain = isMain
        self.probeInterval = probeInterval
    }

    deinit {
        for mark in state.withLock({ $0.hung.values }) {
            mark.probe.cancel()
        }
    }

    public func isHung(_ pid: pid_t) -> Bool {
        state.withLock { $0.hung[pid] != nil }
    }

    public func skips(_ element: AXUIElement) -> Bool {
        guard isMain(), state.withLock({ !$0.hung.isEmpty }) else { return false }
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success else { return false }
        return isHung(pid)
    }

    public func heard(_ error: AXError, from element: AXUIElement) {
        guard error == .cannotComplete || state.withLock({ !$0.hung.isEmpty }) else { return }
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success, pid > 0 else { return }
        heard(error, pid: pid)
    }

    public func heard(_ error: AXError, pid: pid_t) {
        if error == .cannotComplete {
            let marked = state.withLock { s -> Bool in
                guard s.hung[pid] == nil else { return false }
                s.generation += 1
                s.hung[pid] = Mark(generation: s.generation, probe: probe(pid, generation: s.generation))
                return true
            }
            guard marked else { return }
            Log.info("ax-unanswered", ["pid": pid])
        } else if Self.answered.contains(error) {
            clear(pid, generation: nil)
        }
    }

    private func probe(_ pid: pid_t, generation: Int) -> Task<Void, Never> {
        let interval = probeInterval
        return Task { [weak self] in
            let began = ContinuousClock.now
            await recur(.fixed(interval), label: "ax.hung-probe") { _ in
                guard let self, await self.unanswered(pid, generation: generation, began: began) else { return .stop }
                return .continue
            }
        }
    }

    private func unanswered(_ pid: pid_t, generation: Int, began: ContinuousClock.Instant) async -> Bool {
        guard state.withLock({ $0.hung[pid]?.generation == generation }) else { return false }
        guard alive(pid) else {
            clear(pid, generation: generation)
            return false
        }
        let ask = ask
        let answer = try? await abandoningAfter(Self.askDeadline, label: "ax.hung-probe.\(pid)", limit: 1, qos: .utility) {
            ask(pid)
        }
        guard let answer, Self.answered.contains(answer) else { return true }
        if clear(pid, generation: generation) {
            Log.info("ax-answering", ["pid": pid, "after-ms": Int(began.secondsElapsed * 1000)])
        }
        return false
    }

    @discardableResult
    private func clear(_ pid: pid_t, generation: Int?) -> Bool {
        let cleared = state.withLock { s -> Mark? in
            guard let held = s.hung[pid], generation == nil || held.generation == generation else { return nil }
            return s.hung.removeValue(forKey: pid)
        }
        cleared?.probe.cancel()
        return cleared != nil
    }

    private static let askDeadline: Duration = .milliseconds(Int(globalAXTimeout * 10000))

    /// .apiDisabled and .failure say nothing about whether the app is answering.
    private static let answered: Set<AXError> = [
        .success, .noValue, .attributeUnsupported, .actionUnsupported,
        .parameterizedAttributeUnsupported, .invalidUIElement, .notImplemented, .illegalArgument,
    ]

    public static let askRole: @Sendable (pid_t) -> AXError = { pid in
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(AXUIElementCreateApplication(pid), kAXRoleAttribute as CFString, &value)
    }

    public static let isRunning: @Sendable (pid_t) -> Bool = { pid in
        kill(pid, 0) == 0 || errno == EPERM
    }
}
