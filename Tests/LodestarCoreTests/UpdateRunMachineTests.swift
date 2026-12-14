import Foundation
@testable import LodestarConfig
@testable import LodestarCore
import Stoic
import XCTest

final class UpdateRunMachineTests: XCTestCase {
    typealias Run = UpdateRun
    private typealias Graph = StateGraph<Run.State, Run.Event>

    private static let release = Updater.Release(tag: "v9.9.9", version: [9, 9, 9], zipName: "lodestar-9.9.9.zip",
                                                 zipURL: "https://example.com/lodestar-9.9.9.zip")
    private static let bundle = URL(fileURLWithPath: "/tmp/staged/lodestar.app")
    private static let previous = URL(fileURLWithPath: "/Applications/lodestar.app.previous")

    private static func events(release: Updater.Release = release) -> [Run.Event] {
        [.check(.stable), .check(.preview), .feedUnreadable(seed: 1), .feedUnreadable(seed: 2), .nothingNewer,
         .refusedOffer(tag: "v9.9.8"), .offered(release), .downloaded, .downloadFailed(problem: "cut", seed: 1),
         .downloadFailed(problem: "cut", seed: 2), .staged(version: "9.9.9", bundle: bundle), .stageFailed("unpack failed"),
         .incompatible(version: "9.9.9", why: "needs macOS 28"), .apply, .swapped(previous: previous, because: "swapped"),
         .cannotSwap, .swapFailed("busy"),
         .turnedOff, .channel(.stable), .channel(.preview), .retryDue]
    }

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
        for state in graph.waitingForever {
            switch state {
            case .idle, .checking, .downloading, .staging, .ready, .applying: continue
            case .retryWait: XCTFail("a retry with no wait: \(state)")
            }
        }
    }

    func testTheRetryScheduleIsWalkedAndThenLeftToTheDailyCheck() throws {
        let first = Updater.retryDelay(afterFailures: 1, seed: 7)
        let second = Updater.retryDelay(afterFailures: 2, seed: 7)
        XCTAssertNotNil(first)
        XCTAssertNotNil(second)
        XCTAssertNil(Updater.retryDelay(afterFailures: 3, seed: 7), "two retries, then the daily check")
        XCTAssertNil(Updater.retryDelay(afterFailures: 0, seed: 7))
        XCTAssertEqual(first, Updater.retryDelay(afterFailures: 1, seed: 7), "the same seed, the same wait")
        XCTAssertTrue(try (Duration.seconds(450) ... Duration.seconds(900)).contains(XCTUnwrap(first)), "\(first!)")
        XCTAssertTrue(try (Duration.seconds(1800) ... Duration.seconds(3600)).contains(XCTUnwrap(second)), "\(second!)")
    }

    private func next(_ state: Run.State, _ event: Run.Event) -> (Run.State, [Run.Effect]) {
        switch Run.transition(from: state, on: event) {
        case let .to(next, effects): (next, effects)
        case let .stay(effects): (state, effects)
        case .ignore, .refuse, .invalid: (state, [])
        }
    }

    func testTurningUpdatesOffStopsEveryStepOfARunAndDropsAStagedBuild() {
        let run = Run.Run(channel: .stable)
        for state: Run.State in [.checking(run), .downloading(Self.release, run), .staging(Self.release, run),
                                 .retryWait(.init(channel: .stable, failures: 1), seed: 1)]
        {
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
                                 .ready(version: "9.9.9", channel: .stable, bundle: Self.bundle), .applying(version: "9.9.9")]
        {
            guard case .ignore = Run.transition(from: state, on: .check(.stable)) else {
                return XCTFail("a check restarted \(state)")
            }
        }
    }

    func testASwapBeginsOnlyFromAVerifiedBuild() {
        let run = Run.Run(channel: .stable)
        XCTAssertEqual(next(.ready(version: "9.9.9", channel: .stable, bundle: Self.bundle), .apply).0,
                       .applying(version: "9.9.9"))
        for state: Run.State in [.idle, .checking(run), .downloading(Self.release, run), .staging(Self.release, run),
                                 .applying(version: "9.9.9"), .retryWait(.init(channel: .stable, failures: 1), seed: 1)]
        {
            XCTAssertEqual(next(state, .apply).0, state, "\(state)")
        }
    }

    func testASwapMadeIsRecordedBeforeItIsHandedOver() {
        let applying = Run.State.applying(version: "9.9.9")
        let (after, effects) = next(applying, .swapped(previous: Self.previous, because: "swapped in"))
        XCTAssertEqual(after, applying)
        XCTAssertEqual(effects, [.record(.apply, tag: "9.9.9", because: "swapped in"),
                                 .handOver(version: "9.9.9", previous: Self.previous)])
        XCTAssertEqual(next(.ready(version: "9.9.9", channel: .stable, bundle: Self.bundle),
                            .swapped(previous: Self.previous, because: "swapped in")).1, [], "nothing was swapped")
    }

    private struct LCG {
        var state: UInt64
        mutating func next(_ bound: Int) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((state >> 33) % UInt64(bound))
        }
    }

    func testWalksKeepTheRunHonest() {
        let releases = [Self.release, Updater.Release(tag: "v9.9.10", version: [9, 9, 10], zipName: "lodestar-9.9.10.zip",
                                                      zipURL: "https://example.com/lodestar-9.9.10.zip")]
        for seed in [1, 2, 3, 42, 2026] as [UInt64] {
            var random = LCG(state: seed)
            var state = Run.State.idle
            var followed = Updater.Channel.stable
            var failures = 0
            for step in 0 ..< 4000 {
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
                        .filter {
                            if case .check = $0 {
                                false
                            } else if case .channel = $0 {
                                false
                            } else {
                                true
                            }
                        }
                    event = all[random.next(all.count)]
                }
                let before = state
                let (after, effects) = next(state, event)
                state = after
                let where_ = "seed \(seed) step \(step): \(before) + \(event) -> \(after)"

                switch event {
                case .feedUnreadable, .downloadFailed:
                    if before != after {
                        failures += 1
                    }
                default: break
                }
                if case .idle = after {
                    failures = 0
                }
                if case .checking = after, case .idle = before {
                    failures = 0
                }

                switch after {
                case let .checking(run), let .downloading(_, run), let .staging(_, run), let .retryWait(run, _):
                    XCTAssertEqual(run.channel, followed, where_)
                    XCTAssertEqual(run.failures, failures, where_)
                    XCTAssertLessThanOrEqual(run.failures, 2, where_)
                case let .ready(_, channel, _):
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
