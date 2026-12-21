import AppKit
import LodestarClipboard
import LodestarConfig
import LodestarCore
import LodestarEditor
import LodestarRecords
import LodestarShell
import LodestarText
import LodestarWindows

package final class WalkController: NSObject {
    package static func walkEngineAnswer(_ raw: String) -> String {
        guard let engine = EditorEngine(rawValue: raw) else { return raw }
        if let manifest = EditorManifest.forEngine(engine) {
            return String(format: "download %@, %.1f GB", engine.name, Double(manifest.total) / 1e9)
        }
        return "use \(engine.name), Apple's own model"
    }

    package var config = Config()
    package var acceptGraph: ([StarterGraph.Proposal]) -> String? = { _ in "the graph is unavailable" }
    package var persistStep: ((Int) -> Void)?
    package var persistDoor: ((Walk.Door) -> Void)?
    package var markCompleted: (() -> Void)?
    package var openDoor: ((Walk.Door) -> Void)?
    package var grammarOffer: () -> String? = { nil }
    package var describeEngine: (String) -> String = { $0 }
    package var chooseEngine: ((String) -> Void)?
    package var lessonCompleted: ((Curriculum.Lesson) -> Void)?
    package var lessonPassed: ((Curriculum.Lesson) -> Void)?
    package var enableEditor: (() -> Void)?

    private var walk: Walk?
    private var chosen: Walk.Door?
    private var lesson: Curriculum.Lesson?
    private var lessonDone = false
    private var lessonHide: Task<Void, Never>?

    private let door = KeyablePanel(
        contentRect: BarTheme.unplaced,
        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true,
    )
    private let doorRoot = NSView()

    private let card = Ceramic.makePanel(level: .floating)
    private let cardRoot = NSView()

    private static let welcomeWidth: CGFloat = 660
    private static let doorWidth: CGFloat = 480
    private static let cardWidth: CGFloat = 348
    private static let inset = Grid.section
    private static let pictureAspect: CGFloat = 0.75
    private static let cardText: CGFloat = cardWidth - inset * 2

    private enum Page { case welcome, permission, waiting }
    private var page: Page = .welcome

    private var prompted = false
    private var awaitingGrant = false
    private var settingsIsOurs = false
    private static let settingsBundleID = "com.apple.systempreferences"
    private var sawSettings = false
    private var waited: Double = 0
    private var trustPoll: Task<Void, Never>?
    private var noteCopied = false
    private var askedByMac = false
    private static let readingSeconds: Double = 60

    static func waitingLine(asked: Bool) -> String {
        (asked ? "Press Open System Settings, then switch Lodestar on in the list. "
            : "In System Settings, switch Lodestar on in the list. ")
            + "This card continues the moment you do."
    }

    private var onlyPermission: (() -> Void)?

    #if DEBUG
        private var forceUntrusted = false
        private var forceStandardAccount = false
    #endif

    private var trusted: Bool {
        #if DEBUG
            if forceUntrusted {
                return false
            }
            if ProcessInfo.processInfo.environment["LODESTAR_UNTRUSTED"] != nil {
                return false
            }
        #endif
        return Permissions.isTrusted
    }

    private var administrator: Bool {
        #if DEBUG
            if forceStandardAccount {
                return false
            }
        #endif
        return Permissions.isAdministrator
    }

    override package init() {
        super.init()
        door.level = .modalPanel
        door.isOpaque = false
        door.backgroundColor = .clear
        door.isReleasedWhenClosed = false
        door.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]
        SoftShadow.host(doorRoot, in: door, cornerRadius: BarTheme.surfaceRadius)
        _ = Ceramic.installPane(in: doorRoot, cornerRadius: BarTheme.surfaceRadius)
        door.onKeyDown = { [weak self] event in
            guard let self, let key = Keys.name(for: Int64(event.keyCode)) else { return false }
            return doorKey(key)
        }
        SoftShadow.host(cardRoot, in: card, cornerRadius: BarTheme.surfaceRadius)
        _ = Ceramic.installPane(in: cardRoot, cornerRadius: BarTheme.surfaceRadius)
        Movable.enable(door)
        Movable.enable(card)
    }

    var doorVisible: Bool {
        door.isVisible
    }

    package var cardVisible: Bool {
        card.isVisible
    }

    package var isUp: Bool {
        doorVisible || cardVisible
    }

    package var showingLesson: Curriculum.Lesson? {
        cardVisible ? lesson : nil
    }

    package func show(resumeAt: Int? = nil, door resumeDoor: Walk.Door? = nil) {
        guard !isUp else {
            if awaitingGrant {
                stopWaiting(granted: false)
            }
            return
        }
        #if DEBUG
            if let jump = ProcessInfo.processInfo.environment["LODESTAR_WALK_STEP"], let step = Int(jump) {
                let named = ProcessInfo.processInfo.environment["LODESTAR_WALK_DOOR"].flatMap(Walk.Door.init(rawValue:))
                beginWalk(named ?? .switcher, at: step)
                return
            }
        #endif
        if trusted, let resumeDoor, let step = resumeAt, step > 0 {
            chosen = resumeDoor
            beginWalk(resumeDoor, at: step)
        } else {
            chosen = nil
            page = .welcome
            showDoor()
        }
    }

    package func askPermission(granted: @escaping () -> Void) {
        guard !isUp else { return }
        chosen = nil
        onlyPermission = granted
        page = .permission
        showDoor()
    }

    private func hideAll() {
        onlyPermission = nil
        trustPoll?.cancel(); trustPoll = nil
        awaitingGrant = false
        settingsIsOurs = false
        door.orderOut(nil)
        card.orderOut(nil)
        lesson = nil
        lessonDone = false
        lessonHide?.cancel(); lessonHide = nil
    }

    package func showLesson(_ lesson: Curriculum.Lesson) {
        guard !isUp else { return }
        self.lesson = lesson
        lessonDone = false
        renderCard()
        Log.info("walk", ["lesson": lesson.rawValue])
    }

    private func noticeLesson(_ lesson: Curriculum.Lesson, _ signal: Walk.Signal) {
        guard !lessonDone, signal == Self.completion(of: lesson) else { return }
        lessonDone = true
        lessonCompleted?(lesson)
        Log.info("walk", ["lesson": lesson.rawValue, "completed": true])
        if lesson == .editor {
            enableEditor?()
        }
        renderCard()
        lessonHide = onMain(after: .milliseconds(3500)) { [weak self] in self?.hideLesson() }
    }

    private func hideLesson() {
        lessonHide?.cancel(); lessonHide = nil
        lesson = nil
        lessonDone = false
        card.orderOut(nil)
    }

    static func completion(of lesson: Curriculum.Lesson) -> Walk.Signal {
        switch lesson {
        case .launcher: .launcherPick
        case .editor: .assent
        case .inside: .hintsEnded
        case .web: .webBarOpened
        case .clipboard: .clipboardOpened
        case .sheet: .cheatOpened
        case .draft: .draftOpened
        case .select: .selectEnded
        case .commands: .commandsOpened
        case .scroll: .scrollEnded
        case .beside: .besideSummon
        case .places: .placeJumped
        case .letters: .lettersOpened
        case .layouts: .layoutsOpened
        }
    }

    package func notice(_ signal: Walk.Signal) {
        if let lesson, cardVisible {
            noticeLesson(lesson, signal)
            return
        }
        guard cardVisible, walk != nil, walk?.isDone != true else { return }
        let effects = walk!.handle(signal)
        guard !effects.isEmpty else { return }
        perform(effects)
        renderCard()
    }

    private func perform(_ effects: [Walk.Effect]) {
        for effect in effects {
            switch effect {
            case let .acceptProposals(proposals):
                if let problem = acceptGraph(proposals) {
                    Log.error("walk", ["graph": problem])
                }
            case let .chooseEngine(engine):
                chooseEngine?(engine)
            case .stepChanged:
                persistStep?(walk!.stepIndex)
            case .completed:
                markCompleted?()
                Log.info("walk", ["completed": Lodestar.version, "door": walk!.door.rawValue])
            }
        }
    }

    private func beginWalk(_ chosenDoor: Walk.Door, at index: Int) {
        door.orderOut(nil)
        persistDoor?(chosenDoor)
        openDoor?(chosenDoor)
        switch chosenDoor {
        case .switcher:
            let leaves = config.graph.leaves()
            let running = NSWorkspace.shared.runningApplications
                .filter { $0.activationPolicy == .regular }
                .compactMap(\.localizedName)
            let proposals = leaves.count < 4
                ? StarterGraph.propose(running: running, existing: config.graph,
                                       reserved: Config.reservedTopLevel)
                : []
            let existing = leaves
                .sorted { ($0.chain.count, $0.target.label) < ($1.chain.count, $1.target.label) }
                .prefix(4)
                .map { Walk.GraphChoice(path: $0.chain.joined(separator: " "), label: $0.target.label) }
            adopt(Walk(door: .switcher, proposals: proposals, existing: Array(existing), resumeAt: index))
        case .write:
            adopt(Walk(door: .write, grammar: grammarOffer(), resumeAt: index))
        case .keep, .speak:
            adopt(Walk(door: chosenDoor, resumeAt: index))
        }
        renderCard()
    }

    func adopt(_ begun: Walk) {
        walk = begun
        persistStep?(begun.stepIndex)
        Log.info("walk", ["door": begun.door.rawValue, "step": begun.stepIndex])
        perform(begun.owedOnResume)
    }

    package func pass() -> Bool {
        if let lesson, cardVisible {
            if !lessonDone {
                lessonPassed?(lesson)
            }
            hideLesson()
            return true
        }
        guard cardVisible, let walk else { return false }
        if walk.isDone {
            hideAll()
            self.walk = nil
            return true
        }
        notice(.pass)
        return true
    }

    @objc private func donePressed() {
        hideAll()
        walk = nil
    }

    package func assent() {
        notice(.assent)
    }

    private func doorKey(_ key: String) -> Bool {
        guard doorVisible, door.isKeyWindow else { return false }
        switch (page, key) {
        case (.welcome, "1"), (.welcome, "2"), (.welcome, "3"), (.welcome, "4"):
            choose(Walk.Door.allCases[Int(key)! - 1])
        case (.welcome, "left"), (.welcome, "right"):
            let doors = Walk.Door.allCases
            let at = chosen.flatMap { doors.firstIndex(of: $0) } ?? (key == "left" ? doors.count : -1)
            choose(doors[(at + (key == "left" ? doors.count - 1 : 1)) % doors.count])
        case (.welcome, "return"):
            proceed()
        case (.permission, "return"), (.permission, "space"):
            grantAccess()
        case (.waiting, "escape"):
            stopWaiting(granted: false)
        case (.permission, "escape"):
            leavePermission()
        case (.welcome, "escape"):
            notNow()
        default:
            break
        }
        return true
    }

    private func showDoor() {
        renderDoor()
        door.makeKeyAndOrderFront(nil)
        pollTrust()
    }

    private func choose(_ selected: Walk.Door) {
        chosen = selected
        renderDoor()
    }

    private func proceed() {
        guard let chosen else { return }
        Log.info("walk", ["chose": chosen.rawValue])
        if trusted {
            beginWalk(chosen, at: 0)
        } else {
            page = .permission
            renderDoor()
        }
    }

    @objc private func skipPressed() {
        _ = pass()
    }

    @objc private func tilePressed(_ sender: NSButton) {
        let doors = Walk.Door.allCases
        guard doors.indices.contains(sender.tag) else { return }
        choose(doors[sender.tag])
    }

    @objc private func copyNotePressed() {
        let board = SystemEvents.pasteboard
        board.clearContents()
        board.setString(Self.itNote, forType: .string)
        noteCopied = true
        renderDoor()
    }

    static let itNote = "Could Lodestar be allowed on my Mac? It is a free app from "
        + "lodestar.vaccone.software, signed with a Developer ID and notarized by Apple. "
        + "It needs one permission, Accessibility (System Settings, Privacy & Security, "
        + "Accessibility), to read the text field being typed in and to bring windows "
        + "forward. It asks for nothing else to start."

    package var declined: () -> Void = {}

    private func notNow() {
        hideAll()
        declined()
    }

    private func grantAccess() {
        guard !trusted else {
            if let chosen {
                beginWalk(chosen, at: 0)
            }
            return
        }
        awaitingGrant = true
        page = .waiting
        settingsIsOurs = NSRunningApplication.runningApplications(
            withBundleIdentifier: Self.settingsBundleID,
        ).isEmpty
        if !prompted {
            prompted = true
            askedByMac = true
            _ = Permissions.requestIfNeeded()
        } else if let url = URL(string:
            "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
        {
            askedByMac = false
            SystemEvents.open(url)
        }
        renderDoor()
        pollTrust()
    }

    private func stopWaiting(granted: Bool) {
        awaitingGrant = false
        if granted, settingsIsOurs {
            for app in NSRunningApplication.runningApplications(
                withBundleIdentifier: Self.settingsBundleID,
            ) {
                app.terminate()
            }
        }
        settingsIsOurs = false
        if granted {
            Log.info("walk", ["accessibility": "granted"])
            if let onlyPermission {
                hideAll()
                onlyPermission()
                return
            }
            if let chosen {
                beginWalk(chosen, at: 0)
                return
            }
            page = .welcome
        } else {
            page = chosen == nil && onlyPermission == nil ? .welcome : .permission
        }
        renderDoor()
        door.makeKeyAndOrderFront(nil)
    }

    private func pollTrust() {
        guard !trusted else { return }
        trustPoll?.cancel()
        sawSettings = false
        waited = 0
        trustPoll = onMain(every: .milliseconds(800), label: "walk.trust") { [weak self] in
            guard let self else { return true }
            if trusted {
                trustPoll = nil
                if awaitingGrant || page == .permission {
                    stopWaiting(granted: true)
                }
                return true
            }
            guard awaitingGrant else { return false }
            waited += 0.8
            let settingsRunning = !NSRunningApplication.runningApplications(
                withBundleIdentifier: Self.settingsBundleID,
            ).isEmpty
            if settingsRunning {
                sawSettings = true
                return false
            }
            if sawSettings || waited > Self.readingSeconds {
                stopWaiting(granted: false)
            }
            return false
        }
    }

    static let wholeReason = "Your Mac will ask if Lodestar may control it. With that, the star key can bring your apps forward, "
        + "press buttons, and put your words where you are typing. Nothing it reads leaves your Mac."

    func leavePermission() {
        guard onlyPermission == nil else {
            notNow()
            return
        }
        page = .welcome
        renderDoor()
    }

    static func permissionReason(_ door: Walk.Door) -> String {
        switch door {
        case .write:
            "To read the field you are writing in and draw a line under a word, "
                + "macOS asks you to allow Accessibility. The reading happens on this Mac, "
                + "and nothing you write is kept."
        case .switcher:
            "To bring a window forward and arrange your windows, macOS asks you "
                + "to allow Accessibility."
        case .keep:
            "To paste where you are typing, macOS asks you to allow Accessibility."
        case .speak:
            "To put your words where your cursor is, macOS asks you to allow "
                + "Accessibility. The microphone comes later, the first time you speak."
        }
    }

    static let standardAccountNote = "This account is not an administrator, so turning it on "
        + "needs an administrator's name and password. On a Mac from work, that is usually "
        + "your IT team."

    static let countNote = DailyCount.welcomeNote

    static func doorLine(_ door: Walk.Door) -> String {
        switch door {
        case .write: "Checks your spelling and grammar as you type"
        case .switcher: "Any app or window, with one key and a letter"
        case .keep: "Everything you copy, ready to paste again"
        case .speak: "Say it, shape it, and it lands where you were"
        }
    }

    private func renderDoor() {
        for view in doorRoot.subviews where view is NSStackView {
            view.removeFromSuperview()
        }
        let width = page == .welcome ? Self.welcomeWidth : Self.doorWidth
        let text = width - Self.inset * 2
        var inTrack: [NSTextField] = []
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = Grid.close
        stack.translatesAutoresizingMaskIntoConstraints = false

        switch page {
        case .welcome:
            stack.addArrangedSubview(heading("Welcome to Lodestar"))
            stack.addArrangedSubview(voice("What would you like to do first? Lodestar starts with that one.", width: text))
            stack.setCustomSpacing(Grid.group, after: stack.arrangedSubviews.last!)
            stack.addArrangedSubview(tiles(width: text))
            stack.setCustomSpacing(Grid.group, after: stack.arrangedSubviews.last!)
            let footer = NSStackView()
            footer.orientation = .horizontal
            footer.spacing = Grid.part
            let note = NSTextField(wrappingLabelWithString: chosen == nil
                ? "Choose one. The other three wait until they would help."
                : "The other three wait. Lodestar brings up each one later, when it would help.")
            note.setRole(.meta)
            note.textColor = BarTheme.secondaryColor
            note.isSelectable = false
            note.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            note.setContentHuggingPriority(.defaultLow, for: .horizontal)
            footer.addArrangedSubview(note)
            inTrack = [note]
            footer.addArrangedSubview(Keycaps.line([
                .init(["esc"], "Not now", action: { [weak self] in self?.notNow() }),
                .init(["⏎"], "Continue", action: { [weak self] in self?.proceed() },
                      lit: true, quiet: chosen == nil),
            ]))
            footer.widthAnchor.constraint(equalToConstant: text).isActive = true
            stack.addArrangedSubview(footer)
            stack.setCustomSpacing(Grid.part, after: footer)
            stack.addArrangedSubview(wrapped(Self.countNote, role: .meta, color: BarTheme.secondaryColor,
                                             alignment: .left, width: text))
        case .permission:
            stack.addArrangedSubview(heading("One permission"))
            stack.addArrangedSubview(wrapped(onlyPermission == nil ? Self.permissionReason(chosen ?? .switcher)
                    : Self.wholeReason, role: .body,
                color: BarTheme.ink, alignment: .left, width: text))
            if !administrator {
                stack.addArrangedSubview(wrapped(Self.standardAccountNote, role: .body,
                                                 color: BarTheme.secondaryColor, alignment: .left, width: text))
            }
            stack.addArrangedSubview(wrapped(
                "Nothing else is asked for now. Anything more is asked the first time you use the thing that needs it.",
                role: .meta, color: BarTheme.secondaryColor, alignment: .left, width: text,
            ))
            stack.setCustomSpacing(Grid.group, after: stack.arrangedSubviews.last!)
            stack.addArrangedSubview(Keycaps.line([
                .init(["esc"], onlyPermission == nil ? "Back" : "Not now", action: { [weak self] in self?.leavePermission() }),
                .init(["⏎"], prompted ? "Open System Settings" : "Allow Accessibility",
                      action: { [weak self] in self?.grantAccess() }, lit: true),
            ]))
            if !administrator {
                stack.addArrangedSubview(smallLink(noteCopied ? "Note copied, paste it to your IT team" : "Copy a note for IT",
                                                   action: #selector(copyNotePressed)))
            }
            if onlyPermission != nil {
                stack.setCustomSpacing(Grid.part, after: stack.arrangedSubviews.last!)
                stack.addArrangedSubview(wrapped(Self.countNote, role: .meta, color: BarTheme.secondaryColor,
                                                 alignment: .left, width: text))
            }
        case .waiting:
            stack.addArrangedSubview(heading("Turn on Lodestar"))
            stack.addArrangedSubview(wrapped(
                Self.waitingLine(asked: askedByMac),
                role: .body, color: BarTheme.ink, alignment: .left, width: text,
            ))
            stack.addArrangedSubview(wrapped("No restart needed.", role: .meta,
                                             color: BarTheme.secondaryColor, alignment: .left, width: text))
            stack.setCustomSpacing(Grid.group, after: stack.arrangedSubviews.last!)
            stack.addArrangedSubview(Keycaps.line([
                .init(["esc"], "Cancel", action: { [weak self] in self?.stopWaiting(granted: false) }),
            ]))
        }

        doorRoot.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: doorRoot.topAnchor, constant: Self.inset),
            stack.leadingAnchor.constraint(equalTo: doorRoot.leadingAnchor, constant: Self.inset),
            stack.trailingAnchor.constraint(equalTo: doorRoot.trailingAnchor, constant: -Self.inset),
        ])
        doorRoot.setFrameSize(NSSize(width: width, height: doorRoot.frame.height))
        doorRoot.layoutSubtreeIfNeeded()
        for field in inTrack {
            field.preferredMaxLayoutWidth = field.frame.width
        }
        doorRoot.layoutSubtreeIfNeeded()
        presentDoor(width: width, height: stack.fittingSize.height + Self.inset * 2)
    }

    private func presentDoor(width: CGFloat, height: CGFloat) {
        let size = NSSize(width: width, height: height)
        let visible = ActivePolicy.presentationFrame
        let origin = page == .waiting
            ? NSPoint(x: visible.maxX - size.width - Grid.section, y: visible.minY + Grid.section)
            : NSPoint(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2 + Grid.margin)
        door.setPaneFrame(NSRect(origin: origin, size: size), display: true)
        door.orderFrontRegardless()
    }

    private func tiles(width: CGFloat) -> NSView {
        let row = NSStackView()
        row.orientation = .horizontal
        row.spacing = Grid.part
        row.distribution = .fillEqually
        let doors = Walk.Door.allCases.count
        let tileWidth = (width - row.spacing * CGFloat(doors - 1)) / CGFloat(doors)
        let tileInset = Grid.part
        for (index, option) in Walk.Door.allCases.enumerated() {
            let selected = option == chosen
            let column = TileColumn(chosen: selected)
            column.orientation = .vertical
            column.alignment = .leading
            column.spacing = Grid.tight
            column.edgeInsets = NSEdgeInsets(top: tileInset, left: tileInset,
                                             bottom: tileInset + Ceramic.Side.row, right: tileInset)
            if let picture = Self.picture(option) {
                let image = PictureView()
                image.image = picture
                image.imageScaling = .scaleProportionallyUpOrDown
                image.translatesAutoresizingMaskIntoConstraints = false
                image.widthAnchor.constraint(equalToConstant: tileWidth - tileInset * 2).isActive = true
                image.heightAnchor.constraint(equalToConstant: (tileWidth - tileInset * 2) * Self.pictureAspect).isActive = true
                column.addArrangedSubview(image)
            }
            column.addArrangedSubview(label(option.name, role: .emphasis,
                                            color: BarTheme.ink))
            column.addArrangedSubview(wrapped(Self.doorLine(option), role: .meta,
                                              color: BarTheme.secondaryColor, alignment: .left, width: tileWidth - tileInset * 2))
            column.radius = BarTheme.nested(outer: BarTheme.surfaceRadius, inset: Self.inset,
                                            rung: BarTheme.controlRadius)
            column.translatesAutoresizingMaskIntoConstraints = false
            column.widthAnchor.constraint(equalToConstant: tileWidth).isActive = true

            let hit = TileHit(title: "", target: self, action: #selector(tilePressed(_:)))
            hit.isBordered = false
            hit.tag = index
            hit.setAccessibilityLabel(option.name)
            hit.translatesAutoresizingMaskIntoConstraints = false
            column.addSubview(hit)
            NSLayoutConstraint.activate([
                hit.leadingAnchor.constraint(equalTo: column.leadingAnchor),
                hit.trailingAnchor.constraint(equalTo: column.trailingAnchor),
                hit.topAnchor.constraint(equalTo: column.topAnchor),
                hit.bottomAnchor.constraint(equalTo: column.bottomAnchor),
            ])
            row.addArrangedSubview(column)
        }
        row.alignment = .top
        for column in row.arrangedSubviews {
            column.heightAnchor.constraint(equalTo: row.heightAnchor).isActive = true
        }
        return row
    }

    private static func picture(_ door: Walk.Door) -> NSImage? {
        SettingsController.picture("door-\(door.rawValue)")
    }

    private struct CardContent {
        var title: String
        var body: String
        var illustration: NSView?
        var keys: [KeyRow] = []
    }

    private struct KeyRow {
        let keys: [String]
        let double: Bool
        let meaning: String
        let action: (() -> Void)?

        init(_ keys: [String], double: Bool = false, _ meaning: String, action: (() -> Void)? = nil) {
            self.keys = keys
            self.double = double
            self.meaning = meaning
            self.action = action
        }
    }

    private func content(for step: Walk.Step, door chosenDoor: Walk.Door) -> CardContent {
        switch step {
        case .launcher:
            CardContent(
                title: "Hold right ⌘ and press space",
                body: "That key is star, Lodestar's own. Type a few letters of any app, "
                    + "then press return. It opens filling the screen, and ⇧⏎ puts it "
                    + "beside what you have instead.",
                illustration: keyboardRow(),
            )
        case let .graphOffer(proposals):
            CardContent(
                title: "A letter for each app",
                body: "Apps you open often can each have a letter of their own. These are "
                    + "suggestions, drafted from the apps you have open.",
                illustration: proposalList(proposals),
                keys: [KeyRow(["lode"], double: true, "Tap lode twice to keep these",
                              action: { [weak self] in self?.assent() }),
                       KeyRow(["lode", "⌫"], "Not these",
                              action: { [weak self] in _ = self?.pass() })],
            )
        case let .graphGo(options):
            CardContent(
                title: "Hold right ⌘ and press a letter",
                body: "The app comes forward from anywhere, and opens if it is closed. "
                    + "Every app keeps its letter, so your hand learns it once.",
                illustration: choiceList(options),
            )
        case .typo:
            CardContent(
                title: "Try it anywhere",
                body: "Type a word wrong, in any app. A thin line appears under it.\n\n"
                    + "Lodestar reads the field you are writing in, on this Mac, and keeps none of it.",
            )
        case .fix:
            CardContent(
                title: "Rest the pointer on the line",
                body: "The fix appears, lit. Click it to put the word right, or click your own word to leave it. "
                    + "A word Lodestar does not know can be learned.",
                keys: [KeyRow(["lode", "⇥"], "Or put a letter on each mark from the keys")],
            )
        case let .grammar(engine):
            CardContent(
                title: "Fixed where you wrote it",
                body: "No line means nothing needs your attention.\n\n"
                    + "For grammar, Lodestar can read each sentence closely with a language "
                    + "model that runs on this Mac. A download continues in the background.",
                keys: [KeyRow(["lode"], double: true, describeEngine(engine),
                              action: { [weak self] in self?.assent() }),
                       KeyRow(["lode", "⌫"], "Spelling only for now",
                              action: { [weak self] in _ = self?.pass() })],
            )
        case .copy:
            CardContent(
                title: "Copy anything",
                body: "Select some text and press ⌘C, as always. Lodestar keeps it.",
            )
        case .strip:
            CardContent(
                title: "Press ⇧⌘V",
                body: "Everything you copied, along the bottom of the screen. Then press a, "
                    + "and the newest pastes where you were typing.",
                illustration: capsRow([("⇧⌘V", true), ("a", false)]),
            )
        case .draft:
            CardContent(
                title: "Hold right ⌘ and press period",
                body: "Click into any text field first. The draft opens where you can see it, "
                    + "and you will hear a soft note when it starts listening.\n\n"
                    + "The first time, macOS asks for the microphone. What you say is turned "
                    + "into text on this Mac, and no audio is kept.",
                illustration: capsRow([("lode", false), (".", true)]),
            )
        case .land:
            CardContent(
                title: "Talk, then press return",
                body: "Words arrive grey while they are heard, then settle. Type into the same "
                    + "draft to fix anything. Return puts it where your cursor was, and a second "
                    + "note says it arrived.",
                illustration: capsRow([("⏎", true)]),
            )
        case .done:
            CardContent(
                title: "\(chosenDoor.name) is ready",
                body: "Lodestar lives in the menu bar and starts with your Mac. Your right ⌘ is "
                    + "its key now: hold it whenever you want to see what it can reach.\n\n"
                    + "The other three stay out of the way. Lodestar brings up each one later, "
                    + "when it would help.",
                keys: [KeyRow(["lode", "⌫"], "Close this card",
                              action: { [weak self] in _ = self?.pass() })],
            )
        }
    }

    struct LessonCard: Equatable {
        let sentence: String
        let detail: String
        let rows: [Row]
        struct Row: Equatable {
            let groups: [[String]]
            var double = false
            let label: String

            var keys: [String] {
                groups.flatMap(\.self)
            }
        }
    }

    static func lessonCard(_ lesson: Curriculum.Lesson, editing style: Draft.EditingStyle = .standard) -> LessonCard {
        func row(_ keys: [String], _ label: String, double: Bool = false) -> LessonCard.Row {
            .init(groups: [keys], double: double, label: label)
        }
        func either(_ keys: [String], _ label: String) -> LessonCard.Row {
            .init(groups: keys.map { [$0] }, label: label)
        }
        switch lesson {
        case .launcher:
            return LessonCard(sentence: "Open any app from the launcher",
                              detail: "Type a few letters of its name, then press Return.",
                              rows: [row(["lode", "space"], "Launcher"), row(["⏎"], "Open")])
        case .editor:
            return LessonCard(sentence: "The editor checks what you write",
                              detail: "It puts a thin line under mistakes, in every app. Nothing you write leaves this Mac.",
                              rows: [row(["lode"], "Turn it on", double: true)])
        case .inside:
            return LessonCard(sentence: "Click with a letter",
                              detail: "Everything you can click gets one. Press it to click.",
                              rows: [row(["lode", ";"], "Click"), row(["esc"], "Close")])
        case .web:
            return LessonCard(sentence: "Ask takes you anywhere on the web",
                              detail: "Type a site, a link, or a question.",
                              rows: [row(["lode", "⏎"], "Ask"), row(["⏎"], "Open")])
        case .draft:
            return LessonCard(sentence: "Say it instead of typing it",
                              detail: "Fix anything \(style == .vim ? "with Vim keys" : "as you would in any text field"), "
                                  + "and it goes where you were typing.",
                              rows: [row(["lode", "."], "Speak"), row(["lode", "⇧."], "Type instead"),
                                     row(["⏎"], "Put your words in")])
        case .select:
            return LessonCard(sentence: "Copy text by typing it",
                              detail: "Type the first word you want and press Return. Then do the same for the last word.",
                              rows: [row(["lode", "/"], "Select"), row(["⏎"], "Start there, then end there")])
        case .commands:
            return LessonCard(sentence: "Run any command by its name",
                              detail: "Everything in this app’s menus, in one search.",
                              rows: [row(["lode", "-"], "Commands"), row(["⏎"], "Run")])
        case .scroll:
            return LessonCard(sentence: "Scroll without the mouse",
                              detail: "Hold to move, and let go to stop.",
                              rows: [row(["lode", "`"], "Scroll"), either(["j", "k"], "Down and up"),
                                     either(["d", "u"], "Half a page"), row(["/"], "Scroll a different part")])
        case .clipboard:
            return LessonCard(sentence: "Everything you copy is kept",
                              detail: "Each card has a letter. Press it to paste.",
                              rows: [row(["⇧⌘V"], "Keep"), row([Clipboard.newestLabel], "Paste the newest")])
        case .beside:
            return LessonCard(sentence: "Put two apps side by side",
                              detail: "Hold Shift with an app’s letter, and it opens beside the one in front.",
                              rows: [row(["lode", "⇧"], "With a letter, opens it beside"), row(["lode", "←"], "Put the windows back")])
        case .places:
            return LessonCard(sentence: "Go to a window by its place",
                              detail: "Windows side by side are numbered from the left. Hold star to see each one’s number.",
                              rows: [row(["lode", "1…9"], "Go to that window"), row(["lode", "0"], "Fill the screen with this one")])
        case .letters:
            return LessonCard(sentence: "Change what a letter opens",
                              detail: "The map stays up. Press any letter, then choose its app.",
                              rows: [row(["lode", "="], "Letters"), row(["⌫"], "Free a letter")])
        case .layouts:
            return LessonCard(sentence: "Save the windows you have",
                              detail: "One letter puts every window back where it was, however they moved.",
                              rows: [row(["lode", "'"], "Layouts")])
        case .sheet:
            return LessonCard(sentence: "Forget a key?",
                              detail: "This shows every key, wherever you are.",
                              rows: [row(["lode", "?"], "Every key"), row(["esc"], "Close")])
        }
    }

    static func provenNote(for lesson: Curriculum.Lesson) -> (sentence: String, detail: String) {
        let (position, total) = Curriculum.position(of: lesson)
        return ("You have that one",
                position < total ? "Another comes in a few days" : "That was the last one")
    }

    static func lessonRows(_ card: LessonCard, answerable: Bool, answer: @escaping () -> Void,
                           later: @escaping () -> Void) -> [GuideRow]
    {
        var rows = card.rows.enumerated().map { index, row in
            answerable && index == 0
                ? GuideRow(groups: row.groups, double: row.double, label: row.label, action: answer, lit: true)
                : GuideRow(groups: row.groups, double: row.double, label: row.label, lit: index == 0)
        }
        rows.append(GuideRow(keys: ["lode", "⌫"], label: "Later", action: later))
        return rows
    }

    static func heading(door: String, position: Int, total: Int) -> String {
        "\(door) · \(position) of \(total)"
    }

    private func renderLesson(_ lesson: Curriculum.Lesson) {
        for view in cardRoot.subviews where view is NSStackView {
            view.removeFromSuperview()
        }
        let stack: NSStackView
        if lessonDone {
            let note = Self.provenNote(for: lesson)
            stack = VoiceCard.build(sentence: note.sentence, detail: note.detail, rows: [])
        } else {
            let card = Self.lessonCard(lesson, editing: config.draftEditingStyle)
            let rows = Self.lessonRows(card, answerable: lesson == .editor,
                                       answer: { [weak self] in self?.assent() },
                                       later: { [weak self] in _ = self?.pass() })
            stack = VoiceCard.build(sentence: card.sentence, detail: card.detail, rows: rows)
        }
        cardRoot.addSubview(stack)
        let inset = Grid.section
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: cardRoot.topAnchor, constant: inset),
            stack.bottomAnchor.constraint(equalTo: cardRoot.bottomAnchor, constant: -inset),
            stack.leadingAnchor.constraint(equalTo: cardRoot.leadingAnchor, constant: inset),
            stack.trailingAnchor.constraint(equalTo: cardRoot.trailingAnchor, constant: -inset),
        ])
        cardRoot.layoutSubtreeIfNeeded()
        let size = cardRoot.fittingSize
        Movable.place(card, size: size) {
            let visible = ActivePolicy.presentationFrame
            return NSPoint(x: visible.maxX - size.width - Grid.section,
                           y: visible.maxY - size.height - Grid.section)
        }
        card.orderFrontRegardless()
    }

    private func renderCard() {
        if let lesson {
            renderLesson(lesson)
            return
        }
        guard let walk else { return }
        let content = content(for: walk.step, door: walk.door)
        let progress = walk.progress
        let header: String? = walk.step == .done ? nil
            : Self.heading(door: walk.door.name, position: progress.position, total: progress.total)
        let footer: (title: String, action: Selector) = walk.step == .done
            ? ("Done", #selector(donePressed))
            : ("Skip this step", #selector(skipPressed))
        for view in cardRoot.subviews where view is NSStackView {
            view.removeFromSuperview()
        }

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = Grid.close
        stack.translatesAutoresizingMaskIntoConstraints = false

        if let header {
            stack.addArrangedSubview(label(header, role: .name, color: BarTheme.secondaryColor))
        }
        stack.addArrangedSubview(label(content.title, role: .roomTitle,
                                       color: BarTheme.ink))
        stack.addArrangedSubview(wrapped(content.body, role: .body,
                                         color: BarTheme.secondaryColor, alignment: .left,
                                         width: Self.cardText))
        if let illustration = content.illustration {
            stack.setCustomSpacing(Grid.group, after: stack.arrangedSubviews.last!)
            stack.addArrangedSubview(illustration)
            stack.setCustomSpacing(Grid.group, after: illustration)
        }
        for row in content.keys {
            stack.addArrangedSubview(keyMeaningRow(keys: row.keys, double: row.double, meaning: row.meaning,
                                                   action: row.action))
        }

        stack.setCustomSpacing(Grid.part, after: stack.arrangedSubviews.last!)
        stack.addArrangedSubview(smallLink(footer.title, action: footer.action))

        cardRoot.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: cardRoot.topAnchor, constant: Self.inset),
            stack.leadingAnchor.constraint(equalTo: cardRoot.leadingAnchor, constant: Self.inset),
            stack.trailingAnchor.constraint(equalTo: cardRoot.trailingAnchor, constant: -Self.inset),
        ])

        cardRoot.layoutSubtreeIfNeeded()
        let size = NSSize(width: Self.cardWidth,
                          height: stack.fittingSize.height + Self.inset * 2)
        Movable.place(card, size: size) {
            let visible = ActivePolicy.presentationFrame
            return NSPoint(x: visible.maxX - size.width - Grid.section,
                           y: visible.maxY - size.height - Grid.section)
        }
        card.orderFrontRegardless()
    }

    private func heading(_ text: String) -> NSView {
        let row = NSStackView()
        row.orientation = .horizontal
        row.spacing = Grid.part
        if let icon = NSApp.applicationIconImage {
            let image = NSImageView(image: icon)
            image.translatesAutoresizingMaskIntoConstraints = false
            image.widthAnchor.constraint(equalToConstant: BarTheme.appIconSize).isActive = true
            image.heightAnchor.constraint(equalToConstant: BarTheme.appIconSize).isActive = true
            row.addArrangedSubview(image)
        }
        row.addArrangedSubview(label(text, role: .roomTitle, color: BarTheme.ink))
        return row
    }

    private func voice(_ text: String, width: CGFloat) -> NSTextField {
        wrapped(text, role: .voice, color: BarTheme.secondaryColor,
                alignment: .left, width: width)
    }

    private func label(_ text: String, role: BarTheme.Role,
                       color: NSColor) -> NSTextField
    {
        let field = NSTextField(labelWithString: text)
        field.setRole(role)
        field.textColor = color
        return field
    }

    private func wrapped(_ text: String, role: BarTheme.Role, color: NSColor,
                         alignment: NSTextAlignment, width: CGFloat) -> NSTextField
    {
        let field = NSTextField(wrappingLabelWithString: text)
        field.setRole(role)
        field.textColor = color
        field.alignment = alignment
        field.isSelectable = false
        field.preferredMaxLayoutWidth = width
        field.widthAnchor.constraint(lessThanOrEqualToConstant: width).isActive = true
        return field
    }

    private func smallLink(_ title: String, action: Selector) -> NSButton {
        let button = HandButton(title: title, target: self, action: action)
        button.isBordered = false
        button.setRole(.meta)
        button.contentTintColor = BarTheme.secondaryColor
        return button
    }

    private func capsRow(_ caps: [(String, Bool)]) -> NSView {
        let row = NSStackView()
        row.orientation = .horizontal
        row.spacing = Grid.tight
        row.setContentHuggingPriority(.required, for: .horizontal)
        for (text, lit) in caps {
            row.addArrangedSubview(Key(text, state: lit ? .lit : .resting))
        }
        return LegendRow(row)
    }

    private func keyboardRow() -> NSView {
        let column = NSStackView()
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = Grid.close

        let row = NSStackView()
        row.orientation = .horizontal
        row.spacing = Grid.close
        for (legend, lit) in [("fn", false), ("⌃", false), ("⌥", false), ("⌘", false), ("space", true),
                              ("⌘", true), ("⌥", false)]
        {
            row.addArrangedSubview(Key(legend, state: lit ? .lit : .resting))
        }
        column.addArrangedSubview(LegendRow(row))
        column.addArrangedSubview(label("the right ⌘ is star", role: .meta, color: BarTheme.secondaryColor))
        return column
    }

    private func choiceList(_ options: [Walk.GraphChoice]) -> NSView {
        let column = NSStackView()
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = Grid.tight
        for option in options {
            let row = NSStackView()
            row.orientation = .horizontal
            row.spacing = Grid.close
            row.setContentHuggingPriority(.required, for: .horizontal)
            row.addArrangedSubview(Keycaps.strokes(option.path.split(separator: " ").map { String($0).lowercased() },
                                                   lit: true))
            row.addArrangedSubview(KeyWords(option.label, role: .body, color: BarTheme.ink))
            column.addArrangedSubview(LegendRow(row))
        }
        return column
    }

    private func proposalList(_ proposals: [StarterGraph.Proposal]) -> NSView {
        let column = NSStackView()
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = Grid.tight
        for proposal in proposals {
            let row = NSStackView()
            row.orientation = .horizontal
            row.spacing = Grid.close
            row.setContentHuggingPriority(.required, for: .horizontal)
            row.addArrangedSubview(Key(proposal.letter.lowercased(), state: .lit))
            row.addArrangedSubview(KeyWords(proposal.app, role: .body, color: BarTheme.ink))
            column.addArrangedSubview(LegendRow(row))
        }
        return column
    }

    private func keyMeaningRow(keys: [String], double: Bool, meaning: String,
                               action: (() -> Void)? = nil) -> NSView
    {
        let row = NSStackView()
        row.orientation = .horizontal
        row.spacing = Grid.close
        row.setContentHuggingPriority(.required, for: .horizontal)
        let strokes = Keycaps.strokes(keys, double: double)
        if let action {
            row.addArrangedSubview(Keycaps.CapGroup(strokes: strokes, action: action))
        } else {
            row.addArrangedSubview(strokes)
        }
        row.addArrangedSubview(KeyWords(meaning))
        return LegendRow(row)
    }

    #if DEBUG
        package static func preview(_ index: Int, empty: Bool = false, config given: Config? = nil) -> WalkController {
            let controller = WalkController()
            var config = given ?? Config.load().0
            if empty {
                config.graph = GraphNode()
            }
            controller.config = config
            controller.describeEngine = { Self.walkEngineAnswer($0) }
            let previewDoor = ProcessInfo.processInfo.environment["LODESTAR_WALK_DOOR"]
                .flatMap(Walk.Door.init(rawValue:)) ?? .switcher
            controller.grammarOffer = { "standard" }
            DispatchQueue.main.async {
                switch index {
                case 0:
                    controller.renderDoor()
                    controller.door.makeKeyAndOrderFront(nil)
                case 1:
                    controller.chosen = previewDoor
                    controller.renderDoor()
                    controller.door.makeKeyAndOrderFront(nil)
                case 2, 3:
                    controller.forceUntrusted = true
                    controller.forceStandardAccount = index == 3
                    controller.askPermission {}
                case 4:
                    controller.forceUntrusted = true
                    controller.chosen = previewDoor
                    controller.awaitingGrant = true
                    controller.page = .waiting
                    controller.renderDoor()
                case 5 ... 9:
                    controller.beginWalk(previewDoor, at: index - 5)
                default:
                    let lessons = Curriculum.order.map(\.lesson)
                    if index - 10 < lessons.count {
                        controller.showLesson(lessons[index - 10])
                    } else {
                        controller.lesson = lessons[0]
                        controller.lessonDone = true
                        controller.renderCard()
                    }
                }
            }
            return controller
        }
    #endif
}
