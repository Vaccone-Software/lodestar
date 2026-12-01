import AppKit
import CoreGraphics
import LodestarCore
import Stoic
import StoicTime

/// Every verb in the system. One instance, main-thread only.
final class Actions {
    /// Names as a sentence lists them: "Slack", "Slack and Brave",
    /// "Slack, Brave and Zoom".
    static func spoken(_ names: [String]) -> String {
        switch names.count {
        case 0: return ""
        case 1: return names[0]
        default: return names.dropLast().joined(separator: ", ") + " and " + names[names.count - 1]
        }
    }

    private let model: WindowModel
    private let parking: ParkingLot
    private let layout: LayoutController
    private let appIndex: AppIndex
    private let store: StateStore
    /// Set by the app. Reaches are recorded here beside the frecency the
    /// searcher already keeps, so the two cannot drift apart.
    var observations: ObservationStore?
    /// A navigation just completed / a destination just opened — the
    /// coach's boundary moments, fed from the same seams that record them.
    var coachBoundary: ((String?) -> Void)?
    var coachWebOpen: ((String?) -> Void)?
    /// The walk's launcher step completes on a real pick, reported from the
    /// same seam that records one.
    var walkPick: (() -> Void)?
    private let hud: HUD
    /// Stamped before every summon, asked at every focus change: which
    /// road the change took.
    var roads: RoadTracker?
    /// Learns from every focus change and warms the apps likely next.
    var prewarmer: Prewarmer?

    private var intents = IntentQueue()
    /// True while a placement is mid-flight — the reentrancy latch above.
    private var placing = false
    /// Every window this session has placed — summoned, adopted with
    /// lode 0, or seated by a breath. The sweep's whole jurisdiction:
    /// only what Lodestar was once asked to move may ever be moved
    /// unasked, so a plain summon can clear its own strays while a
    /// window macOS placed stays exactly where its app put it. Session
    /// scoped like the ids themselves.
    private var sessionClaimed: Set<CGWindowID> = []
    /// Destinations already waiting on a window, and until when. Keyed by
    /// target label; entries expire by their own clock rather than a timer.
    private var pendingLinks: [String: AnyClock.Instant] = [:]

    init(model: WindowModel, parking: ParkingLot, layout: LayoutController,
         appIndex: AppIndex, store: StateStore, hud: HUD) {
        self.model = model
        self.parking = parking
        self.layout = layout
        self.appIndex = appIndex
        self.store = store
        self.hud = hud
    }

    func attach() {
        model.onFocus = { [weak self] id in
            guard let self else { return }
            // An outside road — cmd-tab, a Dock click — reached a parked
            // window: give it back where it was, and touch nothing else.
            // Lodestar's own summons claim before they raise, so only an
            // external focus can find the window still parked; without
            // this, a swept window's app could stand frontmost with its
            // window a sliver in the corner.
            var unparked = false
            if self.parking.isParked(id), let window = self.model.windows[id],
               window.isAlive {
                if self.parking.unpark(window) {
                    self.store.setParked(self.parking.snapshot())
                    Log.info("unpark", ["window": id, "via": "external focus"])
                    unparked = true
                }
            }
            // The transition structure: which app follows which, by any
            // road — Lodestar's or the system's. App names only; the
            // observation layer decays and caps the matrix. `pulled` says
            // whether the switch had to bring the window into view — a
            // summon that placed a hidden one, or this unpark — because a
            // pair already side by side has nothing a breath can save.
            //
            // The focus can go unknown and come back to the window it left
            // (an app with no window in front between, Finder over the
            // desktop): that is no transition, and recording it would put
            // A after A in the matrix. Unless the return pulled it back
            // from parking: that is a pull the record must keep.
            let returned = self.lastFocusRecorded == id && !unparked
            self.lastFocusRecorded = id
            if let window = self.model.windows[id] {
                let now = Moment.now.date
                if !returned {
                    self.observations?.focused(app: window.appName,
                                               road: self.roads?.road(at: now),
                                               pulled: unparked || (self.roads?.pulled(at: now) ?? false))
                }
                // Wake the app's accessibility tree the moment it first
                // matters — hints and select both harvest warmer for it.
                AXWarmer.warm(window.pid)
                // And the trees of the apps likely to matter next.
                self.prewarmer?.focused(app: window.appName)
            }
        }
        model.onCreated = { [weak self] id in self?.windowAppeared(id) }
        model.onTitleChanged = { [weak self] id in self?.windowAppeared(id) }
        model.onDestroyed = { [weak self] id in
            guard let self else { return }
            self.layout.remove(id)
            self.parking.forget(id)
            self.store.setParked(self.parking.snapshot())
        }
        layout.onChange = { [weak self] in
            guard let self else { return }
            self.store.setParked(self.parking.snapshot())
        }
        parking.adopt(store.parkedSpots)
    }

    // MARK: - Summoning

    /// `via` is how the hand got here. It defaults to the graph because
    /// that is what a summon is; the link chip passes `.other` so a chip
    /// taken with lode lode never counts as a chain the fingers walked —
    /// the coach reads this table to decide what is worth binding, and a
    /// reach nobody navigated would argue for a shortcut nobody uses.
    /// A placement whose summon joined a chord phrase (`LodePhase.Phrase`)
    /// rides the undo step its own phrase's first letter made, so one
    /// `lode ←` restores the whole stage, whenever its window lands; and
    /// the split it makes is counted until a replace collapses it — the
    /// number that says whether composing became a habit or a churn.
    private var chordAt: AnyClock.Instant?
    /// The window the last focus record was for: a return to it is not a
    /// transition.
    private var lastFocusRecorded: CGWindowID?
    private var chordSummons: Int?

    func summon(_ target: GraphTarget, beside: Bool, via route: Observations.Route = .graph,
                phrase: LodePhase.Phrase? = nil) {
        roads?.summoned(via: route)
        observations?.reached(target.label, via: route)
        coachBoundary?(target.label.lowercased())
        switch target {
        case .app(let name):
            summonApp(named: name, beside: beside, phrase: phrase)
        case .browserProfile(let profile):
            summonBrowser(profile, beside: beside, phrase: phrase)
        }
    }

    /// The web bar's verb: open a URL in a profile, then go there.
    func openWeb(url: String, profile: BrowserProfile, beside: Bool,
                 row: String? = nil) {
        // Never the URL in the log. The log is paste-able (`lodestar diagnose`
        // tails it), and a list of everywhere you went is not diagnostics.
        Log.info("open-web", ["browser": profile.browser.rawValue,
                              "profile": profile.display, "beside": beside])
        // The observation layer keeps the host — the routing fact route
        // recommendations are made of — and never the path or query. A
        // search row records only that a search happened.
        let host = row == "search" ? nil : WebRouting.host(of: url)
        observations?.webOpened(host: host,
                                profile: "\(profile.browser.rawValue):\(profile.display)",
                                source: "typed", row: row)
        coachWebOpen?(host)
        // Everything after the open waits for its answer: at once for
        // Chromium and Firefox, after the tab is typed into for Safari. An
        // intent is armed only for an open that was taken, so a failed one
        // never leaves twelve seconds in which a window opened by hand is
        // claimed.
        BrowserProfiles.openURL(url, in: profile) { [weak self] opened in
            guard let self else { return }
            guard opened else {
                self.flashOpenFailed(profile)
                return
            }
            if let window = BrowserProfiles.window(for: profile, in: self.model) {
                self.place(window, beside: beside)
                return
            }
            self.awaitWindow(of: profile, beside: beside)
        }
    }

    /// Open a destination in a browser whose profiles Lodestar does not
    /// read (Mullvad, Tor, a browser macOS keeps from Lodestar): the URL is
    /// handed to the app as it is, the road a clicked link takes. Placed as
    /// a profile's open is: a window the app already has takes it (most such
    /// browsers open the link as a tab there), and with none the first one
    /// to arrive is awaited.
    func openWeb(url: String, app bundleID: String, name: String, beside: Bool, row: String? = nil) {
        Log.info("open-web", ["app": bundleID, "beside": beside])
        // No profile recorded: an app is not a chosen profile, and the
        // advisor's routing counts must not take it for one.
        let host = row == "search" ? nil : WebRouting.host(of: url)
        observations?.webOpened(host: host, profile: nil, source: "typed", row: row)
        coachWebOpen?(host)
        guard let link = URL(string: url),
              let application = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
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

    /// A window of the profile is on its way: say so after a moment, and
    /// place it when it comes.
    private func awaitWindow(of profile: BrowserProfile, beside: Bool, phrase: LodePhase.Phrase? = nil) {
        beginOpening("\(profile.browser.label) · \(profile.display)",
                     icon: icon(forAppNamed: profile.browser.appName), seconds: 12)
        expect(seconds: 12, matches: { window in
            BrowserProfiles.matches(window, profile)
        }, action: { [weak self] window in
            self?.place(window, beside: beside, phrase: phrase)
        })
    }

    /// Why a profile did not open: it is not one the browser lists, or the
    /// browser would not take it.
    private func flashOpenFailed(_ profile: BrowserProfile) {
        if BrowserProfiles.locator(for: profile) == nil {
            hud.flash("✕ No profile named \(profile.display) in \(profile.browser.label)")
        } else {
            hud.flash("✕ \(profile.browser.label) did not open \(profile.display)")
        }
    }

    // MARK: - Clicked links

    /// A link clicked in another app is on its way to the browser.
    ///
    /// Called *after* the hand-off is already in flight, never before it.
    /// Everything below this line touches the window model, and the click
    /// path's oldest rule is that no link waits on AX — one wedged app must
    /// not be able to delay somebody's link by seconds. It cannot, from
    /// here: the URL is gone before this runs.
    func linkArrived(_ target: GraphTarget) {
        if let window = linkWindow(for: target) {
            settleLink(target, window: window)
            return
        }
        // No window to settle yet — a cold browser, or a link making its
        // first one. The same intent the web bar uses, and the decision is
        // taken when the window actually arrives rather than now, because
        // the layout it has to answer to is the one standing then.
        //
        // One intent per destination, though, which the web bar never had
        // to care about: a claim consumes exactly one intent, and links
        // arrive in handfuls where typed opens arrive one at a time. Four
        // links into a cold browser used to arm four intents, and Chromium
        // answers all four with a single window — leaving three armed for
        // twelve seconds, each waiting to place the next Brave window the
        // person opened themselves.
        let key = target.label
        let now = Ambient.current.clock.now
        pendingLinks = pendingLinks.filter { $0.value > now }
        if pendingLinks[key] != nil { return }
        pendingLinks[key] = now.advanced(by: .seconds(Self.linkIntentSeconds))
        expect(seconds: Self.linkIntentSeconds,
               matches: { window in Self.window(window, matches: target) },
               action: { [weak self] window in
                   self?.pendingLinks[key] = nil
                   self?.settleLink(target, window: window)
               })
    }

    /// How long a link waits for a browser window to exist. Matches the
    /// web bar's own patience, and doubles as the life of the entry in
    /// `pendingLinks` — which is why that map needs no timer to clean it.
    private static let linkIntentSeconds: TimeInterval = 12

    /// A link went to the browser and the screen is not going to move for
    /// it. The chip is the only evidence the click did anything.
    var onLinkHeld: ((GraphTarget) -> Void)?

    /// A launch that is taking time. The pill stands only after a launch
    /// has outlasted `openingPatience`: a summon of a running app is
    /// instant, and a pill that flashes for a frame is noise. It comes
    /// down when the window arrives or the wait expires.
    var onOpening: ((_ name: String, _ icon: NSImage?) -> Void)?
    var onOpened: (() -> Void)?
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
        if wasShown { onOpened?() }
    }

    /// The chip's premise is gone: the screen it promised not to move has
    /// moved, or the browser is in front of them anyway. A chip outliving
    /// that says something false about the screen it is sitting on, and
    /// offers a ride to somewhere the eyes already are.
    var onLinkSpent: (() -> Void)?

    private func settleLink(_ target: GraphTarget, window: WindowModel.Window) {
        guard let active = layout.activeDisplay() else { return }
        // A minimized member is a member the eyes cannot find. Calling it
        // homeless sends it back through the count rule, which asks the
        // question that actually matters — is there anything here to
        // disturb — instead of `.nothing`, which would answer "you can
        // already see it" about a window in the Dock.
        let home = window.isMinimized ? nil : layout.display(of: window.id)
        let tiled = layout.members(on: active.id).count
        let arrival = ClickArrivalRule.decide(browserHome: home,
                                              activeDisplay: active.id,
                                              membersOnActiveDisplay: tiled)
        Log.info("link-arrival", ["target": target.label, "did": "\(arrival)",
                                  "tiled": tiled])
        switch arrival {
        case .place:
            // `place` spends any standing chip on its own way through.
            place(window, beside: false)
        case .chip:
            onLinkHeld?(target)
        case .nothing:
            // Already in front of them. The tab is the feedback — and a
            // chip left over from an earlier link is now describing a
            // screen that no longer exists.
            onLinkSpent?()
        }
    }

    private func linkWindow(for target: GraphTarget) -> WindowModel.Window? {
        switch target {
        case .browserProfile(let profile):
            return BrowserProfiles.window(for: profile, in: model)
        case .app(let name):
            return bestAliveWindow(bundleID: appIndex.entry(named: name)?.bundleID,
                                   appName: name)
        }
    }

    private static func window(_ window: WindowModel.Window,
                               matches target: GraphTarget) -> Bool {
        switch target {
        case .browserProfile(let profile):
            return BrowserProfiles.matches(window, profile)
        case .app(let name):
            return window.appName.lowercased() == name.lowercased()
        }
    }

    /// "Going to lodestar" reveals the (possibly hidden) menu bar.
    var revealLodestar: (() -> Void)?

    // Successful navigation is silent — the screen changing IS the
    // feedback. Flashes are reserved for what you cannot see: pending
    // launches, invisible state changes (binds, deletes), and failures.
    func pick(_ entry: AppIndex.Entry, beside: Bool,
              cost: Observations.LauncherCost? = nil) {
        if entry.bundleID == Lodestar.bundleID
            || entry.name.lowercased() == "lodestar" {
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
        // Asked once, and the answer used for both the record and the
        // decision. The log line and the placement used to ask separately,
        // and with the doubled lookup inside `aliveCandidates` that made four
        // window-server enumerations for one summon — about 31ms of the most
        // frequent gesture in the app, three quarters of it spent finding out
        // the same thing again. Sharing the snapshot also means the ids in
        // the log are the ids the choice was actually made from, which they
        // were not when the second lookup saw a different world.
        let began = ContinuousClock.now
        let candidates = aliveCandidates(bundleID: entry?.bundleID, appName: entry?.name ?? name)
        Log.info("summon", [
            "target": name, "resolved": entry?.name ?? "none",
            "candidates": candidates.map(\.id),
            "ms": Int(began.secondsElapsed * 1000),
        ])
        // Lodestar has no window to summon — going there reveals the menu bar.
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
        // No window of the profile by the titles the model holds. Those can
        // be stale (a window whose element the browser replaced stops
        // reporting its title), so the browser's windows are read again
        // before a new one is opened beside one that already exists.
        guard !model.aliveWindows(bundleID: profile.browser.bundleID).isEmpty else {
            openBrowserWindow(profile, beside: beside, phrase: phrase)
            return
        }
        model.refreshWindows(bundleID: profile.browser.bundleID) { [weak self] in
            guard let self else { return }
            if let window = BrowserProfiles.window(for: profile, in: self.model) {
                Log.info("summon", ["target": "\(profile.browser.rawValue):\(profile.display)", "found": "after-refresh"])
                self.place(window, beside: beside, phrase: phrase)
            } else {
                self.openBrowserWindow(profile, beside: beside, phrase: phrase)
            }
        }
    }

    private func openBrowserWindow(_ profile: BrowserProfile, beside: Bool, phrase: LodePhase.Phrase?) {
        Log.info("summon", ["target": "\(profile.browser.rawValue):\(profile.display)", "found": "none", "opening": true])
        // Open first, arm the intent on its answer — the guard openWeb has
        // always kept: a failed open with a 12-second intent standing would
        // claim whatever matching window the user then opens by hand.
        BrowserProfiles.openWindow(profile) { [weak self] opened in
            guard let self else { return }
            guard opened else {
                self.flashOpenFailed(profile)
                return
            }
            // Safari answers once its window is there; it may be in the
            // model already.
            if let window = BrowserProfiles.window(for: profile, in: self.model) {
                self.place(window, beside: beside, phrase: phrase)
                return
            }
            self.awaitWindow(of: profile, beside: beside, phrase: phrase)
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

    /// lode 0 — the focused window fills the display: the summon treatment
    /// for a window that arrived by other means. Everything already in the
    /// layout parks, and the window itself joins it, so from here it answers
    /// to index jumps, breaths, and undo like anything Lodestar summoned.
    /// ⇧ joins beside instead of taking over.
    func maximizeFocused(beside: Bool) {
        guard let window = model.focusedWindowNow() else {
            hud.flash("✕ No window in front to fill the screen")
            return
        }
        Log.info("maximize", ["window": window.id, "app": window.appName, "beside": beside])
        place(window, beside: beside)
    }

    /// Summon a specific window by id (the window chooser's verb).
    func summonWindow(_ id: CGWindowID, beside: Bool) {
        roads?.summoned(via: .chooser)
        guard let window = model.window(id), model.verify(id) else {
            hud.flash("✕ That window has closed")
            return
        }
        place(window, beside: beside)
    }

    /// Badge positions for peek: each layout member's index at its center.
    func indexBadgeItems() -> [(index: Int, frame: CGRect)] {
        guard let active = layout.activeDisplay() else { return [] }
        let ordered = layout.orderedByPosition(on: active.id)
        guard ordered.count > 1 else { return [] }
        return ordered.enumerated().compactMap { offset, id in
            guard let window = model.window(id), window.isAlive else { return nil }
            return (offset + 1, window.frame)
        }
    }

    /// Every graph leaf flattened for the cheat sheet (`e` `o` → Outlook).
    func graphCheatRows(_ node: GraphNode, prefix: [String] = []) -> [GuideRow] {
        var rows: [GuideRow] = []
        for letter in node.children.keys.sorted() {
            let child = node.children[letter]!
            let path = prefix + [letter]
            if let target = child.target, child.children.isEmpty {
                let rowIcon: NSImage?
                switch target {
                case .app(let name): rowIcon = icon(forAppNamed: name)
                case .browserProfile(let profile): rowIcon = icon(forAppNamed: profile.browser.appName)
                }
                rows.append(GuideRow(keys: path, label: target.label, icon: rowIcon))
            } else {
                rows.append(contentsOf: graphCheatRows(child, prefix: path))
            }
        }
        return rows
    }

    // MARK: - Layout verbs

    func undoLayout() {
        // A chord undone at once is a correction under one hold — the
        // habit that argues against the chord, if it turns out common.
        if let at = chordAt, at.duration(to: Ambient.current.clock.now) < .seconds(2) {
            Log.info("chord", ["undoneWithin": 2])
        }
        // Whatever the timing, an undo takes the split down; the next
        // replace is not its collapse.
        chordAt = nil
        chordSummons = nil
        if let display = layout.undo() {
            focusFirst(on: display)
            hud.flash("⟲ Layout undone")
        } else {
            hud.flash("✕ Nothing to undo")
        }
    }

    func redoLayout() {
        if let display = layout.redo() {
            focusFirst(on: display)
            hud.flash("⟲ Layout redone")
        } else {
            hud.flash("✕ Nothing to redo")
        }
    }

    /// lode [ / ]: throw the focused window to the neighbor display —
    /// plain arrives full-screen there, shift arrives beside.
    func moveFocusedDisplay(direction: Int, beside: Bool) {
        guard let focused = model.focusedWindowNow() else {
            hud.flash("✕ No window in front")
            return
        }
        guard let home = Displays.display(containing: focused.frame),
              let destination = Displays.neighbor(of: home, direction: direction) else {
            hud.flash("✕ Only one display is attached")
            return
        }
        Log.info("move-display", ["window": focused.id, "from": home.id,
                                  "to": destination.id, "beside": beside])
        if beside {
            guard layout.add(focused.id, on: destination.id) else {
                hud.flash("✕ A layout holds nine windows\n[[] or []] replaces the focused one")
                return
            }
        } else {
            layout.replace(with: focused.id, on: destination.id)
        }
        raise(focused)
    }

    /// lode ⇧digit: slide the focused window into that position on its
    /// display (insert-and-shift; 9 = last).
    func reorderFocused(toDigit digit: Int) {
        guard let focused = model.focusedWindow, model.verify(focused.id),
              let display = layout.display(of: focused.id) else {
            hud.flash("✕ The window in front is not in a layout")
            return
        }
        guard layout.move(focused.id, toDigit: digit, on: display) else {
            hud.flash("✕ This layout has no place \(digit)")
            return
        }
        raise(focused)
    }

    private func focusFirst(on display: CGDirectDisplayID) {
        guard let first = layout.orderedByPosition(on: display).first,
              let window = model.window(first), window.isAlive else { return }
        raise(window)
    }


    // MARK: - Index + orientation

    func indexJump(_ digit: Int) {
        guard let active = layout.activeDisplay(),
              let id = layout.windowID(atDigit: digit, on: active.id),
              let window = model.window(id), model.verify(id) else {
            hud.flash("✕ No window \(digit) in this layout")
            return
        }
        raise(window)
    }

    func flipOrientation() {
        guard let active = layout.activeDisplay() else { return }
        layout.flipOrientation(on: active.id)
        hud.flash(layout.orientation(on: active.id) == .horizontal ? "↺ Side by side" : "↺ Stacked")
    }

    /// Rows for the persistent breath guide: layouts saved under this prefix.
    func breathGuide(prefix: String) -> [GuideRow] {
        store.state.breaths
            .filter { $0.path.hasPrefix(prefix) && $0.path != prefix }
            .sorted { $0.path < $1.path }
            .map { record in
                let remaining = record.path.dropFirst(prefix.count).lowercased().map(String.init)
                // The row is the layout: its apps, in their order. No count
                // and no icon, because the names already say both.
                let names = record.members.map(\.appName).joined(separator: " · ")
                let clipped = names.count > 48 ? String(names.prefix(48)) : names
                return GuideRow(keys: remaining, label: clipped)
            }
    }

    /// Rows for the graph guide, with each destination's app icon.
    func graphGuideRows(_ node: GraphNode) -> [GuideRow] {
        node.guideRows().map { key, label in
            let icon: NSImage?
            if label.hasPrefix("→") {
                icon = nil
            } else if let browser = Browser.allCases.first(where: { label.hasPrefix("\($0.label) (") }) {
                icon = self.icon(forAppNamed: browser.appName)
            } else {
                icon = self.icon(forAppNamed: label)
            }
            return GuideRow(key: key, label: label, icon: icon)
        }
    }

    func icon(forAppNamed name: String) -> NSImage? {
        appIndex.icon(named: name)
    }

    /// The focused window's app, for the window chooser.
    func focusedAppInfo() -> (pid: pid_t, name: String)? {
        guard let focused = model.focusedWindow else { return nil }
        return (focused.pid, focused.appName)
    }

    /// Delete-armed resolution: an exact path deletes; a prefix keeps
    /// collecting; a free path is a miss.
    func deleteBreathStep(_ letters: [String]) -> ChainStep {
        let path = letters.joined()
        if store.breath(at: path) != nil {
            // The decision is a dictionary read; the delete carries a full
            // state write, which the tap must not wait on.
            OffTap.run { [weak self] in
                guard let self else { return }
                _ = self.store.deleteBreath(at: path)
                self.hud.flash("◎ Breath \(path) deleted")
            }
            return .done(flash: nil)
        }
        if store.isBreathPrefix(path) { return .continuing(hint: nil) }
        return .failed(flash: "✕ no breath at \(path)")
    }

    // MARK: - Breaths

    func breathChain(_ letters: [String]) -> ChainStep {
        let path = letters.joined()
        if let record = store.breath(at: path) {
            // The lookup is the decision and it is a dictionary read. The
            // restore is dozens of accessibility round trips — a verify and
            // a raise for every member, a whole retile between them — and it
            // arrives here through a world callback, which runs inside the
            // event tap. Summon was taken off that path in 0.18.0; breaths
            // reach the same work by the other door and were left on it, so
            // a three-window breath could hold the machine's keyboard for as
            // long as its slowest member took to answer.
            OffTap.run { [weak self] in self?.restoreBreath(record) }
            return .done(flash: nil)
        }
        return .continuing(hint: nil)
    }

    /// Why a path cannot hold a breath, or nil when it can. "b" was reserved
    /// while breaths lived on `lode B` and `B B` updated the latest one.
    /// Breaths moved to `lode '`, and `' '` updates now, so every letter is
    /// a path, B included.
    static func breathPathRefusal(_ path: String) -> String? {
        path.isEmpty ? "✕ invalid breath path" : nil
    }

    func bindBreath(_ letters: [String]) -> ChainStep {
        let path = letters.joined()
        if let refusal = Self.breathPathRefusal(path) { return .failed(flash: refusal) }
        if let shadowed = store.breathWouldShadow(path) {
            return .failed(flash: "✕ \(path) would shadow breath \(shadowed)")
        }
        // The shadow check above is the only decision the grammar needs
        // now. The gather is a window-server sweep and the save a full
        // state write — the restore verb was taken off the tap in 0.18.0,
        // and its siblings reached the same work by the other door.
        writeBreathOffTap(emptyFlash: "✕ nothing on screen to save",
                          record: { members, orientation in
                              BreathRecord(path: path, orientation: orientation,
                                           members: members)
                          },
                          done: { "◎ Breath \(path) saved with \($0) window\($0 == 1 ? "" : "s")" })
        return .done(flash: nil)
    }

    func updateLatestBreath() -> ChainStep {
        guard let latest = store.state.latestBreath, store.breath(at: latest) != nil else {
            return .failed(flash: "✕ no latest breath to update")
        }
        writeBreathOffTap(emptyFlash: "✕ nothing on screen",
                          record: { [weak self] members, orientation in
                              guard var record = self?.store.breath(at: latest) else { return nil }
                              record.members = members
                              record.orientation = orientation
                              return record
                          },
                          done: { "◎ Breath \(latest) updated with \($0) window\($0 == 1 ? "" : "s")" })
        return .done(flash: nil)
    }

    /// The coach's breath accept: arrange the pair side by side on the
    /// active display right now, then save the layout at `path`. The one
    /// accept that composes state rather than writing a config line —
    /// decided deliberately, and held to two honesty rules: it refuses
    /// when an app has no live window (composing must never mean
    /// launching things behind someone), and it refuses a path already
    /// taken (the coach must not overwrite an address a hand chose).
    func composeBreath(apps: [String], path: String) -> String? {
        guard store.breath(at: path) == nil else {
            return "breath \(path) is already saved"
        }
        if let shadowed = store.breathWouldShadow(path) {
            return "\(path) would shadow breath \(shadowed)"
        }
        var windows: [WindowModel.Window] = []
        for name in apps {
            guard let window = bestAliveWindow(
                bundleID: appIndex.entry(named: name)?.bundleID, appName: name
            ) else { return "open \(name) first, then accept" }
            windows.append(window)
        }
        guard let active = layout.activeDisplay() else { return "no display to arrange on" }
        Log.info("compose-breath", ["path": path, "apps": apps.count])
        // The checks above answered synchronously — that is what the chip's
        // error flash needs. The arranging is AX work and the accept
        // arrives through the tap, so it waits its turn like every verb.
        OffTap.run { [weak self] in
            guard let self else { return }
            for window in windows { self.sessionClaimed.insert(window.id) }
            self.layout.replace(with: windows[0].id, on: active.id)
            for window in windows.dropFirst() {
                guard self.layout.add(window.id, on: active.id) else { return }
            }
            self.raise(windows[0])
            // The save waits for the frames to land — the moves run off
            // the main thread — so the breath remembers where the windows
            // are, not where they were.
            onMain(after: .milliseconds(800)) { [weak self] in
                guard let self, self.store.breath(at: path) == nil else { return }
                let members = self.currentBreathMembers()
                guard !members.isEmpty else { return }
                let orientation = self.layout.orientation(on: active.id)
                self.store.setBreath(BreathRecord(path: path,
                                                  orientation: orientation.rawValue,
                                                  members: members,
                                                  orientations: self.breathOrientations()))
                self.hud.flash("◎ Breath \(path) saved with "
                    + Self.spoken(apps))
            }
        }
        return nil
    }

    /// The slow half of saving a breath — the members gather, the
    /// orientation read, the state write — shared by bind and update and
    /// always off the tap, so the sequence cannot drift between them.
    private func writeBreathOffTap(emptyFlash: String,
                                   record: @escaping ([BreathMember], String) -> BreathRecord?,
                                   done: @escaping (Int) -> String) {
        OffTap.run { [weak self] in
            guard let self else { return }
            let members = self.currentBreathMembers()
            guard !members.isEmpty else {
                self.hud.flash(emptyFlash)
                return
            }
            let orientation = self.layout.activeDisplay()
                .map { self.layout.orientation(on: $0.id) } ?? .horizontal
            guard var built = record(members, orientation.rawValue) else { return }
            built.orientations = self.breathOrientations()
            self.store.setBreath(built)
            self.hud.flash(done(members.count))
        }
    }

    private func currentBreathMembers() -> [BreathMember] {
        model.sweepAgainstWindowServer()
        return layout.worldOrderedByPosition().compactMap { id in
            guard let w = model.window(id), w.isAlive else { return nil }
            return BreathMember(
                windowID: UInt32(id), bundleID: w.bundleID,
                appName: w.appName, title: w.title, frame: w.frame,
                display: layout.display(of: id).flatMap(layout.uuid(of:))
            )
        }
    }

    /// Every laid-out display's direction, by hardware UUID: a breath
    /// across two displays brings each back the way it was cut.
    private func breathOrientations() -> [String: String] {
        var orientations: [String: String] = [:]
        for display in Displays.ordered() where !layout.members(on: display.id).isEmpty {
            guard let uuid = layout.uuid(of: display.id) else { continue }
            orientations[uuid] = layout.orientation(on: display.id).rawValue
        }
        return orientations
    }

    /// The direction a breath restores a display in.
    private func orientation(of record: BreathRecord, on display: CGDirectDisplayID) -> Orientation {
        record.orientation(on: layout.uuid(of: display))
    }

    private func restoreBreath(_ record: BreathRecord) {
        var resolvedPairs: [(member: BreathMember, id: CGWindowID)] = []
        var missing: [BreathMember] = []
        for member in record.members {
            if let window = model.window(CGWindowID(member.windowID)), model.verify(window.id) {
                resolvedPairs.append((member, window.id))
                continue
            }
            let taken = Set(resolvedPairs.map(\.id))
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

        for (_, id) in resolvedPairs { sessionClaimed.insert(id) }
        if !resolvedPairs.isEmpty {
            // The breath was used: say so, naming the whole layout, so
            // the count follows the combination and not the letter.
            observations?.breathRestored(path: record.path,
                                         apps: record.members.map(\.appName))
            // Members go home: each restores to the monitor it stood on,
            // in that monitor's direction; members of one not attached
            // join the active display.
            let fallback = layout.activeDisplay()?.id ?? Displays.ordered().first?.id
            var groups: [CGDirectDisplayID: [CGWindowID]] = [:]
            for (member, id) in resolvedPairs {
                guard let display = layout.home(for: member) ?? fallback else { continue }
                groups[display, default: []].append(id)
            }
            layout.adoptGroups(groups, orientations: groups.keys.reduce(into: [:]) { orientations, display in
                orientations[display] = orientation(of: record, on: display)
            })
            for (_, id) in resolvedPairs.reversed() {
                if let w = model.window(id) { AXWindow(element: w.element)?.raise() }
            }
            if let first = resolvedPairs.first, let w = model.window(first.id) { raise(w) }
        }
        store.touchLatestBreath(record.path)

        if !missing.isEmpty {
            let names = Self.spoken(missing.map(\.appName))
            hud.flash("◎ Breath \(record.path) is relaunching \(names)",
                      icon: missing.first.flatMap { icon(forAppNamed: $0.appName) })
            for (index, member) in missing.enumerated() {
                relaunchIntoBreath(member, record: record,
                                   raiseOnArrival: resolvedPairs.isEmpty && index == 0)
            }
        }
    }

    /// The post-reboot path: every stored ID is dead, the app may not even
    /// be running. Launch it quietly, catch its window, and seat it in the
    /// breath's arrangement — the first member of an all-missing restore
    /// carries focus so the breath lands somewhere deliberate.
    private func relaunchIntoBreath(_ member: BreathMember, record: BreathRecord,
                                    raiseOnArrival: Bool) {
        let path = record.path
        guard let entry = appIndex.entry(named: member.appName) else { return }
        expect(seconds: 15, matches: { [bundleID = member.bundleID, appName = member.appName] window in
            (bundleID != nil && window.bundleID == bundleID) || window.appName == appName
        }, action: { [weak self] window in
            guard let self else { return }
            self.sessionClaimed.insert(window.id)
            self.store.rebindBreathMember(path: path, oldID: member.windowID,
                                          newID: UInt32(window.id), title: window.title)
            let display = self.layout.home(for: member) ?? self.layout.activeDisplay()?.id
            if let display {
                if self.layout.members(on: display).isEmpty {
                    self.layout.setOrientation(self.orientation(of: record, on: display), on: display)
                }
                self.layout.add(window.id, on: display)
            }
            if raiseOnArrival { self.raise(window) }
        })
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        SystemEvents.openApplication(at: entry.url, configuration: configuration)
    }

    // MARK: - Parking

    func restoreAllParked() {
        var count = 0
        for (id, _) in parking.snapshot() {
            if let window = model.window(id), window.isAlive {
                if parking.unpark(window) { count += 1 }
            } else {
                parking.forget(id)
            }
        }
        // The writes are queued; the exit that follows this must not
        // outrun them.
        parking.waitForWrites()
        store.setParked(parking.snapshot())
        hud.flash("⤺ \(count) parked window\(count == 1 ? "" : "s") restored")
    }

    // MARK: - Plumbing

    /// A window Lodestar did not summon is left exactly where its app put
    /// it. The only claim on an arriving window is an intent: something
    /// this process asked for and is still waiting on (a launch, a browser
    /// profile opening). Everything else floats, macOS-style.
    private func windowAppeared(_ id: CGWindowID) {
        // A summon can *create* the record it is summoning — bestWindow
        // tracks the app's focused window mid-place — and the synchronous
        // onCreated then let a pending intent nest a second placement
        // inside the first: two undo snapshots for one gesture. The claim
        // waits its turn instead; the intent survives the beat.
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
                        action: @escaping (WindowModel.Window) -> Void) {
        // Places only, judged at claim time: a launch whose app fronts a
        // dialog or splash first must not full-screen the event and park
        // the world around it. Declining costs nothing — a claim consumes
        // the intent only on a match, so it stays armed for the real
        // window, whose arrival (or later title) fires this again. The
        // subrole read is one AX call, and only after the cheap matcher
        // has already said this is the awaited app.
        intents.expect(.init(matches: { window in
            guard matches(window) else { return false }
            let subrole = AXWindow(element: window.element)?.subrole
            return Placement.isPlace(subrole: subrole)
        }, action: action, expires: Moment.now.date.addingTimeInterval(seconds)))
    }

    private func place(_ window: WindowModel.Window, beside: Bool, phrase: LodePhase.Phrase? = nil) {
        // Backstop for every path that hands an id straight here: a window
        // that died without telling anyone must not become a layout member.
        guard model.verify(window.id) else {
            hud.flash("✕ That window has closed")
            return
        }
        // Any placement at all, by any road — the link chip's whole claim
        // is that the screen did not move for it. The moment the screen
        // moves, whoever moved it, the claim is spent. This is what stops a
        // chip standing out its minute over a browser the hand already went
        // and fetched.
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
        // Was the window on screen before this placement? A focus alone
        // reaches a visible one; a parked, minimized, or hidden window had
        // to be pulled into view. The focus event that follows carries it.
        let hidden = NSRunningApplication(processIdentifier: window.pid)?.isHidden ?? false
        roads?.placed(pulled: window.isMinimized || parking.isParked(window.id) || hidden)
        parking.claim(window.id)
        if window.isMinimized {
            // On the lane, ahead of the moves that follow: an un-minimize
            // is an accessibility write like any other.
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
            // Read before the add: the members the arrival stands beside.
            let beside = layout.members(on: active.id).compactMap { model.windows[$0]?.appName }
            // The tenth window is prevented, not absorbed: nine is the cap
            // because the digits are the addresses. The refusal leaves the
            // world exactly as it was — a half-acted gesture would be
            // worse than a declined one.
            guard layout.add(window.id, on: active.id) else {
                hud.flash("✕ A layout holds nine windows\n[lode] and a letter alone replaces the focused one")
                return
            }
            // The hand composed a pair: what a breath offer is priced on.
            observations?.composed(app: window.appName, beside: beside)
        case .replace:
            // The summon takes its strays with it: session-claimed
            // windows still standing on this display park alongside the
            // replaced members, in the same gesture and the same undo
            // step. Silent, because the screen changing is the feedback.
            layout.replace(with: window.id, on: active.id,
                           sweeping: sweepCandidates(on: active, summoning: window.id))
        case .visit: break // take me there — its arrangement stays untouched
        }
        raise(window)
    }

    /// The world mapped for `Sweep.windows` — the decision itself lives
    /// in core, where the tests reach.
    private func sweepCandidates(on active: Displays.DisplayInfo,
                                 summoning id: CGWindowID) -> [CGWindowID] {
        Sweep.windows(
            claimed: sessionClaimed, summoned: id,
            members: layout.allMembers,
            parked: Set(parking.snapshot().keys),
            display: active.bounds,
            among: model.windows.values.map {
                Sweep.Candidate(id: $0.id, frame: $0.frame,
                                isAlive: $0.isAlive, isMinimized: $0.isMinimized)
            })
    }

    /// The raise rides the move lane, behind every move queued ahead of
    /// it: two accessibility calls into an app that may be wedged, which
    /// used to run inside the gesture and take the tap down with them
    /// (placements ran 17 ms at the median and 1.2 s at the worst, and
    /// the worst is what the tap's watchdog kept reviving). Activation is
    /// AppKit's and stays on the main thread, after. The frame is read on
    /// the lane too, behind the moves, so the pointer follows the window
    /// to where it now stands rather than where it stood.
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

    /// The pointer crosses with the hand: see `PointerFollow`.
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

    /// The same choice, from a candidate set already in hand — so a caller
    /// that has paid for the lookup does not pay for it twice.
    private func bestAliveWindow(among candidates: [WindowModel.Window]) -> WindowModel.Window? {
        guard let anyone = candidates.first else { return nil }
        if let best = model.bestWindow(pid: anyone.pid),
           candidates.contains(where: { $0.id == best.id }) {
            return best
        }
        return WindowModel.mostCurrent(candidates)
    }

    /// Every window of an app that is still alive, by bundle id where we
    /// have one and by name otherwise.
    ///
    /// Not a cheap question, which is why it is asked once here. Each
    /// `aliveWindows` costs a full window-server enumeration — measured at
    /// 7.7ms across 275 windows on a working machine — plus one
    /// accessibility round trip per window it matches. The bundle branch used
    /// to run the whole query to see whether it was empty and then run it
    /// again to return it, throwing the first answer away.
    private func aliveCandidates(bundleID: String?, appName: String) -> [WindowModel.Window] {
        if let bundleID {
            let byBundle = model.aliveWindows(bundleID: bundleID)
            if !byBundle.isEmpty { return byBundle }
        }
        return model.aliveWindows(appNamed: appName)
    }

    /// The live window that best answers a dead breath member's title.
    ///
    /// Every tie goes through `mostCurrent`, and that is the point.
    /// `aliveWindows` hands back `windows.values`, whose order Swift does not
    /// specify and reseeds per process, so picking with `first(where:)` chose
    /// between equally good candidates by chance — and `rebindBreathMember`
    /// then wrote the coin flip to disk. Restoring a breath with several of
    /// an app's windows open could put a different one in your layout each
    /// time. The ranking itself is `Fuzzy.titleAffinity`, which is total and
    /// tested; all that is left here is asking it and breaking the ties the
    /// way every other destination lookup breaks them.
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
