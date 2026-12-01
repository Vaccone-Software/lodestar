import Foundation
import Stoic
import XCTest
@testable import LodestarCore

/// The update run as a definition: what its graph says, what no walk through
/// it may do, and the rules the controller's bugs broke (a run the switch
/// stopped staged anyway, a failing download restarted the retry schedule, a
/// channel switch installed the old channel's build, a press did not join).
final class UpdateRunMachineTests: XCTestCase {
    typealias Run = UpdateRun
    private typealias Graph = StateGraph<Run.State, Run.Event>

    private static let release = Updater.Release(tag: "v9.9.9", version: [9, 9, 9], zipName: "lodestar-9.9.9.zip",
                                                 zipURL: "https://example.com/lodestar-9.9.9.zip")
    private static let bundle = URL(fileURLWithPath: "/tmp/staged/lodestar.app")

    /// Every event, with representative payloads: both channels, two seeds
    /// (two draws of each wait), one of everything else.
    private static func events(release: Updater.Release = release) -> [Run.Event] {
        [.check(.stable), .check(.preview), .feedUnreadable(seed: 1), .feedUnreadable(seed: 2), .nothingNewer,
         .refusedOffer(tag: "v9.9.8"), .offered(release), .downloaded, .downloadFailed(problem: "cut", seed: 1),
         .downloadFailed(problem: "cut", seed: 2), .staged(version: "9.9.9", bundle: bundle), .stageFailed("unpack failed"),
         .incompatible(version: "9.9.9", why: "needs macOS 28"), .apply, .cannotSwap, .swapFailed("busy"),
         .turnedOff, .channel(.stable), .channel(.preview), .retryDue]
    }

    // MARK: - The graph

    func testTheGraphIsCompleteHasNoDeadEndAndEveryWaitEnds() {
        // graph: UpdateRun
        let graph = Graph.explore(Run.self, from: [.idle], events: Self.events())
        XCTAssertTrue(graph.isComplete)
        XCTAssertEqual(graph.invalid.count, 0)
        XCTAssertEqual(graph.undeclaredDeadEnds, [])
        XCTAssertEqual(graph.finalWithExits, [])
        XCTAssertEqual(graph.stuckTimeouts, [], "every retry's wait moves it")
        XCTAssertEqual(graph.timedCycles, [], "the retries end: the schedule is spent")
        let representative: [Run.State] = [
            .idle,
            .checking(.init(channel: .stable)), .checking(.init(channel: .preview, failures: 2)),
            .downloading(Self.release, .init(channel: .stable, failures: 1)),
            .staging(Self.release, .init(channel: .preview)),
            .ready(version: "9.9.9", channel: .stable, bundle: Self.bundle),
            .ready(version: "9.9.9", channel: .preview, bundle: Self.bundle),
            .applying(version: "9.9.9"),
            .retryWait(.init(channel: .stable, failures: 1), seed: 1),
            .retryWait(.init(channel: .preview, failures: 2), seed: 2),
        ]
        XCTAssertEqual(graph.unreachable(of: representative), [])
        // Nothing waits for ever but rest, a run waiting on its own work, and
        // a build waiting for its moment.
        for state in graph.waitingForever {
            switch state {
            case .idle, .checking, .downloading, .staging, .ready, .applying: continue
            case .retryWait: XCTFail("a retry with no wait: \(state)")
            }
        }
    }

    func testTheRetryScheduleIsWalkedAndThenLeftToTheDailyCheck() {
        let first = Updater.retryDelay(afterFailures: 1, seed: 7)
        let second = Updater.retryDelay(afterFailures: 2, seed: 7)
        XCTAssertNotNil(first)
        XCTAssertNotNil(second)
        XCTAssertNil(Updater.retryDelay(afterFailures: 3, seed: 7), "two retries, then the daily check")
        XCTAssertNil(Updater.retryDelay(afterFailures: 0, seed: 7))
        XCTAssertEqual(first, Updater.retryDelay(afterFailures: 1, seed: 7), "the same seed, the same wait")
        // Equal jitter: between half and the whole of each step.
        XCTAssertTrue((Duration.seconds(450)...Duration.seconds(900)).contains(first!), "\(first!)")
        XCTAssertTrue((Duration.seconds(1800)...Duration.seconds(3600)).contains(second!), "\(second!)")
    }

    // MARK: - The four bugs, as transitions

    private func next(_ state: Run.State, _ event: Run.Event) -> (Run.State, [Run.Effect]) {
        switch Run.transition(from: state, on: event) {
        case .to(let next, let effects): return (next, effects)
        case .stay(let effects): return (state, effects)
        case .ignore, .refuse, .invalid: return (state, [])
        }
    }

    func testTurningUpdatesOffStopsEveryStepOfARunAndDropsAStagedBuild() {
        let run = Run.Run(channel: .stable)
        for state: Run.State in [.checking(run), .downloading(Self.release, run), .staging(Self.release, run),
                                 .retryWait(.init(channel: .stable, failures: 1), seed: 1)] {
            XCTAssertEqual(next(state, .turnedOff).0, .idle, "\(state)")
        }
        let (rest, effects) = next(.ready(version: "9.9.9", channel: .stable, bundle: Self.bundle), .turnedOff)
        XCTAssertEqual(rest, .idle)
        XCTAssertTrue(effects.contains(.clearStaging))
        XCTAssertTrue(effects.contains(.record(.abandon, tag: "9.9.9", because: "updates were turned off")))
        XCTAssertEqual(next(.applying(version: "9.9.9"), .turnedOff).0, .applying(version: "9.9.9"), "a swap made is not undone")
    }

    func testAFailedDownloadCountsOnFromTheFailuresBeforeIt() {
        let (wait, _) = next(.downloading(Self.release, .init(channel: .stable, failures: 1)),
                             .downloadFailed(problem: "digest", seed: 3))
        XCTAssertEqual(wait, .retryWait(.init(channel: .stable, failures: 2), seed: 3))
        let (spent, _) = next(.downloading(Self.release, .init(channel: .stable, failures: 2)),
                              .downloadFailed(problem: "digest", seed: 3))
        XCTAssertEqual(spent, .idle)
        // The feed answering does not start the count again.
        XCTAssertEqual(next(.checking(.init(channel: .stable, failures: 2)), .offered(Self.release)).0,
                       .downloading(Self.release, .init(channel: .stable, failures: 2)))
    }

    func testAChannelSwitchLeavesNothingOfTheOldChannelToInstall() {
        let (rest, effects) = next(.ready(version: "9.9.9", channel: .preview, bundle: Self.bundle), .channel(.stable))
        XCTAssertEqual(rest, .idle)
        XCTAssertTrue(effects.contains(.clearStaging))
        let staying = Run.State.ready(version: "9.9.9", channel: .stable, bundle: Self.bundle)
        XCTAssertEqual(next(staying, .channel(.stable)).0, staying, "the channel it already follows")
    }

    func testACheckJoinsARunUnderWayAndNeverRestartsIt() {
        for state: Run.State in [.checking(.init(channel: .stable)), .downloading(Self.release, .init(channel: .stable)),
                                 .staging(Self.release, .init(channel: .stable)),
                                 .ready(version: "9.9.9", channel: .stable, bundle: Self.bundle), .applying(version: "9.9.9")] {
            guard case .ignore = Run.transition(from: state, on: .check(.stable)) else {
                return XCTFail("a check restarted \(state)")
            }
        }
    }

    /// Single flight: a swap begins only from a verified build, never from
    /// a run under way or from a swap in flight (two pipelines once
    /// destroyed an install).
    func testASwapBeginsOnlyFromAVerifiedBuild() {
        let run = Run.Run(channel: .stable)
        XCTAssertEqual(next(.ready(version: "9.9.9", channel: .stable, bundle: Self.bundle), .apply).0,
                       .applying(version: "9.9.9"))
        for state: Run.State in [.idle, .checking(run), .downloading(Self.release, run), .staging(Self.release, run),
                                 .applying(version: "9.9.9"), .retryWait(.init(channel: .stable, failures: 1), seed: 1)] {
            XCTAssertEqual(next(state, .apply).0, state, "\(state)")
        }
    }

    // MARK: - Invariants on random walks

    /// A simple LCG, so the walks are the same every run.
    private struct LCG {
        var state: UInt64
        mutating func next(_ bound: Int) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((state >> 33) % UInt64(bound))
        }
    }

    /// The channel followed is the one the controller sends: a check names
    /// it, and a switch is sent before any check for the new one. After
    /// every step: a run and a waiting build are the followed channel's;
    /// nothing is under way or waiting once updates are turned off; the
    /// failures a run carries are the failed checks since it left rest; and
    /// a swap begins only from a verified build.
    func testWalksKeepTheRunHonest() {
        let releases = [Self.release, Updater.Release(tag: "v9.9.10", version: [9, 9, 10], zipName: "lodestar-9.9.10.zip",
                                                      zipURL: "https://example.com/lodestar-9.9.10.zip")]
        for seed in [1, 2, 3, 42, 2026] as [UInt64] {
            var random = LCG(state: seed)
            var state = Run.State.idle
            var followed = Updater.Channel.stable
            var failures = 0
            for step in 0..<4_000 {
                var event: Run.Event
                switch random.next(8) {
                case 0: event = .check(followed)
                case 1:
                    followed = random.next(2) == 0 ? .stable : .preview
                    event = .channel(followed)
                case 2: event = .turnedOff
                case 3: event = .retryDue
                default:
                    let all = Self.events(release: releases[random.next(2)])
                        .filter { if case .check = $0 { false } else if case .channel = $0 { false } else { true } }
                    event = all[random.next(all.count)]
                }
                let before = state
                let (after, effects) = next(state, event)
                state = after
                let where_ = "seed \(seed) step \(step): \(before) + \(event) -> \(after)"

                switch event {
                case .feedUnreadable, .downloadFailed:
                    if before != after { failures += 1 }
                default: break
                }
                if case .idle = after { failures = 0 }
                if case .checking = after, case .idle = before { failures = 0 }

                switch after {
                case .checking(let run), .downloading(_, let run), .staging(_, let run), .retryWait(let run, _):
                    XCTAssertEqual(run.channel, followed, where_)
                    XCTAssertEqual(run.failures, failures, where_)
                    XCTAssertLessThanOrEqual(run.failures, 2, where_)
                case .ready(_, let channel, _):
                    XCTAssertEqual(channel, followed, "a build waiting is the followed channel's: \(where_)")
                case .idle, .applying: break
                }
                if case .turnedOff = event {
                    switch after {
                    case .idle, .applying: break
                    default: XCTFail("updates off, and still \(after): \(where_)")
                    }
                }
                if case .applying = after, before != after {
                    guard case .ready = before else { return XCTFail("a swap not from a verified build: \(where_)") }
                }
                if effects.contains(.reachedReady) {
                    guard case .ready = after else { return XCTFail(where_) }
                }
            }
        }
    }
}
