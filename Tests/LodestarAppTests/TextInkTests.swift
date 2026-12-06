import AppKit
@testable import lodestar
@testable import LodestarCore
import XCTest

final class TextInkTests: XCTestCase {
    override func tearDown() {
        GalleryLook.reset()
    }

    private func isGrey(_ color: NSColor) -> Bool {
        guard let c = color.usingColorSpace(.sRGB) else { return true }
        return max(c.redComponent, c.greenComponent, c.blueComponent)
            - min(c.redComponent, c.greenComponent, c.blueComponent) < 0.004
    }

    private func greyWords(in root: NSView) -> [String] {
        var found: [String] = []
        func walk(_ view: NSView) {
            if let field = view as? NSTextField, !field.stringValue.isEmpty, !field.isHidden {
                var colours: [NSColor] = []
                let attributed = field.attributedStringValue
                attributed.enumerateAttribute(.foregroundColor, in: NSRange(location: 0, length: attributed.length)) { value, _, _ in
                    colours.append((value as? NSColor) ?? field.textColor ?? BarTheme.ink)
                }
                var grey = false
                view.effectiveAppearance.performAsCurrentDrawingAppearance {
                    grey = colours.contains { isGrey($0) }
                }
                if grey {
                    found.append(field.stringValue)
                }
            }
            view.subviews.forEach(walk)
        }
        walk(root)
        return found
    }

    func testNoWordOnAnySurfaceIsInTheSystemsGrey() {
        var offenders: [String] = []
        var checked = 0
        for picture in GallerySweep.pictures() {
            let shot = picture.shot, look = picture.look, view = picture.root
            checked += 1
            let words = greyWords(in: view)
            if !words.isEmpty {
                offenders.append("\(shot.name(in: look)): \(Set(words).sorted().prefix(4))")
            }
        }
        XCTAssertGreaterThan(checked, 100, "the gallery's surfaces were built")
        GallerySweep.expectNone(offenders, "no word is in the system's grey: set the ink, BarTheme.label, or a textColor from the theme")
    }
}
