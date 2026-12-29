import AppKit
import LodestarConfig
import LodestarCore
import LodestarNavigator
import LodestarRecords
import LodestarShell
import LodestarWindows
import Stoic

package final class SettingsController: NSObject, NSTextFieldDelegate {
    package var dismissSheet: () -> Bool = { false }

    package var config = Config() {
        didSet {
            if panel.isVisible {
                render()
            }
        }
    }

    package var apply: ((String, ConfigValue) -> String?)?
    package var applyEntries: (([[String]], [([String], ConfigValue)]) -> String?)?
    package var machineState: () -> SettingsModel.MachineState = { .init() }
    package var editLetters: ((_ remove: [String]?, _ add: (letters: [String], app: String)?) -> String?)?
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

    package var calendarChoices: () -> [String] = { [] }
    package var appDisplayName: (String) -> String? = { _ in nil }
    package var appIcon: (String) -> NSImage? = { _ in nil }
    package var problems: () -> [String] = { [] }
    package var attachedKeyboards: () -> [SettingsModel.Keyboard] = { [] }
    package var heardWheels: () -> [SettingsModel.Wheel] = { [] }
    package var heardSecurityKeys: () -> [SettingsModel.SecurityKey] = { [] }
    package var litWheels: () -> Set<String> = { [] }
    package var miceShowing: (Bool) -> Void = { _ in }
    package var appChoices: () -> [(name: String, bundleID: String)] = { [] }
    package var perform: (String) -> Void = { _ in }
    package var undo: () -> Bool = { false }
    package var redo: () -> Bool = { false }
    package var ask: ((String, [SettingsModel.Section], @escaping (String?) -> Void) -> Void)?

    private let panel = KeyablePanel(
        contentRect: BarTheme.unplaced,
        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true,
    )
    private let root = NSView()

    private var sections: [SettingsModel.Section] = []
    private var nav = SettingsModel.Navigation()
    private func send(_ event: SettingsModel.NavigationEvent) {
        if case let .to(next, _) = SettingsModel.transition(from: nav, on: event) {
            nav = next
        }
    }

    private var place: Int? {
        nav.place
    }

    private var pageReturn: Int? {
        if case let .page(_, returnTo) = nav.location {
            return returnTo
        }
        return nil
    }

    private var armedAction: Int? {
        if case let .armed(action) = nav.focus {
            return action
        }
        return nil
    }

    private var landed: (place: Int?, page: String?, row: Int)?
    private var landedRow: Int? {
        guard let landed, landed.place == place, landed.page == openPage else { return nil }
        return landed.row
    }

    private var suggestion: SettingsModel.Hit?
    private var asking: Bool {
        nav.asking
    }

    private var layer: SettingsModel.Layer {
        nav.layer
    }

    private var labeled: [String: Int] = [:]
    private var rowViews: [Int: NSView] = [:]
    private var fields: [Int: NSTextField] = [:]
    private var popups: [Int: NSPopUpButton] = [:]
    private var switches: [String: AccentSwitch] = [:]
    private var recycledSwitches: [String: AccentSwitch] = [:]
    private var editableFields: [NSTextField] = []
    private var searchField: NSTextField?
    private var hits: [SettingsModel.Hit] = []
    private var hitSelection = 0
    private var hitsStack: NSStackView?
    private var highlightRow: Int?
    private var placeViews: [NSView] = []
    private var addInputs: [String: NSControl] = [:]
    private var addBars: [NSView] = []
    private var inlineEdit: (kind: SettingsModel.TableKind, key: String)? {
        if case let .inline(kind, key) = nav.focus {
            return (kind, key)
        }
        return nil
    }

    private func editing(_ kind: SettingsModel.TableKind) -> String? {
        inlineEdit.flatMap { $0.kind == kind ? $0.key : nil }
    }

    private var listFocus: (row: Int, entry: Int)? {
        if case let .list(row, entry) = nav.focus {
            return (row, entry)
        }
        return nil
    }

    private struct ArmedRow: Equatable {
        var place: Int?
        var page: String?
        var row: Int
        var path: String
    }

    private var armedRow: ArmedRow?
    private var profilePairs: [String: ProfilePair] = [:]
    private var lastRenderedPane: Int? = -1
    private var pages: [SettingsModel.Section] = []
    private var openPage: String? {
        nav.page
    }

    private var selectedKeyboard: String?
    private var lastRenderedPage: String?
    private var deviceWatch = KeyboardWatch()
    private var deviceTurns: Timer?
    private var miceAreShowing = false
    private var wheelEntries: [SettingsModel.WheelEntry] = []
    private var lockKeyEntries: [SettingsModel.SecurityKeyEntry] = []
    private var renaming: String?
    private weak var renameField: NSTextField?
    private var lit: Set<String> = []

    private var current: SettingsModel.Section {
        openPage.flatMap { name in pages.first { $0.name == name } } ?? sections[place ?? 0]
    }

    private var doctorCache: (machine: SettingsModel.MachineState,
                              problems: [String], at: AnyClock.Instant)?
    private var detectedProfiles: [SettingsModel.DetectedProfile] = []
    private weak var paneScroll: NSScrollView?
    private var inTrack: [NSTextField] = []

    private static let width: CGFloat = 1000
    private static let height: CGFloat = 680
    private static let margin = Grid.margin
    private static let contentWidth = width - margin * 2
    private static let contentHeight = height - margin * 2
    private static let leftColumn: CGFloat = 224
    private static let pageCard = NSSize(width: leftColumn, height: 176)
    private static let pagePicture = NSSize(width: 192, height: 144)
    private static let placePicture = NSSize(width: 120, height: 90)
    private static let placeTile = NSSize(width: 180, height: 136)
    private static let placeSlabReach: CGFloat = Grid.tight * 2
    private static let ring = NSSize(width: 370, height: 242)
    private static let readoutWidth: CGFloat = 224

    override package init() {
        super.init()
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.isReleasedWhenClosed = false
        panel.isMovable = true
        panel.isMovableByWindowBackground = true
        panel.styleMask.remove(.nonactivatingPanel)
        panel.autorecalculatesKeyViewLoop = true
        panel.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]
        SoftShadow.host(root, in: panel, cornerRadius: BarTheme.surfaceRadius)
        _ = Ceramic.installPane(in: root, cornerRadius: BarTheme.surfaceRadius)
        panel.onKeyDown = { [weak self] event in
            guard let self, let key = Keys.name(for: Int64(event.keyCode)) else { return false }
            return handle(key: key, event: event)
        }
    }

    package var isVisible: Bool {
        panel.isVisible
    }

    private var clickMonitor: Any?

    private func watchClicks() {
        guard clickMonitor == nil else { return }
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) {
            [weak self] event in
            guard let self, event.window === self.panel else { return event }
            clearLanding()
            guard !panel.isKeyWindow else { return event }
            SystemEvents.activateLodestar()
            panel.makeKeyAndOrderFront(nil)
            return event
        }
    }

    private func unwatchClicks() {
        if let clickMonitor {
            NSEvent.removeMonitor(clickMonitor)
        }
        clickMonitor = nil
    }

    package func toggle(place name: String? = nil) {
        if isVisible {
            close(); return
        }
        open(place: name.flatMap { SettingsModel.placeIndex($0) })
    }

    package func open(atPane index: Int) {
        open(place: index)
    }

    package func open(place index: Int? = nil) {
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
        panel.makeFirstResponder(nil)
    }

    package func close() {
        unwatchClicks()
        stopDeviceWatch()
        panel.orderOut(nil)
    }

    private var miceOnScreen: Bool {
        openPage == nil && place != nil && place == SettingsModel.placeIndex("Input")
    }

    private func watchedDevices() -> [String]? {
        if openPage == SettingsModel.keyboardsPage {
            return attachedKeyboards().map(\.id)
        }
        return miceOnScreen ? heardWheels().map { "\($0.id) \($0.present)" }.sorted() : nil
    }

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

    private func deviceWatchTick() {
        guard let ids = watchedDevices() else {
            stopDeviceWatch()
            return
        }
        if deviceWatch.shouldRedraw(ids) {
            render()
        }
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

    private func activeField() -> NSTextField? {
        guard let editor = panel.firstResponder as? NSTextView,
              let field = editor.delegate as? NSTextField else { return nil }
        return field
    }

    private func inEditingContext() -> Bool {
        if let field = activeField(), field !== searchField {
            return true
        }
        guard let responder = panel.firstResponder as? NSView else { return false }
        if addInputs.values.contains(where: { responder === $0
                || responder.isDescendant(of: $0)
        }) {
            return true
        }
        return addBars.contains { responder.isDescendant(of: $0) }
    }

    private var shiftHeld = false

    private func handle(key: String, event: NSEvent) -> Bool {
        if key != "return" {
            clearLanding()
        }
        if event.modifierFlags.contains(.command) {
            guard key == "z", !inEditingContext(), layer != .searching else { return false }
            if event.modifierFlags.contains(.shift) {
                _ = redo()
            } else if !undo() {
                NSSound.beep()
            }
            return true
        }
        shiftHeld = event.modifierFlags.contains(.shift)
        if let control = panel.firstResponder as? NSControl,
           control.window === panel, !(control is NSTextField)
        {
            let inBar = addBars.contains { control.isDescendant(of: $0) }
            switch key {
            case "space", "return":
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
                if inBar {
                    return false
                }
            }
        }
        if inEditingContext() {
            if key == "escape" {
                panel.makeFirstResponder(nil)
                send(.browse)
                render()
                return true
            }
            return false
        }
        if key == "tab" {
            return false
        }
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
        if listFocus != nil {
            return listKey(key)
        }
        if let armed = armedAction {
            send(.browse)
            if place != nil || openPage != nil, current.rows.indices.contains(armed),
               current.rows[armed].letter == key, let action = current.rows[armed].action
            {
                perform(action.id)
                render()
                return true
            }
            render()
        }
        if key == "return", let armed = armedRow {
            armedRow = nil
            if armed.place == place, armed.page == openPage,
               current.rows.indices.contains(armed.row), current.rows[armed.row].path == armed.path
            {
                activate(row: armed.row)
                return true
            }
        }
        if key != "return" {
            armedRow = nil
        }
        if key == "escape" {
            if dismissSheet() {
                return true
            }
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
            if let searchField {
                panel.makeFirstResponder(searchField)
            }
            return true
        }
        if let index = paneAddress(key) {
            go(to: index)
            return true
        }
        if place != nil || openPage != nil, let row = current.rows.firstIndex(where: { $0.letter == key }) {
            if shiftHeld, current.rows[row].rename != nil {
                startRename(row: row)
            } else {
                activate(row: row)
            }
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

    private func paneAddress(_ key: String) -> Int? {
        SettingsModel.pane(forKey: key, count: sections.count)
    }

    private func listKey(_ key: String) -> Bool {
        guard let focus = listFocus, current.rows.indices.contains(focus.row),
              case let .table(kind, entries) = current.rows[focus.row].control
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
            send(entries.count <= 1 ? .browse : .moveList(entry: max(0, focus.entry - 1)))
            removeEntry(kind: kind, key: entries[focus.entry].key)
        case "a":
            send(.browse)
            render()
            if let input = addInputs[addKey(kind)] {
                panel.makeFirstResponder(input)
            }
        default:
            if let index = paneAddress(key) {
                go(to: index)
            }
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

    private var shownHits: [SettingsModel.Hit] {
        var list = hits
        if let suggestion {
            list.removeAll { $0 == suggestion }; list.insert(suggestion, at: 0)
        }
        return Array(list.prefix(12))
    }

    private func land(on hit: SettingsModel.Hit) {
        send(.land(place: hit.section))
        suggestion = nil
        highlightRow = hit.row
        landed = (hit.section, nil, hit.row)
        render()
    }

    package func controlTextDidChange(_ notification: Notification) {
        guard layer == .searching, let field = searchField,
              (notification.object as? NSTextField) === field else { return }
        let query = field.stringValue
        hits = SettingsModel.search(query, in: sections)
        hitSelection = 0
        suggestion = nil
        let words = query.split(separator: " ").count
        if words < 3, asking {
            send(.answered)
        }
        guard words >= 3, let ask else {
            renderHits()
            return
        }
        send(.ask)
        renderHits()
        ask(query, sections) { [weak self] name in
            guard let self, layer == .searching, searchField?.stringValue == query else { return }
            send(.answered)
            if let name, let hit = SettingsModel.hit(forName: name, in: sections) {
                suggestion = hit
            }
            hitSelection = 0
            renderHits()
        }
    }

    private func activate(row index: Int) {
        guard current.rows.indices.contains(index) else { return }
        let row = current.rows[index]
        if row.dimmed {
            return
        }
        switch row.control {
        case let .toggle(value):
            toggle(row, to: !value)
        case .choice:
            popups[index]?.performClick(nil)
        case .number, .text:
            if let field = fields[index] {
                send(.edit)
                panel.makeFirstResponder(field)
            }
        case let .table(kind, entries):
            if !entries.isEmpty {
                send(.focusList(row: index, entry: 0))
                render()
            } else if let input = addInputs[addKey(kind)] {
                panel.makeFirstResponder(input)
            }
        case let .page(name):
            open(page: name)
        case let .folder(value):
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

    package func control(_ control: NSControl, textView _: NSTextView,
                         doCommandBy commandSelector: Selector) -> Bool
    {
        guard commandSelector == #selector(NSResponder.insertNewline(_:)),
              let field = control as? NSTextField, field !== searchField else { return false }
        commit(field)
        return true
    }

    package func controlTextDidEndEditing(_ notification: Notification) {
        guard let field = notification.object as? NSTextField,
              field !== searchField,
              let path = field.identifier?.rawValue, !path.isEmpty,
              !path.hasPrefix("bar|") else { return }
        if path.hasPrefix(Self.renamePrefix) {
            guard renaming != nil else { return }
            renaming = nil
            send(.browse)
            DispatchQueue.main.async { [weak self] in self?.render() }
            return
        }
        let movement = notification.userInfo?["NSTextMovement"] as? Int
        guard movement != NSTextMovement.return.rawValue,
              let row = fieldRow(path)
        else { return }
        switch row.control {
        case let .number(value, _, _, _): field.stringValue = String(value)
        case let .text(value, _): field.stringValue = value
        default: break
        }
    }

    private func commit(_ field: NSTextField) {
        if let id = field.identifier?.rawValue, id.hasPrefix("bar|") {
            performAdd(String(id.dropFirst(4)))
            return
        }
        if let id = field.identifier?.rawValue, id.hasPrefix(Self.renamePrefix) {
            renaming = nil
            if let key = lockKeyID(of: String(id.dropFirst(Self.renamePrefix.count))) {
                nameLockKey(key, field.stringValue)
            }
            panel.makeFirstResponder(nil)
            send(.browse)
            render()
            return
        }
        guard let path = field.identifier?.rawValue, !path.isEmpty,
              let row = fieldRow(path)
        else { return }
        switch row.control {
        case let .number(_, low, high, _):
            guard let typed = Self.number(from: field.stringValue) else {
                NSSound.beep()
                panel.makeFirstResponder(nil)
                send(.browse)
                render()
                return
            }
            write(row.path, .int(max(low, min(high, typed))))
        case .text:
            write(row.path, .string(field.stringValue))
        default:
            break
        }
        panel.makeFirstResponder(nil)
        send(.browse)
    }

    static func number(from typed: String) -> Int? {
        let text = typed.filter { !$0.isWhitespace && !"'’_".contains($0) }
        if text.wholeMatch(of: #/-?\d{1,3}(?:,\d{3})+|-?\d{1,3}(?:\.\d{3})+/#) != nil {
            return Int(text.filter { $0 != "," && $0 != "." })
        }
        return Int(text)
    }

    private func isTaken(_ kind: SettingsModel.TableKind, _ key: String, by entries: some Sequence<String>) -> Bool {
        guard editing(kind) != key, entries.contains(where: { $0.lowercased() == key }) else { return false }
        Log.info("settings", ["add": "\(kind)", "refused": "that name is already in the list"])
        NSSound.beep()
        return true
    }

    private func toggle(_ row: SettingsModel.Row, to on: Bool) {
        if let id = lockKeyID(of: row.path) {
            return toggleLockKey(id, to: on)
        }
        guard let id = wheelID(of: row.path) else { return write(row.path, .bool(on)) }
        guard on else { return writeEntries(remove: [wheelPath(id)]) }
        guard let name = wheelEntries.first(where: { $0.id == id })?.name else { return }
        writeEntries(set: [(wheelPath(id), .string(name))])
    }

    private func toggleLockKey(_ id: String, to on: Bool) {
        let path = SettingsModel.lockKeysPath.split(separator: ".").map(String.init) + [id]
        guard on else { return writeEntries(remove: [path]) }
        guard let name = lockKeyEntries.first(where: { $0.id == id })?.name else { return }
        writeEntries(set: [(path, .string(name))])
    }

    private func fieldRow(_ path: String) -> SettingsModel.Row? {
        (sections + pages).lazy.flatMap(\.rows).first { row in
            switch row.control {
            case .number, .text: row.path == path
            default: false
            }
        }
    }

    private static let renamePrefix = "name|"

    private func startRename(row index: Int) {
        guard current.rows.indices.contains(index), current.rows[index].rename != nil else { return }
        renaming = current.rows[index].path
        send(.edit)
        render()
    }

    @objc private func renamePressed(_ sender: NSButton) {
        guard let index = owningRow(of: sender) else { return }
        startRename(row: index)
    }

    private func nameLockKey(_ id: String, _ typed: String) {
        guard let entry = lockKeyEntries.first(where: { $0.id == id && $0.ticked }),
              let name = SettingsModel.lockKeyName(typed, device: entry.device), name != entry.name else { return }
        writeEntries(set: [(SettingsModel.lockKeysPath.split(separator: ".").map(String.init) + [id], .string(name))])
    }

    private func lockKeyID(of path: String) -> String? {
        let table = SettingsModel.lockKeysPath + "."
        return path.hasPrefix(table) ? String(path.dropFirst(table.count)) : nil
    }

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

    @objc private func overviewPressed() {
        showOverview()
    }

    @objc private func searchPressed() {
        send(.search)
        hits = []
        hitSelection = 0
        render()
        if let searchField {
            panel.makeFirstResponder(searchField)
        }
    }

    @objc private func actionPressed(_ sender: NSButton) {
        guard let index = owningRow(of: sender), current.rows.indices.contains(index),
              let action = current.rows[index].action else { return }
        if action.destructive, armedAction != index {
            send(.arm(action: index))
            render()
            return
        }
        if armedAction != nil {
            send(.browse)
        }
        perform(action.id)
        render()
    }

    private func chooseFolder(for path: String, from value: String) {
        let start = URL(fileURLWithPath: (value as NSString).expandingTildeInPath, isDirectory: true)
        guard let chosen = chooseFolder(start) else { return }
        write(path, .string((chosen.path as NSString).abbreviatingWithTildeInPath))
    }

    @objc private func folderPressed(_ sender: NSButton) {
        guard let path = sender.identifier?.rawValue,
              let row = current.rows.first(where: { $0.path == path }),
              case let .folder(value) = row.control else { return }
        chooseFolder(for: path, from: value)
    }

    @objc private func presetPressed(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue else { return }
        let parts = id.split(separator: "|", maxSplits: 2).map(String.init)
        guard parts.count == 3, parts[0] == "preset" else { return }
        write(parts[1], .string(parts[2]))
    }

    @objc private func resetPressed(_ sender: NSButton) {
        guard let dotted = sender.identifier?.rawValue, !dotted.isEmpty else { return }
        let path = dotted.split(separator: ".").map(String.init)
        if dotted.hasPrefix("health.keyboards.") {
            writeEntries(remove: [path])
            return
        }
        if Person.paths.contains(dotted) {
            write(dotted, .string(""))
            return
        }
        guard let value = ConfigFile.defaultTree.value(at: path) else {
            writeEntries(remove: [path])
            return
        }
        write(dotted, value)
    }

    @objc private func togglePressed(_ sender: AccentSwitch) {
        guard let index = owningRow(of: sender) else { return }
        let row = current.rows[index]
        if case let .toggle(value) = row.control, !row.dimmed {
            toggle(row, to: !value)
        } else {
            render()
        }
    }

    @objc private func choicePressed(_ sender: NSPopUpButton) {
        guard let index = owningRow(of: sender) else { return }
        let row = current.rows[index]
        guard case let .choice(options, _, _) = row.control,
              options.indices.contains(sender.indexOfSelectedItem) else { return }
        let chosen = options[sender.indexOfSelectedItem]
        if row.path.hasPrefix("health.keyboards.") {
            let path = row.path.split(separator: ".").map(String.init)
            if chosen.isEmpty {
                writeEntries(remove: [path])
            } else {
                writeEntries(set: [(path, .string(chosen))])
            }
            return
        }
        if chosen.isEmpty, !Person.paths.contains(row.path), ConfigFile.defaultTree.value(at: row.path.split(separator: ".").map(String.init)) == nil {
            writeEntries(remove: [row.path.split(separator: ".").map(String.init)])
            return
        }
        write(row.path, .string(chosen))
    }

    @objc private func selectorPressed(_ sender: NSPopUpButton) {
        guard let index = owningRow(of: sender) else { return }
        let row = current.rows[index]
        guard case let .selector(options, _, _) = row.control,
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

    private func entryPath(_ kind: SettingsModel.TableKind, _ key: String) -> [String] {
        switch kind {
        case .links: ["web", "links", key]
        case .routes: ["web", "routes", key]
        case .calendars: ["meetings", "calendars", key]
        case .excludeApps: ["clipboard", "exclude-apps", key]
        case .excludePatterns: ["clipboard", "exclude", key]
        case .draftWords: ["draft", "words", key]
        case .keyRemaps: ["keys", key]
        case .editorSkipApps: ["editor", "skip-apps", key]
        case .letters: ["graph"] + key.split(separator: " ").map(String.init)
        }
    }

    private func writeEntries(remove removals: [[String]] = [],
                              set sets: [([String], ConfigValue)] = [])
    {
        guard !removals.isEmpty || !sets.isEmpty else { return }
        if let problem = applyEntries?(removals, sets) {
            Log.error("settings", ["write": "entries", "problem": problem])
        }
    }

    private func removeEntry(kind: SettingsModel.TableKind, key: String) {
        if kind == .letters {
            if let problem = editLetters?(key.split(separator: " ").map(String.init), nil) {
                Log.error("settings", ["write": "letters", "problem": problem])
            }
            return
        }
        writeEntries(remove: [entryPath(kind, key)])
    }

    private func linkValue(url: String, profile: String?) -> ConfigValue {
        var table: [String: ConfigValue] = ["url": .string(url)]
        if let profile, !profile.isEmpty {
            table["profile"] = .string(config.browserProfiles[profile.lowercased()]?
                .reference ?? profile)
        }
        return .table(table)
    }

    private func reference(_ key: String) -> String {
        config.browserProfiles[key]?.reference ?? key
    }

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
        if let landed, landed.place != place || landed.page != openPage {
            self.landed = nil
        }
        let keepScroll = lastRenderedPane == place && lastRenderedPage == openPage
        let offset = paneScroll?.contentView.bounds.origin
        lastRenderedPane = place
        lastRenderedPage = openPage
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
        machine.keyboards = attachedKeyboards()
        machine.wheels = heardWheels()
        machine.securityKeys = heardSecurityKeys()
        detectedProfiles = machine.detectedProfiles
        wheelEntries = SettingsModel.wheelSources(config: config, machine: machine)
        lockKeyEntries = SettingsModel.lockKeySources(config: config, machine: machine)
        lit = miceOnScreen ? Set(litWheels().map { "\(SettingsModel.wheelsPath).\($0)" }) : []
        sections = SettingsModel.catalog(config: config, machine: machine,
                                         problems: findings)
        pages = SettingsModel.pages(config: config, machine: machine,
                                    view: SettingsModel.ViewState(selectedKeyboard: selectedKeyboard))
        recycledSwitches = switches
        switches = [:]
        if let responder = panel.firstResponder as? NSView,
           responder !== root, responder.isDescendant(of: root)
        {
            panel.makeFirstResponder(nil)
        }
        for view in root.subviews where view is NSStackView {
            view.removeFromSuperview()
        }
        rowViews = [:]
        fields = [:]
        renameField = nil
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
        for view in root.subviews where view.identifier?.rawValue == "settings.content" {
            view.removeFromSuperview()
        }

        let content: NSView = if layer == .searching {
            buildSearchPane()
        } else if place == nil && openPage == nil {
            buildOverview()
        } else {
            buildPlacePage()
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
        root.layoutSubtreeIfNeeded()
        for field in inTrack where field.frame.width > 0 {
            field.preferredMaxLayoutWidth = field.frame.width
        }
        root.layoutSubtreeIfNeeded()
        if keepScroll, let offset, let paneScroll {
            paneScroll.contentView.scroll(to: offset)
            paneScroll.reflectScrolledClipView(paneScroll.contentView)
        }
        updateDeviceWatch()
        if layer == .searching, let searchField {
            if searchField.stringValue.isEmpty, !hits.isEmpty {
                hits = []
                renderHits()
            }
            panel.makeFirstResponder(searchField)
        }
        if renaming != nil, let renameField {
            renameField.scrollToVisible(renameField.bounds.insetBy(dx: 0, dy: -Grid.section))
            panel.makeFirstResponder(renameField)
            renameField.currentEditor()?.selectAll(nil)
        }
    }

    private final class KeyPopUp: NSPopUpButton, NSMenuDelegate, CeramicDepth {
        private let standing = Standing(rest: Ceramic.Side.control, drawsBody: true)
        private var pressing = false {
            didSet { tint() }
        }

        private var installed = false
        var depth: Ceramic.Depth {
            .standsUp(side: standing.side)
        }

        var drawnSide: CGFloat {
            standing.visibleSide
        }

        private let chevron = NSImageView()
        private static let chevronImage: NSImage? = NSImage.glyph(.choose, size: BarTheme.glyph) { BarTheme.secondaryColor }
        static let chevronWidth: CGFloat = chevronImage?.size.width ?? 0
        private var cachedTitles: [String] = []
        private var cachedWidest: CGFloat = 0

        override class var cellClass: AnyClass? {
            get { KeyPopUpCell.self }
            set {}
        }

        override var intrinsicContentSize: NSSize {
            let size = super.intrinsicContentSize
            let titles = itemTitles
            if titles != cachedTitles {
                cachedTitles = titles
                cachedWidest = titles.map { BarTheme.width(of: $0, in: .control) }.max() ?? 0
            }
            return NSSize(width: ceil(cachedWidest) + BarTheme.wordPadding * 2 + BarTheme.chevronGap + Self.chevronWidth,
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

        override func highlight(_ flag: Bool) {
            super.highlight(flag)
            pressing = flag
            needsLayout = true
        }

        override func draw(_ dirtyRect: NSRect) {
            standing.drawBody()
            NSGraphicsContext.current?.cgContext.saveGState()
            NSGraphicsContext.current?.cgContext.translateBy(x: 0, y: isFlipped ? -standing.lift : standing.lift)
            super.draw(dirtyRect)
            NSGraphicsContext.current?.cgContext.restoreGState()
        }

        override var acceptsFirstResponder: Bool {
            true
        }

        override var canBecomeKeyView: Bool {
            true
        }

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

        var quiet = false {
            didSet {
                if quiet != oldValue {
                    ink()
                }
            }
        }

        private func ink() {
            for item in itemArray where !item.isSeparatorItem {
                let color = quiet || !item.isEnabled ? BarTheme.secondaryColor : BarTheme.ink
                item.attributedTitle = NSAttributedString(
                    string: item.title, attributes: BarTheme.attributes(typeStyle?.role ?? .control, color: color),
                )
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

        func menu(_ menu: NSMenu, willHighlight item: NSMenuItem?) {
            for other in menu.items {
                (other.view as? ChoiceMenuItemView)?.choose(other === item)
            }
        }
    }

    private final class KeyPopUpCell: NSPopUpButtonCell {
        override func titleRect(forBounds rect: NSRect) -> NSRect {
            var title = super.titleRect(forBounds: rect)
            let chevron = KeyPopUp.chevronWidth
            title.origin.x = rect.minX + BarTheme.wordPadding
            title.size.width = max(0, rect.width - BarTheme.wordPadding * 2 - BarTheme.chevronGap - chevron)
            return title
        }
    }

    private final class HandStack: NSStackView {
        var onHover: ((Bool) -> Void)?
        private var tracking: NSTrackingArea?

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: .pointingHand)
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let tracking {
                removeTrackingArea(tracking)
            }
            guard onHover != nil else { return }
            let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                      owner: self, userInfo: nil)
            addTrackingArea(area)
            tracking = area
        }

        override func mouseEntered(with _: NSEvent) {
            onHover?(true)
        }

        override func mouseExited(with _: NSEvent) {
            onHover?(false)
        }
    }

    private func buildOverview() -> NSView {
        let field = FlippedView()
        let width = Self.contentWidth, height = Self.contentHeight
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
            tile.frame = NSRect(x: point.x - Self.placeTile.width / 2, y: point.y - Self.placePicture.height / 2,
                                width: Self.placeTile.width, height: max(Self.placeTile.height, tile.fittingSize.height.rounded(.up)))
            field.addSubview(tile)
            placeViews.append(tile)
        }

        let title = label("Settings", role: .roomTitle, color: BarTheme.ink)
        title.sizeToFit()
        title.frame.origin = .zero
        field.addSubview(title)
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
        if section.attention {
            head.addArrangedSubview(Self.dot())
        }
        tile.addArrangedSubview(LegendRow(head))
        tile.addArrangedSubview(label(section.status, role: .meta,
                                      color: BarTheme.secondaryColor))
        tile.setAccessibilityElement(true)
        tile.setAccessibilityRole(.button)
        tile.setAccessibilityLabel("\(section.name), \(section.status)\(section.attention ? ", needs attention" : "")")
        tile.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(placeClicked(_:))))
        tile.onHover = { [weak self, weak tile] inside in
            guard let self, let tile else { return }
            hoveredPlace?.removeFromSuperview()
            hoveredPlace = nil
            guard inside else { return }
            let step = raise(tile, sides: 0, ends: Self.placeSlabReach)
            hoveredPlace = step
            Self.rise(step, in: tile)
        }
        return tile
    }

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
            if groups.last?.name == name {
                groups[groups.count - 1].rows.append(index)
            } else {
                groups.append((name, [index]))
            }
        }
        let scrollWidth = Self.contentWidth - Self.leftColumn - Grid.column
        let cardWidth = scrollWidth - Grid.close * 2
        let rowsWidth = cardWidth - BarTheme.paneInset * 2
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
                if position > 0 {
                    rowsStack.addArrangedSubview(Self.hairline(width: rowsWidth))
                }
                let row = section.rows[index]
                if let letter = row.letter {
                    labeled[letter] = index
                }
                let line = buildRow(row, index: index, width: rowsWidth, letterWidth: letterWidth)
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
                if index == landedRow {
                    addLanding(to: view)
                }
                if lit.contains(row.path) {
                    raise(view, sides: 0, ends: 0)
                }
                if index == highlightRow {
                    highlightRow = nil
                    let control = row.control
                    switch control {
                    case .number, .text:
                        DispatchQueue.main.async { [weak self] in
                            guard let self, let field = fields[index] else { return }
                            panel.makeFirstResponder(field)
                        }
                    case .toggle, .choice, .folder:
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
        scroll.wantsLayer = true
        let fade = CAGradientLayer()
        let height = Self.contentHeight, soft = Grid.margin
        fade.frame = CGRect(x: 0, y: 0, width: scrollWidth, height: height)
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
                if openPage == nil {
                    overviewPressed()
                } else {
                    backPressed()
                }
            }),
        ])
        column.addArrangedSubview(backRow)
        column.setCustomSpacing(Grid.section, after: backRow)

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

    private func buildRow(_ row: SettingsModel.Row, index: Int, width: CGFloat, letterWidth: CGFloat) -> NSView {
        let line = NSView()
        line.translatesAutoresizingMaskIntoConstraints = false
        line.widthAnchor.constraint(equalToConstant: width).isActive = true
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
        let title: NSTextField
        if let placeholder = row.rename, renaming == row.path {
            title = editableField(row.title, width: BarTheme.Field.regular)
            title.identifier = NSUserInterfaceItemIdentifier(Self.renamePrefix + row.path)
            title.setPlaceholder(placeholder)
            renameField = title
        } else {
            title = label(row.title, role: .label, color: quiet ? BarTheme.secondaryColor : BarTheme.ink)
        }
        titleRow.addArrangedSubview(title)
        if !row.keycaps.isEmpty {
            titleRow.addArrangedSubview(KeyStrokes(row.keycaps, quiet: quiet))
        }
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
        if case let .table(kind, entries) = row.control {
            text.setCustomSpacing(Grid.close, after: text.arrangedSubviews.last!)
            text.addArrangedSubview(buildTable(kind: kind, entries: entries, paneRow: index))
        }
        line.addSubview(text)

        var trailing: [NSView] = []
        if !row.isDefault, !row.path.isEmpty {
            switch row.control {
            case .choice, .number, .text, .folder:
                let reset = RoomButton(glyph: .undo, named: "Reset", target: self, action: #selector(resetPressed(_:)))
                reset.identifier = NSUserInterfaceItemIdentifier(row.path)
                trailing.append(reset)
            default:
                break
            }
            if case .table = row.control {} else {
                trailing.append(Self.dot())
            }
        }
        if row.rename != nil, renaming != row.path {
            trailing.append(RoomButton(glyph: .rename, named: "Rename", target: self, action: #selector(renamePressed(_:))))
        }
        var readout: (column: NSView, first: NSView)?
        if let action = row.action {
            let button = if !armed, let glyph = action.glyph {
                RoomButton(glyph: glyph, named: action.label, target: self, action: #selector(actionPressed(_:)))
            } else {
                RoomButton(title: armed ? "Confirm" : action.label, target: self, action: #selector(actionPressed(_:)))
            }
            button.destructive = armed
            if case let .readout(value, _) = row.control, !value.isEmpty {
                let control = buildControl(row, index: index)
                readout = (control as? NSStackView)?.arrangedSubviews.first.map { (control, $0) }
                trailing.append(control)
            }
            trailing.append(button)
        } else if case .table = row.control {
        } else {
            let control = buildControl(row, index: index)
            if case .readout = row.control {
                readout = (control as? NSStackView)?.arrangedSubviews.first.map { (control, $0) }
            }
            trailing.append(control)
        }

        var constraints = [
            line.heightAnchor.constraint(greaterThanOrEqualToConstant: BarTheme.settingMinimumHeight),
            text.centerYAnchor.constraint(equalTo: line.centerYAnchor),
            text.topAnchor.constraint(greaterThanOrEqualTo: line.topAnchor, constant: padding),
            text.bottomAnchor.constraint(lessThanOrEqualTo: line.bottomAnchor, constant: -padding),
        ]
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
            let first = part === readout?.column ? readout!.first : part
            constraints += [
                part.trailingAnchor.constraint(equalTo: next, constant: -edge),
                first.centerYAnchor.constraint(equalTo: title.centerYAnchor),
                part.topAnchor.constraint(greaterThanOrEqualTo: line.topAnchor, constant: Grid.hair),
                part.bottomAnchor.constraint(lessThanOrEqualTo: line.bottomAnchor, constant: -Grid.hair),
            ]
            next = part.leadingAnchor
            edge = Grid.close
        }
        for part in text.arrangedSubviews where part !== presetRow {
            constraints.append(part.trailingAnchor.constraint(lessThanOrEqualTo: next, constant: -Grid.part))
        }
        constraints.append(text.trailingAnchor.constraint(lessThanOrEqualTo: line.trailingAnchor, constant: -padding))
        NSLayoutConstraint.activate(constraints)
        line.setAccessibilityElement(true)
        line.setAccessibilityLabel([row.title, row.detail].compactMap(\.self).joined(separator: ". "))
        line.setAccessibilityHelp(row.letter.map { "Press \($0)" })
        return line
    }

    private func buildControl(_ row: SettingsModel.Row, index: Int) -> NSView {
        switch row.control {
        case let .toggle(value):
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
        case let .choice(options, labels, current):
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
        case let .number(value, _, _, unit):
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
        case let .text(value, placeholder):
            let width = row.path == "web.search-url" ? BarTheme.Field.wide
                : row.path == "health.born" ? BarTheme.Field.number : BarTheme.Field.regular
            let field = editableField(value, width: width, quiet: row.dimmed)
            field.identifier = NSUserInterfaceItemIdentifier(row.path)
            field.setPlaceholder(placeholder)
            fields[index] = field
            return field
        case let .readout(value, sub):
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
            return NSView()
        case let .page(name):
            let open = RoomButton(title: "Open", target: self, action: #selector(pagePressed(_:)))
            open.identifier = NSUserInterfaceItemIdentifier(name)
            return open
        case let .folder(value):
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
        case let .selector(options, labels, current):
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

    private func addKey(_ kind: SettingsModel.TableKind) -> String {
        "\(kind)"
    }

    private func buildTable(kind: SettingsModel.TableKind,
                            entries: [SettingsModel.TableEntry],
                            paneRow: Int) -> NSView
    {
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
                if let name = appDisplayName(entry.key) {
                    display = name
                }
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
                for target in [name, subLabel].compactMap(\.self) {
                    let click = NSClickGestureRecognizer(
                        target: self, action: #selector(entryClicked(_:)),
                    )
                    target.addGestureRecognizer(click)
                    target.identifier = NSUserInterfaceItemIdentifier(
                        "\(addKey(kind))|\(entry.key)",
                    )
                }
            }
            let button = RoomButton(glyph: .remove, named: "Remove", target: self,
                                    action: #selector(removePressed(_:)))
            button.identifier = NSUserInterfaceItemIdentifier("\(addKey(kind))|\(entry.key)")
            row.addArrangedSubview(button)
            if let focus = listFocus, focus.row == paneRow, focus.entry == entryIndex {
                raise(row, sides: Grid.close, ends: Grid.tight)
            }
            column.addArrangedSubview(row)
        }
        if inlineEdit?.kind != kind {
            if let last = column.arrangedSubviews.last {
                column.setCustomSpacing(Grid.close, after: last)
            }
            column.addArrangedSubview(buildAddBar(kind: kind))
        }
        return column
    }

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
        if let kind {
            beginInlineEdit(kind: kind, key: parts[1])
        }
    }

    @objc private func cancelInlinePressed(_: NSButton) {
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
        if let kind {
            removeEntry(kind: kind, key: parts[1])
        }
    }

    static func makePopUp(width: CGFloat = BarTheme.Field.profile) -> NSPopUpButton {
        let popup = KeyPopUp()
        popup.setRole(.control)
        popup.widthAnchor.constraint(lessThanOrEqualToConstant: width).isActive = true
        return popup
    }

    private func profilePair(_ name: String, inherit: Bool = false) -> ProfilePair {
        let pair = ProfilePair(detected: detectedProfiles,
                               defaultBrowser: config.webDefault.browser, inherit: inherit)
        profilePairs[name] = pair
        return pair
    }

    private func selectToken(popup name: String, key: String?) {
        profilePairs[name]?.select(key)
    }

    private func chosenToken(_ name: String) -> String? {
        profilePairs[name]?.token
    }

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
            let code = field("Keycode", width: BarTheme.Field.short)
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
            guard !name.isEmpty, !url.isEmpty, !isTaken(.links, name, by: config.webLinks.map(\.name)) else { return }
            var profileKey: String?
            if let token = chosenToken("links.profile"), token != "inherit" {
                profileKey = token
            }
            let replacing = editing(.links)
            if inlineEdit != nil {
                send(.browse)
            }
            writeEntries(
                remove: replacing.flatMap { $0 == name ? nil : [entryPath(.links, $0)] } ?? [],
                set: [(entryPath(.links, name), linkValue(url: url, profile: profileKey))],
            )
        case "routes":
            let pattern = fieldText("routes").lowercased()
            guard !pattern.isEmpty, let profile = chosenToken("routes.profile"),
                  !isTaken(.routes, pattern, by: config.webRoutes.keys) else { return }
            let original = editing(.routes)
            if inlineEdit != nil {
                send(.browse)
            }
            writeEntries(
                remove: original.flatMap { $0 == pattern ? nil : [entryPath(.routes, $0)] } ?? [],
                set: [(entryPath(.routes, pattern), .string(reference(profile)))],
            )
        case "calendars":
            let calendar = popupChoice("calendars")
            guard calendar != "none found", !calendar.isEmpty,
                  let profile = chosenToken("calendars.profile") else { return }
            writeEntries(set: [(entryPath(.calendars, calendar), .string(reference(profile)))])
        case "letters":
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
        for view in hitsStack.arrangedSubviews {
            view.removeFromSuperview()
        }
        let width = Self.contentWidth
        for (index, hit) in shownHits.enumerated() {
            let selected = index == hitSelection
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

    private weak var landing: NSView?
    private weak var hoveredPlace: NSView?

    private func addLanding(to row: NSView) {
        landing = raise(row, sides: 0, ends: 0)
        DispatchQueue.main.async { [weak row] in
            row?.scrollToVisible(row?.bounds.insetBy(dx: 0, dy: -Grid.section) ?? .zero)
        }
    }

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

    private func clearLanding() {
        guard landed != nil else { return }
        landed = nil
        removeLanding()
    }

    private func removeLanding() {
        landing?.removeFromSuperview()
        landing = nil
    }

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
                    if i == 0 {
                        path.move(to: p)
                    } else {
                        path.line(to: p)
                    }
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

    static func picture(_ name: String) -> NSImage? {
        guard !name.isEmpty, let night = file(name) else { return nil }
        return TonedPicture.make(night: night, day: file(name + "-sand"))
    }

    static let picturePixels = 512
    private static var pictureFiles: [String: NSImage?] = [:]

    private static func file(_ name: String) -> NSImage? {
        if let cached = pictureFiles[name] {
            return cached
        }
        let image = pictureURL(name).flatMap(downsampled)
        pictureFiles[name] = image
        return image
    }

    private static func pictureURL(_ name: String) -> URL? {
        if let url = Bundle.main.url(forResource: name, withExtension: "png") {
            return url
        }
        #if DEBUG
            let packaging = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("packaging")
            for folder in ["places", "doors"] {
                let url = packaging.appendingPathComponent(folder).appendingPathComponent("\(name).png")
                if FileManager.default.fileExists(atPath: url.path) {
                    return url
                }
            }
        #endif
        return nil
    }

    private static func downsampled(_ url: URL) -> NSImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: picturePixels,
        ]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: CGFloat(image.width) / 2, height: CGFloat(image.height) / 2))
    }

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
                       color: NSColor) -> NSTextField
    {
        let field = NSTextField(labelWithString: text)
        field.setRole(role)
        field.textColor = color
        field.lineBreakMode = .byTruncatingTail
        return field
    }

    #if DEBUG
        package static func preview(_ index: Int) -> SettingsController {
            let controller = SettingsController()
            let (config, _) = Config.load()
            controller.config = config
            controller.machineState = {
                var detected: [SettingsModel.DetectedProfile] = []
                for browser in Browser.allCases {
                    for name in BrowserProfiles.displayNames(for: browser) {
                        detected.append(SettingsModel.DetectedProfile(
                            browser: browser.rawValue, browserLabel: browser.label, name: name,
                        ))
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
                if let query = env["LODESTAR_SETTINGS_SEARCH"] {
                    controller.searchPressed()
                    controller.searchField?.stringValue = query
                    controller.hits = SettingsModel.search(query, in: controller.sections)
                    controller.hitSelection = 0
                    controller.renderHits()
                }
                if let land = env["LODESTAR_SETTINGS_LAND"], let place = Int(land.prefix(1)),
                   controller.sections.indices.contains(place),
                   let row = controller.sections[place].rows.firstIndex(where: { $0.letter == String(land.suffix(1)) })
                {
                    let section = controller.sections[place]
                    controller.land(on: SettingsModel.Hit(section: place, row: row, title: section.rows[row].title,
                                                          sectionName: section.name, address: land))
                }
            }
            return controller
        }
    #endif
}

private final class FlippedView: NSView {
    override var isFlipped: Bool {
        true
    }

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
    @discardableResult
    func pressForTesting(_ key: String) -> Bool {
        browsingKey(key)
    }

    @discardableResult
    func keyForTesting(_ key: String, shift: Bool = false) -> Bool {
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: shift ? [.shift] : [], timestamp: 0,
                                     windowNumber: 0, context: nil, characters: key,
                                     charactersIgnoringModifiers: key, isARepeat: false, keyCode: 0)!
        return handle(key: key, event: event)
    }

    func landForTesting(place: Int, row: Int) {
        land(on: SettingsModel.Hit(section: place, row: row, title: "", sectionName: "", address: ""))
    }

    var landingForTesting: Int? {
        landing?.superview == nil ? nil : landedRow
    }

    var inListForTesting: Bool {
        listFocus != nil
    }

    func typeSearchForTesting(_ query: String) {
        guard let searchField else { return }
        searchField.stringValue = query
        controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: searchField))
    }

    var placeForTesting: Int? {
        place
    }

    var pageForTesting: String? {
        openPage
    }

    func editEntryForTesting(kind: SettingsModel.TableKind, key: String) {
        beginInlineEdit(kind: kind, key: key)
    }

    func removeEntryForTesting(kind: SettingsModel.TableKind, key: String) {
        removeEntry(kind: kind, key: key)
    }

    func addInputForTesting(_ key: String) -> NSControl? {
        addInputs[key]
    }

    func addForTesting(_ id: String) {
        performAdd(id)
    }

    func openForTesting(place name: String?) {
        open(place: name.flatMap { SettingsModel.placeIndex($0) })
    }

    func openForTesting(page name: String) {
        open(page: name)
    }

    func switchView(for path: String) -> AccentSwitch? {
        switches[path]
    }

    var sectionsForTesting: [SettingsModel.Section] {
        sections
    }

    var choicesForTesting: [(path: String, options: [String], popup: NSPopUpButton)] {
        popups.sorted { $0.key < $1.key }.compactMap { index, popup in
            guard current.rows.indices.contains(index),
                  case let .choice(options, _, _) = current.rows[index].control else { return nil }
            return (current.rows[index].path, options, popup)
        }
    }

    func settingRowForTesting(_ row: SettingsModel.Row, index: Int = 0, width: CGFloat, letterWidth: CGFloat) -> NSView {
        buildRow(row, index: index, width: width, letterWidth: letterWidth)
    }

    func rerender() {
        render()
    }

    func renderForTesting(place index: Int?) {
        nav.location = index.map { .place($0) } ?? .overview
        render()
    }

    func searchForTesting(_ query: String) {
        searchPressed()
        searchField?.stringValue = query
        searchField?.currentEditor()?.selectedRange = NSRange(location: (query as NSString).length, length: 0)
        hits = SettingsModel.search(query, in: sections)
        hitSelection = 0
        renderHits()
    }

    var shownTextsForTesting: [String] {
        Self.views(in: root, of: NSTextField.self).map(\.stringValue)
    }

    func viewsForTesting<T: NSView>(of kind: T.Type) -> [T] {
        Self.views(in: root, of: kind)
    }

    var searchRowsForTesting: [NSView] {
        hitsStack?.arrangedSubviews ?? []
    }

    private static func views<T: NSView>(in view: NSView, of kind: T.Type) -> [T] {
        ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { views(in: $0, of: kind) }
    }

    package func machineStateChanged() {
        guard panel.isVisible, layer != .editing else { return }
        render()
    }
}

final class ProfilePair: NSObject {
    let browserPopup = SettingsController.makePopUp()
    let profilePopup = SettingsController.makePopUp()
    private let inherit: Bool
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
        let titles = (inherit ? ["Automatic"] : []) + shelves.map(\.label)
        browserPopup.addItems(withTitles: titles.isEmpty ? ["none found"] : titles)
        browserPopup.target = self
        browserPopup.action = #selector(browserChanged)
        browserPopup.setAccessibilityLabel("Browser")
        profilePopup.setAccessibilityLabel("Profile")
        browserPopup.selectItem(at: 0)
        fillProfiles()
    }

    private var undetected: String?

    private var shelfIndex: Int? {
        let index = browserPopup.indexOfSelectedItem - (inherit ? 1 : 0)
        return shelves.indices.contains(index) ? index : nil
    }

    @objc private func browserChanged() {
        fillProfiles()
    }

    private func fillProfiles() {
        profilePopup.removeAllItems()
        guard let index = shelfIndex else {
            profilePopup.isHidden = true
            return
        }
        profilePopup.isHidden = false
        profilePopup.addItems(withTitles: shelves[index].profiles.map(\.name))
    }

    var token: String? {
        if let undetected, browserPopup.indexOfSelectedItem == browserPopup.numberOfItems - 1 {
            return undetected
        }
        guard let index = shelfIndex else { return inherit ? "inherit" : nil }
        let profiles = shelves[index].profiles
        guard profiles.indices.contains(profilePopup.indexOfSelectedItem) else { return nil }
        return profiles[profilePopup.indexOfSelectedItem].token
    }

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
        if undetected != nil {
            browserPopup.removeItem(at: browserPopup.numberOfItems - 1)
        }
        undetected = key
        browserPopup.addItem(withTitle: "\(key) (not found)")
        browserPopup.selectItem(at: browserPopup.numberOfItems - 1)
        fillProfiles()
    }
}
