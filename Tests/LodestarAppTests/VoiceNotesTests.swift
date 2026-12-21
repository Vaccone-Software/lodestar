@testable import lodestar
@testable import LodestarCore
@testable import LodestarRecords
@testable import LodestarSettings
@testable import LodestarShell
import XCTest

final class VoiceNotesTests: XCTestCase {
    private func check(_ words: (String, String?)) {
        let (sentence, detail) = words
        XCTAssertFalse(sentence.hasSuffix("."), sentence)
        XCTAssertFalse(sentence.contains(" I "), sentence)
        XCTAssertFalse(sentence.hasPrefix("I "), sentence)
        XCTAssertFalse(sentence.contains("we "), sentence)
        if let detail {
            XCTAssertFalse(detail.hasSuffix("."), detail)
        }
    }

    func testTheUpdateNotes() {
        let found = UpdateController.Voice.found("v0.30.31")
        XCTAssertEqual(found.0, "A newer Lodestar is on its way")
        XCTAssertEqual(found.1, "0.30.31 · downloading", "the tag loses its v")
        let newest = UpdateController.Voice.newest("0.30.30")
        XCTAssertEqual(newest.0, "This is the newest Lodestar"); XCTAssertEqual(newest.1, "0.30.30")
        let taking = UpdateController.Voice.takingOver("0.30.31")
        XCTAssertEqual(taking.0, "The new Lodestar takes over in a moment"); XCTAssertEqual(taking.1, "0.30.31 · downloaded and verified")
        let updated = UpdateController.Voice.updated("0.30.31")
        XCTAssertEqual(updated.0, "Lodestar has updated"); XCTAssertEqual(updated.1, "Now 0.30.31")
        for words in [found, UpdateController.Voice.newest("1"), UpdateController.Voice.takingOver("1"), UpdateController.Voice.updated("1")] {
            check(words)
            XCTAssertTrue(words.0.contains("Lodestar"), "an update is about the app, so the app is named")
        }
    }

    func testReadyIsAboutYouAndTheWayInIsAKeymap() {
        XCTAssertEqual(AppDelegate.readyNote, "Ready when you are")
        XCTAssertFalse(AppDelegate.readyNote.contains("Lodestar"), "readiness is about you, not the app")
        check((AppDelegate.readyNote, nil))
        XCTAssertEqual(AppDelegate.readyKeymap, Coach.Keymap(keys: ["lode", "␣"], target: "Launcher"))
    }

    func testTheMarkFillsFaceByFace() {
        let faces = Mark.faces.count
        XCTAssertEqual(LitMark.litCount(0), 0)
        XCTAssertEqual(LitMark.litCount(1), faces)
        XCTAssertEqual(LitMark.litCount(2), faces, "never more than the whole mark")
        XCTAssertEqual(LitMark.litCount(-1), 0)
        XCTAssertEqual(Set(LitMark.order), Set(Mark.faces.indices), "the order reaches every face once")
        XCTAssertEqual(LitMark.order.count, faces)
        let mark = LitMark(lit: 3)
        XCTAssertEqual(mark.lit, 1, "a share past the end is the whole mark")
    }

    func testANoteAboutLodestarCarriesTheMark() {
        let mark = LitMark(lit: 0.5)
        let card = VoiceCard.build(sentence: "A newer Lodestar is on its way", detail: "0.45.5 · downloading",
                                   rows: [], mark: mark)
        XCTAssertTrue(card.arrangedSubviews.first === mark, "the mark stands first")
        XCTAssertEqual(card.orientation, .horizontal)
        let plain = VoiceCard.build(sentence: "Ready when you are", detail: nil, rows: [])
        XCTAssertFalse(plain.arrangedSubviews.contains { $0 is LitMark })
    }

    func testTheDownloadLightsTheStandingNote() throws {
        let hud = HUD()
        hud.lightMark(0.5)
        hud.showVoice(sentence: "A newer Lodestar is on its way", detail: nil, rows: [], owner: .flash, mark: 0)
        hud.lightMark(0.5)
        XCTAssertEqual(try XCTUnwrap(hud.voiceMark).lit, 0.5)
        hud.showVoice(sentence: "Ready when you are", detail: nil, rows: [], owner: .flash)
        XCTAssertNil(hud.voiceMark, "a note without the mark has nothing to light")
        hud.lightMark(1)
        hud.hide()
    }

    func testARowThatAnswersIsClickedAnywhereAlongIt() throws {
        var answers: [String] = []
        let card = VoiceCard.build(sentence: "The editor reads what you write", detail: nil, rows: [
            GuideRow(keys: ["lode"], double: true, label: "Accept", action: { answers.append("accept") }, lit: true),
            GuideRow(keys: ["lode", "⌫"], label: "Decline", action: { answers.append("decline") }),
        ])
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 300), styleMask: .borderless,
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = try XCTUnwrap(window.contentView)
        host.addSubview(card)
        NSLayoutConstraint.activate([card.leadingAnchor.constraint(equalTo: host.leadingAnchor),
                                     card.bottomAnchor.constraint(equalTo: host.bottomAnchor)])
        host.layoutSubtreeIfNeeded()

        func labels(_ view: NSView) -> [NSTextField] {
            view.subviews.flatMap { ($0 as? NSTextField).map { [$0] } ?? labels($0) }
        }
        for word in ["Accept", "Decline"] {
            let label = try XCTUnwrap(labels(card).first { $0.stringValue == word })
            let point = label.convert(NSPoint(x: 4, y: label.bounds.midY), to: nil)
            let target = try XCTUnwrap(host.hitTest(host.superview?.convert(point, from: nil) ?? point))
            XCTAssertFalse(target.mouseDownCanMoveWindow, "a press on the row never drags the card")
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try XCTUnwrap(NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1,
                ))
                type == .leftMouseDown ? target.mouseDown(with: event) : target.mouseUp(with: event)
            }
        }
        XCTAssertEqual(answers, ["accept", "decline"])
    }
}
