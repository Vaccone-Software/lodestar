import AppKit
@testable import lodestar
@testable import LodestarClipboard
@testable import LodestarConfig
@testable import LodestarEngine
@testable import LodestarNavigator
@testable import LodestarShell
@testable import LodestarWindows
import XCTest

final class StripLayoutTests: XCTestCase {
    private let wide = NSRect(x: 0, y: 0, width: 1728, height: 1117)
    private let narrow = NSRect(x: 0, y: 0, width: 1280, height: 800)

    func testEveryCardStandsOverItsKeyInTheKeyboardsOrder() throws {
        let placed = ClipboardStrip.layout(in: wide)
        let xs = ["a", "s", "d", "f", "j", "k", "l", ";"].map { placed.places[$0]!.minX }
        XCTAssertEqual(xs, xs.sorted(), "in the keys' order")
        let gutter = try XCTUnwrap(placed.places["j"]?.minX) - XCTUnwrap(placed.places["f"]?.maxX)
        XCTAssertGreaterThan(gutter, ClipboardStrip.gap, "the hands kept apart at G")
        XCTAssertEqual(try XCTUnwrap(placed.places["1"]?.minX), try XCTUnwrap(placed.places["a"]?.minX), "1 over A")
        XCTAssertEqual(try XCTUnwrap(placed.places["4"]?.minX), try XCTUnwrap(placed.places["f"]?.minX), "4 over F")
    }

    func testTheRightHandStepsAndTheLeftIsLevel() throws {
        let placed = ClipboardStrip.layout(in: wide)
        let right = ["j", "k", "l", ";"].map { placed.places[$0]!.height }
        XCTAssertEqual(right, right.sorted(by: >))
        XCTAssertEqual(Set(right).count, 4, "four steps")
        let left = Set(["a", "s", "d", "f"].map { placed.places[$0]!.height })
        XCTAssertEqual(left.count, 1, "level")
        XCTAssertLessThan(try XCTUnwrap(left.first), try XCTUnwrap(right.last))
        XCTAssertLessThan(try XCTUnwrap(right.first) / XCTUnwrap(left.first), 1.3, "a step, never a leap")
        let bottoms = Set(["a", "s", "d", "f", "j", "k", "l", ";"].map { placed.places[$0]!.minY })
        XCTAssertEqual(bottoms.count, 1, "one baseline")
    }

    func testTheKeepsakesAndTheBarShareTheBarsLine() throws {
        let placed = ClipboardStrip.layout(in: wide)
        let tops = Set((1 ... 4).map { placed.places["\($0)"]!.maxY })
        XCTAssertEqual(tops.count, 1)
        XCTAssertEqual(tops.first, placed.bar.maxY)
        XCTAssertEqual(placed.bar.maxY, floor(wide.height * ClipboardStrip.topLine))
        XCTAssertEqual(placed.bar.minX, try XCTUnwrap(placed.places["j"]?.minX), "over the right hand")
        XCTAssertEqual(placed.bar.maxX, placed.places[";"]?.maxX)
        XCTAssertGreaterThan(try XCTUnwrap(placed.places["1"]?.minY), try XCTUnwrap(placed.places["a"]?.maxY), "over the older clips")
    }

    func testJGivesUpItsSecondKeyBeforeAnyCardGetsTooNarrow() {
        let roomy = ClipboardStrip.layout(in: wide)
        XCTAssertTrue(roomy.wideJ)
        XCTAssertEqual(roomy.places["j"]?.width, roomy.module * 2 + ClipboardStrip.gap)
        let tight = ClipboardStrip.layout(in: narrow)
        XCTAssertFalse(tight.wideJ)
        XCTAssertEqual(tight.places["j"]?.width, tight.module)
        XCTAssertGreaterThanOrEqual(tight.module, ClipboardStrip.minModule - 10)
        XCTAssertLessThanOrEqual(ClipboardStrip.layout(in: NSRect(x: 0, y: 0, width: 5120, height: 2880)).module,
                                 ClipboardStrip.maxModule, "never wider than a card reads")
    }

    func testKeepIsCenteredOnItsScreen() throws {
        let screen = NSRect(x: 1728, y: 200, width: 1920, height: 1080)
        let placed = ClipboardStrip.layout(in: screen)
        let left = try XCTUnwrap(placed.places["a"]?.minX), right = try XCTUnwrap(placed.places[";"]?.maxX)
        XCTAssertEqual((left + right) / 2, screen.midX, accuracy: 1)
    }

    func testKeepCentresOnTheWholeScreenNotBesideTheDock() throws {
        let frame = NSRect(x: 0, y: 0, width: 1920, height: 1080)
        let docked = Screens.Screen(frame: frame, visibleFrame: NSRect(x: 70, y: 0, width: 1850, height: 1050), id: nil)
        let placed = ClipboardStrip.layout(on: docked)
        let left = try XCTUnwrap(placed.places["a"]?.minX), right = try XCTUnwrap(placed.places[";"]?.maxX)
        XCTAssertEqual((left + right) / 2, frame.midX, accuracy: 1)
        XCTAssertGreaterThanOrEqual(left, docked.visibleFrame.minX + ClipboardStrip.margin, "clear of the Dock")
    }

    func testSearchingShowsTheChordThatTakesEachMatch() {
        let stage = Stage()
        let older = stage.seedClip("build one")
        let newer = stage.seedClip("build two")
        let kept = stage.seedClip("kept text")
        XCTAssertTrue(stage.clipboard.history.pin(kept.id))
        stage.openStrip()
        XCTAssertEqual(stage.engine.strip.shownKeys[newer.id], "j")
        XCTAssertEqual(stage.engine.strip.shownKeys[kept.id], "4")
        stage.press("/")
        stage.press("b")
        XCTAssertEqual(stage.engine.strip.shownKeys[newer.id], "⏎", "the best match")
        XCTAssertEqual(stage.engine.strip.shownKeys[older.id], "⌥K")
        XCTAssertEqual(stage.engine.strip.shownKeys[kept.id], "⌥4", "a keepsake too")
        stage.press("escape")
        stage.press("escape")
    }

    func testBringTypesInPiecesThatKeepEveryCharacter() {
        let text = "web/src/bar.ts:42:17 👩🏽‍💻 café " + String(repeating: "x", count: 40)
        let pieces = BringTyping.pieces(of: text)
        XCTAssertTrue(pieces.allSatisfy { $0.count <= BringTyping.piece })
        XCTAssertEqual(pieces.map { String(utf16CodeUnits: $0, count: $0.count) }.joined(), text,
                       "no character cut in two")
    }

    func testBringTypesTheTokenFromAnotherWindow() {
        let stage = Stage()
        var typed: [(String, pid_t)] = []
        stage.engine.bringFront = { 4242 }
        stage.engine.bringTypes = { typed.append(($0, $1)) }
        stage.engine.bringWindows = {
            [BringReader.Window(source: Bring.Source(app: "Brave", window: "Runbook", rank: 0), pid: 1,
                                lines: ["Connect to the build host first: build-02.internal"]),
             BringReader.Window(source: Bring.Source(app: "Slack", window: "#release", rank: 1), pid: 2,
                                lines: ["deploy is on build-03 today"])]
        }
        let before = stage.clipboard.pasteboard.changeCount
        stage.seedClip("a clip")
        stage.openStrip()
        stage.press("=")
        for key in ["b", "u", "i", "l", "d", "-"] {
            stage.press(key)
        }
        XCTAssertEqual(stage.engine.strip.shownBring.map(\.tokenText), ["build-02.internal", "build-03"])
        XCTAssertEqual(stage.engine.strip.shownBringSources, ["Brave", "Slack"])
        stage.press("return")
        let landed = expectation(description: "typed")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { landed.fulfill() }
        wait(for: [landed], timeout: 1)
        XCTAssertEqual(typed.first?.0, "build-02.internal")
        XCTAssertEqual(typed.first?.1, 4242, "into the app that was in front")
        XCTAssertEqual(stage.clipboard.pasteboard.changeCount, before, "the pasteboard is never touched")
        XCTAssertEqual(stage.engine.grammarState, .idle)
        XCTAssertFalse(stage.engine.strip.isVisible)
    }

    private func bringStage(_ lines: [String], typed: @escaping (String) -> Void) -> Stage {
        let stage = Stage()
        stage.engine.bringFront = { 4242 }
        stage.engine.bringTypes = { text, _ in typed(text) }
        stage.engine.bringWindows = {
            [BringReader.Window(source: Bring.Source(app: "Ghostty", window: "~/web", rank: 0), pid: 1, lines: lines)]
        }
        stage.seedClip("a clip")
        stage.openStrip()
        stage.press("=")
        return stage
    }

    private func settle() {
        let done = expectation(description: "settled")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { done.fulfill() }
        wait(for: [done], timeout: 1)
    }

    func testABringMissKeepsTheWords() {
        var typed: [String] = []
        let stage = bringStage([]) { typed.append($0) }
        for key in ["n", "o", "p", "e"] {
            stage.press(key)
        }
        stage.press("return")
        XCTAssertEqual(stage.engine.grammarState, .bring(listing: false))
        XCTAssertTrue(stage.engine.strip.isVisible)
        stage.press("escape")
        XCTAssertEqual(stage.engine.grammarState, .paste(searching: false), "back to Keep")
        settle()
        XCTAssertEqual(typed, [])
    }

    func testBringRefusesAnotherAppInFrontAndSecureInput() {
        var typed: [String] = []
        var stage = bringStage(["ssh build-02.internal"]) { typed.append($0) }
        for key in ["b", "u"] {
            stage.press(key)
        }
        stage.engine.bringFront = { 7 }
        stage.press("return")
        settle()
        XCTAssertEqual(typed, [], "another app came in front")
        XCTAssertTrue(stage.hud.titleText?.contains("no longer in front") == true, "\(String(describing: stage.hud.titleText))")
        stage = bringStage(["ssh build-02.internal"]) { typed.append($0) }
        stage.engine.bringSecureInput = { true }
        for key in ["b", "u"] {
            stage.press(key)
        }
        stage.press("return")
        settle()
        XCTAssertEqual(typed, [], "secure input")
    }

    func testBringCardsMaskSecretsAndShowTheHit() throws {
        let line = "export OPENAI_API_KEY=sk-proj-" + "AbCdEf1234567890GhIjKlMnOpQr"
        let found = Bring.search([Bring.Line(source: 0, text: line)],
                                 sources: [Bring.Source(app: "Ghostty", window: "", rank: 0)], query: "openai")
        let match = try XCTUnwrap(found.matches.first)
        let drawn = ClipboardStrip.bringLine(match, face: .body, wholeLine: false).string
        XCTAssertFalse(drawn.contains("1234567890"), drawn)
        XCTAssertTrue(drawn.hasSuffix("OpQr"))
        XCTAssertFalse(ClipboardStrip.spokenLine(match).contains("1234567890"))
        let long = String(repeating: "word ", count: 30) + "the needle is here"
        let far = try XCTUnwrap(Bring.search([Bring.Line(source: 0, text: long)],
                                             sources: [Bring.Source(app: "A", window: "", rank: 0)],
                                             query: "needle").matches.first)
        let shown = ClipboardStrip.bringLine(far, face: .body, wholeLine: false).string
        XCTAssertTrue(shown.hasPrefix("…"))
        XCTAssertLessThan((shown as NSString).range(of: "needle").location, 48)
    }

    func testAFullKeepChoosesAPlaceAndEscPutsItBack() {
        let stage = Stage()
        var kept: [Clipboard.Clip] = []
        for n in 1 ... 4 {
            let clip = stage.seedClip("kept \(n)")
            XCTAssertTrue(stage.clipboard.history.pin(clip.id))
            kept.append(clip)
        }
        let fresh = stage.seedClip("the new one")
        stage.openStrip()
        stage.chord("j", .maskCommand)
        stage.press("k")
        XCTAssertEqual(stage.engine.grammarState, .pasteName(searching: false), "Keep stays open")
        let two = stage.clipboard.history.clips.first { $0.pinnedSlot == 2 }
        stage.chord("2", .maskCommand)
        XCTAssertEqual(stage.clipboard.history.clips.first { $0.pinnedSlot == 2 }?.id, fresh.id)
        stage.press("escape")
        XCTAssertEqual(stage.clipboard.history.clips.first { $0.pinnedSlot == 2 }?.id, two?.id, "put back")
        XCTAssertNil(stage.clipboard.history.clips.first { $0.id == fresh.id }?.pinnedSlot)
    }

    private func keepFour(_ stage: Stage) -> [Clipboard.Clip] {
        (1 ... 4).map { n in
            let clip = stage.seedClip("kept \(n)")
            XCTAssertTrue(stage.clipboard.history.pin(clip.id))
            return clip
        }
    }

    private func places(_ stage: Stage) -> [String: Int] {
        Dictionary(uniqueKeysWithValues: stage.clipboard.history.clips.compactMap { clip in
            clip.pinnedSlot.map { (clip.id, $0) }
        })
    }

    func testEscapeAfterATradeRestoresEveryPlace() {
        let stage = Stage()
        let b = stage.seedClip("on two")
        XCTAssertTrue(stage.clipboard.history.pin(b.id))
        stage.clipboard.history.move(b.id, to: 2)
        stage.seedClip("the new one")
        let before = places(stage)
        stage.openStrip()
        stage.chord("j", .maskCommand)
        stage.press("k")
        XCTAssertTrue(stage.engine.strip.shownActions.isEmpty, "the menu is gone while the name is written")
        stage.chord("2", .maskCommand)
        stage.press("escape")
        XCTAssertEqual(places(stage), before)
    }

    func testEscapeAfterAReplacementAndATradeRestoresEveryPlace() {
        let stage = Stage()
        _ = keepFour(stage)
        stage.seedClip("the new one")
        let before = places(stage)
        stage.openStrip()
        stage.chord("j", .maskCommand)
        stage.press("k")
        stage.chord("2", .maskCommand)
        stage.chord("3", .maskCommand)
        stage.press("escape")
        XCTAssertEqual(places(stage), before)
        XCTAssertEqual(Set(places(stage).values).count, 4, "one keepsake per place")
    }

    func testVoiceOverReachesTheBar() {
        let stage = Stage()
        stage.seedClip("one")
        stage.openStrip()
        stage.press("/")
        XCTAssertTrue(stage.engine.strip.accessibleElements.contains { $0.accessibilityRole() == .textField })
        XCTAssertTrue(stage.engine.strip.accessibleElements.contains { $0.accessibilityLabel() == "Keepsake 1, free" })
        stage.press("escape")
        stage.press("escape")
    }

    func testElectronAppsAreTypedInto() throws {
        let bundle = FileManager.default.temporaryDirectory.appendingPathComponent("Fake-\(UUID()).app")
        let framework = bundle.appendingPathComponent("Contents/Frameworks/Electron Framework.framework")
        try FileManager.default.createDirectory(at: framework, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: bundle) }
        XCTAssertTrue(BringTyping.reportsLate(bundle))
        XCTAssertFalse(BringTyping.reportsLate(URL(fileURLWithPath: "/System/Applications/TextEdit.app")))
    }

    func testOnTheStageTheBarStandsOverTheRightHand() {
        let stage = Stage()
        stage.seedClip("one")
        stage.openStrip()
        stage.press("/")
        let band = stage.engine.strip.bandFrame
        XCTAssertNotNil(band)
        XCTAssertEqual(band?.minX, stage.engine.strip.lastLayout?.places["j"]?.minX)
        stage.press("escape")
        stage.press("escape")
    }

    func testACaptionJoinsWhatIsKnownWithAMiddleDot() {
        XCTAssertEqual(Caption.line(["12 lines", "3m ago"]), "12 lines · 3m ago")
        XCTAssertEqual(Caption.line([nil, "3m ago"]), "3m ago")
        XCTAssertEqual(Caption.line(["", "  ", "just now"]), "just now")
        XCTAssertEqual(Caption.line([]), "")
        XCTAssertEqual(Caption.line(["github.com", "just now"]), "github.com · just now")
    }

    func testTheCardsFootIsOneCaption() {
        let stage = Stage()
        let long = stage.seedClip((1 ... 12).map { "line \($0)" }.joined(separator: "\n"))
        let short = stage.seedClip("short")
        stage.openStrip()
        let captions = stage.engine.strip.shownCaptions
        XCTAssertEqual(captions[long.id], "12 lines · just now")
        XCTAssertEqual(captions[short.id], "just now")
        stage.press("escape")
    }
}

final class StripColorTests: XCTestCase {
    func testAColorClipIsASwatchAndTextStaysText() {
        let stage = Stage()
        let hex = stage.seedClip("#FF4F00")
        let figma = stage.seedClip("FF4F00", app: "Figma", bundle: "com.figma.Desktop")
        let css = stage.seedClip("rgb(255 79 0 / 50%)")
        let issue = stage.seedClip("#123")
        let word = stage.seedClip("facade")
        stage.openStrip()
        let swatches = stage.engine.strip.shownSwatches
        XCTAssertEqual(swatches[hex.id], "#FF4F00")
        XCTAssertEqual(swatches[figma.id], "#FF4F00")
        XCTAssertEqual(swatches[css.id], "#FF4F0080")
        XCTAssertNil(swatches[issue.id], "an issue number stays text")
        XCTAssertNil(swatches[word.id], "a word stays text")
        stage.press("escape")
    }
}

final class StripTimeTests: XCTestCase {
    private static let newYork = TimeZone(identifier: "America/New_York")!

    private static func moment(hour: Int, minute: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = newYork
        return calendar.date(from: DateComponents(year: 2026, month: 10, day: 17, hour: hour, minute: minute))!
    }

    private func textFrame(_ stage: Stage, _ clip: Clipboard.Clip) -> NSRect? {
        stage.engine.strip.shownCards[clip.id]?.subviews
            .compactMap { $0 as? NSTextField }.first { $0.stringValue == clip.preview }?.frame
    }

    func testATimestampKeepsItsPlaceAndGetsANote() throws {
        let stage = Stage()
        let now = Self.moment(hour: 22, minute: 46)
        stage.engine.strip.now = { now }
        stage.engine.strip.localZone = Self.newYork
        let unix = stage.seedClip(String(Int(now.timeIntervalSince1970) - 5 * 3600))
        let text = stage.seedClip("just some words")
        let phone = stage.seedClip("2125551234")
        let sentence = stage.seedClip("deployed at 1790342057")
        stage.openStrip()
        let notes = stage.engine.strip.shownNotes
        let note = try XCTUnwrap(notes[unix.id])
        XCTAssertEqual(note.first, "5 hours ago", "the voice first")
        XCTAssertTrue(note.contains { $0.contains("UTC") }, "UTC, a day ahead: \(note)")
        let inset = { (clip: Clipboard.Clip) -> CGFloat? in
            guard let card = stage.engine.strip.shownCards[clip.id], let frame = self.textFrame(stage, clip)
            else { return nil }
            return card.frame.height - frame.maxY
        }
        XCTAssertEqual(inset(unix), inset(text), "the clip starts where every card's text starts")
        XCTAssertEqual(textFrame(stage, unix)?.minX, textFrame(stage, text)?.minX)
        XCTAssertNil(notes[text.id])
        XCTAssertNil(notes[phone.id], "a phone number is not a time")
        XCTAssertNil(notes[sentence.id], "a time inside a sentence is text")
        stage.press("escape")
    }

    func testTheNoteStandsAtEveryHourOfTheDay() throws {
        for (hour, minute) in [(0, 5), (3, 46), (6, 0), (9, 30), (12, 0), (15, 15), (19, 59), (20, 0), (22, 46), (23, 59)] {
            let stage = Stage()
            let now = Self.moment(hour: hour, minute: minute)
            stage.engine.strip.now = { now }
            stage.engine.strip.localZone = Self.newYork
            let clip = stage.seedClip(String(Int(now.timeIntervalSince1970) - 5 * 3600))
            stage.seedClip("just some words")
            stage.seedClip("2125551234")
            stage.seedClip("deployed at 1790342057")
            stage.openStrip()
            let note = try XCTUnwrap(stage.engine.strip.shownNotes[clip.id], "\(hour):\(minute)")
            XCTAssertEqual(note.first, "5 hours ago", "\(hour):\(minute)")
            XCTAssertGreaterThanOrEqual(note.count, 2, "the voice and your clock at \(hour):\(minute): \(note)")
            stage.press("escape")
        }
    }

    func testTheNoteStaysBelowTheClip() throws {
        let stage = Stage()
        let clip = stage.seedClip("2026-09-25T13:14:17.123+09:00")
        stage.openStrip()
        let note = try XCTUnwrap(stage.engine.strip.shownNotes[clip.id])
        let card = try XCTUnwrap(stage.engine.strip.shownCards[clip.id])
        let clipFrame = try XCTUnwrap(textFrame(stage, clip))
        for label in card.subviews.compactMap({ $0 as? NSTextField }) where note.contains(label.stringValue) {
            XCTAssertLessThanOrEqual(label.frame.maxY, clipFrame.minY, "\(label.stringValue) climbs into the clip")
        }
        stage.press("escape")
    }
}

final class StripColorNoteTests: XCTestCase {
    func testAColorIsNamedBeneathTheClip() {
        let stage = Stage()
        let hex = stage.seedClip("#FF4F00")
        stage.openStrip()
        XCTAssertEqual(stage.engine.strip.shownNotes[hex.id], ["International Orange", "rgb(255, 79, 0)"])
        stage.press("escape")
    }
}

final class StripReadNoteTests: XCTestCase {
    func testMeasurementsAndSums() {
        let stage = Stage()
        var config = stage.engine.config
        config.units = "imperial"
        stage.engine.config = config
        let km = stage.seedClip("5 km")
        let miles = stage.seedClip("3 mi")
        let sum = stage.seedClip("1234 * 1.08")
        stage.openStrip()
        let notes = stage.engine.strip.shownNotes
        XCTAssertEqual(notes[km.id], ["3.11 mi"])
        XCTAssertNil(notes[miles.id], "already in your units")
        XCTAssertEqual(notes[sum.id], ["1,332.72"])
        stage.press("escape")
    }
}

final class StripNoCutOffTests: XCTestCase {
    private static let batches: [[String]] = [
        ["#FF4F00", "rgb(52 199 89 / 50%)", "hsl(280deg 60% 55%)", "#34C75980", "#BCF5A6"],
        ["1790342057", "1790342057000", "2026-09-25T13:14:17.123+09:00", "Fri, 25 Sep 2026 13:14:17 +0000", "2026-10-02"],
        ["1000000000", "5 km", "180 cm", "500 mL", "100 km/h"],
        ["1234 * 1.08", "2^64", "(12 + 7) / 3", "72°F",
         "A clip long enough to run past the five lines a card draws, so its last line trails off the way every long card's does, which is the one cut-off the strip is built to make on purpose."],
    ]

    func testNoLabelIsCutOff() throws {
        for batch in Self.batches {
            let stage = Stage()
            var config = stage.engine.config
            config.units = "imperial"
            stage.engine.config = config
            let clips = batch.map { stage.seedClip($0, app: "Visual Studio Code", bundle: "com.microsoft.VSCode") }
            stage.openStrip()
            let strip = stage.engine.strip
            for clip in clips {
                let card = try XCTUnwrap(strip.shownCards[clip.id], "\(clip.preview) has no card")
                for label in card.subviews.compactMap({ $0 as? NSTextField }) {
                    if label.stringValue == String(clip.preview.prefix(220)) || label.stringValue == strip.shownSources[clip.id] {
                        continue
                    }
                    let text = label.attributedStringValue
                    let room = label.frame.width - 4
                    if label.cell?.wraps == true {
                        let needed = text.boundingRect(with: NSSize(width: room, height: .greatestFiniteMagnitude),
                                                       options: [.usesLineFragmentOrigin, .usesFontLeading]).height
                        XCTAssertLessThanOrEqual(needed, label.frame.height + 1,
                                                 "'\(label.stringValue)' on \(clip.preview) needs more lines than it has")
                    } else {
                        XCTAssertLessThanOrEqual(text.size().width, room + 1,
                                                 "'\(label.stringValue)' on \(clip.preview) is cut off")
                    }
                    XCTAssertTrue(card.bounds.insetBy(dx: -0.5, dy: -0.5).contains(label.frame),
                                  "'\(label.stringValue)' on \(clip.preview) leaves its card")
                }
            }
            stage.press("escape")
        }
    }
}

final class StripSecretTests: XCTestCase {
    func testASecretDrawsItsEndsAndIsFoundByItsMiddle() {
        let stage = Stage()
        let key = stage.seedClip("export OPENAI_API_KEY=sk-proj-" + "AbCdEf1234567890GhIjKlMnOpQr")
        let plain = stage.seedClip("de595f9a1b2c3d4e5f60718293a4b5c6d7e8f901")
        stage.openStrip()
        let b = ClipSecret.blocks
        XCTAssertEqual(stage.engine.strip.shownMasked[key.id], "export OPENAI_API_KEY=sk-proj-\(b)OpQr")
        XCTAssertNil(stage.engine.strip.shownMasked[plain.id], "a commit is pasted as it is")

        stage.press("/")
        for character in "1234567890gh" {
            stage.press(String(character))
        }
        XCTAssertEqual(stage.engine.strip.shownRecents.map(\.id), [key.id],
                       "the search reads the whole clip, the middle included")
        XCTAssertEqual(stage.engine.strip.shownMasked[key.id], "export OPENAI_API_KEY=sk-proj-\(b)OpQr",
                       "and the card it finds stays masked")
        stage.press("escape")
        stage.press("escape")
    }

    func testTwoKeepsakesInOnePlaceDrawOneInsteadOfCrashing() {
        let stage = Stage()
        let pins = ["first", "second"].map { text in
            var clip = stage.seedClip(text)
            clip.pinnedSlot = 1
            return clip
        }
        stage.engine.strip.show(recents: [], pins: pins, thumbnail: { _ in nil }, band: .none, selection: 0)
        defer { stage.engine.strip.hide() }
        XCTAssertTrue(stage.engine.strip.isVisible, "an index edited by hand can say so")
    }

    func testReturnPastesTheLatestClip() {
        let stage = Stage()
        stage.seedClip("the older clip")
        stage.seedClip("the latest clip")
        stage.openStrip()
        XCTAssertTrue(stage.press("return"))
        XCTAssertEqual(stage.clipboard.pasteboard.string(forType: .string), "the latest clip")
        XCTAssertFalse(stage.engine.strip.isVisible, "a paste closes Keep")
    }

    func testASecretPastesBackConcealed() {
        let stage = Stage()
        stage.seedClip("de595f9a1b2c3d4e5f60718293a4b5c6d7e8f901")
        stage.seedClip("export OPENAI_API_KEY=sk-proj-" + "AbCdEf1234567890GhIjKlMnOpQr")
        stage.openStrip()
        stage.press("j")
        let concealed = NSPasteboard.PasteboardType(ClipboardController.concealed)
        XCTAssertEqual(stage.clipboard.pasteboard.types?.contains(concealed), true)
        XCTAssertTrue(stage.clipboard.pasteboard.string(forType: .string)?.hasSuffix("OpQr") == true,
                      "pasted whole")
        stage.openStrip()
        stage.press("k")
        XCTAssertEqual(stage.clipboard.pasteboard.types?.contains(concealed), false, "a commit is not a secret")
    }
}
