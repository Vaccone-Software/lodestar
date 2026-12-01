import AppKit
import LodestarCore
import Stoic

/// The settings window: `SettingsModel` (LodestarCore) decides what exists
/// and what the keys mean; this draws it and translates. One keyable glass
/// window, born centered every time. It opens on the overview: the nine
/// places on a ring around the mark, each with its picture and one line
/// saying what that part of Lodestar is doing. A digit opens a place from
/// anywhere; a place is its picture and sentence on the left and its rows,
/// grouped under headers, on the right, each wearing the letter the catalog
/// gave it. `/` searches, escape steps back one level: a page to its place,
/// a place to the overview, the overview to closed. Every write goes
/// through the same pruning path ⌘K uses, and the tables' add grammars
/// pick from ground truth wherever the machine knows the answer better.
final class SettingsController: NSObject, NSTextFieldDelegate {
    /// The window's keys live on the sheet: ? asks the engine for it, and
    /// escape takes the sheet down before it closes the window.
    var dismissSheet: () -> Bool = { false }

    var config = Config() {
        didSet { if panel.isVisible { render() } }
    }

    // Wired by the app delegate.
    /// Write one config value at a dotted path. Returns an error, or nil.
    var apply: ((String, ConfigValue) -> String?)?
    /// Free-table entry edits, batched into one write: removals first,
    /// then sets, each addressed by path components — a key holding dots
    /// (a bundle id, a route pattern) cannot ride a dotted string.
    var applyEntries: (([[String]], [([String], ConfigValue)]) -> String?)?
    var machineState: () -> SettingsModel.MachineState = { .init() }
    /// The letters' edits, made the way ⌘K makes them: a chain removed, or
    /// letters bound to an app. Returns a problem, or nil.
    var editLetters: ((_ remove: [String]?, _ add: (letters: [String], app: String)?) -> String?)?
    /// The Mac's folder panel, opened at a folder: the one chosen, or nil
    /// when it was cancelled. A seam, so a test answers in its place.
    var chooseFolder: (URL) -> URL? = { start in
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = start
        panel.prompt = "Choose"
        SystemEvents.activateLodestar()
        return panel.runModal() == .OK ? panel.url : nil
    }
    /// The machine's calendars and accounts, once access is granted.
    var calendarChoices: () -> [String] = { [] }
    /// A bundle identifier's human name and icon, for the app lists: an
    /// app is shown as people know it, never by its identifier.
    var appDisplayName: (String) -> String? = { _ in nil }
    var appIcon: (String) -> NSImage? = { _ in nil }
    /// The doctor's findings, rendered beside the rows that fix them.
    var problems: () -> [String] = { [] }
    /// The boards the Keyboards page can speak for: attached right now by
    /// the roster, plus any the config has declared keys for. Its own
    /// closure rather than a field of the machine state, because the
    /// machine state is memoized and this must never be.
    var attachedKeyboards: () -> [SettingsModel.Keyboard] = { [] }
    /// The mice and apps the Mice group can speak for, ticked or heard, and
    /// whether each is here: asked on every render and never memoized, for
    /// the same reason.
    var heardWheels: () -> [SettingsModel.Wheel] = { [] }
    /// The sources whose wheels are turning now, by id: their rows are lit.
    var litWheels: () -> Set<String> = { [] }
    /// The Input place is on screen or it is not: the mice are listened for
    /// only while it is, so that the group can list them and light the one
    /// whose wheel turns.
    var miceShowing: (Bool) -> Void = { _ in }
    /// Running apps, for the clipboard exclusion picker.
    var appChoices: () -> [(name: String, bundleID: String)] = { [] }
    /// A row's verb that is not a config write: a permission's pane, a
    /// record deleted. Wired by the app delegate.
    var perform: (String) -> Void = { _ in }
    /// ⌘Z and ⇧⌘Z: the window's own last change, undone and made again.
    var undo: () -> Bool = { false }
    var redo: () -> Bool = { false }
    /// A question in plain words, answered with the name of the row it
    /// means, or nil. Apple's on-device model where macOS 26 has it.
    var ask: ((String, [SettingsModel.Section], @escaping (String?) -> Void) -> Void)?

    private let panel = KeyablePanel(
        contentRect: BarTheme.unplaced,
        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    private let root = NSView()

    private var sections: [SettingsModel.Section] = []
    /// Where the window is and who has its keys, moved only by `send`:
    /// every move to another place rebuilds the focus, so no list, arm,
    /// question or edit outlives the place it was made in.
    private var nav = SettingsModel.Navigation()
    private func send(_ event: SettingsModel.NavigationEvent) {
        if case .to(let next, _) = SettingsModel.transition(from: nav, on: event) { nav = next }
    }
    /// The place open, or the place a page returns to; nil on the overview.
    private var place: Int? { nav.place }
    /// Where a page returns to: the place it was opened from.
    private var pageReturn: Int? {
        if case .page(_, let returnTo) = nav.location { return returnTo }
        return nil
    }
    /// A destructive row's verb, waiting for its letter a second time.
    private var armedAction: Int? {
        if case .armed(let action) = nav.focus { return action }
        return nil
    }
    /// The row a search landed on, and the place and page it is on: it
    /// wears the accent's border there, and only there, until the next key
    /// or click.
    private var landed: (place: Int?, page: String?, row: Int)?
    /// The landed row, when it is on what is showing.
    private var landedRow: Int? {
        guard let landed, landed.place == place, landed.page == openPage else { return nil }
        return landed.row
    }
    /// The model's answer for the query standing in the field.
    private var suggestion: SettingsModel.Hit?
    private var asking: Bool { nav.asking }
    private var layer: SettingsModel.Layer { nav.layer }
    private var labeled: [String: Int] = [:]
    private var rowViews: [Int: NSView] = [:]
    private var fields: [Int: NSTextField] = [:]
    private var popups: [Int: NSPopUpButton] = [:]
    /// The switches, kept across renders by their config path. A render
    /// rebuilds every control, and a switch rebuilt mid-slide arrived at
    /// rest before the eye saw it move; the same view survives instead,
    /// and only its state is told.
    private var switches: [String: AccentSwitch] = [:]
    private var recycledSwitches: [String: AccentSwitch] = [:]
    /// Every editable field on screen, for first-responder tracking: a
    /// field entered by mouse must enter the editing layer exactly as one
    /// entered by letter does, or arrows die in it.
    private var editableFields: [NSTextField] = []
    private var searchField: NSTextField?
    private var hits: [SettingsModel.Hit] = []
    private var hitSelection = 0
    private var hitsStack: NSStackView?
    private var highlightRow: Int?
    private var placeViews: [NSView] = []
    /// The add-bars' live inputs, keyed by table kind.
    private var addInputs: [String: NSControl] = [:]
    /// The bars themselves, so focus anywhere inside one reads as editing.
    private var addBars: [NSView] = []
    /// The entry rendered as inline fields instead of text. Its add bar
    /// is editing it: Add then replaces it, which is what lets a rename be
    /// one gesture.
    private var inlineEdit: (kind: SettingsModel.TableKind, key: String)? {
        if case .inline(let kind, let key) = nav.focus { return (kind, key) }
        return nil
    }
    /// The entry of `kind` its add bar is editing, if one is.
    private func editing(_ kind: SettingsModel.TableKind) -> String? {
        inlineEdit.flatMap { $0.kind == kind ? $0.key : nil }
    }
    /// Keyboard focus within a list: (pane row, entry index).
    private var listFocus: (row: Int, entry: Int)? {
        if case .list(let row, let entry) = nav.focus { return (row, entry) }
        return nil
    }
    /// A search landing armed this row: return activates it, and only where
    /// it was armed. The arm names the place and page it was made in and the
    /// row by index and config path, so a hand that has moved on, or rows a
    /// render has changed, leave nothing for return to work.
    private struct ArmedRow: Equatable {
        var place: Int?
        var page: String?
        var row: Int
        var path: String
    }
    private var armedRow: ArmedRow?
    /// The add bars' profile choosers, the browser then its profiles, so a
    /// selection resolves to its reference.
    private var profilePairs: [String: ProfilePair] = [:]
    private var lastRenderedPane: Int? = -1
    /// The pages behind the panes, rebuilt with them; the one open, by
    /// name, or nil while a pane is showing; and what the window has
    /// chosen on it, which the config does not own.
    private var pages: [SettingsModel.Section] = []
    private var openPage: String? { nav.page }
    private var selectedKeyboard: String?
    private var lastRenderedPage: String?
    /// The Keyboards page's and the Input place's watch: the rule in
    /// `KeyboardWatch`, and the turns that feed it while either stands.
    private var deviceWatch = KeyboardWatch()
    private var deviceTurns: Timer?
    private var miceAreShowing = false
    /// The sources the Mice group lists, for the name a ticked one is kept under.
    private var wheelEntries: [SettingsModel.WheelEntry] = []
    /// The config paths of the rows lit as this render was made.
    private var lit: Set<String> = []

    /// What the pane column is showing: the open page, or the pane the
    /// rail has lit. Every handler that reads a row by index reads it
    /// from here, never from `sections[pane]` directly.
    private var current: SettingsModel.Section {
        openPage.flatMap { name in pages.first { $0.name == name } } ?? sections[place ?? 0]
    }
    /// See render(): the doctor's findings and the machine probes, memoized
    /// for one second so per-keystroke renders stop re-reading the disk.
    private var doctorCache: (machine: SettingsModel.MachineState,
                              problems: [String], at: AnyClock.Instant)?
    private weak var paneScroll: NSScrollView?
    /// The wrapping sentences of the page being built, each told the room its
    /// track gives it once the page is laid out: no width is computed for them.
    private var inTrack: [NSTextField] = []

    private static let width: CGFloat = 1000
    private static let height: CGFloat = 680
    /// The room's margin, and what is left inside it.
    private static let margin = Grid.margin
    private static let contentWidth = width - margin * 2
    private static let contentHeight = height - margin * 2
    /// The place's own column: its picture, name and sentence.
    private static let leftColumn: CGFloat = 224
    /// The place's picture on its page, and a place's on the overview.
    private static let pageCard = NSSize(width: leftColumn, height: 176)
    private static let pagePicture = NSSize(width: 192, height: 144)
    private static let placePicture = NSSize(width: 120, height: 90)
    /// Every place is the same tile, and its slab when the pointer is on it is
    /// the same size for all nine: as wide as the longest line under a name
    /// and its margins, so no place is a bigger target than another.
    private static let placeTile = NSSize(width: 180, height: 136)
    /// How far a place's slab reaches past its tile, above and below.
    private static let placeSlabReach: CGFloat = Grid.tight * 2
    /// The ring the nine places stand on, around the mark. The closest
    /// neighbours are the pairs either side of the horizontal (Write and
    /// Switch, Input and Wellbeing), ry·(sin 50° − sin 10°) apart: at 242 that
    /// is 143, room for a place's slab without touching the line above it.
    /// Any taller and the top and bottom places leave the field; the tile's
    /// width is what lets it be 370 wide.
    private static let ring = NSSize(width: 370, height: 242)
    /// The most a readout's value takes before it wraps.
    private static let readoutWidth: CGFloat = 224

    override init() {
        super.init()
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.isReleasedWhenClosed = false
        panel.isMovable = true
        panel.isMovableByWindowBackground = true
        // Settings is a room, not a bar: it may activate the app, which is
        // what lets popup menus track their clicks. The bars stay
        // nonactivating; this one window trades that for working controls.
        panel.styleMask.remove(.nonactivatingPanel)
        panel.autorecalculatesKeyViewLoop = true
        panel.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]
        // A room floats like every other object, on its own drawn shadow.
        SoftShadow.host(root, in: panel, cornerRadius: BarTheme.surfaceRadius)
        _ = Ceramic.installPane(in: root, cornerRadius: BarTheme.surfaceRadius)
        panel.onKeyDown = { [weak self] event in
            guard let self, let key = Keys.name(for: Int64(event.keyCode)) else { return false }
            return self.handle(key: key, event: event)
        }
    }

    var isVisible: Bool { panel.isVisible }

    /// Clicking back into settings after visiting another app must take
    /// focus again, or hover and keys both die quietly.
    private var clickMonitor: Any?

    private func watchClicks() {
        guard clickMonitor == nil else { return }
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) {
            [weak self] event in
            guard let self, event.window === self.panel else { return event }
            // A click moves on from a landing, as a key does.
            self.clearLanding()
            guard !self.panel.isKeyWindow else { return event }
            SystemEvents.activateLodestar()
            self.panel.makeKeyAndOrderFront(nil)
            return event
        }
    }

    private func unwatchClicks() {
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        clickMonitor = nil
    }

    /// `lode ,`: the place for whatever is in front, or the overview.
    func toggle(place name: String? = nil) {
        if isVisible { close(); return }
        open(place: name.flatMap { SettingsModel.placeIndex($0) })
    }

    func open(atPane index: Int) { open(place: index) }

    func open(place index: Int? = nil) {
        // Nothing survives from the last visit: a window that opens into
        // a stale editor is a window that lies.
        send(.open(place: index.map { max(0, min($0, SettingsModel.paneKeys.count - 1)) }))
        highlightRow = nil
        armedRow = nil
        render()
        let visible = ActivePolicy.presentationFrame
        panel.setPaneFrame(NSRect(x: visible.midX - Self.width / 2,
                              y: visible.midY - Self.height / 2 + Grid.section,
                              width: Self.width, height: Self.height), display: true)
        SystemEvents.activateLodestar()
        watchClicks()
        panel.makeKeyAndOrderFront(nil)
        // AppKit hands focus to the first field in the key loop, which
        // would swallow the row letters. Browsing owns the keys until a
        // letter or a click asks for a field.
        panel.makeFirstResponder(nil)
    }

    func close() {
        unwatchClicks()
        stopDeviceWatch()
        panel.orderOut(nil)
    }

    // MARK: - The device lists' watch

    /// The Input place is the one on screen, not a page of it: where the Mice
    /// group is drawn, and so where the mice are listened for.
    private var miceOnScreen: Bool {
        openPage == nil && place != nil && place == SettingsModel.placeIndex("Input")
    }

    /// The devices what is on screen is drawn from, each with whether it is
    /// here; nil when it shows none.
    private func watchedDevices() -> [String]? {
        if openPage == SettingsModel.keyboardsPage { return attachedKeyboards().map(\.id) }
        return miceOnScreen ? heardWheels().map { "\($0.id) \($0.present)" }.sorted() : nil
    }

    /// Start or stop the watch to match what the window is showing.
    /// Called at the end of every render, so opening a device list starts
    /// it and leaving it — or the window — ends it.
    private func updateDeviceWatch() {
        setMiceShowing(miceOnScreen)
        guard let ids = watchedDevices() else {
            stopDeviceWatch()
            return
        }
        deviceWatch.drew(ids)
        guard deviceTurns == nil else { return }
        deviceTurns = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            self?.deviceWatchTick()
        }
    }

    /// One turn. The window's own going is not checked: the panel is
    /// borderless and every way out of it — escape, the menu item, a
    /// click outside — is `close`, which stops the watch itself.
    private func deviceWatchTick() {
        guard let ids = watchedDevices() else {
            stopDeviceWatch()
            return
        }
        if deviceWatch.shouldRedraw(ids) { render() }
    }

    private func stopDeviceWatch() {
        deviceTurns?.invalidate()
        deviceTurns = nil
        deviceWatch.stopped()
        setMiceShowing(false)
    }

    private func setMiceShowing(_ on: Bool) {
        guard on != miceAreShowing else { return }
        miceAreShowing = on
        miceShowing(on)
    }

    // MARK: - Keys: three layers, escape pops one

    /// Which field the window's field editor is serving right now. The
    /// stored layer cannot answer this: a field entered by mouse never
    /// announced itself, and escape then closed the window instead of
    /// unfocusing — found by the first person who clicked into one.
    private func activeField() -> NSTextField? {
        guard let editor = panel.firstResponder as? NSTextView,
              let field = editor.delegate as? NSTextField else { return nil }
        return field
    }

    /// Focus is inside an add bar or inline editor when the first
    /// responder is one of its controls or their field editors — the
    /// state where tab must walk the bar rather than feed the page.
    private func inEditingContext() -> Bool {
        if let field = activeField(), field !== searchField { return true }
        guard let responder = panel.firstResponder as? NSView else { return false }
        if addInputs.values.contains(where: { responder === $0
            || responder.isDescendant(of: $0) }) { return true }
        return addBars.contains { responder.isDescendant(of: $0) }
    }

    /// Shift as it arrived with the key being handled, for the branches
    /// below the responder checks that see only the key's name.
    private var shiftHeld = false

    private func handle(key: String, event: NSEvent) -> Bool {
        // The landing border stands until the next key, wherever that key
        // goes: the row's own field took the keys after a landing on a
        // number or text, and the border used to outlive it. Return works
        // the landed row and moves on after.
        if key != "return" { clearLanding() }
        if event.modifierFlags.contains(.command) {
            // ⌘Z in a field is the field's; on the page it is the window's.
            guard key == "z", !inEditingContext(), layer != .searching else { return false }
            if event.modifierFlags.contains(.shift) { _ = redo() } else if !undo() { NSSound.beep() }
            return true
        }
        shiftHeld = event.modifierFlags.contains(.shift)
        // A popup or button holding key focus owns the keys that operate
        // it: space and return press, arrows choose, tab moves on, escape
        // hands the keys back. One inside an add bar owns letters too —
        // jumping the page mid-add would throw the half-typed entry away.
        if let control = panel.firstResponder as? NSControl,
           control.window === panel, !(control is NSTextField) {
            let inBar = addBars.contains { control.isDescendant(of: $0) }
            switch key {
            case "space", "return":
                // Pressed here rather than left to AppKit: a focused
                // button takes space but not return on its own, and the
                // two must not behave differently.
                control.performClick(nil)
                return true
            case "up", "down", "left", "right", "tab":
                return false
            case "escape":
                panel.makeFirstResponder(nil)
                if inBar, inlineEdit != nil {
                    send(.browse)
                    render()
                }
                return true
            default:
                if inBar { return false }
            }
        }
        if inEditingContext() {
            if key == "escape" {
                panel.makeFirstResponder(nil)
                send(.browse)
                render()
                return true
            }
            return false // the bar owns typing, tab, and space
        }
        if key == "tab" { return false } // let AppKit start the key loop
        switch layer {
        case .browsing:
            return browsingKey(key)
        case .searching:
            return searchingKey(key)
        case .editing:
            send(.browse)
            return browsingKey(key)
        }
    }

    private func browsingKey(_ key: String) -> Bool {
        if listFocus != nil { return listKey(key) }
        // A destructive verb asks twice: its own letter again performs it,
        // any other key lets it go. No timer: the ask stands until answered.
        if let armed = armedAction {
            send(.browse)
            if place != nil || openPage != nil, current.rows.indices.contains(armed),
               current.rows[armed].letter == key, let action = current.rows[armed].action {
                perform(action.id)
                render()
                return true
            }
            render()
        }
        if key == "return", let armed = armedRow {
            armedRow = nil
            if armed.place == place, armed.page == openPage,
               current.rows.indices.contains(armed.row), current.rows[armed.row].path == armed.path {
                activate(row: armed.row)
                return true
            }
        }
        if key != "return" { armedRow = nil }
        if key == "escape" {
            if dismissSheet() { return true }
            if openPage != nil {
                backPressed()
            } else if place != nil {
                showOverview()
            } else {
                close()
            }
            return true
        }
        if key == "/" {
            send(.search)
            hits = []
            hitSelection = 0
            render()
            if let searchField { panel.makeFirstResponder(searchField) }
            return true
        }
        if let index = paneAddress(key) {
            go(to: index)
            return true
        }
        if place != nil || openPage != nil, let row = current.rows.firstIndex(where: { $0.letter == key }) {
            activate(row: row)
            return true
        }
        return true
    }

    private func go(to index: Int) {
        send(.go(index))
        highlightRow = nil
        armedRow = nil
        render()
        panel.makeFirstResponder(nil)
    }

    private func showOverview() {
        send(.overview)
        highlightRow = nil
        armedRow = nil
        render()
        panel.makeFirstResponder(nil)
    }

    /// A digit is a place's address, everywhere but inside a field.
    private func paneAddress(_ key: String) -> Int? {
        SettingsModel.pane(forKey: key, count: sections.count)
    }

    /// Inside a list: arrows select, return edits, delete removes, a is
    /// the add line, escape steps back out.
    private func listKey(_ key: String) -> Bool {
        // A render may have changed the rows under the list (a write, a
        // reload): a row that is no longer a table lets the keys go.
        guard let focus = listFocus, current.rows.indices.contains(focus.row),
              case .table(let kind, let entries) = current.rows[focus.row].control
        else { send(.browse); return true }
        switch key {
        case "escape":
            send(.browse)
            render()
        case "down":
            send(.moveList(entry: min(entries.count - 1, focus.entry + 1)))
            render()
        case "up":
            send(.moveList(entry: max(0, focus.entry - 1)))
            render()
        case "return":
            guard entries.indices.contains(focus.entry) else { break }
            if kind == .links || kind == .routes {
                beginInlineEdit(kind: kind, key: entries[focus.entry].key)
            }
        case "delete":
            guard entries.indices.contains(focus.entry) else { break }
            // Focus settles before the remove: the write renders, and the
            // render must already know where the selection lands.
            send(entries.count <= 1 ? .browse : .moveList(entry: max(0, focus.entry - 1)))
            removeEntry(kind: kind, key: entries[focus.entry].key)
        case "a":
            send(.browse)
            // Repaint before the field takes over: without it the row
            // keeps its focus tint and the window shows two focuses.
            render()
            if let input = addInputs[addKey(kind)] {
                panel.makeFirstResponder(input)
            }
        default:
            // A digit is a place's address everywhere, list mode included.
            if let index = paneAddress(key) { go(to: index) }
        }
        return true
    }

    private func beginInlineEdit(kind: SettingsModel.TableKind, key: String) {
        send(.editInline(kind: kind, key: key))
        render()
        if let first = addInputs[addKey(kind)] {
            panel.makeFirstResponder(first)
        }
    }

    private func searchingKey(_ key: String) -> Bool {
        let shown = shownHits
        switch key {
        case "escape":
            send(.browse)
            suggestion = nil
            render()
            return true
        case "return":
            guard shown.indices.contains(hitSelection) else { return true }
            land(on: shown[hitSelection])
            return true
        case "down":
            hitSelection = max(0, min(shown.count - 1, hitSelection + 1))
            renderHits()
            return true
        case "up":
            hitSelection = max(0, hitSelection - 1)
            renderHits()
            return true
        default:
            return false
        }
    }

    /// The model's pick first, then the plain matches, twelve in all.
    private var shownHits: [SettingsModel.Hit] {
        var list = hits
        if let suggestion { list.removeAll { $0 == suggestion }; list.insert(suggestion, at: 0) }
        return Array(list.prefix(12))
    }

    /// Go to a hit's place and light its row: the accent's border, drawn
    /// once, standing until the next key. Return then does what the row's
    /// letter would.
    private func land(on hit: SettingsModel.Hit) {
        send(.land(place: hit.section))
        suggestion = nil
        highlightRow = hit.row
        landed = (hit.section, nil, hit.row)
        render()
    }

    // MARK: - Field focus

    func controlTextDidChange(_ notification: Notification) {
        guard layer == .searching, let field = searchField,
              (notification.object as? NSTextField) === field else { return }
        let query = field.stringValue
        hits = SettingsModel.search(query, in: sections)
        hitSelection = 0
        suggestion = nil
        renderHits()
        // A question in words, not a name: Apple's model reads it against
        // every row and answers with the row it means.
        let words = query.split(separator: " ").count
        guard words >= 3, let ask else { return }
        send(.ask)
        renderHits()
        ask(query, sections) { [weak self] name in
            guard let self, self.layer == .searching, self.searchField?.stringValue == query else { return }
            self.send(.answered)
            if let name, let hit = SettingsModel.hit(forName: name, in: self.sections) {
                self.suggestion = hit
            }
            self.hitSelection = 0
            self.renderHits()
        }
    }

    // MARK: - Activation and writes

    private func activate(row index: Int) {
        guard current.rows.indices.contains(index) else { return }
        let row = current.rows[index]
        if row.dimmed { return }
        switch row.control {
        case .toggle(let value):
            toggle(row, to: !value)
        case .choice:
            // Open, never cycle: cycling wrote values that skipped the
            // path where tokens resolve, and a menu is what a person
            // expects a letter to summon anyway.
            popups[index]?.performClick(nil)
        case .number, .text:
            if let field = fields[index] {
                send(.edit)
                panel.makeFirstResponder(field)
            }
        case .table(let kind, let entries):
            if !entries.isEmpty {
                send(.focusList(row: index, entry: 0))
                render()
            } else if let input = addInputs[addKey(kind)] {
                panel.makeFirstResponder(input)
            }
        case .page(let name):
            open(page: name)
        case .folder(let value):
            chooseFolder(for: row.path, from: value)
        case .selector:
            popups[index]?.performClick(nil)
        case .readout:
            guard let action = row.action else { break }
            if action.destructive {
                send(.arm(action: index))
                render()
            } else {
                perform(action.id)
            }
        }
    }

    /// Return is the only commit. A field left any other way — tab,
    /// click, teardown — writes nothing, which is what makes tab safe to
    /// walk a bar with: the first draft fired the field's action on every
    /// end of editing, so tabbing out of a half-typed link *added* it.
    func control(_ control: NSControl, textView: NSTextView,
                 doCommandBy commandSelector: Selector) -> Bool {
        guard commandSelector == #selector(NSResponder.insertNewline(_:)),
              let field = control as? NSTextField, field !== searchField else { return false }
        commit(field)
        return true
    }

    /// A row field abandoned without return snaps back to what the config
    /// says, so what the window shows is never a value that was not
    /// written. Bar fields keep their text — tab walks a bar mid-thought.
    func controlTextDidEndEditing(_ notification: Notification) {
        guard let field = notification.object as? NSTextField,
              field !== searchField,
              let path = field.identifier?.rawValue, !path.isEmpty,
              !path.hasPrefix("bar|") else { return }
        let movement = notification.userInfo?["NSTextMovement"] as? Int
        guard movement != NSTextMovement.return.rawValue,
              let row = sections.lazy.flatMap(\.rows).first(where: { $0.path == path })
        else { return }
        switch row.control {
        case .number(let value, _, _, _): field.stringValue = String(value)
        case .text(let value, _): field.stringValue = value
        default: break
        }
    }

    /// Resolved by the config path stamped on the field, never by index:
    /// end-editing fires during pane switches and re-renders, when any
    /// index into the current pane is a lie — found by a crash log.
    private func commit(_ field: NSTextField) {
        if let id = field.identifier?.rawValue, id.hasPrefix("bar|") {
            // Return inside an add bar means Add: type, tab, type, return.
            performAdd(String(id.dropFirst(4)))
            return
        }
        guard let path = field.identifier?.rawValue, !path.isEmpty,
              let row = sections.lazy.flatMap(\.rows).first(where: { $0.path == path })
        else { return }
        switch row.control {
        case .number(_, let low, let high, _):
            let clamped = max(low, min(high, Int(field.integerValue)))
            write(row.path, .int(clamped))
        case .text:
            write(row.path, .string(field.stringValue))
        default:
            break
        }
        panel.makeFirstResponder(nil)
        send(.browse)
    }

    /// A switch written. A source in the Mice group is ticked by
    /// being an entry of its table, under the name it is listed by, and
    /// unticked by the entry's absence.
    private func toggle(_ row: SettingsModel.Row, to on: Bool) {
        guard let id = wheelID(of: row.path) else { return write(row.path, .bool(on)) }
        guard on else { return writeEntries(remove: [wheelPath(id)]) }
        guard let name = wheelEntries.first(where: { $0.id == id })?.name else { return }
        writeEntries(set: [(wheelPath(id), .string(name))])
    }

    /// The id a Mice row's path ends in. An app's holds dots, so
    /// it is cut off the table's path and never split.
    private func wheelID(of path: String) -> String? {
        let table = SettingsModel.wheelsPath + "."
        return path.hasPrefix(table) ? String(path.dropFirst(table.count)) : nil
    }

    private func wheelPath(_ id: String) -> [String] {
        SettingsModel.wheelsPath.split(separator: ".").map(String.init) + [id]
    }

    private func write(_ path: String, _ value: ConfigValue) {
        guard !path.isEmpty else { return }
        if let problem = apply?(path, value) {
            Log.error("settings", ["write": path, "problem": problem])
        }
    }

    @objc private func placeClicked(_ gesture: NSClickGestureRecognizer) {
        guard let view = gesture.view, let index = placeViews.firstIndex(where: { $0 === view }) else { return }
        go(to: index)
    }

    @objc private func overviewPressed() { showOverview() }

    @objc private func searchPressed() {
        send(.search)
        hits = []
        hitSelection = 0
        render()
        if let searchField { panel.makeFirstResponder(searchField) }
    }

    @objc private func actionPressed(_ sender: NSButton) {
        guard let index = owningRow(of: sender), current.rows.indices.contains(index),
              let action = current.rows[index].action else { return }
        if action.destructive, armedAction != index {
            send(.arm(action: index))
            render()
            return
        }
        if armedAction != nil { send(.browse) }
        perform(action.id)
        render()
    }

    /// The folder panel, opened where the row's folder is; the choice is
    /// written with the home folder as `~`, as the file has always said it.
    private func chooseFolder(for path: String, from value: String) {
        let start = URL(fileURLWithPath: (value as NSString).expandingTildeInPath, isDirectory: true)
        guard let chosen = chooseFolder(start) else { return }
        write(path, .string((chosen.path as NSString).abbreviatingWithTildeInPath))
    }

    @objc private func folderPressed(_ sender: NSButton) {
        guard let path = sender.identifier?.rawValue,
              let row = current.rows.first(where: { $0.path == path }),
              case .folder(let value) = row.control else { return }
        chooseFolder(for: path, from: value)
    }

    @objc private func presetPressed(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue else { return }
        let parts = id.split(separator: "|", maxSplits: 2).map(String.init)
        guard parts.count == 3, parts[0] == "preset" else { return }
        write(parts[1], .string(parts[2]))
    }

    /// Back to the default, read from the same tree the dot compares
    /// against — resetting is a write like any other.
    @objc private func resetPressed(_ sender: NSButton) {
        guard let dotted = sender.identifier?.rawValue, !dotted.isEmpty else { return }
        let path = dotted.split(separator: ".").map(String.init)
        // A declared key placement has no default to write back to:
        // standard is the line's absence.
        if dotted.hasPrefix("health.keyboards.") {
            writeEntries(remove: [path])
            return
        }
        // A fact about you is sealed with the health record, not a config
        // line: resetting it is the field left empty.
        if Person.paths.contains(dotted) {
            write(dotted, .string(""))
            return
        }
        // A key with no default: resetting it is the line's absence.
        guard let value = ConfigFile.defaultTree.value(at: path) else {
            writeEntries(remove: [path])
            return
        }
        write(dotted, value)
    }

    @objc private func togglePressed(_ sender: AccentSwitch) {
        guard let index = owningRow(of: sender) else { return }
        let row = current.rows[index]
        if case .toggle(let value) = row.control, !row.dimmed {
            toggle(row, to: !value)
        } else {
            render() // a dimmed switch snaps back
        }
    }

    @objc private func choicePressed(_ sender: NSPopUpButton) {
        guard let index = owningRow(of: sender) else { return }
        let row = current.rows[index]
        guard case .choice(let options, _, _) = row.control,
              options.indices.contains(sender.indexOfSelectedItem) else { return }
        // Every option is the value the config stores — a mode word, or a
        // profile reference like brave:Xonar.
        let chosen = options[sender.indexOfSelectedItem]
        if row.path.hasPrefix("health.keyboards.") {
            // A key's placement is one entry of a free table: standard
            // is the entry's absence, so choosing it removes the line
            // rather than writing an empty one.
            let path = row.path.split(separator: ".").map(String.init)
            if chosen.isEmpty {
                writeEntries(remove: [path])
            } else {
                writeEntries(set: [(path, .string(chosen))])
            }
            return
        }
        // Not set, for a key with no default, removes the line rather
        // than writing an empty string the schema refuses. A fact about
        // you is not a line at all, and empty is how it is cleared.
        if chosen.isEmpty, !Person.paths.contains(row.path), ConfigFile.defaultTree.value(at: row.path.split(separator: ".").map(String.init)) == nil {
            writeEntries(remove: [row.path.split(separator: ".").map(String.init)])
            return
        }
        write(row.path, .string(chosen))
    }

    @objc private func selectorPressed(_ sender: NSPopUpButton) {
        guard let index = owningRow(of: sender) else { return }
        let row = current.rows[index]
        guard case .selector(let options, _, _) = row.control,
              options.indices.contains(sender.indexOfSelectedItem) else { return }
        selectedKeyboard = options[sender.indexOfSelectedItem]
        render()
    }

    @objc private func pagePressed(_ sender: NSButton) {
        guard let name = sender.identifier?.rawValue, !name.isEmpty else { return }
        open(page: name)
    }

    @objc private func backPressed() {
        armedRow = nil
        send(.back)
        highlightRow = nil
        render()
        panel.makeFirstResponder(nil)
    }

    /// A page opens from the place it was reached from, and escape
    /// returns there: Words is one page, behind both Write and Speak.
    private func open(page name: String) {
        guard let page = pages.first(where: { $0.name == name }) else { return }
        send(.openPage(name, returnTo: place ?? page.parent.flatMap { parent in sections.firstIndex { $0.name == parent } }))
        highlightRow = nil
        armedRow = nil
        render()
        panel.makeFirstResponder(nil)
    }

    private func owningRow(of control: NSView) -> Int? {
        rowViews.first { control.isDescendant(of: $0.value) }?.key
    }

    // MARK: - Table edits (one entry at its own path, never the whole table)

    /// Rewriting a table whole from the parsed config silently erased any
    /// sibling the loader had rejected — a link the doctor flagged as
    /// fixable vanished when its neighbor was edited. Every edit now
    /// touches only the entry it names.
    private func entryPath(_ kind: SettingsModel.TableKind, _ key: String) -> [String] {
        switch kind {
        case .links: return ["web", "links", key]
        case .routes: return ["web", "routes", key]
        case .calendars: return ["meetings", "calendars", key]
        case .excludeApps: return ["clipboard", "exclude-apps", key]
        case .excludePatterns: return ["clipboard", "exclude", key]
        case .draftWords: return ["draft", "words", key]
        case .keyRemaps: return ["keys", key]
        case .editorSkipApps: return ["editor", "skip-apps", key]
        case .letters: return ["graph"] + key.split(separator: " ").map(String.init)
        }
    }

    private func writeEntries(remove removals: [[String]] = [],
                              set sets: [([String], ConfigValue)] = []) {
        guard !removals.isEmpty || !sets.isEmpty else { return }
        if let problem = applyEntries?(removals, sets) {
            Log.error("settings", ["write": "entries", "problem": problem])
        }
    }

    private func removeEntry(kind: SettingsModel.TableKind, key: String) {
        if kind == .letters {
            // A chain may be written nested or as one key; the graph's own
            // editor finds whichever spelling the file has.
            if let problem = editLetters?(key.split(separator: " ").map(String.init), nil) {
                Log.error("settings", ["write": "letters", "problem": problem])
            }
            return
        }
        writeEntries(remove: [entryPath(kind, key)])
    }

    /// Always the table form: the schema declares a link as a section
    /// with keys, and the editor once wrote bare strings that the loader
    /// dropped and the doctor flagged — a problem this window created and
    /// could not fix.
    private func linkValue(url: String, profile: String?) -> ConfigValue {
        var table: [String: ConfigValue] = ["url": .string(url)]
        if let profile, !profile.isEmpty {
            table["profile"] = .string(config.browserProfiles[profile.lowercased()]?
                .reference ?? profile)
        }
        return .table(table)
    }

    /// A reference as the file writes it, wearing the browser's own casing.
    private func reference(_ key: String) -> String {
        config.browserProfiles[key]?.reference ?? key
    }

    // MARK: - Drawing

    /// Re-entrancy latch. Tearing down a focused field ends its editing,
    /// and anything that fires from there — a write, a config reload —
    /// can ask for another render while this one is mid-surgery. The
    /// second request runs after, whole, instead of interleaving two
    /// view trees into the window: the interleaving is exactly what once
    /// left a frozen copy of the pane floating over the live one.
    private var inRender = false
    private var renderQueued = false

    private func render() {
        if inRender {
            renderQueued = true
            return
        }
        inRender = true
        defer {
            inRender = false
            if renderQueued {
                renderQueued = false
                DispatchQueue.main.async { [weak self] in self?.render() }
            }
        }
        // A landing belongs to the place it was found in: leaving ends it.
        if let landed, landed.place != place || landed.page != openPage { self.landed = nil }
        let keepScroll = lastRenderedPane == place && lastRenderedPage == openPage
        let offset = paneScroll?.contentView.bounds.origin
        lastRenderedPane = place
        lastRenderedPage = openPage
        // The doctor and the machine probes hit disk and LaunchServices;
        // render runs per keystroke while the window is up. A one-second
        // memo keeps them fresh at human speed and off the key path — a
        // commit reloads the config, which pushes fresh state through the
        // next render anyway.
        let now = Ambient.current.clock.now
        var machine: SettingsModel.MachineState
        let findings: [String]
        if let cached = doctorCache, cached.at.duration(to: now) < .seconds(1) {
            (machine, findings) = (cached.machine, cached.problems)
        } else {
            machine = machineState()
            findings = problems()
            doctorCache = (machine, findings, now)
        }
        // The probe above is memoized because it hits disk and
        // LaunchServices and this runs per keystroke. The device list is
        // not, ever: it is a registry read, it is what the Keyboards page
        // is *about*, and a memo of it is how that page came to name a
        // keyboard that had been unpaired for hours while the one in the
        // hands was missing. Read here, outside the memo, so that opening
        // the page — which renders — cannot draw a stale one.
        machine.keyboards = attachedKeyboards()
        machine.wheels = heardWheels()
        wheelEntries = SettingsModel.wheelSources(config: config, machine: machine)
        // A wheel turning lights its row with the border a search landing
        // wears, and only where the group is on screen.
        lit = miceOnScreen ? Set(litWheels().map { "\(SettingsModel.wheelsPath).\($0)" }) : []
        sections = SettingsModel.catalog(config: config, machine: machine,
                                         problems: findings)
        pages = SettingsModel.pages(config: config, machine: machine,
                                    view: SettingsModel.ViewState(selectedKeyboard: selectedKeyboard))
        recycledSwitches = switches
        switches = [:]
        // End any editing before the views under it go away — a field
        // editor serving a removed field is how ghost text gets drawn.
        if let responder = panel.firstResponder as? NSView,
           responder !== root, responder.isDescendant(of: root) {
            panel.makeFirstResponder(nil)
        }
        for view in root.subviews where view is NSStackView { view.removeFromSuperview() }
        rowViews = [:]
        fields = [:]
        popups = [:]
        editableFields = []
        addInputs = [:]
        addBars = []
        profilePairs = [:]
        searchField = nil
        labeled = [:]
        placeViews = []
        paneScroll = nil
        inTrack = []
        for view in root.subviews where view.identifier?.rawValue == "settings.content" { view.removeFromSuperview() }

        let content: NSView
        if layer == .searching {
            content = buildSearchPane()
        } else if place == nil && openPage == nil {
            content = buildOverview()
        } else {
            content = buildPlacePage()
        }
        content.identifier = NSUserInterfaceItemIdentifier("settings.content")
        content.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: root.topAnchor, constant: Self.margin),
            content.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -Self.margin),
            content.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: Self.margin),
            content.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -Self.margin),
        ])
        // A sentence that shares a row with a control wraps in the room the
        // control leaves: laid out once to find it, then told it.
        root.layoutSubtreeIfNeeded()
        for field in inTrack where field.frame.width > 0 { field.preferredMaxLayoutWidth = field.frame.width }
        root.layoutSubtreeIfNeeded()
        if keepScroll, let offset, let paneScroll {
            paneScroll.contentView.scroll(to: offset)
            paneScroll.reflectScrolledClipView(paneScroll.contentView)
        }
        updateDeviceWatch()
        // A reload mid-search rebuilt the field; typing must not die with
        // the old one. The hits die with it, though: results standing for
        // a query the empty field no longer shows would be an answer with
        // no question.
        if layer == .searching, let searchField {
            if searchField.stringValue.isEmpty, !hits.isEmpty {
                hits = []
                renderHits()
            }
            panel.makeFirstResponder(searchField)
        }
    }

    /// A choice, behaving as the system's popup does (keys, tabbing, the
    /// tokens the rows store) and drawn as Lodestar's: a key, a face on a
    /// side, and a menu whose rows stand up like the bars' rows with the
    /// accent's dot on the current one, rather than the system's bezel and
    /// a highlight in the Mac's accent.
    private final class KeyPopUp: NSPopUpButton, NSMenuDelegate, CeramicDepth {
        private let standing = Standing(rest: Ceramic.Side.control, drawsBody: true)
        private var pressing = false { didSet { tint() } }
        private var installed = false
        var depth: Ceramic.Depth { .standsUp(side: standing.side) }
        var drawnSide: CGFloat { standing.visibleSide }

        /// The popup's chevron is drawn here, so its words can stand 12 from
        /// the border and the chevron 8 from the words.
        private let chevron = NSImageView()
        private static let chevronImage: NSImage? = NSImage.glyph(.choose, size: BarTheme.glyph) { BarTheme.secondaryColor }

        override class var cellClass: AnyClass? {
            get { KeyPopUpCell.self }
            set {}
        }

        override var intrinsicContentSize: NSSize {
            let size = super.intrinsicContentSize
            let widest = itemTitles.map { BarTheme.width(of: $0, in: .control) }.max() ?? 0
            let chevronWidth = Self.chevronImage?.size.width ?? 0
            return NSSize(width: ceil(widest) + BarTheme.wordPadding * 2 + BarTheme.chevronGap + chevronWidth,
                          height: max(size.height, BarTheme.fieldHeight))
        }

        override func layout() {
            super.layout()
            let image = Self.chevronImage?.size ?? .zero
            chevron.frame = NSRect(x: bounds.width - BarTheme.wordPadding - image.width,
                                   y: ((bounds.height - image.height) / 2 + (isFlipped ? -standing.lift : standing.lift)).rounded(),
                                   width: image.width, height: image.height)
            standing.fit(bounds, radius: BarTheme.controlRadius, flipped: isFlipped)
        }

        /// Pressed while its menu is held open: the face goes down onto its side.
        override func highlight(_ flag: Bool) {
            super.highlight(flag)
            pressing = flag
            needsLayout = true
        }

        /// The words are drawn on the face, wherever the face stands.
        override func draw(_ dirtyRect: NSRect) {
            standing.drawBody()
            NSGraphicsContext.current?.cgContext.saveGState()
            NSGraphicsContext.current?.cgContext.translateBy(x: 0, y: isFlipped ? -standing.lift : standing.lift)
            super.draw(dirtyRect)
            NSGraphicsContext.current?.cgContext.restoreGState()
        }

        override var acceptsFirstResponder: Bool { true }
        override var canBecomeKeyView: Bool { true }
        override func resetCursorRects() {
            addCursorRect(bounds, cursor: .pointingHand)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            isBordered = false
            (cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
            if chevron.superview == nil {
                chevron.image = Self.chevronImage
                chevron.contentTintColor = BarTheme.secondaryColor
                addSubview(chevron)
            }
            wantsLayer = true
            layer?.masksToBounds = false
            if let layer, !installed {
                installed = true
                standing.install(in: layer)
            }
            menu?.delegate = self
            tint()
            ink()
        }

        /// A choice that waits on another keeps its value, drawn in the quiet ink.
        var quiet = false { didSet { if quiet != oldValue { ink() } } }

        /// The popup draws its chosen title in the system's control text
        /// colour; each item names its own, in the ink and the popup's font.
        private func ink() {
            for item in itemArray where !item.isSeparatorItem {
                // A choice that cannot be taken is quiet, whatever the row is.
                let color = quiet || !item.isEnabled ? BarTheme.secondaryColor : BarTheme.ink
                item.attributedTitle = NSAttributedString(
                    string: item.title, attributes: BarTheme.attributes(typeStyle?.role ?? .control, color: color))
            }
            followLook()
        }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            tint()
        }

        private func tint() {
            standing.pressed = pressing
            standing.paint(in: self, face: BarTheme.face(lit: false, state: pressing ? .pressed : .resting),
                           side: BarTheme.sideFill, rim: BarTheme.rimFill, edge: BarTheme.faceEdge)
            needsDisplay = true
        }

        func menuNeedsUpdate(_ menu: NSMenu) {
            let widest = menu.items.map { BarTheme.width(of: $0.title, in: .control) }.max() ?? 0
            let width = max(bounds.width, ChoiceMenuItemView.width(forLabel: widest, withIcon: menu.items.contains { $0.image != nil }))
            for item in menu.items where !item.isSeparatorItem {
                item.view = ChoiceMenuItemView(item: item, current: item == selectedItem, width: width, popup: self)
            }
        }

        /// The menu's choice moves with the pointer and the arrow keys alike:
        /// the slab is on the row it has highlighted, and on no other.
        func menu(_ menu: NSMenu, willHighlight item: NSMenuItem?) {
            for other in menu.items {
                (other.view as? ChoiceMenuItemView)?.choose(other === item)
            }
        }
    }

    /// A popup's words stand `wordPadding` from its border, and end a chevron
    /// and its gap before the other side.
    private final class KeyPopUpCell: NSPopUpButtonCell {
        override func titleRect(forBounds rect: NSRect) -> NSRect {
            var title = super.titleRect(forBounds: rect)
            let chevron = NSImage.glyph(.choose, size: BarTheme.glyph).size.width
            title.origin.x = rect.minX + BarTheme.wordPadding
            title.size.width = max(0, rect.width - BarTheme.wordPadding * 2 - BarTheme.chevronGap - chevron)
            return title
        }
    }

    private final class HandStack: NSStackView {
        /// Told when the pointer comes onto the stack and leaves it.
        var onHover: ((Bool) -> Void)?
        private var tracking: NSTrackingArea?

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: .pointingHand)
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let tracking { removeTrackingArea(tracking) }
            guard onHover != nil else { return }
            let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                      owner: self, userInfo: nil)
            addTrackingArea(area)
            tracking = area
        }

        override func mouseEntered(with event: NSEvent) { onHover?(true) }
        override func mouseExited(with event: NSEvent) { onHover?(false) }
    }

    /// A search result: a row that can be clicked.
    private final class HitRow: ListRow {
        override func resetCursorRects() {
            addCursorRect(bounds, cursor: .pointingHand)
        }
    }

    // MARK: - The overview

    /// The places on a ring around the mark: each its picture, its
    /// digit and name, and one line saying what it is doing. A place that
    /// needs the person wears a dot beside its name; nothing points.
    private func buildOverview() -> NSView {
        let field = FlippedView()
        let width = Self.contentWidth, height = Self.contentHeight
        // Sized so neighbours never touch, even with one of them raised (see `ring`).
        let center = NSPoint(x: width / 2, y: height / 2 - Grid.part)
        let rx = Self.ring.width, ry = Self.ring.height

        let ring = ToneView(edge: BarTheme.inkAt(Tone.systemDark ? 0.06 : 0.11), edgeWidth: 1, radius: ry)
        ring.frame = NSRect(x: center.x - rx, y: center.y - ry, width: rx * 2, height: ry * 2)
        field.addSubview(ring)

        let markSize = BarTheme.settingsMarkSize
        let mark = NSImageView(frame: NSRect(x: center.x - markSize / 2, y: center.y - markSize / 2,
                                             width: markSize, height: markSize))
        mark.image = Self.markImage(size: markSize)
        field.addSubview(mark)

        for (index, section) in sections.enumerated() {
            let angle = (-90 + 360 / CGFloat(sections.count) * CGFloat(index)) * .pi / 180
            let point = NSPoint(x: center.x + rx * cos(angle), y: center.y + ry * sin(angle))
            let tile = buildPlaceTile(section, index: index)
            // The picture sits on the ring; its name and line hang below.
            // As tall as what it holds, so the line under the name keeps its
            // descenders (a g, a y) inside the tile rather than cut at its foot.
            tile.frame = NSRect(x: point.x - Self.placeTile.width / 2, y: point.y - Self.placePicture.height / 2,
                                width: Self.placeTile.width, height: max(Self.placeTile.height, tile.fittingSize.height.rounded(.up)))
            field.addSubview(tile)
            placeViews.append(tile)
        }

        let title = label("Settings", role: .roomTitle, color: BarTheme.ink)
        title.sizeToFit()
        title.frame.origin = .zero
        field.addSubview(title)
        // The room's ways are its keys, drawn as every footer draws them.
        let searchRow = Keycaps.line([
            .init(["/"], "Search", action: { [weak self] in self?.searchPressed() }),
        ])
        let searchSize = searchRow.fittingSize
        searchRow.frame = NSRect(x: width - searchSize.width, y: 0, width: searchSize.width, height: searchSize.height)
        field.addSubview(searchRow)

        field.translatesAutoresizingMaskIntoConstraints = false
        field.widthAnchor.constraint(equalToConstant: width).isActive = true
        field.heightAnchor.constraint(equalToConstant: height).isActive = true
        return field
    }

    private func buildPlaceTile(_ section: SettingsModel.Section, index: Int) -> NSView {
        let tile = HandStack()
        tile.orientation = .vertical
        tile.alignment = .centerX
        tile.spacing = Grid.tight
        let picture = PictureView()
        picture.image = Self.picture(section.picture)
        picture.imageScaling = .scaleProportionallyUpOrDown
        picture.translatesAutoresizingMaskIntoConstraints = false
        picture.widthAnchor.constraint(equalToConstant: Self.placePicture.width).isActive = true
        picture.heightAnchor.constraint(equalToConstant: Self.placePicture.height).isActive = true
        tile.addArrangedSubview(picture)
        let head = NSStackView()
        head.orientation = .horizontal
        head.alignment = .centerY
        head.spacing = Grid.close
        head.addArrangedSubview(Keycaps.cap(SettingsModel.paneKey(index, count: sections.count) ?? ""))
        head.addArrangedSubview(label(section.name, role: .label, color: BarTheme.ink))
        if section.attention { head.addArrangedSubview(Self.dot()) }
        tile.addArrangedSubview(LegendRow(head))
        tile.addArrangedSubview(label(section.status, role: .meta,
                                      color: BarTheme.secondaryColor))
        tile.setAccessibilityElement(true)
        tile.setAccessibilityRole(.button)
        tile.setAccessibilityLabel("\(section.name), \(section.status)\(section.attention ? ", needs attention" : "")")
        tile.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(placeClicked(_:))))
        // The place the pointer is on is the slab, the window's one way of
        // saying chosen, and is drawn in the other look on it.
        tile.onHover = { [weak self, weak tile] inside in
            guard let self, let tile else { return }
            self.hoveredPlace?.removeFromSuperview()
            self.hoveredPlace = nil
            guard inside else { return }
            let step = self.raise(tile, sides: 0, ends: Self.placeSlabReach)
            self.hoveredPlace = step
            Self.rise(step, in: tile)
        }
        return tile
    }

    /// The place slab rises into place (design/05-motion.md, allowed to
    /// move): it is already where it ends, and the motion is a picture of
    /// getting there, a little smaller and lower to full size on the one
    /// curve. Nothing fades; it leaves at once; under Reduce Motion it is
    /// simply there.
    private static func rise(_ step: NSView, in tile: NSView) {
        guard !Motion.reduced else { return }
        tile.layoutSubtreeIfNeeded()
        guard let layer = step.layer, step.bounds.width > 0 else { return }
        let c = CGPoint(x: step.bounds.midX, y: step.bounds.midY)
        var from = CATransform3DMakeTranslation(c.x, c.y - Motion.placeRiseDrop, 0)
        from = CATransform3DScale(from, Motion.placeRiseScale, Motion.placeRiseScale, 1)
        from = CATransform3DTranslate(from, -c.x, -c.y, 0)
        let rise = CABasicAnimation(keyPath: "transform")
        rise.fromValue = NSValue(caTransform3D: from)
        rise.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        rise.duration = Motion.placeRise
        rise.timingFunction = Motion.curve
        layer.add(rise, forKey: "rise")
    }

    // MARK: - A place

    /// The door page: the place's picture, name and sentence on the left;
    /// its rows on the right, a header above every group and each group
    /// in one card.
    private func buildPlacePage() -> NSView {
        let section = current
        let columns = NSStackView()
        columns.orientation = .horizontal
        columns.alignment = .top
        columns.spacing = Grid.column
        columns.addArrangedSubview(buildPlaceColumn(section))

        let list = NSStackView()
        list.orientation = .vertical
        list.alignment = .leading
        list.spacing = Grid.section
        list.translatesAutoresizingMaskIntoConstraints = false
        var groups: [(name: String, rows: [Int])] = []
        for (index, row) in section.rows.enumerated() {
            let name = row.group ?? section.name
            if groups.last?.name == name { groups[groups.count - 1].rows.append(index) }
            else { groups.append((name, [index])) }
        }
        // The scroll view takes what the left column and the gap leave; the
        // cards stand a step inside it, so a landing's reach is never cut.
        let scrollWidth = Self.contentWidth - Self.leftColumn - Grid.column
        let cardWidth = scrollWidth - Grid.close * 2
        // The cards' rows are a pane's rows: a step in from the card, and
        // their words a step in from the row.
        let rowsWidth = cardWidth - BarTheme.paneInset * 2
        // The letters of this place are one column, as wide as its widest.
        let letters = section.rows.compactMap(\.letter)
        let letterWidth = letters.map { Key.width(of: $0) }.max() ?? 0
        for group in groups {
            let block = NSStackView()
            block.orientation = .vertical
            block.alignment = .leading
            block.spacing = Grid.close
            let header = label(group.name, role: .heading, color: BarTheme.secondaryColor)
            let headerWrap = NSStackView(views: [header])
            headerWrap.edgeInsets = NSEdgeInsets(top: 0, left: BarTheme.fieldInset, bottom: 0, right: 0)
            block.addArrangedSubview(headerWrap)
            let card = Self.card()
            let rowsStack = NSStackView()
            rowsStack.orientation = .vertical
            rowsStack.alignment = .leading
            rowsStack.spacing = 0
            rowsStack.translatesAutoresizingMaskIntoConstraints = false
            card.addSubview(rowsStack)
            NSLayoutConstraint.activate([
                rowsStack.topAnchor.constraint(equalTo: card.topAnchor, constant: BarTheme.paneInset),
                rowsStack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -BarTheme.paneInset),
                rowsStack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: BarTheme.paneInset),
                rowsStack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -BarTheme.paneInset),
                card.widthAnchor.constraint(equalToConstant: cardWidth),
            ])
            for (position, index) in group.rows.enumerated() {
                if position > 0 { rowsStack.addArrangedSubview(Self.hairline(width: rowsWidth)) }
                let row = section.rows[index]
                if let letter = row.letter { labeled[letter] = index }
                let line = buildRow(row, index: index, width: rowsWidth, letterWidth: letterWidth)
                // The row's own container, which a landing rises behind.
                let view = NSView()
                view.translatesAutoresizingMaskIntoConstraints = false
                view.addSubview(line)
                NSLayoutConstraint.activate([
                    line.topAnchor.constraint(equalTo: view.topAnchor),
                    line.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                    line.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                    line.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                ])
                view.identifier = NSUserInterfaceItemIdentifier("settings.row")
                rowViews[index] = view
                rowsStack.addArrangedSubview(view)
                if index == landedRow { addLanding(to: view) }
                if lit.contains(row.path) { raise(view, sides: 0, ends: 0) }
                if index == highlightRow {
                    highlightRow = nil
                    let control = row.control
                    switch control {
                    case .number, .text:
                        // Focus waits for the field to be in the window,
                        // which it is once this render has finished.
                        DispatchQueue.main.async { [weak self] in
                            guard let self, let field = self.fields[index] else { return }
                            self.panel.makeFirstResponder(field)
                        }
                    case .toggle, .choice, .folder:
                        // The arm is state, not focus: set now, so the
                        // return that works it never depends on the main
                        // queue having had its turn first.
                        armedRow = ArmedRow(place: place, page: openPage, row: index, path: row.path)
                    default:
                        break
                    }
                }
            }
            block.addArrangedSubview(card)
            list.addArrangedSubview(block)
        }

        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = FlippedView.wrapping(list, width: scrollWidth)
        scroll.widthAnchor.constraint(equalToConstant: scrollWidth).isActive = true
        scroll.heightAnchor.constraint(equalToConstant: Self.contentHeight).isActive = true
        // A long place fades into the window's foot rather than being cut
        // by it: the last few points go soft, and scrolling brings them up.
        scroll.wantsLayer = true
        let fade = CAGradientLayer()
        let height = Self.contentHeight, soft = Grid.margin
        fade.frame = CGRect(x: 0, y: 0, width: scrollWidth, height: height)
        // The scroll view's layer is flipped: location 0 is the top.
        // A mask: only its alpha is read.
        fade.colors = [BarTheme.lightest.cgColor, BarTheme.lightest.cgColor, NSColor.clear.cgColor]
        fade.locations = [0, NSNumber(value: Double(1 - soft / height)), 1]
        scroll.layer?.mask = fade
        paneScroll = scroll
        columns.addArrangedSubview(scroll)
        return columns
    }

    private func buildPlaceColumn(_ section: SettingsModel.Section) -> NSView {
        let column = NSStackView()
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 0
        column.translatesAutoresizingMaskIntoConstraints = false
        column.widthAnchor.constraint(equalToConstant: Self.leftColumn).isActive = true
        column.heightAnchor.constraint(equalToConstant: Self.contentHeight).isActive = true

        let backTo = openPage == nil ? "Settings" : (pageReturn.map { sections[$0].name } ?? section.parent ?? "Settings")
        let backRow = Keycaps.line([
            .init(["esc"], backTo, action: { [weak self] in
                guard let self else { return }
                if self.openPage == nil { self.overviewPressed() } else { self.backPressed() }
            }),
        ])
        column.addArrangedSubview(backRow)
        column.setCustomSpacing(Grid.section, after: backRow)

        // The place's picture stands on the column as it does on the
        // overview: slabs on their own sides, never set in a box.
        let card = NSView()
        card.translatesAutoresizingMaskIntoConstraints = false
        card.widthAnchor.constraint(equalToConstant: Self.leftColumn).isActive = true
        card.heightAnchor.constraint(equalToConstant: Self.pageCard.height).isActive = true
        let picture = PictureView()
        picture.image = Self.picture(section.picture)
        picture.imageScaling = .scaleProportionallyUpOrDown
        picture.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(picture)
        NSLayoutConstraint.activate([
            picture.centerXAnchor.constraint(equalTo: card.centerXAnchor),
            picture.centerYAnchor.constraint(equalTo: card.centerYAnchor),
            picture.widthAnchor.constraint(equalToConstant: Self.pagePicture.width),
            picture.heightAnchor.constraint(equalToConstant: Self.pagePicture.height),
        ])
        if openPage == nil, let place {
            let digit = Keycaps.cap(SettingsModel.paneKey(place, count: sections.count) ?? "")
            digit.translatesAutoresizingMaskIntoConstraints = false
            card.addSubview(digit)
            NSLayoutConstraint.activate([
                digit.topAnchor.constraint(equalTo: card.topAnchor, constant: Grid.part),
                digit.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: Grid.part),
            ])
        }
        column.addArrangedSubview(card)
        column.setCustomSpacing(Grid.section, after: card)
        let name = label(section.name, role: .roomTitle, color: BarTheme.ink)
        column.addArrangedSubview(name)
        column.setCustomSpacing(Grid.close, after: name)
        let sentence = NSTextField(wrappingLabelWithString: section.sentence)
        sentence.setRole(.voice)
        sentence.textColor = BarTheme.ink
        sentence.isSelectable = false
        sentence.preferredMaxLayoutWidth = Self.leftColumn
        column.addArrangedSubview(sentence)
        column.addArrangedSubview(spacer(vertical: true))
        if let note = section.note {
            let quiet = NSTextField(wrappingLabelWithString: note)
            quiet.setRole(.meta)
            quiet.textColor = BarTheme.secondaryColor
            quiet.isSelectable = false
            quiet.preferredMaxLayoutWidth = Self.leftColumn
            column.addArrangedSubview(quiet)
        }
        return column
    }

    /// One setting: its letter, its title with whatever follows it, and its
    /// control. The leading letter, the title and the trailing parts stand
    /// on the centre of the title's first line, however many lines of
    /// detail follow, so a row that grows grows downward and nothing slides
    /// to its middle. Laid out by constraints, not a stack: a stack centres
    /// every part on the whole row.
    private func buildRow(_ row: SettingsModel.Row, index: Int, width: CGFloat, letterWidth: CGFloat) -> NSView {
        let line = NSView()
        line.translatesAutoresizingMaskIntoConstraints = false
        line.widthAnchor.constraint(equalToConstant: width).isActive = true
        // A row that cannot act now is quiet, never faded (design/13-row.md):
        // its title and detail in the quiet ink, its keys quiet, its control
        // keeping its value in the quiet ink. Nothing is drawn translucent.
        let quiet = row.dimmed
        let padding = Grid.part

        let text = NSStackView()
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = Grid.hair
        text.translatesAutoresizingMaskIntoConstraints = false
        let titleRow = NSStackView()
        titleRow.orientation = .horizontal
        titleRow.alignment = .centerY
        titleRow.spacing = Grid.close
        let title = label(row.title, role: .label, color: quiet ? BarTheme.secondaryColor : BarTheme.ink)
        titleRow.addArrangedSubview(title)
        // The title's own keys are one sequence, 4 apart, 8 after the title.
        if !row.keycaps.isEmpty { titleRow.addArrangedSubview(KeyStrokes(row.keycaps, quiet: quiet)) }
        text.addArrangedSubview(titleRow)
        let armed = armedAction == index
        if let detail = armed ? row.action?.confirm : row.detail, !detail.isEmpty {
            let wrapped = NSTextField(wrappingLabelWithString: detail)
            wrapped.setRole(.meta)
            wrapped.textColor = armed && !quiet ? BarTheme.ink : BarTheme.secondaryColor
            wrapped.isSelectable = false
            text.addArrangedSubview(wrapped)
            inTrack.append(wrapped)
        }
        if let problem = row.problem {
            let flagged = NSTextField(wrappingLabelWithString: problem)
            flagged.setRole(.meta)
            flagged.textColor = BarTheme.ink
            flagged.isSelectable = false
            let mark = GlyphView(.needsYou, description: "Problem")
            mark.contentTintColor = BarTheme.ink
            let flaggedRow = NSStackView(views: [mark, flagged])
            flaggedRow.orientation = .horizontal
            flaggedRow.alignment = .firstBaseline
            flaggedRow.spacing = Grid.close
            text.addArrangedSubview(flaggedRow)
            inTrack.append(flagged)
        }
        // The presets are the words' own, under them in their column, but
        // below the line the control at the trailing edge stands on: they may
        // run the row's whole width, where the words stop short of it.
        var presetRow: NSStackView?
        if !row.presets.isEmpty {
            let stack = NSStackView()
            stack.orientation = .horizontal
            stack.spacing = Grid.close
            for preset in row.presets {
                let button = RoomButton(title: preset.label, target: self, action: #selector(presetPressed(_:)))
                button.identifier = NSUserInterfaceItemIdentifier("preset|\(row.path)|\(preset.value)")
                stack.addArrangedSubview(button)
            }
            text.setCustomSpacing(Grid.close, after: text.arrangedSubviews.last!)
            text.addArrangedSubview(stack)
            presetRow = stack
        }
        if case .table(let kind, let entries) = row.control {
            text.setCustomSpacing(Grid.close, after: text.arrangedSubviews.last!)
            text.addArrangedSubview(buildTable(kind: kind, entries: entries, paneRow: index))
        }
        line.addSubview(text)

        // The parts at the trailing edge, in the order they read: the way
        // back for a value that is yours and its mark, then the control.
        var trailing: [NSView] = []
        if !row.isDefault, !row.path.isEmpty {
            switch row.control {
            case .choice, .number, .text, .folder:
                // An action is a key, never a word in grey that happens
                // to be clickable.
                let reset = RoomButton(glyph: .undo, named: "Reset", target: self, action: #selector(resetPressed(_:)))
                reset.identifier = NSUserInterfaceItemIdentifier(row.path)
                trailing.append(reset)
            default:
                break
            }
            if case .table = row.control {} else { trailing.append(Self.dot()) }
        }
        var readout: (column: NSView, first: NSView)?
        if let action = row.action {
            let button = if !armed, let glyph = action.glyph {
                RoomButton(glyph: glyph, named: action.label, target: self, action: #selector(actionPressed(_:)))
            } else {
                RoomButton(title: armed ? "Confirm" : action.label, target: self, action: #selector(actionPressed(_:)))
            }
            button.destructive = armed
            if case .readout(let value, _) = row.control, !value.isEmpty {
                let control = buildControl(row, index: index)
                readout = (control as? NSStackView)?.arrangedSubviews.first.map { (control, $0) }
                trailing.append(control)
            }
            trailing.append(button)
        } else if case .table = row.control {
            // The table renders under the title: nothing stands at the edge.
        } else {
            let control = buildControl(row, index: index)
            if case .readout = row.control {
                readout = (control as? NSStackView)?.arrangedSubviews.first.map { (control, $0) }
            }
            trailing.append(control)
        }

        // A setting stands at least 48 tall and grows with its detail: its text
        // is centred on the row between the padding above and below it, so a
        // short one is centred in the 48 and a tall one has 12 above and below.
        var constraints = [
            line.heightAnchor.constraint(greaterThanOrEqualToConstant: BarTheme.settingMinimumHeight),
            text.centerYAnchor.constraint(equalTo: line.centerYAnchor),
            text.topAnchor.constraint(greaterThanOrEqualTo: line.topAnchor, constant: padding),
            text.bottomAnchor.constraint(lessThanOrEqualTo: line.bottomAnchor, constant: -padding),
        ]
        // The letter is a key at rest, in a column as wide as the widest key of
        // the place and no wider; the column holds no room when no row in the
        // place has one.
        if letterWidth > 0 {
            let letter = Key(row.letter ?? "", state: quiet ? .quiet : .resting)
            letter.isHidden = row.letter == nil
            letter.translatesAutoresizingMaskIntoConstraints = false
            line.addSubview(letter)
            constraints += [
                letter.leadingAnchor.constraint(equalTo: line.leadingAnchor, constant: padding),
                letter.centerYAnchor.constraint(equalTo: title.centerYAnchor),
                text.leadingAnchor.constraint(equalTo: line.leadingAnchor, constant: padding + letterWidth + padding),
            ]
        } else {
            constraints.append(text.leadingAnchor.constraint(equalTo: line.leadingAnchor, constant: padding))
        }
        var next: NSLayoutXAxisAnchor = line.trailingAnchor
        var edge = padding
        for part in trailing.reversed() {
            part.translatesAutoresizingMaskIntoConstraints = false
            part.setContentHuggingPriority(.required, for: .horizontal)
            part.setContentCompressionResistancePriority(.required, for: .horizontal)
            line.addSubview(part)
            // A readout's value stands where the title does and hangs down
            // as it wraps; every other part is centred on the first line.
            let first = part === readout?.column ? readout!.first : part
            constraints += [
                part.trailingAnchor.constraint(equalTo: next, constant: -edge),
                first.centerYAnchor.constraint(equalTo: title.centerYAnchor),
                part.topAnchor.constraint(greaterThanOrEqualTo: line.topAnchor, constant: Grid.hair),
                part.bottomAnchor.constraint(lessThanOrEqualTo: line.bottomAnchor, constant: -Grid.hair),
            ]
            next = part.leadingAnchor
            // Trailing parts are 8 apart.
            edge = Grid.close
        }
        // The words stop short of the trailing control; the presets, under
        // it, only short of the row's edge.
        for part in text.arrangedSubviews where part !== presetRow {
            constraints.append(part.trailingAnchor.constraint(lessThanOrEqualTo: next, constant: -Grid.part))
        }
        constraints.append(text.trailingAnchor.constraint(lessThanOrEqualTo: line.trailingAnchor, constant: -padding))
        NSLayoutConstraint.activate(constraints)
        line.setAccessibilityElement(true)
        line.setAccessibilityLabel([row.title, row.detail].compactMap { $0 }.joined(separator: ". "))
        line.setAccessibilityHelp(row.letter.map { "Press \($0)" })
        return line
    }

    private func buildControl(_ row: SettingsModel.Row, index: Int) -> NSView {
        switch row.control {
        case .toggle(let value):
            let toggle: AccentSwitch
            if let kept = recycledSwitches[row.path] {
                kept.removeFromSuperview()
                kept.set(value ? .on : .off, animated: true)
                toggle = kept
            } else {
                toggle = AccentSwitch(frame: .zero)
                toggle.state = value ? .on : .off
            }
            switches[row.path] = toggle
            toggle.isEnabled = !row.dimmed
            toggle.target = self
            toggle.action = #selector(togglePressed(_:))
            return toggle
        case .choice(let options, let labels, let current):
            let popup = KeyPopUp()
            popup.addItems(withTitles: labels)
            if let at = options.firstIndex(of: current) {
                popup.selectItem(at: at)
            }
            popup.setRole(.control)
            popup.quiet = row.dimmed
            popup.target = self
            popup.action = #selector(choicePressed(_:))
            popups[index] = popup
            return popup
        case .number(let value, _, _, let unit):
            let holder = NSStackView()
            holder.orientation = .horizontal
            holder.alignment = .centerY
            holder.spacing = Grid.close
            let field = editableField(String(value), width: BarTheme.Field.number, quiet: row.dimmed)
            field.identifier = NSUserInterfaceItemIdentifier(row.path)
            fields[index] = field
            holder.addArrangedSubview(field)
            if let unit {
                holder.addArrangedSubview(label(unit, role: .meta,
                                                color: BarTheme.secondaryColor))
            }
            return holder
        case .text(let value, let placeholder):
            // As wide as what it holds: a year, a folder, an address.
            let width = row.path == "web.search-url" ? BarTheme.Field.wide
                : row.path == "health.born" ? BarTheme.Field.number : BarTheme.Field.regular
            let field = editableField(value, width: width, quiet: row.dimmed)
            field.identifier = NSUserInterfaceItemIdentifier(row.path)
            field.setPlaceholder(placeholder)
            fields[index] = field
            return field
        case .readout(let value, let sub):
            let column = NSStackView()
            column.orientation = .vertical
            column.alignment = .trailing
            column.spacing = Grid.hair
            let read = NSTextField(wrappingLabelWithString: value)
            read.setRole(.control, tabular: true)
            read.textColor = BarTheme.secondaryColor
            read.alignment = .right
            read.isSelectable = false
            read.preferredMaxLayoutWidth = Self.readoutWidth
            column.addArrangedSubview(read)
            if let sub {
                let detail = label(sub, role: .meta, color: BarTheme.secondaryColor)
                detail.setRole(.meta, tabular: true)
                column.addArrangedSubview(detail)
            }
            return column
        case .table:
            return NSView() // the table renders under the title column
        case .page(let name):
            let open = RoomButton(title: "Open", target: self, action: #selector(pagePressed(_:)))
            open.identifier = NSUserInterfaceItemIdentifier(name)
            return open
        case .folder(let value):
            // The folder as the Finder names it, and the key that changes it.
            let holder = NSStackView()
            holder.orientation = .horizontal
            holder.alignment = .centerY
            holder.spacing = Grid.close
            let shown = label((value as NSString).abbreviatingWithTildeInPath, role: .control,
                              color: BarTheme.secondaryColor)
            shown.lineBreakMode = .byTruncatingHead
            holder.addArrangedSubview(shown)
            let choose = RoomButton(title: "Choose", target: self, action: #selector(folderPressed(_:)))
            choose.identifier = NSUserInterfaceItemIdentifier(row.path)
            holder.addArrangedSubview(choose)
            return holder
        case .selector(let options, let labels, let current):
            let popup = KeyPopUp()
            popup.addItems(withTitles: labels)
            if let at = options.firstIndex(of: current) {
                popup.selectItem(at: at)
            }
            popup.setRole(.control)
            popup.target = self
            popup.action = #selector(selectorPressed(_:))
            popups[index] = popup
            return popup
        }
    }

    // MARK: - Tables

    private func addKey(_ kind: SettingsModel.TableKind) -> String { "\(kind)" }

    private func buildTable(kind: SettingsModel.TableKind,
                            entries: [SettingsModel.TableEntry],
                            paneRow: Int) -> NSView {
        let column = NSStackView()
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = Grid.close
        var lastHeader: String?
        for (entryIndex, entry) in entries.enumerated() {
            if let header = entry.header, header != lastHeader {
                let title = label(header, role: .heading,
                                  color: BarTheme.secondaryColor)
                if let last = column.arrangedSubviews.last {
                    column.setCustomSpacing(Grid.close, after: last)
                }
                column.addArrangedSubview(title)
                lastHeader = header
            }
            // The entry being edited becomes its own fields, in place.
            if let inlineEdit, inlineEdit.kind == kind, inlineEdit.key == entry.key {
                column.addArrangedSubview(buildInlineEditor(kind: kind))
                continue
            }
            let row = NSStackView()
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = Grid.close
            var display = entry.display
            let sub = entry.sub
            if kind == .excludeApps || kind == .editorSkipApps {
                // The app's icon and name, as the Dock shows it. The
                // identifier is shown only for an app no longer on this
                // Mac, when it is all there is to recognise.
                if let name = appDisplayName(entry.key) { display = name }
                let icon = NSImageView(image: appIcon(entry.key) ?? NSImage())
                icon.translatesAutoresizingMaskIntoConstraints = false
                NSLayoutConstraint.activate([
                    icon.widthAnchor.constraint(equalToConstant: BarTheme.symbolSize),
                    icon.heightAnchor.constraint(equalToConstant: BarTheme.symbolSize),
                ])
                row.addArrangedSubview(icon)
                row.setCustomSpacing(Grid.close, after: icon)
            }
            let name = label(display, role: .meta, color: BarTheme.ink)
            row.addArrangedSubview(name)
            var subLabel: NSTextField?
            if let sub {
                let detail = label(sub, role: .meta, color: BarTheme.secondaryColor)
                subLabel = detail
                row.addArrangedSubview(detail)
            }
            if kind == .links || kind == .routes {
                // On the words, never the row: a recognizer spanning the
                // row raced the Remove button living inside it.
                for target in [name, subLabel].compactMap({ $0 }) {
                    let click = NSClickGestureRecognizer(
                        target: self, action: #selector(entryClicked(_:)))
                    target.addGestureRecognizer(click)
                    target.identifier = NSUserInterfaceItemIdentifier(
                        "\(addKey(kind))|\(entry.key)")
                }
            }
            let button = RoomButton(glyph: .remove, named: "Remove", target: self,
                                    action: #selector(removePressed(_:)))
            button.identifier = NSUserInterfaceItemIdentifier("\(addKey(kind))|\(entry.key)")
            row.addArrangedSubview(button)
            // The entry the keys are on is the slab, as the launcher's chosen
            // row is, never the accent washed across it.
            if let focus = listFocus, focus.row == paneRow, focus.entry == entryIndex {
                raise(row, sides: Grid.close, ends: Grid.tight)
            }
            column.addArrangedSubview(row)
        }
        // One editor at a time: while an entry is being edited inline,
        // its fields are the add inputs, and a second bar would steal
        // them back.
        if inlineEdit?.kind != kind {
            if let last = column.arrangedSubviews.last {
                column.setCustomSpacing(Grid.close, after: last)
            }
            column.addArrangedSubview(buildAddBar(kind: kind))
        }
        return column
    }

    /// The inline editor an entry becomes: the same fields the add line
    /// has, prefilled, with Save and Cancel.
    private func buildInlineEditor(kind: SettingsModel.TableKind) -> NSView {
        let bar = buildAddBar(kind: kind, inline: true)
        switch kind {
        case .links:
            if let link = config.webLinks.first(where: { $0.name == editing(.links) }) {
                (addInputs["links"] as? NSTextField)?.stringValue = link.name
                (addInputs["links.url"] as? NSTextField)?.stringValue = link.url
                selectToken(popup: "links.profile", key: link.profileKey)
            }
        case .routes:
            if let original = editing(.routes), let profile = config.webRoutes[original] {
                (addInputs["routes"] as? NSTextField)?.stringValue = original
                selectToken(popup: "routes.profile", key: profile)
            }
        default:
            break
        }
        return bar
    }

    @objc private func entryClicked(_ gesture: NSClickGestureRecognizer) {
        guard let id = gesture.view?.identifier?.rawValue else { return }
        let parts = id.split(separator: "|", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return }
        let kind: SettingsModel.TableKind? = ["links": .links, "routes": .routes][parts[0]]
        if let kind { beginInlineEdit(kind: kind, key: parts[1]) }
    }

    @objc private func cancelInlinePressed(_ sender: NSButton) {
        send(.browse)
        render()
    }

    @objc private func removePressed(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue else { return }
        let parts = id.split(separator: "|", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return }
        let kind: SettingsModel.TableKind? = [
            "links": .links, "routes": .routes,
            "calendars": .calendars, "excludeApps": .excludeApps, "letters": .letters,
            "excludePatterns": .excludePatterns, "keyRemaps": .keyRemaps,
            "draftWords": .draftWords,
            "editorSkipApps": .editorSkipApps,
        ][parts[0]]
        if let kind { removeEntry(kind: kind, key: parts[1]) }
    }

    /// An add bar's popup, as every other one there is drawn.
    static func makePopUp(width: CGFloat = BarTheme.Field.profile) -> NSPopUpButton {
        let popup = KeyPopUp()
        popup.setRole(.control)
        popup.widthAnchor.constraint(lessThanOrEqualToConstant: width).isActive = true
        return popup
    }

    /// A browser popup and a popup of that browser's profiles. One flat
    /// list grew past what a menu reads at a glance once Safari and
    /// Firefox joined Brave, so the browser comes first, starting on the
    /// default, and the second popup lists only its profiles. Each profile's
    /// token *is* the value the config stores (`brave:Xonar`), so choosing
    /// is writing, with nothing in between.
    private func profilePair(_ name: String, inherit: Bool = false) -> ProfilePair {
        let pair = ProfilePair(detected: machineState().detectedProfiles,
                               defaultBrowser: config.webDefault.browser, inherit: inherit)
        profilePairs[name] = pair
        return pair
    }

    /// Select the pair's rows matching a stored reference (nil is inherit).
    private func selectToken(popup name: String, key: String?) {
        profilePairs[name]?.select(key)
    }

    /// The chosen reference, or "inherit".
    private func chosenToken(_ name: String) -> String? {
        profilePairs[name]?.token
    }

    /// One compact line per table: the fields an entry needs, then Add —
    /// or Save and Cancel when it stands in for an entry being edited.
    private func buildAddBar(kind: SettingsModel.TableKind, inline: Bool = false) -> NSView {
        let bar = NSStackView()
        bar.orientation = .horizontal
        bar.alignment = .centerY
        bar.spacing = Grid.close
        func field(_ placeholder: String, width: CGFloat) -> NSTextField {
            let field = editableField("", width: width)
            field.setPlaceholder(placeholder)
            field.identifier = NSUserInterfaceItemIdentifier("bar|\(addKey(kind))")
            return field
        }
        func popup(_ titles: [String], width: CGFloat = BarTheme.Field.profile) -> NSPopUpButton {
            let popup = KeyPopUp()
            popup.addItems(withTitles: titles.isEmpty ? ["none found"] : titles)
            popup.setRole(.control)
            popup.widthAnchor.constraint(lessThanOrEqualToConstant: width).isActive = true
            return popup
        }
        switch kind {
        case .links:
            let name = field("Name", width: BarTheme.Field.short)
            let url = field("URL", width: BarTheme.Field.regular)
            let pair = profilePair("links.profile", inherit: true)
            bar.addArrangedSubview(name)
            bar.addArrangedSubview(url)
            bar.addArrangedSubview(pair.browserPopup)
            bar.addArrangedSubview(pair.profilePopup)
            addInputs[addKey(kind)] = name
            addInputs["links.url"] = url
        case .routes:
            let pattern = field("Pattern", width: BarTheme.Field.regular)
            let pair = profilePair("routes.profile")
            bar.addArrangedSubview(pattern)
            bar.addArrangedSubview(pair.browserPopup)
            bar.addArrangedSubview(pair.profilePopup)
            addInputs[addKey(kind)] = pattern
        case .calendars:
            let calendar = popup(calendarChoices(), width: BarTheme.Field.menu)
            let pair = profilePair("calendars.profile")
            bar.addArrangedSubview(calendar)
            bar.addArrangedSubview(pair.browserPopup)
            bar.addArrangedSubview(pair.profilePopup)
            addInputs[addKey(kind)] = calendar
        case .excludeApps, .editorSkipApps:
            let app = popup(appChoices().map(\.name), width: BarTheme.Field.menu)
            bar.addArrangedSubview(app)
            addInputs[addKey(kind)] = app
        case .letters:
            let letters = field("Letters", width: BarTheme.Field.narrow)
            let app = popup(appChoices().map(\.name), width: BarTheme.Field.menu)
            bar.addArrangedSubview(letters)
            bar.addArrangedSubview(app)
            addInputs[addKey(kind)] = letters
            addInputs["letters.app"] = app
        case .excludePatterns:
            let pattern = field("Text", width: BarTheme.Field.regular)
            bar.addArrangedSubview(pattern)
            addInputs[addKey(kind)] = pattern
        case .draftWords:
            let word = field("Word", width: BarTheme.Field.regular)
            bar.addArrangedSubview(word)
            addInputs[addKey(kind)] = word
        case .keyRemaps:
            let code = field("Keycode", width: BarTheme.Field.narrow)
            let name = popup(Set(Keys.ansi.values).sorted(), width: BarTheme.Field.keyName)
            bar.addArrangedSubview(code)
            bar.addArrangedSubview(name)
            addInputs[addKey(kind)] = code
            addInputs["keys.name"] = name
        }
        let commit = inline
            ? RoomButton(title: "Save", target: self, action: #selector(addPressed(_:)))
            : RoomButton(glyph: .add, named: "Add", target: self, action: #selector(addPressed(_:)))
        commit.identifier = NSUserInterfaceItemIdentifier(addKey(kind))
        guard inline else {
            bar.addArrangedSubview(commit)
            addBars.append(bar)
            return bar
        }
        // The editor's fields already fill the column; the verbs get
        // their own line rather than falling off its right edge.
        let cancel = RoomButton(title: "Cancel", target: self,
                                action: #selector(cancelInlinePressed(_:)))
        let verbs = NSStackView(views: [commit, cancel])
        verbs.orientation = .horizontal
        verbs.spacing = Grid.close
        let column = NSStackView(views: [bar, verbs])
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = Grid.close
        addBars.append(column)
        return column
    }

    @objc private func addPressed(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue else { return }
        performAdd(id)
    }

    private func performAdd(_ id: String) {
        func fieldText(_ key: String) -> String {
            ((addInputs[key] as? NSTextField)?.stringValue ?? "")
                .trimmingCharacters(in: .whitespaces)
        }
        func popupChoice(_ key: String) -> String {
            (addInputs[key] as? NSPopUpButton)?.titleOfSelectedItem ?? ""
        }
        switch id {
        case "links":
            let name = fieldText("links").lowercased()
            let url = fieldText("links.url")
            guard !name.isEmpty, !url.isEmpty else { return }
            var profileKey: String?
            if let token = chosenToken("links.profile"), token != "inherit" {
                profileKey = token
            }
            // Editor state clears before the write: the write renders,
            // and a render that still believes in the editor redraws it.
            // A rename removes the old entry and sets the new in the same
            // write — one reload, no window where the link is gone.
            let replacing = editing(.links)
            if inlineEdit != nil { send(.browse) }
            writeEntries(
                remove: replacing.flatMap { $0 == name ? nil : [entryPath(.links, $0)] } ?? [],
                set: [(entryPath(.links, name), linkValue(url: url, profile: profileKey))])
        case "routes":
            let pattern = fieldText("routes").lowercased()
            guard !pattern.isEmpty, let profile = chosenToken("routes.profile") else { return }
            let original = editing(.routes)
            if inlineEdit != nil { send(.browse) }
            writeEntries(
                remove: original.flatMap { $0 == pattern ? nil : [entryPath(.routes, $0)] } ?? [],
                set: [(entryPath(.routes, pattern), .string(reference(profile)))])
        case "calendars":
            let calendar = popupChoice("calendars")
            guard calendar != "none found", !calendar.isEmpty,
                  let profile = chosenToken("calendars.profile") else { return }
            writeEntries(set: [(entryPath(.calendars, calendar), .string(reference(profile)))])
        case "letters":
            // Letters only, each its own step: "bx" is lode B then X.
            let letters = fieldText("letters").lowercased().filter(\.isLetter).map(String.init)
            let app = popupChoice("letters.app")
            guard !letters.isEmpty, !app.isEmpty else { return }
            if let problem = editLetters?(nil, (letters, app)) {
                Log.error("settings", ["write": "letters", "problem": problem])
                NSSound.beep()
            }
        case "excludeApps":
            let name = popupChoice("excludeApps")
            guard let bundleID = appChoices().first(where: { $0.name == name })?.bundleID
            else { return }
            writeEntries(set: [(entryPath(.excludeApps, bundleID.lowercased()), .bool(true))])
        case "editorSkipApps":
            let name = popupChoice("editorSkipApps")
            guard let bundleID = appChoices().first(where: { $0.name == name })?.bundleID
            else { return }
            writeEntries(set: [(entryPath(.editorSkipApps, bundleID.lowercased()), .bool(true))])
        case "excludePatterns":
            let pattern = fieldText("excludePatterns")
            guard !pattern.isEmpty else { return }
            writeEntries(set: [(entryPath(.excludePatterns, pattern), .bool(true))])
        case "draftWords":
            let word = fieldText("draftWords").trimmingCharacters(in: .whitespaces)
            guard !word.isEmpty else { return }
            writeEntries(set: [(entryPath(.draftWords, word), .bool(true))])
        case "keyRemaps":
            let code = fieldText("keyRemaps")
            let name = popupChoice("keys.name")
            guard Int64(code) != nil, !name.isEmpty else { return }
            writeEntries(set: [(entryPath(.keyRemaps, code), .string(name))])
        default:
            break
        }
    }

    // MARK: - Search pane

    private func buildSearchPane() -> NSView {
        let list = NSStackView()
        list.orientation = .vertical
        list.alignment = .leading
        list.spacing = Grid.section
        let backRow = Keycaps.line([
            .init(["esc"], place.map { sections[$0].name } ?? "Settings",
                  action: { [weak self] in self?.searchBackPressed() }),
        ])
        list.addArrangedSubview(backRow)

        // The search is a field like every other: a well 32 tall holding the
        // key that opens it, 12 in, and the words 12 after it.
        let well = WellView()
        let field = InputField()
        field.setPlaceholder(ask == nil ? "Search every setting" : "Search, or ask in your own words")
        field.setRole(.body)
        field.textColor = BarTheme.ink
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.delegate = self
        field.translatesAutoresizingMaskIntoConstraints = false
        well.addSubview(field)
        well.hold(field)
        NSLayoutConstraint.activate([
            well.widthAnchor.constraint(equalToConstant: Self.contentWidth),
            well.heightAnchor.constraint(equalToConstant: BarTheme.fieldHeight),
            field.leadingAnchor.constraint(equalTo: well.leadingAnchor, constant: BarTheme.wordPadding),
            field.trailingAnchor.constraint(equalTo: well.trailingAnchor, constant: -BarTheme.wordPadding),
            field.centerYAnchor.constraint(equalTo: well.centerYAnchor),
        ])
        searchField = field
        list.addArrangedSubview(well)

        let results = NSStackView()
        results.orientation = .vertical
        results.alignment = .leading
        // Rows in a pane stand 2 apart, so a slab's side never touches the next.
        results.spacing = BarTheme.rowGap
        results.translatesAutoresizingMaskIntoConstraints = false
        hitsStack = results
        list.addArrangedSubview(results)
        renderHits()
        return list
    }

    @objc private func searchBackPressed() {
        send(.browse)
        suggestion = nil
        render()
    }

    @objc private func hitClicked(_ gesture: NSClickGestureRecognizer) {
        guard let view = gesture.view, let index = hitsStack?.arrangedSubviews.firstIndex(of: view) else { return }
        let shown = shownHits
        guard shown.indices.contains(index) else { return }
        land(on: shown[index])
    }

    private func renderHits() {
        guard let hitsStack else { return }
        for view in hitsStack.arrangedSubviews { view.removeFromSuperview() }
        let width = Self.contentWidth
        for (index, hit) in shownHits.enumerated() {
            let selected = index == hitSelection
            // A result is a row of the row contract: what it is (its title, and
            // the place it lives in, quiet), then its keys at the end, the
            // acting key last. The chosen result is the launcher's chosen row:
            // the slab, and ⏎ on it, the key that lands there, lit. The address
            // rests, one key per keystroke, 4 apart.
            let row = HitRow(height: BarTheme.rowHeight, titleRole: .label)
            row.widthAnchor.constraint(equalToConstant: width).isActive = true
            row.title.stringValue = hit.title
            let place = label(hit.sectionName, role: .meta, color: BarTheme.secondaryColor)
            row.titleLine.addArrangedSubview(place)
            row.titleLine.setCustomSpacing(Grid.part, after: row.title)
            let parts = hit.address.split(separator: " ").map(String.init)
            var trailing: [NSView] = []
            if index == 0, suggestion != nil {
                trailing.append(KeyWords("Suggested"))
            }
            trailing.append(KeyStrokes(parts))
            if selected {
                let enter = Key("⏎")
                enter.lit = true
                trailing.append(enter)
            }
            row.setTrailing(trailing)
            row.choose(selected)
            row.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(hitClicked(_:))))
            row.setAccessibilityElement(true)
            row.setAccessibilityRole(.button)
            row.setAccessibilityLabel("\(hit.title), \(hit.sectionName), \(hit.address)")
            hitsStack.addArrangedSubview(row)
        }
        let query = searchField?.stringValue ?? ""
        if asking {
            hitsStack.addArrangedSubview(label("Reading the question", role: .meta, color: BarTheme.secondaryColor))
        } else if shownHits.isEmpty, !query.isEmpty {
            hitsStack.addArrangedSubview(label("Nothing matches", role: .body, color: BarTheme.secondaryColor))
        }
    }

    // MARK: - The landing

    private weak var landing: NSView?
    /// The slab under the place the pointer is on, on the overview.
    private weak var hoveredPlace: NSView?

    /// The row a search landed on is the slab, the way a bar's chosen row
    /// is: there at once and gone at once. It is a chosen row, not an alarm,
    /// so it neither glows nor settles.
    private func addLanding(to row: NSView) {
        landing = raise(row, sides: 0, ends: 0)
        DispatchQueue.main.async { [weak row] in
            row?.scrollToVisible(row?.bounds.insetBy(dx: 0, dy: -Grid.section) ?? .zero)
        }
    }

    /// Make a row the slab, the one way this window says chosen: a landing,
    /// the entry the keys are on, the result picked. The step reaches `sides`
    /// past the row's sides and `ends` past its top and bottom; a negative
    /// reach tucks it inside. The side stands inside the step's frame, as
    /// every side does.
    @discardableResult
    private func raise(_ row: NSView, sides: CGFloat, ends: CGFloat) -> NSView {
        let step = LandingStep()
        step.translatesAutoresizingMaskIntoConstraints = false
        step.setupSlab()
        step.choose(true)
        row.addSubview(step, positioned: .below, relativeTo: nil)
        NSLayoutConstraint.activate([
            step.topAnchor.constraint(equalTo: row.topAnchor, constant: -ends),
            step.bottomAnchor.constraint(equalTo: row.bottomAnchor, constant: ends),
            step.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: -sides),
            step.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: sides),
        ])
        return step
    }

    /// The landing is over: the row settles back, and is not raised again.
    private func clearLanding() {
        guard landed != nil else { return }
        landed = nil
        removeLanding()
    }

    private func removeLanding() {
        landing?.removeFromSuperview()
        landing = nil
    }

    // MARK: - Pieces

    /// The mark in the accent, its faces shaded the way the icon
    /// is, from the one definition everything draws the mark from.
    static func markImage(size: CGFloat) -> NSImage {
        let rgb = BarTheme.accentMark
        return NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            let radius = rect.width / 2 * 0.96
            let center = NSPoint(x: rect.midX, y: rect.midY)
            for face in Mark.faces {
                let fill = Mark.fill(tone: face.tone, accent: rgb)
                let color = NSColor(srgbRed: fill.red, green: fill.green, blue: fill.blue, alpha: 1)
                let path = NSBezierPath()
                for (i, point) in face.points.enumerated() {
                    let p = NSPoint(x: center.x + point.x * radius, y: center.y - point.y * radius)
                    if i == 0 { path.move(to: p) } else { path.line(to: p) }
                }
                path.close()
                color.setFill(); color.setStroke()
                path.lineWidth = 0.5
                path.lineJoinStyle = .round
                path.fill(); path.stroke()
            }
            return true
        }
    }

    /// A place's picture: shipped in the app's resources beside the
    /// doors. A bare build (the tests, `swift run`) finds them in the
    /// checkout's packaging folder, and without either the card is empty.
    static func picture(_ name: String) -> NSImage? {
        guard !name.isEmpty, let night = file(name) else { return nil }
        return TonedPicture.make(night: night, day: file(name + "-sand"))
    }

    private static func file(_ name: String) -> NSImage? {
        if let url = Bundle.main.url(forResource: name, withExtension: "png") { return NSImage(contentsOf: url) }
        #if DEBUG
        let packaging = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("packaging")
        for folder in ["places", "doors"] {
            let url = packaging.appendingPathComponent(folder).appendingPathComponent("\(name).png")
            if let image = NSImage(contentsOf: url) { return image }
        }
        #endif
        return nil
    }

    /// One group's card: a flat pane of its own on the window's, rounded on
    /// the ladder, with a hairline round it. It is not pressed, so it stands
    /// on nothing.
    static func card() -> NSView {
        let card = ToneView(fill: BarTheme.paneFill,
                            edge: BarTheme.hairline, edgeWidth: Ceramic.Edge.line,
                            radius: BarTheme.surfaceRadius)
        card.translatesAutoresizingMaskIntoConstraints = false
        return card
    }

    static func hairline(width: CGFloat) -> NSView {
        let line = ToneView(fill: BarTheme.hairline)
        line.translatesAutoresizingMaskIntoConstraints = false
        line.heightAnchor.constraint(equalToConstant: 1).isActive = true
        line.widthAnchor.constraint(equalToConstant: width).isActive = true
        return line
    }

    static func dot() -> NSView {
        let dot = RowDot(.ink)
        dot.setAccessibilityElement(true)
        dot.setAccessibilityLabel("Set by you")
        return dot
    }

    private func editableField(_ value: String, width: CGFloat, quiet: Bool = false) -> NSTextField {
        let field = WellField(frame: .zero)
        field.stringValue = value
        field.setRole(.body)
        field.textColor = quiet ? BarTheme.secondaryColor : BarTheme.ink
        field.delegate = self
        // No target/action on purpose: an action fires on *every* end of
        // editing, so a re-render or a tab committed half-typed values.
        // Return commits through the delegate instead.
        field.widthAnchor.constraint(equalToConstant: width).isActive = true
        editableFields.append(field)
        return field
    }

    private func spacer(vertical: Bool = false) -> NSView {
        let view = NSView()
        let axis: NSLayoutConstraint.Orientation = vertical ? .vertical : .horizontal
        view.setContentHuggingPriority(.init(1), for: axis)
        view.setContentCompressionResistancePriority(.init(1), for: axis)
        return view
    }

    private func label(_ text: String, role: BarTheme.Role,
                       color: NSColor) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.setRole(role)
        field.textColor = color
        field.lineBreakMode = .byTruncatingTail
        return field
    }

    // MARK: - Staging

    #if DEBUG
    /// `lodestar __strip-preview 89` stages the overview, 90…98 each place.
    static func preview(_ index: Int) -> SettingsController {
        let controller = SettingsController()
        let (config, _) = Config.load()
        controller.config = config
        controller.machineState = {
            var detected: [SettingsModel.DetectedProfile] = []
            for browser in Browser.allCases {
                for name in BrowserProfiles.displayNames(for: browser) {
                    detected.append(SettingsModel.DetectedProfile(
                        browser: browser.rawValue, browserLabel: browser.label, name: name))
                }
            }
            var state = SettingsModel.MachineState(accessibility: "Granted", screenRecording: "Not asked yet",
                         calendars: "Granted", browserRole: "Brave holds the role.",
                         detectedProfiles: detected)
            state.browserAccess = BrowserProfiles.access()
            state.isDark = Tone.systemDark
            return state
        }
        controller.nav = SettingsModel.Navigation(location: index < 0 ? .overview : .place(index))
        DispatchQueue.main.async {
            controller.open(place: index < 0 ? nil : index)
            let env = ProcessInfo.processInfo.environment
            // LODESTAR_SETTINGS_SEARCH stages the search with a query typed;
            // LODESTAR_SETTINGS_LAND ("5 d") stages a landing on that row.
            if let query = env["LODESTAR_SETTINGS_SEARCH"] {
                controller.searchPressed()
                controller.searchField?.stringValue = query
                controller.hits = SettingsModel.search(query, in: controller.sections)
                controller.hitSelection = 0
                controller.renderHits()
            }
            if let land = env["LODESTAR_SETTINGS_LAND"], let place = Int(land.prefix(1)),
               controller.sections.indices.contains(place),
               let row = controller.sections[place].rows.firstIndex(where: { $0.letter == String(land.suffix(1)) }) {
                let section = controller.sections[place]
                controller.land(on: SettingsModel.Hit(section: place, row: row, title: section.rows[row].title,
                                                      sectionName: section.name, address: land))
            }
        }
        return controller
    }
    #endif
}

/// AppKit scroll views grow content upward without this; settings read
/// top-down like every document.
private final class FlippedView: NSView {
    override var isFlipped: Bool { true }

    static func wrapping(_ stack: NSStackView, width: CGFloat) -> FlippedView {
        let view = FlippedView()
        view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.topAnchor, constant: Grid.hair),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: Grid.close),
            stack.widthAnchor.constraint(equalToConstant: width - Grid.close * 2),
            view.widthAnchor.constraint(equalToConstant: width),
            view.bottomAnchor.constraint(greaterThanOrEqualTo: stack.bottomAnchor, constant: Grid.margin),
        ])
        return view
    }
}

extension SettingsController {
    /// For the tests: a key pressed while browsing, as the panel delivers it.
    @discardableResult
    func pressForTesting(_ key: String) -> Bool { browsingKey(key) }
    /// For the tests: a key as the panel's key handler takes it, before
    /// any field or layer sees it.
    @discardableResult
    func keyForTesting(_ key: String) -> Bool {
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                     windowNumber: 0, context: nil, characters: key,
                                     charactersIgnoringModifiers: key, isARepeat: false, keyCode: 0)!
        return handle(key: key, event: event)
    }
    /// For the tests: a search landing on a row.
    func landForTesting(place: Int, row: Int) {
        land(on: SettingsModel.Hit(section: place, row: row, title: "", sectionName: "", address: ""))
    }
    /// For the tests: is a landing border on screen, and on which row?
    var landingForTesting: Int? { landing?.superview == nil ? nil : landedRow }
    /// For the tests: whether a list has the keys.
    var inListForTesting: Bool { listFocus != nil }
    /// For the tests: words typed into the search field, as typing tells it.
    func typeSearchForTesting(_ query: String) {
        guard let searchField else { return }
        searchField.stringValue = query
        controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: searchField))
    }
    /// For the tests: the place open, nil on the overview.
    var placeForTesting: Int? { place }
    /// For the tests: the page open, by name.
    var pageForTesting: String? { openPage }

    /// A table entry's Remove, and an add line's inputs and its Add.
    func removeEntryForTesting(kind: SettingsModel.TableKind, key: String) { removeEntry(kind: kind, key: key) }
    func addInputForTesting(_ key: String) -> NSControl? { addInputs[key] }
    func addForTesting(_ id: String) { performAdd(id) }
    /// For the tests: the place the scoped door chose.
    func openForTesting(place name: String?) { open(place: name.flatMap { SettingsModel.placeIndex($0) }) }
    /// For the tests: a page opened from the place it was reached from.
    func openForTesting(page name: String) { open(page: name) }

    /// For the tests: the switch standing for a config path right now.
    func switchView(for path: String) -> AccentSwitch? { switches[path] }
    /// For the tests: the places as the model made them.
    var sectionsForTesting: [SettingsModel.Section] { sections }
    /// For the tests: every menu the drawn place holds, with its row's path
    /// and the values its items stand for, in the row's order.
    var choicesForTesting: [(path: String, options: [String], popup: NSPopUpButton)] {
        popups.sorted { $0.key < $1.key }.compactMap { index, popup in
            guard current.rows.indices.contains(index),
                  case .choice(let options, _, _) = current.rows[index].control else { return nil }
            return (current.rows[index].path, options, popup)
        }
    }
    /// For the tests and the pictures: one setting as a place draws it.
    func settingRowForTesting(_ row: SettingsModel.Row, index: Int = 0, width: CGFloat, letterWidth: CGFloat) -> NSView {
        buildRow(row, index: index, width: width, letterWidth: letterWidth)
    }
    /// For the tests: a render, the way a config write causes one.
    func rerender() { render() }
    /// For the tests: a place drawn without the window ever being shown.
    func renderForTesting(place index: Int?) {
        nav.location = index.map { .place($0) } ?? .overview
        render()
    }
    /// For the tests: a search with a query typed and its first result
    /// picked, drawn without the window being shown.
    func searchForTesting(_ query: String) {
        searchPressed()
        searchField?.stringValue = query
        // As typed: the caret stands at the end of the words.
        searchField?.currentEditor()?.selectedRange = NSRange(location: (query as NSString).length, length: 0)
        hits = SettingsModel.search(query, in: sections)
        hitSelection = 0
        renderHits()
    }
    /// For the tests: every word drawn in the window, and every view of a
    /// kind, found by walking the views.
    var shownTextsForTesting: [String] { Self.views(in: root, of: NSTextField.self).map(\.stringValue) }
    func viewsForTesting<T: NSView>(of kind: T.Type) -> [T] { Self.views(in: root, of: kind) }
    var searchRowsForTesting: [NSView] { hitsStack?.arrangedSubviews ?? [] }
    private static func views<T: NSView>(in view: NSView, of kind: T.Type) -> [T] {
        ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { views(in: $0, of: kind) }
    }

    /// Machine state moved (a model downloading): drawn again when the
    /// pane is open and nothing is being typed into it — a render
    /// rebuilds the fields, and a half-typed word must not be lost to a
    /// progress figure.
    func machineStateChanged() {
        guard panel.isVisible, layer != .editing else { return }
        render()
    }
}


/// The slab a Settings row is when a search lands on it or the keys are on
/// it: the bars' own chosen row. It lies behind the row's own content, which
/// someone else built, so it takes the row into the look inside a slab, and
/// gives it back when it goes.
final class LandingStep: SlabRow {
    private var held: Slab.Flip?

    override init(frame: NSRect) {
        super.init(frame: frame)
        flipsLook = false
        reservesTop = true
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidMoveToSuperview() {
        held?.active = false
        held = superview.map { Slab.Flip($0, active: true) }
        super.viewDidMoveToSuperview()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        held?.settle()
    }
}


/// An add bar's profile choice in two popups: the browser, starting on the
/// default, then only its profiles. A link may instead inherit, which hides
/// the second popup: there is no profile to choose.
final class ProfilePair: NSObject {
    let browserPopup = SettingsController.makePopUp()
    let profilePopup = SettingsController.makePopUp()
    private let inherit: Bool
    /// Browser label → (profile name, reference), in the browser popup's order.
    private let shelves: [(label: String, profiles: [(name: String, token: String)])]

    init(detected: [SettingsModel.DetectedProfile], defaultBrowser: Browser?, inherit: Bool) {
        self.inherit = inherit
        var shelves: [(label: String, profiles: [(name: String, token: String)])] = []
        var order = Browser.allCases
        if let defaultBrowser, let index = order.firstIndex(of: defaultBrowser) {
            order.insert(order.remove(at: index), at: 0)
        }
        for browser in order {
            let profiles = detected.filter { $0.browser == browser.rawValue }
                .map { (name: $0.name, token: SettingsModel.profileReference(browser: $0.browser, name: $0.name)) }
            guard !profiles.isEmpty else { continue }
            shelves.append((browser.label, profiles))
        }
        self.shelves = shelves
        super.init()
        let titles = (inherit ? ["Inherit"] : []) + shelves.map(\.label)
        browserPopup.addItems(withTitles: titles.isEmpty ? ["none found"] : titles)
        browserPopup.target = self
        browserPopup.action = #selector(browserChanged)
        browserPopup.setAccessibilityLabel("Browser")
        profilePopup.setAccessibilityLabel("Profile")
        // A new link follows the rules until a profile is chosen for it; a
        // rule or a calendar starts on the default browser.
        browserPopup.selectItem(at: 0)
        fillProfiles()
    }

    private var shelfIndex: Int? {
        let index = browserPopup.indexOfSelectedItem - (inherit ? 1 : 0)
        return shelves.indices.contains(index) ? index : nil
    }

    @objc private func browserChanged() { fillProfiles() }

    private func fillProfiles() {
        profilePopup.removeAllItems()
        guard let index = shelfIndex else {
            profilePopup.isHidden = true
            return
        }
        profilePopup.isHidden = false
        profilePopup.addItems(withTitles: shelves[index].profiles.map(\.name))
    }

    /// The chosen reference, "inherit", or nil when nothing can be chosen.
    var token: String? {
        guard let index = shelfIndex else { return inherit ? "inherit" : nil }
        let profiles = shelves[index].profiles
        guard profiles.indices.contains(profilePopup.indexOfSelectedItem) else { return nil }
        return profiles[profilePopup.indexOfSelectedItem].token
    }

    /// Show a stored reference. Case folds away: the config may hold
    /// `brave:xonar` for a profile the browser spells `Xonar`.
    func select(_ key: String?) {
        guard let key else {
            browserPopup.selectItem(at: 0)
            fillProfiles()
            return
        }
        for (index, shelf) in shelves.enumerated() {
            guard let row = shelf.profiles.firstIndex(where: { $0.token.lowercased() == key.lowercased() }) else {
                continue
            }
            browserPopup.selectItem(at: index + (inherit ? 1 : 0))
            fillProfiles()
            profilePopup.selectItem(at: row)
            return
        }
    }
}
