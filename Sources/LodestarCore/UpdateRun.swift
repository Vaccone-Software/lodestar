import Foundation
import Stoic

public enum UpdateRun: Lifecycle {
    public static let name = "lodestar.update-run"

    public enum Principal: Hashable, Sendable, Codable { case lodestar }

    public struct Run: Hashable, Sendable, Codable {
        public var channel: Updater.Channel
        public var failures: Int

        public init(channel: Updater.Channel, failures: Int = 0) {
            self.channel = channel
            self.failures = failures
        }
    }

    public enum State: Hashable, Sendable, Codable {
        case idle
        case checking(Run)
        case downloading(Updater.Release, Run)
        case staging(Updater.Release, Run)
        case ready(version: String, channel: Updater.Channel, bundle: URL)
        case applying(version: String)
        case retryWait(Run, seed: UInt64)
    }

    public enum Event: Hashable, Sendable, Codable {
        case check(Updater.Channel)
        case feedUnreadable(seed: UInt64)
        case nothingNewer
        case refusedOffer(tag: String)
        case offered(Updater.Release)
        case downloaded
        case downloadFailed(problem: String, seed: UInt64)
        case staged(version: String, bundle: URL)
        case stageFailed(String)
        case incompatible(version: String, why: String)
        case apply
        case cannotSwap
        case swapFailed(String)
        case turnedOff
        case channel(Updater.Channel)
        case retryDue
    }

    public enum Note: Hashable, Sendable, Codable {
        case couldNotCheck
        case newest
        case alreadyFailed(tag: String)
        case found(tag: String)
        case notDownloaded
        case failedItsCheck
        case incompatible(version: String, why: String)
        case takingOver(version: String)
        case didNotInstall

        public var always: Bool {
            if case .incompatible = self { return true }
            return false
        }
    }

    public enum Effect: Hashable, Sendable, Codable {
        case offer(tag: String, because: String)
        case record(ReleaseOnThisMac.Event, tag: String, because: String)
        case refuse(tag: String)
        case clearStaging
        case say(Note)
        case retrying(after: Duration, failures: Int)
        case reachedReady
    }

    public static func transition(from state: State, on event: Event) -> Step {
        switch (state, event) {
        case (.idle, .check(let channel)):
            return .to(.checking(Run(channel: channel)))
        case (.retryWait(let run, _), .check(let channel)):
            return .to(.checking(Run(channel: channel, failures: channel == run.channel ? run.failures : 0)))
        case (.checking, .check), (.downloading, .check), (.staging, .check), (.ready, .check), (.applying, .check):
            return .ignore
        case (.retryWait(let run, _), .retryDue):
            return .to(.checking(run))

        case (.checking(let run), .feedUnreadable(let seed)):
            return failed(run, seed: seed, effects: [.say(.couldNotCheck)])
        case (.checking, .nothingNewer):
            return .to(.idle, effects: [.say(.newest)])
        case (.checking, .refusedOffer(let tag)):
            return .to(.idle, effects: [.say(.alreadyFailed(tag: tag))])
        case (.checking(let run), .offered(let release)):
            return .to(.downloading(release, run), effects: [
                .offer(tag: release.tag, because: "the \(run.channel.rawValue) feed offered it"),
                .say(.found(tag: release.tag)),
            ])

        case (.downloading(let release, let run), .downloaded):
            return .to(.staging(release, run))
        case (.downloading(let release, let run), .downloadFailed(let problem, let seed)):
            return failed(run, seed: seed, effects: [
                .record(.failed, tag: release.tag, because: "the download failed: \(problem)"),
                .say(.notDownloaded),
            ])

        case (.staging(let release, let run), .staged(let version, let bundle)):
            return .to(.ready(version: version, channel: run.channel, bundle: bundle), effects: [
                .record(.verified, tag: release.tag, because: "its signature, identity and version \(version) checked out"),
                .reachedReady,
            ])
        case (.staging(let release, _), .stageFailed(let why)):
            return .to(.idle, effects: [.record(.failed, tag: release.tag, because: why), .clearStaging, .say(.failedItsCheck)])
        case (.staging(let release, _), .incompatible(let version, let why)):
            return .to(.idle, effects: [
                .refuse(tag: release.tag),
                .record(.incompatible, tag: release.tag, because: "this Mac \(why)"),
                .clearStaging,
                .say(.incompatible(version: version, why: why)),
            ])

        case (.ready(let version, _, _), .apply):
            return .to(.applying(version: version), effects: [.say(.takingOver(version: version))])
        case (.ready(let version, _, _), .cannotSwap):
            return .to(.idle, effects: [.record(.abandon, tag: version, because: "the install can no longer be swapped"), .clearStaging])
        case (.applying(let version), .swapFailed(let why)):
            return .to(.idle, effects: [.record(.failed, tag: version, because: "the swap failed: \(why)"), .clearStaging, .say(.didNotInstall)])

        case (.checking, .turnedOff), (.retryWait, .turnedOff):
            return .to(.idle)
        case (.downloading(let release, _), .turnedOff), (.staging(let release, _), .turnedOff):
            return .to(.idle, effects: [.record(.abandon, tag: release.tag, because: "updates were turned off"), .clearStaging])
        case (.ready(let version, _, _), .turnedOff):
            return .to(.idle, effects: [.record(.abandon, tag: version, because: "updates were turned off"), .clearStaging])

        case (.checking(let run), .channel(let channel)) where channel != run.channel,
             (.retryWait(let run, _), .channel(let channel)) where channel != run.channel:
            return .to(.idle)
        case (.downloading(let release, let run), .channel(let channel)) where channel != run.channel,
             (.staging(let release, let run), .channel(let channel)) where channel != run.channel:
            return .to(.idle, effects: [
                .record(.abandon, tag: release.tag, because: "the channel changed to \(channel.rawValue)"), .clearStaging,
            ])
        case (.ready(let version, let followed, _), .channel(let channel)) where channel != followed:
            return .to(.idle, effects: [
                .record(.abandon, tag: version, because: "the channel changed to \(channel.rawValue)"), .clearStaging,
            ])

        default:
            return .ignore
        }
    }

    private static func failed(_ run: Run, seed: UInt64, effects: [Effect]) -> Step {
        let next = Run(channel: run.channel, failures: run.failures + 1)
        guard let delay = Updater.retryDelay(afterFailures: next.failures, seed: seed) else {
            return .to(.idle, effects: effects)
        }
        return .to(.retryWait(next, seed: seed), effects: effects + [.retrying(after: delay, failures: next.failures)])
    }

    public static func timeout(in state: State) -> Timeout? {
        guard case .retryWait(let run, let seed) = state,
              let delay = Updater.retryDelay(afterFailures: run.failures, seed: seed) else { return nil }
        return .after(delay, send: .retryDue)
    }
}
