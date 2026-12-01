import Foundation
import Stoic
import StoicTime

/// The settings window's mind: which panes exist, which rows each holds,
/// what every row is worth right now, and the three-layer key grammar the
/// window obeys. Pure — the panel draws this and translates clicks; every
/// decision that can be wrong lives here where a test can reach it.
///
/// The grammar is the house's, recombined: digits address places (panes,
/// exactly as `lode 1…9` addresses windows), letters address things (rows,
/// exactly as hints label a window), `/` searches (exactly as the strip
/// does), and escape pops one layer at a time — field to labels, search to
/// labels, labels to closed.
///
/// The covenant, enforced by SettingsCoverageTests: every config leaf has
/// a row here, so the window and the file cannot drift — in either
/// direction, ever. A setting not worth a row is a setting to retire, not
/// to hide.
public enum SettingsModel {
    // MARK: - Rows

    /// The editable tables, each with its own add grammar in the shell.
    public enum TableKind: Hashable, Sendable {
        case links
        case routes
        case calendars
        case excludeApps
        case excludePatterns
        case draftWords
        /// The graph's letters and the app each opens (0.57): written
        /// through the same edits ⌘K makes, never as raw table entries.
        case letters
        case keyRemaps
        case editorSkipApps
    }

    public struct TableEntry: Equatable {
        /// What identifies the entry to a write (registry key, pattern,
        /// calendar name, keycode…).
        public let key: String
        /// What the row shows.
        public let display: String
        /// The differentiator, shown smaller and monospaced: an identifier,
        /// a destination, the profile a rule lands in.
        public let sub: String?
        /// In the user's set. False renders as addable rather than
        /// removable — how detected browser profiles offer themselves.
        public let present: Bool
        /// A mini heading drawn when it changes between entries, so a
        /// list of profiles reads by browser instead of repeating it.
        public let header: String?

        public init(key: String, display: String, sub: String? = nil,
                    present: Bool = true, header: String? = nil) {
            self.key = key
            self.display = display
            self.sub = sub
            self.present = present
            self.header = header
        }
    }

    public enum Control: Equatable {
        case toggle(Bool)
        /// One of a closed set; `labels` is what the popup shows, `options`
        /// what the config stores, index-aligned.
        case choice(options: [String], labels: [String], current: String)
        case number(Int, min: Int, max: Int, unit: String?)
        case text(String, placeholder: String)
        /// A folder, chosen in the Mac's own folder panel rather than typed:
        /// the value is its path, the home folder written as `~`.
        case folder(String)
        /// Machine states and notes the config does not own. The sub is
        /// the identifier line every list row also wears.
        case readout(String, sub: String?)
        /// An editable table: rows with remove, and an add grammar per kind.
        case table(kind: TableKind, entries: [TableEntry])
        /// A door to a page: the section it opens, by name.
        case page(String)
        /// A choice the window keeps rather than the config: which of
        /// several things a page is showing. Index-aligned like `choice`.
        case selector(options: [String], labels: [String], current: String)
    }

    public struct Preset: Equatable {
        public let label: String
        public let value: String

        public init(label: String, value: String) {
            self.label = label
            self.value = value
        }
    }

    public struct Action: Equatable {
        public let id: String
        public let label: String
        public let destructive: Bool
        /// What the second press is asked for with, in words.
        public let confirm: String?
        /// Drawn in place of the label when the verb repeats down a page
        /// (Remove, Reset, Add); the label is then its name on hover.
        public let glyph: Glyph?

        public init(id: String, label: String, destructive: Bool = false, confirm: String? = nil, glyph: Glyph? = nil) {
            self.id = id
            self.label = label
            self.destructive = destructive
            self.confirm = confirm
            self.glyph = glyph
        }
    }

    public struct Row: Equatable {
        public let title: String
        /// The config path the control writes, dotted — shown under the
        /// title so the pane teaches the file. Empty for readouts.
        public let path: String
        public let control: Control
        /// One sentence when the title cannot carry the meaning alone.
        public let detail: String?
        /// Keycap glyphs the row wears (the gestures pane).
        public let keycaps: [String]
        public let isDefault: Bool
        /// Visible but inert — the coach row without observations.
        public let dimmed: Bool
        /// A subgroup heading, drawn when it changes between rows — how
        /// the gestures pane reads as four short lists instead of one
        /// long one.
        public let group: String?
        /// One-click values for a text control, for the answers most
        /// people want without knowing the format.
        public let presets: [Preset]
        /// The doctor's finding about this row, rendered where it can be
        /// fixed rather than in a terminal nobody runs on a good day.
        public let problem: String?
        /// The row's address inside its place, fixed by the catalog: a
        /// letter belongs to the row, never to the render, so a neighbour
        /// dimming or a readout appearing never moves it.
        public var letter: String?
        /// A verb the row can perform that is not a config write: open
        /// the pane of System Settings that grants a permission, delete a
        /// record. `destructive` asks for the letter twice.
        public var action: Action?

        public init(title: String, path: String = "", control: Control,
                    detail: String? = nil, keycaps: [String] = [],
                    isDefault: Bool = true, dimmed: Bool = false,
                    group: String? = nil, presets: [Preset] = [],
                    problem: String? = nil) {
            self.title = title
            self.path = path
            self.control = control
            self.detail = detail
            self.keycaps = keycaps
            self.isDefault = isDefault
            self.dimmed = dimmed
            self.group = group
            self.presets = presets
            self.problem = problem
        }

        /// The same row under a subgroup heading.
        public func inGroup(_ group: String) -> Row {
            var row = Row(title: title, path: path, control: control, detail: detail, keycaps: keycaps,
                          isDefault: isDefault, dimmed: dimmed, group: group, presets: presets, problem: problem)
            row.letter = letter
            row.action = action
            return row
        }

        /// The same row wearing a verb.
        public func doing(_ action: Action) -> Row {
            var row = self
            row.action = action
            return row
        }
    }

    public struct Section: Equatable {
        public let name: String
        public let rows: [Row]
        /// A page rather than a place: reached from a row of the named
        /// place, never on the overview, and escape returns to it. Nil for
        /// the places the number row addresses.
        public let parent: String?
        /// The picture the place wears, by resource name (its door's, or
        /// its own in the same clay).
        public var picture: String
        /// What Lodestar says about the place, in its own voice, under the
        /// place's name.
        public var sentence: String
        /// One line on the overview: what this part of Lodestar is doing.
        public var status: String
        /// Something here needs the person: a dot beside the name.
        public var attention: Bool
        /// A quiet line at the foot of the page's left column.
        public var note: String?

        public init(name: String, rows: [Row], parent: String? = nil, picture: String = "",
                    sentence: String = "", status: String = "", attention: Bool = false,
                    note: String? = nil) {
            self.name = name
            self.parent = parent
            self.picture = picture
            self.sentence = sentence
            self.status = status
            self.note = note
            // Letters are the catalog's: one per row, in reading order,
            // readouts and dimmed rows included.
            let alphabet = SettingsModel.labelAlphabet
            self.rows = rows.enumerated().map { index, row in
                var lettered = row
                lettered.letter = alphabet.indices.contains(index) ? alphabet[index] : nil
                return lettered
            }
            self.attention = attention || self.rows.contains { $0.problem != nil }
        }
    }

    /// One keyboard, as the Keyboards page names it.
    public struct Keyboard: Equatable {
        /// `vendor:product:hash`, the roster's id and the config's key.
        public let id: String
        public let name: String
        public let builtIn: Bool
        public let attached: Bool

        public init(id: String, name: String, builtIn: Bool, attached: Bool) {
            self.id = id
            self.name = name
            self.builtIn = builtIn
            self.attached = attached
        }
    }

    /// What the window is showing that the config does not own: the
    /// keyboard the Keyboards page is opened to.
    public struct ViewState: Equatable {
        public var selectedKeyboard: String?

        public init(selectedKeyboard: String? = nil) {
            self.selectedKeyboard = selectedKeyboard
        }
    }

    // MARK: - The catalog

    /// Machine facts the config does not own, supplied by the shell.
    public struct MachineState {
        public var accessibility: String
        public var screenRecording: String
        public var calendars: String
        public var browserRole: String
        /// `web.default`'s app by its human name, when it is a browser
        /// Lodestar cannot address (`Arc`).
        public var defaultAppName: String?
        /// Every browser on this Mac (the Default web browser list's rule).
        public var foundBrowsers: [InstalledBrowser] = []
        /// Every profile the installed browsers actually have.
        public var detectedProfiles: [DetectedProfile]
        /// What reading each installed browser's profiles came to.
        public var browserAccess: [BrowserAccess] = []
        /// Every audio input the machine has right now, by name, and
        /// which of them the system calls its default.
        public var inputDevices: [String] = []
        public var defaultInput: String?
        /// Every keyboard the Keyboards page can speak for: the ones
        /// attached, by the roster, and the ones the config has declared
        /// keys for, attached or not.
        public var keyboards: [Keyboard] = []
        /// The sources the Mice group can list besides the ones
        /// the config has ticked: each mouse that has turned a wheel and
        /// each app that has posted a mouse's scrolls since launch, and
        /// whether it is here now.
        public var wheels: [Wheel] = []
        /// What the editor runs on, on this Mac, for its switch: the
        /// model, what it downloads, or how far along that is. The model is
        /// the Mac's to choose (0.57), so this is a sentence, not a menu.
        public var editorModels = ""
        /// The same for the draft's models.
        public var draftModels = ""
        /// Input Monitoring, for exact keyboard attribution: "Granted" or not.
        public var inputMonitoring = "unknown"
        /// The health record's size warning, once it is near its bound.
        public var healthWarning: String?
        /// The person's facts, from the sealed `person.json`: nil until the
        /// health record has opened, or while it cannot be read.
        public var person: Person?
        /// Why the health record is not being read or written, when it is
        /// paused (the keychain is locked or refused) or its key is gone.
        public var healthKeyProblem: String?
        /// The health key is gone and sealed files need it: the row that
        /// starts a new record is shown.
        public var healthKeyLost = false
        /// The units the Mac's region measures in, for Units until one is chosen.
        public var unitsInferred = ClipQuantity.System.imperial.rawValue
        /// Whether the Mac is in dark mode: the night is chosen only there,
        /// since light mode is always clay.
        public var isDark = true
        /// How many breaths are saved, for Switch's line on the overview.
        public var breaths = 0

        public init(accessibility: String = "unknown", screenRecording: String = "unknown",
                    calendars: String = "unknown", browserRole: String = "unknown",
                    defaultAppName: String? = nil,
                    detectedProfiles: [DetectedProfile] = []) {
            self.accessibility = accessibility
            self.screenRecording = screenRecording
            self.calendars = calendars
            self.browserRole = browserRole
            self.defaultAppName = defaultAppName
            self.detectedProfiles = detectedProfiles
        }
    }

    public struct DetectedProfile: Equatable {
        public let browser: String
        public let browserLabel: String
        public let name: String

        public init(browser: String, browserLabel: String, name: String) {
            self.browser = browser
            self.browserLabel = browserLabel
            self.name = name
        }
    }

    /// One installed browser's profile list, as it was last read.
    public struct BrowserAccess: Equatable {
        public let browser: Browser
        public let listing: ProfileListing

        public init(browser: Browser, listing: ProfileListing) {
            self.browser = browser
            self.listing = listing
        }
    }

    /// The Browsers group: where each installed browser's profiles come
    /// from, and the one thing to do when macOS keeps them from Lodestar.
    /// macOS never asks about another app's data: the first refused read
    /// puts a switch in Files & Folders, off, and the row says which.
    /// The default browser, then a profile inside it: both write
    /// `web.default`. Choosing a browser forgets the profile (`brave` is
    /// Brave in the profile you were in last), and the profile row lists
    /// only that browser's profiles, however many browsers there are.
    static func defaultRows(config: Config, machine: MachineState, problem: String?) -> [Row] {
        let installed = machine.browserAccess.map(\.browser)
        var options: [String] = []
        var labels: [String] = []
        if config.webDefault == .unset {
            options.append("")
            labels.append("Not chosen")
        }
        for browser in installed {
            options.append(browser.rawValue)
            labels.append(browser.label)
        }
        // Every other browser on this Mac, by name: links open in it as
        // they are, with no profiles to choose.
        for found in machine.foundBrowsers.sorted(by: { $0.name.lowercased() < $1.name.lowercased() })
        where found.browser == nil && !options.contains(found.bundleID) {
            options.append(found.bundleID)
            labels.append(found.name)
        }
        switch config.webDefault {
        case .browser(let browser, _) where !installed.contains(browser):
            options.append(browser.rawValue)
            labels.append("\(browser.label) (not installed)")
        case .app(let bundleID) where !options.contains(bundleID):
            // Installed but outside the found list (it opens links but not
            // pages, or lives elsewhere): its name. Not on the Mac at all:
            // said so.
            options.append(bundleID)
            labels.append(machine.defaultAppName ?? "\(bundleID) (not installed)")
        default:
            break
        }
        let current: String
        switch config.webDefault {
        case .unset: current = ""
        case .browser(let browser, _): current = browser.rawValue
        case .app(let bundleID): current = bundleID
        }
        let browserRow = Row(title: "Default browser", path: "web.default",
                             control: .choice(options: options, labels: labels, current: current),
                             detail: "Where a link opens when no rule decides, typed in Ask or clicked in any app. macOS gets it back if Lodestar stops routing links",
                             isDefault: config.webDefault == .unset, group: "Default")

        let profileRow: Row
        switch config.webDefault {
        case .browser(let browser, let key):
            var options = [browser.rawValue]
            var labels = ["Last used"]
            for detected in machine.detectedProfiles where detected.browser == browser.rawValue {
                options.append(profileReference(browser: detected.browser, name: detected.name))
                labels.append(detected.name)
            }
            var current = browser.rawValue
            if let key {
                if let match = options.first(where: { $0.lowercased() == key }) {
                    current = match
                } else if let profile = config.browserProfiles[key] {
                    options.append(profile.reference)
                    labels.append("\(profile.display) (not found)")
                    current = profile.reference
                }
            }
            let chosen = key.flatMap { config.browserProfiles[$0]?.display }
            profileRow = Row(title: "Default profile", path: "web.default",
                             control: .choice(options: options, labels: labels, current: current),
                             detail: chosen.map { "Every link no rule decides opens in \($0)" }
                                 ?? "Last used follows the \(browser.label) window you were in last",
                             // No Reset of its own: the row shares web.default
                             // with the browser row, and the schema's default
                             // would clear the browser too. Last used is the
                             // first choice in the menu.
                             isDefault: true, group: "Default", problem: problem)
        case .app(let bundleID):
            profileRow = Row(title: "Default profile",
                             control: .readout("None", sub: nil),
                             detail: "\(machine.defaultAppName ?? bundleID) has no profiles Lodestar can read. Links open in it as they are",
                             group: "Default", problem: problem)
        case .unset:
            profileRow = Row(title: "Default profile",
                             control: .readout("Last used", sub: nil),
                             detail: "Choose a default browser, then a profile in it. Until then a link opens in the browser window you were in last",
                             group: "Default", problem: problem)
        }
        return [browserRow, profileRow]
    }

    /// One row per installed browser, each the same shape whatever the
    /// browser: what reading its profiles came to, and the one thing to do
    /// about it when there is one. macOS keeps another app's files from
    /// Lodestar until the person turns it on in Files & Folders, and never
    /// asks, so a refusal names the switch and opens the pane.
    static func browserRows(access: [BrowserAccess]) -> [Row] {
        let allow = Action(id: "open-files-and-folders", label: "Allow")
        return access.map { entry in
            let browser = entry.browser
            let detail: String
            switch entry.listing {
            case .profiles(let listed):
                detail = listed.isEmpty ? "No profiles yet" : listed.map(\.name).joined(separator: ", ")
            case .refused:
                detail = "macOS keeps \(browser.appName)'s profiles from Lodestar. Allow turns it on under Lodestar in Files & Folders"
            case .notSeen:
                detail = "Open Safari once and its profiles appear"
            case .notInstalled:
                detail = "\(browser.appName) has no profiles yet"
            case .unreadable:
                detail = "Lodestar could not read \(browser.appName)'s profiles"
            }
            let row = Row(title: browser.label, control: .readout(readout(entry.listing), sub: nil),
                          detail: detail, group: "Browsers")
            return entry.listing == .refused ? row.doing(allow) : row
        }
    }

    /// A listing in a few words, for a readout.
    static func readout(_ listing: ProfileListing) -> String {
        switch listing {
        case .profiles(let listed): return listed.count == 1 ? "1 profile" : "\(listed.count) profiles"
        case .refused: return "Not allowed"
        case .notSeen: return "Not read yet"
        case .notInstalled: return "None found"
        case .unreadable: return "Unreadable"
        }
    }

    /// The gestures pane's vocabulary: the feature's plain name and the
    /// keycaps it answers to. The roster's `about` strings are guide copy;
    /// a settings row wants a noun and its keys, nothing else.
    static let gestureNames: [String: (name: String, caps: [String], detail: String?)] = [
        "launcher": ("Launcher", ["lode", "␣"],
                     "Type a few letters of any app and press return."),
        "graph": ("Letters", ["lode", "a…z"],
                  "Letters that lead straight to apps. Hold lode and press one."),
        "web-bar": ("Ask", ["lode", "⏎"],
                    "Type a destination or a question. It opens in the "
                    + "right browser profile."),
        "commands": ("Commands", ["lode", "-"], nil),
        "draft": ("Draft", ["lode", "."], "Speak into it and ⏎ pastes where your cursor was. ⇧. revises the field."),
        "scroll": ("Scroll", ["lode", "`"], nil),
        "hints": ("Click hints", ["lode", ";"], nil),
        "select": ("Select text", ["lode", "/"], nil),
        "breaths": ("Breaths", ["lode", "'"],
                    "Saved window arrangements, restored with a letter."),
        "maximize": ("Maximize", ["lode", "0"], nil),
        "index-jump": ("Jump to window", ["lode", "1…9"], nil),
        "flip-orientation": ("Flip layout", ["lode", "\\"], nil),
        "layout-undo": ("Layout undo", ["lode", "←", "→"], nil),
        "display-move": ("Display move", ["lode", "[", "]"], nil),
        "settings": ("Settings", ["lode", ","], nil),
    ]

    /// A profile the way the config writes it: `browser:Name`, casing
    /// intact. The pickers' tokens are the stored values — nothing stands
    /// between a choice and the file.
    public static func profileReference(browser: String, name: String) -> String {
        "\(browser):\(name)"
    }

    static func granted(_ state: String) -> Bool { state.lowercased() == "granted" }

    /// A permission as a row: Granted or Not granted, and where it is
    /// granted when it is not.
    static func permission(_ title: String, state: String, detail: String, pane: String, group: String) -> Row {
        let row = Row(title: title, control: .readout(granted(state) ? "Granted" : "Not granted", sub: nil),
                      detail: detail, group: group)
        return granted(state) ? row : row.doing(Action(id: "open-\(pane)", label: "Open System Settings"))
    }

    public static func catalog(config: Config, machine: MachineState,
                               problems: [String] = []) -> [Section] {
        let defaults = ConfigFile.defaultTree

        /// The doctor's line for a config path, matched on its prefix —
        /// "web.routes.x: …" lands under the routes row.
        func problem(at path: String) -> String? {
            problems.first { finding in
                finding.hasPrefix(path) || finding.hasPrefix(path + ".")
                    || finding.contains(" \(path) ")
            }
        }

        func isDefault(_ path: [String], _ current: ConfigValue) -> Bool {
            defaults.value(at: path) == current
        }

        var sections: [Section] = []
        func gesture(_ name: String, group: String, detail: String? = nil) -> Row {
            let verb = Gestures.roster.first { $0.name == name }
            let named = Self.gestureNames[name] ?? (name, [], nil)
            let enabled = !config.disabledGestures.isSuperset(of: Set(verb?.keys ?? []))
            return Row(title: named.name, path: "gestures.\(name)", control: .toggle(enabled),
                       detail: detail ?? named.detail, keycaps: named.caps, isDefault: enabled, group: group)
        }
        func on(_ name: String) -> Bool {
            let keys = Set(Gestures.roster.first { $0.name == name }?.keys ?? [])
            return !config.disabledGestures.isSuperset(of: keys)
        }

        // 0 · General
        sections.append(Section(name: "General", rows: [
            Row(title: "Start at login", path: "app.start-at-login",
                control: .toggle(config.startAtLogin), isDefault: config.startAtLogin, group: "Lodestar"),
            Row(title: "Automatic updates", path: "app.auto-update",
                control: .toggle(config.autoUpdate), isDefault: config.autoUpdate, group: "Lodestar"),
            Row(title: "Update channel", path: "app.channel",
                control: .choice(options: ["stable", "preview"],
                                 labels: ["Stable", "Preview"],
                                 current: config.channel.rawValue),
                detail: "Stable takes a build once it has run on preview Macs for a few days. Preview takes every build as it ships",
                isDefault: config.channel == .stable, group: "Lodestar"),
            Row(title: DailyCount.settingsTitle, path: "app.daily-count",
                control: .toggle(config.dailyCount), detail: DailyCount.settingsDetail,
                isDefault: config.dailyCount, group: "Lodestar"),
            Row(title: "Menu bar icon", path: "app.show-menu-bar",
                control: .toggle(config.showMenuBar), isDefault: config.showMenuBar, group: "Lodestar"),
            Row(title: "Sounds", path: "app.sounds",
                control: .toggle(config.sounds),
                detail: "Lodestar's alert, and the draft's notes when the microphone is live and when the words land",
                isDefault: config.sounds, group: "Sound"),
            permission("Accessibility", state: machine.accessibility,
                       detail: "Seeing windows, moving them and reading menus. Lodestar cannot work without it",
                       pane: "accessibility", group: "Permission"),
        ], picture: "place-general",
           sentence: "Lodestar starts with your Mac and keeps itself up to date",
           status: "Startup and updates",
           attention: !granted(machine.accessibility) && machine.accessibility != "unknown"))

        // 1 · Write: the editor
        // Words the person spells their own way: one list, two doors.
        let words = Row(title: "Names and terms", path: "draft.words", control: .page(wordsPage),
                        detail: config.draftWords.isEmpty
                            ? "Names and jargon spelled your way. The editor never marks them, and the draft writes them as you do"
                            : "\(config.draftWords.count) spelled your way. The editor never marks them, and the draft writes them as you do",
                        isDefault: config.draftWords.isEmpty, group: "Names and apps")
        sections.append(Section(name: "Write", rows: [
            Row(title: "Editor", path: "editor.enabled",
                control: .toggle(config.editorEnabled),
                detail: Self.sentences("Marks mistakes as you write, in every app. Your text never leaves this Mac and is never kept",
                                       machine.editorModels),
                keycaps: ["lode", "⇥"], isDefault: !config.editorEnabled, group: "Editor",
                problem: problem(at: "editor.enabled")),
            words,
            Row(title: "Skip in", path: "editor.skip-apps",
                control: .table(kind: .editorSkipApps, entries: config.editorSkipApps.sorted().map {
                    TableEntry(key: $0, display: $0) }),
                detail: "Fields in these apps are never read",
                isDefault: config.editorSkipApps.isEmpty, group: "Names and apps"),
        ], picture: "door-write",
           sentence: "The editor marks mistakes as you write, in every app",
           status: "Spelling and grammar"))

        // 2 · Switch
        sections.append(Section(name: "Switch", rows: [
            gesture("launcher", group: "Launcher and letters", detail: "Type a few letters of any app and press return"),
            gesture("graph", group: "Launcher and letters", detail: "Letters that lead straight to apps. Hold lode and press one"),
            Row(title: "Your letters", path: "graph",
                control: .table(kind: .letters, entries: config.graph.leaves().map { leaf in
                    TableEntry(key: leaf.chain.joined(separator: " "),
                               display: leaf.chain.joined(separator: " "),
                               sub: "→  \(leaf.target.label)")
                }),
                detail: "Each letter and the app it opens. Remove one to free its letter for another app",
                isDefault: config.graph.leaves().isEmpty, group: "Launcher and letters"),
            gesture("index-jump", group: "Launcher and letters"),
            gesture("maximize", group: "Windows"),
            gesture("flip-orientation", group: "Windows"),
            gesture("layout-undo", group: "Windows"),
            gesture("display-move", group: "Windows"),
            gesture("breaths", group: "Breaths", detail: "Saved window arrangements, restored with a letter"),
        ], picture: "door-switch",
           sentence: "Every app and window, a letter or two away",
           status: "Apps and windows"))

        // 3 · Keep: the clipboard
        let unitsOptions = [""] + ClipQuantity.System.allCases.reversed().map(\.rawValue)
        let inferredUnits = machine.unitsInferred == ClipQuantity.System.metric.rawValue ? "Metric" : "Imperial"
        sections.append(Section(name: "Keep", rows: [
            Row(title: "Keep", path: "clipboard.enabled",
                control: .toggle(config.clipboardEnabled),
                detail: "Every copy, searchable from the strip",
                keycaps: ["⇧⌘V"], isDefault: config.clipboardEnabled, group: "Keep"),
            Row(title: "Size limit", path: "clipboard.max-size-mb",
                control: .number(config.clipboardMaxBytes / 1_000_000, min: 10, max: 20_000, unit: "MB"),
                detail: "Older clips leave first past this. Pins stay",
                isDefault: config.clipboardMaxBytes == 500_000_000,
                dimmed: !config.clipboardEnabled, group: "Keep"),
            Row(title: "Save images to", path: "clipboard.save-to",
                control: .folder(config.clipboardSaveFolder),
                detail: "Where an image saved from the strip lands",
                isDefault: config.clipboardSaveFolder == "~/Downloads", group: "Keep"),
            Row(title: "Excluded apps", path: "clipboard.exclude-apps",
                control: .table(kind: .excludeApps, entries: config.clipboardExcludedApps
                    .sorted().map { TableEntry(key: $0, display: $0) }),
                detail: "Nothing copied in these apps is ever recorded",
                isDefault: config.clipboardExcludedApps.isEmpty, group: "Never recorded"),
            Row(title: "Excluded text", path: "clipboard.exclude",
                control: .table(kind: .excludePatterns, entries: config.clipboardExcludePatterns
                    .sorted().map { TableEntry(key: $0, display: $0) }),
                detail: "A clip containing one of these is never recorded. Matching ignores case",
                isDefault: config.clipboardExcludePatterns.isEmpty, group: "Never recorded"),
            Row(title: "Units", path: "app.units",
                control: .choice(options: unitsOptions,
                                 labels: ["Automatic · \(inferredUnits)", "Imperial", "Metric"],
                                 current: config.units),
                detail: "What a copied measurement is read into",
                isDefault: config.units.isEmpty, group: "How clips read"),
            Row(title: "Clear history", control: .readout("", sub: nil),
                detail: "Every clip, pins included, gone from this Mac", group: "History")
                .doing(Action(id: "clear-clipboard", label: "Clear", destructive: true,
                              confirm: "Press the letter again to clear the history. It cannot be undone")),
        ], picture: "door-keep",
           sentence: "Keep holds what you copy, and records nothing in the apps you exclude",
           status: "Clipboard history"))

        // 4 · Speak: the draft
        let inputOptions = [""] + machine.inputDevices
        let inputLabels = ["System · " + (machine.defaultInput ?? "Default")] + machine.inputDevices
        sections.append(Section(name: "Speak", rows: [
            gesture("draft", group: "Draft",
                    detail: Self.sentences("Speak into it and ⏎ pastes where your cursor was", machine.draftModels)),
            Row(title: "Input device", path: "draft.input",
                control: .choice(options: inputOptions, labels: inputLabels,
                                 current: inputOptions.contains(config.draftInput) ? config.draftInput : ""),
                detail: "The microphone the draft listens to",
                isDefault: config.draftInput.isEmpty, group: "Draft"),
            Row(title: "Editing style", path: "draft.editing-style",
                control: .choice(options: Draft.EditingStyle.allCases.map(\.rawValue),
                                 labels: Draft.EditingStyle.allCases.map(\.label),
                                 current: config.draftEditingStyle.rawValue),
                detail: config.draftEditingStyle == .vim
                    ? "Vim's modes and motions. Esc goes to normal mode first"
                    : "Edits like any Mac text field. Esc closes the draft",
                isDefault: config.draftEditingStyle == .standard, group: "Draft"),
            words.inGroup("Names and terms"),
        ], picture: "door-speak",
           sentence: "Speak, and the draft writes it down and hears you again to get it right",
           status: "Dictation"))

        // 5 · Operate: what the app in front shows
        let screenGranted = granted(machine.screenRecording)
        sections.append(Section(name: "Operate", rows: [
            gesture("hints", group: "Click hints", detail: "A letter on everything you can click"),
            gesture("scroll", group: "Scroll"),
            Row(title: "Scroll speed", path: "scroll.speed",
                control: .number(Int(config.scrollSpeed), min: 200, max: 4000, unit: "px/s"),
                detail: "How fast a held key scrolls. It stops the moment you let go",
                isDefault: isDefault(["scroll", "speed"], .int(Int(config.scrollSpeed))), group: "Scroll"),
            gesture("select", group: "Select",
                    detail: "Select text you can see by typing it. A finished selection is copied, and Escape after its first end copies that word"),
            gesture("commands", group: "Commands", detail: "The app's menu commands, by name"),
            permission("Screen recording", state: machine.screenRecording,
                       detail: "Reading text in apps that do not share it, for select",
                       pane: "screen-recording", group: "Permission"),
        ], picture: "place-operate",
           sentence: "Click, scroll and select in the app in front, from the keys",
           status: "Click, scroll and select",
           attention: !screenGranted && machine.screenRecording != "unknown"))

        // 6 · Web. No profile inventory to manage: the pickers list what
        // the browsers actually have, references store `browser:Name`
        // directly, and the doctor says so when one names a profile the
        // machine no longer holds.
        func shownReference(_ key: String) -> String {
            config.browserProfiles[key]?.reference ?? key
        }
        let defaultRows = Self.defaultRows(config: config, machine: machine,
                                           problem: problem(at: "web.default"))
        let linkEntries = config.webLinks.sorted { $0.name < $1.name }
            .map { link -> TableEntry in
                let pin = link.profileKey.map { "  →  \(shownReference($0))" } ?? ""
                return TableEntry(key: link.name, display: link.name, sub: "\(link.url)\(pin)")
            }
        let routeEntries = config.webRoutes.sorted { $0.key < $1.key }
            .map { TableEntry(key: $0.key, display: $0.key, sub: "→  \(shownReference($0.value))") }
        let calendarEntries = config.meetingsCalendars.sorted { $0.key < $1.key }
            .map { TableEntry(key: $0.key, display: $0.key, sub: "→  \(shownReference($0.value))") }
        let calendarsGranted = granted(machine.calendars)
        // 6 · Routing: every link to the browser and profile it belongs
        // to, typed in Ask, clicked in another app, or a meeting's
        sections.append(Section(name: "Routing", rows: [
            gesture("web-bar", group: "Ask",
                    detail: "Type a destination or a question. It opens in the right browser profile. ⌘K then O opens it somewhere else once"),
            Row(title: "Search engine", path: "web.search-url",
                control: .text(config.webSearchURL, placeholder: "https://…?q=%s"),
                detail: "Where a query goes when what you typed is not a link. Your words go where the %s is",
                isDefault: isDefault(["web", "search-url"], .string(config.webSearchURL)), group: "Ask",
                presets: [
                    Preset(label: "Brave", value: "https://search.brave.com/search?q=%s"),
                    Preset(label: "DuckDuckGo", value: "https://duckduckgo.com/?q=%s"),
                    Preset(label: "Google", value: "https://www.google.com/search?q=%s"),
                    Preset(label: "Kagi", value: "https://kagi.com/search?q=%s"),
                    // Startpage's own template, from its OpenSearch file.
                    Preset(label: "Startpage", value: "https://www.startpage.com/sp/search?query=%s"),
                ]),
        ] + defaultRows + [
            Row(title: "Links", path: "web.links",
                control: .table(kind: .links, entries: linkEntries),
                detail: "A short name you type in Ask, and the page it opens. A pinned profile overrides every rule",
                isDefault: config.webLinks.isEmpty, group: "Links and rules",
                problem: problem(at: "web.links")),
            Row(title: "Rules", path: "web.routes",
                control: .table(kind: .routes, entries: routeEntries),
                detail: "Pattern → profile, matched against anything you type or click",
                isDefault: config.webRoutes.isEmpty, group: "Links and rules",
                problem: problem(at: "web.routes")),
            Row(title: "Route clicked links", path: "web.clicks.enabled",
                control: .toggle(config.webHandleClicks),
                detail: "Lodestar stands as the default browser and routes links clicked in any app. A link no rule matches goes to your default browser. "
                    + machine.browserRole.trimmingCharacters(in: CharacterSet(charactersIn: ".")),
                isDefault: !config.webHandleClicks, group: "Clicked links"),
            Row(title: "Meetings", path: "meetings.enabled",
                control: .toggle(config.meetingsEnabled),
                detail: "A chip five minutes before each meeting with a link. Tap lode twice to join",
                isDefault: !config.meetingsEnabled, group: "Meetings",
                problem: problem(at: "meetings.enabled")),
            Row(title: "Calendars", path: "meetings.calendars",
                control: .table(kind: .calendars, entries: calendarEntries),
                detail: "Calendar → profile, for meetings joined in a browser. Outranks rules",
                isDefault: config.meetingsCalendars.isEmpty, group: "Meetings",
                problem: problem(at: "meetings.calendars")),
            permission("Calendar access", state: machine.calendars,
                       detail: "Reading your next meeting. Asked when meetings are turned on",
                       pane: "calendars", group: "Meetings"),
        ] + browserRows(access: machine.browserAccess), picture: "place-web",
           sentence: "Every link, typed, clicked or in a meeting, goes to the browser and profile it belongs to",
           status: "Links and browsers",
           attention: (config.meetingsEnabled && !calendarsGranted && machine.calendars != "unknown")
               || machine.browserAccess.contains { access in
                   // Only a browser something in the config names: an
                   // installed browser nobody uses is not worth the eye.
                   access.listing == .refused
                       && config.browserProfiles.values.contains { $0.browser == access.browser }
               }))

        // 7 · Input
        // The facts about you are sealed with the health record, so they
        // read as nothing until it has opened.
        let person = machine.person
        let aboutDimmed = !config.observationsHealth || person == nil
        func about(_ detail: String) -> String {
            !config.observationsHealth ? "Needs health" : person == nil ? "Opens with the health record" : detail
        }
        let remapEntries = config.keyOverrides.sorted { $0.key < $1.key }
            .map { TableEntry(key: String($0.key), display: "Keycode \($0.key)", sub: "types \($0.value)") }
        sections.append(Section(name: "Input", rows: [
            Row(title: "Lode key", path: "lode.trigger",
                control: .choice(options: ["right-command", "left-command"],
                                 labels: ["Right ⌘", "Left ⌘"], current: config.trigger.rawValue),
                detail: "The key every gesture starts from. A ⌘⌃⌥ hyper shim also works",
                isDefault: config.trigger == .rightCommand, group: "Lode"),
            Row(title: "Tap lode", path: "lode.tap",
                control: .toggle(config.lodeTap),
                detail: "A tap arms the next key as a gesture for one second. Holding still works",
                isDefault: config.lodeTap, group: "Lode"),
            gesture("settings", group: "Lode", detail: "Opens this window, at the place for what is in front of you"),
            Row(title: "Keyboards", path: "health.keyboards",
                control: .page(keyboardsPage),
                detail: keyboardsSummary(config: config, machine: machine),
                isDefault: config.fingerMap.isEmpty, group: "Keyboards"),
            Row(title: "Key remaps", path: "keys",
                control: .table(kind: .keyRemaps, entries: remapEntries),
                detail: "Keycode to key name, for keyboards the built-in table misreads",
                isDefault: config.keyOverrides.isEmpty, group: "Keyboards"),
            // Once, for both its readers. The Mice group is last: its rows
            // come and go with the mice heard, and a letter belongs to its
            // row, so only rows after the fixed ones may.
            permission("Input Monitoring", state: machine.inputMonitoring,
                       detail: "Hearing which keyboard sent a press, for the health record, and which mouse turned a wheel, so its scroll direction can be reversed",
                       pane: "input-monitoring", group: "Mice"),
        ] + wheelRows(config: config, machine: machine), picture: "place-keys",
           sentence: "The key every gesture starts from, and the keyboards and mice you use",
           status: "Keyboards and mice"))

        // 8 · Wellbeing: the care Lodestar takes of the body (the ears,
        // the walk), the coach, and the two records they read. The coach
        // reads the logbook; Born and Dominant hand belong to health.
        var observationRows: [Row] = [
            Row(title: "Reduce loud audio", path: "app.reduce-loud-audio",
                control: .choice(options: LoudAudio.Level.allCases.map(\.rawValue),
                                 labels: LoudAudio.Level.allCases.map(\.name),
                                 current: config.reduceLoudAudio.rawValue),
                detail: "Keeps headphone volume below a safe level. Standard is safe for long listening every day. Strong is the most conservative and leaves the widest margin, for long days at the Mac. On a call the limit is higher, since voices play quieter than music. Speakers are never limited",
                isDefault: config.reduceLoudAudio == .off, group: "Care"),
            Row(title: "Walk", path: "coach.stand",
                control: .toggle(config.standEnabled),
                detail: "After thirty minutes without a break, a cue to walk for two, at the next stopping point",
                isDefault: !config.standEnabled, group: "Care"),
            Row(title: "Coach", path: "coach.enabled",
                control: .toggle(config.coachEnabled && config.logbookEnabled),
                detail: config.logbookEnabled ? "One shortcut worth learning, now and then, from the logbook" : "Needs the logbook",
                isDefault: config.coachEnabled || !config.logbookEnabled,
                dimmed: !config.logbookEnabled, group: "Coach"),
            Row(title: "Logbook", path: "observations.logbook",
                control: .toggle(config.logbookEnabled),
                detail: "How you move between apps, windows and gestures. Sites by name, never their pages, titles or what you type",
                isDefault: config.logbookEnabled, group: "Coach"),
            Row(title: "Limit", path: "observations.logbook-mb",
                control: .number(Int(config.logbookBytes >> 20), min: Retention.logbookMinimumMB, max: 4096, unit: "MB"),
                detail: config.logbookEnabled ? "The oldest months leave first once it is full. Their summaries stay" : "Needs the logbook",
                isDefault: config.logbookBytes == Retention.behavioralBytes,
                dimmed: !config.logbookEnabled, group: "Coach"),
            Row(title: "Health", path: "observations.health",
                control: .toggle(config.observationsHealth),
                detail: "The rhythm of your hands, by hand and finger, how the pointer moves, and how your voice sounds when you dictate. No key or audio is stored, but the pattern can partly show what you typed, so it stays on this Mac. Fingers are read as a touch typist uses them",
                isDefault: config.observationsHealth, group: "Health",
                problem: machine.healthKeyProblem ?? machine.healthWarning),
            Row(title: "Limit", path: "observations.health-mb",
                control: .number(Int(config.healthBytes >> 20), min: Retention.healthMinimumMB, max: 16_384, unit: "MB"),
                detail: config.observationsHealth ? "Lodestar tells you when the record nears this. Health is never deleted on its own" : "Needs health",
                isDefault: config.healthBytes == Retention.healthBytes,
                dimmed: !config.observationsHealth, group: "Health"),
            Row(title: "Born", path: "health.born",
                control: .text(person?.born.map(String.init) ?? "", placeholder: "Year"),
                detail: about("Age adjusts every reading of the hands"),
                isDefault: person?.born == nil, dimmed: aboutDimmed, group: "About you"),
            Row(title: "Sex", path: "health.sex",
                control: .choice(options: [""] + Person.sexes,
                                 labels: ["Not set", "Female", "Male", "Intersex"], current: person?.sex ?? ""),
                detail: about("As assigned at birth"),
                isDefault: (person?.sex ?? "").isEmpty, dimmed: aboutDimmed, group: "About you"),
            Row(title: "Dominant hand", path: "health.hand",
                control: .choice(options: [""] + Person.hands,
                                 labels: ["Not set", "Left", "Right", "Either"], current: person?.hand ?? ""),
                detail: about("The hand you write with"),
                isDefault: (person?.hand ?? "").isEmpty, dimmed: aboutDimmed, group: "About you"),
            Row(title: "Typing", path: "health.typing",
                control: .choice(options: [""] + Person.typings,
                                 labels: ["Not set", "Touch typing", "Other"], current: person?.typing ?? ""),
                detail: about("Whether each finger keeps to its own keys. The finger readings assume it does"),
                isDefault: (person?.typing ?? "").isEmpty, dimmed: aboutDimmed, group: "About you"),
            Row(title: "Delete the logbook", control: .readout("", sub: nil),
                detail: "Everything the coach reads, gone from this Mac", group: "Delete")
                .doing(Action(id: "delete-logbook", label: "Delete", destructive: true,
                              confirm: "Press the letter again to delete the logbook. It cannot be undone")),
            Row(title: "Delete health", control: .readout("", sub: nil),
                detail: "Years of baseline nothing can rebuild, gone from this Mac", group: "Delete")
                .doing(Action(id: "delete-health", label: "Delete", destructive: true,
                              confirm: "Press the letter again to delete the health record. It cannot be undone")),
        ]
        if machine.healthKeyLost {
            // Never automatic: the unreadable files are moved, not deleted, and a
            // new record begins. The person decides, with the reason in front of them.
            let index = observationRows.firstIndex { $0.path == "observations.health" }.map { $0 + 1 } ?? 0
            observationRows.insert(
                Row(title: "Start a new health record", control: .readout("", sub: nil),
                    detail: "The key that opens the health record is gone, so it cannot be read. Nothing has been deleted: this moves the unreadable files into a dated health-unreadable folder here and starts again", group: "Health")
                    .doing(Action(id: "start-new-health", label: "Start", destructive: false,
                                  confirm: "Press the letter again to move the unreadable health record aside and start a new one")),
                at: index)
        }
        sections.append(Section(name: "Wellbeing", rows: observationRows, picture: "place-observations",
           sentence: "Lodestar looks after your hands, ears and habits, and everything it notices stays on this Mac",
           status: "Breaks and hearing",
           note: "The coach reads the logbook. Health is its own record, kept whatever the logbook is set to"))

        return sections
    }

    // MARK: - Pages

    /// Sentences joined as the house writes them: each ends with a period
    /// but the last, and an empty one is left out.
    static func sentences(_ parts: String...) -> String {
        parts.filter { !$0.isEmpty }.joined(separator: ". ")
    }

    /// The nine places, in their digits' order.
    public static let placeNames = ["General", "Write", "Switch", "Keep", "Speak",
                                    "Operate", "Routing", "Input", "Wellbeing"]
    public static func placeIndex(_ name: String) -> Int? { placeNames.firstIndex(of: name) }

    public static let keyboardsPage = "Keyboards"
    public static let wordsPage = "Names and terms"

    /// The Health row's one line: which boards differ, and by how much.
    static func keyboardsSummary(config: Config, machine: MachineState) -> String {
        let named = machine.keyboards.filter { !$0.builtIn }
        guard !named.isEmpty else {
            return "Where each key sits on a split or custom keyboard, so the record "
                + "charges it to the right finger"
        }
        return named.map { keyboard in
            let n = config.fingerMap.differing(on: keyboard.id)
            let state = n == 0 ? "standard" : (n == 1 ? "1 key differs" : "\(n) keys differ")
            return "\(keyboard.name) · \(state)"
        }.joined(separator: ". ")
    }

    /// The pages behind the panes: reached from a row, never from the
    /// rail. One today — the Keyboards page, opened to one keyboard.
    public static func pages(config: Config, machine: MachineState,
                             view: ViewState = ViewState()) -> [Section] {
        [keyboardsSection(config: config, machine: machine, view: view),
         Section(name: wordsPage, rows: [
            Row(title: "Names and terms", path: "draft.words",
                control: .table(kind: .draftWords, entries: config.draftWords.map { TableEntry(key: $0, display: $0) }),
                detail: "The editor never marks these. A spoken word that sounds like one of them is written as it, case and all",
                isDefault: config.draftWords.isEmpty, group: "Names and terms"),
         ], parent: "Write", picture: "door-write",
            sentence: "Names and jargon, spelled the way you spell them",
            note: "Shared by Write and Speak. A word the editor learns when you keep it lands here")]
    }

    /// The name a changed path goes by: its row's title in the catalog
    /// (the longest row path it falls under), Letters for the graph,
    /// Reversed wheels for the mice, whose rows are as many as the mice, and
    /// the dotted path for anything with no row.
    public static func historyTitle(_ path: [String]) -> String {
        if path.first == "graph" { return "Letters" }
        if path.first == "mice" { return "Reversed wheels" }
        let dotted = path.joined(separator: ".")
        let rows = (catalog(config: Config(), machine: .init()) + pages(config: Config(), machine: .init()))
            .flatMap(\.rows).filter { !$0.path.isEmpty }
        let best = rows.filter { dotted == $0.path || dotted.hasPrefix($0.path + ".") }
            .max { $0.path.count < $1.path.count }
        return best?.title ?? dotted
    }

    /// One keyboard's fourteen keys and where each sits. The board is
    /// chosen at the top; every row below is one key, its standard
    /// placement labelled as such, and only a placement that differs is
    /// ever written.
    static func keyboardsSection(config: Config, machine: MachineState, view: ViewState) -> Section {
        let boards = machine.keyboards
        let shown = view.selectedKeyboard.flatMap { id in boards.first { $0.id == id } }
            ?? boards.first { !$0.builtIn } ?? boards.first
        var rows: [Row] = []
        if boards.isEmpty {
            rows.append(Row(title: "No keyboard found",
                            control: .readout("Attach one and reopen the page.", sub: nil)))
            return Section(name: keyboardsPage, rows: rows, parent: "Input", picture: "place-keys", sentence: "Where each key sits on the boards you type on")
        }
        rows.append(Row(
            title: "Keyboard",
            control: .selector(options: boards.map(\.id),
                               labels: boards.map { $0.attached ? $0.name : "\($0.name) · not attached" },
                               current: shown?.id ?? ""),
            detail: shown.map {
                "\($0.id). Keys are named as the system reports them. A board that "
                    + "sends one code for both thumbs maps that key to Either."
            }))
        guard let shown else { return Section(name: keyboardsPage, rows: rows, parent: "Input", picture: "place-keys", sentence: "Where each key sits on the boards you type on") }
        for key in Keys.SpecialKey.allCases {
            let placed = config.fingerMap.placement(of: key, keyboard: shown.id)
            let options = [""] + FingerMap.Placement.all.map(\.text)
            let labels = ["\(key.standard.label) · standard"] + FingerMap.Placement.all.map(\.label)
            rows.append(Row(
                title: key.label,
                path: "health.keyboards.\(shown.id).\(key.rawValue)",
                control: .choice(options: options, labels: labels, current: placed?.text ?? ""),
                isDefault: placed == nil,
                group: key == .leftShift ? "Keys" : nil))
        }
        return Section(name: keyboardsPage, rows: rows, parent: "Input", picture: "place-keys", sentence: "Where each key sits on the boards you type on")
    }

    // MARK: - Labels

    /// Plain alphabetical, matching the reading order of the rows —
    /// settings is a page, not an instrument, and a page numbers its
    /// items in the order the eye meets them. No digits: those address
    /// panes.
    public static let labelAlphabet = "abcdefghijklmnopqrstuvwxyz".map(String.init)

    /// The key that addresses a place: its own digit. Ten places, the
    /// number row's ten keys, General first on 0; a new surface takes a
    /// place only by merging into one or retiring one.
    public static let paneKeys = ["0", "1", "2", "3", "4", "5", "6", "7", "8", "9"]

    public static func paneAddresses(count: Int) -> [String] {
        Array(paneKeys.prefix(max(0, count)))
    }

    public static func paneKey(_ index: Int, count: Int = 10) -> String? {
        let addresses = paneAddresses(count: count)
        return addresses.indices.contains(index) ? addresses[index] : nil
    }

    public static func pane(forKey key: String, count: Int) -> Int? {
        paneAddresses(count: count).firstIndex(of: key)
    }

    public static func labels(for count: Int) -> [String] {
        Array(labelAlphabet.prefix(count))
    }

    // MARK: - Search

    public struct Hit: Equatable {
        public let section: Int
        public let row: Int
        public let title: String
        public let sectionName: String
        /// The two keys that would have reached it: the place's digit and
        /// the row's letter.
        public let address: String

        public init(section: Int, row: Int, title: String, sectionName: String, address: String) {
            self.section = section
            self.row = row
            self.title = title
            self.sectionName = sectionName
            self.address = address
        }
    }

    /// The words people type for a place that is named by what it does.
    static let aliases: [String: String] = [
        "General": "login startup updates stable preview channel release daily count usage ping sound alert menu bar accessibility permission",
        "Write": "editor grammar spelling typos proofread",
        "Switch": "windows launcher apps graph letters breaths layout maximize",
        "Keep": "clipboard copy paste history clips",
        "Speak": "dictation draft voice microphone mic speech vim editing style keys",
        "Operate": "click hints scroll select commands menus interactions screen recording",
        "Routing": "web browser default ask open in links routes rules profile profiles search engine calendar meeting meetings join zoom safari firefox zen brave chrome edge mullvad tor",
        "Input": "keyboard mouse wheel scroll reverse direction lode trigger remap keycode",
        "Wellbeing": "observations coach health logbook privacy data delete record reduce loud audio headphones volume hearing ears walk break stand",
    ]

    /// Flat and stable: a row's title, path and line, its entries, and its
    /// place's own words all match, place order breaks ties, and an empty
    /// query means no hits rather than all — search is a verb here, not a
    /// view.
    public static func search(_ query: String, in sections: [Section]) -> [Hit] {
        let needle = query.lowercased().trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return [] }
        // A row's own name first, then its line, path or entries, then a
        // place found by the words people use for it (its first row stands
        // for it); place order breaks ties.
        var scored: [(score: Int, hit: Hit)] = []
        for (sectionIndex, section) in sections.enumerated() {
            let placeWords = "\(section.name) \(aliases[section.name] ?? "")".lowercased()
            for (rowIndex, row) in section.rows.enumerated() {
                var entries = ""
                if case .table(_, let list) = row.control { entries = list.map(\.display).joined(separator: " ") }
                if case .choice(_, let labels, _) = row.control { entries = labels.joined(separator: " ") }
                let rest = "\(row.path) \(row.detail ?? "") \(entries)".lowercased()
                let score: Int
                if row.title.lowercased().hasPrefix(needle) { score = 0 }
                else if row.title.lowercased().contains(needle) { score = 1 }
                else if rest.contains(needle) { score = 2 }
                else if placeWords.contains(needle) && rowIndex == 0 { score = 3 }
                else { continue }
                let address = "\(paneKey(sectionIndex, count: sections.count) ?? "") \(row.letter ?? "")"
                scored.append((score, Hit(section: sectionIndex, row: rowIndex, title: row.title,
                                          sectionName: section.name, address: address)))
            }
        }
        return scored.enumerated().sorted { ($0.element.score, $0.offset) < ($1.element.score, $1.offset) }
            .map(\.element.hit)
    }

    /// Every row as one line for a language model to choose from: its two
    /// keys, its place, its name and what it does.
    public static func askCatalog(_ sections: [Section]) -> String {
        var lines: [String] = []
        for section in sections {
            lines.append("\(section.name), about \(aliases[section.name] ?? section.name):")
            for row in section.rows {
                lines.append("- \(askName(section, row))" + (row.detail.map { ": " + $0 } ?? ""))
            }
        }
        return lines.joined(separator: "\n")
    }

    /// A row as a model names it: its place and its title, unique.
    public static func askName(_ section: Section, _ row: Row) -> String {
        "\(section.name) › \(row.title)"
    }

    /// The names a model may answer with, in catalog order.
    public static func askChoices(_ sections: [Section]) -> [String] {
        var seen = Set<String>()
        return sections.flatMap { section in section.rows.map { askName(section, $0) } }
            .filter { seen.insert($0).inserted }
    }

    /// The row a model's answer names.
    public static func hit(forName name: String, in sections: [Section]) -> Hit? {
        for (index, section) in sections.enumerated() {
            if let row = section.rows.firstIndex(where: { askName(section, $0) == name }) {
                return Hit(section: index, row: row, title: section.rows[row].title, sectionName: section.name,
                           address: "\(paneKey(index, count: sections.count) ?? "") \(section.rows[row].letter ?? "")")
            }
        }
        return nil
    }

    // MARK: - The escape stack

    /// The window's three layers. Escape pops exactly one; popping the
    /// bottom closes the window. One rule, no cases to memorize.
    public enum Layer: Equatable {
        case browsing
        case searching
        case editing
    }

    /// What escape does from a layer: the layer to land on, or nil for
    /// "close the window".
    public static func popped(_ layer: Layer) -> Layer? {
        switch layer {
        case .browsing: return nil
        case .searching, .editing: return .browsing
        }
    }

    // MARK: - Where the window is, and where its keys go

    /// What the pane column shows.
    public enum Location: Hashable, Sendable {
        case overview
        case place(Int)
        /// A page behind a place, and the place escape returns to (nil:
        /// the overview).
        case page(String, returnTo: Int?)
    }

    /// Who has the keys on what is showing. One at a time: a list's entry,
    /// the search, a row's field, a destructive verb asking twice, or an
    /// entry being edited in place; otherwise the rows' letters.
    public enum Focus: Hashable, Sendable {
        case browsing
        /// A table's entries: the table's row, and the entry the keys are on.
        case list(row: Int, entry: Int)
        /// The search field, and whether a question is with the model.
        case searching(asking: Bool)
        /// A row's own field.
        case editing
        /// A destructive row's verb, waiting for its letter a second time.
        case armed(action: Int)
        /// An entry of a table rendered as the fields that edit it.
        case inline(kind: TableKind, key: String)
    }

    /// The window's whereabouts. Every move to another location rebuilds
    /// the focus from nothing, so no focus outlives the rows it named.
    public struct Navigation: Hashable, Sendable {
        public var location: Location
        public var focus: Focus

        public init(location: Location = .overview, focus: Focus = .browsing) {
            self.location = location
            self.focus = focus
        }

        /// The place showing, or the place a page returns to.
        public var place: Int? {
            switch location {
            case .overview: return nil
            case .place(let index): return index
            case .page(_, let returnTo): return returnTo
            }
        }

        /// The page showing, by name.
        public var page: String? {
            if case .page(let name, _) = location { return name }
            return nil
        }

        /// Whether rows are showing: a place or a page.
        public var showsRows: Bool { location != .overview }

        /// The escape stack's layer the focus stands in.
        public var layer: Layer {
            switch focus {
            case .searching: return .searching
            case .editing: return .editing
            case .browsing, .list, .armed, .inline: return .browsing
            }
        }

        public var asking: Bool { focus == .searching(asking: true) }
    }

    /// What moves the window or its keys.
    public enum NavigationEvent: Hashable, Sendable {
        /// The window opens, at a place or the overview: nothing survives
        /// the last visit.
        case open(place: Int?)
        /// A place, by its digit or a click on the overview.
        case go(Int)
        case overview
        case openPage(String, returnTo: Int?)
        /// A page's way back, to where it was opened from.
        case back
        /// A search hit landed on: its place, rows and letters.
        case land(place: Int)
        /// `/` or the Search keycap.
        case search
        /// A question went to the model.
        case ask
        /// The model's answer came back, or none did.
        case answered
        /// The keys go back to the rows' letters: escape from a focus, a
        /// field committed, an edit cancelled.
        case browse
        /// A table row took the keys, on one of its entries.
        case focusList(row: Int, entry: Int)
        /// The keys moved to another entry of the same table.
        case moveList(entry: Int)
        /// A row's field took the keys.
        case edit
        /// A destructive verb asks for its letter again.
        case arm(action: Int)
        /// An entry opened as the fields that edit it.
        case editInline(kind: TableKind, key: String)
    }

    /// Where an event leaves the window. Pure: the controller does what
    /// showing it takes.
    public static func transition(from state: Navigation, on event: NavigationEvent)
        -> Transition<Navigation, NavigationEvent> {
        func to(_ next: Navigation) -> Transition<Navigation, NavigationEvent> {
            next == state ? .stay : .to(next)
        }
        switch event {
        case .open(let place):
            return to(Navigation(location: place.map { .place($0) } ?? .overview))
        case .go(let index):
            return to(Navigation(location: .place(index)))
        case .overview:
            return to(Navigation(location: .overview))
        case .openPage(let name, let returnTo):
            return to(Navigation(location: .page(name, returnTo: returnTo)))
        case .back:
            guard case .page(_, let returnTo) = state.location else { return .ignore }
            return to(Navigation(location: returnTo.map { .place($0) } ?? .overview))
        case .land(let place):
            return to(Navigation(location: .place(place)))
        case .search:
            return to(Navigation(location: state.location, focus: .searching(asking: false)))
        case .ask:
            guard case .searching = state.focus else { return .ignore }
            return to(Navigation(location: state.location, focus: .searching(asking: true)))
        case .answered:
            guard state.focus == .searching(asking: true) else { return .ignore }
            return to(Navigation(location: state.location, focus: .searching(asking: false)))
        case .browse:
            return to(Navigation(location: state.location))
        case .focusList(let row, let entry):
            guard state.showsRows else { return .ignore }
            return to(Navigation(location: state.location, focus: .list(row: row, entry: entry)))
        case .moveList(let entry):
            guard case .list(let row, _) = state.focus else { return .ignore }
            return to(Navigation(location: state.location, focus: .list(row: row, entry: entry)))
        case .edit:
            guard state.showsRows else { return .ignore }
            return to(Navigation(location: state.location, focus: .editing))
        case .arm(let action):
            guard state.showsRows else { return .ignore }
            return to(Navigation(location: state.location, focus: .armed(action: action)))
        case .editInline(let kind, let key):
            guard state.showsRows else { return .ignore }
            return to(Navigation(location: state.location, focus: .inline(kind: kind, key: key)))
        }
    }
}
