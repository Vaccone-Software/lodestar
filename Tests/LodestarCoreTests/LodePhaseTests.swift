@testable import LodestarEngine
@testable import LodestarWindows
import Stoic
import XCTest

final class LodePhaseTests: XCTestCase {
    private static let events: [LodePhase.Event] = [
        .held(true), .held(false), .summon(fresh: 1), .summon(fresh: 2), .grammarReset, .lost,
    ]

    func testTheGraph() {
        // graph: LodePhase
        let graph = StateGraph.explore(from: LodePhase.up, events: Self.events, transition: LodePhase.transition)
        XCTAssertTrue(graph.isComplete)
        XCTAssertEqual(graph.invalid.count, 0)
        let declared: [LodePhase] = [.up, .down, .phrase(1), .phrase(2), .unsure]
        XCTAssertEqual(graph.unreachable(of: declared), [])
        XCTAssertEqual(Set(graph.states), Set(declared))
        XCTAssertEqual(graph.deadEnds, [], "lode can always be let go and held again")
    }

    func testAPhraseIsOpenedOnlyUnderAHoldAndJoinedOnlyInsideIt() {
        XCTAssertEqual(LodePhase.phrase(summoningIn: .down, fresh: 3), .opens(3))
        XCTAssertEqual(LodePhase.phrase(summoningIn: .up, fresh: 3), .opens(3))
        XCTAssertEqual(LodePhase.phrase(summoningIn: .phrase(1), fresh: 3), .joins(1))
        XCTAssertEqual(LodePhase.up.after(.summon(fresh: 3)), .up, "a letter after the lift starts no phrase")
        XCTAssertEqual(LodePhase.phrase(1).after(.lost), .unsure)
        XCTAssertEqual(LodePhase.unsure.after(.held(true)), .down)
        XCTAssertEqual(LodePhase.phrase(summoningIn: .unsure, fresh: 4), .opens(4), "no phrase stands after an outage")
        XCTAssertEqual(LodePhase.phrase(1).after(.grammarReset), .down, "the hand is as it was")
    }

    func testAFreshHold() {
        XCTAssertTrue(LodePhase.isFreshHold(from: .up, held: true, shiftChanged: true))
        XCTAssertTrue(LodePhase.isFreshHold(from: .unsure, held: true, shiftChanged: false))
        XCTAssertFalse(LodePhase.isFreshHold(from: .unsure, held: true, shiftChanged: true))
        XCTAssertFalse(LodePhase.isFreshHold(from: .down, held: true, shiftChanged: false))
        XCTAssertFalse(LodePhase.isFreshHold(from: .phrase(1), held: true, shiftChanged: false))
        XCTAssertFalse(LodePhase.isFreshHold(from: .up, held: false, shiftChanged: false))
    }

    func testASummonIsAChordOnlyUnderTheUnbrokenHoldThatOpenedItsPhrase() {
        for seed: UInt64 in [3, 11, 99, 2026, 31337] {
            var rng = SeededLCG(seed)
            var core = EngineCore()
            let world = WorldStub()
            world.graph = ["g": .leaf, "b": .leaf, "e": .deeper, "eo": .leaf]
            var hand = false
            var standing: Int?
            var opened = Set<Int>()
            var summons = 0, chords = 0
            for step in 0 ..< 5000 {
                switch rng.next(10) {
                case 0, 1:
                    hand = true
                    core.lode(held: true)
                case 2, 3:
                    hand = false
                    standing = nil
                    core.lode(held: false)
                case 4:
                    for _ in 0 ..< rng.next(3) {
                        hand.toggle()
                    }
                    standing = nil
                    core.lodeLost()
                    if !core.isIdle {
                        _ = core.reset()
                    }
                case 5:
                    standing = nil
                    _ = core.reset()
                default:
                    let key = ["g", "b", "e", "o"][rng.next(4)]
                    let effects = core.keyDown(key: key, held: hand, shift: false, world: world)
                    for case let .summonGraph(_, beside, phrase) in effects {
                        summons += 1
                        if let open = standing {
                            XCTAssertEqual(phrase, .joins(open), "seed \(seed) step \(step): a letter of the hold")
                            XCTAssertTrue(beside)
                            chords += 1
                        } else {
                            guard case let .opens(id) = phrase else {
                                return XCTFail("seed \(seed) step \(step): \(phrase) joined a broken hold")
                            }
                            XCTAssertFalse(opened.contains(id), "seed \(seed) step \(step): a phrase id used twice")
                            opened.insert(id)
                            if hand {
                                standing = id
                            }
                        }
                    }
                }
            }
            XCTAssertGreaterThan(summons, 200, "seed \(seed): the walk summoned")
            XCTAssertGreaterThan(chords, 50, "seed \(seed): and composed")
        }
    }
}
