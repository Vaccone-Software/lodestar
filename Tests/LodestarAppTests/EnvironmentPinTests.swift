import AppKit
@testable import LodestarShell
@testable import LodestarWindows
import XCTest

final class EnvironmentPinTests: XCTestCase {
    func testTheLookIsTheSuitesAndNotTheMacs() {
        let light = UserDefaults.standard.bool(forKey: "NSRequiresAquaSystemAppearance")
        XCTAssertEqual(NSApp.appearance?.name, light ? .aqua : .darkAqua)
        XCTAssertEqual(NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]), light ? .aqua : .darkAqua)
        XCTAssertEqual(Tone.systemDark, !light)
    }

    func testMotionAndContrastAreOff() {
        XCTAssertFalse(Accessibility.reduceMotion())
        XCTAssertFalse(Accessibility.increaseContrast())
    }

    func testEveryWindowReportsTheGalleryScale() {
        let window = NSWindow(contentRect: NSRect(origin: Screens.standIn.origin, size: NSSize(width: 10, height: 10)),
                              styleMask: [.borderless], backing: .buffered, defer: true)
        XCTAssertEqual(window.backingScaleFactor, GalleryRender.scale)
    }

    func testTheOnlyDisplayIsTheStandIn() {
        XCTAssertEqual(Screens.all.map(\.frame), [Screens.standIn])
    }
}
