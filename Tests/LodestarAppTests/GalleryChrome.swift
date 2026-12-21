import AppKit
@testable import lodestar
@testable import LodestarConfig
@testable import LodestarCore
@testable import LodestarDraft
@testable import LodestarEngine
@testable import LodestarNavigator
@testable import LodestarSettings
@testable import LodestarShell
@testable import LodestarText
import XCTest

enum GalleryChrome {
    private static func icon(_ path: String) -> NSImage? {
        FileManager.default.fileExists(atPath: path) ? NSWorkspace.shared.icon(forFile: path) : nil
    }

    static func pill(_ state: ModePill.State) throws -> (NSView, [AnyObject]) {
        var made: ModePill?
        return try withPresentationFrame(Stage.screen(1200, 800)) {
            try GalleryHost.surface(made: {
                made = ModePill()
                made?.show(state)
                return [made as Any as AnyObject]
            })
        }
    }

    static func meeting(startingIn offset: TimeInterval,
                        title: String = "Product sync") throws -> (NSView, [AnyObject])
    {
        try withPresentationFrame(Stage.screen(1200, 800)) {
            try GalleryHost.surface(made: { [MeetingController.preview(0, startingIn: offset, title: title)] },
                                    where: { $0 is KeyablePanel })
        }
    }

    static func draft(_ variant: Int) throws -> (NSView, [AnyObject]) {
        try withPresentationFrame(Stage.screen(1600, 1000)) {
            try GalleryHost.surface(made: { [DraftPanel.preview(variant)] })
        }
    }

    static func lens() throws -> (NSView, [AnyObject]) {
        try withPresentationFrame(Stage.screen(1600, 1000)) {
            try GalleryHost.surface(made: {
                let panel = DraftPanel()
                let text = "The quick brown fox jumps over the lazy dog, definately twice."
                var buffer = Draft.Buffer(text: text, cursor: 10)
                buffer.setCursor(10)
                let marked = (text as NSString).range(of: "definately")
                var view = DraftView(buffer: buffer, mode: .normal, editor: .normal, speech: nil,
                                     inputs: [], systemInput: nil,
                                     destination: ("Messages", icon("/System/Applications/Messages.app")), replacing: true,
                                     style: .vim)
                view.editorMarks = [marked]
                panel.show(view)
                return [panel]
            })
        }
    }

    private static func hud(_ show: @escaping (HUD) -> Void) throws -> (NSView, [AnyObject]) {
        var made: HUD?
        return try withPresentationFrame(Stage.screen(1400, 900)) {
            try GalleryHost.surface(made: {
                made = HUD()
                show(made!)
                return [made as Any as AnyObject]
            })
        }
    }

    static func coach(_ pair: Bool) throws -> (NSView, [AnyObject]) {
        try hud { hud in
            let notes = icon("/System/Applications/Notes.app").map { [$0] } ?? []
            let two = [icon("/System/Applications/Messages.app"), icon("/System/Applications/Mail.app")].compactMap(\.self)
            hud.showCoach(pair
                ? CoachCard.Offer(sentence: "Messages and Mail could stand side by side with one key", icons: two,
                                  name: "Messages and Mail", address: ["lode", "'", "W"],
                                  record: "You arrange them side by side about four times a week", accept: {}, decline: {})
                : CoachCard.Offer(sentence: "Notes could be one key away", icons: notes, name: "Notes",
                                  address: ["lode", "N"], record: "Searched 31 times across 6 weeks",
                                  accept: {}, decline: {}))
        }
    }

    static func starNote<Surface: AnyObject>(_ look: GalleryLook, over surface: (StarNote) -> Surface,
                                             window: (Surface) -> NSWindow,
                                             close: (Surface) -> Void) throws -> (NSView, [AnyObject])
    {
        try withPresentationFrame(Stage.screen(1400, 900)) {
            let note = StarNote()
            let kept = surface(note)
            defer { close(kept) }
            let host = window(kept)
            let windows = [host, note.panel]
            for window in windows {
                window.appearance = NSAppearance(named: look.appearance)
            }
            let whole = host.frame.union(note.panel.frame)
            let stage = NSView(frame: NSRect(origin: .zero, size: whole.size))
            for window in windows {
                let content = try XCTUnwrap(window.contentView)
                content.layoutSubtreeIfNeeded()
                let shot = GalleryRender.bitmap(of: content)
                let image = NSImage(size: content.bounds.size)
                image.addRepresentation(shot)
                let view = NSImageView(image: image)
                view.frame = window.frame.offsetBy(dx: -whole.minX, dy: -whole.minY)
                stage.addSubview(view)
            }
            let shown = GalleryHost.window(stage, size: whole.size, look: look)
            return (stage, [shown, note, kept])
        }
    }

    static func starNoteOnMeeting(_ look: GalleryLook) throws -> (NSView, [AnyObject]) {
        try starNote(look, over: { note in MeetingController.staged(startingIn: 0, starNote: note) },
                     window: { $0.chipWindow }, close: { $0.stopForTesting() })
    }

    static func starNoteOnCoach(_ look: GalleryLook) throws -> (NSView, [AnyObject]) {
        let notes = icon("/System/Applications/Notes.app").map { [$0] } ?? []
        return try starNote(look, over: { note in
            let hud = HUD()
            hud.starNote = note
            hud.showCoach(CoachCard.Offer(sentence: "Notes could be one key away", icons: notes, name: "Notes",
                                          address: ["lode", "N"], record: "Searched 31 times across 6 weeks",
                                          accept: {}, decline: {}))
            return hud
        }, window: { $0.window }, close: { $0.hide() })
    }

    static let wrappedRecord = CoachCard.record(from: "Activity Monitor and Brave Browser travel together 124×, 12 times more than chance")

    static func coachWrapped() throws -> (NSView, [AnyObject]) {
        try hud { hud in
            let two = [icon("/System/Applications/Utilities/Activity Monitor.app"),
                       icon("/Applications/Brave Browser.app") ?? icon("/Applications/Safari.app")
                           ?? icon("/System/Cryptexes/App/System/Applications/Safari.app")].compactMap(\.self)
            hud.showCoach(CoachCard.Offer(
                sentence: "Activity Monitor and Brave Browser could stand side by side with one key", icons: two,
                name: "Activity Monitor and Brave Browser", address: ["lode", "'", "W"],
                record: wrappedRecord, accept: {}, decline: {},
            ))
        }
    }

    static func note(_ text: String, icon named: String? = nil) throws -> (NSView, [AnyObject]) {
        try hud { $0.flash(text, icon: named.flatMap(icon)) }
    }

    static func voice(_ sentence: String, detail: String?, mark: Double? = nil) throws -> (NSView, [AnyObject]) {
        try hud { $0.showVoice(sentence: sentence, detail: detail, rows: [], owner: .flash, mark: mark) }
    }

    static func letters() throws -> (NSView, [AnyObject]) {
        try withPresentationFrame(Stage.screen(1400, 900)) {
            try GalleryHost.surface(made: {
                let board = LettersBoard()
                board.map = { starMap() }
                board.show()
                return [board]
            }, where: { $0 is KeyablePanel })
        }
    }

    static func map(trigger: Config.Trigger = .rightCommand) throws -> (NSView, [AnyObject]) {
        try hud { $0.showMap(starMap(trigger: trigger)) }
    }

    static func starMap(trigger: Config.Trigger = .rightCommand) -> StarMap {
        func app(_ name: String, _ path: String) -> StarMap.App {
            StarMap.App(.app(name), icon: icon(path))
        }
        func profile(_ name: String) -> StarMap.App {
            StarMap.App(.browserProfile(BrowserProfile(browser: .safari, display: name)),
                        icon: icon("/System/Cryptexes/App/System/Applications/Safari.app"))
        }
        let system = "/System/Applications"
        let apps: [String: [StarMap.App]] = [
            "t": [app("Terminal", "\(system)/Utilities/Terminal.app")], "f": [app("Finder", "/System/Library/CoreServices/Finder.app")],
            "n": [app("Notes", "\(system)/Notes.app")], "l": [app("Calendar", "\(system)/Calendar.app")],
            "m": [app("Mail", "\(system)/Mail.app"), app("Messages", "\(system)/Messages.app")],
            "s": [profile("Personal")], "w": [profile("Work")], "r": [app("Reminders", "\(system)/Reminders.app")],
            "p": [app("Proton Mail", "\(system)/Mail.app")], "g": [app("Woodsmoke", "\(system)/Maps.app")], "a": [app("Activity Monitor", "\(system)/Utilities/Activity Monitor.app")],
            "o": [app("Microsoft Outlook", "\(system)/Mail.app")], "d": [app("MongoDB Compass", "\(system)/Maps.app")],
            "c": [app("Calculator", "\(system)/Calculator.app"), app("Clock", "\(system)/Clock.app"), app("Contacts", "\(system)/Contacts.app")],
        ]
        return StarMap(names: StarMap.names(disabled: [], editor: true), apps: apps, trigger: trigger)
    }

    static let savedLayouts = [
        StarMap.Layout(path: "w", apps: ["Mail", "Notes"], latest: true),
        StarMap.Layout(path: "r", apps: ["Safari", "Terminal", "Calendar"]),
        StarMap.Layout(path: "t", apps: ["Terminal", "Terminal"]),
        StarMap.Layout(path: "m", apps: ["Messages"]),
        StarMap.Layout(path: "ga", apps: ["Mail", "Safari"]),
        StarMap.Layout(path: "gb", apps: ["Notes", "Safari"]),
    ]

    static func layouts(_ saved: [StarMap.Layout], deleting: Bool = false, note: String? = nil) throws -> (NSView, [AnyObject]) {
        let homes = ["Terminal": "/System/Applications/Utilities/Terminal.app",
                     "Safari": "/System/Cryptexes/App/System/Applications/Safari.app"]
        let map = StarMap.layouts(saved, deleting: deleting) { icon(homes[$0] ?? "/System/Applications/\($0).app") }
        return try hud {
            $0.showLayouts(map, sentence: StarMap.layoutsSentence(any: !saved.isEmpty, after: [], deleting: deleting, note: note))
        }
    }

    static func doorPanel(_ door: DoorKeys) throws -> (NSView, [AnyObject]) {
        try withPresentationFrame(Stage.screen(1400, 1000)) {
            try GalleryHost.surface(made: {
                let panel = DoorPanel()
                panel.show(door)
                return [panel]
            })
        }
    }

    static func everyKey() throws -> (NSView, [AnyObject]) {
        let apps = [
            GuideRow(key: "m", label: "Mail", icon: icon("/System/Applications/Mail.app")),
            GuideRow(key: "n", label: "Notes", icon: icon("/System/Applications/Notes.app")),
        ]
        return try withPresentationFrame(Stage.screen(1700, 1000)) {
            try GalleryHost.surface(made: {
                let sheet = CheatSheet()
                sheet.toggle(sections: { HotkeyEngine.everyKey(apps: apps) })
                return [sheet]
            })
        }
    }

    static func guide(withIcons: Bool) throws -> (NSView, [AnyObject]) {
        try hud { hud in
            if withIcons {
                hud.showGuide(keys: ["lode"], rows: [
                    GuideRow(key: "s", label: "Safari", icon: icon("/Applications/Safari.app")
                        ?? icon("/System/Cryptexes/App/System/Applications/Safari.app")),
                    GuideRow(key: "e", label: "Mail", icon: icon("/System/Applications/Mail.app")),
                    GuideRow(key: "n", label: "Notes", icon: icon("/System/Applications/Notes.app")),
                    GuideRow(key: "d", label: "→ a b"),
                ])
            } else {
                hud.showGuide(mark: .scroll, keys: ["lode", "`"], rows: [
                    GuideRow(key: "j k", label: "Down · up"), GuideRow(key: "d u", label: "Half-page down · up"),
                    GuideRow(key: "/", label: "Aim at a word"), GuideRow(keys: ["esc"], label: "Leave", lit: true),
                ])
            }
        }
    }

    static func feedback(_ index: Int) throws -> (NSView, [AnyObject]) {
        try withPresentationFrame(Stage.screen(1400, 900)) {
            try GalleryHost.surface(made: { [FeedbackController.preview(index)] },
                                    where: { $0 is KeyablePanel })
        }
    }

    static func walk(_ index: Int) throws -> (NSView, [AnyObject]) {
        var config = Config()
        config.graph = Stage.graph()
        return try withPresentationFrame(Stage.screen(1400, 900)) {
            try GalleryHost.surface(made: { [WalkController.preview(index, config: config)] })
        }
    }

    static var shots: [GalleryShot] {
        func chrome(_ surface: String, _ state: String, looks: [GalleryLook] = GalleryLook.all,
                    _ make: @escaping () throws -> (NSView, [AnyObject])) -> GalleryShot
        {
            var shot = GalleryShot(surface: surface, state: state, looks: looks) { _ in try make() }
            shot.trim = true
            return shot
        }
        func quietChip(_ surface: String, _ state: String,
                       _ make: @escaping () throws -> (NSView, [AnyObject])) -> GalleryShot
        {
            var shot = chrome(surface, state, make)
            shot.receded = true
            return shot
        }
        let slack = icon("/Applications/Safari.app") ?? icon("/System/Applications/Notes.app")
        func state(_ mode: ModePill.Mode, listening: Bool = false, text: String? = nil, anchored: String? = nil,
                   offer: ModePill.Offer? = nil) -> ModePill.State
        {
            ModePill.State(mode: mode, app: "Notes", icon: slack, listening: listening, text: text,
                           anchored: anchored, offer: offer)
        }
        return [
            chrome("pill", "scroll-standing") { try pill(state(.scroll)) },
            chrome("pill", "click-listening") { try pill(state(.click, listening: true)) },
            chrome("pill", "click-letters") {
                try pill(state(.click))
            },
            chrome("pill", "click-searching") {
                try pill(state(.click, listening: true, text: "pro"))
            },
            chrome("pill", "select-typing") { try pill(state(.select, listening: true, text: "thr")) },
            chrome("pill", "select-anchored") { try pill(state(.select, listening: true, anchored: "Threads")) },
            chrome("pill", "editor") { try pill(state(.editor)) },
            chrome("pill", "opening") { try pill(state(.opening)) },
            chrome("pill", "offer") {
                try pill(state(.scroll, offer: .init(key: "⏎", words: "Always scroll here", lit: true)))
            },
            chrome("meeting", "countdown-quiet") { try meeting(startingIn: 4 * 60) },
            chrome("meeting", "lit-now") { try meeting(startingIn: 0) },
            chrome("meeting", "door-seconds") { try meeting(startingIn: 45) },
            quietChip("meeting", "past") { try meeting(startingIn: -3 * 60) },
            chrome("meeting", "long-title") {
                try meeting(startingIn: 4 * 60,
                            title: "Quarterly planning review with the platform, design and finance leads")
            },
            chrome("draft", "speaking-ghost") { try draft(0) },
            chrome("draft", "editing-normal") { try draft(1) },
            chrome("draft", "editor-lens-marked") { try lens() },
            chrome("coach", "one-app") { try coach(false) },
            chrome("coach", "two-apps") { try coach(true) },
            chrome("coach", "record-wraps") { try coachWrapped() },
            GalleryShot(surface: "star-note", state: "meeting", looks: GalleryLook.all) { try starNoteOnMeeting($0) },
            GalleryShot(surface: "star-note", state: "coach", looks: GalleryLook.all) { try starNoteOnCoach($0) },
            chrome("note", "flash-fact-and-way") {
                try note("✕ No profile named Work in Brave\nTry [lode][,] to see the profiles")
            },
            chrome("note", "flash-with-icon") { try note("Undone", icon: "/System/Applications/Notes.app") },
            chrome("note", "flash-held-warning") { try note("⚠ Accessibility is off\nPress [lode][,] to turn it on") },
            chrome("note", "voice-lit-mark") {
                try voice("Lodestar 0.51.1 is on its way", detail: "Taking it now, 60% downloaded", mark: 0.6)
            },
            chrome("map", "right-command") { try map() },
            chrome("map", "windows") {
                var shown = starMap()
                shown.names.merge(StarMap.windowPlaces(["Mail", "Notes", "Safari"], disabled: [])) { kept, _ in kept }
                return try hud { $0.showMap(shown) }
            },
            chrome("map", "letters") { try letters() },
            chrome("map", "layouts") { try layouts(savedLayouts) },
            chrome("map", "layouts-none") { try layouts([]) },
            chrome("map", "layouts-deleting") { try layouts(savedLayouts, deleting: true) },
            chrome("map", "layouts-missed") {
                try layouts(savedLayouts, note: "✕ No layout on e yet\nHold Shift and press e to save one")
            },
            chrome("map", "left-command") { try map(trigger: .leftCommand) },
            chrome("door-keys", "click") { try doorPanel(.click) },
            chrome("door-keys", "scroll") { try doorPanel(.scroll) },
            chrome("door-keys", "keep") { try doorPanel(.keep) },
            chrome("door-keys", "select") { try doorPanel(.select) },
            chrome("cheatsheet", "star") { try everyKey() },
            chrome("guide", "chain-with-icons") { try guide(withIcons: true) },
            chrome("guide", "keys-no-icons-lit-row") { try guide(withIcons: false) },
            chrome("feedback", "writing") { try feedback(45) },
            chrome("feedback", "writing-reply-typed") { try feedback(48) },
            chrome("feedback", "saved-not-sent") { try feedback(46) },
            chrome("feedback", "thanks") { try feedback(47) },
            chrome("walk", "welcome-tiles-none-chosen") { try walk(0) },
            chrome("walk", "welcome-tile-chosen") { try walk(1) },
            chrome("walk", "permission") { try walk(2) },
            chrome("walk", "step") { try walk(5) },
            chrome("walk", "lesson-card") { try walk(10) },
        ]
    }
}
