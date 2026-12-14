import AppKit
import Foundation
import Synchronization

/// Tracks display sleep, system sleep, and screen lock so polling timers can pause completely while the Mac is idle.
package final class SessionActivity: Sendable {
    package static let shared = SessionActivity()

    private struct State {
        var displayAsleep = false
        var systemAsleep = false
        var screenLocked = false
        var listeners: [UUID: @Sendable (Bool) -> Void] = [:]

        package var isQuiet: Bool {
            displayAsleep || systemAsleep || screenLocked
        }
    }

    private let state = Mutex(State())
    private let quietFlag = Atomic<Bool>(false)

    private init() {
        let workspace = NSWorkspace.shared.notificationCenter
        let distributed = DistributedNotificationCenter.default()

        workspace.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            self?.update { $0.displayAsleep = true }
        }
        workspace.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.update { $0.displayAsleep = false }
        }
        workspace.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            self?.update { $0.systemAsleep = true }
        }
        workspace.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.update {
                $0.systemAsleep = false
                $0.displayAsleep = false
            }
        }
        distributed.addObserver(forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            self?.update { $0.screenLocked = true }
        }
        distributed.addObserver(forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            self?.update {
                $0.screenLocked = false
                $0.displayAsleep = false
            }
        }
    }

    /// Lock-free check suitable from any thread (including background watchdogs and timers).
    package var isQuiet: Bool {
        quietFlag.load(ordering: .relaxed)
    }

    /// Observes quiet-state transitions (`true` when screen locks/sleeps, `false` when active again).
    @discardableResult
    package func observe(_ handler: @escaping @Sendable (Bool) -> Void) -> UUID {
        let id = UUID()
        state.withLock { $0.listeners[id] = handler }
        return id
    }

    package func remove(_ id: UUID) {
        _ = state.withLock { $0.listeners.removeValue(forKey: id) }
    }

    private func update(_ mutate: (inout State) -> Void) {
        let notify: (Bool, [@Sendable (Bool) -> Void])? = state.withLock { current in
            let before = current.isQuiet
            mutate(&current)
            let after = current.isQuiet
            guard after != before else { return nil }
            quietFlag.store(after, ordering: .relaxed)
            return (after, Array(current.listeners.values))
        }
        guard let (quiet, listeners) = notify else { return }
        for listener in listeners {
            listener(quiet)
        }
    }
}
