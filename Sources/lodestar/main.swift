import AppKit
import LodestarClipboard
import LodestarConfig
import LodestarCore
import LodestarDraft
import LodestarEditor
import LodestarEngine
import LodestarLanguage
import LodestarNavigator
import LodestarRecords
import LodestarSettings
import LodestarShell
import LodestarWindows
import Stoic
import StoicFoundation
import StoicProcess
import StoicStore
import StoicTime
import Synchronization

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    static var menuHeader: String {
        "Lodestar \(Lodestar.version)"
    }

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
    private var stashKeyMayHaveReturned: (() -> Void)?
    private var hud: HUD!
    private var actions: Actions!
    private var searcher: SearcherController!
    private var webBar: WebBarController!
    private var engine: HotkeyEngine!
    private var draftController: DraftController?
    private let earHost = EarHost()
    private var recentWords = RecentWords()
    private var editorController: EditorController?
    private var editorAnnounced = false
    private var editorWasOn = false
    private var editorAskPending = false
    private var draftEditor: DraftEditor?
    private let editorConsent = EditorConsent()
    private let draftConsent = EditorConsent(tag: EditorConsent.draftTag, sentence: EditorConsent.draftSentence)
    private let editorDownload = EditorDownload()
    private var lastSettingsProgress: ContinuousClock.Instant?
    private var coach: CoachController!
    private var updater: UpdateController!
    private let dailyCount = DailyCountController()
    private var clipboardController: ClipboardController!
    private var statusItem: NSStatusItem?
    private var allowItems: [NSMenuItem] = []
    private var iconObservers: [NSObjectProtocol] = []
    private var appIcons: [Bool: NSImage] = [:]
    private var coachSuggestionItem: NSMenuItem?
    private var menuBarHideTimer: Timer?
    private var rollupDaily: Task<Void, Never>?
    private var signalSource: DispatchSourceSignal?
    private var trustPoll: Task<Void, Never>?
    private let displayReconcile = TaskSlot<Void, any Error>(label: "displays.settle")
    private var clickHandler: ClickHandler?
    private var pendingClicks: [URL] = []
    private let walk = WalkController()
    private var lessonAwaitingBill: Curriculum.Lesson?
    private let feedbackQueue = FeedbackQueue(directory: Paths.feedbackOutbox)
    private lazy var feedback = FeedbackController(queue: feedbackQueue)
    private let meetings = MeetingController()
    private let linkChip = LinkChip()
    private let starNote = StarNote()
    private let presenting = Presenting()
    private let stand = StandCueController()
    private let secureInput = SecureInputController()
    private let heldKey = HeldKeyNotice()
    private let control = ControlSocket()
    private let settings = SettingsController()
    private let health = HealthMonitor(vault: AppDelegate.sealedVault)
    private let reversedWheels = ReversedWheels()
    private let keyLock = KeyLock()
    private let loudAudio = LoudAudioGuard()
    private let roads = RoadTracker()
    private let prewarmer = Prewarmer()
    private var surfaceFade = SurfaceFade()

    private func footerDelay(_ surface: String) -> TimeInterval {
        observationStore.map {
            surfaceFade.delay(surface: surface, observations: $0.observations)
        } ?? 0
    }

    func application(_: NSApplication, open urls: [URL]) {
        guard let clickHandler else {
            pendingClicks.append(contentsOf: urls)
            return
        }
        clickHandler.open(urls)
    }

    private let watchdog = MainThreadWatchdog()
    private let memoryWatch = MemoryWatch()
    private let launchStages = LaunchStages.shared
    private var launchGuard: LaunchGuard?
    private var olderCopyStanding: Int32?
    private var parkedOnDiskAfterHandover = false
    private var launchMode = RunMarker.Mode.normal

    private func beginLaunchGuard() {
        Log.attempt("launch: could not make the data folder") {
            try FileManager.default.createDirectory(
                at: Paths.data, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700],
            )
        }
        let guardian = RunMarker.launchGuard(in: Paths.data, build: Lodestar.version)
        launchGuard = guardian
        launchMode = LaunchEntry.begin(guardian, watchdog: watchdog)
        guardian.markStable(after: RunMarker.stableAfter)
    }

    func applicationDidFinishLaunching(_: Notification) {
        Log.info("Lodestar \(Lodestar.version) starting (pid \(ProcessInfo.processInfo.processIdentifier))")
        launchStages.enter("takeover")
        reloadAskedDuringLaunch.store(false, ordering: .relaxed)
        signal(SIGUSR2) { _ in reloadAskedDuringLaunch.store(true, ordering: .relaxed) }
        takeOverPidFile()
        launchStages.enter("launch guard")
        beginLaunchGuard()
        watchdog.start()
        _ = ModelsClient.shared
        memoryWatch.start()
        EditMenu.install()

        launchStages.enter("run marker")
        crashedLastRun = Self.uncleanExitMarkerStands()
        if crashedLastRun {
            Log.error("the previous run ended uncleanly — recovering")
        }
        Log.attempt("launch: could not write the run marker") {
            try RunMarker.alive(pid: ProcessInfo.processInfo.processIdentifier).write(
                to: Self.runMarker, atomically: true, encoding: .utf8,
            )
        }
        NSSetUncaughtExceptionHandler { exception in
            Log.error("uncaught-exception", [
                "name": exception.name.rawValue,
                "reason": exception.reason ?? "",
                "stack": exception.callStackSymbols.prefix(12).joined(separator: " | "),
            ])
        }

        launchStages.enter("ax timeout")
        setGlobalAXTimeout()

        launchStages.enter("migrate")
        Paths.migrateIfNeeded()
        AlertSound.installAtBoot()
        launchStages.enter("config")
        var (loaded, problems) = Config.load()
        launchStages.enter("browser profiles")
        config = loaded
        BrowserProfiles.onChange = { [weak self] in self?.adoptDetectedProfiles() }
        BrowserProfiles.prefetch { [weak self] in self?.adoptDetectedProfiles() }
        BrowserProfiles.observeActivations()
        BrowserProfiles.readSafariIfRunning()
        InstalledBrowsers.shared.refresh()
        launchStages.enter("keys")
        KeyboardLayout.install()
        Keys.apply(overrides: loaded.keyOverrides)
        reversedWheels.configure(loaded.reversedWheels)
        keyLock.configure(enabled: loaded.lockEnabled, keys: loaded.lockKeys)
        keyLock.start()
        EyeComfortController.shared.configure(enabled: true)
        loudAudio.onHeld { level in
            DispatchQueue.main.async { [weak self] in
                guard let hud = self?.hud, hud.owner == .none || hud.owner == .flash else { return }
                hud.showVoice(sentence: LoudAudio.noticeSentence, detail: LoudAudio.noticeDetail(level), rows: [],
                              owner: .flash, seconds: Readability.flashSeconds(for: LoudAudio.noticeSentence))
            }
        }
        loudAudio.configure(level: loaded.reduceLoudAudio)
        NotificationCenter.default.addObserver(
            forName: NSTextInputContext.keyboardSelectionDidChangeNotification,
            object: nil, queue: .main,
        ) { _ in
            KeyboardLayout.install()
        }

        installClickHandler()

        launchStages.enter("stores and model")
        model = WindowModel()
        let moves = DispatchQueue(label: "lodestar.moves", qos: .userInteractive)
        parking = ParkingLot(moveQueue: moves)
        layout = LayoutController(model: model, parking: parking, moveQueue: moves)
        appIndex = AppIndex()
        store = StateStore(vault: vault)
        ranBefore = store.existsOnDisk
        store.openInBackground()
        observationStore = ObservationStore(vault: vault)
        observationStore.setEnabled(loaded.logbookEnabled)
        observationStore.setHealthEnabled(loaded.observationsHealth)
        observationStore.log.behavioralBound = loaded.logbookBytes
        let clears = observationStore.consumeClearRequest()
        if clears.health {
            health.forgetBuffered()
            observationStore.clearHealth()
        }
        if clears.logbook {
            observationStore.clearLogbook()
        }
        let loadsView = !clears.logbook
        if loadsView {
            observationStore.expectLoad()
        }
        DispatchQueue.global(qos: .utility).async { [weak self, vault, observationStore, health] in
            vault.settle()
            let person = PersonFile(ring: vault.ring(.health)).read()
            let scrubbed = ConfigHistory.scrubPersonal()
            DispatchQueue.main.async {
                if loadsView {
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
            forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main,
        ) { [weak self] _ in self?.keychainMayHaveUnlocked() }
        layout.onMoves = { [weak self] seconds, members in
            guard members > 0 else { return }
            self?.observationStore?.latency(surface: "retile", seconds: seconds)
        }
        rollupDaily = onMain(every: .seconds(24 * 3600), label: "observations.rollup") {
            [weak observationStore] in
            guard let observationStore else { return true }
            observationStore.rollupSoon()
            return false
        }
        launchStages.enter("hud")
        hud = HUD()

        appIndex.refreshIfStale()
        appIndex.usageBoost = { [store] bundleID in store!.usageBoost(bundleID) }

        actions = Actions(model: model, parking: parking, layout: layout,
                          appIndex: appIndex, store: store, hud: hud)
        actions.holdsParked = olderCopyStanding == nil
        actions.attach()
        attachFocusOutline()
        actions.observations = observationStore
        actions.roads = roads
        prewarmer.observations = observationStore
        prewarmer.runningApps = { [weak self] in
            guard let self else { return [:] }
            var apps: [String: pid_t] = [:]
            for window in model.windows.values where window.isAlive {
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
        searcher.chainsTo = { [weak self] target in self?.graphChains(to: target) ?? [] }
        searcher.targetAt = { [weak self] letters in self?.config.graph.target(at: letters) }
        searcher.placeProblem = { [weak self] letters in self?.config.graph.placeProblem(letters) }
        searcher.place = { [weak self] letters, target in
            self.map { $0.placeLetter(letters, target) } ?? "Lodestar is shutting down"
        }
        searcher.removeFromGraph = { [weak self] letters in
            self.map { $0.removeChainFromGraph(letters) } ?? "Lodestar is shutting down"
        }
        clipboardController = ClipboardController(store: ClipboardStore(vault: vault))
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
            let filled = BrowserProfiles.withBrowsers(WebContext())
            return (filled.installed, filled.unreadable, filled.browserKeys)
        }
        webBar.refreshBrowsers = { InstalledBrowsers.shared.refresh() }
        webBar.perform = { [weak self] url, profile, beside, row in
            self?.actions.openWeb(url: url, profile: profile, beside: beside, row: row)
        }
        webBar.addLink = { [weak self] name, url, profileKey in
            guard let self else { return "lodestar is shutting down" }
            return addWebLink(name: name, url: url, profileKey: profileKey)
        }
        webBar.removeLink = { [weak self] name in
            guard let self else { return "lodestar is shutting down" }
            return removeWebLink(name: name)
        }
        webBar.addRoute = { [weak self] pattern, profileKey in
            guard let self else { return "lodestar is shutting down" }
            return addWebRoute(pattern: pattern, profileKey: profileKey)
        }
        webBar.removeRoute = { [weak self] pattern in
            guard let self else { return "lodestar is shutting down" }
            return removeWebRoute(pattern: pattern)
        }
        let selectController = SelectController(model: model)
        selectController.flash = { [weak self] text in self?.hud.flash(text) }
        selectController.observations = observationStore
        let editor = EditorController()
        editor.flash = { [weak self] text in self?.hud.flash(text) }
        editor.observations = observationStore
        selectController.editor = editor
        editorController = editor
        editorConsent.present = { [weak self] sentence, detail, rows in
            guard let self else { return }
            if hud.owner == .coach {
                hud.hide()
            }
            hud.showVoice(sentence: sentence, detail: detail, rows: rows, owner: .coach, tag: EditorConsent.tag)
        }
        editorConsent.isShowing = { [weak self] in self?.hud.voiceTag == EditorConsent.tag }
        editorConsent.clear = { [weak self] in self?.hud.hide() }
        editorConsent.accepted = { [weak self] in
            guard let self else { return }
            store.setEditorConsent(Moment.now.date)
            Log.info("editor", ["consent": "accepted"])
            applyEditor(config)
        }
        editorConsent.declined = { [weak self] in
            Log.info("editor", ["consent": "declined"])
            self?.setEditorEnabled(false, flash: "The editor stays off")
        }
        draftConsent.present = { [weak self] sentence, detail, rows in
            guard let self else { return }
            if hud.owner == .coach {
                hud.hide()
            }
            hud.showVoice(sentence: sentence, detail: detail, rows: rows, owner: .coach, tag: EditorConsent.draftTag)
        }
        draftConsent.isShowing = { [weak self] in self?.hud.voiceTag == EditorConsent.draftTag }
        draftConsent.clear = { [weak self] in self?.hud.hide() }
        draftConsent.accepted = { [weak self] in
            guard let self else { return }
            store.setDraftModelsConsent(Moment.now.date)
            Log.info("draft", ["models": "accepted"])
            earHost.fetchNow()
        }
        draftConsent.declined = { [weak self] in
            Log.info("draft", ["models": "declined"])
            self?.write(["draft", "model"], .string("apple"),
                        flash: "✓ Speak stays on with Apple’s recognizer\nSettings can get the better one later")
        }
        editorDownload.changed = { [weak self] in
            guard let self else { return }
            if case .downloading = editorDownload.state,
               lastSettingsProgress.map({ $0.secondsElapsed < 2 }) ?? false
            {
                return
            }
            lastSettingsProgress = ContinuousClock.now
            settings.machineStateChanged()
        }
        editorDownload.finished = { [weak self] engine in
            EditorModels.removeAll(except: engine,
                                   alsoKeeping: Set([self?.earHost.wantedCleanup?.manifest.folder].compactMap(\.self)))
            self?.editorController?.refreshModel()
            if let self {
                applyEditor(config)
            }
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
        earHost.configure(config.draftModel)
        speech.live = { [weak self] in self?.earHost.live }
        draft.earContext = toldWords(config)
        draft.onNamesUsed = { [weak self] terms in self?.recentWords.touch(terms) }
        draft.onListen = { [weak self, weak draft] in
            guard let self, let draft else { return }
            draft.ear = earHost.ear
            draft.backgroundEar = earHost.backgroundEar
            refreshToldWords()
            earHost.warm()
        }
        draft.onClosed = { [weak self] in
            guard let self else { return }
            earHost.rest()
            askDraftConsentWhenClear(after: 1)
        }
        earHost.mayFetch = { [weak self] in self?.store.draftModelsConsented ?? false }
        earHost.loaded = { [weak draft] in draft?.earLoaded() }
        draft.journal = DictationJournal.forThisBuild()
        earHost.editorFetching = { [weak self] in self?.editorDownload.engine.flatMap(EditorManifest.forEngine) }
        earHost.sharesEditor = { [weak self] model in
            guard let self, config.editorEnabled, store.editorConsented else { return false }
            return editorController?.engine == model.editorEngine
        }
        earHost.prepareShared = { [weak self] in
            guard let proofreader = self?.editorController?.proofreader else { return }
            Task { await proofreader.prepare() }
        }
        earHost.cleanupChanged = { [weak self] in
            guard let self else { return }
            wireIntent(config)
            pruneModels()
            settings.machineStateChanged()
        }
        earHost.cleanupSettled = { [weak self] in
            guard let self else { return }
            applyEditor(config)
        }
        earHost.ready = { [weak self] _ in
            self?.hud.flash("✓ Dictation's models are ready\nIt now hears each phrase again")
        }
        draft.editingStyle = config.draftEditingStyle
        draft.inputDevice = config.draftInput.isEmpty ? nil : config.draftInput
        draft.sounds = config.sounds
        draft.measuresVoice = config.observationsHealth
        draft.playback = PlaybackPause()
        let clipboardStore = clipboardController.history
        let restoreStranded: @Sendable (String) -> Void = { [weak self, weak draft, weak hud] stranded in
            DispatchQueue.main.async {
                DraftRecovery.restore(stranded,
                                      keepCard: { self?.clipboardController?.keepRecovered($0) ?? false },
                                      pasteboard: { draft?.writePasteboard($0) },
                                      flash: { hud?.flash($0) })
            }
        }
        let stash = DraftStash(directory: Paths.data, ring: vault.ring(.clipboard),
                               allowed: { [clipboardStore] in clipboardStore.sealing.withLock { $0 } },
                               handOver: restoreStranded)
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
        clipboardStore.onCompacted = { stashQueue.async { stash.reseal() } }
        clipboardStore.onSealing = { stashQueue.async { stash.reseal() } }
        stashKeyMayHaveReturned = { stashQueue.async { stash.keyMayHaveReturned() } }
        stashQueue.async {
            let found = stash.recover()
            if found != .unavailable {
                stash.clear()
            }
            switch found {
            case let .text(stranded):
                restoreStranded(stranded)
            case .unavailable:
                Log.warning("draft: words were in flight and are sealed; the keychain did not open, so they are kept until it does")
            default:
                break
            }
        }
        draft.chooseInput = { [weak self] name in
            guard let self else { return }
            let flash = name.map { "✓ Microphone: \($0)" } ?? "✓ Microphone: System default"
            if let problem = rewriteConfig(flash: flash, logged: "draft.input") { tree in
                guard let updated = Json.setting(tree, path: ["draft", "input"],
                                                 to: .string(name ?? ""))
                else {
                    throw Config.EditError.unparsed("draft.input")
                }
                return updated
            } {
                hud.flash("✕ \(problem)")
            }
        }
        if AVCaptureDevicePermission.granted {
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

        if let editor = editorController {
            let inDraft = DraftEditor(proofreader: editor.proofreader)
            inDraft.observations = observationStore
            SurfaceWiring.wireEditors(engine: engine, draft: draft, app: editor, inDraft: inDraft) { [weak self] word in
                self?.recentWords.touch([word])
                self?.editorLearn(path: ["draft", "words", word], flash: "✓ \(word) is one of your words now")
            }
            draftEditor = inDraft
        }
        applyEditor(config)

        engine.observations = observationStore
        engine.roads = roads
        scroller.observations = observationStore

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
            OffTap.run { self?.hud.keyStruck() }
        }
        engine.onStampJitter = { [weak self] seconds in self?.health.noteJitter(seconds) }
        engine.onTapReset = { [weak self] in self?.health.noteTapReset() }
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
            let front = FrontmostApp.shared.current
            return HealthMonitor.WindowContext(
                app: front?.name,
                category: front.map(AppCategories.of),
                dictation: draft?.isOpen ?? false,
            )
        }
        health.setEnabled(loaded.observationsHealth)
        health.setFingerMap(loaded.fingerMap)

        coach = CoachController()
        coach.observations = observationStore
        coach.enabled = loaded.coachEnabled && loaded.logbookEnabled
        coach.contextInputs = { [weak self] in
            guard let self else { return nil }
            let identityToKey = Dictionary(config.browserProfiles.map {
                ($0.value.reference, $0.value.reference)
            }, uniquingKeysWith: { first, _ in first })
            return (observations: observationStore.observations,
                    leaves: config.graph.leaves().map {
                        Advisor.Leaf(chain: $0.chain, label: $0.target.label,
                                     value: $0.target.configValue)
                    },
                    webRoutes: config.webRoutes,
                    profileKeys: identityToKey,
                    meetingsEnabled: config.meetingsEnabled,
                    breathPaths: store.state.breaths.map(\.path),
                    breaths: store.state.breaths.map {
                        Advisor.Breath(path: $0.path,
                                       apps: $0.members.map(\.appName))
                    })
        }
        coach.applyEdit = { [weak self] edit in
            guard let self else { return "lodestar is shutting down" }
            let coach = "The coach"
            switch edit {
            case let .bindTarget(chain, target):
                return addTargetToGraph(chain, target: target, source: coach)
            case let .removeChain(chain):
                return removeChainFromGraph(chain, source: coach)
            case let .supersede(old, new, target):
                return supersedeInGraph(old: old, new: new, target: target, source: coach)
            case let .addRoute(pattern, profileKey):
                return addWebRoute(pattern: pattern, profileKey: profileKey, source: coach)
            case .enableMeetings:
                return setMeetingsEnabled(true, source: coach)
            case let .composeBreath(apps, path):
                return actions.composeBreath(apps: apps, path: path)
            case let .closeRoad(app, chain):
                let keys = (["lode"] + chain).map { "[\($0)]" }.joined()
                hud.flash("✓ The launcher asks twice for \(app)\nUntil \(keys) is in your hands")
                return nil
            }
        }
        hud.appIcon = { [weak self] name in self?.actions.icon(forAppNamed: name) }
        starNote.lesson = { [weak self] in self?.store.starLesson ?? StarLesson() }
        starNote.setLesson = { [weak self] in self?.store.starLesson = $0 }
        starNote.trigger = { [weak self] in self?.config.trigger ?? .rightCommand }
        hud.starNote = starNote
        linkChip.starNote = starNote
        meetings.starNote = starNote
        engine.onLodePress = { [weak self] in self?.starNote.starPressed() }
        SurfaceWiring.wire(engine: engine, hud: hud, coach: coach, voices: [
            Voice(assent: { [weak self] in
                      guard let self, walk.cardVisible else { return false }
                      walk.assent()
                      return true
                  },
                  dismiss: { [weak self] in self?.walk.pass() ?? false }),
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
        coach.suppressed = { [weak self] in
            guard let self else { return false }
            return walk.isUp || engine.openingUp || meetings.chipVisible || linkChip.isUp
                || presenting.isOn
        }
        meetings.suppressed = { [weak self] in self.map { $0.walk.isUp || $0.engine.openingUp } ?? false }
        linkChip.suppressed = { [weak self] in
            guard let self else { return false }
            return walk.isUp || engine.openingUp || meetings.chipVisible || presenting.isOn
        }
        presenting.meetingInProgress = { [weak self] in self?.meetings.inProgress ?? false }
        wireStand()
        wireSecureInput()
        presenting.onChange = { [weak self] on in
            guard on, let self else { return }
            coach.surfaceClaimed()
            linkChip.hide()
        }
        presenting.start()
        linkChip.onShown = { [weak self] in self?.coach.surfaceClaimed() }
        actions.onLinkHeld = { [weak self] target in
            guard let self else { return }
            linkChip.summon = { [weak self] in
                self?.actions?.summon(target, beside: false, via: .other)
            }
            linkChip.show(destination: target.label,
                          icon: icon(for: target))
        }
        actions.onLinkSpent = { [weak self] in self?.linkChip.hide() }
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
        coach.scheduleRefresh(after: 120)
        #if DEBUG
            armCoachDemoIfRequested()
        #endif

        control.handle = { [weak self] arguments in
            guard let self, actions != nil else {
                return ["ok": false, "error": "lodestar is still starting up"]
            }
            return ControlVerbs(actions: actions, appIndex: appIndex,
                                model: model, layout: layout,
                                parking: parking,
                                config: { self.config },
                                mostRecentProfile: { self.mostRecentBrowserProfile() },
                                presenting: { self.presenting.isOn },
                                draft: { self.draftController }).run(arguments)
        }
        control.handleLater = { [weak self] arguments, reply in
            guard case let .success(.transcribe(path, names)) = ControlParse.parse(arguments) else { return false }
            guard let self else { reply(["ok": false, "error": "lodestar is still starting up"]); return true }
            let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
            let samples: [Float]
            do { samples = try Transcribe.samples(of: url) } catch {
                reply(["ok": false, "error": "\(error)"])
                return true
            }
            let context = Transcribe.names(names, dictation: toldWords(config))
            let began = ContinuousClock.now
            earHost.hear(samples, context: context) { result in
                switch result {
                case let .success(heard):
                    reply(Transcribe.answer(heard.heard, ear: heard.ear, seconds: began.secondsElapsed))
                case let .failure(error):
                    reply(["ok": false, "error": "\(error)"])
                }
            }
            return true
        }
        launchStages.enter("control and windows")
        control.start()
        model.start()
        layout.reconcileDisplays()
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil, queue: .main,
        ) { [weak self] _ in
            guard let self else { return }
            engine.openings.displaysChanged()
            displayReconcile.settle(for: self, after: .seconds(1)) { $0.layout.reconcileDisplays() }
        }
        if config.showMenuBar {
            createStatusItem()
        }
        watchAppIcon()
        actions.revealLodestar = { [weak self] in self?.revealMenuBar() }
        engine.onExcludeApp = { [weak self] bundleID in self?.excludeAppFromClipboard(bundleID) }
        launchStages.enter("signals and login item")
        installSignalHandler()

        ConfigDoctor.emitSchema()
        startConfigWatch()
        reconcileLoginItem()

        updater = UpdateController()
        updater.enabled = config.autoUpdate
        updater.channel = config.channel
        updater.engineQuiet = { [weak self] in
            guard let self else { return false }
            return engine.isQuiet && !presenting.isOn
        }
        updater.lastActivity = { [weak self] in
            guard let self else { return Moment.now.date }
            let idle = CGEventSource.secondsSinceLastEventType(
                .hidSystemState, eventType: CGEventType(rawValue: ~0)!,
            )
            return Updater.lastSignOfLife(engineActivity: engine.lastActivityAt,
                                          humanInput: engine.lastHumanInputAt,
                                          systemIdleSeconds: idle, now: Moment.now.date)
        }
        updater.flash = { [weak self] text in self?.hud.flash(text) }
        updater.agentState = { Self.agentJobState() }
        updater.voice = { [weak self] sentence, detail, mark, stands in
            self?.voice(sentence, detail: detail, mark: mark, stands: stands)
        }
        updater.lightMark = { [weak self] share in self?.hud.lightMark(share) }
        updater.requiresRouting = { [weak self] in self?.config.webHandleClicks ?? false }
        launchStages.enter("updater and settings")
        updater.start()
        launchStages.enter("state store")
        let settledAtBoot = store.waitForOpen(upTo: 1.5)
        store.onSettled = { [weak self] in self?.stateSettled() }
        installDailyCount()
        Task { [feedbackQueue] in await feedbackQueue.resume() }
        if isInstalledBundle {
            rememberDefaultBrowser()
            adoptBrowserRoleIfNeeded()
            confirmClickRoutingHealthy()
        } else {
            Log.info("click", ["browser-role": "skipped — not running from the app bundle"])
        }
        installOpenings()
        installWalk()
        installMeetings()
        installSettings()
        if settledAtBoot {
            stateWarningFlashed = store.bootWarning
            stateSettled()
        }

        appIndex.waitForScan(upTo: 2)
        if BrowserProfiles.waitForPrefetch(upTo: 2) {
            adoptDetectedProfiles()
        }
        let allProblems = problems
            + ConfigDoctor.groundTruthProblems(config)
            + ConfigDoctor.semanticWarnings(config, appIndex: appIndex)
        for problem in allProblems {
            Log.error("config", ["problem": problem])
        }
        for warning in [store.bootWarning, clipboardController?.bootWarning].compactMap(\.self) {
            Log.warning("boot", ["warning": warning])
        }

        launchStages.enter("key tap")
        guard Permissions.isTrusted else {
            Log.error("not trusted for Accessibility — waiting for the grant")
            if walk.isUp == false, store.walkCompletedVersion != nil {
                Permissions.requestIfNeeded()
                hud.showVoice(sentence: Self.accessibilityNote, detail: Self.accessibilityDetail,
                              rows: [], owner: .flash)
            }
            launchStages.finish()
            trustPoll = onMain(every: .seconds(2.5), label: "accessibility.trust") { [weak self] in
                guard let self else { return true }
                guard Permissions.isTrusted else { return false }
                trustPoll = nil
                Log.info("accessibility granted — waking up")
                showTrust()
                model.stop()
                model.start()
                reversedWheels.reconcile()
                health.accessibilityGranted()
                if engine.start() {
                    flashReady("\(model.windows.count) windows tracked")
                }
                flashBootNotices(allProblems)
                return true
            }
            return
        }
        if engine.start() {
            flashReady("\(model.windows.count) windows tracked, \(config.graph.children.count) app letters")
        } else {
            hud.flash("⚠ Lodestar cannot hear the keyboard\nAllow it in Privacy & Security, under Accessibility")
        }
        launchStages.finish()
        flashBootNotices(allProblems)
    }

    private func flashBootNotices(_ problems: [String]) {
        stateWarningFlashed = store.bootWarning
        for warning in [store.bootWarning, clipboardController?.bootWarning].compactMap(\.self) {
            onMain(after: .seconds(3)) { [hud] in
                hud?.flash("⚠ \(warning)")
            }
        }
        if !problems.isEmpty {
            hud.flash("⚠ \(problems[0])" + (problems.count > 1 ? "\n\(problems.count - 1) more, listed by lodestar check" : ""))
        }
    }

    func applicationWillTerminate(_: Notification) {
        if let text = try? String(contentsOf: Self.runMarker, encoding: .utf8),
           RunMarker.pid(in: text) == ProcessInfo.processInfo.processIdentifier
        {
            Log.attempt("quit: could not mark the run as quitting") {
                try RunMarker.quitting(pid: ProcessInfo.processInfo.processIdentifier).write(
                    to: Self.runMarker, atomically: true, encoding: .utf8,
                )
            }
        }
        draftController?.cancel(reason: "quit")
        do {
            try launchGuard?.markCleanExit()
        } catch {
            Log.error("launch guard: could not record the clean exit — \(error)")
        }
        control.stop()
        presenting.stop()
        if !Self.purged.withLock({ $0 }) {
            store?.save()
            health.quitting()
            health.flush()
            observationStore?.flush()
            clipboardController?.flushForQuit()
        }
        watchdog.stop()
        Log.info("terminating: restoring parked windows")
        let restoreStarted = ContinuousClock.now
        actions?.restoreAllParked()
        Log.info("terminating: restored", ["ms": Int(restoreStarted.secondsElapsed * 1000)])
        if !Self.purged.withLock({ $0 }) {
            store?.save()
        }
        if let text = try? String(contentsOf: Self.pidFile, encoding: .utf8),
           Int32(text.trimmingCharacters(in: .whitespacesAndNewlines))
           == ProcessInfo.processInfo.processIdentifier
        {
            Log.attemptUnlessAbsent("quit: could not remove the pid file") {
                try FileManager.default.removeItem(at: Self.pidFile)
            }
        }
        if let text = try? String(contentsOf: Self.runMarker, encoding: .utf8),
           RunMarker.pid(in: text) == ProcessInfo.processInfo.processIdentifier
        {
            Log.attemptUnlessAbsent("quit: could not remove the run marker") {
                try FileManager.default.removeItem(at: Self.runMarker)
            }
        }
    }

    @objc private func checkForUpdates() {
        updater.check(force: true)
    }

    @objc private func presentCoachSuggestion() {
        coach?.presentParked()
    }

    #if DEBUG
        private func armCoachDemoIfRequested() {
            let flag = Paths.data.appendingPathComponent("coach.demo-request")
            guard FileManager.default.fileExists(atPath: flag.path) else { return }
            Log.attemptUnlessAbsent("coach: could not remove the demo request") { try FileManager.default.removeItem(at: flag) }
            let taken = Set(config.graph.leaves().compactMap(\.chain.first))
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
                    edit: .bindTarget(chain: [slot], target: entry.name),
                )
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

    private func createStatusItem() {
        guard statusItem == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = StatusIcon.idle
        statusItem = item
        engine.onChainActive = { [weak self] active in
            self?.statusItem?.button?.image = active ? StatusIcon.active : StatusIcon.idle
        }

        let menu = NSMenu()
        allowItems = [makeItem(Self.allowTitle, #selector(allowAccessibility), key: ""), .separator()]
        allowItems.forEach(menu.addItem)
        showTrust()
        let header = NSMenuItem(title: Self.menuHeader, action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        menu.addItem(.separator())
        menu.addItem(openingsItem())
        menu.addItem(makeItem("Settings", #selector(openSettingsWindow), key: ""))
        menu.addItem(makeItem("Check for Updates", #selector(checkForUpdates), key: ""))
        menu.addItem(makeItem("Send Feedback", #selector(sendFeedback), key: ""))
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

    func menuNeedsUpdate(_: NSMenu) {
        guard let coachItem = coachSuggestionItem else { return }
        if let headline = coach?.parkedHeadline {
            coachItem.isHidden = false
            coachItem.title = "Coach: \(headline)"
        } else {
            coachItem.isHidden = true
        }
    }

    private func refreshAppIcon() {
        let dark = Tone.systemDark
        if let icon = appIcons[dark] {
            NSApp.applicationIconImage = icon
            return
        }
        let accent = BarTheme.brandOrange
        DispatchQueue.global(qos: .utility).async {
            let icon = AppIconArt.bitmap(dark: dark, accent: accent)
            DispatchQueue.main.async { [weak self] in
                guard let self, let icon else { return }
                appIcons[dark] = icon
                if Tone.systemDark == dark {
                    NSApp.applicationIconImage = icon
                }
            }
        }
    }

    private func watchAppIcon() {
        Ceramic.followSystemAppearance()
        refreshAppIcon()
        iconObservers.append(DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("AppleInterfaceThemeChangedNotification"), object: nil, queue: .main,
        ) { [weak self] _ in
            onMain(after: .milliseconds(300)) { [weak self] in
                Ceramic.followSystemAppearance()
                self?.refreshAppIcon()
            }
        })
    }

    private lazy var uninstallRoom: UninstallRoom = {
        let room = UninstallRoom()
        room.onUninstall = { [weak self] purge in
            Log.info("uninstall", ["from": "menu", "purge": purge])
            self?.watchdog.stop()
            let plan = UninstallPlan.live(purge: purge)
            if purge {
                Self.purged.withLock { $0 = true }
                self?.store?.waitForWrites()
            }
            var problems: [String] = []
            for step in plan.steps {
                Log.info("uninstall", ["step": step.name])
                for problem in step.run() {
                    Log.error("uninstall", ["step": step.name, "problem": problem])
                    problems.append(problem)
                }
            }
            if !problems.isEmpty {
                let alert = NSAlert()
                alert.messageText = "Lodestar could not finish removing itself"
                alert.informativeText = problems.joined(separator: "\n\n")
                alert.addButton(withTitle: "OK")
                alert.runModal()
            }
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
                + "layouts, clipboard, observations, the health record and downloaded models, "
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

    private func revealMenuBar() {
        createStatusItem()
        menuBarHideTimer?.invalidate()
        menuBarHideTimer = nil
        if !config.showMenuBar {
            hud.flash("☰ Menu bar shown")
            menuBarHideTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: false) { [weak self] _ in
                guard let self, !self.config.showMenuBar else { return }
                removeStatusItem()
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

    private var graphAddressByApp: [String: [String]] = [:]

    private func rebuildGraphAddresses() {
        var map: [String: [String]] = [:]
        for (chain, target) in config.graph.leaves() {
            let key: String = switch target {
            case let .app(name): name.lowercased()
            case let .browserProfile(profile): profile.browser.appName.lowercased()
            }
            if map[key].map({ $0.count > chain.count }) ?? true {
                map[key] = chain
            }
        }
        graphAddressByApp = map
    }

    private func installWalk() {
        walk.config = config
        walk.acceptGraph = { [weak self] proposals in
            self?.acceptStarterGraph(proposals)
        }
        walk.persistStep = { [weak self] step in self?.store.setWalkStep(step) }
        walk.persistDoor = { [weak self] door in self?.store.setWalkDoor(door) }
        walk.openDoor = { [weak self] door in self?.openWalkDoor(door) }
        walk.grammarOffer = { Self.walkGrammarOffer() }
        walk.describeEngine = { WalkController.walkEngineAnswer($0) }
        walk.chooseEngine = { [weak self] engine in self?.setEditorModel(engine) }
        walk.enableEditor = { [weak self] in self?.setEditorEnabled(true, flash: "✓ The editor is on") }
        editorController?.onMarked = { [weak self] in self?.walk.notice(.editorMarked) }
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
        walk.lessonCompleted = { [weak self] lesson in
            guard let self else { return }
            store.setCurriculumRecord(
                Curriculum.completed(store.curriculumRecords[lesson], at: Moment.now.date), for: lesson,
            )
        }
        walk.lessonPassed = { [weak self] lesson in self?.billLesson(lesson) }
        coach.lessonDue = { [weak self] in
            guard let self, store.isKnown else { return nil }
            let record = observationStore.observations
            var settled: Set<Curriculum.Lesson> = []
            if store.walkDoor == .switcher {
                settled.insert(.launcher)
            }
            if config.editorEnabled {
                settled.insert(.editor)
            }
            if !store.state.breaths.isEmpty {
                settled.insert(.layouts)
            }
            let lastCoachOffer = record.ledger.map(\.lastOfferedAt)
                .filter { $0 != .distantPast }.max()
            return Curriculum.next(now: Moment.now.date, since: record.since,
                                   verbsLastUsed: record.verbsLastUsed ?? [:],
                                   records: store.curriculumRecords,
                                   walkDone: store.walkCompletedVersion != nil,
                                   settled: settled, lastCoachOffer: lastCoachOffer)
        }
        coach.showLesson = { [weak self] lesson in
            guard let self else { return }
            lessonAwaitingBill = lesson
            walk.showLesson(lesson)
            onMain(after: .seconds(Coach.seenSeconds)) { [weak self] in
                guard let self, walk.showingLesson == lesson else { return }
                billLesson(lesson)
            }
        }

        guard store.isKnown, store.walkCompletedVersion == nil, !updater.justUpdated else { return }
        welcomeOnceSettled(looks: 10)
    }

    private func welcomeOnceSettled(looks: Int) {
        onMain(after: .milliseconds(1200)) { [weak self] in
            guard let self else { return }
            if looks > 1, loginItemChecks > 0 || handingOverToLaunchd {
                welcomeOnceSettled(looks: looks - 1)
            } else {
                welcome()
            }
        }
    }

    private static let development = Bundle.main.object(forInfoDictionaryKey: "LodestarDevelopment") as? Bool == true

    private func installOpenings() {
        engine.openingDue = { [weak self] opening in
            guard let self, store.isKnown else { return false }
            return opening.isDue(shown: Set(store.openingsShown), used: Self.development ? [:] : observationStore.observations.verbsLastUsed ?? [:],
                                 hasLayouts: !store.state.breaths.isEmpty)
        }
        engine.starLanding = { [weak self] in
            guard let button = self?.statusItem?.button, let window = button.window, window.isVisible else { return nil }
            return StarLanding(frame: window.convertToScreen(button.convert(button.bounds, to: nil)),
                               onDark: button.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua)
        }
        engine.openingShown = { [weak self] opening in self?.store.setOpeningShown(opening.rawValue) }
    }

    private func welcome() {
        guard !store.openingsShown.contains(Opening.lodestar.rawValue) else {
            settleWelcome()
            return
        }
        playLodestar { [weak self] in self?.settleWelcome() }
    }

    static let allowTitle = "Allow Accessibility to Start"
    static let waitingNote = "⚠ Lodestar is waiting for Accessibility\nAllow it from the star in your menu bar, whenever you are ready"

    private func showTrust() {
        let trusted = Permissions.isTrusted
        for item in allowItems {
            item.isHidden = trusted
        }
        statusItem?.button?.appearsDisabled = !trusted
    }

    @objc private func allowAccessibility() {
        settleWelcome()
    }

    private func settleWelcome() {
        guard !Permissions.isTrusted else {
            store.markWalkCompleted(version: Lodestar.version)
            return
        }
        walk.declined = { [weak self] in
            self?.showTrust()
            self?.hud.flash(Self.waitingNote)
        }
        walk.askPermission { [weak self] in
            self?.store.markWalkCompleted(version: Lodestar.version)
            self?.showTrust()
            self?.hud.flash("✓ Ready\nHold [lode] any time to see your keys")
        }
    }

    private func playLodestar(then: @escaping () -> Void = {}) {
        let running = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap(\.localizedName)
        let proposals = config.graph.leaves().isEmpty
            ? StarterGraph.propose(running: running, existing: config.graph, reserved: Config.reservedTopLevel)
            : []
        var offered = engine.starMap()
        for proposal in proposals {
            offered.apps[proposal.letter] = [StarMap.App(.app(proposal.app), icon: actions.icon(forAppNamed: proposal.app))]
        }
        engine.play(.lodestar, offered: proposals.isEmpty ? nil : offered, readsKeys: !Permissions.isTrusted) {
            [weak self] outcome in
            if outcome == .finished(accepted: true), let problem = self?.acceptStarterGraph(proposals) {
                self?.hud.flash("✕ \(problem)")
            }
            then()
        }
    }

    @objc private func replayOpening(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String, let opening = Opening(rawValue: name) else { return }
        opening == .lodestar ? playLodestar() : engine.play(opening, readsKeys: !Permissions.isTrusted)
    }

    private func openingsItem() -> NSMenuItem {
        let item = NSMenuItem(title: "How Lodestar Works", action: nil, keyEquivalent: "")
        let menu = NSMenu()
        for opening in Opening.allCases {
            let entry = makeItem(opening.name, #selector(replayOpening), key: "")
            entry.representedObject = opening.rawValue
            menu.addItem(entry)
            if opening == .lodestar {
                menu.addItem(.separator())
            }
        }
        item.submenu = menu
        return item
    }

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
            let context = BrowserProfiles.withBrowsers(WebContext(config: config,
                                                                  mostRecent: mostRecentBrowserProfile()))
            guard case let .profile(resolution) = context.destination(pinned: nil, routedOn: url) else { return nil }
            return (resolution.profile, resolution.source.label)
        }
        meetings.setEnabled = { [weak self] enabled in self?.setMeetingsEnabled(enabled) }
        meetings.loadSpent = { [weak self] in self?.store.meetingSpent ?? [] }
        meetings.saveSpent = { [weak self] spent in self?.store.setMeetingSpent(spent) }
        meetings.config = config
    }

    private func setMeetingsEnabled(_ enabled: Bool, source: String = "Lodestar") -> String? {
        rewriteConfig(flash: enabled ? "✓ Meetings on" : "✓ Meetings off",
                      logged: "meetings.enabled \(enabled)", source: source)
        { tree in
            guard let updated = Json.setting(tree, path: ["meetings", "enabled"],
                                             to: .bool(enabled))
            else {
                throw Config.EditError.unparsed("meetings.enabled")
            }
            return updated
        }
    }

    private lazy var personKeeper: PersonKeeper = {
        let keeper = PersonKeeper(ring: vault.ring(.health))
        keeper.changed = { [weak self] in
            guard let self else { return }
            settings.config = config
        }
        keeper.flash = { [weak self] line in self?.hud.flash(line) }
        keeper.stripConfig = { [weak self] in
            guard let self else { return "lodestar is shutting down" }
            return rewriteConfig(flash: "", logged: "health: the facts about you moved to the sealed record") { tree in
                Person.configPaths.reduce(tree) { ConfigHistory.applying(nil, at: $1, to: $0) }
            }
        }
        return keeper
    }()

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
            if Person.paths.contains(dottedPath) {
                return personKeeper.set(dottedPath, to: value, healthOn: config.observationsHealth)
            }
            if dottedPath == "web.clicks.enabled", let wanted = value.bool,
               wanted != holdsBrowserRole()
            {
                wanted ? becomeDefaultBrowser() : standDownAsBrowser()
                settings.config = config
                return nil
            }
            let path = dottedPath.split(separator: ".").map(String.init)
            return rewriteConfig(flash: "✓ " + SettingsModel.changed(path, to: value, config: config, machine: settings.machineState()),
                                 logged: "settings \(dottedPath)", source: "Settings")
            { tree in
                guard let updated = Json.setting(tree, path: path, to: value) else {
                    throw Config.EditError.unparsed(dottedPath)
                }
                return updated
            }
        }
        settings.applyEntries = { [weak self] removals, sets in
            guard let self else { return "lodestar is shutting down" }
            let tables = Set((removals + sets.map(\.0)).map {
                $0.dropLast().joined(separator: ".")
            }).sorted().joined(separator: " ")
            return rewriteConfig(flash: "✓ " + SettingsModel.changed(removals + sets.map(\.0)),
                                 logged: "settings \(tables)", source: "Settings")
            { tree in
                var out = tree
                for path in removals {
                    out = Json.removingEntry(out, path: path)
                }
                for (path, value) in sets {
                    guard let updated = Json.settingEntry(out, path: path, to: value) else {
                        throw Config.EditError.unparsed(path.dropLast().joined(separator: "."))
                    }
                    out = updated
                }
                return out
            }
        }
        settings.editLetters = { [weak self] remove, add in
            guard let self else { return "lodestar is shutting down" }
            if let remove {
                return removeChainFromGraph(remove)
            }
            if let add {
                return addTargetToGraph(add.letters, target: add.app)
            }
            return nil
        }
        settings.machineState = { [weak self] in
            var state = SettingsModel.MachineState()
            state.breaths = self?.store.state.breaths.count ?? 0
            state.person = self?.personKeeper.person
            state.healthWarning = Retention.healthWarning(in: Paths.data,
                                                          bound: self?.config.healthBytes ?? Retention.healthBytes)
            switch self?.vault.ring(.health).availability {
            case let .paused(why):
                state.healthKeyProblem = "Paused for this launch: \(why.words). Nothing is read, written or deleted; Lodestar tries again at the next launch"
            case .keyLost:
                state.healthKeyProblem = "The key that opens the health record is gone. Nothing is being recorded, and nothing has been deleted"
                state.healthKeyLost = true
            default:
                break
            }
            state.editorModels = self?.editorModelsLine() ?? ""
            state.draftModels = self?.draftModelsLine() ?? ""
            state.draftModelsOffered = self?.earHost.offeredSize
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
                case let .some(status):
                    if #available(macOS 14.0, *), status == .fullAccess {
                        return "Granted"
                    }
                    if status == .authorized {
                        return "Granted"
                    }
                    if status == .notDetermined {
                        return "Not asked yet"
                    }
                    return "Denied"
                case nil: return "unknown"
                }
            }()
            state.browserRole = (self?.holdsBrowserRole() ?? false)
                ? "Lodestar holds the role now." : "Your browser holds the role."
            state.foundBrowsers = InstalledBrowsers.shared.browsers
            if case let .app(bundleID)? = self?.config.webDefault {
                state.defaultAppName = state.foundBrowsers.first { $0.bundleID == bundleID }?.name
                    ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
                    .map { FileManager.default.displayName(atPath: $0.path)
                        .replacingOccurrences(of: ".app", with: "")
                    }
            }
            var detected: [SettingsModel.DetectedProfile] = []
            for browser in Browser.allCases {
                for name in BrowserProfiles.displayNames(for: browser) {
                    detected.append(SettingsModel.DetectedProfile(
                        browser: browser.rawValue, browserLabel: browser.label, name: name,
                    ))
                }
            }
            state.detectedProfiles = detected
            state.browserAccess = BrowserProfiles.access()
            return state
        }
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
        settings.heardWheels = { [weak self] in self?.reversedWheels.sources() ?? [] }
        settings.heardSecurityKeys = { [weak self] in self?.keyLock.sources() ?? [] }
        keyLock.changed = { [weak self] in
            guard let self else { return }
            settings.config = config
        }
        settings.litWheels = { [weak self] in self?.reversedWheels.lit ?? [] }
        settings.miceShowing = { [weak self] showing in self?.reversedWheels.setDiscovering(showing) }
        reversedWheels.changed = { [weak self] in
            guard let self else { return }
            settings.config = config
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
        engine.editorAsks = { [weak self] in
            guard let self else { return false }
            return editorUnanswered && mayAskEditorConsent(wanted: true)
        }
        engine.onAskEditor = { [weak self] in self?.askEditorConsent() }
        engine.onTakingKeys = { [weak self] in
            guard let self, editorConsent.isShowing() else { return }
            editorConsent.withdraw()
            askEditorConsentWhenClear(after: 30)
        }
        engine.onOpenSettings = { [weak self] place in self?.settings.toggle(place: place) }
        engine.chipScope = { [weak self] in
            guard let self else { return nil }
            if meetings.chipVisible {
                return "Routing"
            }
            if coach?.chipVisible == true {
                return "Wellbeing"
            }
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

    private func wireStand() {
        stand.enabled = { [weak self] in self?.config.standEnabled ?? false }
        stand.quiet = { [weak self] in
            guard let self, let coach, let hud else { return false }
            return coach.engineQuiet() && !coach.suppressed() && !coach.chipVisible
                && hud.owner == .none && !presenting.isOn && !CameraProbe.anyCameraRunning()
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

    private func wireSecureInput() {
        secureInput.show = { [weak self] holder, onClick in
            guard let self else { return }
            if hud.owner != SurfaceOwner.none {
                hud.hide()
            }
            heldKey.show(holder, onClick: onClick)
        }
        secureInput.hide = { [weak self] keysBack in
            guard let self, heldKey.standing else { return }
            if keysBack, hud.owner == SurfaceOwner.none {
                heldKey.keysBack()
            } else {
                heldKey.hide()
            }
        }
        secureInput.start()
    }

    @objc private func openSettingsWindow() {
        settings.open()
    }

    private func configHistoryRecorded(_ recorded: ConfigHistoryRecorder.Recorded) {
        if recorded.source == "Settings" {
            redoGroups = []
        }
    }

    private func revertConfig(_ entries: [ConfigHistory.Entry],
                              to side: KeyPath<ConfigHistory.Entry, ConfigValue?>,
                              flash: String, source: String) -> Bool
    {
        let side: ConfigHistory.Side = side == \ConfigHistory.Entry.old ? .old : .new
        let problem = rewriteConfig(flash: flash, logged: "history", source: source) { tree in
            ConfigHistory.restoring(entries, to: side, in: tree)
        }
        if let problem {
            hud.flash("✕ \(problem)")
        }
        return problem == nil
    }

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

    private func redoSettingsChange() -> Bool {
        guard let group = redoGroups.popLast(), let first = group.first, revertConfig(group, to: \.new, flash: "↻ \(SettingsModel.historyTitle(first.path)) again",
                                                                                      source: "Redo") else { return false }
        undoneGroups.remove(first.group)
        return true
    }

    private var stateWarningFlashed: String?

    private func stateSettled() {
        if store.isKnown, olderCopyStanding == nil {
            let parked = parkedOnDiskAfterHandover ? store.parkedSpotsOnDisk() : store.parkedSpots
            parking.adopt(parked ?? [:])
        }
        if store.isKnown {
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

    private var ranBefore = false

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

    private func reportSealedRecord() {
        for name in [Vault.RingName.health, .logbook, .state] {
            let ring = vault.ring(name)
            Log.info("sealed: \(name.rawValue) key", ["state": "\(ring.availability)"])
        }
    }

    private func attachFocusOutline() {
        let outline = FocusOutlineSurface(model: model, layout: layout)
        focusOutline = outline
        let focus = model.onFocus, created = model.onCreated, destroyed = model.onDestroyed
        let changed = layout.onChange
        model.onFocus = { id in focus?(id); outline.refreshSoon() }
        model.onFocusLost = { outline.refreshSoon() }
        model.onCreated = { id in created?(id); outline.refreshSoon() }
        model.onDestroyed = { id in destroyed?(id); outline.refreshSoon() }
        model.onFrameChanged = { _ in outline.refreshSoon() }
        layout.onChange = { changed?(); outline.refreshSoon() }
        layout.onPlaced = { _ in outline.refreshSoon() }
    }

    private func keychainMayHaveUnlocked() {
        clipboardController?.keychainMayHaveUnlocked()
        stashKeyMayHaveReturned?()
        store?.retryIfPaused()
        guard vault.retry([.health, .logbook]) else { return }
        DispatchQueue.global(qos: .utility).async { [weak self, vault, observationStore, health] in
            vault.settle()
            DispatchQueue.main.async {
                observationStore?.resume()
                health.resume()
            }
            let migrated = (observationStore?.migrateLegacy() ?? RecordMigration()) + health.migrateLegacy()
            if migrated.files > 0 {
                Log.info("sealed: migration pass", ["sealed": migrated.files, "bytes": migrated.bytes])
            }
            _ = self
        }
    }

    private func performSettingsAction(_ action: String) {
        let privacy = "x-apple.systempreferences:com.apple.preference.security?"
        switch action {
        case "show-letters":
            settings.close()
            engine.showLetters()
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
        case "download-draft-models":
            store.setDraftModelsConsent(Moment.now.date)
            write(["draft", "model"], .string(""), flash: "✓ Speak’s models are on their way")
            earHost.fetchNow()
        case "clear-clipboard":
            clipboardController.clearHistory()
        case "delete-logbook":
            observationStore?.clearLogbook()
            hud.flash("✓ Logbook deleted")
        case "start-new-health":
            health.forgetBuffered()
            forgetPerson()
            if let folder = vault.ring(.health).startNewRecord() {
                health.startOver()
                hud.flash("✓ New health record · the old files are in \(folder)")
            } else {
                hud.flash("✕ Could not start a new health record — nothing changed")
            }
            settings.config = config
        case "delete-health":
            forgetPerson()
            health.forgetBuffered()
            observationStore?.clearHealth()
            health.startOver()
            hud.flash("✓ Health record deleted")
        default:
            Log.error("settings", ["unknown action": action])
        }
    }

    private func openWalkDoor(_ door: Walk.Door) {
        guard door == .write else { return }
        if !store.editorConsented {
            store.setEditorConsent(Moment.now.date)
        }
        guard !config.editorEnabled else { return }
        let noModel = config.editorModel.isEmpty
        if let problem = rewriteConfig(flash: "", logged: "editor.enabled", edit: { tree in
            guard var updated = Json.setting(tree, path: ["editor", "enabled"], to: .bool(true)) else {
                throw Config.EditError.unparsed("editor.enabled")
            }
            if noModel,
               let spelling = Json.setting(updated, path: ["editor", "model"], to: .string(EditorEngine.spelling.rawValue))
            {
                updated = spelling
            }
            return updated
        }) {
            hud.flash("✕ \(problem)")
        }
    }

    static func walkGrammarOffer() -> String? {
        let best = EditorEngine.resolved("")
        return best == .spelling ? nil : best.rawValue
    }

    private func setEditorModel(_ engine: String) {
        if let problem = rewriteConfig(flash: "✓ The editor reads with \(engine)", logged: "editor.model", edit: { tree in
            guard let updated = Json.setting(tree, path: ["editor", "model"], to: .string(engine)) else {
                throw Config.EditError.unparsed("editor.model")
            }
            return updated
        }) {
            hud.flash("✕ \(problem)")
        }
    }

    private func acceptStarterGraph(_ proposals: [StarterGraph.Proposal]) -> String? {
        guard !proposals.isEmpty else { return nil }
        let shown = proposals.map(\.letter).joined(separator: " ")
        return rewriteConfig(flash: "✓ Your apps are on \(shown)\nHold [lode] to see them", logged: "starter graph \(proposals.count)") { tree in
            var updated = tree
            for proposal in proposals {
                updated = try GraphJsonEditor.addingPath([proposal.letter],
                                                         target: proposal.app, in: updated)
            }
            return updated
        }
    }

    private func installClickHandler() {
        let handler = ClickHandler()
        handler.context = { [weak self] in
            WebContext(config: self?.config ?? Config(), mostRecent: nil)
        }
        handler.savedBrowser = { [weak self] in self?.config.webDefault.bundleID ?? "" }
        handler.flash = { [weak self] text in self?.hud?.flash(text) }
        handler.adoptIfUnconfigured = { [weak self] in self?.adoptBrowserRoleIfNeeded() }
        handler.observe = { [weak self] host, profile in
            self?.observationStore?.webOpened(host: host, profile: profile ?? "pass",
                                              source: "clicked")
        }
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

    private func icon(for target: GraphTarget) -> NSImage? {
        switch target {
        case let .app(name):
            actions?.icon(forAppNamed: name)
        case let .browserProfile(profile):
            actions?.icon(forAppNamed: profile.browser.appName)
        }
    }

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

    private var isInstalledBundle: Bool {
        Bundle.main.bundleIdentifier == Lodestar.bundleID
    }

    private func httpsHandler() -> String? {
        handler(forScheme: "https")
    }

    private func handler(forScheme scheme: String) -> String? {
        guard let probe = URL(string: "\(scheme)://example.com"),
              let application = NSWorkspace.shared.urlForApplication(toOpen: probe)
        else {
            return nil
        }
        return Bundle(url: application)?.bundleIdentifier
    }

    private func holdsBrowserRole() -> Bool {
        httpsHandler() == Lodestar.bundleID
    }

    private func currentDefaultBrowser() -> String? {
        guard let handler = httpsHandler(),
              handler != Lodestar.bundleID else { return nil }
        return handler
    }

    private func rememberDefaultBrowser() {
        guard config.webDefaultWritten.isEmpty,
              let handler = httpsHandler(),
              handler != Lodestar.bundleID else { return }
        Log.info("click", ["remembered-browser": handler])
        persistClickBrowser(handler)
    }

    private func writableClickBrowser(_ bundleID: String) -> String? {
        guard bundleID != Lodestar.bundleID else {
            Log.error("click", ["refused-browser": bundleID,
                                "why": "that is Lodestar — clicked links would loop back to us"])
            return nil
        }
        return bundleID
    }

    private func persistClickBrowser(_ bundleID: String) {
        guard let bundleID = writableClickBrowser(bundleID) else { return }
        var ignored: [String] = []
        config.webDefault = DefaultBrowser.parse(bundleID, problems: &ignored)
        let written = config.webDefault.written()
        config.webDefaultWritten = written
        do {
            try Config.edit { tree in
                guard let updated = Json.setting(tree, path: ["web", "default"],
                                                 to: .string(written))
                else {
                    throw Config.EditError.unparsed("web is not a section")
                }
                return updated
            }
        } catch {
            Log.error("default-browser", ["persist-failed": "\(error)"])
        }
    }

    private func adoptBrowserRoleIfNeeded() {
        guard holdsBrowserRole(), !config.webHandleClicks else { return }
        var browser = config.webDefault.bundleID
        var guessed = false
        if browser.isEmpty {
            guard let discovered = ClickHandler.discoverBrowser(),
                  let bundleID = Bundle(url: discovered)?.bundleIdentifier
            else {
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

    private static func shortBrowserName(_ bundleID: String) -> String {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            return bundleID
        }
        return url.deletingPathExtension().lastPathComponent
    }

    private func openDefaultBrowserSettings() {
        let pane = URL(string: "x-apple.systempreferences:com.apple.Desktop-Settings.extension")
        if let pane {
            SystemEvents.open(pane)
        }
        hud.flash("⚠ Choose Lodestar as your default browser\nThen links follow your rules")
    }

    private func becomeDefaultBrowser() {
        rememberDefaultBrowser()
        let policy = NSApp.activationPolicy()
        NSApp.setActivationPolicy(.regular)
        SystemEvents.activateLodestar()
        NSWorkspace.shared.setDefaultApplication(
            at: Bundle.main.bundleURL, toOpenURLsWithScheme: "https",
        ) { [weak self] error in
            DispatchQueue.main.async {
                NSApp.setActivationPolicy(policy)
                guard let self else { return }
                if let error {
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
                if let http = self.handler(forScheme: "http"),
                   http != Lodestar.bundleID
                {
                    NSWorkspace.shared.setDefaultApplication(
                        at: Bundle.main.bundleURL, toOpenURLsWithScheme: "http",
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

    private func standDownAsBrowser() {
        let saved = config.webDefault.bundleID
        recordClickSettings(enabled: false, browser: saved)
        let name = saved.isEmpty ? "your browser" : Self.shortBrowserName(saved)
        Log.info("default-browser", ["stood-down-to": saved.isEmpty ? "-" : saved])
        guard !saved.isEmpty,
              let application = NSWorkspace.shared.urlForApplication(withBundleIdentifier: saved)
        else {
            openDefaultBrowserSettings()
            return
        }
        NSWorkspace.shared.setDefaultApplication(at: application,
                                                 toOpenURLsWithScheme: "https")
        { [weak self] error in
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
        let seed = config.webDefaultWritten.isEmpty ? writableClickBrowser(browser) ?? "" : ""
        var ignored: [String] = []
        let written = DefaultBrowser.parse(seed, problems: &ignored).written()
        do {
            try Config.edit { tree in
                guard var updated = Json.setting(tree, path: ["web", "clicks", "enabled"],
                                                 to: .bool(enabled))
                else {
                    throw Config.EditError.unparsed("web.clicks is not a section")
                }
                if !written.isEmpty {
                    guard let withDefault = Json.setting(updated, path: ["web", "default"],
                                                         to: .string(written))
                    else {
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
        applyConfigReload(successFlash: "✓ Settings reloaded")
    }

    private func graphChains(to target: GraphTarget) -> [[String]] {
        guard case let .app(name) = target, let browser = appIndex.entry(named: name)?.bundleID,
              let known = Browser.allCases.first(where: { $0.bundleID == browser })
        else { return config.graph.chains(to: target) }
        return config.graph.chains(toBrowser: known, appNamed: name) { alias in
            self.appIndex.entry(named: alias)?.bundleID == browser
        }.compactMap { found in
            if case .app = found.target {
                return found.chain
            }
            return nil
        }
    }

    private func placeLetter(_ letters: [String], _ target: GraphTarget) -> String? {
        if let problem = config.graph.placeProblem(letters) {
            return problem
        }
        switch resolveGraphTarget(target.configValue) {
        case let .problem(problem):
            return problem
        case let .ok(value, label):
            let displaced = config.graph.target(at: letters)
            let moved = graphChains(to: target)
            let way = moved.first.map { "\n\(Self.keyed($0)) is free" }
                ?? displaced.flatMap { graphChains(to: $0).count == 1 ? "\n\($0.label) has no letter now" : nil } ?? ""
            return rewriteConfig(flash: "✓ \(Self.keyed(letters)) opens \(label)\(way)", logged: "letter \(letters.joined())") {
                try GraphJsonEditor.placing(letters, target: value, freeing: moved + (displaced == nil ? [] : [letters]), in: $0)
            }
        }
    }

    private static func keyed(_ letters: [String]) -> String {
        "[lode]" + letters.map { "[\($0)]" }.joined()
    }

    private func chainProblem(_ letters: [String]) -> String? {
        guard let first = letters.first else { return nil }
        if Config.reservedTopLevel.contains(first) {
            return "\(first) is reserved for a fixed verb"
        }
        for depth in 1 ... letters.count {
            let prefix = Array(letters[0 ..< depth])
            let shown = prefix.joined(separator: " ")
            switch config.graph.resolve(prefix) {
            case let .leaf(target):
                return "star \(shown) opens \(target.label)"
            case .deeper:
                if depth == letters.count {
                    return "star \(shown) leads to more letters, so add one"
                }
            case .miss:
                return nil
            }
        }
        return nil
    }

    private func excludeAppFromClipboard(_ bundleID: String) {
        do {
            try Config.edit { tree in
                guard let updated = Json.setting(tree,
                                                 path: ["clipboard", "exclude-apps", bundleID.lowercased()],
                                                 to: .bool(true))
                else {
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
        applyConfigReload(successFlash: "✓ Settings reloaded")
    }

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
        guard let profile = config.browserProfiles[parsed.canonical] else {
            return .problem("\(parsed.browser.label) has no profile named '\(parsed.display)'")
        }
        return .ok(value: profile.reference,
                   label: GraphTarget.browserProfile(profile).label)
    }

    private func addTargetToGraph(_ letters: [String], target: String, source: String = "Lodestar") -> String? {
        switch resolveGraphTarget(target) {
        case let .problem(problem): return problem
        case let .ok(value, label):
            if let problem = chainProblem(letters) {
                return problem
            }
            return rewriteConfig(flash: "✓ \(Self.keyed(letters)) opens \(label)", source: source) {
                try GraphJsonEditor.addingPath(letters, target: value, in: $0)
            }
        }
    }

    private func supersedeInGraph(old: [String], new: [String], target: String, source: String = "Lodestar") -> String? {
        let value: String, label: String
        switch resolveGraphTarget(target) {
        case let .problem(problem): return problem
        case let .ok(resolved, name): (value, label) = (resolved, name)
        }
        if let problem = chainProblem(new) {
            return problem
        }
        return rewriteConfig(flash: "✓ \(Self.keyed(new)) opens \(label)\n\(Self.keyed(old)) is free", source: source) {
            let pruned = try GraphJsonEditor.deletingPath(old, in: $0)
            return try GraphJsonEditor.addingPath(new, target: value, in: pruned)
        }
    }

    private func removeChainFromGraph(_ letters: [String], source: String = "Lodestar") -> String? {
        rewriteConfig(flash: "✓ \(Self.keyed(letters)) is free", source: source) {
            try GraphJsonEditor.deletingPath(letters, in: $0)
        }
    }

    private func addWebLink(name: String, url: String, profileKey: String?) -> String? {
        let key = WebJsonEditor.normalizeName(name)
        if let problem = WebJsonEditor.nameProblem(key, url: url, existing: config.webLinks) {
            return problem
        }
        return rewriteConfig(flash: "✓ [lode][⏎] \(key) opens \(url)", logged: "link \(key)") {
            try WebJsonEditor.addingLink(name: key, url: url, profileKey: profileKey, in: $0)
        }
    }

    private func removeWebLink(name: String) -> String? {
        let key = WebJsonEditor.normalizeName(name)
        return rewriteConfig(flash: "✓ Removed \(key)") {
            try WebJsonEditor.removingLink(name: key, in: $0)
        }
    }

    private func addWebRoute(pattern: String, profileKey: String, source: String = "Lodestar") -> String? {
        let key = WebJsonEditor.normalizePattern(pattern)
        if let problem = WebJsonEditor.patternProblem(key, profileKey: profileKey,
                                                      existing: config.webRoutes)
        {
            return problem
        }
        return rewriteConfig(flash: "✓ \(key) → \(profileKey)",
                             logged: "route → \(profileKey)", source: source)
        {
            try WebJsonEditor.addingRoute(pattern: key, profileKey: profileKey, in: $0)
        }
    }

    private func removeWebRoute(pattern: String) -> String? {
        let key = WebJsonEditor.normalizePattern(pattern)
        return rewriteConfig(flash: "✓ Removed route \(key)", logged: "route removed") {
            try WebJsonEditor.removingRoute(pattern: key, in: $0)
        }
    }

    private func rewriteConfig(flash: String, logged: String? = nil, source: String = "Lodestar",
                               edit: ([String: ConfigValue]) throws -> [String: ConfigValue]) -> String?
    {
        do {
            try Config.edit(source: source, edit)
        } catch {
            return FailureWords.sentence(forEdit: error, doing: "config-edit: could not write the config")
        }
        Log.info("config-edit", ["edit": logged ?? flash])
        applyConfigReload(successFlash: flash)
        return nil
    }

    private func applyEditor(_ config: Config) {
        let engine = EditorEngine.resolved(config.editorModel)
        if !config.editorModel.isEmpty, engine.rawValue != config.editorModel {
            Log.info("editor", ["model": config.editorModel, "unavailable": EditorEngine(rawValue: config.editorModel)
                    .flatMap { EditorEngine.unavailable($0) } ?? "unknown", "using": engine.rawValue])
        }
        let consented = store.editorConsented
        if !store.isKnown {
        } else if config.editorEnabled, !consented {
            if !editorConsent.isShowing() {
                let justTurnedOn = editorAnnounced && !editorWasOn
                if mayAskEditorConsent(wanted: justTurnedOn), justTurnedOn {
                    askEditorConsent()
                } else {
                    askEditorConsentWhenClear(after: 3)
                }
            }
        } else {
            editorConsent.withdraw()
        }
        let running = config.editorEnabled && consented
        if running, editorController?.enabled == false, editorAnnounced {
            hud.showVoice(sentence: "Mistakes get a line beneath them in anything you write, in every app",
                          keymap: Coach.Keymap(keys: ["lode", "⇥"], target: "put a letter on each mark"),
                          detail: EditorConsent.cost(of: engine), rows: [], owner: .flash, seconds: 9)
        }
        editorAnnounced = true
        editorWasOn = config.editorEnabled
        if let previous = editorController?.engine, previous != engine, EditorManifest.forEngine(engine) == nil {
            let removed = EditorModels.removeAll(except: engine,
                                                 alsoKeeping: Set([earHost.wantedCleanup?.manifest.folder].compactMap(\.self)))
            if let (gone, gb) = removed.first {
                hud.flash(String(format: "✓ Removed the %@ model's %.1f GB", gone.name, gb))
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
        if running, let manifest = EditorManifest.forEngine(engine), EditorModels.directory(for: engine) == nil {
            if earHost.fetchingCleanup?.folder != manifest.folder {
                editorDownload.fetch(engine)
            } else if editorDownload.engine != nil {
                editorDownload.cancel()
            }
        } else if let fetching = editorDownload.engine {
            editorDownload.cancel(keepingPartial: !running && fetching == engine)
        }
        editorController?.refreshModel()
    }

    private func toldWords(_ config: Config) -> [String] {
        DraftVocabulary.told(config.draftWords, recent: recentWords.order)
    }

    private func refreshToldWords() {
        let told = toldWords(config)
        guard told != draftController?.earContext else { return }
        draftController?.earContext = told
        wireIntent(config)
    }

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

    private func pruneModels() {
        let speak = earHost.wantedCleanup?.manifest.folder
        guard editorDownload.model == nil else { return }
        EditorModels.removeAll(except: EditorEngine.resolved(config.editorModel), alsoKeeping: Set([speak].compactMap(\.self)))
    }

    private var editorUnanswered: Bool {
        store.isKnown && config.editorEnabled && !store.editorConsented
    }

    private func askEditorConsent() {
        editorConsent.ask(detail: EditorConsent.cost(of: EditorEngine.resolved(config.editorModel)))
        askEditorConsentWhenClear(after: 30)
    }

    private func mayAskEditorConsent(wanted: Bool) -> Bool {
        EditorConsent.mayAsk(answerable: Permissions.isTrusted, openingUp: engine.openingUp, lessonUp: walk.isUp,
                             screenClear: hud.owner == .none && engine.isQuiet, wanted: wanted)
    }

    private func askEditorConsentWhenClear(after seconds: TimeInterval) {
        guard !editorAskPending else { return }
        editorAskPending = true
        onMain(after: .seconds(seconds)) { [weak self] in
            guard let self else { return }
            editorAskPending = false
            guard editorUnanswered, !editorConsent.isShowing() else { return }
            guard mayAskEditorConsent(wanted: false) else {
                askEditorConsentWhenClear(after: 30)
                return
            }
            askEditorConsent()
        }
    }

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

    private func editorModelsLine() -> String {
        if let fetching = editorDownload.status {
            return "Its model is on its way: \(fetching.lowercased())"
        }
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

    private func askDraftConsentWhenClear(after seconds: TimeInterval) {
        onMain(after: .seconds(seconds)) { [weak self] in
            guard let self, store.isKnown, !self.store.draftModelsConsented, config.draftModel.isEmpty,
                  earHost.needsDownload, !self.draftConsent.isShowing(),
                  draftController?.isOpen != true else { return }
            guard hud.owner == .none else {
                askDraftConsentWhenClear(after: 30)
                return
            }
            draftConsent.ask(detail: "About \(earHost.downloadSize), downloaded once in the background")
        }
    }

    private func write(_ path: [String], _ value: ConfigValue, flash: String) {
        let dotted = path.joined(separator: ".")
        if let problem = rewriteConfig(flash: flash, logged: dotted, edit: { tree in
            guard let updated = Json.setting(tree, path: path, to: value) else {
                throw Config.EditError.unparsed(dotted)
            }
            return updated
        }) {
            hud.flash("✕ \(problem)")
        }
    }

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

    @objc private func reloadConfig() {
        ConfigWatcher.reloadThenApply(try? ConfigStore.store()) { [weak self] in
            self?.applyConfigReload(successFlash: "✓ Settings reloaded")
        }
    }

    private func applyConfigReload(successFlash: String) {
        let result = Config.loadSnapshot(reload: false)
        var loaded = result.config
        let loadProblems = result.problems
        let snapshot = result.snapshot
        FirefoxLocks.forget()
        InstalledBrowsers.shared.refresh()
        let problems = loadProblems
            + ConfigDoctor.groundTruthProblems(loaded)
            + ConfigDoctor.semanticWarnings(loaded, appIndex: appIndex)
        loaded.registerDetected(BrowserProfiles.detected())
        BrowserProfiles.prefetch(fresh: true) { [weak self] in self?.adoptDetectedProfiles() }
        let oldStartAtLogin = config.startAtLogin
        recordGraphEpochs(old: config, new: loaded, problems: loadProblems,
                          fileProblem: snapshot?.problem != nil)
        config = loaded
        Keys.apply(overrides: loaded.keyOverrides)
        reversedWheels.configure(loaded.reversedWheels)
        keyLock.configure(enabled: loaded.lockEnabled, keys: loaded.lockKeys)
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
        clipboardController.checkClearRequest()
        if let clears = observationStore?.consumeClearRequest(), clears.logbook || clears.health {
            if clears.logbook {
                observationStore?.clearLogbook()
            }
            if clears.health {
                forgetPerson()
                health.forgetBuffered()
                observationStore?.clearHealth()
                health.startOver()
            }
            hud.flash(clears.logbook && clears.health ? "⌂ logbook and health cleared"
                : clears.logbook ? "⌂ logbook cleared" : "⌂ health cleared")
        }
        coach?.enabled = loaded.coachEnabled && loaded.logbookEnabled
        meetings.config = loaded
        walk.config = loaded
        settings.config = loaded
        movePersonOutOfConfig()
        coach?.scheduleRefresh(after: 2)
        #if DEBUG
            armCoachDemoIfRequested()
        #endif
        rebuildGraphAddresses()
        if loaded.startAtLogin != oldStartAtLogin {
            reconcileLoginItem()
        }
        if config.showMenuBar {
            menuBarHideTimer?.invalidate()
            menuBarHideTimer = nil
            createStatusItem()
        } else if menuBarHideTimer == nil {
            removeStatusItem()
        }
        for problem in problems {
            Log.error("config", ["problem": problem])
        }
        if let broken = snapshot?.problem {
            let name = Config.file.lastPathComponent
            switch broken {
            case .unparsable:
                let at = ConfigStore.location(of: broken).map { " (\(name):\($0.line):\($0.column))" } ?? ""
                hud.flash("⚠ The config file does not parse\(at)\nFix it and save again")
            case .unreadable:
                hud.flash("⚠ The config file cannot be read\nFix it and save again")
            }
        } else if problems.isEmpty {
            if !successFlash.isEmpty {
                hud.flash(successFlash)
            }
        } else {
            hud.flash("⚠ \(problems[0])" + (problems.count > 1 ? "\n\(problems.count - 1) more, listed by lodestar check" : ""))
        }
        if let snapshot {
            configWatcher?.didApply(snapshot)
        }
        Log.info("config-reload", [
            "graph": graphAddressByApp.count, "links": loaded.webLinks.count,
            "routes": loaded.webRoutes.count, "profiles": loaded.browserProfiles.count,
            "problems": problems.count,
            "start-at-login": loaded.startAtLogin,
        ])
    }

    private func adoptDetectedProfiles() {
        let before = config.browserProfiles
        config.registerDetected(BrowserProfiles.detected())
        guard config.browserProfiles != before else { return }
        webBar?.config = config
        meetings.config = config
        walk.config = config
        settings.config = config
    }

    private var epochGraphBaseline: [String: String]?

    private func recordGraphEpochs(old: Config, new: Config, problems: [String], fileProblem: Bool) {
        guard let store = observationStore else { return }
        func leafMap(_ config: Config) -> [String: String] {
            Dictionary(config.graph.leaves().map {
                (Observations.key($0.chain), $0.target.label)
            }, uniquingKeysWith: { first, _ in first })
        }
        let oldLeaves = epochGraphBaseline ?? leafMap(old)
        guard !fileProblem, !problems.contains(where: { $0.hasPrefix("graph") }) else {
            epochGraphBaseline = oldLeaves
            Log.info("config-epochs", ["held": "graph parse had problems"])
            return
        }
        let newLeaves = leafMap(new)
        epochGraphBaseline = newLeaves
        for change in GraphEpochs.diff(old: oldLeaves, new: newLeaves) {
            store.epochBumped(address: change.address, change: change.change, to: change.to)
        }
    }

    private var undoneGroups: Set<Int> = []
    private var redoGroups: [[ConfigHistory.Entry]] = []
    private var configWatcher: ConfigWatcher?
    private var configHistory: ConfigHistoryRecorder?

    private func startConfigWatch() {
        let store: ConfigStore.Store
        do {
            store = try ConfigStore.store()
        } catch {
            Log.error("config-watch: could not open the config", ["error": "\(error)"])
            return
        }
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

    private func configArrived() {
        Log.info("config-autoreload", ["trigger": "file-saved"])
        applyConfigReload(successFlash: "✓ Settings reloaded")
    }

    private func reconcileLoginItem() {
        let bundlePath = Bundle.main.bundlePath
        guard bundlePath.hasSuffix("lodestar.app") else { return }
        if bundlePath.contains("/AppTranslocation/") {
            hud.flash("⚠ Move Lodestar to Applications\nThen open it again")
            Log.error("running translocated — asked the user to move the app")
            return
        }
        guard Updater.isInstalled(bundlePath: bundlePath,
                                  home: Paths.userHome.path)
        else {
            Log.info("login-item", ["skipped": "not installed in an Applications folder"])
            return
        }
        for bin in ["/opt/homebrew/bin", "/usr/local/bin"] {
            guard FileManager.default.isWritableFile(atPath: bin) else { continue }
            let link = bin + "/lodestar"
            switch CLILink.maintain(link: link, target: bundlePath + "/Contents/MacOS/lodestar") {
            case .current: break
            case .created: Log.info("login-item", ["cli-link": "created", "path": link])
            case let .replaced(was): Log.info("login-item", ["cli-link": "replaced", "path": link, "was": was])
            case let .leftAlone(why):
                Log.warning("login-item", ["cli-link": "left alone, it is not Lodestar's", "path": link, "why": why])
            case let .failed(why): Log.error("login-item", ["cli-link": "failed", "path": link, "why": why])
            }
            break
        }
        let agent = Paths.userHome
            .appendingPathComponent("Library/LaunchAgents/com.vaccone.lodestar.plist")
        let exists = FileManager.default.fileExists(atPath: agent.path)
        if config.startAtLogin {
            let job = LoginAgent.job(binary: "\(bundlePath)/Contents/MacOS/lodestar")
            guard let plist = try? PropertyListSerialization.data(
                fromPropertyList: job, format: .xml, options: 0,
            ) else {
                Log.error("login-item", ["error": "could not build the job description"])
                return
            }
            var rewritten = false
            if (try? Data(contentsOf: agent)) != plist {
                do {
                    try LoginAgent.install(plist, at: agent)
                    Log.info("login-item", ["action": exists ? "updated" : "installed"])
                    rewritten = exists
                } catch {
                    Log.error("login-item", ["write-failed": "\(error)", "readopt": "skipped"])
                    return
                }
            }
            readoptIfUnsupervised(agent: agent, definitionChanged: rewritten)
        } else if !config.startAtLogin, exists {
            do {
                try FileManager.default.removeItem(at: agent)
                Log.info("login-item", ["action": "removed"])
            } catch {
                Log.error("login-item", ["remove-failed": "\(error)"])
            }
        }
    }

    private static func agentJobState() -> LoginAgent.State {
        let command = Command("/bin/launchctl", ["list", UninstallPlan.agentLabel],
                              environment: Programs.environment, errors: .discard)
        switch Programs.runBlocking(command, timeout: Self.launchctlDeadline) {
        case let .failure(error):
            return .unknown("launchctl could not be run: \(error)")
        case let .success(result) where result.timedOut:
            return .unknown("launchctl did not answer in \(Self.launchctlDeadline)")
        case let .success(result):
            guard let exit = result.exit else { return .unknown("launchctl could not be stopped") }
            return LoginAgent.state(exitStatus: exit.status, output: result.outputText)
        }
    }

    static let launchctlDeadline: Duration = .seconds(5)

    private var loginItemChecks = 0
    private var readyAwaitingLoginItem: String?

    private func readoptIfUnsupervised(agent: URL, definitionChanged: Bool) {
        loginItemChecks += 1
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let state = Self.agentJobState()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                readopt(state: state, agent: agent, definitionChanged: definitionChanged)
                loginItemChecks -= 1
                if loginItemChecks == 0, let detail = readyAwaitingLoginItem {
                    readyAwaitingLoginItem = nil
                    flashReady(detail)
                }
            }
        }
    }

    private func readopt(state: LoginAgent.State, agent: URL, definitionChanged: Bool) {
        let me = ProcessInfo.processInfo.processIdentifier
        switch LoginAgent.readoption(state: state, definitionChanged: definitionChanged, me: me) {
        case .nothing:
            return
        case let .unreadable(why):
            Log.error("login-item", ["launchd": "could not be read, so nothing was changed", "why": why])
            return
        case let .reload(pid):
            Log.info("login-item", ["action": "loading the new definition", "agent-pid": pid])
            reloadAgent(agent)
            return
        case let .kickstart(pid):
            Log.info("login-item", ["action": "readopting", "agent-pid": pid])
            handingOverToLaunchd = runLaunchctl(["kickstart", "gui/\(getuid())/com.vaccone.lodestar"])
        case .bootstrap:
            Log.info("login-item", ["action": "bootstrapping the agent"])
            handingOverToLaunchd = runLaunchctl(["bootstrap", "gui/\(getuid())", agent.path])
        }
        if !handingOverToLaunchd {
            Log.error("login-item", ["handover": "failed, staying resident"])
        }
    }

    private func reloadAgent(_ agent: URL) {
        guard let helper = DetachedProcess.spawn(["/bin/sh", "-c", LoginAgent.reload, "lodestar", agent.path]) else {
            Log.error("login-item", ["handover": "failed, staying resident"])
            return
        }
        handingOverToLaunchd = true
        DetachedProcess.onFailure(of: helper) { [weak self] exit in
            guard let self else { return }
            Log.error("login-item", ["handover": "failed, staying resident", "exit": "\(exit)"])
            handingOverToLaunchd = false
            updater.acknowledgeBoot()
        }
    }

    private var handingOverToLaunchd = false

    private func flashReady(_ detail: String) {
        guard loginItemChecks == 0 else {
            readyAwaitingLoginItem = detail
            return
        }
        guard !handingOverToLaunchd else {
            Log.info("ready withheld: handing over to launchd's instance")
            return
        }
        hud.showVoice(sentence: Self.readyNote, keymap: Self.readyKeymap, detail: nil, rows: [],
                      owner: .flash, seconds: 2.5, mark: 1)
        Log.info("ready: \(detail)")
        updater.acknowledgeBoot()
    }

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
    static let accessibilityDetail = "Allow it in System Settings and Lodestar wakes on its own"
    static let readyKeymap = Coach.Keymap(keys: ["lode", "␣"], target: "Launcher")

    private func voice(_ sentence: String, detail: String?, mark: Double? = nil, stands: Bool = false) {
        hud.showVoice(sentence: sentence, detail: detail, rows: [], owner: .flash,
                      seconds: stands ? Self.standingNoteCeiling : Readability.flashSeconds(for: sentence),
                      mark: mark)
    }

    static let standingNoteCeiling: TimeInterval = 180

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

    private func mostRecentBrowserProfile(in only: Browser? = nil) -> BrowserProfile? {
        let browsers = (only ?? config.webDefault.browser).map { Set([$0]) }
            ?? Set(config.browserProfiles.values.map(\.browser))
        let windows = browsers
            .flatMap { model.aliveWindows(bundleID: $0.bundleID) }
            .sorted { ($0.lastFocused ?? .distantPast, $0.id) > ($1.lastFocused ?? .distantPast, $1.id) }
        for window in windows {
            for profile in config.browserProfiles.values
                where profile.browser.bundleID == window.bundleID && BrowserProfiles.matches(window, profile)
            {
                return profile
            }
        }
        return nil
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }

    private static let pidFile = Paths.pidFile
    private static let purged = Mutex(false)
    private static let runMarker = Paths.data.appendingPathComponent("last-run")
    private var crashedLastRun = false

    private static func uncleanExitMarkerStands() -> Bool {
        guard let text = try? String(contentsOf: runMarker, encoding: .utf8) else { return false }
        return RunMarker.diedUncleanly(contents: text, isAlive: { kill($0, 0) == 0 })
    }

    private func takeOverPidFile() {
        let instance = SingleInstance(files: .init(lock: Paths.lockFile, pid: Self.pidFile))
        guard let standing = instance.takeOver().standing else { return }
        olderCopyStanding = standing
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let outcome = instance.awaitStanding(standing, upTo: 60)
            DispatchQueue.main.async { self?.olderCopyEnded(outcome) }
        }
    }

    private func olderCopyEnded(_ outcome: SingleInstance.Outcome) {
        actions?.holdsParked = true
        guard outcome.standing == nil else {
            Log.error("instance: the older copy still stands, so its parked windows stay with it")
            actions?.saveParked()
            return
        }
        olderCopyStanding = nil
        parkedOnDiskAfterHandover = true
        guard store != nil, let parked = store.parkedSpotsOnDisk() else { return }
        Log.info("instance: taking up the parked windows the older copy left", [
            "parked": "\(parked.count)", "lock": outcome.holdsLock ? "held" : "not held",
        ])
        parking.adopt(parked)
        actions?.saveParked()
    }

    private func installSignalHandler() {
        defer {
            if reloadAskedDuringLaunch.exchange(false, ordering: .relaxed) {
                kill(getpid(), SIGUSR2)
            }
        }
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler {
            Log.info("SIGTERM — shutting down gracefully")
            NSApp.terminate(nil)
        }
        source.resume()
        signalSource = source

        signal(SIGUSR1, SIG_IGN)
        let dump = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
        dump.setEventHandler { [weak self] in self?.dumpState() }
        dump.resume()
        dumpSource = dump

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
      observations clear   delete both records (--habits or --health for one)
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
      transcribe <file> [--name <term>]…
                                  hear a file with dictation's ear and print the words;
                                  each --name is a term to lean toward

    Add --json to any of them for the whole answer rather than a line.

    The app itself is started by its login agent (scripts/install-app.sh).
    Reference: GUIDE.md · agents: AGENTS.md
    """)
}

if !cliArguments.isEmpty {
    Log.stdoutEnabled = false
}

if cliArguments.isEmpty && getppid() != 1 {
    printUsage()
    exit(0)
}

if cliArguments.first == "config" {
    runConfigVerb(Array(cliArguments.dropFirst()))
}

if let first = cliArguments.first, ControlClient.verbs.contains(first) {
    ControlClient.run(Array(cliArguments))
}

if Array(cliArguments.prefix(2)) == ["editor", "check"] {
    Log.stdoutEnabled = false
    do throws(PolicyError<Never>) {
        try exit(runBlocking(timeout: .seconds(300), label: "editor.check") { await EditorCheck.run() })
    } catch {
        print("✕ the check could not finish: \(error)")
        exit(1)
    }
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

switch DestructiveCommand.verdict(on: Array(cliArguments)) {
case .proceed:
    break
case .help:
    Log.stdoutEnabled = true
    printUsage()
    exit(0)
case let .refused(why):
    print("✕ \(why). Nothing was changed")
    exit(64)
}

if cliArguments.contains("observations") {
    runObservations(clear: cliArguments.contains("clear"),
                    logbookOnly: cliArguments.contains("--logbook") || cliArguments.contains("--habits"),
                    healthOnly: cliArguments.contains("--health"),
                    engine: cliArguments.contains("engine"))
}

if cliArguments.contains("clipboard") {
    if cliArguments.contains("clear") {
        Log.stdoutEnabled = false
        guard let vault = try? Vault.system() else {
            print("✕ the keychain is not available to this process")
            exit(69)
        }
        switch ClipboardStore.clearOnDisk(vault: vault) {
        case let .refused(why):
            print("✕ the clipboard history is sealed and its key is unavailable (\(why)) — nothing was cleared. Try again when the keychain is unlocked.")
            exit(69)
        case .clearedKeyKept:
            print("✓ clipboard history cleared (its key could not be destroyed: the keychain did not answer; nothing is left under it)")
        case .cleared:
            print("✓ clipboard history cleared")
        }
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
    Log.stdoutEnabled = true
    exit(SelfTest.run() ? 0 : 1)
}

if cliArguments.contains("--help") || cliArguments.contains("help") || cliArguments.contains("-h") {
    Log.stdoutEnabled = true
    printUsage()
    exit(0)
}

#if DEBUG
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

pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0)

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
withAmbient({
    $0.instrumentation = CompositeInstrumentation([$0.instrumentation, StoicLog(alsoInfoFor: ["xpc."])])
    $0.presenter = .foundation
}) {
    app.run()
}
