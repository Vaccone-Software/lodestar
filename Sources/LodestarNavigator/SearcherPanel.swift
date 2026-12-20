import AppKit
import LodestarConfig
import LodestarCore
import LodestarEngine
import LodestarRecords
import LodestarShell
import LodestarWindows
import Stoic
import StoicFuzzy
import StoicTime

package final class SearcherController: NSObject, NSTextFieldDelegate, NSWindowDelegate {
    private enum Row {
        case app(AppIndex.Entry)
        case profile(AppIndex.Entry, BrowserProfile)
        case window(WindowModel.Window)

        var target: GraphTarget? {
            switch self {
            case let .app(entry): .app(entry.name)
            case let .profile(_, profile): .browserProfile(profile)
            case .window: nil
            }
        }

        var identity: String {
            switch self {
            case let .app(entry): "app:\(entry.bundleID ?? entry.url.path)"
            case let .profile(_, profile): "profile:\(profile.canonical)"
            case let .window(window): "win:\(window.id)"
            }
        }
    }

    private enum Mode {
        case apps
        case windows(pid: pid_t, appName: String, cameFromApps: Bool)
        case letter(LetterAsk)
    }

    private struct LetterAsk {
        let letters: [String]
        let current: GraphTarget?
        let opens: Bool
        let done: () -> Void
    }

    private enum MenuState {
        case closed
        case chain(entry: AppIndex.Entry, letters: [String],
                   profile: BrowserProfile?, error: String?)
        case profiles(entry: AppIndex.Entry, letters: [String],
                      profile: BrowserProfile?)
    }

    private let panel: KeyablePanel
    private let root = NSView()
    private let field = InputField()
    private let magnifier = GlyphView(.appsAndWindows, size: BarTheme.inputGlyph, description: "apps and windows")
    private var askedKeys: KeyStrokes?
    private lazy var besideMagnifier = field.leadingAnchor.constraint(equalTo: magnifier.trailingAnchor, constant: Grid.part)
    private let well = WellView(cornerRadius: BarTheme.paneRowRadius)
    private let rowsStack = NSStackView()
    private let footer = NSStackView()
    private var footerShown = false
    private let appIndex: AppIndex
    private let actions: Actions
    private let model: WindowModel

    package var graphAddress: (String) -> [String]? = { _ in nil }
    package var chainsTo: (GraphTarget) -> [[String]] = { _ in [] }
    package var targetAt: ([String]) -> GraphTarget? = { _ in nil }
    package var placeProblem: ([String]) -> String? = { _ in nil }
    package var place: ([String], GraphTarget) -> String? = { _, _ in "Letters cannot be changed now" }
    package var removeFromGraph: ([String]) -> String? = { _ in "Letters cannot be changed now" }
    package var profilesOf: (Browser) -> [BrowserProfile] = { browser in
        BrowserProfiles.displayNames(for: browser).map { BrowserProfile(browser: browser, display: $0) }
    }

    package var observations: ObservationStore?
    package var onAbandon: () -> Void = {}
    private var confirmedRoad: String?
    private var openedAt: ContinuousClock.Instant?
    private var firstKeyAt: ContinuousClock.Instant?
    private var rows: [Row] = []
    private var rowViews: [SearcherRowView] = []
    private var iconCache: [String: NSImage] = [:]
    private var selected = 0
    private var mode: Mode = .apps
    private var menuState: MenuState = .closed
    private let graphCard = OptionsCard()
    private let profilesCard = OptionsCard()

    private let panelWidth = BarTheme.panelWidth
    private let inputHeight = BarTheme.inputHeight
    private let rowHeight = BarTheme.rowHeight
    private var footerHeight: CGFloat {
        footerShown ? BarTheme.footerHeight : 0
    }

    package init(appIndex: AppIndex, actions: Actions, model: WindowModel) {
        self.appIndex = appIndex
        self.actions = actions
        self.model = model
        panel = KeyablePanel(
            contentRect: NSRect(x: 0, y: 0, width: panelWidth, height: inputHeight),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true,
        )
        super.init()

        panel.level = .modalPanel
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]
        panel.delegate = self
        SoftShadow.host(root, in: panel, cornerRadius: BarTheme.surfaceRadius)
        panel.onKeyEquivalent = { [weak self] event in
            self?.handleKeyEquivalent(event) ?? false
        }
        panel.onKeyDown = { [weak self] event in
            self?.handleMenuKey(event) ?? false
        }

        Ceramic.installPane(in: root, cornerRadius: BarTheme.surfaceRadius)

        magnifier.contentTintColor = BarTheme.secondaryColor
        magnifier.translatesAutoresizingMaskIntoConstraints = false

        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.setRole(.field)
        field.textColor = BarTheme.ink
        field.setPlaceholder("Search apps and windows")
        field.delegate = self
        field.translatesAutoresizingMaskIntoConstraints = false

        well.translatesAutoresizingMaskIntoConstraints = false
        well.hold(field)

        rowsStack.orientation = .vertical
        rowsStack.spacing = Grid.hair
        rowsStack.translatesAutoresizingMaskIntoConstraints = false
        keys.install(root: root, below: rowsStack)

        footer.orientation = .horizontal
        footer.alignment = .centerY
        footer.spacing = Grid.close
        footer.translatesAutoresizingMaskIntoConstraints = false

        root.addSubview(well)
        root.addSubview(magnifier)
        root.addSubview(field)
        root.addSubview(rowsStack)
        root.addSubview(footer)
        NSLayoutConstraint.activate([
            magnifier.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: BarTheme.fieldInset),
            magnifier.centerYAnchor.constraint(equalTo: root.topAnchor, constant: BarTheme.fieldArea - inputHeight / 2),
            besideMagnifier,
            field.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -BarTheme.fieldInset),
            field.centerYAnchor.constraint(equalTo: root.topAnchor, constant: BarTheme.fieldArea - inputHeight / 2),
            well.topAnchor.constraint(equalTo: root.topAnchor, constant: BarTheme.paneInset),
            well.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: BarTheme.paneInset),
            well.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -BarTheme.paneInset),
            well.heightAnchor.constraint(equalToConstant: inputHeight),
            rowsStack.topAnchor.constraint(equalTo: well.bottomAnchor, constant: Grid.close),
            rowsStack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: BarTheme.paneInset),
            rowsStack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -BarTheme.paneInset),
            footer.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: BarTheme.fieldInset),
            footer.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -BarTheme.fieldInset),
            footer.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -Grid.tight),
        ])
    }

    package var isVisible: Bool {
        panel.isVisible
    }

    private let keys = BarKeys()
    package var keysShown: Bool {
        keys.isShown
    }

    package func toggleKeys(_ sections: [CheatSheet.Section]) {
        if keys.isShown {
            hideKeys()
        } else {
            showKeys(sections)
        }
    }

    func showKeys(_ sections: [CheatSheet.Section]) {
        guard panel.isVisible else { return }
        keys.show(sections)
        root.layoutSubtreeIfNeeded()
        KeysSheet.open(panel, to: SoftShadow.outset(barFrame()))
    }

    package func hideKeys() {
        guard let view = keys.hide() else { return }
        KeysSheet.close(panel, to: SoftShadow.outset(barFrame()), removing: view)
    }

    func toggle() {
        if panel.isVisible {
            hide()
        } else {
            show()
        }
    }

    private func showAsked(_ letters: [String]?) {
        askedKeys?.removeFromSuperview()
        askedKeys = nil
        magnifier.isHidden = letters != nil
        besideMagnifier.isActive = letters == nil
        guard let letters else { return }
        let keys = KeyStrokes(["lode"] + letters)
        root.addSubview(keys)
        NSLayoutConstraint.activate([
            keys.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: BarTheme.fieldInset),
            keys.centerYAnchor.constraint(equalTo: magnifier.centerYAnchor),
            field.leadingAnchor.constraint(equalTo: keys.trailingAnchor, constant: Grid.part),
        ])
        askedKeys = keys
    }

    package func showLetter(_ letters: [String], opens: Bool, done: @escaping () -> Void) {
        appIndex.refreshIfStale()
        closeMenu()
        let current = targetAt(letters)
        mode = .letter(LetterAsk(letters: letters, current: current, opens: opens, done: done))
        showAsked(letters)
        field.setPlaceholder(current.map { "\($0.label), or another app" } ?? "Which app should it open?")
        field.stringValue = ""
        openedAt = nil
        firstKeyAt = nil
        confirmedRoad = nil
        setFooter(current == nil ? nil : ("[⌫] Free this letter", "[⏎] Choose"))
        requery()
        present()
    }

    package func show() {
        appIndex.refreshIfStale()
        closeMenu()
        showAsked(nil)
        mode = .apps
        field.setPlaceholder("Search apps and windows")
        field.stringValue = ""
        openedAt = ContinuousClock.now
        firstKeyAt = nil
        confirmedRoad = nil
        setFooter(nil)
        requery()
        present()
    }

    package func showWindowChooser(pid: pid_t, appName: String) {
        showAsked(nil)
        setFooter(nil)
        mode = .windows(pid: pid, appName: appName, cameFromApps: false)
        field.setPlaceholder("Search \(appName) windows")
        field.stringValue = ""
        requery()
        present()
    }

    package func hide() {
        keys.hide()?.removeFromSuperview()
        closeMenu()
        panel.orderOut(nil)
    }

    private func present() {
        panel.makeKeyAndOrderFront(nil)
        panel.orderFrontRegardless()
        panel.makeFirstResponder(field)
    }

    private func requery() {
        let query = field.stringValue
        switch mode {
        case .apps:
            rows = appIndex.query(query).map(Row.app)
        case let .letter(ask):
            rows = letterRows(query, ask: ask)
        case let .windows(pid, _, _):
            var windows = model.windows.values.filter { $0.isAlive && $0.pid == pid }
            windows.sort {
                ($0.lastFocused ?? .distantPast) > ($1.lastFocused ?? .distantPast)
            }
            let trimmed = query.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                if windows.count > 1, let focusedID = model.focusedID,
                   windows.first?.id == focusedID
                {
                    windows.append(windows.removeFirst())
                }
                rows = windows.prefix(10).map(Row.window)
            } else {
                rows = FuzzyIndex(windows) { [$0.title.isEmpty ? $0.appName : $0.title] }
                    .search(trimmed, limit: 10).map { Row.window($0.item) }
            }
        }
        selected = 0
        if HotkeyEngine.traceTap {
            Log.info("searcher: '\(query)' -> \(rows.prefix(4).map(rowName).joined(separator: ", "))")
        }
        layoutRows()
        reposition()
    }

    static let letterRowLimit = 8

    private func letterRows(_ query: String, ask: LetterAsk) -> [Row] {
        let candidates = appIndex.query("", limit: .max).filter { $0.bundleID != Lodestar.bundleID }.flatMap { entry -> [Row] in
            let profiles = browser(for: entry).map(profilesOf) ?? []
            return [.app(entry)] + profiles.map { .profile(entry, $0) }
        }.filter { $0.target != ask.current }
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard trimmed.isEmpty else {
            return FuzzyIndex(candidates) { [self.rowName($0)] }.search(trimmed, limit: Self.letterRowLimit).map(\.item)
        }
        let letter = ask.letters.last ?? ""
        func rank(_ row: Row) -> Int {
            guard let target = row.target, chainsTo(target).isEmpty else { return 2 }
            let spoken = if case let .profile(_, profile) = row { profile.display } else { rowName(row) }
            return spoken.lowercased().hasPrefix(letter) ? 0 : 1
        }
        let ranked = candidates.enumerated().map { (rank: rank($0.element), at: $0.offset, row: $0.element) }
            .sorted { ($0.rank, $0.at) < ($1.rank, $1.at) }
        return ranked.prefix(Self.letterRowLimit).map(\.row)
    }

    private func rowName(_ row: Row) -> String {
        switch row {
        case let .app(entry): entry.name
        case let .profile(_, profile): GraphTarget.browserProfile(profile).label
        case let .window(window): window.title
        }
    }

    private static func keyed(_ chain: [String]) -> String {
        "[lode]" + chain.map { "[\($0)]" }.joined()
    }

    private func layoutRows() {
        while rowViews.count < rows.count {
            let view = SearcherRowView(rowHeight: rowHeight)
            rowViews.append(view)
            rowsStack.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: rowsStack.widthAnchor).isActive = true
        }
        for (index, view) in rowViews.enumerated() {
            if index < rows.count {
                view.isHidden = false
                configure(view, row: rows[index])
                view.setSelected(index == selected)
            } else {
                view.isHidden = true
            }
        }
        if iconCache.count > 128 {
            let live = Set(rows.map(\.identity))
            iconCache = iconCache.filter { live.contains($0.key) }
        }
    }

    private func cachedIcon(for identity: String, load: () -> NSImage?) -> NSImage? {
        if let hit = iconCache[identity] {
            return hit
        }
        guard let loaded = load() else { return nil }
        iconCache[identity] = loaded
        return loaded
    }

    private func configure(_ view: SearcherRowView, row: Row) {
        switch row {
        case let .app(entry):
            var chips: [[String]] = []
            if let address = graphAddress(entry.name.lowercased()) {
                chips.append(address)
            }
            view.configure(
                identity: row.identity,
                icon: { self.cachedIcon(for: row.identity) { NSWorkspace.shared.icon(forFile: entry.url.path) } },
                title: entry.name,
                chips: chips,
                showDot: entry.isRunning,
            )
        case let .profile(entry, profile):
            view.configure(
                identity: row.identity,
                icon: { self.cachedIcon(for: row.identity) { NSWorkspace.shared.icon(forFile: entry.url.path) } },
                title: rowName(row),
                chips: chainsTo(.browserProfile(profile)).prefix(1).map(\.self),
                showDot: false,
            )
        case let .window(window):
            view.configure(
                identity: row.identity,
                icon: { self.cachedIcon(for: row.identity) { NSRunningApplication(processIdentifier: window.pid)?.icon } },
                title: window.title.isEmpty ? window.appName : window.title,
                chips: [],
                showDot: false,
            )
        }
    }

    private func barFrame() -> NSRect {
        let count = CGFloat(rows.count)
        let rowsArea = BarTheme.rowsArea(count: rows.count)
        let height = BarTheme.fieldArea + rowsArea + footerHeight + keys.height
        return BarTheme.barFrame(width: panelWidth, height: height)
    }

    private func reposition() {
        let next = SoftShadow.outset(barFrame())
        if panel.frame != next {
            panel.setFrame(next, display: true)
        }
    }

    package func controlTextDidChange(_: Notification) {
        if firstKeyAt == nil, !field.stringValue.isEmpty {
            firstKeyAt = ContinuousClock.now
        }
        requery()
    }

    package func control(_: NSControl, textView _: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if let delta = ListKeys.delta(for: commandSelector,
                                      letter: ListKeys.letter(of: NSApp.currentEvent),
                                      control: NSApp.currentEvent?.modifierFlags
                                          .contains(.control) ?? false)
        {
            moveSelection(delta)
            return true
        }
        switch commandSelector {
        case #selector(NSResponder.deleteBackward(_:)):
            guard case let .letter(ask) = mode, ask.current != nil, field.stringValue.isEmpty else { return false }
            if let problem = removeFromGraph(ask.letters) {
                setFooter(("✕ \(problem)", nil))
            } else {
                hide()
                ask.done()
            }
            return true
        case #selector(NSResponder.insertNewline(_:)):
            let shift = NSApp.currentEvent?.modifierFlags.contains(.shift) ?? false
            pick(beside: shift)
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            if case .windows(_, _, true) = mode {
                mode = .apps
                field.setPlaceholder("Search apps and windows")
                field.stringValue = ""
                requery()
            } else {
                if case .apps = mode, !field.stringValue.isEmpty {
                    observations?.launcherAbandoned(typed: field.stringValue.count)
                    onAbandon()
                }
                openedAt = nil
                firstKeyAt = nil
                hide()
            }
            return true
        case #selector(NSResponder.insertTab(_:)):
            if case .apps = mode,
               rows.indices.contains(selected),
               case let .app(entry) = rows[selected],
               entry.isRunning, let pid = entry.pid
            {
                mode = .windows(pid: pid, appName: entry.name, cameFromApps: true)
                field.setPlaceholder("Search \(entry.name) windows")
                field.stringValue = ""
                requery()
            } else {
                moveSelection(1)
            }
            return true
        case #selector(NSResponder.insertBacktab(_:)):
            moveSelection(-1)
            return true
        default:
            return false
        }
    }

    private func moveSelection(_ delta: Int) {
        guard !rows.isEmpty else { return }
        let previous = selected
        selected = (selected + delta + rows.count) % rows.count
        if rowViews.indices.contains(previous) {
            rowViews[previous].setSelected(false)
        }
        if rowViews.indices.contains(selected) {
            rowViews[selected].setSelected(true)
        }
    }

    private func give(_ row: Row, ask: LetterAsk, beside: Bool) {
        guard let target = row.target else { return }
        if let problem = place(ask.letters, target) {
            setFooter(("✕ \(problem)", nil))
            reposition()
            return
        }
        hide()
        if ask.opens {
            actions.summon(target, beside: beside, via: .searcher)
        }
        ask.done()
    }

    private func setFooter(_ note: (now: String, next: String?)?) {
        footer.arrangedSubviews.forEach { footer.removeArrangedSubview($0); $0.removeFromSuperview() }
        footerShown = note != nil
        guard let note else { return }
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        footer.addArrangedSubview(Keycaps.sentence(note.now))
        footer.addArrangedSubview(spacer)
        if let next = note.next {
            footer.addArrangedSubview(Keycaps.sentence(next))
        }
    }

    private func pick(beside: Bool) {
        guard rows.indices.contains(selected) else { return }
        let row = rows[selected]
        if case let .letter(ask) = mode {
            give(row, ask: ask, beside: beside)
            return
        }
        if case let .app(entry) = row, let observations,
           let chain = Coach.roadClosed(observations: observations.observations,
                                        app: entry.name),
           confirmedRoad != entry.name.lowercased()
        {
            confirmedRoad = entry.name.lowercased()
            setFooter(("Press again to open", Self.keyed(chain)))
            reposition()
            return
        }
        let now = ContinuousClock.now
        hide()
        let query = field.stringValue.trimmingCharacters(in: .whitespaces)
        switch row {
        case let .app(entry):
            let cost = Observations.LauncherCost(
                typed: query.count,
                prefix: String(query.lowercased().prefix(2)),
                rank: selected,
                listLength: rows.count,
                openToFirstKey: firstKeyAt.flatMap { first in
                    openedAt.map { $0.duration(to: first).inSeconds }
                },
                openToCommit: openedAt.map { $0.duration(to: now).inSeconds },
            )
            actions.pick(entry, beside: beside, cost: cost)
        case let .profile(_, profile):
            actions.summon(.browserProfile(profile), beside: beside, via: .searcher)
        case let .window(window):
            observations?.reached(window.appName, via: .chooser, at: Moment.now.date)
            actions.summonWindow(window.id, beside: beside)
        }
        openedAt = nil
        firstKeyAt = nil
    }

    private func handleKeyEquivalent(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .option, .control]) == .command,
              event.charactersIgnoringModifiers?.lowercased() == "k" else { return false }
        if case .closed = menuState {
            if case .apps = mode, rows.indices.contains(selected),
               case let .app(entry) = rows[selected]
            {
                menuState = .chain(entry: entry, letters: [], profile: nil, error: nil)
                renderMenu()
            }
        } else {
            closeMenu()
        }
        return true
    }

    private func browser(for entry: AppIndex.Entry) -> Browser? {
        Browser.allCases.first { $0.bundleID == entry.bundleID }
    }

    private func profileChoices(for browser: Browser) -> [BrowserProfile] {
        Array(profilesOf(browser).prefix(9))
    }

    private func target(_ entry: AppIndex.Entry, profile: BrowserProfile?) -> GraphTarget {
        profile.map { .browserProfile($0) } ?? .app(entry.name)
    }

    private func handleMenuKey(_ event: NSEvent) -> Bool {
        if case .closed = menuState {
            return false
        }
        let mods = event.modifierFlags.intersection([.command, .option, .control])
        if mods == .command {
            if event.charactersIgnoringModifiers?.lowercased() == "k" {
                closeMenu()
            }
            return true
        }
        guard mods.isEmpty else { return true }

        switch event.keyCode {
        case 53:
            switch menuState {
            case let .profiles(entry, letters, profile):
                menuState = .chain(entry: entry, letters: letters, profile: profile,
                                   error: nil)
                renderMenu()
            default:
                closeMenu()
            }
            return true
        case 36, 76:
            fireMenuSelection()
            return true
        case 48:
            switch menuState {
            case let .chain(entry, letters, profile, _):
                if let browser = browser(for: entry), !profileChoices(for: browser).isEmpty {
                    menuState = .profiles(entry: entry, letters: letters, profile: profile)
                    renderMenu()
                }
            case let .profiles(entry, letters, profile):
                menuState = .chain(entry: entry, letters: letters, profile: profile,
                                   error: nil)
                renderMenu()
            default:
                break
            }
            return true
        case 51:
            guard case .chain(let entry, var letters, let profile, _) = menuState else { return true }
            guard letters.isEmpty else {
                letters.removeLast()
                menuState = .chain(entry: entry, letters: letters, profile: profile, error: nil)
                renderMenu()
                return true
            }
            if let chain = chainsTo(target(entry, profile: profile)).first {
                finishMenu(removeFromGraph(chain), entry: entry, letters: [], profile: profile)
            }
            return true
        case 125, 126:
            return true
        default:
            break
        }

        guard let typed = event.charactersIgnoringModifiers?.lowercased(), !typed.isEmpty else {
            return true
        }
        switch menuState {
        case .chain(let entry, var letters, let profile, _):
            for ch in typed where ch.isASCII && ch.isLetter {
                letters.append(String(ch))
            }
            menuState = .chain(entry: entry, letters: letters, profile: profile, error: nil)
            renderMenu()
        case let .profiles(entry, letters, _):
            guard let index = Int(typed) else { break }
            if index == 0 {
                menuState = .chain(entry: entry, letters: letters, profile: nil, error: nil)
                renderMenu()
            } else if let browser = browser(for: entry) {
                let choices = profileChoices(for: browser)
                if choices.indices.contains(index - 1) {
                    menuState = .chain(entry: entry, letters: letters,
                                       profile: choices[index - 1], error: nil)
                    renderMenu()
                }
            }
        case .closed:
            break
        }
        return true
    }

    private func fireMenuSelection() {
        switch menuState {
        case let .chain(entry, letters, profile, _):
            let target = target(entry, profile: profile)
            guard !letters.isEmpty, placeProblem(letters) == nil, targetAt(letters) != target else { return }
            finishMenu(place(letters, target), entry: entry, letters: letters, profile: profile)
        case let .profiles(entry, letters, profile):
            menuState = .chain(entry: entry, letters: letters, profile: profile, error: nil)
            renderMenu()
        case .closed:
            break
        }
    }

    private func finishMenu(_ problem: String?, entry: AppIndex.Entry, letters: [String], profile: BrowserProfile?) {
        if let problem {
            menuState = .chain(entry: entry, letters: letters, profile: profile, error: problem)
            renderMenu()
        } else {
            closeMenu()
            requery()
        }
    }

    private func closeMenu() {
        menuState = .closed
        graphCard.hide()
        profilesCard.hide()
    }

    private func renderMenu() {
        let anchor = OptionsCard.Anchor.row(selectedRowScreenFrame(), panel: SoftShadow.inset(panel.frame))
        switch menuState {
        case .closed:
            graphCard.hide()
            profilesCard.hide()
        case .chain, .profiles:
            renderChainCard(anchor: anchor)
        }
    }

    private func renderChainCard(anchor: OptionsCard.Anchor) {
        let entry: AppIndex.Entry
        let letters: [String]
        let profile: BrowserProfile?
        let error: String?
        let listOpen: Bool
        switch menuState {
        case let .chain(e, l, p, problem):
            (entry, letters, profile, error, listOpen) = (e, l, p, problem, false)
        case let .profiles(e, l, p):
            (entry, letters, profile, error, listOpen) = (e, l, p, nil, true)
        default:
            return
        }

        let target = target(entry, profile: profile)
        let standing = chainsTo(target).first
        let blocked = error ?? placeProblem(letters)
        let verdict: String = if let blocked {
            blocked
        } else if letters.isEmpty {
            standing.map { "\(Self.keyed($0)) opens it now" } ?? "Press the letter that should open it"
        } else if let holder = targetAt(letters), holder != target {
            "\(Self.keyed(letters)) opens \(target.label), not \(holder.label)"
        } else {
            "\(Self.keyed(letters)) opens \(target.label)"
        }

        var control: OptionsCard.Item?
        var choices: [BrowserProfile] = []
        if let browser = browser(for: entry) {
            choices = profileChoices(for: browser)
            if !choices.isEmpty {
                control = OptionsCard.Item(
                    keycap: "⇥", title: "Profile",
                    symbol: profile == nil
                        ? .profileUnpinned : .profilePinned,
                    detail: profile?.display ?? "Automatic",
                )
            }
        }

        graphCard.present(.typing(OptionsCard.Typing(
            header: "A letter for \(entry.name)",
            body: .keys(letters),
            verdict: verdict,
            problem: blocked != nil,
            commits: !letters.isEmpty,
            control: control,
            footer: letters.isEmpty ? (standing == nil ? "esc Back" : "⌫ Free it    esc Back") : "⌫ Erase    esc Back",
        )), anchor: anchor)

        guard listOpen, !choices.isEmpty else {
            profilesCard.hide()
            return
        }
        var items = [OptionsCard.Item(
            keycap: "0", title: "Automatic",
            symbol: profile == nil ? .chosen : .notChosen,
        )]
        for (index, choice) in choices.enumerated() {
            items.append(OptionsCard.Item(
                keycap: "\(index + 1)", title: choice.display,
                symbol: profile?.canonical == choice.canonical
                    ? .chosen : .notChosen,
            ))
        }
        profilesCard.present(.items(OptionsCard.Menu(
            header: "Opens in", items: items, footer: "⇥ Back    esc Cancel",
        )), anchor: .card(graphCard.frame, panel: SoftShadow.inset(panel.frame)))
    }

    private func selectedRowScreenFrame() -> NSRect {
        guard rowViews.indices.contains(selected), !rowViews[selected].isHidden else { return SoftShadow.inset(panel.frame) }
        let view = rowViews[selected]
        return panel.convertToScreen(view.convert(view.bounds, to: nil))
    }

    package func windowDidResignKey(_: Notification) {
        hide()
    }
}

#if DEBUG
    package enum SearcherRowPreview {
        package static func show() -> NSPanel {
            let panel = Ceramic.makePanel(level: .statusBar)
            let height = 230 + BarTheme.fieldArea
            let root = NSView(frame: NSRect(x: 0, y: 0, width: BarTheme.panelWidth, height: height))
            Ceramic.installPane(in: root, cornerRadius: BarTheme.surfaceRadius)

            let stack = NSStackView()
            stack.orientation = .vertical
            stack.spacing = 2
            stack.translatesAutoresizingMaskIntoConstraints = false

            func icon(_ path: String) -> NSImage? {
                FileManager.default.fileExists(atPath: path)
                    ? NSWorkspace.shared.icon(forFile: path) : nil
            }
            let samples: [(String, String, [[String]], Bool)] = [
                ("/Applications/Safari.app", "Safari", [["w"]], false),
                ("/System/Applications/Mail.app", "Mail", [["e", "p"]], true),
                ("/System/Applications/Notes.app", "Notes", [["n"]], false),
                ("/System/Applications/Utilities/Terminal.app", "Terminal", [], false),
            ]
            for (offset, sample) in samples.enumerated() {
                let row = SearcherRowView(rowHeight: BarTheme.rowHeight)
                row.configure(identity: sample.1, icon: { icon(sample.0) },
                              title: sample.1, chips: sample.2, showDot: sample.3)
                row.setSelected(offset == 1)
                stack.addArrangedSubview(row)
                row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            }

            let glyph = GlyphView(.appsAndWindows, size: BarTheme.inputGlyph)
            glyph.contentTintColor = BarTheme.secondaryColor
            let placeholder = NSTextField(labelWithAttributedString: BarTheme.placeholder("Apps and windows", role: .field))
            let field = NSStackView(views: [glyph, placeholder])
            field.spacing = Grid.part
            field.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(field)
            root.addSubview(stack)
            NSLayoutConstraint.activate([
                field.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: BarTheme.fieldInset),
                field.centerYAnchor.constraint(equalTo: root.topAnchor, constant: BarTheme.fieldArea / 2),
                stack.topAnchor.constraint(equalTo: root.topAnchor, constant: BarTheme.fieldArea + 12),
                stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 10),
                stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -10),
            ])
            SoftShadow.host(root, in: panel, cornerRadius: BarTheme.surfaceRadius)
            panel.setFrame(SoftShadow.outset(NSRect(x: 400, y: 400, width: BarTheme.panelWidth, height: height)),
                           display: true)
            panel.orderFrontRegardless()
            return panel
        }
    }
#endif
