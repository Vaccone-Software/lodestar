import AppKit
@testable import lodestar
@testable import LodestarConfig
@testable import LodestarNavigator
@testable import LodestarSettings
@testable import LodestarShell
@testable import LodestarWindows
import ObjectiveC
import XCTest

struct GalleryShot {
    let surface: String
    var state: String
    let looks: [GalleryLook]
    var trim = false
    var bySiblings = false
    var level = 1.0
    var receded = false
    let build: (GalleryLook) throws -> (view: NSView, keep: [AnyObject])

    func name(in look: GalleryLook) -> String {
        "\(surface)-\(state)-\(look.name)"
    }
}

enum GalleryBuilds {
    private struct Kept {
        let made: (view: NSView, keep: [AnyObject])
        let quiet: Bool
    }

    private nonisolated(unsafe) static var kept: [String: Kept] = [:]

    static func key(_ shot: GalleryShot, _ look: GalleryLook) -> String {
        let eye = EyeComfortState.shared
        return "\(shot.name(in: look))|\(eye.enabled)|\(eye.level)"
    }

    static func built(_ shot: GalleryShot, in look: GalleryLook,
                      drawing: Bool = false) throws -> (view: NSView, keep: [AnyObject])
    {
        guard NSApplication.shared.appearance?.name == look.appearance else { return try shot.build(look) }
        let key = key(shot, look)
        if let entry = kept[key], entry.made.view.window != nil, entry.quiet || !drawing {
            return entry.made
        }
        let before = Set(NSApplication.shared.windows.map(ObjectIdentifier.init))
        let made = try shot.build(look)
        let quiet = isQuiet(made)
        if quiet || !drawing {
            for window in NSApplication.shared.windows where !before.contains(ObjectIdentifier(window)) && window.appearance == nil {
                window.appearance = NSAppearance(named: look.appearance)
            }
            kept[key] = Kept(made: made, quiet: quiet)
        }
        return made
    }

    static func isQuiet(_ made: (view: NSView, keep: [AnyObject])) -> Bool {
        let windows = [made.view.window] + made.keep.map { $0 as? NSWindow }
        return !windows.contains { $0?.firstResponder is NSText }
    }

    static func discard() {
        kept = [:]
    }
}

extension GalleryShot {
    func built(in look: GalleryLook, drawing: Bool = false) throws -> (view: NSView, keep: [AnyObject]) {
        try GalleryBuilds.built(self, in: look, drawing: drawing)
    }
}

enum DisplayScale {
    private nonisolated(unsafe) static var pinned = false
    private nonisolated(unsafe) static var nativeKey = 0

    static func keepNative(_ window: NSWindow) {
        objc_setAssociatedObject(window, &nativeKey, true, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    static func pin() {
        guard !pinned, let method = class_getInstanceMethod(NSWindow.self, #selector(getter: NSWindow.backingScaleFactor))
        else { return }
        pinned = true
        let scale = GalleryRender.scale
        typealias Getter = @convention(c) (AnyObject, Selector) -> CGFloat
        let original = unsafeBitCast(method_getImplementation(method), to: Getter.self)
        let block: @convention(block) (NSWindow) -> CGFloat = { window in
            objc_getAssociatedObject(window, &nativeKey) != nil
                ? original(window, #selector(getter: NSWindow.backingScaleFactor)) : scale
        }
        method_setImplementation(method, imp_implementationWithBlock(block))
    }
}

enum GalleryHost {
    static func window(_ content: NSView, size: NSSize, look: GalleryLook) -> NSWindow {
        DisplayScale.pin()
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: look.appearance)
        window.isReleasedWhenClosed = false
        content.frame = NSRect(origin: .zero, size: size)
        content.autoresizingMask = [.width, .height]
        window.contentView = content
        return window
    }

    static func pane(size: NSSize, fill pane: CeramicPane.Fill = .pane, look: GalleryLook,
                     _ fill: (NSView) -> Void) -> NSWindow
    {
        let root = NSView(frame: NSRect(origin: .zero, size: size))
        Ceramic.installPane(in: root, cornerRadius: BarTheme.surfaceRadius, fill: pane)
        fill(root)
        return window(root, size: size, look: look)
    }

    static func windows(made body: () -> Void) -> [NSWindow] {
        let before = Set(NSApplication.shared.windows.map(ObjectIdentifier.init))
        body()
        return NSApplication.shared.windows.filter { !before.contains(ObjectIdentifier($0)) }
    }

    static func drain(limit: TimeInterval = 30, now: () -> Date = { Date() }) {
        let deadline = now().addingTimeInterval(limit)
        var idle = 0
        while idle < 2, now() < deadline {
            idle = CFRunLoopRunInMode(.defaultMode, 0, true) == .handledSource ? 0 : idle + 1
        }
    }

    static func layOut(_ view: NSView) {
        view.window?.contentView?.layoutSubtreeIfNeeded()
        view.layoutSubtreeIfNeeded()
    }

    static func isSystemCaret(_ view: NSView) -> Bool {
        let name = String(describing: type(of: view))
        return name.hasPrefix("NSTextInsertionIndicator") || name.hasPrefix("NSTextIndicatorOverlay")
    }

    static func appearance(of windows: [NSWindow]) -> Int {
        var hasher = Hasher()
        hasher.combine(windows.count)
        func visit(_ view: NSView) {
            if isSystemCaret(view) {
                return
            }
            hasher.combine(ObjectIdentifier(type(of: view)))
            hasher.combine(view.frame.origin.x)
            hasher.combine(view.frame.origin.y)
            hasher.combine(view.frame.size.width)
            hasher.combine(view.frame.size.height)
            hasher.combine(view.isHidden)
            if let field = view as? NSTextField {
                hasher.combine(field.attributedStringValue.string)
                hasher.combine(field.font?.fontName)
            } else if let image = view as? NSImageView {
                hasher.combine(image.image != nil)
            } else if let text = view as? NSTextView {
                hasher.combine(text.string)
            }
            view.subviews.forEach(visit)
        }
        for window in windows {
            hasher.combine(window.frame.origin.x)
            hasher.combine(window.frame.origin.y)
            hasher.combine(window.frame.size.width)
            hasher.combine(window.frame.size.height)
            window.contentView.map(visit)
        }
        return hasher.finalize()
    }

    @discardableResult
    static func settle(_ windows: () -> [NSWindow], landed: () -> Bool = { true }, rounds: Int = 3,
                       limit: TimeInterval = 10, now: () -> Date = { Date() }) -> Bool
    {
        let deadline = now().addingTimeInterval(limit)
        var last = appearance(of: windows())
        var quiet = 0
        while quiet < rounds {
            guard now() < deadline else { return false }
            drain(limit: max(0.1, deadline.timeIntervalSince(now())), now: now)
            let shown = windows()
            for window in shown {
                window.contentView?.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
            }
            let seen = appearance(of: shown)
            quiet = seen == last && landed() ? quiet + 1 : 0
            last = seen
        }
        return true
    }

    static func landed(_ kept: [AnyObject]) -> Bool {
        !kept.contains { ($0 as? FeedbackController)?.isSending == true }
    }

    @discardableResult
    static func settle(_ views: NSView...) -> Bool {
        settle { views.compactMap(\.window) }
    }

    @discardableResult
    static func settle(_ windows: NSWindow...) -> Bool {
        settle { windows }
    }

    static func surface(made body: () -> [AnyObject],
                        where match: (NSWindow) -> Bool = { _ in true },
                        frame: NSRect? = nil) throws -> (NSView, [AnyObject])
    {
        DisplayScale.pin()
        let before = Set(NSApplication.shared.windows.map(ObjectIdentifier.init))
        func made() -> [NSWindow] {
            NSApplication.shared.windows.filter { !before.contains(ObjectIdentifier($0)) }
        }
        func drawn(_ window: NSWindow) -> Bool {
            match(window) && window.frame.width > 0 && window.frame.height > 0 && window.contentView != nil
        }
        let kept = body()
        let deadline = Date().addingTimeInterval(10)
        while !made().contains(where: drawn), Date() < deadline {
            drain(limit: 10)
        }
        settle(made, landed: { landed(kept) })
        let windows = made()
        windows.forEach { $0.orderOut(nil) }
        let panel = try XCTUnwrap(windows.filter(match).max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height },
                                  "the surface made a window")
        if let frame {
            panel.setPaneFrame(frame, display: false)
        }
        return try (XCTUnwrap(panel.contentView), kept + [panel])
    }
}

enum GalleryKeys {
    static let legends = ["a", "e", "g", "s", "y", "A", "⏎", "⇧", "1", "9", "esc", "⌘K", "tab", "⌫", "↑", "space", "lode",
                          "'", "`", ";", "/", ".", ",", "-", "="]

    static func row(_ legends: [String], configure: (Key) -> Void = { _ in }) -> (NSStackView, [Key]) {
        let keys = legends.map { legend -> Key in
            let key = Key(legend)
            configure(key)
            return key
        }
        let stack = NSStackView(views: keys)
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = Grid.close
        stack.translatesAutoresizingMaskIntoConstraints = false
        return (stack, keys)
    }

    static func caption(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.setRole(.meta)
        label.textColor = BarTheme.secondaryColor
        return label
    }

    static func sheet(look: GalleryLook) -> (NSWindow, [AnyObject]) {
        let size = NSSize(width: 1120, height: 900)
        var keys: [Key] = []
        let window = GalleryHost.pane(size: size, look: look) { root in
            let column = NSStackView()
            column.orientation = .vertical
            column.alignment = .leading
            column.spacing = Grid.part
            column.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(column)
            NSLayoutConstraint.activate([
                column.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: Grid.section),
                column.topAnchor.constraint(equalTo: root.topAnchor, constant: Grid.section),
            ])
            func line(_ title: String, _ legends: [String], _ configure: @escaping (Key) -> Void = { _ in }) {
                column.addArrangedSubview(caption(title))
                let (stack, made) = row(legends, configure: configure)
                keys += made
                column.addArrangedSubview(stack)
            }
            func group(_ title: String, _ views: [NSView], spacing: CGFloat = Grid.section) {
                column.addArrangedSubview(caption(title))
                let stack = NSStackView(views: views)
                stack.orientation = .horizontal
                stack.alignment = .centerY
                stack.spacing = spacing
                stack.translatesAutoresizingMaskIntoConstraints = false
                column.addArrangedSubview(stack)
            }
            line("standard, 24 tall: resting", legends)
            line("lit", legends) { $0.state = .lit }
            line("quiet: no face, a hairline, quiet ink", legends) { $0.state = .quiet }

            let figures = ["7", "3", "10"]
            let large = [KeyState.resting, .lit, .quiet].flatMap { state in
                figures.map { figure -> Key in
                    let key = Key(figure, size: .large, state: state)
                    keys.append(key)
                    return key
                }
            }
            group("large, 36 tall: resting, lit, quiet", large, spacing: Grid.close)

            let sequence = Keycaps.strokes(["e", "p"])
            let launcher = Keycaps.strokes(["lode", "e", "p"])
            let double = Keycaps.strokes(["lode"], double: true)
            let litDouble = Keycaps.strokes(["lode"], double: true, lit: true)
            let chords = ["⌘K", "⌥J", "⌥⇧⌘V", "⇧A"].map { Key($0) }
            keys += chords
            let alternatives = KeyStrokes(groups: [["h"], ["j"], ["k"], ["l"]])
            let ways = KeyStrokes(groups: [["z", "o"], ["z", "c"]])
            keys += [sequence, launcher, double, litDouble, alternatives, ways].flatMap(\.caps)
            group("a sequence: a key a keystroke, 4 apart · a double tap: one key and ×2",
                  [sequence, launcher, double, litDouble] as [NSView], spacing: Grid.section)
            group("a chord is one key, as macOS writes it · alternatives and ways stand 8 apart",
                  chords + [alternatives, ways] as [NSView], spacing: Grid.section)

            column.addArrangedSubview(caption("on the chosen row, the slab"))
            let chosen = ListRow(height: BarTheme.rowHeight)
            chosen.choose(true)
            column.addArrangedSubview(chosen)
            let (onRow, made) = row(legends)
            let enter = Key("⏎")
            enter.lit = true
            keys += made + [enter]
            chosen.setTrailing([onRow, enter])
            chosen.widthAnchor.constraint(equalToConstant: 1070).isActive = true

            column.addArrangedSubview(caption("a keyboard row, as the walk draws it: each key as wide as what it says"))
            let board = ["fn", "⌃", "⌥", "⌘", "space", "⌘", "⌥"].map { Key($0) }
            board[4].lit = true
            board[5].lit = true
            keys += board
            let boardRow = NSStackView(views: board)
            boardRow.orientation = .horizontal
            boardRow.alignment = .centerY
            boardRow.spacing = Grid.close
            column.addArrangedSubview(boardRow)

            column.addArrangedSubview(caption("a key named in a sentence: ◎ Layout jk saved · ✕ No app on e q yet · Press a, and the newest pastes"))
        }
        return (window, [window] + keys)
    }

    static var shots: [GalleryShot] {
        [GalleryShot(surface: "keycaps", state: "all", looks: GalleryLook.all) { look in
            let (window, keep) = sheet(look: look)
            return (window.contentView!, keep)
        }]
    }
}

final class GalleryWorld {
    let directory: URL
    let model: WindowModel
    let hud = HUD()
    let actions: Actions
    let appIndex = AppIndex()

    init(model: WindowModel = WindowModel()) {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("lodestar-gallery-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.model = model
        let parking = ParkingLot(mover: AXMover(), bounds: { [Stage.screen] })
        let layout = LayoutController(model: model, parking: parking, mover: AXMover())
        actions = Actions(model: model, parking: parking, layout: layout, appIndex: appIndex,
                          store: SealedFixture.stateStore(directory.appendingPathComponent("state.json")), hud: hud)
        let boosts = ["com.apple.Safari": 9.0, "com.apple.mail": 8, "com.apple.Notes": 7, "com.apple.MobileSMS": 6,
                      "com.apple.iCal": 5, "com.apple.Terminal": 4, "com.apple.systempreferences": 3]
        appIndex.usageBoost = { boosts[$0 ?? ""] ?? 0 }
        appIndex.refresh()
    }

    deinit { try? FileManager.default.removeItem(at: directory) }
}

enum GalleryLauncher {
    static let addresses = ["safari": ["s"], "mail": ["e", "p"], "notes": ["n"], "messages": ["m"], "calendar": ["c"],
                            "terminal": ["t"], "system settings": ["g", "s"]]

    static func find<T: NSView>(_ type: T.Type, in view: NSView?, where match: (T) -> Bool = { _ in true }) -> T? {
        guard let view else { return nil }
        if let hit = view as? T, match(hit) {
            return hit
        }
        for sub in view.subviews {
            if let hit = find(type, in: sub, where: match) {
                return hit
            }
        }
        return nil
    }

    static func bar(query: String, chosen: Int, look _: GalleryLook) throws -> (NSView, [AnyObject]) {
        try withPresentationFrame(Stage.screen) { try barSurface(query: query, chosen: chosen) }
    }

    private static func barSurface(query: String, chosen: Int) throws -> (NSView, [AnyObject]) {
        let world = GalleryWorld()
        var made: SearcherController?
        let panels = GalleryHost.windows {
            made = SearcherController(appIndex: world.appIndex, actions: world.actions, model: world.model)
            made?.graphAddress = { addresses[$0] }
            made?.show()
        }
        let searcher = try XCTUnwrap(made)
        let panel = try XCTUnwrap(panels.first(where: { $0 is KeyablePanel }), "the launcher's panel")
        panel.orderOut(nil)
        if !query.isEmpty, let field = find(NSTextField.self, in: panel.contentView, where: { $0.isEditable }) {
            field.stringValue = query
            field.currentEditor()?.selectedRange = NSRange(location: (query as NSString).length, length: 0)
            searcher.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
        }
        for _ in 0 ..< chosen {
            let field = find(NSTextField.self, in: panel.contentView, where: { $0.isEditable })
            _ = try searcher.control(XCTUnwrap(field), textView: NSTextView(),
                                     doCommandBy: #selector(NSResponder.moveDown(_:)))
        }
        GalleryHost.settle(panel)
        return try (XCTUnwrap(panel.contentView), [searcher, world, panel])
    }

    static let letters: [(letters: [String], target: GraphTarget)] = [
        (["s"], .app("Safari")), (["m"], .app("Messages")), (["e", "p"], .app("Mail")), (["n"], .app("Notes")),
        (["c"], .app("Calendar")),
    ]

    static func letterBar(_ asked: [String]) throws -> (NSView, [AnyObject]) {
        try withPresentationFrame(Stage.screen) {
            let world = GalleryWorld()
            var made: SearcherController?
            let panels = GalleryHost.windows {
                made = SearcherController(appIndex: world.appIndex, actions: world.actions, model: world.model)
                made?.chainsTo = { target in letters.filter { $0.target == target }.map(\.letters) }
                made?.targetAt = { asked in letters.first { $0.letters == asked }?.target }
                made?.showLetter(asked, opens: true) {}
            }
            let searcher = try XCTUnwrap(made)
            let panel = try XCTUnwrap(panels.first(where: { $0 is KeyablePanel }), "the launcher's panel")
            panel.orderOut(nil)
            GalleryHost.settle(panel)
            return try (XCTUnwrap(panel.contentView), [searcher, world, panel])
        }
    }

    static var shots: [GalleryShot] {
        func bar(_ state: String, query: String, chosen: Int) -> GalleryShot {
            GalleryShot(surface: "launcher", state: state, looks: GalleryLook.all) { look in
                try Self.bar(query: query, chosen: chosen, look: look)
            }
        }
        return [
            bar("results-second-chosen", query: "", chosen: 1),
            bar("results-first-chosen", query: "", chosen: 0),
            bar("typed-ma", query: "ma", chosen: 0),
            bar("no-match", query: "zzq", chosen: 0),
            GalleryShot(surface: "letter", state: "free", looks: GalleryLook.all) { _ in try letterBar(["t"]) },
            GalleryShot(surface: "letter", state: "taken", looks: GalleryLook.all) { _ in try letterBar(["m"]) },
        ]
    }
}
