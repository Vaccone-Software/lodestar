import AppKit
import CoreGraphics
import LodestarConfig
import LodestarCore
import LodestarEngine
import LodestarRecords
import LodestarShell
import LodestarWindows
import Stoic
import StoicTime

package final class Actions {
    static func spoken(_ names: [String]) -> String {
        switch names.count {
        case 0: ""
        case 1: names[0]
        default: names.dropLast().joined(separator: ", ") + " and " + names[names.count - 1]
        }
    }

    private let model: WindowModel
    private let parking: ParkingLot
    private let layout: LayoutController
    private let appIndex: AppIndex
    private let store: StateStore
    package var observations: ObservationStore?
    package var coachBoundary: ((String?) -> Void)?
    package var coachWebOpen: ((String?) -> Void)?
    package var walkPick: (() -> Void)?
    private let hud: HUD
    package var roads: RoadTracker?
    package var prewarmer: Prewarmer?

    private var intents = IntentQueue()
    private var placing = false
    private var sessionClaimed: Set<CGWindowID> = []
    private var pendingLinks: [String: AnyClock.Instant] = [:]

    package init(model: WindowModel, parking: ParkingLot, layout: LayoutController,
                 appIndex: AppIndex, store: StateStore, hud: HUD)
    {
        self.model = model
        self.parking = parking
        self.layout = layout
        self.appIndex = appIndex
        self.store = store
        self.hud = hud
    }

    package var holdsParked = true

    package func attach() {
        model.onFocus = { [weak self] id in
            guard let self else { return }
            var unparked = false
            if parking.isParked(id), let window = model.windows[id],
               window.isAlive,
               parking.unpark(window)
            {
                store.setParked(parking.snapshot())
                Log.info("unpark", ["window": id, "via": "external focus"])
                unparked = true
            }
            let returned = lastFocusRecorded == id && !unparked
            lastFocusRecorded = id
            if let window = model.windows[id] {
                let now = Moment.now.date
                if !returned {
                    observations?.focused(app: window.appName,
                                          road: roads?.road(at: now),
                                          pulled: unparked || (roads?.pulled(at: now) ?? false))
                }
                AXWarmer.warmAside(window.pid)
                prewarmer?.focused(app: window.appName)
            }
        }
        model.onCreated = { [weak self] id in self?.windowAppeared(id) }
        model.onTitleChanged = { [weak self] id in self?.windowAppeared(id) }
        model.onDestroyed = { [weak self] id in
            guard let self else { return }
            layout.remove(id)
            parking.forget(id)
            saveParked()
        }
        layout.onChange = { [weak self] in
            self?.saveParked()
        }
        if holdsParked {
            parking.adopt(store.parkedSpots)
        }
    }

    package func saveParked() {
        guard holdsParked else { return }
        store.setParked(parking.snapshot())
    }

    private var chordAt: AnyClock.Instant?
    private var lastFocusRecorded: CGWindowID?
    private var chordSummons: Int?

    package func summon(_ target: GraphTarget, beside: Bool, via route: Observations.Route = .graph,
                        phrase: LodePhase.Phrase? = nil)
    {
        roads?.summoned(via: route)
        observations?.reached(target.label, via: route)
        coachBoundary?(target.label.lowercased())
        switch target {
        case let .app(name):
            summonApp(named: name, beside: beside, phrase: phrase)
        case let .browserProfile(profile):
            summonBrowser(profile, beside: beside, phrase: phrase)
        }
    }

    package func openWeb(url: String, profile: BrowserProfile, beside: Bool,
                         row: String? = nil)
    {
        Log.info("open-web", ["browser": profile.browser.rawValue,
                              "profile": profile.display, "beside": beside])
        let host = row == "search" ? nil : WebRouting.host(of: url)
        observations?.webOpened(host: host,
                                profile: "\(profile.browser.rawValue):\(profile.display)",
                                source: "typed", row: row)
        coachWebOpen?(host)
        BrowserProfiles.openURL(url, in: profile) { [weak self] opened in
            guard let self else { return }
            guard opened else {
                flashOpenFailed(profile)
                return
            }
            if let window = BrowserProfiles.window(for: profile, in: model) {
                place(window, beside: beside)
                return
            }
            awaitWindow(of: profile, beside: beside)
        }
    }

    package func openWeb(url: String, app bundleID: String, name: String, beside: Bool, row: String? = nil) {
        Log.info("open-web", ["app": bundleID, "beside": beside])
        let host = row == "search" ? nil : WebRouting.host(of: url)
        observations?.webOpened(host: host, profile: nil, source: "typed", row: row)
        coachWebOpen?(host)
        guard let link = URL(string: url),
              let application = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
        else {
            hud.flash("✕ \(name) is not on this Mac")
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        SystemEvents.open([link], withApplicationAt: application, configuration: configuration) { [weak self] _, error in
            DispatchQueue.main.async {
                guard let self else { return }
                if let error {
                    let failure = error as NSError
                    Log.error("open-web", ["app": bundleID, "failed": "\(failure.domain) \(failure.code)"])
                    self.hud.flash("✕ \(name) did not open that link")
                    return
                }
                let windows = self.model.aliveWindows(bundleID: bundleID)
                if let focused = self.model.focusedWindow, windows.contains(where: { $0.id == focused.id }) {
                    self.place(focused, beside: beside)
                } else if let window = WindowModel.mostCurrent(windows) {
                    self.place(window, beside: beside)
                } else {
                    self.beginOpening(name, icon: NSWorkspace.shared.icon(forFile: application.path), seconds: 12)
                    self.expect(seconds: 12, matches: { $0.bundleID == bundleID }, action: { [weak self] window in
                        self?.place(window, beside: beside)
                    })
                }
            }
        }
    }

    private func awaitWindow(of profile: BrowserProfile, beside: Bool, phrase: LodePhase.Phrase? = nil) {
        beginOpening("\(profile.browser.label) · \(profile.display)",
                     icon: icon(forAppNamed: profile.browser.appName), seconds: 12)
        expect(seconds: 12, matches: { window in
            BrowserProfiles.matches(window, profile)
        }, action: { [weak self] window in
            self?.place(window, beside: beside, phrase: phrase)
        })
    }

    private func flashOpenFailed(_ profile: BrowserProfile) {
        if BrowserProfiles.locator(for: profile) == nil {
            hud.flash("✕ No profile named \(profile.display) in \(profile.browser.label)")
        } else {
            hud.flash("✕ \(profile.browser.label) did not open \(profile.display)")
        }
    }

    package func linkArrived(_ target: GraphTarget) {
        if let window = linkWindow(for: target) {
            settleLink(target, window: window)
            return
        }
        let key = target.label
        let now = Ambient.current.clock.now
        pendingLinks = pendingLinks.filter { $0.value > now }
        if pendingLinks[key] != nil {
            return
        }
        pendingLinks[key] = now.advanced(by: .seconds(Self.linkIntentSeconds))
        expect(seconds: Self.linkIntentSeconds,
               matches: { window in Self.window(window, matches: target) },
               action: { [weak self] window in
                   self?.pendingLinks[key] = nil
                   self?.settleLink(target, window: window)
               })
    }

    private static let linkIntentSeconds: TimeInterval = 12

    package var onLinkHeld: ((GraphTarget) -> Void)?

    package var onOpening: ((_ name: String, _ icon: NSImage?) -> Void)?
    package var onOpened: (() -> Void)?
    static let openingPatience: TimeInterval = 0.33
    private var openingWork: Task<Void, Never>?
    private var openingExpiry: Task<Void, Never>?

    private func beginOpening(_ name: String, icon: NSImage?, seconds: TimeInterval) {
        endOpening()
        openingWork = onMain(after: .seconds(Self.openingPatience)) { [weak self] in
            self?.openingWork = nil
            self?.onOpening?(name, icon)
        }
        openingExpiry = onMain(after: .seconds(seconds)) { [weak self] in self?.endOpening() }
    }

    private func endOpening() {
        let wasShown = openingWork == nil && openingExpiry != nil
        openingWork?.cancel(); openingWork = nil
        openingExpiry?.cancel(); openingExpiry = nil
        if wasShown {
            onOpened?()
        }
    }

    package var onLinkSpent: (() -> Void)?

    private func settleLink(_ target: GraphTarget, window: WindowModel.Window) {
        guard let active = layout.activeDisplay() else { return }
        let home = window.isMinimized ? nil : layout.display(of: window.id)
        let tiled = layout.members(on: active.id).count
        let arrival = ClickArrivalRule.decide(browserHome: home,
                                              activeDisplay: active.id,
                                              membersOnActiveDisplay: tiled)
        Log.info("link-arrival", ["target": target.label, "did": "\(arrival)",
                                  "tiled": tiled])
        switch arrival {
        case .place:
            place(window, beside: false)
        case .chip:
            onLinkHeld?(target)
        case .nothing:
            onLinkSpent?()
        }
    }

    private func linkWindow(for target: GraphTarget) -> WindowModel.Window? {
        switch target {
        case let .browserProfile(profile):
            BrowserProfiles.window(for: profile, in: model)
        case let .app(name):
            bestAliveWindow(bundleID: appIndex.entry(named: name)?.bundleID,
                            appName: name)
        }
    }

    private static func window(_ window: WindowModel.Window,
                               matches target: GraphTarget) -> Bool
    {
        switch target {
        case let .browserProfile(profile):
            BrowserProfiles.matches(window, profile)
        case let .app(name):
            window.appName.lowercased() == name.lowercased()
        }
    }

    package var revealLodestar: (() -> Void)?

    func pick(_ entry: AppIndex.Entry, beside: Bool,
              cost: Observations.LauncherCost? = nil)
    {
        if entry.bundleID == Lodestar.bundleID
            || entry.name.lowercased() == "lodestar"
        {
            revealLodestar?()
            return
        }
        roads?.summoned(via: .searcher)
        observations?.reached(entry.name, via: .searcher, cost: cost)
        coachBoundary?(entry.name.lowercased())
        walkPick?()
        if let window = bestAliveWindow(bundleID: entry.bundleID, appName: entry.name) {
            place(window, beside: beside)
            return
        }
        launch(entry, beside: beside)
    }

    private func summonApp(named name: String, beside: Bool, phrase: LodePhase.Phrase?) {
        let entry = appIndex.entry(named: name)
        let began = ContinuousClock.now
        let candidates = aliveCandidates(bundleID: entry?.bundleID, appName: entry?.name ?? name)
        Log.info("summon", [
            "target": name, "resolved": entry?.name ?? "none",
            "candidates": candidates.map(\.id),
            "ms": Int(began.secondsElapsed * 1000),
        ])
        if name.lowercased() == "lodestar" || entry?.bundleID == Lodestar.bundleID {
            revealLodestar?()
            return
        }
        if let window = bestAliveWindow(among: candidates) {
            place(window, beside: beside, phrase: phrase)
            return
        }
        guard let entry else {
            hud.flash("✕ No app is named \(name)")
            return
        }
        launch(entry, beside: beside, phrase: phrase)
    }

    private func summonBrowser(_ profile: BrowserProfile, beside: Bool, phrase: LodePhase.Phrase?) {
        if let window = BrowserProfiles.window(for: profile, in: model) {
            place(window, beside: beside, phrase: phrase)
            return
        }
        guard !model.aliveWindows(bundleID: profile.browser.bundleID).isEmpty else {
            openBrowserWindow(profile, beside: beside, phrase: phrase)
            return
        }
        model.refreshWindows(bundleID: profile.browser.bundleID) { [weak self] in
            guard let self else { return }
            if let window = BrowserProfiles.window(for: profile, in: model) {
                Log.info("summon", ["target": "\(profile.browser.rawValue):\(profile.display)", "found": "after-refresh"])
                place(window, beside: beside, phrase: phrase)
            } else {
                openBrowserWindow(profile, beside: beside, phrase: phrase)
            }
        }
    }

    private func openBrowserWindow(_ profile: BrowserProfile, beside: Bool, phrase: LodePhase.Phrase?) {
        Log.info("summon", ["target": "\(profile.browser.rawValue):\(profile.display)", "found": "none", "opening": true])
        BrowserProfiles.openWindow(profile) { [weak self] opened in
            guard let self else { return }
            guard opened else {
                flashOpenFailed(profile)
                return
            }
            if let window = BrowserProfiles.window(for: profile, in: model) {
                place(window, beside: beside, phrase: phrase)
                return
            }
            awaitWindow(of: profile, beside: beside, phrase: phrase)
        }
    }

    private func launch(_ entry: AppIndex.Entry, beside: Bool, phrase: LodePhase.Phrase? = nil) {
        let appIcon = NSWorkspace.shared.icon(forFile: entry.url.path)
        beginOpening(entry.name, icon: appIcon, seconds: 12)
        let bundleID = entry.bundleID
        let name = entry.name
        expect(seconds: 12, matches: { window in
            (bundleID != nil && window.bundleID == bundleID)
                || window.appName.lowercased() == name.lowercased()
        }, action: { [weak self] window in
            self?.place(window, beside: beside, phrase: phrase)
        })
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        SystemEvents.openApplication(at: entry.url, configuration: configuration) { _, error in
            if let error {
                DispatchQueue.main.async { Log.error("launch \(name): \(error)") }
            }
        }
    }

    package func maximizeFocused(beside: Bool) {
        guard let window = model.focusedWindowNow() else {
            hud.flash("✕ No window in front to fill the screen")
            return
        }
        Log.info("maximize", ["window": window.id, "app": window.appName, "beside": beside])
        place(window, beside: beside)
    }

    func summonWindow(_ id: CGWindowID, beside: Bool) {
        roads?.summoned(via: .chooser)
        guard let window = model.window(id), model.verify(id) else {
            hud.flash("✕ That window has closed")
            return
        }
        place(window, beside: beside)
    }

    package func indexBadgeItems() -> [(index: Int, frame: CGRect)] {
        guard let active = layout.activeDisplay() else { return [] }
        let ordered = layout.orderedByPosition(on: active.id)
        guard ordered.count > 1 else { return [] }
        return ordered.enumerated().compactMap { offset, id in
            guard let window = model.window(id), window.isAlive else { return nil }
            return (offset + 1, window.frame)
        }
    }

    package func graphCheatRows(_ node: GraphNode, prefix: [String] = []) -> [GuideRow] {
        var rows: [GuideRow] = []
        for letter in node.children.keys.sorted() {
            let child = node.children[letter]!
            let path = prefix + [letter]
            if let target = child.target, child.children.isEmpty {
                let rowIcon: NSImage? = switch target {
                case let .app(name): icon(forAppNamed: name)
                case let .browserProfile(profile): icon(forAppNamed: profile.browser.appName)
                }
                rows.append(GuideRow(keys: path, label: target.label, icon: rowIcon))
            } else {
                rows.append(contentsOf: graphCheatRows(child, prefix: path))
            }
        }
        return rows
    }

    package func undoLayout() {
        if let at = chordAt, at.duration(to: Ambient.current.clock.now) < .seconds(2) {
            Log.info("chord", ["undoneWithin": 2])
        }
        chordAt = nil
        chordSummons = nil
        if let display = layout.undo() {
            focusFirst(on: display)
            hud.flash("⟲ Undone")
        } else {
            hud.flash("✕ Nothing to undo")
        }
    }

    package func redoLayout() {
        if let display = layout.redo() {
            focusFirst(on: display)
            hud.flash("⟲ Redone")
        } else {
            hud.flash("✕ Nothing to redo")
        }
    }

    package func moveFocusedDisplay(direction: Int, beside: Bool) {
        guard let focused = model.focusedWindowNow() else {
            hud.flash("✕ No window in front")
            return
        }
        guard let home = Displays.display(containing: focused.frame),
              let destination = Displays.neighbor(of: home, direction: direction)
        else {
            hud.flash("✕ Only one display is attached")
            return
        }
        Log.info("move-display", ["window": focused.id, "from": home.id,
                                  "to": destination.id, "beside": beside])
        if beside {
            guard layout.add(focused.id, on: destination.id) else {
                hud.flash("✕ Nine windows already share that screen\n[[] or []] alone takes the place of one")
                return
            }
        } else {
            layout.replace(with: focused.id, on: destination.id)
        }
        raise(focused)
    }

    package func reorderFocused(toDigit digit: Int) {
        guard let focused = model.focusedWindow, model.verify(focused.id),
              let display = layout.display(of: focused.id)
        else {
            hud.flash("✕ Lodestar has not placed this window\n[lode][0] fills the screen with it, and gives it a place")
            return
        }
        guard layout.move(focused.id, toDigit: digit, on: display) else {
            hud.flash("✕ No place \(digit) on this screen\n[lode][⇧] and a letter puts an app beside")
            return
        }
        raise(focused)
    }

    private func focusFirst(on display: CGDirectDisplayID) {
        guard let first = layout.orderedByPosition(on: display).first,
              let window = model.window(first), window.isAlive else { return }
        raise(window)
    }

    package func indexJump(_ digit: Int) {
        guard let active = layout.activeDisplay(),
              let id = layout.windowID(atDigit: digit, on: active.id),
              let window = model.window(id), model.verify(id)
        else {
            hud.flash("✕ No window \(digit) on this screen\n[lode][⇧] and a letter puts an app beside")
            return
        }
        raise(window)
    }

    package func flipOrientation() {
        guard let active = layout.activeDisplay() else { return }
        layout.flipOrientation(on: active.id)
        hud.flash(layout.orientation(on: active.id) == .horizontal ? "↺ Side by side" : "↺ Stacked")
    }

    package func breathGuide(prefix: String) -> [GuideRow] {
        store.state.breaths
            .filter { $0.path.hasPrefix(prefix) && $0.path != prefix }
            .sorted { $0.path < $1.path }
            .map { record in
                let remaining = record.path.dropFirst(prefix.count).lowercased().map(String.init)
                let names = record.members.map(\.appName).joined(separator: " · ")
                let clipped = names.count > 48 ? String(names.prefix(48)) : names
                return GuideRow(keys: remaining, label: clipped)
            }
    }

    package func savedLayouts() -> [StarMap.Layout] {
        store.state.breaths.map { record in
            StarMap.Layout(path: record.path, apps: record.members.map(\.appName), latest: record.path == store.state.latestBreath)
        }
    }

    package func graphGuideRows(_ node: GraphNode) -> [GuideRow] {
        node.guideRows().map { key, label in
            let icon: NSImage? = if label.hasPrefix("→") {
                nil
            } else if let browser = Browser.allCases.first(where: { label.hasPrefix("\($0.label) (") }) {
                self.icon(forAppNamed: browser.appName)
            } else {
                self.icon(forAppNamed: label)
            }
            return GuideRow(key: key, label: label, icon: icon)
        }
    }

    package func icon(forAppNamed name: String) -> NSImage? {
        appIndex.icon(named: name)
    }

    package func focusedAppInfo() -> (pid: pid_t, name: String)? {
        guard let focused = model.focusedWindow else { return nil }
        return (focused.pid, focused.appName)
    }

    package func deleteBreathStep(_ letters: [String]) -> ChainStep {
        let path = letters.joined()
        if store.breath(at: path) != nil {
            OffTap.run { [weak self] in
                guard let self else { return }
                _ = store.deleteBreath(at: path)
                hud.flash("◎ Layout \(path) deleted")
            }
            return .done(flash: nil)
        }
        if store.isBreathPrefix(path) {
            return .continuing(hint: nil)
        }
        return .failed(flash: "✕ No layout on \(path)")
    }

    package func breathChain(_ letters: [String]) -> ChainStep {
        let path = letters.joined()
        if let record = store.breath(at: path) {
            OffTap.run { [weak self] in self?.restoreBreath(record) }
            return .done(flash: nil)
        }
        if store.isBreathPrefix(path) {
            return .continuing(hint: nil)
        }
        return .failed(flash: "✕ No layout on \(path) yet\nHold Shift and press \(letters.last ?? path) to save one")
    }

    static func breathPathRefusal(_ path: String) -> String? {
        path.isEmpty ? "✕ A layout needs a letter" : nil
    }

    package func bindBreath(_ letters: [String]) -> ChainStep {
        let path = letters.joined()
        if let refusal = Self.breathPathRefusal(path) {
            return .failed(flash: refusal)
        }
        if let shadowed = store.breathWouldShadow(path) {
            return .failed(flash: "✕ \(path) would hide layout \(shadowed)")
        }
        writeBreathOffTap(emptyFlash: "✕ No windows on screen to save",
                          record: { members, orientation in
                              BreathRecord(path: path, orientation: orientation,
                                           members: members)
                          },
                          done: { "◎ Layout \(path) saved with \($0) window\($0 == 1 ? "" : "s")" })
        return .done(flash: nil)
    }

    package func updateLatestBreath() -> ChainStep {
        guard let latest = store.state.latestBreath, store.breath(at: latest) != nil else {
            return .failed(flash: "✕ No layout to save over yet")
        }
        writeBreathOffTap(emptyFlash: "✕ No windows on screen to save",
                          record: { [weak self] members, orientation in
                              guard var record = self?.store.breath(at: latest) else { return nil }
                              record.members = members
                              record.orientation = orientation
                              return record
                          },
                          done: { "◎ Layout \(latest) updated with \($0) window\($0 == 1 ? "" : "s")" })
        return .done(flash: nil)
    }

    package func composeBreath(apps: [String], path: String) -> String? {
        guard store.breath(at: path) == nil else {
            return "layout \(path) is already saved"
        }
        if let shadowed = store.breathWouldShadow(path) {
            return "\(path) would hide layout \(shadowed)"
        }
        var windows: [WindowModel.Window] = []
        for name in apps {
            guard let window = bestAliveWindow(
                bundleID: appIndex.entry(named: name)?.bundleID, appName: name,
            ) else { return "open \(name) first, then accept" }
            windows.append(window)
        }
        guard let active = layout.activeDisplay() else { return "no display to arrange on" }
        Log.info("compose-breath", ["path": path, "apps": apps.count])
        OffTap.run { [weak self] in
            guard let self else { return }
            for window in windows {
                sessionClaimed.insert(window.id)
            }
            layout.replace(with: windows[0].id, on: active.id)
            for window in windows.dropFirst() {
                guard layout.add(window.id, on: active.id) else { return }
            }
            raise(windows[0])
            onMain(after: .milliseconds(800)) { [weak self] in
                guard let self, store.breath(at: path) == nil else { return }
                let members = currentBreathMembers()
                guard !members.isEmpty else { return }
                let orientation = layout.orientation(on: active.id)
                store.setBreath(BreathRecord(path: path,
                                             orientation: orientation.rawValue,
                                             members: members,
                                             orientations: breathOrientations()))
                hud.flash("◎ Layout \(path) saved with "
                    + Self.spoken(apps))
            }
        }
        return nil
    }

    private func writeBreathOffTap(emptyFlash: String,
                                   record: @escaping ([BreathMember], String) -> BreathRecord?,
                                   done: @escaping (Int) -> String)
    {
        OffTap.run { [weak self] in
            guard let self else { return }
            let members = currentBreathMembers()
            guard !members.isEmpty else {
                hud.flash(emptyFlash)
                return
            }
            let orientation = layout.activeDisplay()
                .map { self.layout.orientation(on: $0.id) } ?? .horizontal
            guard var built = record(members, orientation.rawValue) else { return }
            built.orientations = breathOrientations()
            store.setBreath(built)
            hud.flash(done(members.count))
        }
    }

    private func currentBreathMembers() -> [BreathMember] {
        model.sweepAgainstWindowServer()
        return layout.worldOrderedByPosition().compactMap { id in
            guard let w = model.window(id), w.isAlive else { return nil }
            return BreathMember(
                windowID: UInt32(id), bundleID: w.bundleID,
                appName: w.appName, title: w.title, frame: w.frame,
                display: layout.display(of: id).flatMap(layout.uuid(of:)),
            )
        }
    }

    private func breathOrientations() -> [String: String] {
        var orientations: [String: String] = [:]
        for display in Displays.ordered() where !layout.members(on: display.id).isEmpty {
            guard let uuid = layout.uuid(of: display.id) else { continue }
            orientations[uuid] = layout.orientation(on: display.id).rawValue
        }
        return orientations
    }

    private func orientation(of record: BreathRecord, on display: CGDirectDisplayID) -> Orientation {
        record.orientation(on: layout.uuid(of: display))
    }

    static func isSameApp(_ window: WindowModel.Window, _ member: BreathMember) -> Bool {
        if let ours = window.bundleID, let theirs = member.bundleID {
            return ours == theirs
        }
        return window.appName.lowercased() == member.appName.lowercased()
    }

    func restoreBreath(_ record: BreathRecord) {
        func isStanding(_ member: BreathMember) -> Bool {
            model.window(CGWindowID(member.windowID)).map { Self.isSameApp($0, member) && model.verify($0.id) } ?? false
        }
        let standing = Set(record.members.filter(isStanding).map { CGWindowID($0.windowID) })
        var resolvedPairs: [(member: BreathMember, id: CGWindowID)] = []
        var missing: [BreathMember] = []
        for member in record.members {
            let own = CGWindowID(member.windowID)
            if standing.contains(own), !resolvedPairs.contains(where: { $0.id == own }) {
                resolvedPairs.append((member, own))
                continue
            }
            let taken = standing.union(resolvedPairs.map(\.id))
            let candidates = aliveCandidates(bundleID: member.bundleID, appName: member.appName)
                .filter { !taken.contains($0.id) }
            if let best = bestTitleMatch(member.title, in: candidates) {
                store.rebindBreathMember(path: record.path, oldID: member.windowID,
                                         newID: UInt32(best.id), title: best.title)
                resolvedPairs.append((member, best.id))
            } else {
                missing.append(member)
            }
        }

        for (_, id) in resolvedPairs {
            sessionClaimed.insert(id)
        }
        if !resolvedPairs.isEmpty {
            observations?.breathRestored(path: record.path,
                                         apps: record.members.map(\.appName))
            let fallback = layout.activeDisplay()?.id ?? Displays.ordered().first?.id
            var groups: [CGDirectDisplayID: [CGWindowID]] = [:]
            for (member, id) in resolvedPairs {
                guard let display = layout.home(for: member) ?? fallback else { continue }
                groups[display, default: []].append(id)
            }
            layout.adoptGroups(groups, orientations: groups.keys.reduce(into: [:]) { orientations, display in
                orientations[display] = orientation(of: record, on: display)
            })
            let stack = resolvedPairs.reversed().compactMap { model.window($0.id)?.element }
            layout.onMoveLane {
                for element in stack {
                    AXWindow(element: element)?.raise()
                }
            }
            if let first = resolvedPairs.first, let w = model.window(first.id) {
                raise(w)
            }
        }
        store.touchLatestBreath(record.path)

        if !missing.isEmpty {
            let names = Self.spoken(missing.map(\.appName))
            hud.flash("◎ Layout \(record.path) is relaunching \(names)",
                      icon: missing.first.flatMap { icon(forAppNamed: $0.appName) })
            for (index, member) in missing.enumerated() {
                relaunchIntoBreath(member, record: record,
                                   raiseOnArrival: resolvedPairs.isEmpty && index == 0)
            }
        }
    }

    private func relaunchIntoBreath(_ member: BreathMember, record: BreathRecord,
                                    raiseOnArrival: Bool)
    {
        let path = record.path
        guard let entry = appIndex.entry(named: member.appName) else { return }
        expect(seconds: 15, matches: { [bundleID = member.bundleID, appName = member.appName] window in
            (bundleID != nil && window.bundleID == bundleID) || window.appName == appName
        }, action: { [weak self] window in
            guard let self else { return }
            sessionClaimed.insert(window.id)
            store.rebindBreathMember(path: path, oldID: member.windowID,
                                     newID: UInt32(window.id), title: window.title)
            let display = layout.home(for: member) ?? layout.activeDisplay()?.id
            if let display {
                if layout.members(on: display).isEmpty {
                    layout.setOrientation(orientation(of: record, on: display), on: display)
                }
                layout.add(window.id, on: display)
            }
            if raiseOnArrival {
                raise(window)
            }
        })
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        SystemEvents.openApplication(at: entry.url, configuration: configuration)
    }

    package func restoreAllParked() {
        var count = 0
        for (id, _) in parking.snapshot() {
            if let window = model.window(id), window.isAlive {
                if parking.unpark(window) {
                    count += 1
                }
            } else {
                parking.forget(id)
            }
        }
        parking.waitForWrites()
        store.setParked(parking.snapshot())
        hud.flash("⤺ Your windows are back")
    }

    private func windowAppeared(_ id: CGWindowID) {
        guard !placing else {
            DispatchQueue.main.async { [weak self] in self?.windowAppeared(id) }
            return
        }
        guard let window = model.window(id), window.isAlive else { return }
        if let action = intents.claim(window) {
            action(window)
        }
    }

    private func expect(seconds: TimeInterval,
                        matches: @escaping (WindowModel.Window) -> Bool,
                        action: @escaping (WindowModel.Window) -> Void)
    {
        intents.expect(.init(matches: { window in
            guard matches(window) else { return false }
            let subrole = window.subrole ?? AXWindow(element: window.element)?.subrole
            return Placement.isPlace(subrole: subrole)
        }, action: action, expires: Moment.now.date.addingTimeInterval(seconds)))
    }

    private func place(_ window: WindowModel.Window, beside: Bool, phrase: LodePhase.Phrase? = nil) {
        guard model.verify(window.id) else {
            hud.flash("✕ That window has closed")
            return
        }
        onLinkSpent?()
        endOpening()
        placing = true
        defer { placing = false }
        let began = ContinuousClock.now
        defer {
            Log.info("placed", ["window": window.id,
                                "ms": Int(began.secondsElapsed * 1000)])
        }
        store.touchUsage(window.bundleID)
        let hidden = NSRunningApplication(processIdentifier: window.pid)?.isHidden ?? false
        roads?.placed(pulled: window.isMinimized || parking.isParked(window.id) || hidden)
        parking.claim(window.id)
        if window.isMinimized {
            layout.onMoveLane { AXWindow(element: window.element)?.setMinimized(false) }
        }
        guard let active = layout.activeDisplay() else {
            raise(window)
            return
        }
        let action = Placement.decide(beside: beside,
                                      memberOfDisplay: layout.display(of: window.id),
                                      activeDisplay: active.id)
        Log.info("place", ["window": window.id, "app": window.appName,
                           "action": "\(action)", "display": active.id])
        let now = Ambient.current.clock.now
        let joining = phrase?.joins ?? false
        layout.beginPlacement(phrase: phrase)
        defer { layout.endPlacement() }
        if joining {
            chordAt = now
            chordSummons = 0
        } else if let since = chordSummons {
            if action == .replace {
                Log.info("chord", ["collapsedAfter": since])
                chordSummons = nil
            } else {
                chordSummons = since + 1
            }
        }
        sessionClaimed.insert(window.id)
        switch action {
        case .add:
            let beside = layout.members(on: active.id).compactMap { model.windows[$0]?.appName }
            guard layout.add(window.id, on: active.id) else {
                hud.flash("✕ Nine windows already share this screen\n[lode] and a letter alone fills the screen")
                return
            }
            observations?.composed(app: window.appName, beside: beside)
        case .replace:
            let others = layout.members(on: active.id).contains { $0 != window.id }
            layout.replace(with: window.id, on: active.id,
                           sweeping: sweepCandidates(on: active, summoning: window.id))
            if others, !store.openingsShown.contains(Self.fillNote) {
                store.setOpeningShown(Self.fillNote)
                hud.flash("↺ \(window.appName) fills the screen\n[lode][←] puts your windows back")
            }
        case .visit: break
        }
        raise(window)
    }

    static let fillNote = "fills-the-screen"

    package func placedApps() -> [String] {
        guard let active = layout.activeDisplay() else { return [] }
        return layout.orderedByPosition(on: active.id).compactMap { model.windows[$0]?.appName }
    }

    private func sweepCandidates(on active: Displays.DisplayInfo,
                                 summoning id: CGWindowID) -> [CGWindowID]
    {
        Sweep.windows(
            claimed: sessionClaimed, summoned: id,
            members: layout.allMembers,
            parked: Set(parking.snapshot().keys),
            display: active.bounds,
            among: model.windows.values.map {
                Sweep.Candidate(id: $0.id, frame: $0.frame,
                                isAlive: $0.isAlive, isMinimized: $0.isMinimized)
            },
        )
    }

    private func raise(_ window: WindowModel.Window) {
        layout.onMoveLane {
            let ax = AXWindow(element: window.element)
            ax?.makeMain()
            ax?.raise()
            let frame = ax?.frame ?? window.frame
            DispatchQueue.main.async {
                if let app = NSRunningApplication(processIdentifier: window.pid) {
                    SystemEvents.activate(app)
                }
                Self.follow(window.id, to: frame)
            }
        }
    }

    private static func follow(_ id: CGWindowID, to frame: CGRect) {
        guard let pointer = CGEvent(source: nil)?.location,
              let point = PointerFollow.destination(pointer: pointer, window: frame,
                                                    displays: Displays.allBounds()) else { return }
        Log.info("pointer-follow", ["window": id])
        SystemEvents.warp(point)
    }

    private func bestAliveWindow(bundleID: String?, appName: String) -> WindowModel.Window? {
        bestAliveWindow(among: aliveCandidates(bundleID: bundleID, appName: appName))
    }

    private func bestAliveWindow(among alive: [WindowModel.Window]) -> WindowModel.Window? {
        let candidates = Placement.places(among: alive)
        guard let anyone = candidates.first else { return nil }
        if candidates.count == 1 {
            return anyone
        }
        if let best = model.bestWindow(pid: anyone.pid),
           candidates.contains(where: { $0.id == best.id })
        {
            return best
        }
        return WindowModel.mostCurrent(candidates)
    }

    private func aliveCandidates(bundleID: String?, appName: String) -> [WindowModel.Window] {
        if let bundleID {
            let byBundle = model.aliveWindows(bundleID: bundleID)
            if !byBundle.isEmpty {
                return byBundle
            }
        }
        return model.aliveWindows(appNamed: appName)
    }

    private func bestTitleMatch(_ target: String, in candidates: [WindowModel.Window]) -> WindowModel.Window? {
        guard !candidates.isEmpty else { return nil }
        let scored = candidates.map { ($0, Fuzzy.titleAffinity(of: $0.title, against: target)) }
        guard let best = scored.map(\.1).max(), best > 0 else {
            return WindowModel.mostCurrent(candidates)
        }
        return WindowModel.mostCurrent(scored.filter { $0.1 == best }.map(\.0))
    }

    private func shortTitle(_ window: WindowModel.Window) -> String {
        let title = window.title.isEmpty ? window.appName : window.title
        return title.count > 34 ? String(title.prefix(33)) + "…" : title
    }
}
