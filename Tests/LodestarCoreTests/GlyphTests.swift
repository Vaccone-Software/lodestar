@testable import LodestarCore
import XCTest

final class GlyphTests: XCTestCase {
    func testEveryGlyphIsPlanesInsideItsSquare() {
        for glyph in Glyph.allCases {
            let solid = glyph.planes.filter { !$0.cut }
            XCTAssertGreaterThan(solid.count, 0, "\(glyph) has something to draw")
            for plane in glyph.planes {
                XCTAssertGreaterThanOrEqual(plane.points.count, 3, "\(glyph): a plane is a shape")
                XCTAssertTrue((0 ... 1).contains(plane.value), "\(glyph): a value from the light")
                for p in plane.points {
                    let reach = -Glyph.margin ... (100 + Glyph.margin)
                    XCTAssertTrue(reach.contains(p.x) && reach.contains(p.y), "\(glyph) stays in its square: \(p)")
                }
            }
        }
    }

    func testTheAccentIsWhereTheHandGoesNext() {
        let lit: Set<Glyph> = [.click, .select, .rename, .editor, .needsYou, .moveHere, .addLink, .route,
                               .profilePinned, .chosen, .undo]
        XCTAssertEqual(Set(Glyph.allCases.filter(\.hasAccent)), lit)
    }

    func testTheLightIsAbove() {
        let values = Glyph.refused.planes.map(\.value) + Glyph.menuBarShown.planes.map(\.value)
        XCTAssertTrue(values.contains { $0 >= 0.5 } && values.contains { $0 < 0.5 })
        XCTAssertGreaterThan(Glyph.light.y, 0.9, "the one light is above")
    }

    func testAGlyphIsTheSameEveryTime() {
        for glyph in Glyph.allCases {
            XCTAssertEqual(glyph.planes.map(\.points), glyph.planes.map(\.points))
        }
    }
}
