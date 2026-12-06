import Foundation
import Stoic

@discardableResult
public func onMain(
    after delay: Duration,
    clock: AnyClock? = nil,
    _ work: @escaping @MainActor @Sendable () -> Void,
) -> Task<Void, Never> {
    let clock = clock ?? Ambient.current.clock
    return Task { @MainActor in
        do { try await clock.sleep(until: clock.now.advanced(by: delay)) } catch { return }
        guard !Task.isCancelled else { return }
        work()
    }
}

@discardableResult
public func onMain(
    every interval: Duration,
    times count: Int,
    _ step: @escaping @MainActor () -> Void,
) -> Task<Void, Never> {
    Task { @MainActor in
        let clock = Ambient.current.clock
        let began = clock.now
        for index in 0 ..< count {
            do { try await Ambient.sleep(until: began.advanced(by: interval * index)) } catch { return }
            guard !Task.isCancelled else { return }
            step()
        }
    }
}

@discardableResult
public func onMain(
    every interval: Duration,
    label: String,
    until check: @escaping @MainActor () -> Bool,
) -> Task<Void, Never> {
    let clock = Ambient.current.livenessClock
    return Task { @MainActor in
        await recur(Schedule.fixed(interval), clock: clock, label: label) { run in
            guard run.number > 1 else { return .continue }
            return check() ? .stop : .continue
        }
    }
}

public extension TaskSlot where Success == Void, Failure == any Error {
    func settle<Owner: AnyObject>(
        for owner: Owner,
        after delay: Duration,
        _ work: @escaping @MainActor @Sendable (Owner) -> Void,
    ) {
        let owner = MainQueueOnly(value: owner)
        MainActor.assumeIsolated {
            run(for: owner.value) {
                try await Ambient.sleep(for: delay)
            } deliver: { @MainActor owner, settled in
                if case .success = settled {
                    work(owner)
                }
            }
        }
    }
}

@discardableResult
public func after(
    _ delay: Duration,
    on queue: DispatchQueue,
    clock: AnyClock? = nil,
    _ work: @escaping @Sendable () -> Void,
) -> Task<Void, Never> {
    let clock = clock ?? Ambient.current.clock
    return Task {
        do { try await clock.sleep(until: clock.now.advanced(by: delay)) } catch { return }
        guard !Task.isCancelled else { return }
        queue.async(execute: work)
    }
}
