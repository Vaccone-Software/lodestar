import Dispatch
import LodestarCore
import Stoic

public final class MLXGate: Sendable {
    public static let shared = MLXGate()

    public static let longestBlockingWait: Duration = .seconds(600)

    public typealias Permit = RevocableLock.Lease

    private let lane = RevocableLock(label: "mlx.lane")
    private let later = DispatchQueue(label: "com.vaccone.lodestar.mlx.later", qos: .userInitiated)

    public init() {}

    public var isHeld: Bool {
        lane.holding != nil
    }

    public var waiting: Int {
        lane.waiterCount
    }

    public func acquire(as holder: String = #function, within wait: Duration? = nil) async -> Permit? {
        try? await lane.acquire(as: holder, timeout: wait)
    }

    public func release(_ permit: Permit) {
        lane.release(permit)
    }

    public func takeBack(_ permit: Permit, because reason: String) {
        lane.revoke(permit, because: reason)
    }

    public func run<T: Sendable>(as holder: String = #function, within wait: Duration? = nil,
                                 _ work: @Sendable () async throws -> T) async rethrows -> T?
    {
        guard let permit = await acquire(as: holder, within: wait) else { return nil }
        defer { release(permit) }
        return try await work()
    }

    public func runBlocking<T>(as holder: String = #function, within wait: Duration = MLXGate.longestBlockingWait,
                               _ work: () throws -> T) throws -> T
    {
        let permit = try lane.acquireBlocking(as: holder, timeout: wait)
        defer { release(permit) }
        return try work()
    }

    public func runLater(as holder: String = #function, _ work: @escaping @Sendable () -> Void) {
        later.async { [self] in
            do {
                try runBlocking(as: holder, work)
            } catch {
                Log.error("mlx: the lane never came free", ["for": holder, "error": "\(error)"])
            }
        }
    }
}
