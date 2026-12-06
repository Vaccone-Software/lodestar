import AppKit
import ApplicationServices
import Stoic
import Synchronization

/// A hung app answers .cannotComplete only after the whole AX timeout, and main hosts the keyboard tap.
public final class HungApps: Sendable {
    public static let shared = HungApps()

    private struct State {
        var hung: [pid_t: Int] = [:]
        var generation = 0
    }

    private let state = Mutex(State())
    private let ask: @Sendable (pid_t) -> AXError
    private let alive: @Sendable (pid_t) -> Bool
    private let isMain: @Sendable () -> Bool
    private let probeInterval: Duration
    private let probes = DispatchQueue(label: "lodestar.ax.hung", qos: .utility, attributes: .concurrent)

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
            let generation = state.withLock { s -> Int? in
                guard s.hung[pid] == nil else { return nil }
                s.generation += 1
                s.hung[pid] = s.generation
                return s.generation
            }
            guard let generation else { return }
            Log.info("ax-unanswered", ["pid": pid])
            probes.async { [self] in probe(pid, generation: generation, began: .now) }
        } else if Self.answered.contains(error) {
            clear(pid, generation: nil)
        }
    }

    private func probe(_ pid: pid_t, generation: Int, began: ContinuousClock.Instant) {
        guard state.withLock({ $0.hung[pid] == generation }) else { return }
        guard alive(pid) else {
            clear(pid, generation: generation)
            return
        }
        let answer = ask(pid)
        if Self.answered.contains(answer) {
            if clear(pid, generation: generation) {
                Log.info("ax-answering", ["pid": pid, "after-ms": Int(began.secondsElapsed * 1000)])
            }
            return
        }
        after(probeInterval, on: probes) { [self] in probe(pid, generation: generation, began: began) }
    }

    @discardableResult
    private func clear(_ pid: pid_t, generation: Int?) -> Bool {
        state.withLock { s in
            guard let held = s.hung[pid], generation == nil || held == generation else { return false }
            s.hung.removeValue(forKey: pid)
            return true
        }
    }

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
