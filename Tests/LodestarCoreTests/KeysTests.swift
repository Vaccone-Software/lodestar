@testable import LodestarCore
@testable import LodestarEngine
import XCTest

final class KeysTests: XCTestCase {
    override func tearDown() {
        Keys.apply(overrides: [:])
        super.tearDown()
    }

    func testDefaultTableHasNoDuplicateNames() {
        var byName: [String: [Int64]] = [:]
        for (code, name) in Keys.names {
            byName[name, default: []].append(code)
        }
        XCTAssertEqual(byName.filter { $0.value.count > 1 }, [:])
    }

    func testAnOverrideOutranksTheBuiltInEntryItCollidesWith() {
        XCTAssertEqual(Keys.codes["v"], 9, "the ANSI keycode, before any override")
        Keys.apply(overrides: [50: "v"])
        XCTAssertEqual(Keys.name(for: 50), "v")
        XCTAssertEqual(Keys.codes["v"], 50, "the override is the point of writing it")
    }

    func testCollidingOverridesResolveDeterministically() {
        for _ in 0 ..< 20 {
            Keys.apply(overrides: [50: "v", 42: "v"])
            XCTAssertEqual(Keys.codes["v"], 42, "lowest keycode breaks the tie, every time")
        }
    }

    func testEveryCharacterKeyTypesSomething() {
        for (_, name) in Keys.ansi where name.count == 1 {
            XCTAssertNotNil(Keys.character(for: name, shift: false),
                            "\(name) is a character key and must type")
        }
        for named in ["return", "escape", "delete", "tab", "left", "up"] {
            XCTAssertNil(Keys.character(for: named, shift: false),
                         "\(named) types nothing")
        }
        XCTAssertEqual(Keys.character(for: "space", shift: false), " ")
    }

    func testPunctuationAndItsShiftedForms() {
        XCTAssertEqual(Keys.character(for: "-", shift: false), "-")
        XCTAssertEqual(Keys.character(for: "-", shift: true), "_")
        XCTAssertEqual(Keys.character(for: "/", shift: false), "/")
        XCTAssertEqual(Keys.character(for: ".", shift: false), ".")
        XCTAssertEqual(Keys.character(for: "2", shift: true), "@")
        XCTAssertEqual(Keys.character(for: "a", shift: true), "A")
    }

    func testSelectKeepsCapitalsForItsChips() {
        XCTAssertNil(SelectCore.character(for: "a", shift: true))
        XCTAssertEqual(SelectCore.character(for: "4", shift: true), "$",
                       "⇧4 is $ and can never be a pick")
        XCTAssertEqual(SelectCore.character(for: "-", shift: true), "_")
    }

    func testReloadRebuildsFromTheBuiltInTable() {
        Keys.apply(overrides: [50: "v"])
        XCTAssertEqual(Keys.codes["v"], 50)
        Keys.apply(overrides: [:])
        XCTAssertEqual(Keys.codes["v"], 9)
        XCTAssertEqual(Keys.name(for: 50), "`")
    }

    func testAFullPermutationAdoptsWholesale() {
        let codes = Keys.characterCodes.sorted()
        var rotated: [Int64: String] = [:]
        for (index, code) in codes.enumerated() {
            rotated[code] = Keys.ansi[codes[(index + 1) % codes.count]]
        }
        let overlay = Keys.layoutOverlay(translated: rotated)
        XCTAssertEqual(overlay.count, codes.count, "every character key adopted")
        Keys.apply(layout: overlay)
        defer { Keys.apply(layout: [:]) }
        XCTAssertEqual(Keys.name(for: codes[0]), Keys.ansi[codes[1]],
                       "the key is named by what it types")
        XCTAssertEqual(Set(Keys.names.values), Set(Keys.ansi.values),
                       "no name lost, none invented")
    }

    func testUmlautLayoutAdoptsLettersAndKeepsPunctuationPositional() {
        var translated: [Int64: String] = [:]
        for code in Keys.characterCodes {
            translated[code] = Keys.ansi[code]
        }
        translated[6] = "y"
        translated[16] = "z"
        translated[41] = "ö"
        translated[39] = "ä"
        translated[33] = "ü"
        translated[30] = "+"
        let overlay = Keys.layoutOverlay(translated: translated)
        Keys.apply(layout: overlay)
        defer { Keys.apply(layout: [:]) }
        XCTAssertEqual(Keys.name(for: 6), "y")
        XCTAssertEqual(Keys.name(for: 16), "z")
        XCTAssertEqual(Keys.name(for: 41), ";", "punctuation stays positional")
        XCTAssertEqual(Keys.name(for: 30), "]", "no name may be displaced by +")
    }

    func testIncoherentLayoutFallsBackToTheFloor() {
        XCTAssertEqual(Keys.layoutOverlay(translated: [41: "m", 46: ","]), [:])
    }

    func testOverridesOutrankTheLayout() {
        Keys.apply(layout: [6: "y", 16: "z"])
        Keys.apply(overrides: [6: "b"])
        defer {
            Keys.apply(layout: [:])
            Keys.apply(overrides: [:])
        }
        XCTAssertEqual(Keys.name(for: 6), "b", "the user outranks the machine")
        XCTAssertEqual(Keys.name(for: 16), "z", "the layout holds where no override speaks")
    }
}
