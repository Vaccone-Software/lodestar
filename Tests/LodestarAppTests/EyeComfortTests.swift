import AppKit
@testable import lodestar
@testable import LodestarCore
@testable import LodestarShell
@testable import LodestarWindows
import XCTest

final class EyeComfortTests: XCTestCase {
    typealias RGB = Readability.RGB

    private let newYork = Coordinate(latitude: 40.7128, longitude: -74.0060)
    private let eastern = TimeZone(identifier: "America/New_York")!
    private let clock = VirtualClock(start: Date(timeIntervalSinceReferenceDate: 800_000_000))

    private var frame: NSRect?

    override func setUp() {
        frame = ActivePolicy.frameOverride
        ActivePolicy.frameOverride = Stage.screen
        off()
        GalleryLook.day.apply()
        Attention.key(at: .distantPast)
        drive(EyeComfortController.shared)
    }

    override func tearDown() {
        let controller = EyeComfortController.shared
        controller.configure(enabled: false)
        controller.now = Date.init
        controller.zone = { .current }
        controller.place = EyeComfortController.estimatedPlace
        controller.every = EyeComfortController.timer
        off()
        GalleryLook.reset()
        Accessibility.reset()
        Attention.key(at: .distantPast)
        ActivePolicy.frameOverride = frame
    }

    private func drive(_ controller: EyeComfortController) {
        let clock = clock
        controller.every = { seconds, work in
            var next: DispatchWorkItem?
            var stopped = false
            func schedule() {
                let item = DispatchWorkItem {
                    work()
                    if !stopped {
                        schedule()
                    }
                }
                next = item
                clock.clock.after(seconds, item)
            }
            schedule()
            return { stopped = true; next?.cancel() }
        }
    }

    private func drive(_ recess: Recess) {
        let clock = clock
        recess.now = { clock.now }
        recess.after = { seconds, work in
            let item = DispatchWorkItem(block: work)
            clock.clock.after(seconds, item)
            return { item.cancel() }
        }
    }

    private func turn(until done: @autoclosure () -> Bool) {
        for _ in 0 ..< 1000 where !done() {
            Stage.pump()
        }
    }

    private func off() {
        EyeComfortState.shared.set(enabled: false, level: 1)
    }

    private func on(_ level: Double) {
        EyeComfortState.shared.set(enabled: true, level: level)
    }

    private func rgb(_ color: NSColor, in name: NSAppearance.Name) -> RGB {
        var out = RGB(red: 0, green: 0, blue: 0)
        NSAppearance(named: name)!.performAsCurrentDrawingAppearance {
            let c = color.usingColorSpace(.sRGB)!
            out = RGB(red: Double(c.redComponent), green: Double(c.greenComponent), blue: Double(c.blueComponent))
        }
        return out
    }

    private func same(_ a: RGB, _ b: RGB, _ message: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(a.red, b.red, accuracy: 0.0005, message, file: file, line: line)
        XCTAssertEqual(a.green, b.green, accuracy: 0.0005, message, file: file, line: line)
        XCTAssertEqual(a.blue, b.blue, accuracy: 0.0005, message, file: file, line: line)
    }

    private func contrast(_ a: RGB, _ b: RGB) -> Double {
        Readability.contrast(a.luminance, b.luminance)
    }

    func testTheThemeReadsTheLevelFromOnePlace() throws {
        on(0.8)
        for (name, full) in [(NSAppearance.Name.aqua, Palette.clay), (.darkAqua, Palette.night)] {
            let steps = EyeComfort.steps(full, level: 0.8)
            XCTAssertEqual(try BarTheme.steps(for: XCTUnwrap(NSAppearance(named: name))), steps, "\(name.rawValue)")
            same(rgb(BarTheme.ink, in: name), steps.ink, "ink")
            same(rgb(BarTheme.secondaryColor, in: name), steps.quietInk, "quiet ink")
            same(rgb(BarTheme.paneFill, in: name), steps.pane, "pane")
            same(rgb(BarTheme.faceFill, in: name), steps.key, "key")
            same(rgb(BarTheme.sideFill, in: name), steps.side, "side")
            same(rgb(BarTheme.wellFill, in: name), steps.well, "well")
        }
        XCTAssertEqual(BarTheme.palette, EyeComfort.steps(Palette.clay, level: 0.8))
        same(rgb(BarTheme.accent, in: .aqua), BarTheme.palette.orange, "the orange")
        same(rgb(BarTheme.onAccent, in: .aqua), BarTheme.palette.letterOnOrange, "the letter on it")
        XCTAssertNotEqual(BarTheme.palette.pane, Palette.clay.pane, "and it is dimmer than clay")
    }

    func testNoSurfaceReadsAPaletteOrTheCurveItself() throws {
        let homes: Set = ["Ceramic.swift", "EyeComfortController.swift", "Recess.swift"]
        var found: [String] = []
        let patterns = [#"Palette\.(clay|night)\b"#, #"EyeComfort\.(steps|level)\("#, #"Receding\.inks"#, #"EyeComfortState"#]
        for file in DesignDriftTests.swiftFiles(under: DesignDriftTests.appSources) where !homes.contains(file.lastPathComponent) {
            let text = try DesignDriftTests.code(String(contentsOf: file, encoding: .utf8))
            for pattern in patterns {
                let regex = try NSRegularExpression(pattern: pattern)
                for match in regex.matches(in: text, range: NSRange(location: 0, length: (text as NSString).length)) {
                    found.append("\(file.lastPathComponent): \((text as NSString).substring(with: match.range))")
                }
            }
        }
        XCTAssertEqual(found, [], "a surface takes its colours from BarTheme, and the level lives where the palette is resolved")
    }

    func testOffIsExactlyOff() throws {
        on(0.8)
        EyeComfortState.shared.set(enabled: false, level: 0.8)
        XCTAssertEqual(EyeComfortState.shared.level, 1, "off is full level")
        for (name, full) in [(NSAppearance.Name.aqua, Palette.clay), (.darkAqua, Palette.night)] {
            XCTAssertEqual(try BarTheme.steps(for: XCTUnwrap(NSAppearance(named: name))), full, "\(name.rawValue) is the palette as it is")
        }
        let controller = EyeComfortController.shared
        controller.zone = { self.eastern }
        controller.place = { _ in self.newYork }
        controller.now = { self.night() }
        controller.configure(enabled: false)
        XCTAssertEqual(EyeComfortState.shared.level, 1, "the clock at midnight changes nothing while it is off")
        XCTAssertNil(controller.watchingEvery, "and nothing is watching")
        XCTAssertEqual(BarTheme.palette, Palette.clay)
        let pill = ModePill()
        drive(pill.recess)
        pill.recess.idle = 0
        pill.show(.init(mode: .scroll, app: "Notes", icon: nil, listening: false, text: nil))
        pill.recess.idled()
        XCTAssertFalse(pill.recess.receded)
        let mode = label("Scroll", in: pill.drawnRoot)
        same(rgb(mode.textColor ?? .clear, in: .aqua), Palette.clay.ink, "full ink")
        pill.hide()
    }

    private func night() -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = eastern
        return calendar.date(from: DateComponents(year: 2026, month: 10, day: 22, hour: 1, minute: 0))!
    }

    private func noon() -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = eastern
        return calendar.date(from: DateComponents(year: 2026, month: 10, day: 22, hour: 12))!
    }

    func testLodestarNeverLeavesTheMacsLook() throws {
        let controller = EyeComfortController.shared
        controller.zone = { self.eastern }
        controller.place = { _ in self.newYork }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = eastern
        for look in GalleryLook.all {
            look.apply()
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 80, height: 60), styleMask: [.borderless],
                                  backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            for hour in 0 ..< 24 {
                let instant = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 10, day: 21, hour: hour, minute: 30)))
                controller.now = { instant }
                controller.configure(enabled: true)
                controller.reevaluate()
                let dark = look == .night
                XCTAssertEqual(Tone.systemDark, dark, "\(look.name) at \(hour):30 is still the Mac's look")
                XCTAssertEqual(NSApplication.shared.appearance?.name, look.appearance, "the application's own look is untouched")
                XCTAssertEqual(window.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]), look.appearance,
                               "a window with no look of its own follows the Mac")
                XCTAssertEqual(BarTheme.palette.isDark, dark, "\(look.name) at \(hour):30: the palette is the Mac's look")
                XCTAssertEqual(BarTheme.steps(for: window.effectiveAppearance).isDark, dark)
            }
        }
        for name in ["EyeComfortController.swift", "Recess.swift"] {
            let text = DesignDriftTests.code((try? String(contentsOf: SourceTree.file(name),
                                                          encoding: .utf8)) ?? "")
            XCTAssertFalse(text.contains(".appearance ="), "\(name) never sets the look")
            XCTAssertFalse(text.contains("NSAppearance(named"), "\(name) never names one")
        }
    }

    func testBedtimeByDayIsTheLightLookDimmed() {
        GalleryLook.day.apply()
        let controller = EyeComfortController.shared
        controller.zone = { self.eastern }
        controller.place = { _ in self.newYork }
        controller.now = { self.night() }
        controller.configure(enabled: true)
        XCTAssertEqual(EyeComfortState.shared.level, 0.80, accuracy: 0.001)
        XCTAssertFalse(BarTheme.palette.isDark)
        XCTAssertLessThan(BarTheme.palette.pane.luminance, Palette.clay.pane.luminance)
    }

    func testTheLevelIsWorkedOutEveryFiveMinutesAndOnWakeClockAndZoneChanges() throws {
        let controller = EyeComfortController.shared
        var instant = noon(), tz = eastern, place = newYork
        controller.now = { instant }
        controller.zone = { tz }
        controller.place = { _ in place }
        controller.configure(enabled: true)
        XCTAssertEqual(controller.watchingEvery, 300, "a step every five minutes")
        XCTAssertEqual(EyeComfortState.shared.level, 1)

        instant = night()
        clock.advance(by: 299)
        XCTAssertEqual(EyeComfortState.shared.level, 1, "four minutes and 59 seconds in")
        clock.advance(by: 1)
        XCTAssertEqual(EyeComfortState.shared.level, 0.8, accuracy: 0.001, "at the five minute mark")
        instant = noon()
        clock.advance(by: 300)
        XCTAssertEqual(EyeComfortState.shared.level, 1, "and the next")

        instant = night()
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
        turn(until: EyeComfortState.shared.level != 1)
        XCTAssertEqual(EyeComfortState.shared.level, 0.8, accuracy: 0.001, "on waking")

        instant = noon()
        NotificationCenter.default.post(name: .NSSystemClockDidChange, object: nil)
        turn(until: EyeComfortState.shared.level == 1)
        XCTAssertEqual(EyeComfortState.shared.level, 1, "on a clock change")

        instant = night()
        NotificationCenter.default.post(name: .NSSystemClockDidChange, object: nil)
        turn(until: EyeComfortState.shared.level != 1)
        XCTAssertEqual(EyeComfortState.shared.level, 0.8, accuracy: 0.001, "night in New York again")
        tz = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
        place = Coordinate(latitude: 35.68, longitude: 139.65)
        NotificationCenter.default.post(name: .NSSystemTimeZoneDidChange, object: nil)
        turn(until: EyeComfortState.shared.level == 1)
        XCTAssertEqual(EyeComfortState.shared.level, 1, "on a zone change: it is the next morning there")
    }

    func testOnIsTheEveningLevelAndOffIsFull() {
        let controller = EyeComfortController.shared
        controller.zone = { self.eastern }
        controller.place = { _ in self.newYork }
        controller.now = { self.night() }
        controller.configure(enabled: true)
        XCTAssertEqual(EyeComfortState.shared.level, 0.8, accuracy: 0.001)
        controller.configure(enabled: false)
        XCTAssertEqual(EyeComfortState.shared.level, 1)
        XCTAssertEqual(BarTheme.palette, Palette.clay)
    }

    func testALevelStepRepaintsASurface() throws {
        GalleryLook.day.apply()
        let size = NSSize(width: 160, height: 100)
        let root = NSView(frame: NSRect(origin: .zero, size: size))
        _ = Ceramic.installPane(in: root, cornerRadius: BarTheme.surfaceRadius)
        let tone = ToneView(fill: BarTheme.paneFill)
        tone.frame = NSRect(x: 60, y: 30, width: 40, height: 40)
        root.addSubview(tone)
        let window = GalleryHost.window(root, size: size, look: .day)
        func pixel(_ x: CGFloat, _ y: CGFloat) throws -> RGB {
            let rep = GalleryRender.bitmap(of: root)
            let scale = CGFloat(rep.pixelsWide) / rep.size.width
            let c = try XCTUnwrap(rep.colorAt(x: Int(x * scale), y: Int(y * scale))?.usingColorSpace(.sRGB))
            return RGB(red: Double(c.redComponent), green: Double(c.greenComponent), blue: Double(c.blueComponent))
        }
        let before = try pixel(20, 20), beforeTone = try pixel(80, 50)
        XCTAssertEqual(before.red, Palette.clay.pane.red, accuracy: 0.012)
        let controller = EyeComfortController.shared
        controller.zone = { self.eastern }
        controller.place = { _ in self.newYork }
        controller.now = { self.night() }
        controller.configure(enabled: true)
        let dimmed = EyeComfort.steps(Palette.clay, level: 0.8).pane
        let after = try pixel(20, 20), afterTone = try pixel(80, 50)
        XCTAssertEqual(after.red, dimmed.red, accuracy: 0.012, "the pane is the dimmed pane")
        XCTAssertEqual(afterTone.red, dimmed.red, accuracy: 0.012, "and so is a layer that baked its colour")
        XCTAssertLessThan(after.red, before.red)
        XCTAssertLessThan(afterTone.red, beforeTone.red)
        withExtendedLifetime(window) {}
    }

    private func label(_ text: String, in root: NSView) -> NSTextField {
        func find(_ view: NSView) -> NSTextField? {
            if let field = view as? NSTextField, field.stringValue == text {
                return field
            }
            for sub in view.subviews {
                if let hit = find(sub) {
                    return hit
                }
            }
            return nil
        }
        return find(root)!
    }

    private func symbolTint(in root: NSView) -> NSColor {
        func find(_ view: NSView) -> NSColor? {
            if let image = view as? NSImageView, let tint = image.contentTintColor {
                return tint
            }
            for sub in view.subviews {
                if let hit = find(sub) {
                    return hit
                }
            }
            return nil
        }
        return find(root)!
    }

    private let scroll = ModePill.State(mode: .scroll, app: "Notes", icon: nil, listening: false, text: nil)

    func testThePillRecedesToItsFloorsAndComesBackAtOnce() throws {
        XCTAssertEqual(Receding.idleSeconds, 20)
        for level in [1.0, 0.96, 0.88, 0.80] {
            for look in GalleryLook.all {
                look.apply()
                on(level)
                let pill = ModePill()
                drive(pill.recess)
                pill.recess.idle = 0
                pill.show(scroll)
                let full = try BarTheme.steps(for: XCTUnwrap(NSAppearance(named: look.appearance)))
                let mode = label("Scroll", in: pill.drawnRoot), app = label("Notes", in: pill.drawnRoot)
                func inks() -> (ink: RGB, quiet: RGB, symbol: RGB) {
                    (rgb(mode.textColor ?? .clear, in: look.appearance), rgb(app.textColor ?? .clear, in: look.appearance),
                     rgb(symbolTint(in: pill.drawnRoot), in: look.appearance))
                }
                var now = inks()
                same(now.ink, full.ink, "\(look.name) \(level): full ink at first")
                same(now.quiet, full.quietInk, "quiet")
                same(now.symbol, full.ink, "the symbol takes the ink")

                pill.recess.idled()
                XCTAssertTrue(pill.recess.receded, "\(look.name) \(level)")
                now = inks()
                XCTAssertEqual(contrast(now.ink, full.pane), 7, accuracy: 0.01, "\(look.name) \(level): ink to 7")
                XCTAssertEqual(contrast(now.quiet, full.pane), 4.5, accuracy: 0.01, "quiet ink to 4.5")
                XCTAssertGreaterThanOrEqual(contrast(now.quiet, full.pane), 4.5, "never under the floor")
                XCTAssertGreaterThan(contrast(now.ink, full.pane), contrast(now.quiet, full.pane), "they keep their order")
                same(now.symbol, now.ink, "the symbol recedes with the ink")

                pill.show(.init(mode: .scroll, app: "Notes", icon: nil, listening: false, text: "word"))
                XCTAssertFalse(pill.recess.receded, "a change of state brings it back at once")
                XCTAssertEqual(rgb(label("word", in: pill.drawnRoot).textColor ?? .clear, in: look.appearance).luminance,
                               full.ink.luminance, accuracy: 1e-6)
                pill.recess.idled()
                XCTAssertTrue(pill.recess.receded)
                pill.recess.touch()
                XCTAssertFalse(pill.recess.receded, "a touch of the pointer or the keys sheet")
                same(rgb(label("word", in: pill.drawnRoot).textColor ?? .clear, in: look.appearance), full.ink, "full again")
                pill.hide()
            }
        }
    }

    func testAKeyBringsTheRecededPillBackAndAHoverDoesToo() throws {
        on(0.88)
        let pill = ModePill()
        drive(pill.recess)
        pill.recess.idle = 0
        pill.show(scroll)
        pill.recess.idled()
        XCTAssertTrue(pill.recess.receded)
        pill.recess.idle = 60
        Attention.key(at: clock.now)
        turn(until: !pill.recess.receded)
        XCTAssertFalse(pill.recess.receded, "a key anywhere Lodestar listens")

        pill.recess.idle = 0
        pill.recess.idled()
        XCTAssertTrue(pill.recess.receded)
        pill.recess.idle = 60
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 50, height: 50))
        let hover = RecessHover(view, recess: pill.recess)
        let event = try XCTUnwrap(NSEvent.enterExitEvent(with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: 0,
                                                         windowNumber: 0, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil))
        hover.mouseEntered(with: event)
        XCTAssertFalse(pill.recess.receded, "the pointer coming onto it")
        pill.hide()
    }

    func testALeftAlonePillRecedesByItselfUnlessAKeyWasPressed() {
        on(0.88)
        let pill = ModePill()
        drive(pill.recess)
        pill.show(scroll)
        clock.advance(by: 19)
        XCTAssertFalse(pill.recess.receded, "19 seconds alone")
        Attention.key(at: clock.now)
        clock.advance(by: 1)
        XCTAssertFalse(pill.recess.receded, "a key inside the window puts the count back")
        clock.advance(by: 18)
        XCTAssertFalse(pill.recess.receded, "38 seconds in, 19 after the key")
        clock.advance(by: 1)
        XCTAssertTrue(pill.recess.receded, "left alone for twenty seconds after the key")
        EyeComfortState.shared.set(enabled: false, level: 1)
        NotificationCenter.default.post(name: .eyeComfortDidChange, object: nil)
        turn(until: !pill.recess.receded)
        XCTAssertFalse(pill.recess.receded, "off puts it back at once")
        pill.hide()
    }

    func testIncreaseContrastKeepsEverythingAtFullInk() {
        on(0.88)
        Accessibility.increaseContrast = { true }
        let pill = ModePill()
        drive(pill.recess)
        pill.recess.idle = 0
        pill.show(scroll)
        pill.recess.idled()
        XCTAssertFalse(pill.recess.receded, "a Mac asked for more contrast never recedes")
        pill.hide()
    }

    func testTheChipRecedesAndTheDueMeetingBringsItBackAndALitOneNeverRecedes() throws {
        on(0.88)
        let controller = MeetingController.staged(startingIn: 4 * 60)
        defer { controller.unstage() }
        drive(controller.recess)
        controller.recess.touch()
        let root = controller.chipRoot
        XCTAssertEqual(controller.chipWords.first(where: { $0 == "Product sync" }), "Product sync")
        let full = BarTheme.palette
        let title = label("Product sync", in: root), detail = label("Zoom · 6 people", in: root)
        func inks() -> (ink: RGB, quiet: RGB) {
            (rgb(title.textColor ?? .clear, in: .aqua), rgb(detail.textColor ?? .clear, in: .aqua))
        }
        same(inks().ink, full.ink, "full ink")
        same(inks().quiet, full.quietInk, "full quiet ink")
        XCTAssertFalse(controller.chipLit)

        controller.recess.idle = 0
        controller.recess.idled()
        XCTAssertTrue(controller.recess.receded)
        var now = inks()
        XCTAssertEqual(contrast(now.ink, full.pane), 7, accuracy: 0.01)
        XCTAssertEqual(contrast(now.quiet, full.pane), 4.5, accuracy: 0.01)
        XCTAssertGreaterThan(contrast(now.ink, full.pane), contrast(now.quiet, full.pane))

        let start = try XCTUnwrap(controller.current).occurrence.start
        controller.advanceCountdown(now: start.addingTimeInterval(-30))
        XCTAssertTrue(controller.chipLit)
        XCTAssertFalse(controller.recess.receded, "a meeting becoming due is attention")
        controller.recess.idled()
        XCTAssertFalse(controller.recess.receded, "a lit chip never recedes")
        now = inks()
        same(now.ink, full.ink, "full ink")
    }
}
