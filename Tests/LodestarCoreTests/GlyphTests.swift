@testable import LodestarCore
import XCTest

final class GlyphTests: XCTestCase {
    func testEveryGlyphIsPlanesInsideItsSquare() {
        for glyph in Glyph.allCases {
            let solid = glyph.planes.filter { !$0.cut }
            XCTAssertGreaterThan(solid.count, 0, "\(glyph) has something to draw")
            for plane in glyph.planes {
                XCTAssertGreaterThanOrEqual(plane.points.count, 3, "\(glyph): a plane is a shape")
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

    func testAGlyphIsFlat() {
        for glyph in Glyph.allCases {
            XCTAssertFalse(glyph.planes.first?.cut ?? true, "\(glyph) starts with something drawn, not a gap")
            XCTAssertLessThanOrEqual(glyph.planes.count, 14, "\(glyph) is a few masses, not a drawing")
        }
    }

    func testNoTwoGlyphsAreTheSameDrawing() {
        let drawings = Glyph.allCases.map { $0.planes.map(\.points) }
        for (i, a) in drawings.enumerated() {
            for (j, b) in drawings.enumerated() where j > i {
                XCTAssertNotEqual(a, b, "\(Glyph.allCases[i]) and \(Glyph.allCases[j])")
            }
        }
    }

    func testAGlyphIsTheSameEveryTime() {
        for glyph in Glyph.allCases {
            XCTAssertEqual(glyph.planes.map(\.points), glyph.planes.map(\.points))
        }
    }
}
