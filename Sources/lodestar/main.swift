import AppKit
import LodestarCore
import StoicProcess
import Stoic
import StoicFoundation
import StoicStore
import LodestarEars
import StoicTime
import Synchronization

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    /// The menu's first line: the name and the version, which is what
    /// helping someone starts from, and nothing else.
    static var menuHeader: String { "Lodestar \(Lodestar.version)" }

    /// The keys of the sealed records, in the login keychain. One for the
    /// process; every store that seals asks it.
    private static let sealedVault: Vault = {
        do { return try Vault.system() } catch { fatalError("\(error)") }
    }()
    private let vault = AppDelegate.sealedVault

    private var config = Config()
    private var model: WindowModel!
    private var parking: ParkingLot!
    private var layout: LayoutController!
    private var focusOutline: FocusOutlineSurface!
    private var appIndex: AppIndex!
    private var store: StateStore!
    private var observationStore: ObservationStore!
    /// Asks the draft stash, on its queue, to read words stranded under a key that may be back.
    private var stashKeyMayHaveReturned: (() -> Void)?
    private var hud: HUD!
    private var actions: Actions!
    private var searcher: SearcherController!
    private var webBar: WebBarController!
    private var engine: HotkeyEngine!
    private var draftController: DraftController?
    /// The draft's dictation model, by tier (`draft.model`).
    private let earHost = EarHost()
    /// The words of `draft.words` used or learned lately in this process,
    /// most recent first: past thirty words, these are the ones the models
    /// are told.
    private var recentWords = RecentWords()
    private var editorController: EditorController?
    /// False until the boot's own apply, so the card greets a switch turned
    /// on, never a launch that found it on.
    private var editorAnnounced = false
    private var draftEditor: DraftEditor?
    private let editorConsent = EditorConsent()
    /// The draft's question: its models run on this Mac (0.57).
    private let draftConsent = EditorConsent(tag: EditorConsent.draftTag, sentence: EditorConsent.draftSentence)
    private let editorDownload = EditorDownload()
    private var lastSettingsProgress: ContinuousClock.Instant?
    private var coach: CoachController!
    private var updater: UpdateController!
    /// Once a day, the site is told this Mac used Lodestar (`DailyCount`).
    private let dailyCount = DailyCountController()
    private var clipboardController: ClipboardController!
    private var statusItem: NSStatusItem?
    /// Who tells the running icon that the appearance moved.
    private var iconObservers: [NSObjectProtocol] = []
    private var coachSuggestionItem: NSMenuItem?
    private var menuBarHideTimer: Timer?
    /// The archive's daily look for a month that has ended.
    private var rollupDaily: Task<Void, Never>?
    private var signalSource: DispatchSourceSignal?
    private var trustPoll: Task<Void, Never>?
    private let displayReconcile = TaskSlot<Void, any Error>(label: "displays.settle")
    private var clickHandler: ClickHandler?
    /// Links that arrived before the handler existed. A URL open can be the
    /// reason we were launched, so the event can beat our own setup; the queue
    /// is what stops that link from being the one that vanishes.
    private var pendingClicks: [URL] = []
    private let walk = WalkController()
    /// The lesson shown and not yet billed: a lesson is spent by being
    /// read (standing the coach's seen time) or answered, never by being
    /// drawn, the rule every coach offer keeps.
    private var lessonAwaitingBill: Curriculum.Lesson?
    /// Notes written and not yet delivered, and the schedule that goes on
    /// delivering them; the Send Feedback window sends through the same one.
    private let feedbackQueue = FeedbackQueue(directory: Paths.feedbackOutbox)
    private lazy var feedback = FeedbackController(queue: feedbackQueue)
    private let meetings = MeetingController()
    private let linkChip = LinkChip()
    private let presenting = Presenting()
    private let stand = StandCueController()
    private let secureInput = SecureInputController()
    private let heldKey = HeldKeyNotice()
    private let control = ControlSocket()
    private let settings = SettingsController()
    private let health = HealthMonitor(vault: AppDelegate.sealedVault)
    /// `mice.reversed-wheels`: turns the wheel of each mouse ticked apart
    /// from the trackpad.
    private let reversedWheels = ReversedWheels()
    private let loudAudio = LoudAudioGuard()
    /// Which road each focus change took — stamped by the summon path,
    /// the main tap (⌘⇥), and the mouse tap (clicks); read by the focus
    /// observer. See `FocusRoads`.
    private let roads = RoadTracker()
    /// Predicted warming: the apps likely next get their accessibility
    /// trees asked for before the switch. See `Prewarmer`.
    private let prewarmer = Prewarmer()
    /// The fade, generalized to the bars' footers: each asks how long its
    /// legend should wait, keyed by the verb the observation layer counts.
    private var surfaceFade = SurfaceFade()

    private func footerDelay(_ surface: String) -> TimeInterval {
        observationStore.map {
            surfaceFade.delay(surface: surface, observations: $0.observations)
        } ?? 0
    }

    /// Links clicked in other apps land here. Deliberately the shortest path
    /// in the app: it needs the config and nothing else — not the window
    /// model, not the app index, and not Accessibility, so it answers while
    /// the rest of Lodestar is still waking up or waiting on a grant.
    func application(_ application: NSApplication, open urls: [URL]) {
        guard let clickHandler else {
            pendingClicks.append(contentsOf: urls)
            return
        }
        clickHandler.open(urls)
    }

    /// A crash is better than a freeze: see `MainThreadWatchdog`.
    private let watchdog = MainThreadWatchdog()
    /// What a freeze would otherwise take with it: see `MemoryWatch`.
    private let memoryWatch = MemoryWatch()
    private let launchStages = LaunchStages.shared
    private var launchGuard: LaunchGuard?
    private var launchMode = RunMarker.Mode.normal

    /// Count this launch, after the takeover (the process it replaced has
    /// finished writing its own state) and before the watchdog starts. A
    /// launch that is still up after thirty seconds is marked stable; a
    /// quit marks it clean. Three launches in a row that were neither put
    /// the app in safe mode, where a stall is logged and not aborted:
    /// the abort and relaunch is how a past crash loop kept going. The
    /// guard must never itself be the reason the app cannot start, so
    /// any trouble with its file is reported (Stoic's `launch.record_failed`,
    /// which `StoicLog` writes to the log) and the launch goes on.
    private func beginLaunchGuard() {
        // The data directory is made properly at migration, further down;
        // on the very first launch it may not exist yet.
        Log.attempt("launch: could not make the data folder") {
            try FileManager.default.createDirectory(
                at: Paths.data, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        let guardian = RunMarker.launchGuard(in: Paths.data, build: Lodestar.version)
        launchGuard = guardian
        launchMode = LaunchEntry.begin(guardian, watchdog: watchdog)
        guardian.markStable(after: RunMarker.stableAfter)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Log.info("Lodestar \(Lodestar.version) starting (pid \(ProcessInfo.processInfo.processIdentifier))")
        launchStages.enter("takeover")
        takeOverPidFile()
        launchStages.enter("launch guard")
        beginLaunchGuard()
        watchdog.start()
        // The models service's peer takes the ambient context it is made in
        // (its events' sink), so it is made here, where the run loop's is
        // bound, and not by whichever queue asks it something first. It
        // starts no service: one is started by the first call.
        _ = ModelsClient.shared
        memoryWatch.start()
        // Before any panel exists: the chords a text field answers are
        // routed through the main menu, and an accessory app has none
        // until it makes one.
        EditMenu.install()

        launchStages.enter("run marker")
        // The unclean-exit marker: written now, removed only by a graceful
        // shutdown. Found still standing once the takeover has settled,
        // the previous run died without one — say so in the log, and any
        // draft it stranded goes back to the user further down, once the
        // surfaces exist to say that too.
        crashedLastRun = Self.uncleanExitMarkerStands()
        if crashedLastRun { Log.error("the previous run ended uncleanly — recovering") }
        Log.attempt("launch: could not write the run marker") {
            try RunMarker.alive(pid: ProcessInfo.processInfo.processIdentifier).write(
                to: Self.runMarker, atomically: true, encoding: .utf8)
        }
        // AppKit exceptions abort the process; the log at least says why.
        NSSetUncaughtExceptionHandler { exception in
            Log.error("uncaught-exception", [
                "name": exception.name.rawValue,
                "reason": exception.reason ?? "",
                "stack": exception.callStackSymbols.prefix(12).joined(separator: " | "),
            ])
        }

        launchStages.enter("ax timeout")
        // One hung app must never freeze the switcher: one value, set once.
        setGlobalAXTimeout()

        launchStages.enter("migrate")
        // Before anything opens a file: settle where files live.
        Paths.migrateIfNeeded()
        // The alert sound is Lodestar's, and Sound settings finds it here.
        AlertSound.installAtBoot()
        launchStages.enter("config")
        var (loaded, problems) = Config.load()
        launchStages.enter("browser profiles")
        // What the browsers actually have joins what the config references,
        // so pickers and most-recent resolution see every real profile.
        loaded.registerDetected(BrowserProfiles.detected())
        config = loaded
        // A listing that changes later — a refusal lifted in Files &
        // Folders, Safari's menu read once it runs — joins the registry
        // without waiting for a reload.
        BrowserProfiles.onChange = { [weak self] in
            self?.config.registerDetected(BrowserProfiles.detected())
        }
        BrowserProfiles.observeActivations()
        BrowserProfiles.readSafariIfRunning()
        // Every browser on this Mac, for Open in: asked off this thread.
        InstalledBrowsers.shared.refresh()
        launchStages.enter("keys")
        // Layout first, overrides second: both layers live in Keys, and
        // the config's `keys:` stays the user's last word over either.
        KeyboardLayout.install()
        Keys.apply(overrides: loaded.keyOverrides)
        reversedWheels.configure(loaded.reversedWheels)
        // Eye comfort is how Lodestar looks, not a setting (0.57).
        EyeComfortController.shared.configure(enabled: true)
        // The first time a hold stops the volume, the note says why and where
        // it is set, so a key that does nothing never looks broken. Only on
        // a clear glass: a guide or the coach standing is not taken over.
        loudAudio.onHeld { level in
            DispatchQueue.main.async { [weak self] in
                guard let hud = self?.hud, hud.owner == .none || hud.owner == .flash else { return }
                hud.showVoice(sentence: LoudAudio.noticeSentence, detail: LoudAudio.noticeDetail(level), rows: [],
                              owner: .flash, seconds: Readability.flashSeconds(for: LoudAudio.noticeSentence))
            }
        }
        loudAudio.configure(level: loaded.reduceLoudAudio)
        // A layout switched at lunch renames the keys by the afternoon:
        // the overlay recomputes the moment the input source changes.
        NotificationCenter.default.addObserver(
            forName: NSTextInputContext.keyboardSelectionDidChangeNotification,
            object: nil, queue: .main
        ) { _ in
            KeyboardLayout.install()
        }

        // Stood up here, first thing after the config, and above everything
        // heavy: the model, the index, the clipboard, and the Accessibility
        // guard all come later, and a clicked link must not wait for any of
        // them. Anything that arrived before now goes out immediately.
        installClickHandler()

        launchStages.enter("stores and model")
        model = WindowModel()
        // The serial queue is what takes the AX conversation off the tap's
        // run loop: a wedged app now stalls a retile, never the keyboard.
        // One lane for parks, moves, raises and un-minimizes alike, so
        // everything a gesture asked for lands in the order it asked.
        let moves = DispatchQueue(label: "lodestar.moves", qos: .userInteractive)
        parking = ParkingLot(moveQueue: moves)
        layout = LayoutController(model: model, parking: parking, moveQueue: moves)
        appIndex = AppIndex()
        store = StateStore(vault: vault)
        // Before the first save: a Mac whose state file is already there has
        // run Lodestar before. The command line only reads it.
        ranBefore = store.existsOnDisk
        // Read off the main thread from the first moment (the keychain may
        // be asked); the boot below waits a moment for it, not for ever.
        store.openInBackground()
        observationStore = ObservationStore(vault: vault)
        // The switches before the load: loading tends the files (rotation,
        // the monthly archive), and a record that is off must not be
        // touched even once at launch.
        observationStore.setEnabled(loaded.logbookEnabled)
        observationStore.setHealthEnabled(loaded.observationsHealth)
        observationStore.log.behavioralBound = loaded.logbookBytes
        let clears = observationStore.consumeClearRequest()
        // The health buffers go first: a clear must not be followed by rows
        // that belonged to the record it deleted.
        if clears.health {
            health.forgetBuffered()
            observationStore.clearHealth()
        }
        if clears.logbook { observationStore.clearLogbook() }
        // The keys are asked for off the main thread (the keychain may
        // prompt, and the watchdog ends an app whose main thread waits), and
        // the view is read, and the plaintext an earlier build left sealed,
        // once their state is settled. See `Vault`.
        let loadsView = !clears.logbook
        if loadsView { observationStore.expectLoad() }
        DispatchQueue.global(qos: .utility).async { [weak self, vault, observationStore, health] in
            vault.settle()
            let person = PersonFile(ring: vault.ring(.health)).read()
            let scrubbed = ConfigHistory.scrubPersonal()
            DispatchQueue.main.async {
                if loadsView {
                    // Read now; tended once this instance has settled and is
                    // the one staying (BootUpkeep), never on the launch path.
                    observationStore?.load(compacting: false)
                    BootUpkeep.schedule(isResident: { [weak self] in self?.handingOverToLaunchd == false },
                                        tend: { [weak observationStore] in observationStore?.tendSoon() })
                }
                self?.reportSealedRecord()
                self?.personRead(person, scrubbed: scrubbed)
            }
            observationStore?.moveHealthOutOfTheRing()
            let migrated = (observationStore?.migrateLegacy() ?? RecordMigration()) + health.migrateLegacy()
            if migrated.files > 0 || migrated.remaining > 0 {
                Log.info("sealed: migration pass", ["sealed": migrated.files, "bytes": migrated.bytes,
                                                    "remaining": migrated.remaining, "paused": migrated.paused])
            }
        }
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main
        ) { [weak self] _ in self?.keychainMayHaveUnlocked() }
        layout.onMoves = { [weak self] seconds, members in
            // Only batches big enough to mean anything: a single window's
            // move is noise, and the latency line is for regressions.
            guard members > 0 else { return }
            self?.observationStore?.latency(surface: "retile", seconds: seconds)
        }
        // Month ends arrive without reboots on a machine that only ever
        // sleeps: the archive checks daily, and add-only makes every
        // check but the first of the month nearly free.
        rollupDaily = onMain(every: .seconds(24 * 3600), label: "observations.rollup") {
            [weak observationStore] in
            guard let observationStore else { return true }
            observationStore.rollupSoon()
            return false
        }
        launchStages.enter("hud")
        hud = HUD()

        launchStages.enter("state store")
        // The state is sealed: its key comes from the keychain, which answers in
        // milliseconds or is waiting on the person. What reads the state next
        // (the parked windows, the walk, the editor's consent) wants the real
        // one, so it gets a moment; a keychain that is slower than that is
        // not waited for, and `stateSettled` runs when it answers.
        store.waitForOpen(upTo: 1.5)
        store.onSettled = { [weak self] in self?.stateSettled() }
        appIndex.refresh()
        appIndex.usageBoost = { [store] bundleID in store!.usageBoost(bundleID) }

        actions = Actions(model: model, parking: parking, layout: layout,
                          appIndex: appIndex, store: store, hud: hud)
        actions.attach()
        attachFocusOutline()
        actions.observations = observationStore
        actions.roads = roads
        prewarmer.observations = observationStore
        prewarmer.runningApps = { [weak self] in
            guard let self else { return [:] }
            var apps: [String: pid_t] = [:]
            for window in self.model.windows.values where window.isAlive {
                apps[window.appName.lowercased()] = window.pid
            }
            return apps
        }
        actions.prewarmer = prewarmer
        prewarmer.boot()
        model.onTrace = { Log.info("model: \($0)") }
        launchStages.enter("surfaces")
        searcher = SearcherController(appIndex: appIndex, actions: actions, model: model)
        searcher.observations = observationStore
        searcher.onAbandon = { [weak self] in self?.surfaceFade.stumbled(surface: "launcher") }
        rebuildGraphAddresses()
        searcher.graphAddress = { [weak self] name in self?.graphAddressByApp[name] }
        searcher.graphChains = { [weak self] name in self?.graphChains(for: name) ?? [] }
        searcher.browserBindings = { [weak self] browser, name in
            guard let self else { return [] }
            return self.config.graph.chains(toBrowser: browser, appNamed: name) { alias in
                self.appIndex.entry(named: alias)?.bundleID == browser.bundleID
            }
        }
        searcher.chainProblem = { [weak self] letters in self?.chainProblem(letters) }
        // No `self? … ??` here: these return nil on SUCCESS, and optional
        // chaining would flatten that nil into the error fallback.
        searcher.addToGraph = { [weak self] letters, entry, profile in
            guard let self else { return "lodestar is shutting down" }
            guard let profile else { return self.addAppToGraph(letters, entry: entry) }
            return self.addTargetToGraph(letters, target: profile.reference)
        }
        searcher.removeFromGraph = { [weak self] letters in
            guard let self else { return "lodestar is shutting down" }
            return self.removeChainFromGraph(letters)
        }
        // The history opens off the main thread: the strip says so until it has.
        clipboardController = ClipboardController(store: ClipboardStore(vault: vault))
        // The board is read by the clipboard reader, an XPC service in the
        // bundle (PasteboardReader), so a copy that makes the read wait
        // never holds the key tap.
        if !TestRun.active {
            clipboardController.reader = XPCPasteboardReader(boardName: SystemEvents.pasteboard.name.rawValue)
        }
        launchStages.enter("clipboard handover")
        clipboardController.sweepHandover()
        clipboardController.flash = { [weak self] text in self?.hud.flash(text) }
        clipboardController.excludedApps = config.clipboardExcludedApps
        clipboardController.excludedPatterns = config.clipboardExcludePatterns
        clipboardController.maxBytes = config.clipboardMaxBytes
        clipboardController.saveFolder = config.clipboardSaveFolder
        clipboardController.setEnabled(config.clipboardEnabled)

        webBar = WebBarController()
        webBar.config = config
        webBar.mostRecentProfile = { [weak self] in self?.mostRecentBrowserProfile() }
        webBar.recentProfile = { [weak self] browser in self?.mostRecentBrowserProfile(in: browser) }
        webBar.performApp = { [weak self] url, bundleID, name, beside, row in
            self?.actions.openWeb(url: url, app: bundleID, name: name, beside: beside, row: row)
        }
        webBar.browsers = {
            // A browser whose profiles cannot be read right now is offered
            // as it is, rather than as profiles that would not open.
            let filled = BrowserProfiles.withBrowsers(WebContext())
            return (filled.installed, filled.unreadable, filled.browserKeys)
        }
        webBar.refreshBrowsers = { InstalledBrowsers.shared.refresh() }
        webBar.perform = { [weak self] url, profile, beside, row in
            self?.actions.openWeb(url: url, profile: profile, beside: beside, row: row)
        }
        // Returns nil on SUCCESS, so no optional chaining here either.
        webBar.addLink = { [weak self] name, url, profileKey in
            guard let self else { return "lodestar is shutting down" }
            return self.addWebLink(name: name, url: url, profileKey: profileKey)
        }
        webBar.removeLink = { [weak self] name in
            guard let self else { return "lodestar is shutting down" }
            return self.removeWebLink(name: name)
        }
        webBar.addRoute = { [weak self] pattern, profileKey in
            guard let self else { return "lodestar is shutting down" }
            return self.addWebRoute(pattern: pattern, profileKey: profileKey)
        }
        webBar.removeRoute = { [weak self] pattern in
            guard let self else { return "lodestar is shutting down" }
            return self.removeWebRoute(pattern: pattern)
        }
        let selectController = SelectController(model: model)
        selectController.flash = { [weak self] text in self?.hud.flash(text) }
        selectController.observations = observationStore
        let editor = EditorController()
        editor.flash = { [weak self] text in self?.hud.flash(text) }
        editor.observations = observationStore
        selectController.editor = editor
        editorController = editor
        // Asked before anything is read: the card, answered by lode lode
        // and lode ⌫ or the mouse. A coach chip on the glass steps aside
        // the recorded way, so it never thinks it is still showing.
        editorConsent.present = { [weak self] sentence, detail, rows in
            guard let self else { return }
            if self.hud.owner == .coach { self.hud.hide() }
            self.hud.showVoice(sentence: sentence, detail: detail, rows: rows, owner: .coach, tag: EditorConsent.tag)
        }
        editorConsent.isShowing = { [weak self] in self?.hud.voiceTag == EditorConsent.tag }
        editorConsent.clear = { [weak self] in self?.hud.hide() }
        editorConsent.accepted = { [weak self] in
            guard let self else { return }
            self.store.setEditorConsent(Moment.now.date)
            Log.info("editor", ["consent": "accepted"])
            self.applyEditor(self.config)
        }
        editorConsent.declined = { [weak self] in
            Log.info("editor", ["consent": "declined"])
            self?.setEditorEnabled(false, flash: "The editor stays off")
        }
        // The draft's models, asked after its first take on this Mac: the
        // take itself needs nothing fetched (Apple's recognizer hears it),
        // and turning the draft on is agreeing to the models, so a decline
        // turns it back off.
        draftConsent.present = { [weak self] sentence, detail, rows in
            guard let self else { return }
            if self.hud.owner == .coach { self.hud.hide() }
            self.hud.showVoice(sentence: sentence, detail: detail, rows: rows, owner: .coach, tag: EditorConsent.draftTag)
        }
        draftConsent.isShowing = { [weak self] in self?.hud.voiceTag == EditorConsent.draftTag }
        draftConsent.clear = { [weak self] in self?.hud.hide() }
        draftConsent.accepted = { [weak self] in
            guard let self else { return }
            self.store.setDraftModelsConsent(Moment.now.date)
            Log.info("draft", ["models": "accepted"])
            self.earHost.fetchNow()
        }
        draftConsent.declined = { [weak self] in
            Log.info("draft", ["models": "declined"])
            self?.setGesture("draft", on: false, flash: "The draft stays off")
        }
        // The model's files, fetched in the background once the editor
        // runs. Whole, the other models' files go, the editor starts asking
        // it, and the hand is told once.
        editorDownload.changed = { [weak self] in
            guard let self else { return }
            // Progress redraws Settings at most every two seconds; a change
            // of state (waiting, checking, failed) at once.
            if case .downloading = self.editorDownload.state,
               self.lastSettingsProgress.map({ $0.secondsElapsed < 2 }) ?? false { return }
            self.lastSettingsProgress = ContinuousClock.now
            self.settings.machineStateChanged()
        }
        editorDownload.finished = { [weak self] engine in
            EditorModels.removeAll(except: engine,
                                   alsoKeeping: Set([self?.earHost.wantedCleanup?.manifest.folder].compactMap { $0 }))
            self?.editorController?.refreshModel()
            if let self { self.applyEditor(self.config) }
            self?.hud.flash("✓ The \(engine.name) model is ready\nGrammar is marked as you type")
        }
        let scroller = ScrollController(model: model)
        scroller.latency = { [weak self] surface, seconds in
            self?.observationStore?.latency(surface: surface, seconds: seconds)
        }
        let speech = AnalyzerSpeechSession()
        let draft = DraftController(speech: speech)
        draft.flash = { [weak self] text in self?.hud.flash(text) }
        draft.observations = observationStore
        draft.words = config.draftWords
        draft.codeRepository = { RepoNames.repository(pid: $0.pid, bundleID: $0.bundleID) }
        // The settling ear: chosen by tier, loaded when dictation starts.
        earHost.configure(config.draftModel)
        // Nemotron hears in place of Apple's recognizer once it is warm.
        speech.live = { [weak self] in self?.earHost.live }
        draft.earContext = toldWords(config)
        draft.onNamesUsed = { [weak self] terms in self?.recentWords.touch(terms) }
        draft.onListen = { [weak self, weak draft] in
            guard let self, let draft else { return }
            draft.ear = self.earHost.ear
            draft.backgroundEar = self.earHost.backgroundEar
            self.refreshToldWords()
            self.earHost.warm()
        }
        draft.onClosed = { [weak self] in
            guard let self else { return }
            self.earHost.rest()
            self.askDraftConsentWhenClear(after: 1)
        }
        earHost.mayFetch = { [weak self] in self?.store.draftModelsConsented ?? false }
        // An ear that was cold when the words were said hears them once it
        // is in, if the draft is still open.
        earHost.loaded = { [weak draft] in draft?.earLoaded() }
        draft.journal = DictationJournal.forThisBuild()
        earHost.editorFetching = { [weak self] in self?.editorDownload.engine.flatMap(EditorManifest.forEngine) }
        earHost.sharesEditor = { [weak self] model in
            guard let self, self.config.editorEnabled, self.store.editorConsented else { return false }
            return self.editorController?.engine == model.editorEngine
        }
        earHost.prepareShared = { [weak self] in
            guard let proofreader = self?.editorController?.proofreader else { return }
            Task { await proofreader.prepare() }
        }
        earHost.cleanupChanged = { [weak self] in
            guard let self else { return }
            self.wireIntent(self.config)
            self.pruneModels()
            self.settings.machineStateChanged()
        }
        earHost.ready = { [weak self] tier in
            self?.hud.flash("✓ Dictation's models are ready\nIt now hears each phrase again")
        }
        draft.editingStyle = config.draftEditingStyle
        draft.inputDevice = config.draftInput.isEmpty ? nil : config.draftInput
        draft.sounds = config.sounds
        draft.measuresVoice = config.observationsHealth
        draft.playback = PlaybackPause()
        // The in-flight stash: a crash mid-draft costs at most the last
        // half second of words, recovered at the next boot, whatever ended
        // the run: a clean close always clears it, so one left is a draft
        // cut off. It comes back as a clipboard card. Sealed under the clipboard ring, so it
        // is written only while the history's key is ready (a crash while the
        // history is unavailable recovers nothing), and read off the main thread.
        let clipboardStore = clipboardController.history
        // Words a draft left in flight come back the same way whenever they are
        // read: at launch, or later when the key they are sealed under returns.
        let restoreStranded: @Sendable (String) -> Void = { [weak self, weak draft, weak hud] stranded in
            DispatchQueue.main.async {
                // Whatever ended the last run: a clean close clears the
                // stash, so a stash at launch is a draft cut off.
                DraftRecovery.restore(stranded,
                                      keepCard: { self?.clipboardController?.keepRecovered($0) ?? false },
                                      pasteboard: { draft?.writePasteboard($0) },
                                      flash: { hud?.flash($0) })
            }
        }
        let stash = DraftStash(directory: Paths.data, ring: vault.ring(.clipboard),
                               allowed: { [clipboardStore] in clipboardStore.sealing.withLock { $0 } },
                               handOver: restoreStranded)
        // Written off the main thread, in order: the tap lives on main,
        // and a disk that pauses must never hold a keystroke.
        let stashQueue = DispatchQueue(label: "com.vaccone.lodestar.draft-stash", qos: .utility)
        draft.stash = { text in
            stashQueue.async {
                if let text, !text.isEmpty {
                    stash.write(text)
                } else {
                    stash.clear()
                }
            }
        }
        // A compaction of the history retires the ring's old keys: the words
        // in flight are sealed again under the new one.
        clipboardStore.onCompacted = { stashQueue.async { stash.reseal() } }
        stashKeyMayHaveReturned = { stashQueue.async { stash.keyMayHaveReturned() } }
        stashQueue.async {
            let found = stash.recover()
            // Sealed and the key cannot be asked for: left where it is, and
            // read again whenever the key may be back (`keyMayHaveReturned`).
            if found != .unavailable { stash.clear() }
            switch found {
            case .text(let stranded):
                restoreStranded(stranded)
            case .unavailable:
                Log.warning("draft: words were in flight and are sealed; the keychain did not open, so they are kept until it does")
            default:
                break
            }
        }
        draft.chooseInput = { [weak self] name in
            guard let self else { return }
            let flash = name.map { "✓ microphone: \($0)" } ?? "✓ microphone: system default"
            if let problem = self.rewriteConfig(flash: flash, logged: "draft.input") { tree in
                guard let updated = Json.setting(tree, path: ["draft", "input"],
                                                 to: .string(name ?? "")) else {
                    throw Config.EditError.unparsed("draft.input")
                }
                return updated
            } {
                self.hud.flash("✕ \(problem)")
            }
        }
        // The model is loaded at boot only once the grant exists; the
        // first `lode .` asks for it, and every launch after pays nothing.
        if AVCaptureDevicePermission.granted {
            // After the tap is up: building the audio engine costs the main
            // thread a second, and the first gesture must not wait on it.
            onMain(after: .seconds(3)) { [weak draft] in draft?.warmSpeech() }
        }
        draftController = draft
        let commandsBar = CommandsBarController()
        engine = HotkeyEngine(config: config, actions: actions, hud: hud, searcher: searcher,
                              webBar: webBar, commandsBar: commandsBar,
                              scroller: scroller,
                              select: selectController,
                              clipboard: clipboardController,
                              draft: draft)

        // The editor inside the draft: the same model, the same words, its
        // marks drawn by the draft, lode ⇥ letters them while it is open.
        if let editor = editorController {
            let inDraft = DraftEditor(proofreader: editor.proofreader)
            inDraft.observations = observationStore
            SurfaceWiring.wireEditors(engine: engine, draft: draft, app: editor, inDraft: inDraft) { [weak self] word in
                self?.recentWords.touch([word])
                self?.editorLearn(path: ["draft", "words", word], flash: "✓ \(word) is one of your words now")
            }
            draftEditor = inDraft
        }
        // Both editors exist now: the config applies to them together.
        applyEditor(config)

        engine.observations = observationStore
        engine.roads = roads
        scroller.observations = observationStore

        // The hands' pulse: keys from the main tap, clicks and scroll
        // bursts from its own listen-only tap. Gated by both switches —
        // health watches more than Lodestar's gestures, so it answers to
        // its own config line as well as the master.
        health.observations = observationStore
        health.roads = roads
        engine.onHumanKey = { [weak self] backspace, autorepeat, at in
            self?.health.noteKey(backspace: backspace, autorepeat: autorepeat, at: at)
        }
        engine.onHumanKeyHold = { [weak self] seconds in
            self?.health.noteHold(seconds)
        }
        engine.onHumanPressMatch = { [weak self] press, keycode, stamp in
            self?.health.notePress(press, match: (keycode, stamp))
            self?.stand.keyPressed()
            // A flash that needs you goes at your next key, after the tap
            // has let the key go.
            OffTap.run { self?.hud.keyStruck() }
        }
        engine.onStampJitter = { [weak self] seconds in self?.health.noteJitter(seconds) }
        engine.onTapReset = { [weak self] in self?.health.noteTapReset() }
        // When the tap could not see: an outage learned of afterwards, and
        // a tap lost until the watchdog has it back.
        engine.onTapOutage = { [weak self] from, to in
            self?.health.noteBlind(.tapOff, from: from, to: to, startBound: true)
        }
        engine.onTapLost = { [weak self] kind, since in
            self?.health.noteBlindBegan(kind, at: since, startBound: true)
        }
        engine.onTapRestored = { [weak self] at in
            self?.health.noteBlindEnded(.untrusted, at: at)
            self?.health.noteBlindEnded(.tapOff, at: at)
        }
        health.context = { [weak draft] in
            let front = NSWorkspace.shared.frontmostApplication
            return HealthMonitor.WindowContext(
                app: front?.localizedName,
                category: front.map(AppCategories.of),
                dictation: draft?.isOpen ?? false)
        }
        health.setEnabled(loaded.observationsHealth)
        health.setFingerMap(loaded.fingerMap)

        // The coach: decisions in LodestarCore, this wiring is the coat.
        coach = CoachController()
        coach.observations = observationStore
        // The coach reads what observations keep: with them off it has
        // nothing true to say, so it stands down whatever its own switch.
        coach.enabled = loaded.coachEnabled && loaded.logbookEnabled
        coach.contextInputs = { [weak self] in
            guard let self else { return nil }
            // Observed profile identity → the reference a route would
            // store. The identity IS the reference now; the map survives
            // to fold casing.
            let identityToKey = Dictionary(self.config.browserProfiles.map {
                ($0.value.reference, $0.value.reference)
            }, uniquingKeysWith: { first, _ in first })
            return (observations: self.observationStore.observations,
                    leaves: self.config.graph.leaves().map {
                        Advisor.Leaf(chain: $0.chain, label: $0.target.label,
                                     value: $0.target.configValue)
                    },
                    webRoutes: self.config.webRoutes,
                    profileKeys: identityToKey,
                    meetingsEnabled: self.config.meetingsEnabled,
                    breathPaths: self.store.state.breaths.map(\.path),
                    breaths: self.store.state.breaths.map {
                        Advisor.Breath(path: $0.path,
                                               apps: $0.members.map(\.appName))
                    })
        }
        coach.applyEdit = { [weak self] edit in
            guard let self else { return "lodestar is shutting down" }
            // Who wrote it, for the config's history: named on each write
            // the coach makes, so nothing it leaves behind names the next.
            let coach = "The coach"
            switch edit {
            case .bindTarget(let chain, let target):
                return self.addTargetToGraph(chain, target: target, source: coach)
            case .removeChain(let chain):
                return self.removeChainFromGraph(chain, source: coach)
            case .supersede(let old, let new, let target):
                return self.supersedeInGraph(old: old, new: new, target: target, source: coach)
            case .addRoute(let pattern, let profileKey):
                return self.addWebRoute(pattern: pattern, profileKey: profileKey, source: coach)
            case .enableMeetings:
                // Exactly one config line, honoring the coach's contract.
                // The meetings controller notices enabled-but-unauthorized
                // on the reload and runs its own prime-then-prompt.
                return self.setMeetingsEnabled(true, source: coach)
            case .composeBreath(let apps, let path):
                // State, not config: the pair arranges side by side and
                // the layout saves at the address. The flash it earns is
                // its own — nothing here reloads the config.
                return self.actions.composeBreath(apps: apps, path: path)
            case .closeRoad(let app, let chain):
                // A ledger fact, not a write: the accepted entry the coach
                // records next is the closure, and `Coach.roadClosed`
                // reads it back until the address's curve bends.
                let keys = (["lode"] + chain).map { "[\($0)]" }.joined()
                self.hud.flash("✓ The launcher asks twice for \(app)\nUntil \(keys) is in your hands")
                return nil
            }
        }
        // Everything the engine, the glass, and the coach say to each other
        // is wired in `SurfaceWiring`, once, with the scenario harness on
        // it. Every voice on the floor shares the lode-lode grammar, so the
        // floor has one owner at a time: walk, then meeting, then the link
        // chip, then the coach. An assent can only ever mean one thing.
        hud.appIcon = { [weak self] name in self?.actions.icon(forAppNamed: name) }
        SurfaceWiring.wire(engine: engine, hud: hud, coach: coach, voices: [
            Voice(assent: { [weak self] in
                      guard let self, self.walk.cardVisible else { return false }
                      self.walk.assent()
                      return true
                  },
                  dismiss: { [weak self] in self?.walk.pass() ?? false }),
            // The editor's question is the hand's own doing (it just
            // turned the editor on), so it answers before any offer.
            Voice(assent: { [weak self] in self?.editorConsent.assent() ?? false },
                  dismiss: { [weak self] in self?.editorConsent.dismiss() ?? false }),
            Voice(assent: { [weak self] in self?.draftConsent.assent() ?? false },
                  dismiss: { [weak self] in self?.draftConsent.dismiss() ?? false }),
            Voice(assent: { [weak self] in self?.meetings.join() ?? false },
                  dismiss: { [weak self] in self?.meetings.dismiss() ?? false }),
            Voice(assent: { [weak self] in self?.linkChip.take() ?? false },
                  dismiss: { [weak self] in self?.linkChip.dismiss() ?? false }),
        ])
        coach.standingSinceFor = { [weak self] id in
            self?.store.coachStandingSince(id) ?? Moment.now.date
        }
        // A link you just clicked outranks a suggestion about links in
        // general: the chip is answering a thing the hand did seconds ago,
        // and the coach can wait the minute out.
        //
        // Both also yield to a call. The rule is that Lodestar holds what
        // it *initiates* and never what you asked for: an offer waits, a
        // placement you set in motion by clicking a link still happens, and
        // the meeting chip itself is exempt because it is the one surface
        // that is about the meeting.
        coach.suppressed = { [weak self] in
            guard let self else { return false }
            return self.walk.isUp || self.meetings.chipVisible || self.linkChip.isUp
                || self.presenting.isOn
        }
        meetings.suppressed = { [weak self] in self?.walk.isUp ?? false }
        linkChip.suppressed = { [weak self] in
            guard let self else { return false }
            return self.walk.isUp || self.meetings.chipVisible || self.presenting.isOn
        }
        presenting.meetingInProgress = { [weak self] in self?.meetings.inProgress ?? false }
        wireStand()
        wireSecureInput()
        // Suppression only gates what has not been drawn yet. A chip already
        // standing when the call starts has to be told to go, or the one
        // case this exists for — you join, and the suggestion from four
        // minutes ago is still sitting on the shared screen — is the one it
        // misses. Unrecorded on purpose: nobody declined anything.
        presenting.onChange = { [weak self] on in
            guard on, let self else { return }
            self.coach.surfaceClaimed()
            self.linkChip.hide()
        }
        presenting.start()
        // The coach and the link chip live on separate panels, so a coach
        // chip already standing has to be told to go — the same debt the
        // meeting chip pays through `onChipShown`.
        linkChip.onShown = { [weak self] in self?.coach.surfaceClaimed() }
        actions.onLinkHeld = { [weak self] target in
            guard let self else { return }
            // Bound per showing, because the destination is per link.
            self.linkChip.summon = { [weak self] in
                self?.actions?.summon(target, beside: false, via: .other)
            }
            self.linkChip.show(destination: target.label,
                               icon: self.icon(for: target))
        }
        actions.onLinkSpent = { [weak self] in self?.linkChip.hide() }
        // The opening pill rides the lenses' pill. It only comes down if
        // it is still the one standing: a lens entered mid-launch owns it.
        actions.onOpening = { [weak self] name, icon in
            self?.engine.pill.show(.init(mode: .opening, app: name, icon: icon,
                                         listening: false, text: nil))
        }
        actions.onOpened = { [weak self] in
            guard let pill = self?.engine.pill, pill.state?.mode == .opening else { return }
            pill.hide()
        }
        engine.walkSignal = { [weak self] signal in self?.walk.notice(signal) }
        actions.walkPick = { [weak self] in self?.walk.notice(.launcherPick) }
        actions.coachBoundary = { [weak self] app in self?.coach.noteBoundary(app: app) }
        actions.coachWebOpen = { [weak self] host in self?.coach.noteWebOpen(host: host) }
        // First pass once the boot dust settles; boundaries keep it fresh.
        coach.scheduleRefresh(after: 120)
        #if DEBUG
        armCoachDemoIfRequested()
        #endif

        // Opened last, after every piece a verb can reach exists. The
        // handler is built per request from the live references rather than
        // captured once, so a config reload is visible to the next verb.
        control.handle = { [weak self] arguments in
            guard let self, self.actions != nil else {
                return ["ok": false, "error": "lodestar is still starting up"]
            }
            return ControlVerbs(actions: self.actions, appIndex: self.appIndex,
                                model: self.model, layout: self.layout,
                                parking: self.parking,
                                config: { self.config },
                                mostRecentProfile: { self.mostRecentBrowserProfile() },
                                presenting: { self.presenting.isOn },
                                draft: { self.draftController }).run(arguments)
        }
        // `lodestar transcribe`: answered once dictation's ear has heard
        // the file, with dictation's list of names.
        control.handleLater = { [weak self] arguments, reply in
            guard case .success(.transcribe(let path, let names)) = ControlParse.parse(arguments) else { return false }
            guard let self else { reply(["ok": false, "error": "lodestar is still starting up"]); return true }
            let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
            let samples: [Float]
            do { samples = try Transcribe.samples(of: url) } catch {
                reply(["ok": false, "error": "\(error)"])
                return true
            }
            let context = Transcribe.names(names, dictation: self.toldWords(self.config))
            let began = ContinuousClock.now
            self.earHost.hear(samples, context: context) { result in
                switch result {
                case .success(let heard):
                    reply(Transcribe.answer(heard.heard, ear: heard.ear, seconds: began.secondsElapsed))
                case .failure(let error):
                    reply(["ok": false, "error": "\(error)"])
                }
            }
            return true
        }
        launchStages.enter("control and windows")
        control.start()
        model.start()
        layout.reconcileDisplays() // learn the connected monitors' identities
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            // Reconfigurations arrive in bursts; act once they settle.
            guard let self else { return }
            self.displayReconcile.settle(for: self, after: .seconds(1)) { $0.layout.reconcileDisplays() }
        }
        if config.showMenuBar { createStatusItem() }
        watchAppIcon()
        actions.revealLodestar = { [weak self] in self?.revealMenuBar() }
        engine.onExcludeApp = { [weak self] bundleID in self?.excludeAppFromClipboard(bundleID) }
        launchStages.enter("signals and login item")
        installSignalHandler()

        ConfigDoctor.emitSchema()
        startConfigWatch()
        reconcileLoginItem()

        // The updater runs regardless of trust — an install stuck at the
        // Accessibility prompt still deserves fixes.
        updater = UpdateController()
        updater.enabled = config.autoUpdate
        updater.channel = config.channel
        // Quiet means nobody at the keys and nobody on a call. Lode gestures
        // alone set it before, so ten minutes of plain typing, or a long
        // call, read as away and the swap restarted the app under the hand.
        updater.engineQuiet = { [weak self] in
            guard let self else { return false }
            return self.engine.isQuiet && !self.presenting.isOn
        }
        updater.lastActivity = { [weak self] in
            guard let self else { return Moment.now.date }
            let idle = CGEventSource.secondsSinceLastEventType(
                .hidSystemState, eventType: CGEventType(rawValue: ~0)!)
            return Updater.lastSignOfLife(engineActivity: self.engine.lastActivityAt,
                                          humanInput: self.engine.lastHumanInputAt,
                                          systemIdleSeconds: idle, now: Moment.now.date)
        }
        updater.flash = { [weak self] text in self?.hud.flash(text) }
        updater.agentState = { [weak self] in self?.agentJobState() ?? .unknown("the app is gone") }
        updater.voice = { [weak self] sentence, detail, mark, stands in
            self?.voice(sentence, detail: detail, mark: mark, stands: stands)
        }
        updater.lightMark = { [weak self] share in self?.hud.lightMark(share) }
        updater.requiresRouting = { [weak self] in self?.config.webHandleClicks ?? false }
        launchStages.enter("updater and settings")
        updater.start()
        installDailyCount()
        // A note left waiting by the last run is tried again once things have
        // settled, and then on the queue's schedule while any remain. Costs
        // nothing for a person who never wrote one.
        Task { [feedbackQueue] in await feedbackQueue.resume() }
        // Browser-role bookkeeping belongs to the bundle that can actually
        // hold the role. A `swift build` binary is not registered with
        // LaunchServices and will never be handed a link, but it still asks
        // "who answers for https?" and gets the *installed* app back — so it
        // sees a stranger holding the role, faithfully writes that stranger
        // down as your browser, and the stranger is us. That one dev-run
        // write is what put a loop in a real config. `reconcileLoginItem`
        // already refuses to touch the LaunchAgent for the same reason.
        if isInstalledBundle {
            rememberDefaultBrowser()
            adoptBrowserRoleIfNeeded()
            confirmClickRoutingHealthy()
        } else {
            Log.info("click", ["browser-role": "skipped — not running from the app bundle"])
        }
        installWalk()
        installMeetings()
        installSettings()
        settleEditingStyle()

        // Logged before the trust gate: a boot that waits for the grant
        // returns below, and its log should still say what the config and
        // the stores found.
        let allProblems = problems
            + ConfigDoctor.groundTruthProblems(config)
            + ConfigDoctor.semanticWarnings(config, appIndex: appIndex)
        for problem in allProblems {
            Log.error("config", ["problem": problem])
        }
        for warning in [store.bootWarning, clipboardController?.bootWarning].compactMap({ $0 }) {
            Log.warning("boot", ["warning": warning])
        }

        launchStages.enter("key tap")
        guard Permissions.isTrusted else {
            // A freshly installed bundle has its own TCC identity. Prompt,
            // then wake up on our own the moment the grant lands — no
            // relaunch dance.
            Log.error("not trusted for Accessibility — waiting for the grant")
            // The walk's door asks for this, with a button and instructions
            // that stay on screen beside the settings pane. Prompting here
            // too would race it, so the bare prompt is only for the boot
            // the walk is not coming to: a finished walk on a machine whose
            // grant was later revoked.
            if walk.isUp == false, store.walkCompletedVersion != nil {
                Permissions.requestIfNeeded()
                // The ask in the voice, with no key rows: until the grant
                // lands no key reaches Lodestar, and a cap that cannot be
                // pressed would be a lie. It stands until trust arrives,
                // when the ready note takes its place.
                hud.showVoice(sentence: Self.accessibilityNote, detail: Self.accessibilityDetail,
                              rows: [], owner: .flash)
            }
            launchStages.finish()
            trustPoll = onMain(every: .seconds(2.5), label: "accessibility.trust") { [weak self] in
                guard let self else { return true }
                guard Permissions.isTrusted else { return false }
                self.trustPoll = nil
                Log.info("accessibility granted — waking up")
                self.model.stop()
                self.model.start()
                // Made before trust, the wheel's tap could not be.
                self.reversedWheels.reconcile()
                if self.engine.start() {
                    self.flashReady("\(self.model.windows.count) windows tracked")
                }
                return true
            }
            return
        }
        if engine.start() {
            flashReady("\(model.windows.count) windows tracked, \(config.graph.children.count) graph roots")
        } else {
            hud.flash("⚠ Lodestar cannot hear the keyboard\nAllow it in Privacy & Security, under Accessibility")
        }
        launchStages.finish()
        stateWarningFlashed = store.bootWarning
        for warning in [store.bootWarning, clipboardController?.bootWarning].compactMap({ $0 }) {
            onMain(after: .seconds(3)) { [hud] in
                hud?.flash("⚠ \(warning)")
            }
        }
        if !allProblems.isEmpty {
            hud.flash("⚠ \(allProblems[0])" + (allProblems.count > 1 ? "\n\(allProblems.count - 1) more, listed by lodestar check" : ""))
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Quitting is not dying. The marker turns into a note that a
        // graceful shutdown began, before the unbounded work below: a
        // logout that kills the restore half-way used to read as a crash
        // at the next boot and run the recovery for nothing.
        if let text = try? String(contentsOf: Self.runMarker, encoding: .utf8),
           RunMarker.pid(in: text) == ProcessInfo.processInfo.processIdentifier {
            Log.attempt("quit: could not mark the run as quitting") {
                try RunMarker.quitting(pid: ProcessInfo.processInfo.processIdentifier).write(
                    to: Self.runMarker, atomically: true, encoding: .utf8)
            }
        }
        // A draft still open keeps its text on the pasteboard, as every
        // other exit does.
        draftController?.cancel(reason: "quit")
        // A quit is not a launch that failed to finish.
        do {
            try launchGuard?.markCleanExit()
        } catch {
            Log.error("launch guard: could not record the clean exit — \(error)")
        }
        // The door shuts first. Unparking below is seconds of AX work, and
        // a verb accepted during it would be answered by an instance on its
        // way out — worse than being told nobody is home, which is what a
        // closed socket says.
        control.stop()
        presenting.stop()
        // State first, unparking second. Restoring is unbounded AX work —
        // a second per unresponsive app — and a successor process that
        // starts reading while we are still in the middle of it must find
        // a state file that is already complete. The second save records
        // the emptied parking map when the restore does finish.
        if !Self.purged.withLock({ $0 }) {
            store?.save()
            health.quitting()
            health.flush()
            observationStore?.flush()
            clipboardController?.flushForQuit()
        }
        // The watchdog guards a running app, not one on its way out: past
        // eight seconds of restoring it would abort half-way, leave the
        // rest of the parked windows off screen, and launchd would start
        // the app the person just quit.
        watchdog.stop()
        Log.info("terminating: restoring parked windows")
        let restoreStarted = ContinuousClock.now
        actions?.restoreAllParked()
        Log.info("terminating: restored", ["ms": Int(restoreStarted.secondsElapsed * 1000)])
        if !Self.purged.withLock({ $0 }) { store?.save() } // flush any coalesced write before the process dies
        // Only clear the pid file while it is still ours — in a takeover
        // (manual reinstall or self-update) the successor has already
        // written its own pid, and deleting it would blind the update
        // watchdog into rolling back a healthy build.
        if let text = try? String(contentsOf: Self.pidFile, encoding: .utf8),
           Int32(text.trimmingCharacters(in: .whitespacesAndNewlines))
               == ProcessInfo.processInfo.processIdentifier {
            Log.attemptUnlessAbsent("quit: could not remove the pid file") {
                try FileManager.default.removeItem(at: Self.pidFile)
            }
        }
        if let text = try? String(contentsOf: Self.runMarker, encoding: .utf8),
           RunMarker.pid(in: text) == ProcessInfo.processInfo.processIdentifier {
            Log.attemptUnlessAbsent("quit: could not remove the run marker") {
                try FileManager.default.removeItem(at: Self.runMarker)
            }
        }
    }

    @objc private func checkForUpdates() {
        updater.check(force: true)
    }

    /// The menu asked for the parked suggestion: the cue wait is over.
    @objc private func presentCoachSuggestion() {
        coach?.presentParked()
    }

    #if DEBUG
    /// Debug builds only: `coach.demo-request` beside the observations
    /// arms a rehearsal — a synthetic offer, so the chip, both gestures,
    /// and the config write can be walked end to end before the first
    /// real finding exists. Checked at boot and at every reload, so
    /// re-arming is touch-the-flag and reload. The file-as-a-flag is the
    /// clipboard's handshake, reused.
    private func armCoachDemoIfRequested() {
        let flag = Paths.data.appendingPathComponent("coach.demo-request")
        guard FileManager.default.fileExists(atPath: flag.path) else { return }
        Log.attemptUnlessAbsent("coach: could not remove the demo request") { try FileManager.default.removeItem(at: flag) }
        let taken = Set(config.graph.leaves().compactMap { $0.chain.first })
        let free = "abcdefghijklmnopqrstuvwxyz".map(String.init).filter { !taken.contains($0) }
        for name in ["Calculator", "Preview", "Notes", "Music", "FaceTime"] {
            guard let entry = appIndex.entry(named: name) else { continue }
            let letters = name.lowercased().filter(\.isLetter).map(String.init)
            guard let slot = letters.first(where: { !taken.contains($0) }) ?? free.first
            else { continue }
            let rec = Recommendation(
                kind: .bind, target: entry.name.lowercased(),
                detail: "a rehearsal · this is how a real finding will arrive",
                secondsPerWeek: 42, probability: 0.97,
                evidence: ["synthetic, for the dress rehearsal"],
                edit: .bindTarget(chain: [slot], target: entry.name))
            coach.armDemo(rec)
            Log.info("coach", ["demo": "armed", "slot": slot, "app": entry.name])
            return
        }
        Log.error("coach: demo requested but no candidate app was installed")
    }
    #endif

    @objc private func sendFeedback() {
        feedback.show()
    }

    // MARK: - Status item

    private func createStatusItem() {
        guard statusItem == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = StatusIcon.idle
        statusItem = item
        engine.onChainActive = { [weak self] active in
            self?.statusItem?.button?.image = active ? StatusIcon.active : StatusIcon.idle
        }

        // Verbs only, and few. Preferences live in Settings, the config
        // file and the log are for an agent that knows where they are,
        // and the browser role is a switch in Settings. No ellipses: the
        // Mac's convention marks a verb that opens a window, and every
        // verb here does.
        let menu = NSMenu()
        let header = NSMenuItem(title: Self.menuHeader, action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        menu.addItem(.separator())
        menu.addItem(makeItem("How Lodestar Works", #selector(showWalk), key: ""))
        menu.addItem(makeItem("Settings", #selector(openSettingsWindow), key: ""))
        menu.addItem(makeItem("Check for Updates", #selector(checkForUpdates), key: ""))
        menu.addItem(makeItem("Send Feedback", #selector(sendFeedback), key: ""))
        // The coach's inbox of at most one: a suggestion whose moment was
        // missed parks here instead of being lost. Hidden when empty.
        let coachItem = makeItem("", #selector(presentCoachSuggestion), key: "")
        coachItem.isHidden = true
        coachSuggestionItem = coachItem
        menu.addItem(coachItem)
        menu.delegate = self
        menu.addItem(.separator())
        menu.addItem(makeItem("Quit Lodestar", #selector(quit), key: "q"))
        menu.addItem(makeItem("Uninstall Lodestar", #selector(uninstall), key: ""))
        item.menu = menu
    }

    /// The coach item reads its inbox each time the menu opens.
    func menuNeedsUpdate(_ menu: NSMenu) {
        guard let coachItem = coachSuggestionItem else { return }
        if let headline = coach?.parkedHeadline {
            coachItem.isHidden = false
            coachItem.title = "Coach: \(headline)"
        } else {
            coachItem.isHidden = true
        }
    }

    /// The running app's icon, where the system shows it (the Dock, ⌘⇥,
    /// Lodestar's own windows): the mark in International Orange, on clay by
    /// day and Slip at night. It wore the Mac's accent until the accent
    /// setting retired. The bundle's own icon cannot be redrawn after it is
    /// signed, which would cost the Accessibility grant; it follows the
    /// appearance on its own (packaging/Lodestar.icon).
    private func refreshAppIcon() {
        NSApp.effectiveAppearance.performAsCurrentDrawingAppearance {
            // The icon is drawn as it is at every hour: the brand's own
            // orange, not the one Eye comfort has calmed for the evening.
            NSApp.applicationIconImage = AppIconArt.current(dark: Tone.systemDark, accent: BarTheme.brandOrange)
        }
    }

    private func watchAppIcon() {
        Ceramic.followSystemAppearance()
        refreshAppIcon()
        // Light and dark: the system says so a beat before every window
        // has taken the new look.
        iconObservers.append(DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("AppleInterfaceThemeChangedNotification"), object: nil, queue: .main
        ) { [weak self] _ in
            onMain(after: .milliseconds(300)) { [weak self] in
                Ceramic.followSystemAppearance()
                self?.refreshAppIcon()
            }
        })
    }

    /// The plan, shown whole before anything is touched, in Lodestar's own
    /// room. Config, breaths and the clipboard stay unless the switch is on.
    private lazy var uninstallRoom: UninstallRoom = {
        let room = UninstallRoom()
        room.onUninstall = { [weak self] purge in
            Log.info("uninstall", ["from": "menu", "purge": purge])
            // The plan is slow main-thread work (a keychain that asks, the
            // permissions tool) and ends the process itself: the watchdog,
            // which aborts an app that does not answer, must not end it half-way.
            self?.watchdog.stop()
            let plan = UninstallPlan.live(purge: purge)
            // A purge removes the data and the keys that open it: a quit
            // that then saved would put sealed files back, under a key that
            // is gone.
            if purge { Self.purged.withLock { $0 = true } }
            var problems: [String] = []
            for step in plan.steps {
                Log.info("uninstall", ["step": step.name])
                for problem in step.run() {
                    Log.error("uninstall", ["step": step.name, "problem": problem])
                    problems.append(problem)
                }
            }
            if !problems.isEmpty {
                // The last step stops the agent and this process with it, so
                // what could not be done is said before, not after.
                let alert = NSAlert()
                alert.messageText = "Lodestar could not finish removing itself"
                alert.informativeText = problems.joined(separator: "\n\n")
                alert.addButton(withTitle: "OK")
                alert.runModal()
            }
            // The last step stops the agent, which is usually this process.
            NSApp.terminate(nil)
        }
        return room
    }()

    @objc private func uninstall() {
        uninstallRoom.show()
    }

    static func uninstallSummary(_ plan: UninstallPlan) -> String {
        let lines = plan.steps.map { "• \($0.name)" }
        let kept = plan.kept.isEmpty ? []
            : ["", "Everything Lodestar has kept stays, so a reinstall finds it: settings, "
               + "breaths, clipboard, observations, the health record and downloaded models, "
               + "with the keys in your login keychain that open the sealed ones."]
        return (lines + kept + ["", UninstallPlan.closing]).joined(separator: "\n")
    }

    private func removeStatusItem() {
        menuBarHideTimer?.invalidate()
        menuBarHideTimer = nil
        if let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
        }
        statusItem = nil
    }

    /// "Going to lodestar": with the menu bar hidden, materialize the status
    /// item for a minute — menu popped open, ready to use. Visible mode just
    /// pops the menu.
    private func revealMenuBar() {
        createStatusItem()
        menuBarHideTimer?.invalidate()
        menuBarHideTimer = nil
        if !config.showMenuBar {
            hud.flash("☰ Menu bar shown")
            menuBarHideTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: false) { [weak self] _ in
                guard let self, !self.config.showMenuBar else { return }
                self.removeStatusItem()
            }
        }
        onMain(after: .milliseconds(150)) { [weak self] in
            self?.statusItem?.button?.performClick(nil)
        }
        Log.info("menu-bar", ["action": "revealed", "temporary": !config.showMenuBar])
    }

    private func makeItem(_ title: String, _ action: Selector, key: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        return item
    }

    /// lowercased app name -> graph chain display ("proton mail" -> "E P"),
    /// shown as teaching chips in the searcher.
    private var graphAddressByApp: [String: [String]] = [:]

    private func rebuildGraphAddresses() {
        var map: [String: [String]] = [:]
        for (chain, target) in config.graph.leaves() {
            // A profile binding is an address for its browser's row: the
            // chip teaches the shortest way to some window of the app.
            let key: String
            switch target {
            case .app(let name): key = name.lowercased()
            case .browserProfile(let profile): key = profile.browser.appName.lowercased()
            }
            // Shortest chain wins; ties break on the sorted walk, so the
            // address an app shows is stable across launches.
            if map[key].map({ $0.count > chain.count }) ?? true {
                map[key] = chain
            }
        }
        graphAddressByApp = map
    }

    // MARK: - The walk

    private func installWalk() {
        walk.config = config
        walk.acceptGraph = { [weak self] proposals in
            self?.acceptStarterGraph(proposals)
        }
        walk.persistStep = { [weak self] step in self?.store.setWalkStep(step) }
        walk.persistDoor = { [weak self] door in self?.store.setWalkDoor(door) }
        walk.openDoor = { [weak self] door in self?.openWalkDoor(door) }
        walk.grammarOffer = { Self.walkGrammarOffer() }
        walk.describeEngine = { Self.walkEngineAnswer($0) }
        walk.chooseEngine = { [weak self] engine in self?.setEditorModel(engine) }
        walk.enableEditor = { [weak self] in self?.setEditorEnabled(true, flash: "✓ the editor is on") }
        // The Write, Keep and Speak walks each wait on one real moment:
        // a mark drawn and a fix taken, a copy kept, words landed.
        editorController?.onMarked = { [weak self] in self?.walk.notice(.editorMarked) }
        // A fix taken and words landed are also the day's use of Lodestar
        // for the daily count, when a hand was at the keys.
        editorController?.onFixed = { [weak self] in
            self?.walk.notice(.editorFixed)
            self?.dailyCount.used()
        }
        clipboardController.onCopied = { [weak self] in self?.walk.notice(.clipCopied) }
        draftController?.onLanded = { [weak self] in
            self?.walk.notice(.draftLanded)
            self?.dailyCount.used()
        }
        walk.markCompleted = { [weak self] in
            self?.store.markWalkCompleted(version: Lodestar.version)
        }
        // The curriculum: the coach asks, at a quiet boundary with nothing
        // standing, whether a lesson is due; the record answers from the
        // day Lodestar first ran and the verbs the hand has fired. The
        // card is the walk's own, so the floor rules are already right:
        // a lesson up silences the coach, as the walk does.
        walk.lessonCompleted = { [weak self] lesson in
            guard let self else { return }
            self.store.setCurriculumRecord(
                Curriculum.completed(self.store.curriculumRecords[lesson], at: Moment.now.date), for: lesson)
        }
        walk.lessonPassed = { [weak self] lesson in self?.billLesson(lesson) }
        coach.lessonDue = { [weak self] in
            // Whether a lesson was met is in the state: unknown, none is due.
            guard let self, self.store.isKnown else { return nil }
            let record = self.observationStore.observations
            // A door already walked through is not taught again: the
            // launcher to whoever chose Switch, the editor to anyone who
            // has it on.
            var settled: Set<Curriculum.Lesson> = []
            if self.store.walkDoor == .switcher { settled.insert(.launcher) }
            if self.config.editorEnabled { settled.insert(.editor) }
            // Spaced against everything the coach has asked, not only the
            // other lessons: two days of quiet means two days of quiet.
            let lastCoachOffer = record.ledger.map(\.lastOfferedAt)
                .filter { $0 != .distantPast }.max()
            return Curriculum.next(now: Moment.now.date, since: record.since,
                                   verbsLastUsed: record.verbsLastUsed ?? [:],
                                   records: self.store.curriculumRecords,
                                   walkDone: self.store.walkCompletedVersion != nil,
                                   settled: settled, lastCoachOffer: lastCoachOffer)
        }
        coach.showLesson = { [weak self] lesson in
            guard let self else { return }
            self.lessonAwaitingBill = lesson
            self.walk.showLesson(lesson)
            onMain(after: .seconds(Coach.seenSeconds)) { [weak self] in
                guard let self, self.walk.showingLesson == lesson else { return }
                self.billLesson(lesson)
            }
        }

        // Once, until it is finished: an unfinished walk resumes on the
        // next boot rather than restarting, and a completed one never comes
        // back on its own — only through the menu. Deliberately not keyed
        // to the old deck's flag: everyone sees the walk once, because what
        // the deck taught was not this. Suppressed for the boot right after
        // an update, which arrives while you are idle: a launch that opens
        // a tutorial over whatever you were doing, because a version number
        // changed rather than because anybody asked, is the wrong surprise.
        // Not while the state is unknown: an empty one has never seen the walk.
        guard store.isKnown, store.walkCompletedVersion == nil, !updater.justUpdated else { return }
        onMain(after: .milliseconds(1200)) { [weak self] in
            self?.showWalk()
        }
    }

    /// Spend a lesson's offer once per showing: when it stood long enough
    /// to be read, or when the hand answered it, whichever comes first.
    private func billLesson(_ lesson: Curriculum.Lesson) {
        guard lessonAwaitingBill == lesson else { return }
        lessonAwaitingBill = nil
        store.setCurriculumRecord(Curriculum.offered(store.curriculumRecords[lesson], at: Moment.now.date), for: lesson)
    }

    private func installMeetings() {
        meetings.observations = observationStore
        meetings.flash = { [weak self] text in self?.hud.flash(text) }
        meetings.onChipShown = { [weak self] in self?.coach.surfaceClaimed() }
        meetings.openWeb = { [weak self] url, profile in
            self?.actions.openWeb(url: url, profile: profile, beside: false)
        }
        meetings.resolveWeb = { [weak self] url in
            guard let self else { return nil }
            let context = BrowserProfiles.withBrowsers(WebContext(config: self.config,
                                                                  mostRecent: self.mostRecentBrowserProfile()))
            // A default with no profile to open goes to the browser as a
            // clicked link does: no profile, and the join takes that road.
            guard case .profile(let resolution) = context.destination(pinned: nil, routedOn: url) else { return nil }
            return (resolution.profile, resolution.source.label)
        }
        meetings.setEnabled = { [weak self] enabled in self?.setMeetingsEnabled(enabled) }
        meetings.loadSpent = { [weak self] in self?.store.meetingSpent ?? [] }
        meetings.saveSpent = { [weak self] spent in self?.store.setMeetingSpent(spent) }
        meetings.config = config
    }

    /// The one config line both doors write. The controller reconciles
    /// intent with authorization on the reload this triggers.
    private func setMeetingsEnabled(_ enabled: Bool, source: String = "Lodestar") -> String? {
        rewriteConfig(flash: enabled ? "✓ meetings on" : "✓ meetings off",
                      logged: "meetings.enabled \(enabled)", source: source) { tree in
            guard let updated = Json.setting(tree, path: ["meetings", "enabled"],
                                             to: .bool(enabled)) else {
                throw Config.EditError.unparsed("meetings.enabled")
            }
            return updated
        }
    }

    // MARK: - The facts about you

    /// The facts about you, sealed with the health record (`PersonKeeper`).
    private lazy var personKeeper: PersonKeeper = {
        let keeper = PersonKeeper(ring: vault.ring(.health))
        keeper.changed = { [weak self] in
            guard let self else { return }
            self.settings.config = self.config
        }
        keeper.flash = { [weak self] line in self?.hud.flash(line) }
        keeper.stripConfig = { [weak self] in
            guard let self else { return "lodestar is shutting down" }
            return self.rewriteConfig(flash: "", logged: "health: the facts about you moved to the sealed record") { tree in
                Person.configPaths.reduce(tree) { ConfigHistory.applying(nil, at: $1, to: $0) }
            }
        }
        return keeper
    }()

    /// Main. The facts as the launch read them, once the keys settled.
    private func personRead(_ read: PersonFile.Read, scrubbed: Int) {
        if scrubbed > 0 {
            Log.info("health: the config history no longer holds the facts about you", ["entries": scrubbed])
        }
        personKeeper.read(read)
        movePersonOutOfConfig()
    }

    private func movePersonOutOfConfig() {
        personKeeper.moveOutOfConfig(born: config.healthBorn, hand: config.healthHand)
    }

    private func forgetPerson() {
        personKeeper.forget()
    }

    private func installSettings() {
        settings.config = config
        settings.apply = { [weak self] dottedPath, value in
            guard let self else { return "lodestar is shutting down" }
            // A fact about you is sealed with the health record, never a
            // config line.
            if Person.paths.contains(dottedPath) {
                return self.personKeeper.set(dottedPath, to: value, healthOn: self.config.observationsHealth)
            }
            // The clicks toggle is a state machine wearing a switch:
            // turning it on has to *take* the browser role, and off has
            // to give it back — the same doors the menu item opens. A raw
            // config write here would claim a role macOS never granted.
            // Only when the role already matches is this the documented
            // pass-through switch, which is an ordinary write.
            if dottedPath == "web.clicks.enabled", let wanted = value.bool,
               wanted != self.holdsBrowserRole() {
                wanted ? self.becomeDefaultBrowser() : self.standDownAsBrowser()
                // When macOS sends the user to its picker instead, nothing
                // was written — re-render so the switch shows reality, not
                // the click.
                self.settings.config = self.config
                return nil
            }
            let path = dottedPath.split(separator: ".").map(String.init)
            return self.rewriteConfig(flash: "✓ \(dottedPath)",
                                      logged: "settings \(dottedPath)", source: "Settings") { tree in
                guard let updated = Json.setting(tree, path: path, to: value) else {
                    throw Config.EditError.unparsed(dottedPath)
                }
                return updated
            }
        }
        settings.applyEntries = { [weak self] removals, sets in
            guard let self else { return "lodestar is shutting down" }
            // The flash and the log name the table, never the entry: a
            // route pattern or a link's key is the user's business, and
            // the log is paste-able.
            let tables = Set((removals + sets.map(\.0)).map {
                $0.dropLast().joined(separator: ".")
            }).sorted().joined(separator: " ")
            return self.rewriteConfig(flash: "✓ \(tables)",
                                      logged: "settings \(tables)", source: "Settings") { tree in
                var out = tree
                for path in removals { out = Json.removingEntry(out, path: path) }
                for (path, value) in sets {
                    guard let updated = Json.settingEntry(out, path: path, to: value) else {
                        throw Config.EditError.unparsed(path.dropLast().joined(separator: "."))
                    }
                    out = updated
                }
                return out
            }
        }
        // Switch's letters, edited as ⌘K edits them: the same checks on a
        // chain, the same writes, the same flash.
        settings.editLetters = { [weak self] remove, add in
            guard let self else { return "lodestar is shutting down" }
            if let remove { return self.removeChainFromGraph(remove) }
            if let add { return self.addTargetToGraph(add.letters, target: add.app) }
            return nil
        }
        settings.machineState = { [weak self] in
            var state = SettingsModel.MachineState()
            state.breaths = self?.store.state.breaths.count ?? 0
            state.person = self?.personKeeper.person
            state.healthWarning = Retention.healthWarning(in: Paths.data,
                                                          bound: self?.config.healthBytes ?? Retention.healthBytes)
            switch self?.vault.ring(.health).availability {
            case .paused(let why):
                state.healthKeyProblem = "Paused for this launch: \(why.words). Nothing is read, written or deleted; Lodestar tries again at the next launch"
            case .keyLost:
                state.healthKeyProblem = "The key that opens the health record is gone. Nothing is being recorded, and nothing has been deleted"
                state.healthKeyLost = true
            default:
                break
            }
            state.editorModels = self?.editorModelsLine() ?? ""
            state.draftModels = self?.draftModelsLine() ?? ""
            // As health or the wheels last read it, off the main thread: the
            // privacy service is never asked from here.
            state.inputMonitoring = (self?.reversedWheels.listenGranted ?? self?.health.listenGranted)
                .map { $0 ? "Granted" : "Not granted" } ?? "unknown"
            state.unitsInferred = ClipQuantity.System.regional().rawValue
            state.isDark = Tone.systemDark
            state.inputDevices = AudioInput.inputDevices().map(\.name)
            state.defaultInput = AudioInput.defaultInputName
            state.accessibility = Permissions.isTrusted ? "Granted" : "Not granted"
            state.screenRecording = CGPreflightScreenCaptureAccess()
                ? "Granted" : "Not asked yet"
            state.calendars = {
                switch self?.meetings.authorization {
                case .some(let status):
                    if #available(macOS 14.0, *), status == .fullAccess { return "Granted" }
                    if status == .authorized { return "Granted" }
                    if status == .notDetermined { return "Not asked yet" }
                    return "Denied"
                case nil: return "unknown"
                }
            }()
            state.browserRole = (self?.holdsBrowserRole() ?? false)
                ? "Lodestar holds the role now." : "Your browser holds the role."
            state.foundBrowsers = InstalledBrowsers.shared.browsers
            if case .app(let bundleID)? = self?.config.webDefault {
                state.defaultAppName = state.foundBrowsers.first { $0.bundleID == bundleID }?.name
                    ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
                        .map { FileManager.default.displayName(atPath: $0.path)
                            .replacingOccurrences(of: ".app", with: "") }
            }
            var detected: [SettingsModel.DetectedProfile] = []
            for browser in Browser.allCases {
                for name in BrowserProfiles.displayNames(for: browser) {
                    detected.append(SettingsModel.DetectedProfile(
                        browser: browser.rawValue, browserLabel: browser.label, name: name))
                }
            }
            state.detectedProfiles = detected
            state.browserAccess = BrowserProfiles.access()
            return state
        }
        // The boards the Keyboards page can speak for: every one attached
        // right now, and every one the config has declared keys for, so a
        // board left in a bag keeps its map on the page. Asked on every
        // render and never memoized — see the note at the call.
        settings.attachedKeyboards = { [weak self] in
            var keyboards = (self?.health.attachedKeyboards() ?? []).map {
                SettingsModel.Keyboard(id: $0.id, name: $0.name, builtIn: $0.builtIn, attached: true)
            }
            if let declared = self?.config.fingerMap.keyboards.keys {
                for id in declared.sorted() where !keyboards.contains(where: { $0.id == id }) {
                    keyboards.append(SettingsModel.Keyboard(id: id, name: id, builtIn: false, attached: false))
                }
            }
            return keyboards
        }
        // The sources the Mice group lists: asked on every render and by the
        // place's watch, for the same reason as the keyboards.
        settings.heardWheels = { [weak self] in self?.reversedWheels.sources() ?? [] }
        settings.litWheels = { [weak self] in self?.reversedWheels.lit ?? [] }
        settings.miceShowing = { [weak self] showing in self?.reversedWheels.setDiscovering(showing) }
        reversedWheels.changed = { [weak self] in
            guard let self else { return }
            self.settings.config = self.config
        }
        settings.problems = {
            let (loaded, loadProblems) = Config.load()
            return loadProblems + ConfigDoctor.groundTruthProblems(loaded)
        }
        settings.appDisplayName = { bundleID in
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
            else { return nil }
            return FileManager.default.displayName(atPath: url.path)
                .replacingOccurrences(of: ".app", with: "")
        }
        settings.appIcon = { bundleID in
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
                .map { NSWorkspace.shared.icon(forFile: $0.path) }
        }
        settings.calendarChoices = { [weak self] in
            self?.meetings.calendarNames() ?? []
        }
        settings.appChoices = {
            NSWorkspace.shared.runningApplications
                .filter { $0.activationPolicy == .regular }
                .compactMap { app in
                    guard let name = app.localizedName, let id = app.bundleIdentifier
                    else { return nil }
                    return (name: name, bundleID: id)
                }
                .sorted { $0.name < $1.name }
        }
        engine.onOpenSettings = { [weak self] place in self?.settings.toggle(place: place) }
        engine.chipScope = { [weak self] in
            guard let self else { return nil }
            if self.meetings.chipVisible { return "Routing" }
            if self.coach?.chipVisible == true { return "Wellbeing" }
            return nil
        }
        settings.perform = { [weak self] action in self?.performSettingsAction(action) }
        settings.ask = SettingsAsk.available ? { question, sections, done in
            SettingsAsk.answer(question, catalog: SettingsModel.askCatalog(sections),
                               choices: SettingsModel.askChoices(sections), completion: done)
        } : nil
        settings.undo = { [weak self] in self?.undoSettingsChange() ?? false }
        settings.redo = { [weak self] in self?.redoSettingsChange() ?? false }
        settings.dismissSheet = { [weak self] in self?.engine.dismissSheet() ?? false }
        engine.settingsUp = { [weak self] in self?.settings.isVisible ?? false }
    }

    /// The walk: thirty minutes without a break, then a cue at the next
    /// stopping point, in the coach's quiet. See `StandCue`.
    private func wireStand() {
        stand.enabled = { [weak self] in self?.config.standEnabled ?? false }
        stand.quiet = { [weak self] in
            guard let self, let coach = self.coach, let hud = self.hud else { return false }
            return coach.engineQuiet() && !coach.suppressed() && !coach.chipVisible
                && hud.owner == .none && !self.presenting.isOn && !CameraProbe.anyCameraRunning()
        }
        stand.draftOpen = { [weak self] in self?.draftController?.isOpen ?? false }
        stand.lastKeyAt = { [weak self] in self?.engine?.lastHumanInputAt ?? .distantPast }
        stand.show = { [weak self] sentence, detail, share in
            self?.hud.showVoice(sentence: sentence, detail: detail, rows: [], owner: .flash,
                                seconds: 8, mark: share)
        }
        stand.hide = { [weak self] sentence in
            guard let hud = self?.hud, hud.voiceSentence == sentence else { return }
            hud.hide()
        }
        stand.start()
    }

    /// Secure input left on by an app at the back: the held key, naming the
    /// app, since no gesture can arrive to be refused. See `SecureInputNotice`.
    /// It stands at the guide's home, so whatever the glass held there (a
    /// chip that asks for a key no one can press now) goes for it.
    private func wireSecureInput() {
        secureInput.show = { [weak self] holder, onClick in
            guard let self else { return }
            if hud.owner != SurfaceOwner.none { hud.hide() }
            heldKey.show(holder, onClick: onClick)
        }
        secureInput.hide = { [weak self] keysBack in
            guard let self, heldKey.standing else { return }
            if keysBack, hud.owner == SurfaceOwner.none { heldKey.keysBack() } else { heldKey.hide() }
        }
        secureInput.start()
    }

    @objc private func openSettingsWindow() {
        settings.open()
    }

    // MARK: - History and undo

    /// The history is written by `ConfigHistoryRecorder` from the store's
    /// stream of changes, off the main thread: every change, whoever made it,
    /// with the writer's own name for the ones that are ours (`Config.edit(source:)`
    /// from `rewriteConfig`) and "The file" for what arrived from outside.
    /// A change made here ends the redo chain, as everywhere else.
    private func configHistoryRecorded(_ recorded: ConfigHistoryRecorder.Recorded) {
        if recorded.source == "Settings" { redoGroups = [] }
    }

    /// Write a group of entries' old (or new) values back, as one write.
    private func revertConfig(_ entries: [ConfigHistory.Entry],
                              to side: KeyPath<ConfigHistory.Entry, ConfigValue?>,
                              flash: String, source: String) -> Bool {
        let side: ConfigHistory.Side = side == \ConfigHistory.Entry.old ? .old : .new
        let problem = rewriteConfig(flash: flash, logged: "history", source: source) { tree in
            ConfigHistory.restoring(entries, to: side, in: tree)
        }
        if let problem { hud.flash("✕ \(problem)") }
        return problem == nil
    }

    /// ⌘Z in Settings: the window's own last change not yet undone.
    private func undoSettingsChange() -> Bool {
        let entries = ConfigHistory.read()
        guard let last = entries.last(where: { $0.source == "Settings" && !undoneGroups.contains($0.group) })
        else { return false }
        let group = entries.filter { $0.group == last.group }
        guard revertConfig(group, to: \.old, flash: "↺ \(SettingsModel.historyTitle(last.path)) undone",
                           source: "Undo") else { return false }
        undoneGroups.insert(last.group)
        redoGroups.append(group)
        return true
    }

    /// ⇧⌘Z: the last undo, made again.
    private func redoSettingsChange() -> Bool {
        guard let group = redoGroups.popLast(), let first = group.first else { return false }
        guard revertConfig(group, to: \.new, flash: "↻ \(SettingsModel.historyTitle(first.path)) again",
                           source: "Redo") else { return false }
        undoneGroups.remove(first.group)
        return true
    }

    /// The last state warning the person was shown, so a late one is flashed once.
    private var stateWarningFlashed: String?

    /// Main. The state file was read after the boot stopped waiting for it, or
    /// was read again after a pause: what waited for it acts now. The parked
    /// windows of a session that ended badly are taken back (adopting is
    /// additive), the editor's consent is looked at again, and a warning that
    /// was not there at boot is said.
    private func stateSettled() {
        if store.isKnown {
            parking.adopt(store.parkedSpots)
            // A Mac that dictated before 0.57 already fetched the draft's
            // models, which is the yes the card would ask for.
            if !store.draftModelsConsented, earHost.hasSomeModel {
                store.setDraftModelsConsent(Moment.now.date)
            }
            applyEditor(config)
            settleEditingStyle()
            dailyCount.stateSettled()
        }
        if let warning = store.bootWarning, warning != stateWarningFlashed {
            stateWarningFlashed = warning
            hud.flash("⚠ \(warning)")
        }
    }

    /// Whether this Mac had run Lodestar before this launch.
    private var ranBefore = false

    /// The draft's editing style, settled once for a Mac that had run
    /// Lodestar before: it keeps Vim (`EditingStyleMigration`). Asked again
    /// when the state settles, if it was not known at boot.
    private func settleEditingStyle() {
        do {
            if try EditingStyleMigration.run(ranBefore: ranBefore, state: store) {
                Log.info("draft", ["editing-style": "vim, kept for a Mac that ran Lodestar before"])
                applyConfigReload(successFlash: "")
            }
        } catch {
            Log.error("draft", ["editing-style": "could not be settled", "error": "\(error)"])
        }
    }

    /// Main. The state of each key, once settled: said in the log once, and
    /// the record that was waiting is read.
    private func reportSealedRecord() {
        for name in [Vault.RingName.health, .logbook, .state] {
            let ring = vault.ring(name)
            Log.info("sealed: \(name.rawValue) key", ["state": "\(ring.availability)"])
        }
    }

    /// Main. The screen unlocked: a keychain that was only locked can be
    /// asked again (a refusal cannot). Asked off the main thread.
    /// The outline asks again after everything that can change its answer.
    /// The model's and the layout's callbacks each have one owner, so the
    /// outline rides behind whatever `Actions` already does with them.
    private func attachFocusOutline() {
        let outline = FocusOutlineSurface(model: model, layout: layout)
        focusOutline = outline
        let focus = model.onFocus, created = model.onCreated, destroyed = model.onDestroyed
        let changed = layout.onChange
        model.onFocus = { id in focus?(id); outline.refresh() }
        // The focus no longer known: the outline leaves the window it was on.
        model.onFocusLost = { outline.refresh() }
        model.onCreated = { id in created?(id); outline.refresh() }
        model.onDestroyed = { id in destroyed?(id); outline.refresh() }
        model.onFrameChanged = { _ in outline.refresh() }
        layout.onChange = { changed?(); outline.refresh() }
        layout.onPlaced = { _ in outline.refresh() }
    }

    private func keychainMayHaveUnlocked() {
        // The clipboard's own ring: a history paused for a locked keychain asks again.
        clipboardController?.keychainMayHaveUnlocked()
        // After it: the draft stash is sealed under that ring.
        stashKeyMayHaveReturned?()
        // The state file's own ring: a state paused for a locked keychain asks again.
        store?.retryIfPaused()
        guard vault.retry([.health, .logbook]) else { return }
        DispatchQueue.global(qos: .utility).async { [weak self, vault, observationStore, health] in
            vault.settle()
            DispatchQueue.main.async {
                observationStore?.resume()
                health.resume()
            }
            let migrated = (observationStore?.migrateLegacy() ?? RecordMigration()) + health.migrateLegacy()
            if migrated.files > 0 { Log.info("sealed: migration pass", ["sealed": migrated.files, "bytes": migrated.bytes]) }
            _ = self
        }
    }

    /// The verbs Settings rows carry that are not config writes.
    private func performSettingsAction(_ action: String) {
        let privacy = "x-apple.systempreferences:com.apple.preference.security?"
        switch action {
        case "open-accessibility":
            SystemEvents.open(URL(string: privacy + "Privacy_Accessibility")!)
        case "open-screen-recording":
            SystemEvents.open(URL(string: privacy + "Privacy_ScreenCapture")!)
        case "open-input-monitoring":
            SystemEvents.open(URL(string: privacy + "Privacy_ListenEvent")!)
        case "open-calendars":
            SystemEvents.open(URL(string: privacy + "Privacy_Calendars")!)
        case "open-files-and-folders":
            SystemEvents.open(URL(string: privacy + "Privacy_FilesAndFolders")!)
        case "clear-clipboard":
            clipboardController.clearHistory()
        case "delete-logbook":
            observationStore?.clearLogbook()
            hud.flash("✓ Logbook deleted")
        case "start-new-health":
            // The person's explicit choice after the key was lost: the sealed
            // files that nothing can open are moved (never deleted) into a
            // dated folder, and the next press makes a new key.
            health.forgetBuffered()
            forgetPerson()
            if let folder = vault.ring(.health).startNewRecord() {
                hud.flash("✓ New health record · the old files are in \(folder)")
            } else {
                hud.flash("✕ Could not start a new health record — nothing changed")
            }
            settings.config = config
        case "delete-health":
            forgetPerson()
            health.forgetBuffered()
            observationStore?.clearHealth()
            hud.flash("✓ Health record deleted")
        default:
            Log.error("settings", ["unknown action": action])
        }
    }

    @objc private func showWalk() {
        walk.config = config
        let unfinished = store.walkCompletedVersion == nil
        walk.show(resumeAt: unfinished ? store.walkStep : nil, door: unfinished ? store.walkDoor : nil)
    }

    /// The Write door, chosen: the editor on, reading spelling first. The
    /// welcome and the permission said what it reads and that nothing is
    /// kept, which is the consent the editor's own card would ask for.
    /// A closer model is offered once a fix has been taken.
    private func openWalkDoor(_ door: Walk.Door) {
        guard door == .write else { return }
        if !store.editorConsented { store.setEditorConsent(Moment.now.date) }
        guard !config.editorEnabled else { return }
        let noModel = config.editorModel.isEmpty
        if let problem = rewriteConfig(flash: "", logged: "editor.enabled", edit: { tree in
            guard var updated = Json.setting(tree, path: ["editor", "enabled"], to: .bool(true)) else {
                throw Config.EditError.unparsed("editor.enabled")
            }
            if noModel,
               let spelling = Json.setting(updated, path: ["editor", "model"], to: .string(EditorEngine.spelling.rawValue)) {
                updated = spelling
            }
            return updated
        }) {
            hud.flash("✕ \(problem)")
        }
    }

    /// The engine the Write walk offers after its first fix: the closest
    /// reader this Mac can run, or nothing when that is spelling alone.
    static func walkGrammarOffer() -> String? {
        let best = EditorEngine.resolved("")
        return best == .spelling ? nil : best.rawValue
    }

    /// The offer's answer, as the card says it.
    static func walkEngineAnswer(_ raw: String) -> String {
        guard let engine = EditorEngine(rawValue: raw) else { return raw }
        if let manifest = EditorManifest.forEngine(engine) {
            return String(format: "download %@, %.1f GB", engine.name, Double(manifest.total) / 1e9)
        }
        return "use \(engine.name), Apple's own model"
    }

    /// The editor's engine, written as Settings would write it.
    private func setEditorModel(_ engine: String) {
        if let problem = rewriteConfig(flash: "✓ the editor reads with \(engine)", logged: "editor.model", edit: { tree in
            guard let updated = Json.setting(tree, path: ["editor", "model"], to: .string(engine)) else {
                throw Config.EditError.unparsed("editor.model")
            }
            return updated
        }) {
            hud.flash("✕ \(problem)")
        }
    }


    /// The drafted graph, accepted. Written one address at a time through the
    /// same editor ⌘K uses, so what onboarding produces is indistinguishable
    /// from what a hand edit would have.
    private func acceptStarterGraph(_ proposals: [StarterGraph.Proposal]) -> String? {
        guard !proposals.isEmpty else { return nil }
        let shown = proposals.map(\.letter).joined(separator: " ")
        return rewriteConfig(flash: "✓ graph: \(shown)", logged: "starter graph \(proposals.count)") { tree in
            var updated = tree
            for proposal in proposals {
                updated = try GraphJsonEditor.addingPath([proposal.letter],
                                                         target: proposal.app, in: updated)
            }
            return updated
        }
    }

    // MARK: - Clicked links

    private func installClickHandler() {
        let handler = ClickHandler()
        handler.context = { [weak self] in
            WebContext(config: self?.config ?? Config(), mostRecent: nil)
        }
        handler.savedBrowser = { [weak self] in self?.config.webDefault.bundleID ?? "" }
        // The HUD is not up yet at install time, and a link is not worth
        // waiting for one; failures flash if there is anything to flash with.
        handler.flash = { [weak self] text in self?.hud?.flash(text) }
        handler.adoptIfUnconfigured = { [weak self] in self?.adoptBrowserRoleIfNeeded() }
        // The store does not exist yet at install time; the closure looks
        // it up per link, so early clicks simply go unobserved.
        handler.observe = { [weak self] host, profile in
            self?.observationStore?.webOpened(host: host, profile: profile ?? "pass",
                                              source: "clicked")
        }
        // Same lazy shape as `observe`, and for the same reason: this is
        // installed before the model, the layout, or Accessibility exist,
        // so a link that arrives during boot simply settles nowhere rather
        // than waiting for a world that is not up yet.
        handler.arrived = { [weak self] target in
            self?.actions?.linkArrived(target)
        }
        clickHandler = handler
        if !pendingClicks.isEmpty {
            let queued = pendingClicks
            pendingClicks = []
            handler.open(queued)
        }
    }

    /// The app a link target wears, for the chip. A profile is still the
    /// browser's icon — Chromium does not give one per profile, and the
    /// chip already says which profile in words.
    private func icon(for target: GraphTarget) -> NSImage? {
        switch target {
        case .app(let name):
            return actions?.icon(forAppNamed: name)
        case .browserProfile(let profile):
            return actions?.icon(forAppNamed: profile.browser.appName)
        }
    }

    /// Prove the click path works, or say nothing and let the watchdog put the
    /// last build back.
    ///
    /// Two questions, deliberately no longer asked as one. "Can this build
    /// route?" is about the code, and a build that cannot is exactly what the
    /// watchdog exists to roll back. "Is there a browser on file?" is about
    /// your config, and answering it with a rollback would be a trap: the
    /// config comes forward untouched into the replacement, so every release
    /// from then on would install, fail its handover, and be rolled back —
    /// once a day, forever. That is precisely the loop 0.18.0 fixed on the
    /// tombstone path, and it must not be reintroduced here.
    ///
    /// Nothing is stranded by the softer answer, either: a browser that is
    /// missing, uninstalled, or refused for naming us falls through to
    /// discovery and then Safari, so the link still opens. It is a warning,
    /// and it is raised *after* the marker is written so a rollback can never
    /// hinge on it.
    private func confirmClickRoutingHealthy() {
        guard config.webHandleClicks else { return }
        guard ClickRouter.selfCheck() else {
            Log.error("click", ["self-check": "failed", "router": false])
            hud.flash("⚠ Lodestar holds your links but cannot route them\nOpen Settings, under Routing")
            return
        }
        updater.confirmRoutingHealthy()
        Log.info("click", ["self-check": "ok"])

        let saved = config.webDefault.bundleID
        let onFile = !saved.isEmpty
            && NSWorkspace.shared.urlForApplication(withBundleIdentifier: saved) != nil
        if !onFile {
            Log.error("click", ["browser": saved.isEmpty
                                    ? "none on file, falling back to discovery"
                                    : "not installed: \(saved)"])
            hud.flash("⚠ Lodestar holds your links but has no browser to send them to\nChoose one in Settings, under Routing")
        }
    }

    /// Whether this process is the app bundle macOS can hand links to.
    /// False for a `swift build` binary, whose `Bundle.main` has no
    /// identifier at all — see `Lodestar.bundleID` for what that cost.
    private var isInstalledBundle: Bool {
        Bundle.main.bundleIdentifier == Lodestar.bundleID
    }

    /// The bundle id of whatever answers for https right now, us included.
    private func httpsHandler() -> String? {
        handler(forScheme: "https")
    }

    private func handler(forScheme scheme: String) -> String? {
        guard let probe = URL(string: "\(scheme)://example.com"),
              let application = NSWorkspace.shared.urlForApplication(toOpen: probe) else {
            return nil
        }
        return Bundle(url: application)?.bundleIdentifier
    }

    /// Whether macOS is handing links to us at this moment. Asked rather than
    /// remembered: the role can change in System Settings without telling us,
    /// and a menu that reports config instead of reality lies.
    private func holdsBrowserRole() -> Bool {
        httpsHandler() == Lodestar.bundleID
    }

    /// The browser to give the role back to — the question you can only ask
    /// *before* taking it, because afterwards the answer is us.
    private func currentDefaultBrowser() -> String? {
        guard let handler = httpsHandler(),
              handler != Lodestar.bundleID else { return nil }
        return handler
    }

    /// Note which browser answers for links, whenever that answer is not us
    /// and no default browser is chosen yet: it seeds `web.default`, and a
    /// default you chose is never overwritten by what macOS happens to say.
    ///
    /// Lodestar runs continuously, so by the time the role is handed over —
    /// through the menu or through System Settings — the answer is already on
    /// file and nothing has to be inferred. Inference was the first attempt
    /// and it failed in the worst way: LaunchServices ranks the *current*
    /// default first, so asking "what else could open this" reshuffles the
    /// moment we take the role. The browser you were using drops out of first
    /// place, Apple's own rises, and the guess is wrong exactly when it
    /// matters. Remembering costs one query at boot and is never wrong.
    private func rememberDefaultBrowser() {
        guard config.webDefaultWritten.isEmpty,
              let handler = httpsHandler(),
              handler != Lodestar.bundleID else { return }
        Log.info("click", ["remembered-browser": handler])
        persistClickBrowser(handler)
    }

    /// A browser Lodestar is willing to write down.
    ///
    /// Guarded at the write rather than at each caller, because the callers
    /// are exactly where this went wrong: `rememberDefaultBrowser` weighed
    /// its candidate against `Bundle.main.bundleIdentifier`, nil outside a
    /// .app, and let our own id straight through. There is no reading of
    /// "hand unrouted links to Lodestar" that is not a loop, so this is the
    /// last place to stop one before the file remembers it and every boot
    /// after inherits it. Nil is written as "nothing recorded", which the
    /// click path already survives — discovery, then Safari.
    private func writableClickBrowser(_ bundleID: String) -> String? {
        guard bundleID != Lodestar.bundleID else {
            Log.error("click", ["refused-browser": bundleID,
                                "why": "that is Lodestar — clicked links would loop back to us"])
            return nil
        }
        return bundleID
    }

    /// A one-key write: no reload, no flash. Observing which browser you use is
    /// not an event worth announcing.
    private func persistClickBrowser(_ bundleID: String) {
        guard let bundleID = writableClickBrowser(bundleID) else { return }
        var ignored: [String] = []
        config.webDefault = DefaultBrowser.parse(bundleID, problems: &ignored)
        let written = config.webDefault.written()
        config.webDefaultWritten = written
        do {
            try Config.edit { tree in
                guard let updated = Json.setting(tree, path: ["web", "default"],
                                                 to: .string(written)) else {
                    throw Config.EditError.unparsed("web is not a section")
                }
                return updated
            }
        } catch {
            Log.error("default-browser", ["persist-failed": "\(error)"])
        }
    }

    /// We hold the role but routing is off and no browser is recorded: Lodestar
    /// was picked in System Settings and this session never saw the handover.
    /// Adopt what that choice implies, so the rules actually apply. Deliberately
    /// narrow: a recorded browser with routing off is the documented
    /// pass-through state, and this must not stomp it.
    private func adoptBrowserRoleIfNeeded() {
        guard holdsBrowserRole(), !config.webHandleClicks else { return }
        // Remembered, from before the switch — the answer that is never a
        // guess. Discovery is the last resort, and it says so out loud.
        var browser = config.webDefault.bundleID
        var guessed = false
        if browser.isEmpty {
            guard let discovered = ClickHandler.discoverBrowser(),
                  let bundleID = Bundle(url: discovered)?.bundleIdentifier else {
                hud.flash("⚠ Lodestar holds your links but has no browser to send them to\nChoose one in Settings, under Routing")
                Log.error("click", ["adopt": "no browser to hand off to"])
                return
            }
            browser = bundleID
            guessed = true
        }
        Log.info("click", ["adopted-role": "true", "handoff": browser, "guessed": guessed])
        recordClickSettings(enabled: true, browser: browser)
        let name = Self.shortBrowserName(browser)
        hud.flash(guessed
            ? "✓ Links route through Lodestar\nOthers go to \(name), change it in Settings, under Routing"
            : "✓ Links route through Lodestar\nOthers go to \(name)")
    }

    /// com.brave.Browser reads as Brave. A bundle id in a flash is furniture.
    private static func shortBrowserName(_ bundleID: String) -> String {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            return bundleID
        }
        return url.deletingPathExtension().lastPathComponent
    }

    /// Where macOS keeps the choice, since macOS will not let us make it. The
    /// pane is Desktop & Dock on Ventura and later; the flash says what to look
    /// for, because the setting is a long way down that page.
    private func openDefaultBrowserSettings() {
        let pane = URL(string: "x-apple.systempreferences:com.apple.Desktop-Settings.extension")
        if let pane { SystemEvents.open(pane) }
        hud.flash("⚠ Choose Lodestar as your default browser\nThen links follow your rules")
    }

    /// Take the role, or take you to where it is taken.
    ///
    /// `setDefaultApplication` is asked first, because when it works it is one
    /// keystroke and no detour. On this machine it has never worked: it refuses
    /// with permErr regardless of rank, activation policy, bundle identity, or
    /// how the process was launched, while the System Settings picker accepts
    /// the same app happily. Rather than keep failing at the user, a refusal
    /// falls through to opening that picker. The important half — remembering
    /// which browser you were using — happens here either way, before the role
    /// changes hands and the answer becomes unobtainable.
    private func becomeDefaultBrowser() {
        rememberDefaultBrowser()
        let policy = NSApp.activationPolicy()
        NSApp.setActivationPolicy(.regular)
        // Deployment target is 13; activate() is 14-only.
        SystemEvents.activateLodestar()
        NSWorkspace.shared.setDefaultApplication(
            at: Bundle.main.bundleURL, toOpenURLsWithScheme: "https"
        ) { [weak self] error in
            DispatchQueue.main.async {
                NSApp.setActivationPolicy(policy)
                guard let self else { return }
                if let error {
                    // The whole error, not its polite summary: LaunchServices
                    // hides the real reason in the underlying OSStatus, and
                    // "The file couldn't be opened" describes nothing.
                    let wrapped = error as NSError
                    let underlying = wrapped.userInfo[NSUnderlyingErrorKey] as? NSError
                    Log.error("default-browser", [
                        "asked-for": Bundle.main.bundleURL.path,
                        "bundle-id": Bundle.main.bundleIdentifier ?? "nil",
                        "domain": wrapped.domain,
                        "code": wrapped.code,
                        "underlying": underlying.map { "\($0.domain) \($0.code)" } ?? "-",
                        "message": (underlying?.userInfo["_LSErrorMessage"] as? String) ?? "\(error)",
                    ])
                    self.openDefaultBrowserSettings()
                    return
                }
                // http usually follows https as one role; ask *http itself*
                // and claim separately only if it did not follow, so the
                // common case shows one panel. Probing https here answered
                // "us" the moment the claim above landed, which skipped the
                // http claim exactly in the case it exists for.
                if let http = self.handler(forScheme: "http"),
                   http != Lodestar.bundleID {
                    NSWorkspace.shared.setDefaultApplication(
                        at: Bundle.main.bundleURL, toOpenURLsWithScheme: "http"
                    ) { _ in }
                }
                let previous = self.config.webDefault.bundleID
                self.recordClickSettings(enabled: true, browser: previous)
                self.hud.flash("✓ Links route through Lodestar\nOthers go to "
                    + Self.shortBrowserName(previous))
                Log.info("default-browser", ["took-over-from": previous])
            }
        }
    }

    /// Give the role back. Routing stops **first** and unconditionally, which
    /// is the half we can guarantee: from that moment every link goes straight
    /// to your browser untouched, whether or not macOS lets us hand the role
    /// back. Then try to hand it back, and take you to the picker if the API
    /// refuses, as it does here.
    private func standDownAsBrowser() {
        let saved = config.webDefault.bundleID
        recordClickSettings(enabled: false, browser: saved)
        let name = saved.isEmpty ? "your browser" : Self.shortBrowserName(saved)
        Log.info("default-browser", ["stood-down-to": saved.isEmpty ? "-" : saved])
        guard !saved.isEmpty,
              let application = NSWorkspace.shared.urlForApplication(withBundleIdentifier: saved) else {
            openDefaultBrowserSettings()
            return
        }
        NSWorkspace.shared.setDefaultApplication(at: application,
                                                 toOpenURLsWithScheme: "https") { [weak self] error in
            DispatchQueue.main.async {
                guard let self else { return }
                if error != nil {
                    self.openDefaultBrowserSettings()
                    return
                }
                NSWorkspace.shared.setDefaultApplication(at: application,
                                                         toOpenURLsWithScheme: "http") { _ in }
                self.hud.flash("✓ Links go straight to \(name) again")
            }
        }
    }

    private func recordClickSettings(enabled: Bool, browser: String) {
        // The switch is still worth recording even when the browser is not:
        // standing down with no browser on file is a real, handled state,
        // and standing down while recording ourselves is not. The browser
        // only seeds `web.default`: one you chose stays.
        let seed = config.webDefaultWritten.isEmpty ? writableClickBrowser(browser) ?? "" : ""
        var ignored: [String] = []
        let written = DefaultBrowser.parse(seed, problems: &ignored).written()
        do {
            try Config.edit { tree in
                guard var updated = Json.setting(tree, path: ["web", "clicks", "enabled"],
                                                 to: .bool(enabled)) else {
                    throw Config.EditError.unparsed("web.clicks is not a section")
                }
                if !written.isEmpty {
                    guard let withDefault = Json.setting(updated, path: ["web", "default"],
                                                         to: .string(written)) else {
                        throw Config.EditError.unparsed("web is not a section")
                    }
                    updated = withDefault
                }
                return updated
            }
        } catch {
            Log.error("default-browser", ["write-failed": "\(error)"])
            return
        }
        applyConfigReload(successFlash: "✓ config reloaded")
    }

    // MARK: - Config editing (⌘K in the searcher and the web bar)

    /// Every chain bound to an app, shortest first — the card's remove rows.
    private func graphChains(for name: String) -> [[String]] {
        config.graph.chains(toAppNamed: name)
    }

    /// Why a chain can't be added, or nil when it's free. Judged against
    /// the live trie, so sugar keys and merged branches are all visible.
    private func chainProblem(_ letters: [String]) -> String? {
        guard let first = letters.first else { return nil }
        // Empty as of 0.17, so this never fires today. It stays as a guard
        // in case a verb ever moves back onto a letter — which is exactly
        // why the message no longer names particular letters.
        if Config.reservedTopLevel.contains(first) {
            return "\(first) is reserved for a fixed verb"
        }
        for depth in 1...letters.count {
            let prefix = Array(letters[0..<depth])
            let shown = prefix.joined(separator: " ")
            switch config.graph.resolve(prefix) {
            case .leaf(let target):
                return "lode \(shown) is \(target.label)"
            case .deeper:
                if depth == letters.count { return "lode \(shown) leads deeper, add a letter" }
            case .miss:
                return nil
            }
        }
        return nil
    }

    /// "Never save from this app", chosen from a card's panel: written to
    /// the config so the choice survives a restart, the same as any other
    /// deliberate setting.
    private func excludeAppFromClipboard(_ bundleID: String) {
        do {
            try Config.edit { tree in
                guard let updated = Json.setting(tree,
                                                 path: ["clipboard", "exclude-apps", bundleID.lowercased()],
                                                 to: .bool(true)) else {
                    throw Config.EditError.unparsed("clipboard.exclude-apps is not a section")
                }
                return updated
            }
        } catch {
            Log.error("clipboard", ["exclude-failed": "\(error)"])
            hud.flash("✕ That setting could not be saved")
            return
        }
        Log.info("clipboard", ["excluded-app": bundleID])
        // This used to ride on the file watcher's reload of our own write; the
        // watcher no longer re-applies what we wrote, so it applies it here.
        applyConfigReload(successFlash: "✓ config reloaded")
    }

    /// Bind whatever a config line would write. A browser-profile reference
    /// ("brave:xonar") names an entry in the profiles registry rather than an
    /// installed app, so it binds exactly as written; a plain app name is
    /// checked against what is actually installed first. Sending a profile
    /// through the app index instead would miss the exact match, fuzzy-rank
    /// its way to the plain browser, and bind the wrong thing in silence.
    /// What a recommendation's `target` string means on this machine: the
    /// value a config line would carry, and the name a person would
    /// recognise — or the problem to report instead.
    private enum ResolvedTarget {
        case ok(value: String, label: String)
        case problem(String)
    }

    private func resolveGraphTarget(_ target: String) -> ResolvedTarget {
        guard let parsed = BrowserProfile.parse(reference: target) else {
            guard let entry = appIndex.entry(named: target) else {
                return .problem("\(target) is not installed any more")
            }
            return .ok(value: entry.name, label: entry.name)
        }
        // Detection is the authority; the merged map holds it after load.
        guard let profile = config.browserProfiles[parsed.canonical] else {
            return .problem("\(parsed.browser.label) has no profile named '\(parsed.display)'")
        }
        return .ok(value: profile.reference,
                   label: GraphTarget.browserProfile(profile).label)
    }

    private func addTargetToGraph(_ letters: [String], target: String, source: String = "Lodestar") -> String? {
        switch resolveGraphTarget(target) {
        case .problem(let problem): return problem
        case .ok(let value, let label):
            if let problem = chainProblem(letters) { return problem }
            let shown = letters.joined(separator: " ")
            return rewriteConfig(flash: "✓ lode \(shown) → \(label)", source: source) {
                try GraphJsonEditor.addingPath(letters, target: value, in: $0)
            }
        }
    }

    private func addAppToGraph(_ letters: [String], entry: AppIndex.Entry) -> String? {
        if let problem = chainProblem(letters) { return problem }
        let shown = letters.joined(separator: " ")
        return rewriteConfig(flash: "✓ lode \(shown) → \(entry.name)") {
            try GraphJsonEditor.addingPath(letters, target: entry.name, in: $0)
        }
    }

    /// Bind the new address and drop the old one in a single write, so a
    /// failure between them cannot leave the graph holding both or
    /// neither. The flash names the move rather than the addition: what
    /// the user agreed to was a replacement.
    private func supersedeInGraph(old: [String], new: [String], target: String, source: String = "Lodestar") -> String? {
        let value: String, label: String
        switch resolveGraphTarget(target) {
        case .problem(let problem): return problem
        case .ok(let resolved, let name): (value, label) = (resolved, name)
        }
        if let problem = chainProblem(new) { return problem }
        let from = old.joined(separator: " ")
        let to = new.joined(separator: " ")
        return rewriteConfig(flash: "✓ lode \(from) → lode \(to) · \(label)", source: source) {
            // Old out first. A replacement is not required to be shorter,
            // so the two addresses can share a prefix — superseding X with
            // X Y, say — and adding first would then bind the new address
            // inside a branch the delete is about to take with it. Config
            // .edit runs the whole transform before it writes anything, so
            // a throw between the two leaves the file untouched.
            let pruned = try GraphJsonEditor.deletingPath(old, in: $0)
            return try GraphJsonEditor.addingPath(new, target: value, in: pruned)
        }
    }

    private func removeChainFromGraph(_ letters: [String], source: String = "Lodestar") -> String? {
        let shown = letters.joined(separator: " ")
        return rewriteConfig(flash: "✓ removed lode \(shown)", source: source) {
            try GraphJsonEditor.deletingPath(letters, in: $0)
        }
    }

    /// ⌘K in the web bar: a typed destination promoted to a named link. The
    /// URL is stored as typed — the scheme is added when it opens — so this
    /// lands in web.links as the same two lines a hand edit would write.
    private func addWebLink(name: String, url: String, profileKey: String?) -> String? {
        let key = WebJsonEditor.normalizeName(name)
        if let problem = WebJsonEditor.nameProblem(key, url: url, existing: config.webLinks) {
            return problem
        }
        // The flash shows the URL on screen and then is gone; the log line
        // rewriteConfig writes keeps the name only. The config file holds the
        // destination because that is its job — the log is paste-able, and
        // must not become a list of where you go.
        return rewriteConfig(flash: "✓ lode ⏎ \(key) → \(url)", logged: "link \(key)") {
            try WebJsonEditor.addingLink(name: key, url: url, profileKey: profileKey, in: $0)
        }
    }

    private func removeWebLink(name: String) -> String? {
        let key = WebJsonEditor.normalizeName(name)
        return rewriteConfig(flash: "✓ removed \(key)") {
            try WebJsonEditor.removingLink(name: key, in: $0)
        }
    }

    /// The other promotion: not this site by name, but every link that
    /// matches a pattern, wherever it came from.
    private func addWebRoute(pattern: String, profileKey: String, source: String = "Lodestar") -> String? {
        let key = WebJsonEditor.normalizePattern(pattern)
        if let problem = WebJsonEditor.patternProblem(key, profileKey: profileKey,
                                                      existing: config.webRoutes) {
            return problem
        }
        // A pattern is a host, so it stays out of the log for the same
        // reason a URL does — the profile it chose is the part worth keeping.
        return rewriteConfig(flash: "✓ \(key) → \(profileKey)",
                             logged: "route → \(profileKey)", source: source) {
            try WebJsonEditor.addingRoute(pattern: key, profileKey: profileKey, in: $0)
        }
    }

    /// Undoing a route from the card that told you it was there. The pattern
    /// stays out of the log for the same reason a URL does.
    private func removeWebRoute(pattern: String) -> String? {
        let key = WebJsonEditor.normalizePattern(pattern)
        return rewriteConfig(flash: "✓ removed route \(key)", logged: "route removed") {
            try WebJsonEditor.removingRoute(pattern: key, in: $0)
        }
    }

    /// Read-edit-write the config tree, then apply it. The edit is a tree
    /// operation; the canonical emitter owns every byte of formatting.
    /// The HUD confirms with `flash` unless the reload surfaces problems.
    /// `logged` is what the log records — the same as the flash by default,
    /// and something quieter when the flash names a destination.
    private func rewriteConfig(flash: String, logged: String? = nil, source: String = "Lodestar",
                               edit: ([String: ConfigValue]) throws -> [String: ConfigValue]) -> String? {
        // Who wrote it, for the history the store's stream records.
        do {
            try Config.edit(source: source, edit)
        } catch {
            return FailureWords.sentence(forEdit: error, doing: "config-edit: could not write the config")
        }
        Log.info("config-edit", ["edit": logged ?? flash])
        applyConfigReload(successFlash: flash)
        return nil
    }

    /// The editor follows the config: on or off, which model, and the
    /// words it leaves alone — the draft's vocabulary, shared.
    private func applyEditor(_ config: Config) {
        let engine = EditorEngine.resolved(config.editorModel)
        if !config.editorModel.isEmpty, engine.rawValue != config.editorModel {
            Log.info("editor", ["model": config.editorModel, "unavailable": EditorEngine(rawValue: config.editorModel)
                                    .flatMap { EditorEngine.unavailable($0) } ?? "unknown", "using": engine.rawValue])
        }
        // Nothing is read until the hand accepts, once per Mac. At launch
        // the card waits for the glass to settle.
        let consented = store.editorConsented
        if !store.isKnown {
            // Whether it was asked is in the state, which is not known: the
            // card is neither asked nor withdrawn, and nothing is read until
            // `stateSettled` applies the editor again.
        } else if config.editorEnabled, !consented {
            if !editorConsent.isShowing() {
                if editorAnnounced {
                    editorConsent.ask(detail: editorDetail(engine))
                    askEditorConsentWhenClear(after: 30)
                } else {
                    askEditorConsentWhenClear(after: 3)
                }
            }
        } else {
            editorConsent.withdraw()
        }
        let running = config.editorEnabled && consented
        // Turned on just now, not found on at launch: the card teaches the
        // key and says what it holds.
        if running, editorController?.enabled == false, editorAnnounced {
            hud.showVoice(sentence: "Mistakes get a line beneath them in anything you write, in every app",
                          keymap: Coach.Keymap(keys: ["lode", "⇥"], target: "put a letter on each mark"),
                          detail: editorDetail(engine), rows: [], owner: .flash, seconds: 9)
        }
        editorAnnounced = true
        // Switched to an engine that needs no download: the model's files
        // go now, rather than holding gigabytes for an engine not in use.
        // (Switched to the other model, the old one stays until the new is
        // whole, so the editor is never left with neither.)
        if let previous = editorController?.engine, previous != engine, EditorManifest.forEngine(engine) == nil {
            let removed = EditorModels.removeAll(except: engine,
                                                 alsoKeeping: Set([earHost.wantedCleanup?.manifest.folder].compactMap { $0 }))
            if let (gone, gb) = removed.first {
                hud.flash(String(format: "✓ removed the %@ model's %.1f GB", gone.name, gb))
            }
        }
        let language = EditorRegion.inferred()
        editorController?.apply(enabled: running, engine: engine, language: language,
                                vocabulary: config.draftWords,
                                skipApps: config.editorSkipApps)
        draftEditor?.apply(enabled: running, engine: engine, language: language,
                           vocabulary: config.draftWords, modelReady: EditorModels.isReady(engine))
        earHost.editorChanged()
        wireIntent(config)
        // The model's files arrive once the editor runs. Turned off, the
        // fetch stops and keeps what came; another model chosen, the old
        // partial goes.
        if running, EditorManifest.forEngine(engine) != nil, EditorModels.directory(for: engine) == nil {
            editorDownload.fetch(engine)
        } else if let fetching = editorDownload.engine {
            editorDownload.cancel(keepingPartial: !running && fetching == engine)
        }
        editorController?.refreshModel()
    }

    /// The words the ear and the intent prompt are told: at most thirty,
    /// those used or learned lately first, the rest alphabetical.
    private func toldWords(_ config: Config) -> [String] {
        DraftVocabulary.told(config.draftWords, recent: recentWords.order)
    }

    /// Dictation starts: the words in use since the last time lead the
    /// list. The intent prompt is rebuilt only when the list differs, since
    /// a new prompt is read again by the model.
    private func refreshToldWords() {
        let told = toldWords(config)
        guard told != draftController?.earContext else { return }
        draftController?.earContext = told
        wireIntent(config)
    }

    /// What was meant, from what was said: asked of Speak's tier's model,
    /// the editor's copy of it when the editor holds the same weights, the
    /// draft's own otherwise. Whenever that model is here; there is no switch.
    private func wireIntent(_ config: Config) {
        draftController?.intentNames = config.draftWords
        guard let model = earHost.cleanup else { draftController?.intend = nil; return }
        let prompt = IntentPass.prompt(names: toldWords(config))
        if earHost.sharesEditor(model), let proofreader = editorController?.proofreader {
            draftController?.intend = { text in await proofreader.rewrite(text, prompt: prompt) }
        } else if let own = earHost.draftModel {
            draftController?.intend = { text in await own.rewrite(text, prompt: prompt) }
        } else {
            draftController?.intend = nil
        }
    }

    /// The models folder holds what Write and Speak use, nothing else.
    /// The editor's own switch keeps its old model until the new one is
    /// whole, so nothing it shares is touched while it fetches.
    private func pruneModels() {
        let speak = earHost.wantedCleanup?.manifest.folder
        guard editorDownload.model == nil else { return }
        EditorModels.removeAll(except: EditorEngine.resolved(config.editorModel), alsoKeeping: Set([speak].compactMap { $0 }))
    }

    /// The question, put back until it is answered: a card another surface
    /// took the glass from is asked again once the glass is clear, so a
    /// switch left on never means an editor silently off.
    private func askEditorConsentWhenClear(after seconds: TimeInterval) {
        onMain(after: .seconds(seconds)) { [weak self] in
            guard let self, self.store.isKnown, self.config.editorEnabled, !self.store.editorConsented,
                  !self.editorConsent.isShowing() else { return }
            guard self.hud.owner == .none else {
                self.askEditorConsentWhenClear(after: 30)
                return
            }
            self.editorConsent.ask(detail: self.editorDetail(EditorEngine.resolved(self.config.editorModel)))
            self.askEditorConsentWhenClear(after: 30)
        }
    }

    /// The line under the editor's cards: the engine, what it downloads,
    /// what it holds.
    private func editorDetail(_ engine: EditorEngine) -> String {
        "\(EditorModels.status(for: engine)) · \(engine.memoryHeld)"
    }

    /// The editor's switch, written as Settings would write it.
    private func setEditorEnabled(_ on: Bool, flash: String) {
        if let problem = rewriteConfig(flash: flash, logged: "editor.enabled", edit: { tree in
            guard let updated = Json.setting(tree, path: ["editor", "enabled"], to: .bool(on)) else {
                throw Config.EditError.unparsed("editor.enabled")
            }
            return updated
        }) {
            hud.flash("✕ \(problem)")
        }
    }

    /// What the editor runs on, for the sentence under its switch: Settings
    /// names no model and offers no menu (0.57), only what this Mac holds.
    private func editorModelsLine() -> String {
        if let fetching = editorDownload.status { return "Its model is on its way: \(fetching.lowercased())" }
        let engine = editorController?.engine ?? EditorEngine.resolved(config.editorModel)
        switch engine {
        case .spelling: return "It uses the Mac's spell checker, with nothing to download"
        case .minimal: return "It runs on Apple's model, built into macOS"
        case .standard, .full:
            guard let manifest = EditorManifest.forEngine(engine) else { return "" }
            let size = String(format: "%.1f GB", Double(manifest.total) / 1e9)
            return EditorModels.directory(for: engine) != nil
                ? "It runs on a model on this Mac (\(size))"
                : "It runs on a model on this Mac, about \(size), downloaded once when you accept"
        }
    }

    /// What the draft runs on, for the sentence under its switch.
    private func draftModelsLine() -> String {
        if let fetching = earHost.download.status ?? earHost.cleanupDownload.status {
            return "Its models are on their way: \(fetching.lowercased())"
        }
        if earHost.needsDownload {
            return config.draftModel.isEmpty && !store.draftModelsConsented
                ? "It runs on models on this Mac, about \(earHost.downloadSize), downloaded once after your first take"
                : "It runs on models on this Mac, about \(earHost.downloadSize) still to download"
        }
        return earHost.hasSomeModel ? "It runs on models on this Mac" : "It runs on Apple's recognizer, on this Mac"
    }

    /// The draft's question, asked once the glass is clear after a take:
    /// only while the models it would fetch are not here, nothing in the
    /// file names a setup by hand, and nobody has answered on this Mac.
    private func askDraftConsentWhenClear(after seconds: TimeInterval) {
        onMain(after: .seconds(seconds)) { [weak self] in
            guard let self, self.store.isKnown, !self.store.draftModelsConsented, self.config.draftModel.isEmpty,
                  self.earHost.needsDownload, !self.draftConsent.isShowing(),
                  self.draftController?.isOpen != true else { return }
            guard self.hud.owner == .none else {
                self.askDraftConsentWhenClear(after: 30)
                return
            }
            self.draftConsent.ask(detail: "About \(self.earHost.downloadSize), downloaded once in the background")
        }
    }

    /// A gesture's switch, written as Settings would write it.
    private func setGesture(_ name: String, on: Bool, flash: String) {
        if let problem = rewriteConfig(flash: flash, logged: "gestures.\(name)", edit: { tree in
            guard let updated = Json.setting(tree, path: ["gestures", name], to: .bool(on)) else {
                throw Config.EditError.unparsed("gestures.\(name)")
            }
            return updated
        }) {
            hud.flash("✕ \(problem)")
        }
    }

    /// ⇧ and a letter in the editor's lens, written where Settings shows it.
    private func editorLearn(path: [String], flash: String) {
        if let problem = rewriteConfig(flash: flash, logged: path.prefix(2).joined(separator: "."), source: "The editor") { tree in
            guard let updated = Json.setting(tree, path: path, to: .bool(true)) else {
                throw Config.EditError.unparsed(path.prefix(2).joined(separator: "."))
            }
            return updated
        } {
            hud.flash("✕ \(problem)")
        }
    }

    /// The menu's "Reload Config" and SIGUSR2 (`lodestar reload`, and what
    /// `config set` sends): re-read the file, then apply what the store holds.
    /// Always applies and always says so, whether or not the file changed (a
    /// reload is also the moment the doctor's ground truth is asked again);
    /// the watcher's own arrivals are the ones that are applied only when the
    /// store holds something new.
    ///
    /// Main in, main out; the file is read on a utility queue, so the main
    /// thread never waits on the store's lock or on the file for this.
    @objc private func reloadConfig() {
        ConfigWatcher.reloadThenApply(try? ConfigStore.store()) { [weak self] in
            self?.applyConfigReload(successFlash: "✓ config reloaded")
        }
    }

    /// Apply the config the store holds: the settings, the doctor's checks,
    /// every controller that follows the config. The store is current when
    /// this is called (the app wrote it, the watcher reloaded it, or
    /// `reloadConfig` re-read it first), so nothing here reads the file.
    ///
    /// A file that does not parse leaves the last good config in force (the
    /// store keeps it) and says where the fault is; the fix and the next
    /// save apply as any arrival does.
    private func applyConfigReload(successFlash: String) {
        let result = Config.loadSnapshot(reload: false)
        var loaded = result.config
        let loadProblems = result.problems
        let snapshot = result.snapshot
        // Re-read Local State rather than re-serve the boot snapshot: a
        // reload is the one moment the world is being asked again, and the
        // doctor's ground truth below must not grade against stale caches.
        BrowserProfiles.invalidate()
        InstalledBrowsers.shared.refresh()
        let problems = loadProblems
            + ConfigDoctor.groundTruthProblems(loaded)
            + ConfigDoctor.semanticWarnings(loaded, appIndex: appIndex)
        loaded.registerDetected(BrowserProfiles.detected())
        recordGraphEpochs(old: config, new: loaded, problems: loadProblems,
                          fileProblem: snapshot?.problem != nil)
        config = loaded
        Keys.apply(overrides: loaded.keyOverrides)
        reversedWheels.configure(loaded.reversedWheels)
        loudAudio.configure(level: loaded.reduceLoudAudio)
        engine.config = loaded
        webBar.config = loaded
        updater.enabled = loaded.autoUpdate
        updater.channel = loaded.channel
        dailyCount.enabled = loaded.dailyCount
        clipboardController.excludedApps = loaded.clipboardExcludedApps
        clipboardController.excludedPatterns = loaded.clipboardExcludePatterns
        draftController?.words = loaded.draftWords
        draftController?.earContext = toldWords(loaded)
        earHost.configure(loaded.draftModel)
        applyEditor(loaded)
        draftController?.editingStyle = loaded.draftEditingStyle
        draftController?.inputDevice = loaded.draftInput.isEmpty ? nil : loaded.draftInput
        draftController?.sounds = loaded.sounds
        draftController?.measuresVoice = loaded.observationsHealth
        clipboardController.maxBytes = loaded.clipboardMaxBytes
        clipboardController.saveFolder = loaded.clipboardSaveFolder
        clipboardController.setEnabled(loaded.clipboardEnabled)
        observationStore?.setEnabled(loaded.logbookEnabled)
        observationStore?.setHealthEnabled(loaded.observationsHealth)
        observationStore?.setLogbookBound(loaded.logbookBytes)
        health.setEnabled(loaded.observationsHealth)
        health.setFingerMap(loaded.fingerMap)
        if let clears = observationStore?.consumeClearRequest(), clears.logbook || clears.health {
            if clears.logbook { observationStore?.clearLogbook() }
            if clears.health {
                forgetPerson()
                health.forgetBuffered()
                observationStore?.clearHealth()
            }
            hud.flash(clears.logbook && clears.health ? "⌂ logbook and health cleared"
                      : clears.logbook ? "⌂ logbook cleared" : "⌂ health cleared")
        }
        coach?.enabled = loaded.coachEnabled && loaded.logbookEnabled
        meetings.config = loaded
        walk.config = loaded
        settings.config = loaded
        // A year or a hand written into the file, by hand or by a build
        // before the facts were sealed, moves out of it.
        movePersonOutOfConfig()
        // A config edit changes the world the advisor reasons about —
        // including edits the coach itself just wrote.
        coach?.scheduleRefresh(after: 2)
        #if DEBUG
        armCoachDemoIfRequested()
        #endif
        rebuildGraphAddresses()
        ConfigDoctor.emitSchema()
        reconcileLoginItem()
        if config.showMenuBar {
            menuBarHideTimer?.invalidate()
            menuBarHideTimer = nil
            createStatusItem()
        } else if menuBarHideTimer == nil {
            removeStatusItem()
        }
        for problem in problems { Log.error("config", ["problem": problem]) }
        if let broken = snapshot?.problem {
            // The file as it stands does not read: whether the save was half
            // done or a mistake, the running config is the last good one. Say
            // so, and where.
            let name = Config.file.lastPathComponent
            switch broken {
            case .unparsable:
                let at = ConfigStore.location(of: broken).map { " (\(name):\($0.line):\($0.column))" } ?? ""
                hud.flash("⚠ The config file does not parse\(at)\nFix it and save again")
            case .unreadable:
                hud.flash("⚠ The config file cannot be read\nFix it and save again")
            }
        } else if problems.isEmpty {
            // A write the person did not make by hand (the walk opening a
            // door) reloads without a word.
            if !successFlash.isEmpty { hud.flash(successFlash) }
        } else {
            hud.flash("⚠ \(problems[0])" + (problems.count > 1 ? "\n\(problems.count - 1) more, listed by lodestar check" : ""))
        }
        if let snapshot { configWatcher?.didApply(snapshot) }
        Log.info("config-reload", [
            "graph": graphAddressByApp.count, "links": loaded.webLinks.count,
            "routes": loaded.webRoutes.count, "profiles": loaded.browserProfiles.count,
            "problems": problems.count,
            "start-at-login": loaded.startAtLogin,
        ])
    }

    /// The last graph whose parse had no problems — the only baseline an
    /// epoch diff may run against. Seeded from the pre-reload config on
    /// the first diff, then advanced only by clean parses.
    private var epochGraphBaseline: [String: String]?

    /// Every graph edit is a natural experiment — the only causal data a
    /// single-user, no-A/B design will ever have. The epoch stamp is what
    /// makes it readable as one: learning curves restart at the stamp,
    /// interference on neighbors is measured against it, and a pending
    /// recommendation whose target appears here is marked adopted.
    ///
    /// The diff runs against the last *cleanly parsed* graph: a load whose
    /// problems dropped leaves is a wounded read, not an edit. Diffing one
    /// stamped three false removals the night an old binary met a new
    /// config format — and every false epoch restarts real learning
    /// curves, so a problem parse holds the baseline and says so.
    private func recordGraphEpochs(old: Config, new: Config, problems: [String], fileProblem: Bool) {
        guard let store = observationStore else { return }
        func leafMap(_ config: Config) -> [String: String] {
            Dictionary(config.graph.leaves().map {
                (Observations.key($0.chain), $0.target.label)
            }, uniquingKeysWith: { first, _ in first })
        }
        let oldLeaves = epochGraphBaseline ?? leafMap(old)
        // A whole-file parse failure is the deepest wound of all: the "new"
        // graph is the empty default, and diffing against it would stamp
        // every binding removed the moment a typo lands.
        guard !fileProblem, !problems.contains(where: { $0.hasPrefix("graph") }) else {
            epochGraphBaseline = oldLeaves
            Log.info("config-epochs", ["held": "graph parse had problems"])
            return
        }
        let newLeaves = leafMap(new)
        epochGraphBaseline = newLeaves
        // The diff is core's (`GraphEpochs`), so a move — one binding
        // removed and its target added at exactly one new address — is
        // the same fact whichever road changed the config, and the old
        // gesture gets the same signpost an accepted chip's would.
        for change in GraphEpochs.diff(old: oldLeaves, new: newLeaves) {
            store.epochBumped(address: change.address, change: change.change, to: change.to)
        }
    }

    // MARK: - Auto-reload watcher

    private var undoneGroups: Set<Int> = []
    private var redoGroups: [[ConfigHistory.Entry]] = []
    /// The store's watch on the config's directory, and what it tells us.
    private var configWatcher: ConfigWatcher?
    private var configHistory: ConfigHistoryRecorder?

    /// Watch the config file for edits made while the app runs: Stoic's
    /// `watch(debounce:)` reloads it off the main thread once it has been quiet
    /// for 0.3 s (an editor's several writes, a save by rename, a file that
    /// is created later are one reload each), and `ConfigWatcher` tells us on
    /// the main queue when what arrived is something we have not applied: a
    /// `.reload` change of the value, or a file that stopped (or started)
    /// parsing. Our own writes are `.update` changes, which are never told:
    /// whoever wrote applied it.
    private func startConfigWatch() {
        let store: ConfigStore.Store
        do {
            store = try ConfigStore.store()
        } catch {
            Log.error("config-watch: could not open the config", ["error": "\(error)"])
            return
        }
        // Both listen from here on: a change committed after this is heard.
        let history = ConfigHistoryRecorder(store: store, onRecorded: { [weak self] recorded in
            self?.configHistoryRecorded(recorded)
        })
        history.start()
        configHistory = history
        let watcher = ConfigWatcher(store: store) { [weak self] in self?.configArrived() }
        do {
            try watcher.start()
        } catch {
            Log.error("config-watch: could not watch the config", ["error": "\(error)"])
            return
        }
        configWatcher = watcher
    }

    /// Main. A config edit arrived from outside, or the file's problem
    /// changed. Applies it with the "config reloaded" flash — or, if the file
    /// does not parse, the warning that says where and keeps the last good
    /// config (see `applyConfigReload`).
    private func configArrived() {
        Log.info("config-autoreload", ["trigger": "file-saved"])
        applyConfigReload(successFlash: "✓ config reloaded")
    }

    // MARK: - Login item reconciliation (installed app only)

    private func reconcileLoginItem() {
        let bundlePath = Bundle.main.bundlePath
        guard bundlePath.hasSuffix("lodestar.app") else { return }
        // Gatekeeper translocation: a quarantined app opened from its
        // download spot runs from a randomized read-only path. Pinning the
        // agent (or anything) to that path breaks every future login —
        // tell the user the one move that fixes it, and touch nothing.
        if bundlePath.contains("/AppTranslocation/") {
            hud.flash("⚠ Move Lodestar to Applications\nThen open it again")
            Log.error("running translocated — asked the user to move the app")
            return
        }
        // Only the installed app speaks for the install. A signed build run
        // from dist/ to be smoked pointed the LaunchAgent and the CLI link
        // at itself, so quitting it and reloading the agent started the
        // build under test again, not the app in Applications (2026-09-28,
        // and every hand smoke before it).
        guard Updater.isInstalled(bundlePath: bundlePath,
                                  home: Paths.userHome.path) else {
            Log.info("login-item", ["skipped": "not installed in an Applications folder"])
            return
        }
        // The zip install path has no installer: the app maintains its own
        // CLI link in a writable bin, best effort.
        for bin in ["/opt/homebrew/bin", "/usr/local/bin"] {
            guard FileManager.default.isWritableFile(atPath: bin) else { continue }
            let link = bin + "/lodestar"
            switch CLILink.maintain(link: link, target: bundlePath + "/Contents/MacOS/lodestar") {
            case .current: break
            case .created: Log.info("login-item", ["cli-link": "created", "path": link])
            case .replaced(let was): Log.info("login-item", ["cli-link": "replaced", "path": link, "was": was])
            case .leftAlone(let why):
                Log.warning("login-item", ["cli-link": "left alone, it is not Lodestar's", "path": link, "why": why])
            case .failed(let why): Log.error("login-item", ["cli-link": "failed", "path": link, "why": why])
            }
            break
        }
        let agent = Paths.userHome
            .appendingPathComponent("Library/LaunchAgents/com.vaccone.lodestar.plist")
        let exists = FileManager.default.fileExists(atPath: agent.path)
        if config.startAtLogin {
            // Serialized, not interpolated. The path comes from wherever
            // the app was installed, and an `&` or `<` anywhere in it made
            // the XML malformed — launchd then refused the job, so start
            // at login quietly stopped working while the log said
            // "installed".
            let job = LoginAgent.job(binary: "\(bundlePath)/Contents/MacOS/lodestar")
            guard let plist = try? PropertyListSerialization.data(
                fromPropertyList: job, format: .xml, options: 0
            ) else {
                Log.error("login-item", ["error": "could not build the job description"])
                return
            }
            var rewritten = false
            if (try? Data(contentsOf: agent)) != plist {
                do {
                    try DurableFile.write(plist, to: agent)
                    Log.info("login-item", ["action": exists ? "updated" : "installed"])
                    rewritten = exists
                } catch {
                    // The plist on disk is not this install's (or is not
                    // there): readopting now would bootstrap the stale
                    // definition, which may start another build at login.
                    Log.error("login-item", ["write-failed": "\(error)", "readopt": "skipped"])
                    return
                }
            }
            readoptIfUnsupervised(agent: agent, definitionChanged: rewritten)
        } else if !config.startAtLogin && exists {
            // Delete the plist without unloading: the running session
            // continues; nothing loads at the next login.
            do {
                try FileManager.default.removeItem(at: agent)
                Log.info("login-item", ["action": "removed"])
            } catch {
                Log.error("login-item", ["remove-failed": "\(error)"])
            }
        }
    }

    /// launchd's view of the agent job: loaded (with the pid it runs, 0 when
    /// idle), not loaded, or unknown when launchctl could not be asked.
    ///
    /// Asked on the main thread, so it has a deadline: launchd under load
    /// can keep launchctl waiting, and a launchctl that never answers would
    /// otherwise hold the main thread until the watchdog ends the app.
    private func agentJobState() -> LoginAgent.State {
        let command = Command("/bin/launchctl", ["list", UninstallPlan.agentLabel],
                              environment: Programs.environment, errors: .discard)
        switch Programs.runBlocking(command, timeout: Self.launchctlDeadline) {
        case .failure(let error):
            return .unknown("launchctl could not be run: \(error)")
        case .success(let result) where result.timedOut:
            return .unknown("launchctl did not answer in \(Self.launchctlDeadline)")
        case .success(let result):
            guard let exit = result.exit else { return .unknown("launchctl could not be stopped") }
            return LoginAgent.state(exitStatus: exit.status, output: result.outputText)
        }
    }

    /// How long launchctl is waited for. It answers in milliseconds; five
    /// seconds is launchd too busy to be believed either way.
    static let launchctlDeadline: Duration = .seconds(5)

    /// A lodestar launched by the updater, Finder, or a rollback runs as
    /// an application job with no supervisor, so a crash removes the
    /// navigator from the machine until someone notices — which is how a
    /// crash on `j` once left the keyboard ownerless. Whenever the agent
    /// exists and is not the one running us, the session goes back to
    /// launchd: the instance it starts takes over through the pid file,
    /// this one bows out, and the resident lodestar is always the one
    /// that comes back on its own within ten seconds of dying.
    ///
    /// A definition rewritten just now is not in launchd yet (see
    /// `LoginAgent.reload`), so that job is loaded again, even when it is
    /// the one running us: this instance goes down with it and launchd
    /// starts the next from the new definition, which then matches the
    /// file, so this happens once. A kickstart here would start the old
    /// definition, and after a moved app that is the old path, which the
    /// stub takes for an uninstall.
    private func readoptIfUnsupervised(agent: URL, definitionChanged: Bool) {
        let me = ProcessInfo.processInfo.processIdentifier
        switch LoginAgent.readoption(state: agentJobState(), definitionChanged: definitionChanged, me: me) {
        case .nothing:
            return
        case .unreadable(let why):
            // Not knowing is not "not loaded": a bootstrap here would load a
            // job that may be running. This instance stays the resident, and
            // the next launch asks again.
            Log.error("login-item", ["launchd": "could not be read, so nothing was changed", "why": why])
            return
        case .reload(let pid):
            Log.info("login-item", ["action": "loading the new definition", "agent-pid": pid])
            reloadAgent(agent)
            return
        case .kickstart(let pid):
            Log.info("login-item", ["action": "readopting", "agent-pid": pid])
            handingOverToLaunchd = runLaunchctl(["kickstart", "gui/\(getuid())/com.vaccone.lodestar"])
        case .bootstrap:
            Log.info("login-item", ["action": "bootstrapping the agent"])
            handingOverToLaunchd = runLaunchctl(["bootstrap", "gui/\(getuid())", agent.path])
        }
        // A handover that launchctl refused hands over to nobody: this
        // instance stays the resident, so it says ready and retires the
        // update's markers like one. It used to go quiet as a relay whose
        // successor never came, and re-announce the update every boot.
        if !handingOverToLaunchd {
            Log.error("login-item", ["handover": "failed, staying resident"])
        }
    }

    /// The agent unloaded and loaded again by a process that survives this
    /// one. Its answer comes later than launch can wait, and is only ever
    /// bad news: then launchd has no job, this instance is still the one
    /// running, and it stays, as any refused handover does. The next boot
    /// finds no job and bootstraps it.
    private func reloadAgent(_ agent: URL) {
        guard let helper = DetachedProcess.spawn(["/bin/sh", "-c", LoginAgent.reload, "lodestar", agent.path]) else {
            Log.error("login-item", ["handover": "failed, staying resident"])
            return
        }
        handingOverToLaunchd = true
        DetachedProcess.onFailure(of: helper) { [weak self] exit in
            guard let self else { return }
            Log.error("login-item", ["handover": "failed, staying resident", "exit": "\(exit)"])
            self.handingOverToLaunchd = false
            self.updater.acknowledgeBoot()
        }
    }

    /// This instance is a relay: launchd's own is on its way and takes
    /// over through the pid file. The one that stays says ready; a relay
    /// that also said it would put the word on screen twice after every
    /// update, which is what happened.
    private var handingOverToLaunchd = false

    private func flashReady(_ detail: String) {
        guard !handingOverToLaunchd else {
            Log.info("ready withheld: handing over to launchd's instance")
            return
        }
        // Readiness is about you, not the app, so the app is not named;
        // the way in is drawn as the keys it is.
        hud.showVoice(sentence: Self.readyNote, keymap: Self.readyKeymap, detail: nil, rows: [],
                      owner: .flash, seconds: 2.5, mark: 1)
        Log.info("ready: \(detail)")
        // The instance that says ready is the resident one, so it is the
        // one that retires the update's markers.
        updater.acknowledgeBoot()
    }

    /// The daily count's wiring: its switch, its record in the machine-owned
    /// state, and the gesture that is a use. Nothing is drawn: the
    /// first-launch window says it once.
    private func installDailyCount() {
        dailyCount.enabled = config.dailyCount
        dailyCount.channel = { [weak self] in self?.config.channel ?? .stable }
        dailyCount.lastHumanKeyAt = { [weak self] in self?.engine.lastHumanInputAt ?? .distantPast }
        dailyCount.stateKnown = { [weak self] in self?.store.isKnown ?? false }
        dailyCount.read = { [weak self] in self?.store.dailyCount ?? DailyCount.Record() }
        dailyCount.write = { [weak self] record in self?.store.setDailyCount(record) }
        dailyCount.evidence = { [weak self] in
            let folder = (try? FileManager.default.attributesOfItem(atPath: Paths.data.path))?[.creationDate] as? Date
            return [folder, self?.observationStore.observations.since]
        }
        engine.onHumanGesture = { [weak self] in self?.dailyCount.used(byHand: true) }
        dailyCount.start()
    }

    static let readyNote = "Ready when you are"
    static let accessibilityNote = "Lodestar needs Accessibility to see the windows"
    static let accessibilityDetail = "Grant it in System Settings and Lodestar wakes on its own"
    static let readyKeymap = Coach.Keymap(keys: ["lode", "␣"], target: "Launcher")

    /// Lodestar speaking briefly about itself: a note in the voice that
    /// goes on its own, the way a flash does.
    private func voice(_ sentence: String, detail: String?, mark: Double? = nil, stands: Bool = false) {
        hud.showVoice(sentence: sentence, detail: detail, rows: [], owner: .flash,
                      seconds: stands ? Self.standingNoteCeiling : Readability.flashSeconds(for: sentence),
                      mark: mark)
    }

    /// A standing note is replaced by the next thing said; this only keeps
    /// one from outliving a path that says nothing.
    static let standingNoteCeiling: TimeInterval = 180

    /// Whether launchctl did what it was asked.
    @discardableResult
    private func runLaunchctl(_ arguments: [String]) -> Bool {
        let result: ProcessResult
        do {
            result = try SystemEvents.run(Programs.quiet("/bin/launchctl", arguments), timeout: Self.launchctlDeadline)
        } catch {
            Log.error("login-item", ["launchctl": "could not run"])
            return false
        }
        guard result.succeeded else {
            let why = result.timedOut ? "no answer in \(Self.launchctlDeadline)" : "\(result.exit.map(String.init(describing:)) ?? "not stopped")"
            Log.error("login-item", ["launchctl \(arguments.first ?? "")": why])
            return false
        }
        return true
    }

    /// The registry profile of the most recently focused browser window: in
    /// the default browser when one is chosen (`web.default`), across every
    /// browser otherwise. By title for Chromium and Safari, by the profile
    /// its process holds for Firefox.
    private func mostRecentBrowserProfile(in only: Browser? = nil) -> BrowserProfile? {
        let browsers = (only ?? config.webDefault.browser).map { Set([$0]) }
            ?? Set(config.browserProfiles.values.map(\.browser))
        let windows = browsers
            .flatMap { model.aliveWindows(bundleID: $0.bundleID) }
            .sorted { ($0.lastFocused ?? .distantPast, $0.id) > ($1.lastFocused ?? .distantPast, $1.id) }
        for window in windows {
            // Cheapest first: the bundle id, before any title or lock is read.
            for profile in config.browserProfiles.values
            where profile.browser.bundleID == window.bundleID && BrowserProfiles.matches(window, profile) {
                return profile
            }
        }
        return nil
    }


    @objc private func quit() {
        NSApp.terminate(nil)
    }

    // MARK: - Process management

    private static let pidFile = Paths.pidFile
    /// Set by an uninstall that removes the data and its keys: from then on
    /// nothing is persisted, so a quit does not recreate what was removed.
    private static let purged = Mutex(false)
    /// Present while a run is alive, removed by a graceful shutdown: the
    /// difference between "quit" and "died", readable at the next boot.
    private static let runMarker = Paths.data.appendingPathComponent("last-run")
    private var crashedLastRun = false

    private static func uncleanExitMarkerStands() -> Bool {
        guard let text = try? String(contentsOf: runMarker, encoding: .utf8) else { return false }
        return RunMarker.diedUncleanly(contents: text, isAlive: { kill($0, 0) == 0 })
    }

    /// The only-one-copy rule: this copy takes the instance lock (asking the one
    /// that holds it to quit) and holds it until the process ends, which
    /// `SingleInstance` itself sees to; the pid file it writes is what the update
    /// watchdog and the CLI read.
    private func takeOverPidFile() {
        SingleInstance(files: .init(lock: Paths.lockFile, pid: Self.pidFile)).takeOver()
    }

    private func installSignalHandler() {
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler {
            Log.info("SIGTERM — shutting down gracefully")
            NSApp.terminate(nil)
        }
        source.resume()
        signalSource = source

        // SIGUSR1 dumps a state snapshot to the log — the E2E harness's eyes.
        signal(SIGUSR1, SIG_IGN)
        let dump = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
        dump.setEventHandler { [weak self] in self?.dumpState() }
        dump.resume()
        dumpSource = dump

        // SIGUSR2 reloads the config — the scriptable Reload Config.
        signal(SIGUSR2, SIG_IGN)
        let reload = DispatchSource.makeSignalSource(signal: SIGUSR2, queue: .main)
        reload.setEventHandler { [weak self] in
            Log.info("config-reload", ["trigger": "SIGUSR2"])
            self?.reloadConfig()
        }
        reload.resume()
        reloadSource = reload
    }

    private var reloadSource: DispatchSourceSignal?

    private var dumpSource: DispatchSourceSignal?

    private func dumpState() {
        let focused = model.focusedWindow
        for info in Displays.ordered() {
            let members = layout.orderedByPosition(on: info.id).map { id -> String in
                let w = model.window(id)
                return "\(id):\(w?.appName ?? "?"):'\(String((w?.title ?? "").prefix(24)))'@\(w.map { fmt($0.frame) } ?? "?")"
            }
            let active = layout.activeDisplay()?.id == info.id ? "*" : ""
            Log.info("DUMP display\(active)=\(info.id) layout[\(layout.orientation(on: info.id).rawValue)]=[\(members.joined(separator: " | "))]")
        }
        Log.info("DUMP v=\(Lodestar.version) focused=\(focused.map { "\($0.id):\($0.appName)" } ?? "none") parked=\(parking.snapshot().keys.sorted()) tracked=\(model.windows.values.filter(\.isAlive).count) searcher=\(searcher.isVisible) webbar=\(webBar.isVisible) engine=\(engine.stateDescription)")
        // commands bar visibility is engine-owned; log via its trace lines
    }

    private func fmt(_ r: CGRect) -> String {
        "(\(Int(r.minX)),\(Int(r.minY)))\(Int(r.width))x\(Int(r.height))"
    }
}

let cliArguments = CommandLine.arguments.dropFirst()

func printUsage() {
    print("""
    Lodestar \(Lodestar.version): keyboard navigation for macOS
    usage: lodestar <command>

      check [--json]   validate the config (schema, references, ground truth)
      reload           apply the config to the running instance
      config           print the effective config (defaults + your file)
      config get <path>          read one value, dotted path
      config set <path> <value>  validated write, applied live
      config unset <path>        back to the default
      diagnose         print a support report (paste this into bug reports)
      reset-config     back up the current config, write fresh defaults
      uninstall        remove lodestar (--dry-run to preview, --purge for data)
      schema           print the config JSON Schema
      clipboard clear  erase the clipboard history
      observations         what Lodestar has noticed about how you reach things
      observations engine  the fitted models behind it, working shown
      observations clear   delete both records (--logbook or --health for one)
      health <grain>       the health record as JSON lines, for analysis (health schema)
      health export <dir>  the health record decrypted to plaintext files
      config-path      print the config file path
      apps             list every app name the graph can bind
      editor check     load the editor's model and ask it one sentence
      --self-test      prove the input path cannot freeze, on real threads

    Scripted verbs — these drive the running instance:

      go <chain|app> [--beside]   summon, exactly as the keys would
      web <url> [--profile b:N]   open a destination in a profile
      layout undo|redo|flip|fill|index <n>
      breath <address>            restore; save/delete <address> also
      state                       what is on screen, as JSON, parked included
      draft speak|edit|close|commit|state
      draft type <text> · key <name> [--shift] · audio <file>
                                  drive the draft; audio feeds a file in place of the mic
      transcribe <file> [--name <term>]…
                                  hear a file with dictation's ear and print the words;
                                  each --name is a term to lean toward

    Add --json to any of them for the whole answer rather than a line.

    The app itself is started by its login agent (scripts/install-app.sh).
    Reference: GUIDE.md · agents: AGENTS.md
    """)
}

if !cliArguments.isEmpty {
    Log.stdoutEnabled = false // CLI verbs own stdout
}
// Bare `lodestar` from a shell or script is a CLI asking for help; only
// launchd starts the app (LaunchAgent, Finder, `open` — all ppid 1).
// Parentage, not TTY: piped shells and agents have no TTY either, and a
// bare invocation must never take over the running instance.
if cliArguments.isEmpty && getppid() != 1 {
    printUsage()
    exit(0)
}
if cliArguments.first == "config" {
    runConfigVerb(Array(cliArguments.dropFirst()))
}
// The scripted verbs, matched on the *first* word rather than by searching
// the whole line the way the older commands do. `lodestar go check` must be
// a summon and not a config check, and a url is allowed to contain any word
// this file has ever used.
if let first = cliArguments.first, ControlClient.verbs.contains(first) {
    ControlClient.run(Array(cliArguments))
}
if Array(cliArguments.prefix(2)) == ["editor", "check"] {
    Log.stdoutEnabled = false
    let done = DispatchSemaphore(value: 0)
    let code = Mutex<Int32>(1)
    // Off the main actor, which this thread holds while it waits below, and at
    // the priority a detached task had from here (measured 2026-11-10: a plain
    // task started from the main thread runs at user-initiated, in that
    // thread's pool bucket).
    Task(priority: .medium) { @concurrent in
        let result = await EditorCheck.run()
        code.withLock { $0 = result }
        done.signal()
    }
    done.wait()
    exit(code.withLock { $0 })
}
if cliArguments.first == "health" {
    runHealthVerb(Array(cliArguments))
}
if cliArguments.contains("--check") || cliArguments.contains("check") {
    runConfigCheck(json: cliArguments.contains("--json"))
}
if cliArguments.contains("diagnose") {
    runDiagnose()
}
if cliArguments.contains("reload") {
    runReload()
}
if cliArguments.contains("schema") {
    print(ConfigFile.jsonSchemaText())
    exit(0)
}
if cliArguments.contains("observations") {
    runObservations(clear: cliArguments.contains("clear"),
                    logbookOnly: cliArguments.contains("--logbook"),
                    healthOnly: cliArguments.contains("--health"),
                    engine: cliArguments.contains("engine"))
}
if cliArguments.contains("clipboard") {
    if cliArguments.contains("clear") {
        Log.stdoutEnabled = false
        // The history is sealed: this is the same signed binary, so it asks the
        // same keychain, and it never makes a key. Nothing is opened: the files
        // are removed and the key destroyed, and nothing is deleted while the
        // key cannot be asked for.
        guard let vault = try? Vault.system() else {
            print("✕ the keychain is not available to this process")
            exit(69)
        }
        switch ClipboardStore.clearOnDisk(vault: vault) {
        case .refused(let why):
            print("✕ the clipboard history is sealed and its key is unavailable (\(why)) — nothing was cleared. Try again when the keychain is unlocked.")
            exit(69)
        case .clearedKeyKept:
            print("✓ clipboard history cleared (its key could not be destroyed: the keychain did not answer; nothing is left under it)")
        case .cleared:
            print("✓ clipboard history cleared")
        }
        // A running instance holds the index in memory; tell it too, and wake it.
        ClipboardStore.requestClearOnDisk()
        if let pid = runningLodestar() {
            kill(pid, SIGUSR2)
        }
        exit(0)
    }
    print("usage: lodestar clipboard clear")
    exit(64)
}
if cliArguments.contains("config-path") {
    print(Config.file.path)
    exit(0)
}
if cliArguments.contains("apps") {
    runApps()
}
if cliArguments.contains("reset-config") {
    runResetConfig()
}
if cliArguments.contains("uninstall") {
    runUninstall(dryRun: cliArguments.contains("--dry-run"),
                 purge: cliArguments.contains("--purge"))
}
if cliArguments.contains("--self-test") {
    // The built binary proving itself on real threads; the release
    // script runs this on the signed app before notarizing it.
    Log.stdoutEnabled = true
    exit(SelfTest.run() ? 0 : 1)
}
if cliArguments.contains("--help") || cliArguments.contains("help") || cliArguments.contains("-h") {
    Log.stdoutEnabled = true
    printUsage()
    exit(0)
}
#if DEBUG
// Visual harness for the clipboard strip; compiled out of release builds.
if cliArguments.contains("__split-preview") {
    if #available(macOS 26.0, *) {
        StripPreview.stageOnly()
        DispatchQueue.main.async { SplitPreview.run() }
        NSApplication.shared.setActivationPolicy(.accessory)
        NSApplication.shared.run()
    }
    exit(0)
}

if let i = cliArguments.firstIndex(of: "__strip-preview") {
    StripPreview.run(cliArguments.indices.contains(i + 1) ? (Int(cliArguments[i + 1]) ?? 1) : 1)
}

// `lodestar __bring-read`: Bring's reader over this machine's windows, the
// app in front excluded, printed as counts per app — never a title or a
// line of text — with the time each took.
if cliArguments.contains("__bring-read") {
    let reader = BringReader()
    let started = ContinuousClock.now
    var printed = 0
    reader.onUpdate = {
        let windows = reader.windows
        for window in windows.dropFirst(printed) {
            print(String(format: "%5d ms  rank %2d  %@  lines=%d", Int(started.secondsElapsed * 1000),
                         window.source.rank, window.source.app, window.lines.count))
        }
        printed = windows.count
        if !reader.reading {
            print("done: \(windows.count) windows, \(windows.reduce(0) { $0 + $1.lines.count }) lines, "
                  + "\(Int(started.secondsElapsed * 1000)) ms")
            exit(0)
        }
    }
    reader.start(front: NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0)
    RunLoop.main.run()
}
#endif

if let stray = cliArguments.first(where: { !$0.hasPrefix("-NS") && !$0.hasPrefix("-psn") && !$0.hasPrefix("-App") }) {
    Log.stdoutEnabled = true
    print("unknown command: \(stray)\n")
    printUsage()
    exit(64)
}

// The tap and everything the hand is waiting on run on this thread, so it
// goes first when the Mac is busy. launchd's Interactive job allows this, up
// to priority 37; a plain daemon's request is clamped (see `LoginAgent`).
pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0)

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
// Stoic's warnings and errors join the log, and so does the XPC services'
// lifecycle (a run started, ended or lost) at info. The ambient context is bound
// for everything the run loop calls on this thread (delegate methods,
// main-queue blocks, timers, notifications) and for the tasks they start.
// Work on other threads (a global queue, a URLSession completion, a
// dedicated thread) and Task.detached do not inherit it, and their Stoic
// events reach the unified log only.
// Foundation's errors are worded for a person by Stoic's Foundation rules (a
// full disk, no network), and never by their own text.
withAmbient({
    $0.instrumentation = CompositeInstrumentation([$0.instrumentation, StoicLog(alsoInfoFor: ["xpc."])])
    $0.presenter = .foundation
}) {
    app.run()
}
