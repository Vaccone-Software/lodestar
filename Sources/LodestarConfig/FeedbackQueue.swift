import Foundation
import LodestarCore
import Stoic
import StoicHTTP
import StoicStore

public actor FeedbackQueue {
    public enum Submission: Equatable, Sendable {
        case delivered
        case queued
        case refused
        case notSaved
    }

    public static let launchDelay = Duration.seconds(20)

    public static let retrySchedule: Schedule =
        .delays([.seconds(60), .seconds(300), .seconds(1800)]).schedule
            .andThen(.fixed(.seconds(3600)))
            .jittered(.equal)

    static let policy = DeliveryPolicy(
        schedule: Schedule.immediate.attempts(1), classify: .standard, budget: RetryBudget(), onFailure: .stopAtFirst,
        onUndecodable: .discard,
    )

    private struct Unsent: Error {
        let reason: FeedbackOutcome.Reason
    }

    public static func privateFileSystem() -> PosixFileSystem {
        PosixFileSystem(newFileMode: 0o600, newDirectoryMode: 0o700)
    }

    private let directory: URL
    private let client: HTTPClient
    private let fileSystem: any FileSystem
    private let schedule: Schedule

    private var outbox: Outbox<FeedbackEntry>?
    private var deliveries: [Int: Going] = [:]
    private var deliveryCount = 0

    private struct Going {
        let cancel: @Sendable () -> Void
        let finished: Task<Void, Never>
    }

    private var loop: (id: Int, task: Task<Void, Never>)?
    private var loops = 0

    var deliveriesInProgress: Int {
        deliveries.count
    }

    private(set) var runsEnded = 0

    public init(directory: URL, client: HTTPClient = Feedback.client(), schedule: Schedule = FeedbackQueue.retrySchedule,
                fileSystem: any FileSystem = FeedbackQueue.privateFileSystem())
    {
        self.directory = directory
        self.client = client
        self.schedule = schedule
        self.fileSystem = fileSystem
    }

    public func submit(_ feedback: Feedback) async -> Submission {
        guard let outbox = openOutbox() else { return .notSaved }
        let key = IdempotencyKey.random()
        do {
            try await outbox.enqueue(FeedbackEntry(feedback), key: key)
        } catch {
            Log.error("feedback: could not save a note", ["error": "\(error.kind)"])
            return .notSaved
        }
        let outcome = await delivery { () async -> DeliveryOutcome? in
            do {
                return try await outbox.deliver(key) { entry in try await self.attempt(entry) }
            } catch is CancellationError {
                return nil
            } catch {
                Log.error("feedback: could not record a delivery", ["error": "\(error)"])
                return nil
            }
        }
        switch outcome {
        case .delivered?:
            await sendTheRest()
            return .delivered
        case .discarded?:
            await sendTheRest()
            return .refused
        case .failed?, .kept?, .notPending?, nil:
            startLoop(delayFirst: nil)
            return .queued
        }
    }

    private func sendTheRest() async {
        guard await hasPending() else { return }
        await drain(why: "after a send")
    }

    public var pendingCount: Int {
        get async { await outbox?.pendingCount ?? 0 }
    }

    func loopFinished() async {
        await loop?.task.value
    }

    public func resume(after delay: Duration = FeedbackQueue.launchDelay) {
        guard (try? fileSystem.exists(directory.path)) == true else { return }
        startLoop(delayFirst: delay)
    }

    public func shutdown() async {
        loop?.task.cancel()
        let finishing = loop?.task
        loop = nil
        await finishing?.value
        let going = Array(deliveries.values)
        for delivery in going {
            delivery.cancel()
        }
        for delivery in going {
            await delivery.finished.value
        }
        if let outbox {
            do {
                try await outbox.close()
            } catch {
                Log.warning("feedback: the outbox did not close cleanly", ["error": "\(error.kind)"])
            }
        }
        outbox = nil
    }

    private func startLoop(delayFirst: Duration?) {
        loop?.task.cancel()
        loops += 1
        let id = loops
        let schedule = schedule
        let task = Task { [weak self] in
            await recur(schedule, label: "feedback") { run in
                guard let self else { return .stop }
                if run.number == 1 {
                    if let delayFirst {
                        do {
                            try await Ambient.sleep(for: delayFirst)
                        } catch {
                            return .stop
                        }
                        await self.drain(why: "launch")
                    }
                } else {
                    await self.drain(why: "retry")
                }
                return await self.hasPending() ? .continue : .stop
            }
            await self?.loopEnded(id)
        }
        loop = (id, task)
    }

    private func loopEnded(_ id: Int) {
        if loop?.id == id {
            loop = nil
        }
    }

    private func hasPending() async -> Bool {
        guard let outbox = openOutbox() else { return true }
        return await outbox.pendingCount > 0
    }

    private func delivery<Result: Sendable>(_ work: @escaping @Sendable () async -> Result) async -> Result {
        deliveryCount += 1
        let id = deliveryCount
        let task = Task { await work() }
        deliveries[id] = Going(cancel: { task.cancel() }, finished: Task { _ = await task.value })
        defer { deliveries[id] = nil }
        return await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    private func drain(why: String) async {
        guard let outbox = openOutbox() else { return }
        await delivery { await self.deliver(outbox, why: why) }
        runsEnded += 1
    }

    private func deliver(_ outbox: Outbox<FeedbackEntry>, why: String) async {
        do {
            let report = try await outbox.deliverPending { @Sendable entry in try await self.attempt(entry) }
            if report.wasAlreadyRunning {
                Log.info("feedback", ["run": why, "skipped": "busy", "pending": report.remaining])
                return
            }
            for dropped in report.discarded where dropped.reason == .undecodable {
                Log.error("feedback: dropped a queued note that no longer reads")
            }
            Log.info("feedback", ["run": why, "delivered": report.delivered.count,
                                  "refused": report.discarded.count, "failed": report.failed.count,
                                  "pending": report.remaining])
        } catch is CancellationError {
        } catch {
            Log.error("feedback: could not record a delivery", ["error": "\(error)"])
        }
    }

    private nonisolated func attempt(_ entry: Outbox<FeedbackEntry>.Entry) async throws -> DeliveryResult {
        let outcome: FeedbackOutcome
        do {
            let response = try await client.send(entry.item.feedback.httpRequest, idempotencyKey: entry.key)
            outcome = .classify(response)
        } catch let cancellation as CancellationError {
            throw cancellation
        } catch {
            outcome = .classify(error)
        }
        Log.info("feedback", ["outcome": outcome.word, "report": entry.item.feedback.diagnostics == nil ? "no" : "yes"])
        switch outcome {
        case .delivered: return .delivered
        case .refused: return .discard(reason: "refused")
        case let .unsent(reason): throw Unsent(reason: reason)
        }
    }

    private func openOutbox() -> Outbox<FeedbackEntry>? {
        if let outbox {
            return outbox
        }
        do {
            try fileSystem.createDirectory(directory.path)
            Paths.excludeFromBackup(directory)
            let opened = try Outbox<FeedbackEntry>.open(
                at: directory.appendingPathComponent("outbox").path, codec: FeedbackEntry.codec,
                fileSystem: fileSystem, policy: Self.policy,
                journalOptions: .init(crossProcessLock: true, lostSnapshot: .acceptLoss),
            )
            let report = opened.openReport
            if report.lostSnapshot || !report.corruption.isEmpty {
                Log.warning("feedback: the outbox was damaged", [
                    "lost_snapshot": report.lostSnapshot ? "yes" : "no",
                    "damaged_stretches": report.corruption.count,
                    "records_lost": report.corruptRecords,
                ])
            }
            outbox = opened
            return opened
        } catch {
            Log.error("feedback: could not open the outbox", ["error": "\(error.kind)"])
            return nil
        }
    }
}
