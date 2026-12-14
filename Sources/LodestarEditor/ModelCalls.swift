import Foundation
import LodestarLanguage
import Stoic
import Synchronization

package enum ModelAbility: Equatable, Sendable {
    case able
    case unable
}

package final class ModelCalls: Sendable {
    enum Asked<T: Sendable>: Sendable {
        case answer(T)
        case unanswered
        case busy

        var value: T? {
            if case let .answer(value) = self {
                return value
            }
            return nil
        }
    }

    private final class Hold: Sendable {
        enum Phase: Sendable {
            case waiting
            case running
            case abandoned(at: AnyClock.Instant)
            case finished
            case lost
        }

        let id: UInt64
        let permit: MLXGate.Permit?
        let phase = Mutex<Phase>(.waiting)

        init(id: UInt64, permit: MLXGate.Permit?) {
            self.id = id
            self.permit = permit
        }

        func begin() -> Bool {
            phase.withLock { phase in
                guard case .waiting = phase else { return false }
                phase = .running
                return true
            }
        }

        func end() {
            phase.withLock { phase in
                if case .lost = phase {
                    return
                }
                phase = .finished
            }
        }

        func settle(abandoning now: AnyClock.Instant) -> Bool {
            phase.withLock { phase in
                switch phase {
                case .waiting:
                    phase = .finished
                    return true
                case .running:
                    phase = .abandoned(at: now)
                    return false
                default:
                    return false
                }
            }
        }

        func abandonedFor(_ now: AnyClock.Instant) -> Duration? {
            phase.withLock { phase in
                guard case let .abandoned(at) = phase else { return nil }
                return at.duration(to: now)
            }
        }

        func lose() {
            phase.withLock { $0 = .lost }
        }
    }

    private struct State {
        var generation = 0
        var nextID: UInt64 = 0
        var holds: [UInt64: Hold] = [:]
        var ability = ModelAbility.able
    }

    let name: String
    let gate: MLXGate
    let stuckAfter: Duration
    private let state = Mutex(State())
    private let clearPending = Mutex(false)

    static let defaultStuckAfter = TimeInterval(ModelsAPI.stuckAfter.components.seconds)

    init(name: String, gate: MLXGate = .shared, stuckAfter: TimeInterval = ModelCalls.defaultStuckAfter) {
        self.name = name
        self.gate = gate
        self.stuckAfter = .seconds(stuckAfter)
    }

    /// The clear holds the lane: MLX's allocator is not known safe against an evaluation on another thread.
    func clearCacheSoon(_ clear: @escaping @Sendable () -> Void) {
        clearPending.withLock { $0 = true }
        Task { [self] in
            _ = await gate.run { clearIfPending(clear) }
        }
    }

    func clearIfPending(_ clear: () -> Void) {
        if clearPending.withLock({ pending in defer { pending = false }; return pending }) {
            clear()
        }
    }

    var ability: ModelAbility {
        state.withLock { $0.ability }
    }

    var label: String {
        state.withLock { "\(name).\($0.generation)" }
    }

    var generation: Int {
        state.withLock { $0.generation }
    }

    func backendReplaced() {
        state.withLock { $0.generation += 1 }
    }

    func loadEnded(succeeded: Bool) {
        state.withLock { $0.ability = succeeded ? .able : .unable }
    }

    func ask<T: Sendable>(deadline: TimeInterval, wait: TimeInterval, gated: Bool = true,
                          _ work: @escaping @Sendable () async -> T?) async -> Asked<T>
    {
        var permit: MLXGate.Permit?
        if gated {
            guard let got = await gate.acquire(within: .seconds(wait)) else { return .busy }
            permit = got
        }
        let hold = state.withLock { state -> Hold in
            state.nextID += 1
            let hold = Hold(id: state.nextID, permit: permit)
            state.holds[hold.id] = hold
            return hold
        }
        let began = Ambient.current.clock.now
        let answer = await EditorModel.within(deadline, label: label) { [self] () -> T? in
            guard hold.begin() else { return nil }
            defer { finish(hold) }
            return await work()
        }
        if hold.settle(abandoning: Ambient.current.clock.now) {
            finish(hold)
        }
        if let answer {
            state.withLock { $0.ability = .able }
            return .answer(answer)
        }
        if !Task.isCancelled, began.duration(to: Ambient.current.clock.now) >= .seconds(deadline) {
            state.withLock { $0.ability = .unable }
        }
        return .unanswered
    }

    private func finish(_ hold: Hold) {
        hold.end()
        state.withLock { _ = $0.holds.removeValue(forKey: hold.id) }
        if let permit = hold.permit {
            gate.release(permit)
        }
    }

    func recoverIfStuck() -> Int {
        let now = Ambient.current.clock.now
        let lost = state.withLock { state -> [Hold] in
            let stuck = state.holds.values.filter { ($0.abandonedFor(now) ?? .zero) >= stuckAfter }
            for hold in stuck {
                hold.lose()
                state.holds.removeValue(forKey: hold.id)
            }
            if !stuck.isEmpty {
                state.generation += 1
                state.ability = .unable
            }
            return Array(stuck)
        }
        for hold in lost {
            if let permit = hold.permit {
                gate.release(permit)
            }
        }
        return lost.count
    }
}
