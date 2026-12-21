import AppKit
@testable import lodestar
@testable import LodestarConfig
@testable import LodestarSettings
@testable import LodestarShell
import XCTest

final class WelcomeTests: XCTestCase {
    func testEveryDoorSaysWhatItNeedsAccessibilityFor() {
        for door in Walk.Door.allCases {
            let reason = WalkController.permissionReason(door)
            XCTAssertTrue(reason.contains("Accessibility"), "\(door): the permission is named")
            XCTAssertTrue(reason.hasSuffix("."), "\(door): a reason is a sentence")
        }
        XCTAssertTrue(WalkController.permissionReason(.speak).contains("microphone"),
                      "Speak says the microphone comes later, and when")
    }

    func testTheWaitingCardNeverNamesThePageThatMacOSRenames() {
        for asked in [true, false] {
            XCTAssertFalse(WalkController.waitingLine(asked: asked).contains("Accessibility"),
                           "System Settings has another page by that name")
        }
        XCTAssertTrue(WalkController.waitingLine(asked: true).contains("Open System Settings"),
                      "macOS's own question comes first, and its button is named")
    }

    func testTheWelcomeLinesAreDescriptionsWithoutAPeriod() {
        for door in Walk.Door.allCases {
            let line = WalkController.doorLine(door)
            XCTAssertFalse(line.hasSuffix("."), "\(door)")
            XCTAssertFalse(line.isEmpty)
        }
    }

    func testTheNoteForITNamesTheOnePermissionAndWhere() {
        XCTAssertTrue(WalkController.itNote.contains("Accessibility"))
        XCTAssertTrue(WalkController.itNote.contains("Privacy & Security"))
        XCTAssertTrue(WalkController.standardAccountNote.contains("administrator"))
    }

    func testTheWelcomeSaysTheDailyCountOnceAndQuietly() throws {
        XCTAssertEqual(WalkController.countNote, DailyCount.welcomeNote)
        try assertTheCountIsTheLastQuietLine(ofWalk: 0)
    }

    func testTheCardEveryNewMacIsShownSaysTheDailyCount() throws {
        try assertTheCountIsTheLastQuietLine(ofWalk: 2)
        try assertTheCountIsTheLastQuietLine(ofWalk: 3)
    }

    private func assertTheCountIsTheLastQuietLine(ofWalk index: Int) throws {
        let (view, kept) = try GalleryChrome.walk(index)
        defer { withExtendedLifetime(kept) {} }
        var fields: [NSTextField] = []
        func read(_ view: NSView) {
            if let field = view as? NSTextField {
                fields.append(field)
            }
            view.subviews.forEach(read)
        }
        read(view)
        let notes = fields.filter { $0.stringValue == DailyCount.welcomeNote }
        XCTAssertEqual(notes.count, 1, "said once: \(fields.map(\.stringValue))")
        let note = try XCTUnwrap(notes.first)
        XCTAssertEqual(note.textColor, BarTheme.secondaryColor, "quiet")
        XCTAssertEqual(note.typeStyle?.role, .meta, "the caption's size")
        let lowest = fields.filter { !$0.stringValue.isEmpty && !$0.isHidden }
            .min { $0.convert($0.bounds, to: nil).minY < $1.convert($1.bounds, to: nil).minY }
        XCTAssertTrue(lowest === note, "the window's last line")
    }

    func testTheGrammarOfferSaysWhatItCosts() {
        XCTAssertEqual(WalkController.walkEngineAnswer("standard").hasPrefix("download Standard, "), true)
        XCTAssertTrue(WalkController.walkEngineAnswer("minimal").contains("Apple"),
                      "Minimal downloads nothing and says whose model it is")
    }
}
