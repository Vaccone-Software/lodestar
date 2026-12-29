import CoreGraphics
import Foundation
import LodestarCore
import LodestarRecords
import LodestarText
import StoicJSON

public struct Config {
    public enum Trigger: String, CaseIterable, Sendable {
        case rightCommand = "right-command"
        case leftCommand = "left-command"
    }

    public struct WebLink {
        public let name: String
        public let url: String
        public let profileKey: String?

        public init(name: String, url: String, profileKey: String?) {
            self.name = name
            self.url = url
            self.profileKey = profileKey
        }
    }

    public var trigger: Trigger = .rightCommand
    public var lodeTap = true
    public var autoUpdate = true
    public var channel = Updater.Channel.stable
    public var dailyCount = true
    public var sounds = true
    public var reduceLoudAudio = LoudAudio.Level.off
    public var startAtLogin = true
    public var showMenuBar = true
    public var units = ""
    public var scrollSpeed: CGFloat = 1800
    public var selectCommitOnUnique: Bool {
        true
    }

    public var disabledGestures: Set<String> = []
    public var browserProfiles: [String: BrowserProfile] = [:]

    public var meetingsEnabled = false
    public var meetingsCalendars: [String: String] = [:]
    public var webDefault = DefaultBrowser.unset
    public var webDefaultWritten = ""
    public var webSearchURL = "https://search.brave.com/search?q=%s"
    public var webLinks: [WebLink] = []
    public var webRoutes: [String: String] = [:]
    public var webHandleClicks = false
    public var clipboardEnabled = true
    public var clipboardMaxBytes = 500_000_000
    public var clipboardExcludedApps: Set<String> = []
    public var clipboardExcludePatterns: [String] = []
    public var clipboardSaveFolder = "~/Downloads"
    public var draftEditingStyle = Draft.EditingStyle.standard
    public var draftWords: [String] = []
    public var draftInput = ""
    public var draftModel = ""
    public var editorEnabled = true
    public var editorModel = ""
    public var editorSkipApps: Set<String> = []
    public var logbookBytes = Retention.behavioralBytes
    public var healthBytes = Retention.healthBytes
    public var logbookEnabled = true
    public var observationsHealth = true
    public var healthBorn: Int?
    public var healthHand = ""
    public var fingerMap = FingerMap()
    public var reversedWheels: [String: String] = [:]
    public var lockEnabled = false
    public var lockKeys: [String: String] = [:]
    public var coachEnabled = true
    public var standEnabled = false
    public var guideFade: Bool {
        true
    }

    public var keyOverrides: [Int64: String] = [:]
    public var graph: GraphNode = .init()

    public init() {}

    public mutating func registerDetected(_ profiles: [BrowserProfile]) {
        for profile in profiles {
            browserProfiles[profile.canonical] = profile
        }
    }

    public static let directory = Paths.config
    public static let file = directory.appendingPathComponent("lodestar.json")

    public static let reservedTopLevel: Set<String> = Gestures.reservedLetters

    public static func write(tree: [String: ConfigValue], to target: URL = Config.file) throws {
        try edit(in: target) { _ in tree }
        try ConfigStore.materialize(at: target)
    }

    public enum EditError: Error, CustomStringConvertible {
        case unreadable(String)
        case unparsed(String)
        case invalid(String)
        case busy(String)
        case newer(String)
        case storage(String)

        public var description: String {
            switch self {
            case let .unreadable(name): "could not read \(name)"
            case let .unparsed(detail): "the config does not parse — \(detail)"
            case let .invalid(detail): "that would make the config invalid — \(detail)"
            case let .busy(detail): "the config is being written by another process — \(detail)"
            case let .newer(file): "\(file) was written by a newer Lodestar"
            case let .storage(detail): "could not write the config — \(detail)"
            }
        }
    }

    @discardableResult
    public static func edit(
        in target: URL = Config.file,
        lockTimeout: TimeInterval = 2,
        source: String? = nil,
        _ transform: ([String: ConfigValue]) throws -> [String: ConfigValue],
    ) throws -> [String: ConfigValue] {
        let name = target.lastPathComponent
        let store: ConfigStore.Store
        do {
            store = try ConfigStore.store(at: target)
        } catch {
            throw EditError.unreadable(name)
        }
        var result: [String: ConfigValue] = [:]
        do {
            try store.blockingUpdate(waitingUpTo: .seconds(lockTimeout), source: source ?? "Lodestar") { value in
                let updated = try transform(ConfigStore.tree(of: value))
                value = try ConfigStore.file(from: updated)
                result = updated
            }
        } catch let error as ConfigStore.Store.UpdateError {
            if case let .durabilityUnknown(failure) = error {
                Log.error("config: written, but not known to be durable", ["error": "\(failure)"])
                return result
            }
            throw ConfigStore.editError(error, file: name, waited: lockTimeout)
        } catch {
            throw error
        }
        return result
    }

    public static func userTree(from source: URL = Config.file) -> [String: ConfigValue]? {
        guard let store = try? ConfigStore.store(at: source) else { return nil }
        Log.attempt("config: could not read the file for a command") { try store.reload() }
        guard store.fileProblem == nil else { return nil }
        return ConfigStore.tree(of: store.value)
    }

    public static func load(from source: URL = Config.file) -> (Config, [String]) {
        let loaded = loadSnapshot(from: source)
        return (loaded.config, loaded.problems)
    }

    public static let lastGoodFile = Paths.data.appendingPathComponent("config-last-good.json")

    private static func keepLastGood(_ source: URL, at kept: URL) {
        guard let current = try? Data(contentsOf: source), decoded(current) != nil,
              (try? Data(contentsOf: kept)) != current,
              FileManager.default.fileExists(atPath: kept.deletingLastPathComponent().path) else { return }
        Log.attempt("config: could not keep a copy of the last good file") {
            try PrivateFile.write(current, to: kept, atomically: true)
        }
    }

    private static func decoded(_ data: Data) -> ConfigFile? {
        guard let text = String(data: data, encoding: .utf8), var root = try? Json.parse(text) else { return nil }
        root.removeValue(forKey: "$schema")
        root.removeValue(forKey: "version")
        return ConfigStore.schema.decode(ConfigStore.json(root), options: .lenient).value
    }

    public static func loadSnapshot(from source: URL = Config.file, reload: Bool = true, lastGood: URL? = nil)
        -> (config: Config, problems: [String], snapshot: ConfigStore.Snapshot?)
    {
        var problems: [String] = []
        let name = source.lastPathComponent
        let store: ConfigStore.Store
        do {
            store = try ConfigStore.store(at: source)
        } catch {
            problems.append("config could not be opened (\(error)); using defaults — \(name) left untouched")
            return (build(from: [:], problems: &problems), problems, nil)
        }
        if reload, !FileManager.default.fileExists(atPath: source.path) {
            do {
                if try ConfigStore.materialize(at: source) {
                    Log.info("config: wrote default \(source.path)")
                }
            } catch {
                Log.error("config: could not write the default file", ["error": "\(error)"])
            }
        }
        if reload {
            Log.attempt("config: could not read the file") { try store.reload() }
        }
        let problem = store.fileProblem
        let kept = lastGood ?? (source == Config.file ? lastGoodFile : nil)
        var value = store.value
        var standing = store.source == .file
        let issues = store.issues
        if let problem {
            if !standing, let kept, let data = try? Data(contentsOf: kept), let file = decoded(data) {
                value = file
                standing = true
            }
            problems.append(ConfigStore.sentence(for: problem, file: name, keepingLastGood: standing))
        } else if let kept {
            keepLastGood(source, at: kept)
        }
        problems.append(contentsOf: ConfigStore.repeatedKeys(in: issues, file: name))
        problems.append(contentsOf: ConfigFile.sentences(issues))
        var config = build(from: value, problems: &problems)
        if problem != nil, !standing {
            config.clipboardEnabled = false
            config.dailyCount = false
        }
        return (config, problems,
                ConfigStore.Snapshot(value: value, problem: problem))
    }

    public static func build(from root: [String: ConfigValue], problems: inout [String]) -> Config {
        var root = root
        root.removeValue(forKey: "$schema")
        root.removeValue(forKey: "version")
        let decoded = ConfigStore.schema.decode(ConfigStore.json(root), options: .lenient)
        problems.append(contentsOf: ConfigFile.sentences(decoded.issues))
        return build(from: decoded.value ?? ConfigFile(), problems: &problems)
    }

    public static func build(from file: ConfigFile, problems: inout [String]) -> Config {
        var config = Config()
        config.sounds = file.app.sounds
        config.reduceLoudAudio = file.app.reduceLoudAudio
        config.autoUpdate = file.app.autoUpdate
        config.channel = file.app.channel
        config.dailyCount = file.app.dailyCount
        config.startAtLogin = file.app.startAtLogin
        config.showMenuBar = file.app.showMenuBar
        config.units = file.app.units
        config.trigger = file.lode.trigger
        config.lodeTap = file.lode.tap
        config.scrollSpeed = CGFloat(file.scroll.speed)
        config.clipboardEnabled = file.clipboard.enabled
        config.clipboardMaxBytes = file.clipboard.maxSizeMB * 1_000_000
        config.clipboardExcludedApps = Set(file.clipboard.excludeApps.filter(\.value).keys.map { $0.lowercased() })
        let folder = file.clipboard.saveTo.trimmingCharacters(in: .whitespaces)
        if !folder.isEmpty {
            config.clipboardSaveFolder = folder
        }
        config.clipboardExcludePatterns = file.clipboard.exclude.filter(\.value).keys.sorted()
        config.draftEditingStyle = file.draft.editingStyle
        config.draftWords = file.draft.words.filter(\.value).keys.sorted()
        config.draftInput = file.draft.input.trimmingCharacters(in: .whitespaces)
        config.draftModel = file.draft.model
        config.editorEnabled = file.editor.enabled
        config.editorModel = file.editor.model
        config.editorSkipApps = Set(file.editor.skipApps.filter(\.value).keys.map { $0.lowercased() })
        config.disabledGestures = file.gestures.disabledKeys

        func profileReference(_ raw: String, at path: String) -> String? {
            guard let profile = BrowserProfile.parse(reference: raw) else {
                problems.append("\(path) '\(raw)' is not browser:name — write it like brave:Work")
                return nil
            }
            let key = profile.canonical
            if config.browserProfiles[key] == nil {
                config.browserProfiles[key] = profile
            }
            return key
        }

        config.webDefault = DefaultBrowser.parse(file.web.default, problems: &problems)
        config.webDefaultWritten = file.web.default.trimmingCharacters(in: .whitespaces)
        if config.webDefault.profileKey != nil {
            _ = profileReference(file.web.default, at: "web.default")
        }
        config.webSearchURL = file.web.searchURL
        for (name, link) in file.web.links.sorted(by: { $0.key < $1.key }) {
            guard !link.url.isEmpty else {
                problems.append("web.links.\(name) needs a url")
                continue
            }
            let profileKey = link.profile.flatMap { profileReference($0, at: "web.links.\(name).profile") }
            config.webLinks.append(WebLink(name: name.lowercased(), url: link.url, profileKey: profileKey))
        }
        for (code, name) in file.keys {
            guard let keycode = Int64(code) else {
                problems.append("keys.\(code): keycodes are numbers")
                continue
            }
            guard Keys.isValidName(name) else {
                problems.append("keys.\(code): unknown key name '\(name)'")
                continue
            }
            config.keyOverrides[keycode] = name
        }
        config.meetingsEnabled = file.meetings.enabled
        for (name, profile) in file.meetings.calendars {
            if let key = profileReference(profile, at: "meetings.calendars.\(name)") {
                config.meetingsCalendars[name] = key
            }
        }
        for (pattern, profile) in file.web.routes {
            if let key = profileReference(profile, at: "web.routes.\(pattern)") {
                config.webRoutes[pattern.lowercased()] = key
            }
        }
        config.logbookBytes = Int64(file.observations.logbookMB) << 20
        config.healthBytes = Int64(file.observations.healthMB) << 20
        config.logbookEnabled = file.observations.logbook
        config.observationsHealth = file.observations.health
        config.coachEnabled = file.coach.enabled
        config.standEnabled = file.coach.stand
        if let born = file.health.born {
            config.healthBorn = Person.year(born)
        }
        config.healthHand = file.health.hand ?? ""
        for (id, keys) in file.health.keyboards {
            for (name, placed) in keys {
                guard let key = Keys.SpecialKey(rawValue: name) else {
                    let known = Keys.SpecialKey.allCases.map(\.rawValue).joined(separator: ", ")
                    problems.append("health.keyboards.\(id).\(name): unknown key — one of \(known)")
                    continue
                }
                guard let placement = FingerMap.Placement(parsing: placed) else {
                    problems.append("health.keyboards.\(id).\(name): a side and a finger, like 'right thumb'")
                    continue
                }
                config.fingerMap.keyboards[id, default: [:]][key] = placement
            }
        }
        for (id, name) in file.mice.reversedWheels {
            if WheelSource.isValid(id) {
                config.reversedWheels[id] = name
            } else {
                problems.append("mice.reversed-wheels.\(id): a mouse's id as Settings, Input, Mice shows it, or app:<bundle id>")
            }
        }
        config.lockEnabled = file.lock.enabled
        for (id, name) in file.lock.keys {
            if SecurityKeyID.isValid(id) {
                config.lockKeys[id] = name
            } else {
                problems.append("lock.keys.\(id): a security key's token id as macOS gives it, like com.apple.pivtoken:7E68CA73")
            }
        }
        config.webHandleClicks = file.web.clicks.enabled
        if config.webHandleClicks, config.webDefault.bundleID.isEmpty {
            problems.append("web.clicks.enabled is on but web.default is empty — unrouted links have nowhere to go")
        }

        let graph = JSONValue.object(JSONObject([JSONObject.Member(key: "graph", value: file.graph)]))
        if file.graph.object == nil {
            problems.append("graph should be a block of letters, each an app name or a block of its own")
        } else if let graphTable = Json.tree(of: graph, problems: &problems)?["graph"]?.table {
            config.graph = GraphNode.build(from: graphTable, path: "", problems: &problems)
            for key in config.graph.children.keys where reservedTopLevel.contains(key) {
                problems.append("graph uses reserved first letter '\(key)' — ignored")
                config.graph.children.removeValue(forKey: key)
            }
            for (_, target) in config.graph.leaves() {
                if case let .browserProfile(profile) = target,
                   config.browserProfiles[profile.canonical] == nil
                {
                    config.browserProfiles[profile.canonical] = profile
                }
            }
        }
        return config
    }
}
