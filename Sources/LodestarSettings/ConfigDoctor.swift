import AppKit
import EventKit
import Foundation
import LodestarClipboard
import LodestarConfig
import LodestarCore
import LodestarNavigator
import LodestarRecords
import LodestarWindows
import Stoic
import StoicTime

package enum ConfigDoctor {
    package static func groundTruthProblems(_ config: Config) -> [String] {
        var problems: [String] = []
        if config.meetingsEnabled {
            let status = EKEventStore.authorizationStatus(for: .event)
            let granted: Bool = if #available(macOS 14.0, *) {
                status == .fullAccess
            } else {
                status == .authorized
            }
            if !granted, status != .notDetermined {
                problems.append("meetings.enabled is true but calendar access is denied "
                    + "— allow Lodestar under Privacy & Security → Calendars")
            }
        }
        if case let .app(bundleID) = config.webDefault,
           NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) == nil
        {
            problems.append("web.default: \(bundleID) is not on this Mac. Choose a default browser in Settings, Routing")
        }
        for (path, key) in profileReferences(config).sorted(by: { $0.0 < $1.0 }) {
            guard let profile = config.browserProfiles[key] else { continue }
            let browser = profile.browser
            switch BrowserProfiles.listing(for: browser) {
            case .refused:
                problems.append("\(path): macOS keeps \(browser.label)'s profiles from Lodestar. "
                    + "Turn on \(browser.appName) under Lodestar in Privacy & Security, Files & Folders")
                continue
            case .notSeen:
                problems.append("\(path): Lodestar has not seen Safari's profiles yet. Open Safari once")
                continue
            case let .unreadable(reason):
                problems.append("\(path): Lodestar could not read \(browser.label)'s profiles (\(reason))")
                continue
            case .profiles, .notInstalled:
                break
            }
            let known = BrowserProfiles.knownDisplayNames(for: browser)
            guard !known.isEmpty, !known.contains(profile.display.lowercased()) else { continue }
            problems.append("\(path): \(browser.label) has no profile "
                + "named '\(profile.display)'")
        }
        return problems
    }

    static func profileReferences(_ config: Config) -> [(String, String)] {
        var references: [(String, String)] = []
        if let key = config.webDefault.profileKey {
            references.append(("web.default", key))
        }
        for (pattern, key) in config.webRoutes {
            references.append(("web.routes.\(pattern)", key))
        }
        for link in config.webLinks {
            if let key = link.profileKey {
                references.append(("web.links.\(link.name).profile", key))
            }
        }
        for (calendar, key) in config.meetingsCalendars {
            references.append(("meetings.calendars.\(calendar)", key))
        }
        for (path, target) in graphTargets(config.graph, prefix: "") {
            if case let .browserProfile(profile) = target {
                references.append(("graph.\(path)", profile.canonical))
            }
        }
        return references
    }

    package static func semanticWarnings(_ config: Config, appIndex: AppIndex) -> [String] {
        var warnings: [String] = []
        for (path, name) in appLeaves(config.graph, prefix: "") {
            let exact = appIndex.entries.contains { $0.name.lowercased() == name.lowercased() }
            if !exact {
                if let suggestion = appIndex.entry(named: name), suggestion.name.lowercased() != name.lowercased() {
                    warnings.append("graph.\(path): no app named '\(name)' — did you mean '\(suggestion.name)'?")
                } else {
                    warnings.append("graph.\(path): no installed app named '\(name)'")
                }
            }
        }
        return warnings
    }

    package static func emitSchema(to file: URL = Config.directory.appendingPathComponent("lodestar-schema.json")) {
        let schema = Data(ConfigFile.jsonSchemaText().utf8)
        guard (try? Data(contentsOf: file)) != schema else { return }
        Log.attempt("config: could not write the editor schema beside the config") {
            try DurableFile.write(schema, to: file)
        }
    }

    private static func appLeaves(_ node: GraphNode, prefix: String) -> [(String, String)] {
        graphTargets(node, prefix: prefix).compactMap { path, target in
            if case let .app(name) = target {
                return (path, name)
            }
            return nil
        }
    }

    private static func graphTargets(_ node: GraphNode, prefix: String) -> [(String, GraphTarget)] {
        var out: [(String, GraphTarget)] = []
        for (letter, child) in node.children.sorted(by: { $0.key < $1.key }) {
            let path = prefix.isEmpty ? letter : "\(prefix).\(letter)"
            if let target = child.target, child.children.isEmpty {
                out.append((path, target))
            } else {
                out.append(contentsOf: graphTargets(child, prefix: path))
            }
        }
        return out
    }
}

func collectConfigProblems() -> [String] {
    let (config, problems) = Config.load()
    let appIndex = AppIndex()
    appIndex.refresh()
    return problems
        + ConfigDoctor.groundTruthProblems(config)
        + ConfigDoctor.semanticWarnings(config, appIndex: appIndex)
}

package func runConfigCheck(json: Bool) -> Never {
    let all = collectConfigProblems()
    ConfigDoctor.emitSchema()
    if json {
        let payload: [String: Any] = ["ok": all.isEmpty, "problems": all,
                                      "config": Config.file.path,
                                      "version": Lodestar.version]
        do {
            let data = try JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
            print(String(decoding: data, as: UTF8.self))
        } catch {
            print("✕ could not write the report: \(error)")
            exit(1)
        }
        exit(all.isEmpty ? 0 : 1)
    }
    print("Lodestar check · \(Config.file.path)")
    if all.isEmpty {
        print("✓ no problems")
        exit(0)
    }
    for problem in all {
        print("• \(problem)")
    }
    exit(1)
}

package func runDiagnose() -> Never {
    print(diagnoseReport())
    exit(0)
}

func diagnoseReport() -> String {
    var lines: [String] = []
    lines.append("═══ Lodestar diagnose · v\(Lodestar.version) · \(ISO8601DateFormatter().string(from: Moment.now.date))")
    lines.append("")

    if let pid = runningLodestar() {
        lines.append("instance: running (pid \(pid))")
    } else {
        lines.append("instance: NOT RUNNING")
    }
    lines.append("accessibility: \(Permissions.isTrusted ? "trusted" : "NOT TRUSTED")")
    lines.append("")

    lines.append("displays:")
    for info in Displays.ordered() {
        let uuid = Displays.uuid(for: info.id) ?? "?"
        lines.append("  \(info.id) \(Int(info.bounds.width))x\(Int(info.bounds.height)) at (\(Int(info.bounds.minX)),\(Int(info.bounds.minY))) uuid=\(uuid.prefix(8))…")
    }
    lines.append("")

    let problems = collectConfigProblems()
    lines.append("config: \(Config.file.path)")
    lines.append(problems.isEmpty ? "  ✓ valid" : problems.map { "  • \($0)" }.joined(separator: "\n"))
    lines.append("")

    let sealedVault = try? Vault.system()
    if let sealedVault {
        switch StateStore.read(vault: sealedVault) {
        case let .state(state, sealed):
            lines.append("state: \(state.breaths.count) breaths, \(state.parked.count) parked, version \(state.version.map(String.init) ?? "unversioned")"
                + (sealed ? "" : " (not sealed yet: it is sealed when Lodestar next runs)"))
        case .absent:
            lines.append("state: none saved yet")
        case .unavailable:
            lines.append("state: sealed, and its key is unavailable — nothing was read")
        case .unreadable:
            lines.append("state: ⚠ would not open (altered, or sealed under another key); it is kept as it is")
        }
        lines.append(contentsOf: RecordStatus.stateLines(RecordStatus.state(vault: sealedVault, directory: Paths.data)))
    } else {
        lines.append("state: sealed, and the keychain is not available to this process — nothing was read")
    }
    lines.append(contentsOf: ReleaseRecords.diagnosis())
    let bounds = Config.load().0
    let usage = Retention.healthUsage(in: Paths.data)
    lines.append(String(format: "health record: %.0f MB of %.0f MB", Double(usage.bytes) / 1_048_576,
                        Double(bounds.healthBytes) / 1_048_576))
    if let warning = Retention.healthWarning(in: Paths.data, bound: bounds.healthBytes) {
        lines.append("  ⚠ \(warning)")
    }
    let logbook = Retention.behavioralUsage(in: Paths.data)
    lines.append(String(format: "logbook: %.0f MB of %.0f MB", Double(logbook.bytes) / 1_048_576,
                        Double(bounds.logbookBytes) / 1_048_576))
    if let vault = sealedVault {
        lines.append(contentsOf: RecordStatus.healthLines(RecordStatus.health(vault: vault, directory: Paths.data)))
        lines.append(contentsOf: RecordStatus.logbookLines(RecordStatus.logbook(vault: vault, directory: Paths.data)))
        lines.append(contentsOf: RecordStatus.clipboardLines(RecordStatus.clipboard(vault: vault, root: Paths.clipboard)))
        let failed = SealedFailures.tally
        if failed.total > 0 {
            lines.append("  ⚠ this run could not open \(failed.total) sealed values or files (\(failed.tampered) altered, \(failed.unknownKey) under an unknown key)")
        }
    }
    lines.append("")

    lines.append("log tail (\(Log.file.path)):")
    if let content = try? String(contentsOf: Log.file, encoding: .utf8) {
        for line in content.split(separator: "\n").suffix(40) {
            lines.append("  \(line)")
        }
    } else {
        lines.append("  (no log)")
    }
    return lines.joined(separator: "\n")
}

package func runResetConfig() -> Never {
    let stamp = ISO8601DateFormatter().string(from: Moment.now.date).replacingOccurrences(of: ":", with: "-")
    let backup = Config.directory.appendingPathComponent("\(Config.file.lastPathComponent).backup-\(stamp)")
    do {
        let kept = try Config.reset(backingUpTo: backup)
        if let kept {
            print("backed up \(Config.file.lastPathComponent) → \(kept.lastPathComponent)")
        }
    } catch let error as Config.ResetError {
        if case let .writeFailed(_, kept?) = error {
            print("backed up \(Config.file.lastPathComponent) → \(kept.lastPathComponent)")
        }
        print("✕ \(error)")
        exit(1)
    } catch {
        // stoic:allow(error-text-shown): printed by the `lodestar reset-config` verb to the person's own terminal, not shown in any panel, where Foundation's sentence about their own file is what they came to read.
        print("✕ could not write the default config: \(error.localizedDescription)")
        exit(1)
    }
    print("✓ fresh default config written — \(Config.file.path)")
    if let pid = runningLodestar() {
        kill(pid, SIGUSR2)
        print("✓ reloaded the running instance (pid \(pid))")
    }
    exit(0)
}

package func runUninstall(dryRun: Bool, purge: Bool) -> Never {
    let plan = UninstallPlan.live(purge: purge)
    let keptNote = plan.kept.isEmpty ? nil
        : "keeping \(plan.kept.map(\.path).joined(separator: " and ")) and their keys in your login keychain: your config, layouts and clipboard survive a reinstall (lodestar uninstall --purge removes them)"
    if dryRun {
        print("uninstall would:")
        for step in plan.steps {
            print("  • \(step.name)")
        }
        if let keptNote {
            print("  (\(keptNote))")
        }
        exit(0)
    }
    var problems: [String] = []
    for step in plan.steps {
        print("• \(step.name)")
        for problem in step.run() {
            print("  ✕ \(problem)")
            problems.append(problem)
        }
    }
    if let keptNote {
        print(keptNote)
    }
    if !problems.isEmpty {
        print("✕ Lodestar uninstalled, but \(problems.count == 1 ? "one step" : "\(problems.count) steps") did not finish (above). \(UninstallPlan.closing)")
        exit(1)
    }
    print("✓ Lodestar uninstalled. \(UninstallPlan.closing)")
    exit(0)
}

package func runConfigVerb(_ arguments: [String]) -> Never {
    func userTree() -> [String: ConfigValue]? {
        Config.userTree()
    }
    func signalRunningInstance() {
        if let pid = runningLodestar() {
            kill(pid, SIGUSR2)
            print("✓ applied to the running instance (pid \(pid))")
        }
    }

    guard let tree = userTree() else {
        print("✕ the config does not parse — run: lodestar check")
        exit(1)
    }

    switch arguments.first {
    case nil:
        print(Json.emit(Json.merged(defaults: ConfigFile.defaultTree, overlay: tree)), terminator: "")
        exit(0)

    case "get":
        guard arguments.count == 2 else {
            print("usage: lodestar config get <dotted.path>")
            exit(64)
        }
        let effective = Json.merged(defaults: ConfigFile.defaultTree, overlay: tree)
        guard let path = ConfigFile.path(forAddress: arguments[1]), let value = effective.value(at: path) else {
            print("✕ nothing at \(arguments[1])")
            exit(1)
        }
        print(Json.emitFragment(value))
        exit(0)

    case "set", "unset":
        guard let current = userTree() else {
            print("✕ the config does not parse — fix it (lodestar check) before writing")
            exit(1)
        }
        let updated: [String: ConfigValue]
        let transform: ([String: ConfigValue]) -> [String: ConfigValue]
        if arguments.first == "set" {
            guard arguments.count == 3 else {
                print("usage: lodestar config set <dotted.path> <value>")
                exit(64)
            }
            guard let path = ConfigFile.path(forAddress: arguments[1]) else {
                print("✕ \(arguments[1]) is not an address")
                exit(64)
            }
            guard let next = Json.setting(current, path: path, to: Json.parseFragment(arguments[2])) else {
                print("✕ a value already sits on that path — unset it first")
                exit(1)
            }
            updated = next
            transform = { fresh in
                Json.setting(fresh, path: path, to: Json.parseFragment(arguments[2])) ?? fresh
            }
        } else {
            guard arguments.count == 2 else {
                print("usage: lodestar config unset <dotted.path>")
                exit(64)
            }
            guard let path = ConfigFile.path(forAddress: arguments[1]) else {
                print("✕ \(arguments[1]) is not an address")
                exit(64)
            }
            switch Json.removing(current, path: path) {
            case let .removed(next):
                updated = next
            case .absent:
                print("✓ \(arguments[1]) is already the default")
                exit(0)
            case let .blocked(prefix):
                print("✕ \(arguments[1]) is not reachable — a value sits at \(prefix)")
                exit(1)
            }
            transform = { fresh in
                if case let .removed(next) = Json.removing(fresh, path: path) {
                    return next
                }
                return fresh
            }
        }
        let before = ConfigFile.problems(in: current)
        let after = ConfigFile.problems(in: updated)
        let introduced = after.filter { !before.contains($0) }
        guard introduced.isEmpty else {
            for problem in introduced {
                print("✕ \(problem)")
            }
            print("nothing written")
            exit(1)
        }
        do {
            try Config.edit { fresh in transform(fresh) }
        } catch {
            print("✕ could not write the config: \(error)")
            exit(1)
        }
        if arguments.first == "set" {
            print("✓ \(arguments[1]) = \(Json.emitFragment(Json.parseFragment(arguments[2])))")
        } else {
            print("✓ \(arguments[1]) → default")
        }
        signalRunningInstance()
        exit(0)

    default:
        print("unknown config command: \(arguments[0])")
        print("usage: lodestar config [get <path> | set <path> <value> | unset <path>]")
        exit(64)
    }
}

package func runApps() -> Never {
    let appIndex = AppIndex()
    appIndex.refresh()
    for name in appIndex.entries.map(\.name).sorted(by: { $0.lowercased() < $1.lowercased() }) {
        print(name)
    }
    exit(0)
}

package func runningLodestar() -> Int32? {
    SingleInstance.runningCopy(files: .init(lock: Paths.lockFile, pid: Paths.pidFile))
}

package func runReload() -> Never {
    guard let pid = runningLodestar() else {
        print("✕ Lodestar is not running")
        exit(1)
    }
    let problems = collectConfigProblems()
    kill(pid, SIGUSR2)
    if problems.isEmpty {
        print("✓ reloaded (pid \(pid))")
        exit(0)
    }
    print("⚠ reloaded (pid \(pid)) with problems:")
    for problem in problems {
        print("• \(problem)")
    }
    exit(1)
}

func recordsCleared(logbookOnly: Bool, healthOnly: Bool) -> (logbook: Bool, health: Bool) {
    (logbookOnly || !healthOnly, healthOnly || !logbookOnly)
}

package func runObservations(clear: Bool, logbookOnly: Bool = false, healthOnly: Bool = false,
                             engine: Bool) -> Never
{
    Log.stdoutEnabled = false
    guard let vault = try? Vault.system() else {
        print("✕ the keychain is not available to this process")
        exit(69)
    }
    let store = ObservationStore(vault: vault)
    if clear {
        let (logbook, health) = recordsCleared(logbookOnly: logbookOnly, healthOnly: healthOnly)
        if logbook {
            store.clearLogbook()
        }
        if health {
            store.clearHealth()
        }
        store.requestClear(logbook: logbook, health: health)
        if let pid = runningLodestar() {
            kill(pid, SIGUSR2)
        }
        let what = logbook && health ? "the logbook and the health record"
            : logbook ? "the logbook (the health record is kept)"
            : "the health record (the logbook is kept)"
        print("✓ cleared \(what)")
        exit(0)
    }
    store.load(compacting: false)
    let o = store.observations
    let events = store.allEvents()
    let (config, _) = Config.load()

    if case let .paused(why) = vault.ring(.logbook).availability {
        print("the logbook is sealed and its key is unavailable (\(why.words)) — nothing was read. Try again when the keychain is unlocked.")
        exit(69)
    }
    guard o.updated != .distantPast else {
        print("no observations yet · \(ObservationStore.defaultFile.path)")
        print("set observations.logbook to false to keep it that way.")
        exit(0)
    }

    let bound = config.graph.leaves()
    let savedBreaths: [BreathRecord] = StateStore.read(vault: vault).state?.breaths ?? []
    let breathPaths = savedBreaths.map(\.path)
    let breaths = savedBreaths.map {
        Advisor.Breath(path: $0.path, apps: $0.members.map(\.appName))
    }
    let context = Advisor.Context(
        observations: o, events: events,
        leaves: bound.map { Advisor.Leaf(chain: $0.chain, label: $0.target.label,
                                         value: $0.target.configValue) },
        webRoutes: config.webRoutes,
        profileKeys: Dictionary(config.browserProfiles.map {
            ($0.value.reference, $0.value.reference)
        }, uniquingKeysWith: { first, _ in first }),
        meetingsEnabled: config.meetingsEnabled,
        breathPaths: breathPaths,
        breaths: breaths,
    )

    if engine {
        runObservationsEngine(context)
    }

    let days = max(1, Int(Moment.now.date.timeIntervalSince(o.since) / 86400))
    print("observations · \(days) day\(days == 1 ? "" : "s") · \(events.count) events"
        + " · nothing here leaves this machine")
    do {
        if let archive = Rollup.load(file: store.rollupFile, ring: vault.ring(.logbook)).archive,
           !archive.months.isEmpty
        {
            let keys = archive.months.keys.sorted()
            print("archive · \(keys.count) month\(keys.count == 1 ? "" : "s")"
                + " (\(keys.first!) … \(keys.last!)) · \(store.rollupFile.lastPathComponent)"
                + " · cleared by observations clear")
        }
    }
    if SealedFailures.tally.total > 0 {
        print("⚠ \(SealedFailures.tally.total) sealed values or files did not open and were left as they are — see `lodestar diagnose`")
    }
    print("")

    func pad(_ text: String, _ width: Int) -> String {
        text.count >= width ? text : text + String(repeating: " ", count: width - text.count)
    }
    func seconds(_ value: TimeInterval) -> String {
        String(format: "%.2fs", value)
    }
    func clockTime(_ hours: Double) -> String {
        let wrapped = hours.truncatingRemainder(dividingBy: 24)
        let normalized = wrapped < 0 ? wrapped + 24 : wrapped
        return String(format: "%02d:%02d", Int(normalized),
                      Int((normalized - Double(Int(normalized))) * 60))
    }

    if !bound.isEmpty {
        print("addresses")
        for leaf in bound.sorted(by: { $0.chain.joined() < $1.chain.joined() }) {
            let shown = "star " + leaf.chain.joined(separator: " ")
            let record = o.addresses[Observations.key(leaf.chain)]
            var columns = [pad(shown, 16), pad(leaf.target.label, 18)]
            columns.append(pad("\(record?.completions ?? 0) uses", 10))
            if let fluency = o.fluency(leaf.chain, pos: 0) {
                columns.append(pad(seconds(fluency.median), 8))
            } else {
                columns.append(pad("", 8))
            }
            if let blind = o.blindRate(leaf.chain) {
                columns.append(pad("\(Int(blind * 100))% blind", 10))
            } else {
                columns.append(pad("", 10))
            }
            var notes: [String] = []
            if let record, record.abandons > 0 {
                notes.append("\(record.abandons) abandoned")
            }
            if let record, record.wrongKeys > 0 {
                var note = "\(record.wrongKeys) wrong keys"
                if let (letter, count) = record.confusion.max(by: { $0.value < $1.value }),
                   count > 1
                {
                    note += " (mostly \(letter))"
                }
                notes.append(note)
            }
            print("  " + columns.joined() + notes.joined(separator: " · "))
        }
        print("")
    }

    let apps = o.apps.sorted { $0.value.reaches > $1.value.reaches }.prefix(15)
    if !apps.isEmpty {
        print("apps")
        for (name, record) in apps {
            var line = pad("  " + name, 26)
            line += pad("graph \(record.graph)", 12) + pad("launcher \(record.searcher)", 14)
            if let share = o.routeShare(name) {
                line += pad("\(Int(share * 100))% searched", 15)
            }
            if let launcher = o.launcherSeconds(name) {
                line += pad(seconds(launcher) + " a search", 16)
            } else if let typed = o.medianTyped(name) {
                line += pad("\(typed) chars", 10)
            }
            print(line)
        }
        print("")
    }

    let hosts = o.hosts.sorted { $0.value.count > $1.value.count }.prefix(8)
    if !hosts.isEmpty {
        print("hosts")
        for (host, record) in hosts {
            var line = pad("  " + host, 30) + pad("\(record.count) opens", 10)
            if let (profile, hits) = record.profiles.max(by: { $0.value < $1.value }) {
                line += "\(profile) \(hits)/\(record.count)"
            }
            print(line)
        }
        print("")
    }

    let pairs = Transitions.strongPairs(o.transitions).prefix(5)
    if !pairs.isEmpty {
        print("moves" + (o.transitionPulls == nil ? "" : " · pulled = brought into view, what a layout saves"))
        for pair in pairs {
            var line = "  " + pad("\(pair.from) → \(pair.to)", 34)
                + String(format: "%.0f×", pair.count)
                + (pair.moreThanChance.map { " · " + $0 } ?? "")
            if let pulls = o.transitionPulls {
                line += String(format: " · %.0f pulled", pulls[pair.from]?[pair.to] ?? 0)
            }
            print(line)
        }
        print("")
    }

    if let roads = o.focusRoads, !roads.isEmpty {
        let total = max(1, roads.values.reduce(0, +))
        let list = roads.sorted { $0.value > $1.value || ($0.value == $1.value && $0.key < $1.key) }
            .map { "\($0.key) \($0.value * 100 / total)%" }
        print("roads · how focus moved · \(total) change\(total == 1 ? "" : "s")")
        print("  " + list.joined(separator: " · "))
        print("")
    }

    if !o.verbs.isEmpty {
        let list = o.verbs.sorted { $0.value > $1.value }.map { "\($0.key) \($0.value)" }
        print("verbs")
        print("  " + list.joined(separator: " · "))
        print("")
    }

    if !o.selects.isEmpty {
        print("select")
        for (name, record) in o.selects.sorted(by: { $0.value.completed + $0.value.abandoned
                > $1.value.completed + $1.value.abandoned
        }).prefix(10) {
            var line = pad("  " + name, 26)
            line += pad("\(record.completed) selected", 14)
            if record.abandoned > 0 {
                line += pad("\(record.abandoned) abandoned", 14)
            }
            if let off = record.pointerOffAbandoned, off > 0 {
                line += pad("\(off) pointer elsewhere", 22)
            }
            let total = max(1, record.ocr + record.ax)
            line += pad("\(Int(Double(record.ocr) / Double(total) * 100))% pixels", 12)
            if let seconds = record.seconds.mean {
                line += String(format: "%.1fs a span", seconds)
            }
            print(line)
        }
        print("")
    }

    let editorCutoff = Moment.now.date.addingTimeInterval(-28 * 86400)
    let edits = events.filter { $0.kind == .editor && $0.t >= editorCutoff }
    if !edits.isEmpty {
        print("editor")
        for line in EditorRecord(events: edits).report() {
            print(line)
        }
        print("")
    }

    let cutoff = Moment.now.date.addingTimeInterval(-28 * 86400)
    let drafts = events.filter { $0.kind == .draft && $0.t >= cutoff && $0.action != "empty" }
    if !drafts.isEmpty {
        let calendar = Calendar.device
        let days = max(1, Set(drafts.map { calendar.startOfDay(for: $0.t) }).count)
        let spoke = drafts.filter { $0.source == "speak" }.count
        let pasted = drafts.filter { $0.action == "pasted" || $0.action == "replaced" }.count
        let copied = drafts.filter { $0.action == "copied" }.count
        let cancelled = drafts.filter { $0.action == "cancelled" }.count
        let words = drafts.reduce(0) { $0 + ($1.words ?? 0) }
        let typed = drafts.reduce(0) { $0 + ($1.typed ?? 0) }
        var line = pad("draft", 10)
        line += pad(String(format: "%.1f/day", Double(drafts.count) / Double(days)), 10)
        line += pad("\(spoke) spoken · \(drafts.count - spoke) edited", 24)
        line += pad("\(pasted) pasted", 12)
        if copied > 0 {
            line += pad("\(copied) copied", 11)
        }
        if cancelled > 0 {
            line += pad("\(cancelled) cancelled", 14)
        }
        print(line)
        var detail = pad("", 10)
        detail += pad(String(format: "%.0f words/day", Double(words) / Double(days)), 16)
        detail += pad("\(typed) typed", 12)
        let firstWords = drafts.compactMap(\.firstWord).sorted()
        if !firstWords.isEmpty {
            detail += pad(String(format: "%.1fs to the first word", firstWords[firstWords.count / 2]), 26)
        }
        let seconds = drafts.compactMap(\.seconds).sorted()
        if !seconds.isEmpty {
            detail += String(format: "%.0fs a draft", seconds[seconds.count / 2])
        }
        print(detail)
        let spokenDrafts = drafts.filter { $0.source == "speak" }
        let warmFirst = spokenDrafts.filter { $0.warm == true }.compactMap(\.firstWord).sorted()
        let coldFirst = spokenDrafts.filter { $0.warm == false }.compactMap(\.firstWord).sorted()
        if !warmFirst.isEmpty || !coldFirst.isEmpty {
            var warmup = pad("", 10)
            if !warmFirst.isEmpty {
                warmup += pad(String(format: "warm %.1fs to first word", warmFirst[warmFirst.count / 2]), 26)
            }
            if !coldFirst.isEmpty {
                warmup += pad(String(format: "cold %.1fs", coldFirst[coldFirst.count / 2]), 12)
                warmup += String(format: "%d cold start%@", coldFirst.count, coldFirst.count == 1 ? "" : "s")
            } else if !warmFirst.isEmpty {
                warmup += "every start warm"
            }
            print(warmup)
        }
        print("")
    }

    if let keep = KeepReport.compute(events: events) {
        let letters = Clipboard.recentLabels
        func share(_ count: Int, _ of: Int) -> String {
            of > 0 ? String(format: " (%d%%)", Int((Double(count) / Double(of) * 100).rounded())) : ""
        }
        func median(_ value: Double?, _ suffix: String) -> String {
            value.map { String(format: "%.1fs %@", $0, suffix) } ?? ""
        }
        var head = pad("keep", 10)
        head += pad("\(keep.opens) opens", 12)
        head += pad(String(format: "%.1f/day", keep.perDay), 10)
        head += pad("\(keep.pasted) pasted", 12)
        head += pad("\(keep.acted) acted", 10)
        head += "\(keep.abandoned) abandoned" + share(keep.abandoned, keep.opens)
        print(head)
        if keep.acted > 0 {
            let verbs = keep.actedVerbs.sorted { $0.value > $1.value || ($0.value == $1.value && $0.key < $1.key) }
            print(pad("", 10) + "acted by " + verbs.map { "\($0.key) \($0.value)" }.joined(separator: " · "))
        }
        if keep.pasted > 0 {
            print(pad("  how", 10)
                + "label \(keep.byLabel) · keepsake \(keep.byKeepsake) · search \(keep.bySearch)"
                + "   plain \(keep.plain) · native \(keep.native) · reading \(keep.reading)")
            let cards = zip(letters, keep.labelRanks).map { "\($0) \($1)" }.joined(separator: " · ")
            let slots = keep.slots.enumerated().map { "\($0.offset + 1) \($0.element)" }
                .joined(separator: " · ")
            print(pad("  cards", 10) + cards + "   keepsakes " + slots)
        }
        if keep.abandoned > 0 {
            print(pad("  left", 10)
                + "\(keep.lookedAndLeft) with no key · \(keep.typedAndLeft) typed a search"
                + " · \(keep.namedAndLeft) named a card · \(keep.otherKeyAndLeft) other key")
        }
        if keep.thenWatched > 0 {
            let names = ["paste": "⌘V"]
            func counts(_ words: [String], _ by: [String: Int]) -> String {
                words.compactMap { word in
                    by[word].map { "\(names[word] ?? word) \($0)" }
                }.joined(separator: " · ")
            }
            print(pad("  then", 10)
                + "no-key opens closed by " + counts(KeepReport.closedWords, keep.thenClosed)
                + " · next " + counts(KeepReport.nextWords, keep.thenNext))
        }
        if keep.watchedPastes > 0 {
            print(pad("  undone", 10)
                + "\(keep.undone) of \(keep.watchedPastes) pastes within \(Int(HotkeyEngine.watchSecondsAfterPaste)) s")
        }
        let waits = [median(keep.abandonedSeconds, "open when left"),
                     median(keep.pastedSeconds, "open when pasted"),
                     median(keep.pastedFirstKey, "to the first key")].filter { !$0.isEmpty }
        if !waits.isEmpty {
            print(pad("  median", 10) + waits.joined(separator: " · "))
        }
        if keep.searches > 0 {
            var search = "\(keep.searchPasted) pasted · \(keep.searchLeft) left"
            if keep.searchActed > 0 {
                search += " · \(keep.searchActed) acted"
            }
            if let matches = keep.medianMatches {
                search += String(format: " · median %.0f matches", matches)
            }
            if keep.depthOnShow + keep.depthBeyond > 0 {
                search += " · \(keep.depthBeyond) of \(keep.depthOnShow + keep.depthBeyond) pastes"
                    + " from beyond the \(Clipboard.recentLabels.count) on show"
                if let depth = keep.medianDepth {
                    search += String(format: " (median depth %.0f)", depth)
                }
            }
            print(pad("  search", 10) + search)
        }
        if !keep.apps.isEmpty {
            print(pad("  into", 10)
                + keep.apps.prefix(5).map { "\($0.app) \($0.count)" }.joined(separator: " · "))
        }
        print("")
    }

    if let health = Health.summary(events: events, days: 28) {
        print("health · last \(health.days) active day\(health.days == 1 ? "" : "s")"
            + " · counts and moments only, no key or order kept")
        var input = pad("  input", 10)
        let keysPerDay = Double(health.keys) / Double(max(1, health.days))
        input += pad(keysPerDay >= 1000
            ? String(format: "%.1fk keys/day", keysPerDay / 1000)
            : String(format: "%.0f keys/day", keysPerDay), 16)
        if let rate = health.correctionRate {
            input += pad(String(format: "%.1f%% corrections", rate * 100), 20)
        }
        if let pointer = health.pointerShare {
            input += String(format: "pointer share %d%%", Int(pointer * 100))
        }
        print(input)
        if health.backspaceRunKeys.reduce(0, +) > 0,
           let typo = health.typoShare, let revision = health.revisionShare
        {
            var runs = pad("  backspace", 10)
            runs += pad(String(format: "%.0f%% single", typo * 100), 16)
            runs += pad(String(format: "%.0f%% in runs of 2 to 4", max(0, 1 - typo - revision) * 100), 26)
            runs += String(format: "%.0f%% in runs of 5 or more · revision, not typo",
                           revision * 100)
            print(runs)
        }
        var rhythm = pad("  rhythm", 10)
        rhythm += pad(String(format: "%.1fh active/day",
                             Double(health.activeMinutes) / 60 / Double(max(1, health.days))), 18)
        rhythm += pad("longest stretch \(health.longestStretchMinutes)m", 24)
        if let mean = health.interKeyMean {
            rhythm += String(format: "inter-key %.0fms", mean * 1000)
        }
        print(rhythm)
        if let blind = BlindSummary.line(BlindSummary.rows(events: events, days: 28)) {
            print(pad("  blind", 10) + blind)
        }
        if let peak = health.hourMinutes.enumerated().max(by: { $0.element < $1.element }),
           peak.element > 0
        {
            let late = health.hourMinutes[23] + health.hourMinutes[0]
                + health.hourMinutes[1] + health.hourMinutes[2]
            let total = max(1, health.activeMinutes)
            print(pad("  shape", 10)
                + pad(String(format: "peak %02d:00", peak.offset), 14)
                + "late night \(late * 100 / total)% (23:00 to 03:00)")
        }
        if let hold = health.holdMean {
            var press = pad("  press", 10)
            press += pad(String(format: "hold %.0fms", hold * 1000), 16)
            if let cv = health.holdCV {
                press += pad(String(format: "variation %.0f%%", cv * 100), 18)
            }
            if let median = health.holdHistogram.median {
                press += pad(String(format: "median %.0fms", median * 1000), 14)
            }
            if let fix = health.fixMean {
                press += String(format: "fix %.0fms", fix * 1000)
            }
            print(press)
        }
        if health.scrolls > 0 || health.clicksPosted > 0 {
            var pointer = pad("  pointer", 10)
            if let precise = health.scrollPreciseShare {
                pointer += pad(String(format: "scroll %.0f%% trackpad", precise * 100), 20)
            }
            if let flick = health.scrollMomentumShare {
                pointer += pad(String(format: "%.0f%% flick", flick * 100), 12)
            }
            if health.clicksPosted > 0 {
                pointer += "posted clicks \(health.clicksPosted)"
            }
            print(pointer)
        }
        if let windows = WindowSummary.report(events: events, days: 28) {
            var line = pad("  windows", 10)
            line += pad("\(windows.valid) valid of \(windows.windows)", 20)
            if let sd = windows.holdSDMedian {
                line += pad(String(format: "hold sd %.0fms", sd * 1000), 15)
            }
            if let spread = windows.holdSDSpread {
                line += pad(String(format: "spread %.0fms", spread * 1000), 14)
            }
            if let fluct = windows.fluctSDMedian {
                line += pad(String(format: "fluct %.2f", fluct), 12)
            }
            if let share = windows.overlapShare {
                line += pad(String(format: "rollover %.0f%%", share * 100), 14)
            }
            if let asymmetry = windows.asymmetryMedian {
                line += String(format: "L-R %+.0fms", asymmetry * 1000)
            }
            print(line)
        }
        if let voice = VoiceStats.summary(events: events, days: 28) {
            var line = pad("  voice", 10)
            line += pad("\(voice.drafts) draft\(voice.drafts == 1 ? "" : "s")", 20)
            if let f0 = voice.f0 {
                line += pad(String(format: "pitch %.0fHz", f0), 15)
            }
            if let jitter = voice.jitter {
                line += pad(String(format: "jitter %.1f%%", jitter * 100), 14)
            }
            if let shimmer = voice.shimmer {
                line += pad(String(format: "shimmer %.1f%%", shimmer * 100), 15)
            }
            if let hnr = voice.hnr {
                line += pad(String(format: "hnr %.0fdB", hnr), 10)
            }
            if let rate = voice.rate {
                line += String(format: "%.1f words/s", rate)
            }
            print(line)
        }
        var quality = pad("  quality", 10)
        if let coverage = health.coverage {
            quality += pad(String(format: "holds %.0f%% of keys", coverage * 100), 20)
        }
        if let late = health.jitterMean {
            quality += pad(String(format: "tap late %.1fms", late * 1000), 16)
        }
        if health.tapResets > 0 {
            quality += pad("resets \(health.tapResets)", 11)
        }
        if !health.keyboards.isEmpty {
            quality += "keyboard\(health.keyboards.count == 1 ? "" : "s") \(health.keyboards.count)"
        }
        print(quality)
        if let share = health.pauseShare, health.pauseN > 0 {
            var pauses = pad("  pauses", 10)
            pauses += pad(String(format: "%.0f%% of gaps", share * 100), 16)
            if let mean = health.pauseMean {
                pauses += pad(String(format: "mean %.1fs", mean), 14)
            }
            if let p90 = health.interKeyHistogram.quantile(0.9) {
                pauses += String(format: "90th gap %.0fms", p90 * 1000)
            }
            print(pauses)
        }
        if let bouts = Vigilance.report(events: events, days: 28), bouts.bouts > 0 {
            var line = pad("  bouts", 10)
            line += pad("\(bouts.bouts) in \(health.days) days", 18)
            if let mean = bouts.meanBoutMinutes {
                line += pad(String(format: "mean %.0fm", mean), 12)
            }
            if let longest = bouts.longestBoutMinutes {
                line += String(format: "longest %.0fm", longest)
            }
            print(line)
            let drifts: [(String, Vigilance.Drift, (Double) -> String)] = [
                ("corrections", bouts.correctionRate, { String(format: "%+.1f%%/h", $0 * 100) }),
                ("pauses", bouts.pauseShare, { String(format: "%+.1f%%/h", $0 * 100) }),
                ("hold", bouts.holdTime, { String(format: "%+.0fms/h", $0 * 1000) }),
            ]
            let shown = drifts.compactMap { name, drift, format -> String? in
                guard let slope = drift.perHour, drift.fitted >= 4 else { return nil }
                let reading = drift.isDistinguishable ? format(slope) : "flat"
                return "\(name) \(reading)"
            }
            if !shown.isEmpty {
                print(pad("  drift", 10) + shown.joined(separator: "   ")
                    + "   (across a bout, fitted within bouts)")
            }
        }
        if let cycle = Circadian.profile(events: events, days: 28), cycle.days >= 2 {
            if let stability = cycle.interdailyStability,
               let fragmentation = cycle.intradailyVariability
            {
                var line = pad("  cycle", 10)
                line += pad(String(format: "day-to-day %.2f", stability), 18)
                line += pad(String(format: "broken up %.2f", fragmentation), 18)
                if let amplitude = cycle.relativeAmplitude {
                    line += String(format: "amplitude %.2f", amplitude)
                }
                print(line)
            }
            var clock = pad("  clock", 10)
            if let onset = cycle.onsetHour {
                clock += pad("up \(clockTime(onset))", 12)
            }
            if let offset = cycle.offsetHour {
                clock += pad("down \(clockTime(offset))", 14)
            }
            if let mid = cycle.midpointHour {
                clock += pad("centre \(clockTime(mid))", 16)
            }
            if let jetlag = cycle.socialJetlagHours {
                clock += String(format: "weekend shift %.1fh", jetlag)
            }
            if clock.trimmingCharacters(in: .whitespaces) != "clock" {
                print(clock)
            }
        }
        if let clicks = Health.clicks(events: events, days: 28), clicks.clicks > 0 {
            var line = pad("  clicks", 10)
            line += pad(String(format: "%.0f/day", Double(clicks.clicks) / Double(max(1, clicks.days))), 10)
            if let fromKeys = clicks.fromKeysShare {
                line += pad(String(format: "%d%% from the keys", Int(fromKeys * 100)), 18)
            } else if let trips = clicks.tripShare {
                line += pad(String(format: "%d%% hand trips", Int(trips * 100)), 18)
            }
            line += clicks.ranked.prefix(3).map { app, record in
                let share = record.clicks * 100 / max(1, clicks.clicks)
                let roles = record.roles.sorted { $0.value > $1.value || ($0.value == $1.value && $0.key < $1.key) }
                    .prefix(2)
                    .map { "\($0.key) \($0.value * 100 / max(1, record.clicks))" }
                    .joined(separator: " · ")
                return "\(app) \(share)%" + (roles.isEmpty ? "" : " (\(roles))")
            }.joined(separator: "  ")
            print(line)
            let pointer = clicks.pointer
            if let point = pointer.pointMean, let travel = pointer.travelMean,
               let settle = pointer.settleMean
            {
                var reach = pad("  reach", 10)
                reach += pad(String(format: "point %.2fs", point), 13)
                reach += pad(String(format: "travel %.2f · settle %.2f", travel, settle), 28)
                if let homing = pointer.homingMean {
                    reach += pad(String(format: "homing %.2fs", homing), 14)
                }
                if let press = pointer.pressMean {
                    reach += pad(String(format: "press %.2fs", press), 13)
                }
                if let back = pointer.returnMean {
                    reach += pad(String(format: "return %.2fs", back), 14)
                }
                if let path = pointer.pathMean, let straight = pointer.efficiency {
                    reach += String(format: "%.0fpt a reach · %d%% straight", path, Int(straight * 100))
                }
                print(reach)
                if pointer.dragN > 0 || pointer.stationary > 0 {
                    var rest = pad("", 10)
                    let days = Double(max(1, clicks.days))
                    if pointer.dragN > 0, let drag = pointer.dragMean {
                        rest += pad(String(format: "drags %.0f/day · %.2fs", Double(pointer.dragN) / days, drag), 26)
                    }
                    if pointer.stationary > 0 {
                        rest += String(format: "%d%% of presses in place", pointer.stationary * 100 / max(1, clicks.clicks))
                    }
                    print(rest)
                }
            }
            if clicks.scrolls > 0 {
                let days = Double(max(1, clicks.days))
                var wheel = pad("  wheel", 10)
                wheel += pad(String(format: "%.0f bursts/day", Double(clicks.scrolls) / days), 16)
                if clicks.scrollSeconds > 0 {
                    wheel += pad(String(format: "%.1fm/day", clicks.scrollSeconds / 60 / days), 12)
                    wheel += clicks.scrollRanked.prefix(3).map { app, seconds in
                        "\(app) \(Int(seconds * 100 / max(1, clicks.scrollSeconds)))%"
                    }.joined(separator: "  ")
                }
                print(wheel)
            }
        }
        print("")
    }

    let overheadHealth = Health.summary(events: events, days: 28)
    let overheadClicks = Health.clicks(events: events, days: 28)
    let overheadLatency = LatencyModel.fit(
        samples: LatencyModel.samples(from: context.events),
    )
    let overhead = Overhead.compute(events: events, latency: overheadLatency,
                                    health: overheadHealth, clicks: overheadClicks)
    if !overhead.channels.isEmpty {
        func daily(_ secondsPerDay: Double) -> String {
            secondsPerDay >= 120
                ? String(format: "%.1fm/day", secondsPerDay / 60)
                : String(format: "%.0fs/day", secondsPerDay)
        }
        print("overhead · actual ÷ computed floor · 1.0 has nothing left to give")
        for channel in overhead.channels {
            var line = pad("  " + channel.name, 14)
            line += pad(String(format: "%.0f/day", channel.actsPerDay), 10)
            line += pad(daily(channel.actualSecondsPerDay), 12)
            line += pad("floor " + daily(channel.floorSecondsPerDay), 18)
            if let ratio = channel.ratio {
                line += pad(String(format: "%.1f×", ratio), 8)
            }
            line += channel.measured ? "measured" : "priced from counts"
            print(line)
        }
        if let overheadClicks {
            let pool = Overhead.pointingBacklog(clicks: overheadClicks)
            if !pool.isEmpty {
                print("  pointing pool · ranked by cost · what the keyboard could learn next")
                for entry in pool {
                    print(pad("    \(entry.app) · \(entry.role)", 34)
                        + pad(String(format: "%.0f/day", entry.clicksPerDay), 10)
                        + "≈" + daily(entry.secondsPerDay))
                }
            }
        }
        print("")
    }

    func perDay(_ secondsPerDay: Double) -> String {
        secondsPerDay >= 120
            ? String(format: "%.1fm/day", secondsPerDay / 60)
            : String(format: "%.0fs/day", secondsPerDay)
    }
    let leaks = Abandonment.compute(events: events, days: 28)
    if !leaks.surfaces.isEmpty {
        print(String(format: "abandonment · opened and left · %@ with nothing to show",
                     perDay(leaks.wastedSecondsPerDay)))
        for surface in leaks.surfaces {
            var line = pad("  " + surface.name, 14)
            line += pad("\(surface.abandoned) of \(surface.opened)", 14)
            if let rate = surface.rate {
                line += pad(String(format: "%d%% left", Int(rate * 100)), 12)
            }
            if surface.timed, surface.secondsWasted > 0 {
                line += "≈" + perDay(surface.secondsWasted / Double(max(1, leaks.days)))
            } else if !surface.timed {
                line += "untimed"
            }
            print(line)
        }
        print("")
    }

    let warmups = events.filter { $0.kind == .latency }
    if !warmups.isEmpty {
        var bySurface: [String: [Double]] = [:]
        for event in warmups {
            guard let surface = event.verb, let s = event.seconds else { continue }
            bySurface[surface, default: []].append(s)
        }
        let line = bySurface.sorted { $0.key < $1.key }.compactMap { surface, samples -> String? in
            let sorted = samples.sorted()
            guard !sorted.isEmpty else { return nil }
            return String(format: "%@ %.2fs median (n=%d)", surface,
                          sorted[sorted.count / 2], sorted.count)
        }.joined(separator: " · ")
        if !line.isEmpty {
            print("latency")
            print("  " + line)
            print("")
        }
    }

    let recommendations = Advisor.recommend(context)
    if !o.ledger.isEmpty || !recommendations.isEmpty {
        print("coach")
        for entry in o.ledger.sorted(by: { $0.lastOfferedWeek > $1.lastOfferedWeek })
            .prefix(10)
        {
            var line = pad("  \(entry.kind) \(entry.target)", 34) + pad(entry.status.word, 10)
            line += pad("\(entry.offers) offer\(entry.offers == 1 ? "" : "s")", 10)
            let ignores = entry.ignores ?? 0
            line += pad(ignores > 0 ? "\(ignores) stood out" : "", 13)
            if entry.adoptedWeek != nil, entry.status != .accepted {
                line += "adopted by hand"
            } else if entry.predictedSecondsPerWeek > 0 {
                line += String(format: "≈%.0fs/week promised", entry.predictedSecondsPerWeek)
            }
            print(line)
        }
        func relative(_ interval: TimeInterval) -> String {
            if interval < 3600 {
                return "\(max(1, Int(interval / 60)))m"
            }
            if interval < 86400 {
                return "\(Int(interval / 3600))h"
            }
            return "\(Int(interval / 86400))d"
        }
        var pacing: [String] = []
        if let spoke = o.ledger.map(\.lastOfferedAt).filter({ $0 != .distantPast }).max() {
            pacing.append("last spoke \(relative(Moment.now.date.timeIntervalSince(spoke))) ago")
        } else {
            pacing.append("has not spoken yet")
        }
        if let standing = Coach.standingOffer(observations: o,
                                              recommendations: recommendations,
                                              now: Moment.now.date)
        {
            pacing.append("standing: \(Coach.chip(for: standing, observations: o).headline)")
            let wait = Coach.showingWait(observations: o, rec: standing, now: Moment.now.date)
            pacing.append(wait > 0 ? "may show in \(relative(wait)) at the earliest"
                : "free to show at the next quiet boundary")
        } else if Coach.slotBusy(observations: o, now: Moment.now.date) {
            pacing.append("nothing standing · a habit is still being learned")
        } else {
            pacing.append("nothing standing · no finding has cleared the gates")
        }
        print("  " + pacing.joined(separator: " · "))
        print("")
    }

    if recommendations.isEmpty {
        print("nothing worth saying yet. Silence is the honest answer until the numbers are in.")
    } else {
        print("worth looking at")
        for rec in recommendations.prefix(12) {
            var line = "  " + rec.detail
            if rec.secondsPerWeek > 0 {
                line += String(format: "  (≈%.0fs/week, p %.2f)", rec.secondsPerWeek,
                               rec.probability)
            }
            print(line)
        }
    }
    print("")
    print(ObservationStore.defaultFile.path)
    exit(0)
}

func runObservationsEngine(_ context: Advisor.Context) -> Never {
    let o = context.observations
    print("engine · \(context.events.count) events in the ring")
    print("")

    func pad(_ text: String, _ width: Int) -> String {
        text.count >= width ? text : text + String(repeating: " ", count: width - text.count)
    }

    if let latency = LatencyModel.fit(samples: LatencyModel.samples(from: context.events)) {
        print("latency model (log-seconds)")
        let names = ["intercept", "trigger", "same hand", "same finger", "row distance"]
        for (name, beta) in zip(names, latency.coefficients) {
            print("  " + pad(name, 14) + String(format: "%+.3f", beta))
        }
        print(String(format: "  residual sd    %.3f on %d samples", latency.residualSD,
                     latency.samples))
        print("  fluency residuals (shrunk; + is slower than the chain explains)")
        for (address, entry) in latency.fluency.sorted(by: { $0.value.residual > $1.value.residual }) {
            print("    " + pad(address, 10)
                + String(format: "%+.3f  (n=%d)", entry.residual, entry.n))
        }
        print("")
    } else {
        print("latency model: not enough samples yet")
        print("")
    }

    if let curve = LearningCurve.fit(observations: o) {
        print(String(format: "learning curves · pooled α %.2f · typical bill %.0fs",
                     curve.alpha, curve.typicalLearningCost()))
        for (address, fit) in curve.fits.sorted(by: { $0.key < $1.key }) {
            print("  " + pad(address, 10)
                + String(format: "asymptote %.2fs · remaining %.0fs · n=%d",
                         exp(fit.asymptote), fit.remainingSeconds(alpha: curve.alpha), fit.n))
        }
        print("")
    }

    if let mixture = RecallMixture.fit(observations: o) {
        print(String(format: "recall mixture · fast %.2fs±%.2f · slow %.2fs±%.2f · %d%% recall",
                     exp(mixture.fastMean), mixture.fastSD, exp(mixture.slowMean),
                     mixture.slowSD, Int(mixture.weight * 100)))
        for (address, pi) in mixture.ownership.sorted(by: { $0.value > $1.value }) {
            print("  " + pad(address, 10) + "owned \(Int(pi * 100))%")
        }
        print("")
    }

    let now = Moment.now.date
    let demands = o.apps.keys.compactMap { app -> (String, Demand)? in
        let counts = Demand.weeklyCounts(app: app, events: context.events, now: now)
        guard let demand = Demand.fit(weeklyCounts: counts) else { return nil }
        return (app, demand)
    }.sorted { $0.1.perWeek > $1.1.perWeek }
    if !demands.isEmpty {
        print("demand (reaches/week, fano > 2 is a project not a habit)")
        for (app, demand) in demands.prefix(12) {
            print("  " + pad(app, 24)
                + String(format: "%.1f ± %.1f · fano %.1f · %d weeks",
                         demand.perWeek, demand.se, demand.fano, demand.weeks))
        }
        print("")
    }

    let stationary = Transitions.stationary(o.transitions)
        .sorted { $0.value > $1.value }.prefix(8)
    if !stationary.isEmpty {
        print("attention at equilibrium")
        for (app, share) in stationary {
            print("  " + pad(app, 24) + "\(Int(share * 100))%")
        }
        print("")
    }
    let clusters = Transitions.clusters(o.transitions)
    if !clusters.isEmpty {
        print("working sets")
        for cluster in clusters.prefix(4) {
            print(String(format: "  %@  (weight %.0f)",
                         cluster.apps.joined(separator: " + "), cluster.weight))
        }
        print("")
    }

    let tuneBegan = ContinuousClock.now
    let tuning = NextApp.tune(events: context.events)
    let tuneSeconds = tuneBegan.secondsElapsed
    let scoreBegan = ContinuousClock.now
    let nextApp = NextApp.evaluate(events: context.events, tuning: tuning)
    let scoreSeconds = scoreBegan.secondsElapsed
    if let switches = nextApp.first?.switches {
        print("next app (hit rate of the top 1 · 2 · 3 predictions, over \(switches) switches)")
        for score in nextApp {
            print("  " + pad(score.strategy.rawValue, 10)
                + score.hits.map { String(format: "%3.0f%%", $0 * 100) }.joined(separator: "  "))
        }
        print(String(format: "  tuned: chain weight %.1f · recency decay %.2f · %@ · tuned in %.2fs, scored in %.2fs",
                     tuning.weight, tuning.decay,
                     tuning.secondOrder ? "second order" : "first order",
                     tuneSeconds, scoreSeconds))
        print("  warmer uses \(NextApp.best(nextApp).rawValue)")
        print("")
    }

    let scores = Shadow.evaluate(events: context.events)
    if !scores.isEmpty {
        print("shadow scores (mean log-density, one step ahead; higher is better)")
        for score in scores {
            print("  " + pad(score.model, 10)
                + String(format: "%+.3f over %d predictions", score.meanLogScore,
                         score.predictions))
        }
        let earned = Shadow.geometryEarnedInfluence(scores)
        print("  geometry model \(earned ? "has earned" : "has not yet earned") influence")
        print("")
    }

    let recommendations = Advisor.recommend(context)
    print("recommendations (post-gate: P(net benefit) ≥ 0.9, BH q=0.1)")
    if recommendations.isEmpty {
        print("  none survive the gates yet")
    }
    for rec in recommendations {
        print(String(format: "  [%@] %@", rec.kind.rawValue, rec.detail))
        print(String(format: "        ≈%.0fs/week · p %.2f", rec.secondsPerWeek,
                     rec.probability))
        for line in rec.evidence {
            print("        · " + line)
        }
    }
    print("")
    exit(0)
}
