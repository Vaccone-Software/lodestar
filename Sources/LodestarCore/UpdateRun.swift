import Foundation
import Stoic

/// One update run in this process, from a check to a swap: declared once
/// (Stoic design/07, design/27) and run live by `UpdateController`, whose
/// work in each state (the feed, the download, the unpack and the signature
/// checks) belongs to that state's visit. Leaving a state cancels its work
/// and drops whatever it says late, which is what makes turning updates off
/// or switching the channel stop a run, rather than a flag each step had to
/// remember to read.
///
/// One run at a time, ever: a check asked for while a run is under way joins
/// it (two pipelines moving the same bundle destroyed an install once), and
/// `applying` is never left: after the swap this process only waits to be
/// taken over. Who is waiting for the run (the menu's press) is not part of
/// it: a press joins a run without restarting its work, which entering a
/// state again would.
///
/// The release's record across launches is `ReleaseOnThisMac`; the events it
/// is told are this machine's effects, so a result that arrives after the run
/// was stopped tells it nothing.
public enum UpdateRun: Lifecycle {
    public static let name = "lodestar.update-run"

    /// Nothing is recorded: the machine is live, and only this app steps it.
    public enum Principal: Hashable, Sendable, Codable { case lodestar }

    /// What a run carries from the check to the staged build: the channel it
    /// asked, and the checks that failed in a row before it, so a failing
    /// download walks the retry schedule rather than starting it again.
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
        /// The feed is being read.
        case checking(Run)
        case downloading(Updater.Release, Run)
        /// Unpacked and checked: integrity, identity, version, this Mac.
        case staging(Updater.Release, Run)
        /// A verified build waits at `bundle` for a quiet moment, or a press.
        case ready(version: String, channel: Updater.Channel, bundle: URL)
        /// Swapped, or swapping: never left in this process.
        case applying(version: String)
        /// A check failed; it is asked again when the schedule says
        /// (`Updater.retryDelay`, drawn from `seed`).
        case retryWait(Run, seed: UInt64)
    }

    public enum Event: Hashable, Sendable, Codable {
        /// The menu's press or the periodic check, for the channel followed now.
        case check(Updater.Channel)
        /// The feed could not be read, or held no release with a zip.
        /// `seed` draws the wait before the next try.
        case feedUnreadable(seed: UInt64)
        case nothingNewer
        /// The newer release failed its handover here once.
        case refusedOffer(tag: String)
        case offered(Updater.Release)
        case downloaded
        case downloadFailed(problem: String, seed: UInt64)
        case staged(version: String, bundle: URL)
        case stageFailed(String)
        case incompatible(version: String, why: String)
        /// The moment came (quiet, or a press): swap.
        case apply
        /// The install can no longer be swapped: the staged build goes.
        case cannotSwap
        case swapFailed(String)
        case turnedOff
        case channel(Updater.Channel)
        /// The retry's wait is over.
        case retryDue
    }

    /// What a run says. Said only to someone waiting for it, except where
    /// `always` says otherwise.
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

        /// A build this Mac cannot run is said once, whoever is waiting.
        public var always: Bool {
            if case .incompatible = self { return true }
            return false
        }
    }

    public enum Effect: Hashable, Sendable, Codable {
        /// The release's record: offered by the feed, its download begun.
        case offer(tag: String, because: String)
        /// One event on the release's record.
        case record(ReleaseOnThisMac.Event, tag: String, because: String)
        /// The refusal tombstone, for a build this Mac cannot run.
        case refuse(tag: String)
        /// The zip and the staging folder go.
        case clearStaging
        case say(Note)
        /// A check failed and is asked again in `after`.
        case retrying(after: Duration, failures: Int)
        /// A verified build is waiting: swapped at once if someone asked.
        case reachedReady
    }

    public static func transition(from state: State, on event: Event) -> Step {
        switch (state, event) {
        // A check starts a run from rest, and joins one under way.
        case (.idle, .check(let channel)):
            return .to(.checking(Run(channel: channel)))
        case (.retryWait(let run, _), .check(let channel)):
            return .to(.checking(Run(channel: channel, failures: channel == run.channel ? run.failures : 0)))
        case (.checking, .check), (.downloading, .check), (.staging, .check), (.ready, .check), (.applying, .check):
            return .ignore
        case (.retryWait(let run, _), .retryDue):
            return .to(.checking(run))

        // The feed's answer.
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

        // The download.
        case (.downloading(let release, let run), .downloaded):
            return .to(.staging(release, run))
        case (.downloading(let release, let run), .downloadFailed(let problem, let seed)):
            return failed(run, seed: seed, effects: [
                .record(.failed, tag: release.tag, because: "the download failed: \(problem)"),
                .say(.notDownloaded),
            ])

        // Staging.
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

        // The swap.
        case (.ready(let version, _, _), .apply):
            return .to(.applying(version: version), effects: [.say(.takingOver(version: version))])
        case (.ready(let version, _, _), .cannotSwap):
            return .to(.idle, effects: [.record(.abandon, tag: version, because: "the install can no longer be swapped"), .clearStaging])
        case (.applying(let version), .swapFailed(let why)):
            return .to(.idle, effects: [.record(.failed, tag: version, because: "the swap failed: \(why)"), .clearStaging, .say(.didNotInstall)])

        // Updates turned off: whatever is under way stops, and a staged build
        // goes with it, or a forced check would install it stale weeks later.
        case (.checking, .turnedOff), (.retryWait, .turnedOff):
            return .to(.idle)
        case (.downloading(let release, _), .turnedOff), (.staging(let release, _), .turnedOff):
            return .to(.idle, effects: [.record(.abandon, tag: release.tag, because: "updates were turned off"), .clearStaging])
        case (.ready(let version, _, _), .turnedOff):
            return .to(.idle, effects: [.record(.abandon, tag: version, because: "updates were turned off"), .clearStaging])

        // Another channel: a run for the old one, or its build, is not this
        // Mac's to install. The next check asks the new channel.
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

        // What the state is not waiting for: a result its visit did not ask
        // for (a later one is dropped as stale before it gets here), a
        // channel it already follows, a switch with nothing to stop.
        default:
            return .ignore
        }
    }

    /// A check that failed: asked again when the schedule says, or, once it
    /// is spent, left to the daily check.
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
