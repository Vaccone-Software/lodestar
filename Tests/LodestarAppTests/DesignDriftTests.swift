import AppKit
@testable import lodestar
import LodestarCore
import XCTest

final class DesignDriftTests: XCTestCase {
    override func tearDown() {
        GalleryLook.reset()
    }

    private static let homes: Set<String> = ["Ceramic.swift", "Key.swift", "Material.swift", "ModePill.swift", "Type.swift"]

    static func swiftFiles(under dir: URL) -> [URL] {
        let files = (FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL } ?? [])
            .filter { $0.pathExtension == "swift" }
            .sorted { $0.path < $1.path }
        XCTAssertGreaterThan(files.count, 20, "the sources under \(dir.lastPathComponent) were found")
        return files
    }

    static var appSources: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/lodestar")
    }

    static func code(_ text: String) -> String {
        var out = text.replacingOccurrences(of: #"/\*[\s\S]*?\*/"#, with: "", options: .regularExpression)
        out = out.split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces).hasPrefix("//") ? "" : String($0) }
            .joined(separator: "\n")
        return out
    }

    private func surfaces() throws -> [URL] {
        Self.swiftFiles(under: Self.appSources).filter { !Self.homes.contains($0.lastPathComponent) }
    }

    private func offenders(_ pattern: String, in files: [URL]) throws -> [String] {
        let regex = try NSRegularExpression(pattern: pattern)
        var found: [String] = []
        for file in files {
            let text = try Self.code(String(contentsOf: file, encoding: .utf8))
            let matches = regex.matches(in: text, range: NSRange(location: 0, length: (text as NSString).length))
            for match in matches {
                let line = (text as NSString).substring(with: match.range)
                found.append("\(file.lastPathComponent): \(line)")
            }
        }
        return found
    }

    func testNoSurfaceDrawsACornerRadiusOfItsOwn() throws {
        let hits = try offenders(#"cornerRadius\s*[:=]\s*[0-9]"#, in: surfaces())
        XCTAssertEqual(hits, [], "a radius comes from the theme's table, never a literal")
    }

    func testNoDynamicColourIsFixedOutsideItsAppearance() throws {
        let files = Self.swiftFiles(under: Self.appSources).filter { !$0.lastPathComponent.contains("Preview") }
        let hits = try offenders(
            #"(BarTheme\.ink\b|secondaryColor|readableAccent|accentColor|textColor)[^\n]*\.cgColor"#,
            in: files,
        )
        XCTAssertEqual(hits, [], "resolve it with Ceramic.resolved(_:in:) or draw it in a ToneView")
    }

    func testNoSurfaceSetsATypeSizeOfItsOwn() throws {
        let hits = try offenders(#"ofSize:\s*[0-9]"#, in: surfaces())
        XCTAssertEqual(hits, [], "a size comes from the type scale, never a literal")
    }

    func testNoSurfaceConfiguresASymbolOfItsOwn() throws {
        let hits = try offenders(#"SymbolConfiguration\(pointSize:\s*[0-9]|\.init\(pointSize:\s*[0-9]"#, in: surfaces())
        XCTAssertEqual(hits, [], "a symbol wears the theme's configuration, never its own")
    }

    private static let systemSymbolPattern = #"systemSymbolName|\bsystemName:|[sS]ymbolConfiguration|NSImage\(named:\s*NSImage\."#

    func testNothingDrawsASystemSymbol() throws {
        let hits = try offenders(Self.systemSymbolPattern, in: Self.swiftFiles(under: Self.appSources))
        XCTAssertEqual(hits, [], "draw a Glyph (GlyphView, NSImage.glyph), never a system symbol")
    }

    func testTheSymbolGuardBites() throws {
        let regex = try NSRegularExpression(pattern: Self.systemSymbolPattern)
        for sample in ["NSImage(systemSymbolName: \"pin\", accessibilityDescription: nil)", "Image(systemName: \"pin\")",
                       "view.symbolConfiguration = config", "NSImage(named: NSImage.addTemplateName)"]
        {
            XCTAssertNotNil(regex.firstMatch(in: sample, range: NSRange(location: 0, length: (sample as NSString).length)),
                            "the guard misses: \(sample)")
        }
        for sample in ["GlyphView(.pin)", "NSImage.glyph(.choose, size: BarTheme.glyph)", "NSImage(named: \"AppIcon\")"] {
            XCTAssertNil(regex.firstMatch(in: sample, range: NSRange(location: 0, length: (sample as NSString).length)),
                         "the guard flags a glyph: \(sample)")
        }
    }

    func testNoFieldTakesABarePlaceholder() throws {
        let hits = try offenders(#"placeholderString\s*="#, in: surfaces())
        XCTAssertEqual(hits, [], "a placeholder is set through the theme, in the interface's face")
    }

    func testAPlaceholderIsTheFieldsRoleInTheQuietTone() throws {
        let placeholder = BarTheme.placeholder("Search apps and windows", role: .field)
        let font = try XCTUnwrap(placeholder.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
        XCTAssertEqual(font.pointSize, BarTheme.Role.field.size, "at the field's size")
        let field = NSTextField()
        field.setRole(.field)
        field.setPlaceholder("Search apps and windows")
        let set = field.placeholderAttributedString?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
        XCTAssertEqual(set?.pointSize, BarTheme.Role.field.size)
        XCTAssertEqual(set, field.font, "the placeholder wears the weight the field does")
    }

    func testTheThemeHoldsWhatTheGuardExpects() {
        XCTAssertEqual(BarTheme.glyph, BarTheme.Scale.meta)
    }

    private static let fontPatterns: [(String, String)] = [
        ("a system font", #"systemFont|monospaced\w*SystemFont|boldSystemFont|labelFont\(|messageFont\(|userFixedPitchFont"#),
        ("a font descriptor", #"NSFontDescriptor|\.withDesign|withSymbolicTraits"#),
        ("a text style", #"preferredFont\("#),
        ("a font built by hand", #"NSFont\("#),
        ("a font converted by hand", #"NSFontManager"#),
        ("a font set on a view", #"\.font\s*=(?!=)"#),
    ]

    func testNoSurfaceBuildsAFont() throws {
        var found: [String] = []
        for file in Self.swiftFiles(under: Self.appSources) where !Self.homes.contains(file.lastPathComponent) {
            let raw = try String(contentsOf: file, encoding: .utf8)
            if isDebugOnly(raw) {
                continue
            }
            let text = Self.code(raw)
            for (what, pattern) in Self.fontPatterns {
                let regex = try NSRegularExpression(pattern: pattern)
                for match in regex.matches(in: text, range: NSRange(location: 0, length: (text as NSString).length)) {
                    found.append("\(file.lastPathComponent): \(what): \((text as NSString).substring(with: match.range))")
                }
            }
        }
        XCTAssertEqual(found, [], "name a role: field.setRole(.meta), BarTheme.attributes(.body)")
    }

    func testTheFontGuardCatchesWhatItNames() throws {
        let samples = ["label.font = NSFont.systemFont(ofSize: 13)", "NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)",
                       "NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .regular)", "x.fontDescriptor.withDesign(.serif)",
                       "NSFont.preferredFont(forTextStyle: .body)", "NSFont(descriptor: d, size: 13)",
                       "NSFontManager.shared.convert(f, toHaveTrait: .boldFontMask)", "field.font = face"]
        for sample in samples {
            let hit = try Self.fontPatterns.contains { _, pattern in
                try NSRegularExpression(pattern: pattern)
                    .firstMatch(in: sample, range: NSRange(location: 0, length: (sample as NSString).length)) != nil
            }
            XCTAssertTrue(hit, "the guard misses: \(sample)")
        }
        for sample in ["field.setRole(.meta)", "let font: NSFont = role.font"] {
            let hit = try Self.fontPatterns.contains { _, pattern in
                try NSRegularExpression(pattern: pattern)
                    .firstMatch(in: sample, range: NSRange(location: 0, length: (sample as NSString).length)) != nil
            }
            XCTAssertFalse(hit, "the guard flags what the theme does: \(sample)")
        }
    }

    func testNoHelperResetsTheProcessWideAXTimeout() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        var files: [URL] = []
        for dir in ["Sources/lodestar", "Sources/LodestarCore"] {
            let url = root.appendingPathComponent(dir)
            let found = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil)?
                .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" && $0.lastPathComponent != "AX.swift" } ?? []
            files += found
        }
        XCTAssertGreaterThan(files.count, 40, "the sources were found")
        XCTAssertEqual(try offenders(#"AXUIElementCreateSystemWide\(\)"#, in: files), [],
                       "the system-wide element comes from AX.systemWide()")
        XCTAssertEqual(try offenders(#"AXUIElementSetMessagingTimeout\(\s*(AX\.)?system"#, in: files), [],
                       "a timeout on the system-wide element is the process's")
    }

    private func isDebugOnly(_ text: String) -> Bool {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        return lines.first == "#if DEBUG" && lines.last == "#endif"
    }

    private static let colourExempt: Set<String> = ["AppIconArt.swift"]

    private static let colourPatterns: [(String, String)] = [
        ("a system colour",
         #"(?:\bNSColor|(?<![\w)\]?!]))\.(?:label|secondaryLabel|tertiaryLabel|quaternaryLabel|placeholderText|selectedText|selectedTextBackground|selectedContentBackground|unemphasizedSelectedContentBackground|unemphasizedSelectedText|controlAccent|control|controlText|disabledControlText|controlBackground|windowBackground|windowFrameText|textBackground|text|separator|grid|header|headerText|link|highlight|findHighlight|keyboardFocusIndicator|underPageBackground|selectedMenuItemText|selectedControl|selectedControlText|alternateSelectedControlText|scrubberTexturedBackground|shadow)Color\b"#),
        ("a system tint", #"\.system(?:Red|Orange|Yellow|Green|Mint|Teal|Cyan|Blue|Indigo|Purple|Pink|Brown|Gray|Fill)\b"#),
        ("white or black or a named colour",
         #"(?:\bNSColor|\bCGColor|(?<![\w)\]?!]))\.(?:white|black|red|green|blue|orange|yellow|gray|grey|lightGray|darkGray|brown|purple|cyan|magenta)\b"#),
        ("a grey or a colour spelled in numbers",
         #"NSColor\(\s*(?:white|red|calibrated|deviceWhite|deviceRed|displayP3Red|hue)\w*:|(?:NSColor|CGColor)\(\s*(?:srgbRed|gray)\w*:\s*[0-9.]+"#),
        ("a hex literal", #"0[xX][0-9A-Fa-f]{6}\b"#),
        ("a material", #"NSVisualEffectView|NSGlassEffectView|\.material\s*="#),
    ]

    func testNoSurfaceNamesAColourOrAMaterialOutsideTheTheme() throws {
        var offenders: [String] = []
        for file in Self.swiftFiles(under: Self.appSources) {
            let name = file.lastPathComponent
            let raw = try String(contentsOf: file, encoding: .utf8)
            if Self.colourExempt.contains(name) || isDebugOnly(raw) {
                continue
            }
            let text = Self.code(raw)
            for (what, pattern) in Self.colourPatterns {
                let regex = try NSRegularExpression(pattern: pattern)
                for match in regex.matches(in: text, range: NSRange(location: 0, length: (text as NSString).length)) {
                    offenders.append("\(name): \(what): \((text as NSString).substring(with: match.range))")
                }
            }
        }
        XCTAssertEqual(offenders, [], "take it from BarTheme (ink, secondaryColor, hairline, well, accent, …)")
    }

    func testTheColourGuardCatchesWhatItNames() throws {
        let samples = [
            "label.textColor = .labelColor", "x = NSColor.controlAccentColor", "tint: .systemBlue",
            "fill = .white", "stroke = NSColor.black", "NSColor(white: 0.5, alpha: 1)",
            "NSColor(srgbRed: 1, green: 0.3, blue: 0, alpha: 1)", "CGColor(gray: 0, alpha: 1)",
            "let c = 0xFA5617", "effect.material = .popover", "NSVisualEffectView()", "let glass = NSGlassEffectView()",
        ]
        for sample in samples {
            let hit = try Self.colourPatterns.contains { _, pattern in
                try NSRegularExpression(pattern: pattern)
                    .firstMatch(in: sample, range: NSRange(location: 0, length: (sample as NSString).length)) != nil
            }
            XCTAssertTrue(hit, "the guard misses: \(sample)")
        }
        let allowed = [
            "field.textColor = BarTheme.ink", "layer.shadowColor = BarTheme.shadowInk.cgColor",
            "NSColor(srgbRed: red, green: green, blue: blue, alpha: 1)", "panel.backgroundColor = .clear",
            "layer.borderColor = Ceramic.resolved(BarTheme.hairline, in: self)",
        ]
        for sample in allowed {
            let hit = try Self.colourPatterns.contains { _, pattern in
                try NSRegularExpression(pattern: pattern)
                    .firstMatch(in: sample, range: NSRange(location: 0, length: (sample as NSString).length)) != nil
            }
            XCTAssertFalse(hit, "the guard flags what the theme does: \(sample)")
        }
    }

    private func sources() throws -> [(name: String, text: String)] {
        try Self.swiftFiles(under: Self.appSources)
            .map { try ($0.lastPathComponent, Self.code(String(contentsOf: $0, encoding: .utf8))) }
    }

    private static let notYetOnTheDrawnShadow: Set<String> = [
        "IndexBadges.swift", "SelectOverlay.swift",
    ]

    func testEverySurfaceStandsOnTheDrawnShadow() throws {
        var missing: [String] = [], stale: [String] = []
        for (name, text) in try sources() where name != "Ceramic.swift" && text.contains("makePanel(") {
            let hosted = text.contains("SoftShadow.host(") || text.contains("SoftShadow.object(")
            if Self.notYetOnTheDrawnShadow.contains(name) {
                if hosted {
                    stale.append(name)
                }
            } else if !hosted {
                missing.append(name)
            }
        }
        XCTAssertEqual(missing, [], "a new surface casts the drawn shadow: SoftShadow.host")
        XCTAssertEqual(stale, [], "moved onto the drawn shadow: take it off the not-yet list")
    }

    func testNoWindowWearsTheSystemShadow() throws {
        let offenders = try sources()
            .filter { $0.name != "Ceramic.swift" && $0.text.contains("hasShadow = true") }
            .map(\.name)
        XCTAssertEqual(offenders, [], "host the surface on SoftShadow instead")
    }

    func testEveryWindowMadeByHandCastsTheDrawnShadow() throws {
        let makesWindow = ["KeyablePanel(", "NSPanel(", "NSWindow(", "CeramicPanel(", "ShowingPanel("]
        var missing: [String] = []
        let notSurfaces: Set = ["Ceramic.swift", "StripPreview.swift"]
        for (name, text) in try sources() where !notSurfaces.contains(name) {
            guard makesWindow.contains(where: text.contains) else { continue }
            let drawn = text.contains("SoftShadow.host(") || text.contains("SoftShadow.object(")
                || text.contains("hasShadow = false")
            if !drawn {
                missing.append(name)
            }
        }
        XCTAssertEqual(missing, [], "host the surface on SoftShadow")
    }

    func testEverythingMovesOnOneCurve() throws {
        let offenders = try sources()
            .filter { $0.text.contains("CAMediaTimingFunction(") && !($0.name == "Motion.swift"
                    && $0.text.components(separatedBy: "CAMediaTimingFunction(").count == 2) }
            .map(\.name)
        XCTAssertEqual(offenders, [], "use Motion.curve")
    }

    func testGreyMatterIsAWellOrAHairline() throws {
        let notMatter: [String: Int] = [
            "DraftPanel.swift": 1,
            "ModePill.swift": 1,
            "SettingsController.swift": 1,
        ]
        var offenders: [String] = []
        for (name, text) in try sources() where name != "Ceramic.swift" && name != "Key.swift" {
            let count = text.components(separatedBy: "BarTheme.inkAt(").count - 1
            if count > notMatter[name, default: 0] {
                offenders.append(name)
            }
        }
        XCTAssertEqual(offenders, [], "use BarTheme.well or BarTheme.hairline")
    }

    func testAHostedSurfaceNeverTakesTheMouseInItsShadow() throws {
        let offenders = try sources()
            .filter { $0.text.contains("SoftShadow.host(") && $0.text.contains("ignoresMouseEvents = false") }
            .map(\.name)
        XCTAssertEqual(offenders, [], "use PointerGate, which opens only over the glass")
    }

    func testNoSurfaceUsesASystemPopup() throws {
        let notYet: Set = ["SettingsController.swift", "Ceramic.swift"]
        var offenders: [String] = [], stale: [String] = []
        for (name, text) in try sources() {
            let uses = text.contains("NSPopUpButton")
            if notYet.contains(name) {
                if !uses {
                    stale.append(name)
                }
            } else if uses {
                offenders.append(name)
            }
        }
        XCTAssertEqual(offenders, [], "draw the menu: a system popup wears the system's accent")
        XCTAssertEqual(stale, [], "moved off the system popup: take it off the not-yet list")
    }

    func testChromeIsNeverShadedByAGradient() throws {
        let homes: Set = ["SettingsController.swift"]
        let offenders = try sources()
            .filter { !homes.contains($0.name) }
            .filter { $0.text.contains("CAGradientLayer") || $0.text.contains("NSGradient(") }
            .map(\.name)
        XCTAssertEqual(offenders, [], "flat colour only: the light is a line, never a lamp")
    }

    func testNothingIsPaintedAsAnAlarm() throws {
        let offenders = try sources()
            .filter { $0.text.contains(".systemRed") }
            .map(\.name)
        XCTAssertEqual(offenders, [], "no alarm colour: say it in words, set it apart by place")
    }

    private func keyShapes(in root: NSView) -> [NSView] {
        var out: [NSView] = []
        func walk(_ view: NSView) {
            if view.layer?.cornerRadius == BarTheme.controlRadius, !(view is Key) {
                out.append(view)
            }
            view.subviews.forEach(walk)
        }
        walk(root)
        return out
    }

    func testTheGuidesAndLinesDrawTheOneKey() {
        let guide = CheatSheet.columns(DraftPanel.draftSections(style: .vim, editor: .normal, card: false))
        XCTAssertEqual(keyShapes(in: guide).count, 0, "a guide's keys are the one key")
        let line = Keycaps.line([.init(["lode", "lode"], "go"), .init(["esc"], "back")])
        XCTAssertEqual(keyShapes(in: line).count, 0)
        XCTAssertTrue(Keycaps.cap("A") is Key)
        let footer = OptionsCard.footerLine("⌫ back up    esc back")
        XCTAssertEqual(keyShapes(in: footer).count, 0)
        var keys = 0
        func count(_ view: NSView) {
            if view is Key {
                keys += 1
            }; view.subviews.forEach(count)
        }
        count(footer)
        XCTAssertEqual(keys, 2, "a footer's keys are drawn as keys")
    }

    func testNoSurfaceDrawsAKeyOfItsOwn() throws {
        let homes: Set = ["Key.swift", "Ceramic.swift", "Material.swift", "Row.swift"]
        let popup: Set = ["SettingsController.swift"]
        let readsAWord: Set = ["WebBar.swift", "CommandsBar.swift", "MeetingController.swift"]
        var offenders: [String] = []
        for (name, text) in try sources() where !homes.contains(name) {
            func has(_ pattern: String) -> Bool {
                text.range(of: pattern, options: .regularExpression) != nil
            }
            if has(#"Standing\(rest:\s*Ceramic\.Side\.(control|large)"#), !popup.contains(name) {
                offenders.append("\(name): stands a face on a key's side")
            }
            if has(#"CTLineDraw|CTLineCreate|KeyLegend\."#) {
                offenders.append("\(name): places a legend itself")
            }
            if has(#"setRole\(\s*\.key\b|attributes\(\s*\.key\b|in:\s*\.key\b|role:\s*\.key\b"#), !readsAWord.contains(name) {
                offenders.append("\(name): sets the key role")
            }
        }
        XCTAssertEqual(offenders, [], "draw a key with Key (Keycaps.cap, Keycaps.strokes), not a view of your own")
    }

    func testNoSourceWritesADoubleTapAsTwoKeys() throws {
        let hits = try offenders(#""lode",\s*"lode""#, in: Self.swiftFiles(under: Self.appSources))
        XCTAssertEqual(hits, [], "one key and ×2: double: true")
    }

    func testNoBareKeystrokeIsUppercasedForDisplay() throws {
        let allowed: [(file: String, snippet: String, why: String)] = [
            ("MeetingController.swift", "unit.uppercased()", "a countdown's unit (MIN), not a key"),
            ("SelectOverlay.swift", "label.uppercased()", "a hint is picked with Shift, so it wears capitals"),
            ("ClipboardStrip.swift", "\"⌥\") + label.uppercased()", "a chord: ⌥ then the letter as a capital"),
            ("ClipboardStrip.swift", "chord = label.uppercased()", "a chord: the letter after a modifier is a capital"),
            ("ClipboardStrip.swift", "\\(label.uppercased()), match", "what VoiceOver says"),
            ("ClipboardStrip.swift", "\\(label.uppercased()), clip", "what VoiceOver says"),
            ("ClipColor.swift", "s == s.uppercased()", "reading a colour, not drawing a key"),
            ("Vim.swift", "ch.uppercased()", "vim's case toggle on the text"),
            ("Vim.swift", "text.uppercased()", "vim's gU on the text"),
            ("Vim.swift", "Character($0.uppercased())", "vim's case toggle on the text"),
            ("Keys.swift", "key.uppercased()", "what a key types with shift: data the engine matches on"),
            ("CodeNamesCasing.swift", "$0.uppercased()", "UPPER_SNAKE for a name in code"),
            ("ClipTime.swift", "s.uppercased()", "reading a time"),
            ("MenuItems.swift", "char.uppercased()", "a menu shortcut's chord: modifiers, then a capital"),
            ("IntentChecker.swift", "w.uppercased()", "reading words"),
            ("EditorSession.swift", "word.uppercased()", "reading words"),
            ("EditorRegion.swift", "$0.uppercased()", "reading a region code"),
            ("EditorDiff.swift", "words[0].uppercased()", "reading words"),
        ]
        var unexplained: [String] = [], used = Set<Int>()
        let directories = [Self.appSources, Self.appSources.deletingLastPathComponent().appendingPathComponent("LodestarCore")]
        for directory in directories {
            for file in Self.swiftFiles(under: directory) {
                let text = try Self.code(String(contentsOf: file, encoding: .utf8))
                for line in text.components(separatedBy: "\n") where line.contains("uppercased()") {
                    let stripped = line.replacingOccurrences(of: #"(prefix\(1\)|first)\.uppercased\(\)"#, with: "",
                                                             options: .regularExpression)
                    guard stripped.contains("uppercased()") else { continue }
                    if let index = allowed.firstIndex(where: { $0.file == file.lastPathComponent && line.contains($0.snippet) }) {
                        used.insert(index)
                    } else {
                        unexplained.append("\(file.lastPathComponent): \(line.trimmingCharacters(in: .whitespaces))")
                    }
                }
            }
        }
        XCTAssertEqual(unexplained, [], "show a bare keystroke as typed, lowercase; or say why this is not one, above")
        let stale = allowed.indices.filter { !used.contains($0) }.map { allowed[$0].file + ": " + allowed[$0].snippet }
        XCTAssertEqual(stale, [], "an allowed use that no longer exists comes off the list")
    }

    func testKeysAreDrawnNotTyped() throws {
        let hits = try offenders(#"stringValue = "[^"]*(\besc [a-z]|⌫ [a-z]|⇥ [a-z]|⏎ [a-z]|↵|h j k l|lode [A-Z] )"#,
                                 in: surfaces())
        XCTAssertEqual(hits, [], "draw keys with Keycaps.line or a footer line")
    }

    private func flashLiterals() throws -> [(file: String, text: String)] {
        let regex = try NSRegularExpression(pattern: #"flash\("((?:[^"\\]|\\.)*)""#)
        var found: [(String, String)] = []
        for file in Self.swiftFiles(under: Self.appSources) {
            let text = try Self.code(String(contentsOf: file, encoding: .utf8))
            for match in regex.matches(in: text, range: NSRange(location: 0, length: (text as NSString).length)) {
                found.append((file.lastPathComponent, (text as NSString).substring(with: match.range(at: 1))))
            }
        }
        XCTAssertGreaterThan(found.count, 60, "the flashes were found")
        return found
    }

    func testEveryFlashSpeaksOneWay() throws {
        let marks: Set<Character> = ["✕", "⚠", "✓", "⌂", "◎", "⟲", "↺", "⤺", "☰"]
        var unmarked: [String] = [], lowercase: [String] = [], typed: [String] = [], timers: [String] = []
        for (file, literal) in try flashLiterals() {
            guard let first = literal.first else { continue }
            let where_ = "\(file): \(literal)"
            if !marks.contains(first) {
                unmarked.append(where_); continue
            }
            let rest = literal.dropFirst().drop { $0 == " " }
            if let letter = rest.first, letter.isLowercase {
                lowercase.append(where_)
            }
            let unbracketed = literal.replacingOccurrences(of: #"\[\]\]|\[[^\]]+\]"#, with: "", options: .regularExpression)
            if unbracketed.rangeOfCharacter(from: CharacterSet(charactersIn: "⌘⌃⌥⇧⏎↵⌫⇥")) != nil {
                typed.append(where_)
            }
            if literal.range(of: #"\b[0-9]+ ?s\b|see (the )?log"#, options: .regularExpression) != nil {
                timers.append(where_)
            }
        }
        XCTAssertEqual(unmarked, [], "open with a mark: ✕ refused, ⚠ needs you, ✓ done, ⌂ Keep, ◎ a breath, ⟲ ↺ ⤺ layout, ☰ the menu bar")
        XCTAssertEqual(lowercase, [], "the fact opens with a capital")
        XCTAssertEqual(typed, [], "write a key as [⌘], and it is drawn")
        XCTAssertEqual(timers, [], "no timer and no log on the glass")
    }

    func testLabelsAreNames() throws {
        let hits = try offenders(#"header: "[a-z]|smallLink\("[a-z]|RoomButton\(title: "[a-z]|GuideRow\((key|keys): [^\n]*label: "[a-z]|\brow\("[^"\n]*", "[a-z]|KeyRow\("[^"\n]*", "[a-z]|smallLink\([^\n]*"[a-z]"#,
                                 in: surfaces())
        XCTAssertEqual(hits, [], "capitalize it as a name")
        var words: [String] = []
        func read(_ view: NSView) {
            if let field = view as? NSTextField {
                words.append(field.stringValue)
            }
            view.subviews.forEach(read)
        }
        read(Keycaps.line([.init(["esc"], "back up")]))
        XCTAssertTrue(words.contains("Back up"), "a key's words are capitalized wherever they come from: \(words)")
    }

    func testNoTestWritesTheRealClipboard() throws {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" && $0.lastPathComponent != "DesignDriftTests.swift" }
        let hits = try offenders(#"NSPasteboard\.general\.(setString|clearContents|writeObjects|setData)"#, in: files)
        XCTAssertEqual(hits, [], "use a named pasteboard of the test's own")
    }

    func testEverythingThatLeavesTheProcessGoesThroughSystemEvents() throws {
        let files = Self.swiftFiles(under: Self.appSources).filter { $0.lastPathComponent != "SystemEvents.swift" }
        let hits = try offenders(
            #"\.post\(tap:|\.postToPid\(|NSPasteboard\.general|NSApp\.activate\(|\.activate\(options:|[A-Za-z0-9_)?]\.activate\(\)|CGWarpMouseCursorPosition|NSWorkspace\.shared\.open"#,
            in: files,
        )
        XCTAssertEqual(hits, [], "post, warp, open, paste and activate through SystemEvents")
    }

    func testAProcessThatActsOnTheMacStartsThroughSystemEvents() throws {
        let allowed: Set = ["main.swift", "UpdateController.swift", "SystemEvents.swift"]
        let files = Self.swiftFiles(under: Self.appSources).filter { !allowed.contains($0.lastPathComponent) }
        let hits = try offenders(#"(process|task)\.run\(\)"#, in: files)
        XCTAssertEqual(hits, [], "start it with SystemEvents.run")
    }

    func testThePersonsHomeIsReachedThroughPaths() throws {
        let allowed: Set = ["EditorModel.swift", "RepoNames.swift"]
        let files = Self.swiftFiles(under: Self.appSources).filter { !allowed.contains($0.lastPathComponent) }
        let hits = try offenders(#"homeDirectoryForCurrentUser|NSHomeDirectory\(\)"#, in: files)
        XCTAssertEqual(hits, [], "use Paths.userHome")
    }

    func testATestRunHoldsTheSystemBack() {
        XCTAssertTrue(TestRun.active)
        XCTAssertNotEqual(SystemEvents.pasteboard.name, NSPasteboard.general.name)
        XCTAssertFalse(Paths.data.path.hasPrefix(FileManager.default.homeDirectoryForCurrentUser.path),
                       "a test run keeps its data in a home of its own")
        let before = SystemEvents.heldBack
        SystemEvents.post(CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true), tap: .cghidEventTap)
        XCTAssertGreaterThanOrEqual(SystemEvents.heldBack, before + 1)
    }

    private static let fieldOffenders: [(String, String)] = [
        ("a bezel left on", #"\bisBezeled\s*=\s*true"#),
        ("a focus ring", #"focusRingType\s*=\s*\.(?:default|exterior)"#),
        ("a plain text field", #"\bNSTextField\(\s*\)|\bNSTextField\(frame:|NSSearchField\(|NSSecureTextField\("#),
        ("a plain text view", #"\bNSTextView\(\s*\)|\bNSTextView\(frame:"#),
    ]

    static func fieldsLeavingABezel(in text: String) -> [String] {
        var found: [String] = []
        let whole = NSRange(location: 0, length: (text as NSString).length)
        let borderless = try! NSRegularExpression(pattern: #"\b(\w+)\.isBordered\s*=\s*false"#)
        for match in borderless.matches(in: text, range: whole) {
            let receiver = (text as NSString).substring(with: match.range(at: 1))
            let isField = try! NSRegularExpression(
                pattern: #"(?:let|var)\s+"# + receiver + #"\b[^\n=]*=\s*(?:NSTextField|InputField|WellField)\((?!\s*(?:label|wrapping|string))"#,
            )
            guard isField.firstMatch(in: text, range: whole) != nil else { continue }
            let bare = try! NSRegularExpression(pattern: #"\b"# + receiver + #"\.isBezeled\s*=\s*false"#)
            if bare.firstMatch(in: text, range: whole) == nil {
                found.append(receiver)
            }
        }
        return found
    }

    func testNoTextFieldLeavesItsBezelOnOrDrawsAFocusRing() throws {
        var found: [String] = []
        for file in Self.swiftFiles(under: Self.appSources) where !Self.homes.contains(file.lastPathComponent) {
            let raw = try String(contentsOf: file, encoding: .utf8)
            if isDebugOnly(raw) {
                continue
            }
            let text = Self.code(raw)
            for (what, pattern) in Self.fieldOffenders {
                if what == "a plain text view", file.lastPathComponent == "DraftPanel.swift" {
                    continue
                }
                let regex = try NSRegularExpression(pattern: pattern)
                for match in regex.matches(in: text, range: NSRange(location: 0, length: (text as NSString).length)) {
                    found.append("\(file.lastPathComponent): \(what): \((text as NSString).substring(with: match.range))")
                }
            }
            for receiver in Self.fieldsLeavingABezel(in: text) {
                found.append("\(file.lastPathComponent): \(receiver) is borderless and still bezeled")
            }
        }
        XCTAssertEqual(found, [], "make it an InputField, set isBezeled = false, and focusRingType = .none")
    }

    func testTheFieldGuardCatchesWhatItNames() throws {
        let samples = ["field.isBezeled = true", "field.focusRingType = .default", "let field = NSTextField()",
                       "NSTextField(frame: .zero)", "let search = NSSearchField()", "let text = NSTextView()"]
        for sample in samples {
            let hit = try Self.fieldOffenders.contains { _, pattern in
                try NSRegularExpression(pattern: pattern)
                    .firstMatch(in: sample, range: NSRange(location: 0, length: (sample as NSString).length)) != nil
            }
            XCTAssertTrue(hit, "the guard misses: \(sample)")
        }
        for sample in ["field.focusRingType = .none", "let field = InputField()", "NSTextField(labelWithString: \"x\")",
                       "field.isBezeled = false", "let well = WellField(frame: .zero)"]
        {
            let hit = try Self.fieldOffenders.contains { _, pattern in
                try NSRegularExpression(pattern: pattern)
                    .firstMatch(in: sample, range: NSRange(location: 0, length: (sample as NSString).length)) != nil
            }
            XCTAssertFalse(hit, "the guard flags what a field does: \(sample)")
        }
        XCTAssertEqual(Self.fieldsLeavingABezel(in: "let field = InputField()\nfield.isBordered = false"), ["field"])
        XCTAssertEqual(Self.fieldsLeavingABezel(in: "let field = NSTextField()\nfield.isBordered = false\nfield.isBezeled = false"), [])
        XCTAssertEqual(Self.fieldsLeavingABezel(in: "let button = NSButton()\nbutton.isBordered = false"), [],
                       "a button's border is not a text field's bezel")
    }

    static let fieldHeightLiterals = #"(?:static\s+(?:let|var)\s+\w*[Ff]ield\w*\s*(?::\s*CGFloat)?\s*=\s*[0-9])|(?:[Ff]ield\w*[^\n]*(?:heightAnchor\.constraint\(equalToConstant:|height:)\s*[0-9])"#

    func testNoFieldHeightIsALiteralOffTheSizeTable() throws {
        let files = Self.swiftFiles(under: Self.appSources).filter { $0.lastPathComponent != "Geometry.swift" }
        XCTAssertEqual(try offenders(Self.fieldHeightLiterals, in: files), [],
                       "a field is BarTheme.fieldHeight (32), a bar's BarTheme.inputHeight (60), a band's BarTheme.bandHeight")
        for sample in ["private static let menuField: CGFloat = 40", "field.heightAnchor.constraint(equalToConstant: 36)",
                       "let field = NSRect(x: 0, y: 0, width: 10, height: 36)"]
        {
            XCTAssertNotNil(sample.range(of: Self.fieldHeightLiterals, options: .regularExpression), "the guard misses: \(sample)")
        }
        for sample in ["field.heightAnchor.constraint(equalToConstant: BarTheme.fieldHeight)",
                       "static let barHeight = BarTheme.bandHeight"]
        {
            XCTAssertNil(sample.range(of: Self.fieldHeightLiterals, options: .regularExpression), "flags the table: \(sample)")
        }
        XCTAssertEqual(BarTheme.fieldHeight, 32)
        XCTAssertEqual(BarTheme.inputHeight, 60)
        XCTAssertEqual(BarTheme.bandHeight, 40, "a field and its 4-point inset round it")
        XCTAssertEqual(ClipboardStrip.barHeight, BarTheme.bandHeight)
    }

    func testNoRoomShowsASystemControl() throws {
        let hits = try offenders(#"bezelStyle\s*=|checkboxWithTitle|radioButtonWithTitle|NSSwitch\("#,
                                 in: surfaces())
        XCTAssertEqual(hits, [], "draw it: RoomButton, RoomField, AccentSwitch, or a key")
    }

    private static let translucencyPatterns: [(String, String)] = [
        ("a view's alpha", #"\balphaValue\s*=(?!=)(?!\s*1(?:\.0+)?\s*(?:[;\n}]|$))"#),
        ("a layer's opacity", #"\.opacity\s*=(?!=)(?!\s*1(?:\.0+)?\s*(?:[;\n}]|$))"#),
    ]

    func testNoRowCardOrControlIsDrawnTranslucent() throws {
        var found: [String] = []
        for file in Self.swiftFiles(under: Self.appSources) {
            let raw = try String(contentsOf: file, encoding: .utf8)
            if isDebugOnly(raw) {
                continue
            }
            let text = Self.code(raw)
            for (what, pattern) in Self.translucencyPatterns {
                let regex = try NSRegularExpression(pattern: pattern)
                for match in regex.matches(in: text, range: NSRange(location: 0, length: (text as NSString).length)) {
                    let line = (text as NSString).substring(with: (text as NSString).lineRange(for: match.range))
                    found.append("\(file.lastPathComponent): \(what): \(line.trimmingCharacters(in: .whitespaces))")
                }
            }
        }
        XCTAssertEqual(found, [], "quiet ink, never a fade: draw it in BarTheme.secondaryColor, opaque")
    }

    func testTheTranslucencyGuardBites() throws {
        for sample in ["line.alphaValue = 0.45", "content.alphaValue = shown", "layer?.opacity = isEnabled ? 1 : 0.45",
                       "toggle.layer.opacity = 0.2", "view.alphaValue = 0"]
        {
            let hit = try Self.translucencyPatterns.contains { _, pattern in
                try NSRegularExpression(pattern: pattern)
                    .firstMatch(in: sample, range: NSRange(location: 0, length: (sample as NSString).length)) != nil
            }
            XCTAssertTrue(hit, "the guard misses: \(sample)")
        }
        for sample in ["view.alphaValue = 1", "layer.opacity = 1.0", "layer.shadowOpacity = Float(share)",
                       "if view.alphaValue == 0.45 {", "view.alphaValue = 1\n"]
        {
            let hit = try Self.translucencyPatterns.contains { _, pattern in
                try NSRegularExpression(pattern: pattern)
                    .firstMatch(in: sample, range: NSRange(location: 0, length: (sample as NSString).length)) != nil
            }
            XCTAssertFalse(hit, "the guard flags what is opaque: \(sample)")
        }
    }

    func testNothingOnAnySurfaceIsTranslucent() {
        var found: [String] = []
        var checked = 0
        func walkLayers(_ layer: CALayer, _ path: String, _ report: (String) -> Void) {
            if layer.opacity < 1 {
                report("\(path) layer at \(layer.opacity)")
            }
            for (index, sub) in (layer.sublayers ?? []).enumerated() {
                walkLayers(sub, "\(path)/\(index)", report)
            }
        }
        for picture in GallerySweep.pictures(where: { $0.level == 1 && !$0.receded }) {
            let shot = picture.shot, look = picture.look, root = picture.root
            let name = shot.name(in: look)
            func visit(_ view: NSView) {
                if GalleryHost.isSystemCaret(view) {
                    return
                }
                if !view.isHidden {
                    checked += 1
                    if view.alphaValue < 1 {
                        found.append("\(name): \(type(of: view)) at \(view.alphaValue)")
                    }
                    if let layer = view.layer, layer.opacity < 1 {
                        found.append("\(name): \(type(of: view)) layer at \(layer.opacity)")
                    }
                    if let layer = view.layer, !(view is NSScrollView), !(view is NSScroller) {
                        let theirs = Set(view.subviews.compactMap(\.layer).map(ObjectIdentifier.init))
                        for sub in layer.sublayers ?? [] where !theirs.contains(ObjectIdentifier(sub)) {
                            walkLayers(sub, "\(name): \(type(of: view))") { found.append($0) }
                        }
                    }
                }
                view.subviews.forEach(visit)
            }
            visit(root)
        }
        XCTAssertGreaterThan(checked, 10000, "every view of every surface was looked at")
        GallerySweep.expectNone(found, "nothing is drawn translucent: opaque, in the quiet ink")
    }

    private static let dotGlyphPatterns: [(String, String)] = [
        ("a dot glyph", #"[●⬤⏺◉⚫]"#),
        ("the old dot font", #"\bdotFont\b"#),
        ("a dot drawn by hand", #"radius:\s*BarTheme\.dotRadius"#),
    ]

    func testTheDotIsDrawnAndNeverAGlyph() throws {
        var found: [String] = []
        for file in Self.swiftFiles(under: Self.appSources) where file.lastPathComponent != "Row.swift" {
            let text = try Self.code(String(contentsOf: file, encoding: .utf8))
            for (what, pattern) in Self.dotGlyphPatterns {
                let regex = try NSRegularExpression(pattern: pattern)
                for match in regex.matches(in: text, range: NSRange(location: 0, length: (text as NSString).length)) {
                    found.append("\(file.lastPathComponent): \(what): \((text as NSString).substring(with: match.range))")
                }
            }
        }
        XCTAssertEqual(found, [], "a dot is RowDot (ink for the current choice or your own setting, quiet for a running app)")
        for sample in ["let dotLabel = NSTextField(labelWithString: \"●\")", "dotLabel.font = BarTheme.dotFont",
                       "let mark = \"⏺\"", "ToneView(fill: BarTheme.ink, radius: BarTheme.dotRadius)"]
        {
            let hit = try Self.dotGlyphPatterns.contains { _, pattern in
                try NSRegularExpression(pattern: pattern)
                    .firstMatch(in: sample, range: NSRange(location: 0, length: (sample as NSString).length)) != nil
            }
            XCTAssertTrue(hit, "the guard misses: \(sample)")
        }
        for sample in ["titleLine.addArrangedSubview(RowDot(.quiet))", "let separator = \" · \""] {
            let hit = try Self.dotGlyphPatterns.contains { _, pattern in
                try NSRegularExpression(pattern: pattern)
                    .firstMatch(in: sample, range: NSRange(location: 0, length: (sample as NSString).length)) != nil
            }
            XCTAssertFalse(hit, "the guard flags what draws the dot: \(sample)")
        }
        for picture in GallerySweep.pictures(where: { $0.level == 1 && !$0.receded }) {
            let shot = picture.shot, look = picture.look, root = picture.root
            func visit(_ view: NSView) {
                if let field = view as? NSTextField, field.stringValue.range(of: "[●⬤⏺◉⚫]", options: .regularExpression) != nil {
                    found.append("\(shot.name(in: look)): a field says \"\(field.stringValue)\"")
                }
                view.subviews.forEach(visit)
            }
            visit(root)
        }
        XCTAssertEqual(found, [])
    }
}
