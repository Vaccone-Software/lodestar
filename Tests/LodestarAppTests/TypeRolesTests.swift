import AppKit
@testable import lodestar
@testable import LodestarDraft
@testable import LodestarShell
@testable import LodestarText
@testable import LodestarWindows
import XCTest

final class TypeRolesTests: XCTestCase {
    override func tearDown() {
        GalleryLook.reset()
    }

    private static let scale: Set<CGFloat> = [13, 16, 18, 23]
    private static let dayWeights: Set<String> = ["regular", "medium", "semibold"]
    private static let heavier = ["regular": "medium", "medium": "semibold", "semibold": "bold"]

    private func weight(_ font: NSFont) -> String {
        GalleryFoundations.weightName(font)
    }

    func testEveryRoleIsTheSansOnTheScaleInTheThreeWeights() {
        XCTAssertEqual(BarTheme.Role.allCases.count, 18, "the contract's table")
        let system = NSFont.systemFont(ofSize: 13).familyName
        for role in BarTheme.Role.allCases {
            for night in [false, true] {
                let font = role.font(night: night)
                let named = "\(role.rawValue) at \(night ? "night" : "day"): \(font.fontName)"
                XCTAssertFalse(font.fontName.lowercased().contains("newyork"), "no serif: \(named)")
                if role.isMono {
                    XCTAssertTrue(font.isFixedPitch, "the draft is mono: \(named)")
                    XCTAssertTrue(["draft", "draftMarked"].contains(role.rawValue))
                    let cells = ["i", "W", " ", "m"].map { ($0 as NSString).size(withAttributes: [.font: font]).width }
                    XCTAssertTrue(cells.allSatisfy { abs($0 - cells[0]) < 0.001 }, "one cell a letter: \(named)")
                } else {
                    XCTAssertEqual(font.familyName, system, "the system's sans: \(named)")
                    XCTAssertFalse(font.fontDescriptor.symbolicTraits.contains(.monoSpace), "no mono: \(named)")
                    XCTAssertFalse(font.isFixedPitch, "no mono: \(named)")
                }
                XCTAssertTrue(Self.scale.contains(font.pointSize), "on the scale: \(named) is \(font.pointSize)")
                XCTAssertGreaterThanOrEqual(font.pointSize, 13, "13 is the floor: \(named)")
            }
            XCTAssertTrue(Self.dayWeights.contains(weight(role.font(night: false))),
                          "\(role.rawValue) is regular, medium or semibold by day")
        }
    }

    func testMonoIsOnlyTheDraft() {
        XCTAssertEqual(Set(BarTheme.Role.allCases.filter(\.isMono)), [.draft, .draftMarked])
        for role in BarTheme.Role.allCases where !role.isMono {
            XCTAssertFalse(role.font(night: false, tabular: true).isFixedPitch, role.rawValue)
        }
    }

    func testTheRolesAreTheContractsTable() {
        let table: [(BarTheme.Role, CGFloat, String)] = [
            (.field, 23, "regular"), (.voice, 18, "regular"), (.title, 18, "regular"),
            (.roomTitle, 18, "semibold"), (.body, 16, "regular"), (.quietVoice, 16, "regular"),
            (.typed, 16, "semibold"), (.emphasis, 16, "semibold"), (.figure, 18, "semibold"),
            (.largeFigure, 23, "semibold"), (.meta, 13, "regular"), (.name, 13, "medium"),
            (.label, 16, "medium"), (.control, 16, "regular"), (.heading, 13, "semibold"),
            (.key, 13, "semibold"), (.draft, 16, "regular"), (.draftMarked, 16, "semibold"),
        ]
        XCTAssertEqual(Set(table.map(\.0)), Set(BarTheme.Role.allCases), "every role is in the table")
        for (role, size, name) in table {
            let font = role.font(night: false)
            XCTAssertEqual(font.pointSize, size, role.rawValue)
            XCTAssertEqual(weight(font), name, role.rawValue)
        }
    }

    func testTheThemeDefinesNoFontOutsideTheRoles() throws {
        let regex = try NSRegularExpression(pattern: #"static\s+(?:let|var|func)\s+(\w+)[^\n]*NSFont"#)
        var names: [String] = []
        for file in ["Ceramic.swift", "ModePill.swift"] {
            let text = try DesignDriftTests.code(String(
                contentsOf: SourceTree.file(file), encoding: .utf8,
            ))
            for match in regex.matches(in: text, range: NSRange(location: 0, length: (text as NSString).length)) {
                names.append((text as NSString).substring(with: match.range(at: 1)))
            }
        }
        XCTAssertEqual(names, [])
    }

    func testNightIsOneStepHeavierAtTheSameSize() throws {
        for role in BarTheme.Role.allCases {
            let day = role.font(night: false), night = role.font(night: true)
            XCTAssertEqual(night.pointSize, day.pointSize, "size never changes with the look: \(role.rawValue)")
            XCTAssertEqual(weight(night), Self.heavier[weight(day)], "\(role.rawValue): \(weight(day)) to \(weight(night))")
            XCTAssertEqual(try role.font(in: XCTUnwrap(NSAppearance(named: .aqua))), day)
            XCTAssertEqual(try role.font(in: XCTUnwrap(NSAppearance(named: .darkAqua))), night)
        }
    }

    private func specimens(_ role: BarTheme.Role) -> [(name: String, view: NSView, font: () -> NSFont?)] {
        let label = NSTextField(labelWithString: "Label")
        label.setRole(role)
        let wrapping = NSTextField(wrappingLabelWithString: "A wrapping label of several words")
        wrapping.setRole(role)
        let field = NSTextField()
        field.setRole(role)
        field.setPlaceholder("Placeholder")
        let textView = NSTextView()
        textView.setRole(role)
        let button = NSButton(title: "Button", target: nil, action: nil)
        button.setRole(role)
        let popup = NSPopUpButton()
        popup.addItems(withTitles: ["One", "Two"])
        popup.setRole(role)
        let attributed = NSTextField(labelWithAttributedString: NSAttributedString(
            string: "Attributed", attributes: BarTheme.attributes(role),
        ))
        attributed.followLook()
        return [
            ("label", label, { label.font }), ("wrapping label", wrapping, { wrapping.font }),
            ("field", field, { field.font }),
            ("placeholder", field, { field.placeholderAttributedString?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont }),
            ("text view", textView, { textView.font }), ("button", button, { button.font }),
            ("popup", popup, { popup.font }),
            ("attributed", attributed, { attributed.attributedStringValue.attribute(.font, at: 0, effectiveRange: nil) as? NSFont }),
        ]
    }

    private func allViews(_ view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap(allViews)
    }

    func testAWindowOnScreenTakesTheLooksWeightWhenItChanges() {
        for role in BarTheme.Role.allCases {
            let items = specimens(role)
            let content = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 400))
            for item in items where item.view.superview == nil {
                content.addSubview(item.view)
            }
            let window = NSWindow(contentRect: content.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = content
            window.appearance = NSAppearance(named: .aqua)
            GalleryHost.settle(window)
            for item in items {
                XCTAssertEqual(item.font(), role.font(night: false), "\(role.rawValue) \(item.name) by day")
            }
            window.appearance = NSAppearance(named: .darkAqua)
            GalleryHost.settle(window)
            for item in items {
                let font = item.font()
                XCTAssertEqual(font, role.font(night: true), "\(role.rawValue) \(item.name) after the look changed")
                XCTAssertEqual(font.map(weight), Self.heavier[weight(role.font(night: false))],
                               "\(role.rawValue) \(item.name) is one step heavier")
            }
            window.appearance = NSAppearance(named: .aqua)
            GalleryHost.settle(window)
            for item in items {
                XCTAssertEqual(item.font(), role.font(night: false), "\(role.rawValue) \(item.name) back by day")
            }
            window.close()
        }
    }

    func testAWindowThatFollowsTheMacTakesTheLooksWeightWhenTheMacTurns() {
        GalleryLook.day.apply()
        let role = BarTheme.Role.body
        let items = specimens(role)
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 400))
        for item in items where item.view.superview == nil {
            content.addSubview(item.view)
        }
        let window = NSWindow(contentRect: content.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = content
        GalleryHost.settle(window)
        for item in items {
            XCTAssertEqual(item.font(), role.font(night: false), "\(item.name) by day")
        }
        GalleryLook.night.apply()
        GalleryHost.settle(window)
        for item in items {
            XCTAssertEqual(item.font(), role.font(night: true), "\(item.name) when the Mac turned")
        }
        window.close()
    }

    func testRealSurfacesTakeNightsWeightWithoutBeingBuiltAgain() {
        setOverride(\ActivePolicy.Type.frameOverride, to: Stage.screen)
        GalleryLook.day.apply()
        let panel = DraftPanel()
        defer { panel.hide() }
        var view = DraftView(buffer: Draft.Buffer(text: "hello world", cursor: 1), mode: .normal,
                             editor: .normal, speech: nil, destination: ("Notes", nil), replacing: false,
                             style: .vim)
        view.findTargets = [2]
        panel.show(view)
        func fonts() -> (plain: NSFont?, marked: NSFont?) {
            let storage = panel.textView.textStorage
            return (storage?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont,
                    storage?.attribute(.font, at: 2, effectiveRange: nil) as? NSFont)
        }
        XCTAssertEqual(fonts().plain, BarTheme.Role.draft.font(night: false))
        XCTAssertEqual(fonts().marked, BarTheme.Role.draftMarked.font(night: false))

        let mark = KeyMark.peek("37")
        let button = RoomButton(title: "Send", target: nil, action: nil)
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        host.addSubview(mark)
        host.addSubview(button)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        GalleryHost.settle { [window, panel.textView.window].compactMap(\.self) }
        func markFont() -> NSFont? {
            (allViews(mark).compactMap { $0 as? Key }.first)?.legendFont
        }
        XCTAssertEqual(markFont(), BarTheme.Role.largeFigure.font(night: false))
        XCTAssertEqual(button.attributedTitle.attribute(.font, at: 0, effectiveRange: nil) as? NSFont,
                       BarTheme.Role.control.font(night: false))

        GalleryLook.night.apply()
        GalleryHost.settle { [window, panel.textView.window].compactMap(\.self) }
        XCTAssertEqual(fonts().plain, BarTheme.Role.draft.font(night: true), "the draft's text")
        XCTAssertEqual(fonts().marked, BarTheme.Role.draftMarked.font(night: true), "its lit letters")
        XCTAssertEqual(markFont(), BarTheme.Role.largeFigure.font(night: true), "a key mark")
        XCTAssertEqual(button.attributedTitle.attribute(.font, at: 0, effectiveRange: nil) as? NSFont,
                       BarTheme.Role.control.font(night: true), "a room's button")
        window.close()
    }

    func testASettingsPageIsLabelsInMediumUnderOneRoomTitle() {
        var seen: Set<BarTheme.Role> = []
        for picture in GallerySweep.pictures(looks: [.day], where: { $0.surface == "settings" }) {
            let shot = picture.shot, view = picture.root
            for word in words(in: view) {
                for style in word.styles.compactMap(\.self) {
                    seen.insert(style.role)
                    XCTAssertLessThanOrEqual(style.role.weight.rawValue, BarTheme.Role.roomTitle.weight.rawValue,
                                             "\(shot.name(in: .day)): \"\(word.text.prefix(24))\" is \(style.role)")
                    XCTAssertNotEqual(style.role, .emphasis, "\(shot.name(in: .day)): a row is a label, not an emphasis")
                }
            }
        }
        for role in [BarTheme.Role.label, .heading, .control, .roomTitle] {
            XCTAssertTrue(seen.contains(role), "Settings draws \(role.rawValue)")
        }
        XCTAssertEqual(BarTheme.Role.label.weight, .medium)
        XCTAssertEqual(BarTheme.Role.label.size, 16)
        XCTAssertEqual(BarTheme.Role.control.size, 16)
        XCTAssertEqual(BarTheme.Role.heading.size, 13)
    }

    func testABarsFieldIs23AndARoomsFieldIsBody() {
        var bars = 0, rooms = 0
        for picture in GallerySweep.pictures(looks: [.day], where: {
            ["launcher", "ask", "commands", "settings", "feedback"].contains($0.surface)
        }) {
            let shot = picture.shot, view = picture.root
            for field in allViews(view).compactMap({ $0 as? NSTextField }) where field.isEditable {
                guard let role = field.typeStyle?.role else { continue }
                if shot.surface == "settings" || shot.surface == "feedback" {
                    rooms += 1
                    XCTAssertEqual(role, .body, "\(shot.name(in: .day)): a field in a room")
                } else {
                    bars += 1
                    XCTAssertEqual(role, .field, "\(shot.name(in: .day)): a bar's field")
                }
            }
        }
        XCTAssertGreaterThan(bars, 0)
        XCTAssertGreaterThan(rooms, 0)
    }

    func testNoTextOnAnySurfaceIsTracked() {
        for picture in GallerySweep.pictures(looks: [.day]) {
            let shot = picture.shot, view = picture.root
            for field in allViews(view).compactMap({ $0 as? NSTextField }) where field.attributedStringValue.length > 0 {
                var tracked = false
                let text = field.attributedStringValue
                text.enumerateAttribute(.kern, in: NSRange(location: 0, length: text.length)) { value, _, _ in
                    if let value = value as? CGFloat, value != 0 {
                        tracked = true
                    }
                }
                XCTAssertFalse(tracked, "\(shot.name(in: .day)): \"\(text.string.prefix(20))\" is tracked")
            }
        }
    }

    func testAFigureRoleHoldsItsDigitsToOneWidth() {
        for role in [BarTheme.Role.figure, .largeFigure] {
            for night in [false, true] {
                XCTAssertTrue(GalleryFoundations.isTabular(role.font(night: night)), role.rawValue)
            }
        }
        XCTAssertFalse(GalleryFoundations.isTabular(BarTheme.Role.meta.font(night: false)),
                       "the sans's own digits are proportional, so the test can tell")
        XCTAssertTrue(GalleryFoundations.isTabular(BarTheme.Role.meta.font(night: false, tabular: true)))
        XCTAssertTrue(GalleryFoundations.isTabular(BarTheme.Role.meta.font(night: true, tabular: true)))
        XCTAssertEqual(BarTheme.Role.meta.font(night: false, tabular: true).pointSize, 13, "tabular is not a size")
    }

    private struct Word {
        let kind: String
        let text: String
        let fonts: [NSFont?]
        let styles: [BarTheme.Style?]
        let editable: Bool
        let appearance: NSAppearance
    }

    private func styles(in text: NSAttributedString) -> (fonts: [NSFont?], styles: [BarTheme.Style?]) {
        var fonts: [NSFont?] = [], styles: [BarTheme.Style?] = []
        text.enumerateAttributes(in: NSRange(location: 0, length: text.length)) { attributes, _, _ in
            fonts.append(attributes[.font] as? NSFont)
            styles.append(attributes[.lodestarStyle] as? BarTheme.Style)
        }
        return (fonts, styles)
    }

    private func words(in view: NSView) -> [Word] {
        var out: [Word] = []
        func visit(_ view: NSView) {
            if let field = view as? NSTextField {
                if !field.stringValue.isEmpty {
                    if let style = field.typeStyle {
                        out.append(Word(kind: "field", text: field.stringValue, fonts: [field.font], styles: [style],
                                        editable: field.isEditable, appearance: field.effectiveAppearance))
                    } else {
                        let found = styles(in: field.attributedStringValue)
                        out.append(Word(kind: "field", text: field.stringValue, fonts: found.fonts, styles: found.styles,
                                        editable: field.isEditable, appearance: field.effectiveAppearance))
                    }
                } else if let placeholder = field.placeholderAttributedString, placeholder.length > 0 {
                    let found = styles(in: placeholder)
                    out.append(Word(kind: "placeholder", text: placeholder.string, fonts: found.fonts,
                                    styles: found.styles, editable: true, appearance: field.effectiveAppearance))
                }
            } else if let button = view as? NSButton, !button.title.isEmpty || button.attributedTitle.length > 0 {
                if let style = button.typeStyle {
                    out.append(Word(kind: "button", text: button.title, fonts: [button.font], styles: [style], editable: false, appearance: button.effectiveAppearance))
                } else {
                    let found = styles(in: button.attributedTitle)
                    out.append(Word(kind: "button", text: button.attributedTitle.string, fonts: found.fonts,
                                    styles: found.styles, editable: false, appearance: view.effectiveAppearance))
                }
                return
            } else if let textView = view as? NSTextView, !textView.isFieldEditor, let storage = textView.textStorage,
                      storage.length > 0
            {
                let found = styles(in: storage)
                out.append(Word(kind: "text view", text: storage.string, fonts: found.fonts, styles: found.styles, editable: false, appearance: view.effectiveAppearance))
            }
            view.subviews.forEach(visit)
        }
        visit(view)
        return out
    }

    private func surfaces(_ body: (GalleryShot, GalleryLook, [Word], NSAppearance) -> Void) {
        for picture in GallerySweep.pictures() {
            body(picture.shot, picture.look, words(in: picture.root), picture.root.effectiveAppearance)
        }
    }

    func testEveryWordOnEverySurfaceIsARoleInTheLookItIsDrawnIn() {
        var unnamed: [String] = [], wrong: [String] = []
        surfaces { shot, look, words, _ in
            for word in words {
                let name = "\(shot.name(in: look)): \(word.kind) \"\(word.text.prefix(30))\""
                if word.styles.isEmpty || word.styles.contains(where: { $0 == nil }) {
                    unnamed.append(name)
                    continue
                }
                for (font, style) in zip(word.fonts, word.styles) {
                    guard let style else { continue }
                    if font != style.font(in: word.appearance) {
                        wrong.append("\(name) is \(font?.fontName ?? "no font"), not \(style.role.rawValue) in \(BarTheme.isNight(word.appearance) ? "night" : "day")")
                    }
                }
            }
        }
        GallerySweep.expectNone(unnamed, "every word names a role")
        GallerySweep.expectNone(wrong, "every word is drawn in its role, in the look it is in")
    }

    func testANumberThatChangesInPlaceIsInTabularFigures() {
        var loose: [String] = [], seen = 0
        surfaces { shot, look, words, _ in
            for word in words where !word.editable {
                let text = word.text.trimmingCharacters(in: .whitespaces)
                guard text.contains(where: \.isNumber), text.allSatisfy({ $0.isNumber || $0 == ":" || $0 == "," }),
                      !word.styles.contains(where: { $0?.role == .key }) else { continue }
                seen += 1
                for font in word.fonts {
                    if let font, !GalleryFoundations.isTabular(font) {
                        loose.append("\(shot.name(in: look)): \"\(text)\" in \(font.fontName)")
                    }
                }
            }
        }
        XCTAssertGreaterThan(seen, 0, "the surfaces draw numbers")
        GallerySweep.expectNone(loose, "a number that changes in place is tabular: setRole(_, tabular: true), or a figure role")
    }

    func testTheCountdownThePeekAndTheCountsAreTabular() throws {
        GalleryLook.day.apply()
        let peek = KeyMark.peek("37")
        let peekFont = allViews(peek).compactMap { $0 as? Key }.first?.legendFont
        XCTAssertTrue(peekFont.map(GalleryFoundations.isTabular) ?? false, "the peek")
        XCTAssertEqual(peekFont?.pointSize, BarTheme.Scale.input)

        var numbers: [String: [NSFont]] = [:]
        for shot in GalleryShots.all where ["meeting", "keep"].contains(shot.surface) && shot.looks.contains(.day) {
            let (view, keep) = try shot.build(.day)
            for word in words(in: view) where !word.text.isEmpty && word.text.allSatisfy(\.isNumber)
                && !word.styles.contains(where: { $0?.role == .key })
            {
                numbers[shot.surface, default: []] += word.fonts.compactMap(\.self)
            }
            _ = keep
        }
        XCTAssertFalse(numbers["meeting", default: []].isEmpty, "the countdown is drawn")
        XCTAssertFalse(numbers["keep", default: []].isEmpty, "a count is drawn")
        for font in numbers.values.flatMap(\.self) {
            XCTAssertTrue(GalleryFoundations.isTabular(font), font.fontName)
        }
    }
}
