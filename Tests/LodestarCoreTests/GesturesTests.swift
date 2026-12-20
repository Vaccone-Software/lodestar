@testable import LodestarCore
@testable import LodestarEngine
import XCTest

final class GesturesTests: XCTestCase {
    func testNamesAreUnique() {
        let names = Gestures.roster.map(\.name)
        XCTAssertEqual(names.count, Set(names).count)
    }

    func testTheWholeAlphabetBelongsToTheGraph() {
        XCTAssertEqual(Gestures.graphLetters.count, 26)
        XCTAssertTrue(Gestures.reservedLetters.isEmpty,
                      "every verb lives on a key the graph cannot want")
        for returned in ["o", "x", "z"] {
            XCTAssertTrue(Gestures.graphLetters.contains(returned),
                          "\(returned) rejoined the graph when its verb moved")
        }
    }

    func testRosterOwnsExactlyTheKeysTheEngineClaims() {
        var claimed = Set<String>()
        for key in Set(Keys.ansi.values) {
            var core = EngineCore()
            let effects = core.keyDown(key: key, held: true, shift: false,
                                       world: WorldStub())
            if effects != [.passThrough] {
                claimed.insert(key)
            }
        }
        var owned = Set<String>()
        for verb in Gestures.roster {
            for key in verb.keys {
                XCTAssertTrue(owned.insert(key).inserted, "key '\(key)' claimed twice")
            }
        }
        XCTAssertEqual(claimed, owned)
    }

    func testDisabledKeysMapsFalseTogglesOnly() {
        let keys = Gestures.disabledKeys(from: ["scroll": false, "hints": true,
                                                "display-move": false, "unknown": false])
        XCTAssertEqual(keys, ["`", "[", "]"])
    }

    func testDisablingGraphFreesChainStarters() {
        let keys = Gestures.disabledKeys(from: ["graph": false])
        XCTAssertEqual(keys.count, 27)
        XCTAssertTrue(keys.contains("a"))
        XCTAssertTrue(keys.contains("="), "with no letters there is nothing to change")
        XCTAssertTrue(keys.contains("z"), "Z is the graph's since undo moved")
    }
}
