import Foundation
import LodestarCore
import LodestarRecords
import LodestarText
import StoicJSON
import StoicSchema

public struct ConfigFile: Sendable, Equatable {
    public var lode = Lode()
    public var app = App()
    public var gestures = GestureSwitches()
    public var web = Web()
    public var scroll = Scroll()
    public var meetings = Meetings()
    public var clipboard = Clipboard()
    public var editor = Editor()
    public var observations = Observations()
    public var coach = Coach()
    public var keys: [String: String] = [:]
    public var graph: JSONValue = .object(JSONObject())
    public var draft = Draft()
    public var health = Health()
    public var lock = Lock()
    public var mice = Mice()

    public init() {}

    public struct Lode: Sendable, Equatable {
        public var tap = true
        public var trigger = Config.Trigger.rightCommand
    }

    public struct App: Sendable, Equatable {
        public var autoUpdate = true
        public var channel = Updater.Channel.stable
        public var dailyCount = true
        public var reduceLoudAudio = LoudAudio.Level.off
        public var showMenuBar = true
        public var sounds = true
        public var startAtLogin = true
        public var units = ""
    }

    public struct Web: Sendable, Equatable {
        public var clicks = Clicks()
        public var `default` = ""
        public var links: [String: Link] = [:]
        public var routes: [String: String] = [:]
        public var searchURL = "https://search.brave.com/search?q=%s"

        public struct Clicks: Sendable, Equatable {
            public var enabled = false
        }

        public struct Link: Sendable, Equatable {
            public var profile: String?
            public var url = ""
        }
    }

    public struct Scroll: Sendable, Equatable {
        public var speed = 1800.0
    }

    public struct Meetings: Sendable, Equatable {
        public var calendars: [String: String] = [:]
        public var enabled = false
    }

    public struct Clipboard: Sendable, Equatable {
        public var enabled = true
        public var exclude: [String: Bool] = [:]
        public var excludeApps: [String: Bool] = [:]
        public var maxSizeMB = 500
        public var saveTo = "~/Downloads"
    }

    public struct Editor: Sendable, Equatable {
        public var enabled = true
        public var model = ""
        public var skipApps: [String: Bool] = [:]
    }

    public struct Observations: Sendable, Equatable {
        public var health = true
        public var healthMB = 1024
        public var logbook = true
        public var logbookMB = 256
    }

    public struct Coach: Sendable, Equatable {
        public var enabled = true
        public var stand = false
    }

    public struct Draft: Sendable, Equatable {
        public var editingStyle = LodestarText.Draft.EditingStyle.standard
        public var input = ""
        public var model = ""
        public var words: [String: Bool] = [:]
    }

    public struct Health: Sendable, Equatable {
        public var born: String?
        public var hand: String?
        public var keyboards: [String: [String: String]] = [:]
    }

    public struct Mice: Sendable, Equatable {
        public var reversedWheels: [String: String] = [:]
    }

    public struct Lock: Sendable, Equatable {
        public var enabled = false
        public var keys: [String: String] = [:]
    }
}

public struct GestureSwitches: Sendable, Equatable {
    public var off: Set<String> = []

    public subscript(name: String) -> Bool {
        get { !off.contains(name) }
        set {
            if newValue {
                off.remove(name)
            } else {
                off.insert(name)
            }
        }
    }

    public var disabledKeys: Set<String> {
        Gestures.disabledKeys(from: Dictionary(uniqueKeysWithValues: off.map { ($0, false) }))
    }
}

extension ConfigFile {
    private static func switches(_ valueDoc: String) -> Schema<[String: Bool]> {
        .lossyDictionary(of: .bool, valueDoc: valueDoc)
    }

    private static let keyboardKeys = Schema<[String: [String: String]]>.lossyDictionary(
        of: .lossyDictionary(
            of: .string(),
            valueDoc: "Where the key sits on this keyboard, as a side and a finger: right thumb, either thumb, left pinky.",
        ),
        valueDoc: "One keyboard's keys that sit somewhere other than standard, by name: left-shift, right-shift, "
            + "left-control, right-control, left-option, right-option, left-command, right-command, fn, space, "
            + "enter, backspace, tab, escape.",
    )

    public static let schema: Schema<ConfigFile> = section(ConfigFile.self, default: ConfigFile(), doc: "lodestar configuration") {
        Field("lode", \.lode, lodeSection, doc: "The lode key.")
        Field("app", \.app, appSection, doc: "App behavior.")
        Field("gestures", \.gestures, gesturesSection,
              doc: "Every gesture, one switch each; false frees its keys to the app.")
        Field("web", \.web, webSection, doc: "The web bar.")
        Field("scroll", \.scroll, scrollSection, doc: "Scroll mode.")
        Field("meetings", \.meetings, meetingsSection, doc: "Meetings at the door.")
        Field("clipboard", \.clipboard, clipboardSection, doc: "Clipboard history.")
        Field("editor", \.editor, editorSection, doc: "The editor: marks under mistakes, star ⇥ to fix.")
        Field("observations", \.observations, observationsSection,
              doc: "What Lodestar observes, in two records with their own switches. Nothing it observes leaves the machine.")
        Field("coach", \.coach, coachSection,
              doc: "The coach: rare, evidence-backed suggestions drawn from the observations.")
        Field("keys", \.keys,
              .lossyDictionary(of: .string(), valueDoc: "The key name this keycode produces."),
              doc: "Keycode → key-name overrides for non-ANSI layouts.")
        Field("graph", \.graph, .json(jsonSchema: graphShape),
              doc: "star + letter chains → apps. Values: app name or <browser>:<profile name>.")
        Field("draft", \.draft, draftSection, doc: "The draft: star . speaks, star ⇧. revises.")
        Field("health", \.health, healthSection,
              doc: "About you, for the health record. Local, optional, never sent.")
        Field("lock", \.lock, lockSection, doc: "Locking the Mac.")
        Field("mice", \.mice, miceSection, doc: "The mice you use.")
    }
    .normalizing(
        .custom(id: "null-is-absent", description: "drop every null member",
                apply: { Self.withoutNulls(&$0) }),
        .rename("hyper", to: "lode"),
        .rename("gestures.searcher", to: "launcher"),
        .rename("gestures.menu-search", to: "commands"),
        .rename("observations.enabled", to: "logbook"),
        .mapEnum("lode.trigger", ["raw-hyper": "right-command"]),
        .mapEnum("app.reduce-loud-audio", ["light": "standard"]),
        .custom(id: "profile-registry",
                description: "rewrite references through the retired profiles registry, then drop it",
                apply: { Self.foldProfileRegistry(&$0) }),
        .custom(id: "default-browser",
                description: "fold web.fallback and web.clicks.browser into web.default",
                apply: { Self.foldDefaultBrowser(&$0) }),
        retired: [
            "gestures.back-forward", "gestures.cheat-sheet", "gestures.tabs",
            "appearance",
            "you", "double-tap", "hints", "web.clicks.trace", "app.auto-reload",
            "select", "guide",
            "profiles",
            "health.exact-keyboards",
            "app.mouse-scrolling",
            "scroll.smooth", "scroll.step",
            "coach.stand-after",
            "meetings.lead-minutes",
            "app.active-display",
            "editor.language",
            "clipboard.time-zones",
            "web.firefox-profiles",
        ],
    )

    private static func section<V: Sendable>(
        _ type: V.Type, default defaultValue: V, doc: String? = nil,
        @FieldsBuilder<V> fields: () -> [Field<V>],
    ) -> Schema<V> {
        Schema.object(type, default: defaultValue, spellings: .exact, doc: doc, fields: fields)
    }

    private static let lodeSection = section(Lode.self, default: Lode()) {
        Field("tap", \.tap, .bool,
              doc: "A tap of star arms the next key as a gesture, for one second, as if star were held. Holding still works and is how the map appears.")
        Field("trigger", \.trigger, .enumeration(Config.Trigger.self), doc: "The physical trigger for every gesture.")
    }
    .readingNullAsEmpty()

    private static let appSection = section(App.self, default: App()) {
        Field("auto-update", \.autoUpdate, .bool,
              doc: "Keep Lodestar current: check daily, verify the download, apply quietly when idle (installed app only).")
        Field("channel", \.channel, .enumeration(Updater.Channel.self),
              doc: "Which releases updates follow. Stable takes a build once it has run on preview Macs for a few days. Preview takes every build as it ships.")
        Field("daily-count", \.dailyCount, .bool,
              doc: "Once a day, tell the Lodestar site that this Mac used Lodestar: the version, the update channel and how long ago it was installed, with no ID and no tracker. Its own switch, apart from updates (installed app only).")
        Field("reduce-loud-audio", \.reduceLoudAudio, .enumeration(LoudAudio.Level.self),
              doc: "Keep headphone volume below a safe level: off, standard (80 dBA at the ear, safe for long listening every day) or strong (75, the most conservative, with the widest margin for long days), assuming Bluetooth headphones reach 110 dBA at full volume and wired ones, which the Mac drives, 120. The volume keys stop there and other raises are put back. On a call (a meeting, chat or browser app holding a microphone) the limit is 12 dB higher, since a call plays speech well under the loudest music. Speakers are never limited.")
        Field("show-menu-bar", \.showMenuBar, .bool,
              doc: "Show the status item permanently; false hides it until lodestar is picked in the launcher.")
        Field("sounds", \.sounds, .bool,
              doc: "Lodestar's own sounds, together: today the draft's note when the microphone is live and when the words land. The alert sound is the Mac's own setting.")
        Field("start-at-login", \.startAtLogin, .bool, doc: "Keep the login LaunchAgent installed (installed app only).")
        Field("units", \.units, .string(oneOf: ["", "metric", "imperial"]),
              doc: "The units a copied measurement is read into on its card. Empty follows your region.")
    }
    .readingNullAsEmpty()

    private static let gesturesSection: Schema<GestureSwitches> = section(GestureSwitches.self, default: GestureSwitches()) {
        Gestures.roster.sorted { $0.name < $1.name }.map { verb in
            Field(verb.name, \.[verb.name], .bool, doc: verb.about)
        }
    }
    .readingNullAsEmpty()

    private static let webSection = section(Web.self, default: Web()) {
        Field("clicks", \.clicks, clicksSection, doc: "Links clicked in other apps.")
        Field("default", \.default, .string(),
              doc: "Where a link opens when no rule decides, typed in Ask or clicked in any app: a browser (brave, safari, firefox, zen, chrome, edge) to use the profile you were in last, a profile as browser:name (brave:Work), or another browser's bundle id. Empty uses the browser window you were in last. macOS gets this browser back when Lodestar stops routing links.")
        Field("links", \.links, .lossyDictionary(of: linkSection), doc: "Named links.")
        Field("routes", \.routes,
              .lossyDictionary(of: .string(), valueDoc: "A profile as browser:name (brave:Work)."),
              doc: "Pattern → profile; longest match wins. One with a dot matches whole names in the site, one without matches anywhere.")
        Field("search-url", \.searchURL, .string(), doc: "Search template; %s becomes the encoded query.")
    }
    .readingNullAsEmpty()

    private static let clicksSection = section(Web.Clicks.self, default: Web.Clicks()) {
        Field("enabled", \.enabled, .bool, doc: "Route links clicked in other apps. Set by the menu-bar flow.")
    }
    .readingNullAsEmpty()

    private static let linkSection = section(Web.Link.self, default: Web.Link(), doc: "A named link.") {
        Field("profile", \.profile, .optional(.string()), doc: "A profile as browser:name (omit to route).")
        Field("url", \.url, .string(), doc: "The site.")
    }

    private static let scrollSection = section(Scroll.self, default: Scroll()) {
        Field("speed", \.speed, .double(.range(200 ... 4000)).clampingToRange(),
              doc: "How fast a held direction key scrolls, pixels per second. Scrolling stops the moment the key is let go.",
              unit: "px/s")
    }
    .readingNullAsEmpty()

    private static let meetingsSection = section(Meetings.self, default: Meetings()) {
        Field("calendars", \.calendars,
              .lossyDictionary(of: .string(), valueDoc: "The browser:name profile this calendar's meetings join in."),
              doc: "Calendar or account name → profile. Outranks web.routes for meetings.")
        Field("enabled", \.enabled, .bool, doc: "Offer the calendar's next meeting as a chip, five minutes before it starts.")
    }
    .readingNullAsEmpty()

    private static let clipboardSection = section(Clipboard.self, default: Clipboard()) {
        Field("enabled", \.enabled, .bool,
              doc: "⇧⌘V opens the clipboard strip. The one Lodestar binding outside the star key, so it is also the one that can collide with an app; false gives ⇧⌘V back.")
        Field("exclude", \.exclude, switches("true to never record clips containing this text."),
              doc: "Substring → true, matched case-insensitively against the clip. The same shape web.routes uses.")
        Field("exclude-apps", \.excludeApps, switches("true to never record clips copied from this app."),
              doc: "Bundle id → true. Nothing copied in these apps is ever written to disk.")
        Field("max-size-mb", \.maxSizeMB, .int(.range(10 ... 20000)).clampingToRange(),
              doc: "Disk the clipboard history may claim; the oldest clips are dropped to stay under it. Pins are never dropped.",
              unit: "MB")
        Field("save-to", \.saveTo, .string(),
              doc: "The folder an image saved from the clipboard strip lands in. A name typed with a slash in it, or starting with / or ~, chooses another place for that save.")
    }
    .readingNullAsEmpty()

    private static let editorSection = section(Editor.self, default: Editor()) {
        Field("enabled", \.enabled, .bool, doc: "Mark mistakes as you write; star ⇥ letters the marks.")
        Field("model", \.model, .string(oneOf: ["", "spelling", "minimal", "standard", "full"]),
              doc: "Leave empty: the editor picks the model this Mac suits, and Settings only says which. A name forces one, for measuring: spelling (no model, any Mac), minimal (Apple's own model), standard (16 GB Macs and up) or full (64 GB and up); one this Mac cannot run falls back the same way.")
        Field("skip-apps", \.skipApps, switches("true to never read fields in this app."),
              doc: "App name → true. Fields in these apps are never read.")
    }
    .readingNullAsEmpty()

    private static let observationsSection = section(Observations.self, default: Observations()) {
        Field("health", \.health, .bool,
              doc: "Keep the health record: when each key goes down and how long it is held, by hand, finger and kind of key, and how the pointer moves. No key is stored, but the pattern can partly show what you typed, so it stays on this machine and is included in backups. Independent of the logbook.")
        Field("health-mb", \.healthMB, .int(.range(Retention.healthMinimumMB ... 16384)).clampingToRange(),
              doc: "The size Lodestar tells you the health record is nearing. Health is never deleted on its own.",
              unit: "MB")
        Field("logbook", \.logbook, .bool,
              doc: "Keep the logbook: how you move between apps, windows and gestures, on this machine only. Sites by name, never their pages, titles or what you type. The coach reads it.")
        Field("logbook-mb", \.logbookMB, .int(.range(Retention.logbookMinimumMB ... 4096)).clampingToRange(),
              doc: "Disk the logbook may claim. Once it is full the oldest months leave first; their monthly summaries stay.",
              unit: "MB")
    }
    .readingNullAsEmpty()

    private static let coachSection = section(Coach.self, default: Coach()) {
        Field("enabled", \.enabled, .bool,
              doc: "Let Lodestar offer one improvement at a time, in quiet moments, priced in seconds.")
        Field("stand", \.stand, .bool,
              doc: "After thirty minutes of work with no break, a cue to walk for two minutes, at the next natural stopping point. Twice at most in a stretch. Off until you turn it on.")
    }
    .readingNullAsEmpty()

    private static let draftSection = section(Draft.self, default: Draft()) {
        Field("editing-style", \.editingStyle, .enumeration(LodestarText.Draft.EditingStyle.self),
              doc: "How the draft is edited: standard, as in any Mac text field, or vim, the modal editor (esc leaves typing for normal mode).")
        Field("input", \.input, .string(),
              doc: "The microphone the draft listens to, by its name in Sound settings. Empty follows the system default input.")
        Field("model", \.model, .string(oneOf: ["", "apple", "small", "standard", "full", "max"]),
              doc: "Leave empty: the draft sizes its models by this Mac's memory and fetches them once you accept them after your first take. Every setup but apple hears live with Nemotron in place of Apple's recognizer once it is here. A name forces one setup, for measuring: apple (Apple's recognizer only), small (Parakeet), standard (Parakeet, Qwen3-ASR 0.6B behind it and Gemma 4 E2B, 16 GB and up), full (Parakeet, Qwen3-ASR 1.7B and Gemma 4 E2B, 24 GB and up), max (Parakeet, Qwen3-ASR 1.7B and Qwen3.6 35B, 64 GB and up).")
        Field("words", \.words, switches("true to keep this word in the draft's vocabulary."),
              doc: "Word → true. Names and terms speech gets wrong; a settled result that sounds like one is written as it, case and all.")
    }
    .readingNullAsEmpty()

    private static let healthSection = section(Health.self, default: Health()) {
        Field("born", \.born, .optional(.string()),
              doc: "Moved to the health record, sealed. A year written here is moved there at launch and taken out of this file.")
        Field("hand", \.hand, .optional(.string(oneOf: ["left", "right", "either"])),
              doc: "Moved to the health record, sealed. A hand written here is moved there at launch and taken out of this file.")
        Field("keyboards", \.keyboards, keyboardKeys,
              doc: "Keyboard id (vendor:product:hash, as the Keyboards page shows it) → the keys a split or custom board moves. Letters keep their columns everywhere and are never here.")
    }
    .readingNullAsEmpty()
}

extension ConfigFile {
    private static let lockSection = section(Lock.self, default: Lock()) {
        Field("enabled", \.enabled, .bool, doc: "Auto-lock: lock the Mac when a security key in keys is unplugged.")
        Field("keys", \.keys,
              .lossyDictionary(of: .string(), valueDoc: "The name it is listed by in Settings, Input, Security keys."),
              doc: "Security key → name. With auto-lock on, unplugging a key listed here locks the Mac: a key by the token id macOS gives it (driver:instance, as com.apple.pivtoken:7E68…).")
    }
    .readingNullAsEmpty()

    private static let miceSection = section(Mice.self, default: Mice()) {
        Field("reversed-wheels", \.reversedWheels,
              .lossyDictionary(of: .string(), valueDoc: "The name it is listed by in Settings, Input, Mice."),
              doc: "Source → name. Each source listed has its wheel scrolling opposite to the Mac's setting, and nothing else is turned: a mouse by its id (vendor:product:hash, as Settings, Input, Mice shows it), or an app that posts a mouse's scrolls as app:<bundle id>. The trackpad is never touched.")
    }
    .readingNullAsEmpty()
}

public extension ConfigFile {
    static func sentence(for issue: Issue) -> String {
        var text = "\(dotted(issue.path)): \(issue.message)"
        if let suggestion = issue.suggestion {
            text += " (did you mean '\(suggestion)'?)"
        }
        return text
    }

    static func sentences(_ issues: [Issue]) -> [String] {
        issues.filter { $0.code != .parseError && $0.code != .repeatedKey }.map(sentence(for:))
    }

    static func problems(in tree: [String: ConfigValue]) -> [String] {
        var root = tree
        root.removeValue(forKey: "$schema")
        root.removeValue(forKey: "version")
        return sentences(schema.decode(ConfigStore.json(root), options: .lenient).issues)
    }

    private static func dotted(_ path: JSONPath) -> String {
        var text = ""
        for component in path {
            switch component {
            case let .key(key): text += text.isEmpty ? key : ".\(key)"
            case let .index(index): text += "[\(index)]"
            }
        }
        return text.isEmpty ? "top level" : text
    }
}

public extension ConfigFile {
    private static let graphShape: JSONObject = [
        "type": ["object", "null"],
        "additionalProperties": ["$ref": "#/definitions/graphNode"],
    ]

    private static let graphNode: JSONValue = [
        "oneOf": [
            ["type": "string", "description": "An app name, or a profile as browser:name (brave:Work)"],
            ["type": "object", "additionalProperties": ["$ref": "#/definitions/graphNode"]],
        ],
    ]

    static func jsonSchema() -> JSONValue {
        let document = schema.jsonSchema(options: JSONSchemaOptions(
            draft: .draft07, closesObjects: true, extraRootProperties: ConfigStore.header.jsonSchemaProperties,
        ))
        let titled = try? document.setting("lodestar configuration", at: JSONPath([.key("title")]))
            .setting(graphNode, at: JSONPath([.key("definitions"), .key("graphNode")]))
        return titled ?? document
    }

    static func jsonSchemaText() -> String {
        jsonSchema().encodedString(style: .pretty())
    }

    static func path(forAddress address: String) -> [String]? {
        schema.path(forAddress: address)?.components.compactMap {
            if case let .key(key) = $0 {
                key
            } else {
                nil
            }
        }
    }

    static let defaultTree: [String: ConfigValue] = {
        var ignored: [String] = []
        return Json.tree(of: schema.encode(ConfigFile(), style: .full), problems: &ignored) ?? [:]
    }()
}

private extension ConfigFile {
    static func withoutNulls(_ value: inout JSONValue) {
        guard case let .object(object) = value else { return }
        value = .object(JSONObject(object.compactMap { member in
            guard !member.value.isNull else { return nil }
            var kept = member.value
            withoutNulls(&kept)
            return JSONObject.Member(key: member.key, value: kept)
        }))
    }

    static func foldDefaultBrowser(_ root: inout JSONValue) {
        guard case var .object(object) = root, case var .object(web)? = object["web"] else { return }
        let fallback = web["fallback"]?.string?.trimmingCharacters(in: .whitespaces) ?? ""
        var clicks: JSONObject?
        if case let .object(found)? = web["clicks"] {
            clicks = found
        }
        let handedBack = clicks?["browser"]?.string?.trimmingCharacters(in: .whitespaces) ?? ""
        if web["default"] == nil {
            if !fallback.isEmpty, fallback.lowercased() != "most-recent" {
                web["default"] = .string(fallback)
            } else if !handedBack.isEmpty {
                web["default"] = .string(Browser(bundleID: handedBack)?.rawValue ?? handedBack)
            }
        }
        web["fallback"] = nil
        if var clicks {
            clicks["browser"] = nil
            web["clicks"] = clicks.isEmpty ? nil : .object(clicks)
        }
        object["web"] = .object(web)
        root = .object(object)
    }

    static func foldProfileRegistry(_ root: inout JSONValue) {
        guard case var .object(object) = root else { return }
        var table: [String: String] = [:]
        if case let .object(byBrowser)? = object["profiles"] {
            for browser in byBrowser {
                guard case let .object(registry) = browser.value else { continue }
                for entry in registry {
                    guard let display = entry.value.string, !display.isEmpty else { continue }
                    table[entry.key.lowercased()] = "\(browser.key.lowercased()):\(display)"
                }
            }
        }
        object["profiles"] = nil
        defer { root = .object(object) }
        let references = table
        guard !references.isEmpty else { return }

        func rewritten(_ value: String) -> String {
            references[value.lowercased()] ?? value
        }
        func mapped(_ value: JSONValue?, _ transform: (JSONValue) -> JSONValue) -> JSONValue? {
            guard case let .object(members)? = value else { return value }
            return .object(JSONObject(members.map { JSONObject.Member(key: $0.key, value: transform($0.value)) }))
        }
        func reference(_ value: JSONValue) -> JSONValue {
            value.string.map { .string(rewritten($0)) } ?? value
        }

        if case var .object(web)? = object["web"] {
            if let fallback = web["fallback"]?.string, fallback != "most-recent" {
                web["fallback"] = .string(rewritten(fallback))
            }
            web["routes"] = mapped(web["routes"], reference)
            web["links"] = mapped(web["links"]) { link in
                guard case var .object(entry) = link, let profile = entry["profile"]?.string else { return link }
                entry["profile"] = .string(rewritten(profile))
                return .object(entry)
            }
            object["web"] = .object(web)
        }
        if case var .object(meetings)? = object["meetings"] {
            meetings["calendars"] = mapped(meetings["calendars"], reference)
            object["meetings"] = .object(meetings)
        }
        func graph(_ value: JSONValue) -> JSONValue {
            switch value {
            case let .string(raw):
                for browser in Browser.allCases
                    where raw.lowercased().hasPrefix("\(browser.rawValue):")
                {
                    let suffix = String(raw.dropFirst(browser.rawValue.count + 1))
                    guard let found = references[suffix.lowercased()],
                          found.lowercased().hasPrefix("\(browser.rawValue):") else { return value }
                    return .string(found)
                }
                return value
            case .object:
                return mapped(value, graph) ?? value
            default:
                return value
            }
        }
        object["graph"] = mapped(object["graph"], graph)
    }
}

private extension Schema where Value == String {
    static func string(oneOf cases: [String]) -> Schema<String> {
        .string(.oneOf(cases.map { JSONValue.string($0) }))
    }
}
