import AppKit
@testable import lodestar
@testable import LodestarCore
@testable import LodestarEditor
@testable import LodestarNavigator
@testable import LodestarRecords
@testable import LodestarSettings
@testable import LodestarShell
import XCTest

final class OneLightSweepTests: XCTestCase {
    private var savedAccent: (() -> NSColor)!

    override func setUp() {
        super.setUp()
        savedAccent = BarTheme.accentColor
    }

    override func tearDown() {
        BarTheme.accentColor = savedAccent
        super.tearDown()
    }

    func testTheMeetingStubReadsOnTheScale() {
        let scale: Set<CGFloat> = [BarTheme.Scale.meta, BarTheme.Scale.body, BarTheme.Scale.title]
        for (name, role) in [("count", BarTheme.Role.figure), ("word", .emphasis),
                             ("unit", .key), ("name", .quietVoice), ("line", .meta)]
        {
            XCTAssertTrue(scale.contains(role.size), "the stub's \(name) is \(role.size) point")
        }
        XCTAssertEqual(BarTheme.Role.figure.size, BarTheme.Scale.title)
        XCTAssertEqual(BarTheme.Role.quietVoice.size, BarTheme.Scale.body)
    }

    func testWellIsAStepOfThePaneAndHairlineIsTheInkAtAShare() throws {
        defer { GalleryLook.reset() }
        for look in GalleryLook.all {
            look.apply()
            let well = try XCTUnwrap(BarTheme.well.usingColorSpace(.sRGB))
            let hairline = try XCTUnwrap(BarTheme.hairline.usingColorSpace(.sRGB))
            XCTAssertEqual(well.alphaComponent, 1, accuracy: 0.001, "\(look.name): a well is an opaque step of the pane, not the ink at a share")
            XCTAssertEqual(well, BarTheme.palette.well.color.usingColorSpace(.sRGB), "\(look.name): the pane one step down")
            XCTAssertEqual(hairline.alphaComponent, CGFloat(BarTheme.palette.hairlineAlpha), accuracy: 0.001,
                           "\(look.name): a hairline is the ink at the look's own share: a tenth by day, 8 per cent at night")
        }
    }

    func testTheEditorsConsentLightsAccept() {
        let consent = EditorConsent()
        var rows: [GuideRow] = []
        consent.present = { _, _, shown in rows = shown }
        consent.ask(detail: "")
        XCTAssertEqual(rows.filter(\.lit).map(\.label), ["Accept"], "one light, on the answer")
    }

    func testEveryLessonLightsWhatItAsksAndNotLater() {
        for lesson in Curriculum.Lesson.allCases {
            let card = WalkController.lessonCard(lesson)
            let rows = WalkController.lessonRows(card, answerable: lesson == .editor, answer: {}, later: {})
            XCTAssertEqual(rows.first?.lit, true, "\(lesson) lights the thing it teaches")
            XCTAssertEqual(rows.filter(\.lit).count, 1, "\(lesson) has one light")
            XCTAssertEqual(rows.last?.label, "Later")
            XCTAssertEqual(rows.last?.lit, false, "Later is the way out, never lit")
            XCTAssertNotNil(rows.last?.action, "Later is pressable")
        }
    }

    func testTheEditorLessonsAnswerIsPressable() {
        let card = WalkController.lessonCard(.editor)
        var answered = false
        let rows = WalkController.lessonRows(card, answerable: true, answer: { answered = true }, later: {})
        rows.first?.action?()
        XCTAssertTrue(answered)
    }

    func testTheWalksHeadingIsWords() {
        let heading = WalkController.heading(door: "Switch", position: 2, total: 5)
        XCTAssertEqual(heading, "Switch · 2 of 5")
        XCTAssertFalse(heading.contains("⌖"), "a typed glyph sat at a weight and baseline of its own")
    }

    func testTheMenuOpensWithTheNameAndTheVersionOnly() {
        XCTAssertEqual(AppDelegate.menuHeader, "Lodestar \(Lodestar.version)")
    }

    func testThePillSaysHowManyFixesReturnTakes() {
        XCTAssertNil(SelectController.fixAllOffer(count: 0), "nothing to offer, no key")
        XCTAssertEqual(SelectController.fixAllOffer(count: 1)?.words, "Fix")
        XCTAssertEqual(SelectController.fixAllOffer(count: 4)?.words, "Fix all 4")
        XCTAssertEqual(SelectController.fixAllOffer(count: 4)?.key, "⏎")
        XCTAssertEqual(SelectController.fixAllOffer(count: 4)?.lit, true, "⏎ is the light")
    }

    func testTheOfferStandsBetweenTheCaretAndTheApp() {
        let icon = NSImage(size: NSSize(width: 16, height: 16))
        let offer = ModePill.Offer(key: "⏎", words: "Fix all 2", lit: true)
        let state = ModePill.State(mode: .editor, app: "Mail", icon: icon, listening: true, text: nil, offer: offer)
        let pieces = ModePill.layout(for: state)
        XCTAssertEqual(Array(pieces.suffix(3)), [.offer(offer), .appWord("Mail"), .appIcon])
        XCTAssertEqual(pieces.firstIndex(of: .caret).map { $0 + 1 }, pieces.firstIndex(of: .offer(offer)))
        let plain = ModePill.State(mode: .editor, app: "Mail", icon: icon, listening: true, text: nil)
        XCTAssertFalse(ModePill.layout(for: plain).contains {
            if case .offer = $0 {
                return true
            }; return false
        },
        "no offer, no key on the pill")
        XCTAssertNotEqual(state, plain, "a changed offer redraws the pill")
    }
}
