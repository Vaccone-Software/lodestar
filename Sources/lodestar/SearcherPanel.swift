import AppKit
import LodestarCore
import Stoic
import StoicTime

final class SearcherController: NSObject, NSTextFieldDelegate, NSWindowDelegate {
    private enum Row {
        case app(AppIndex.Entry)
        case window(WindowModel.Window)

        var identity: String {
            switch self {
            case let .app(entry): "app:\(entry.bundleID ?? entry.url.path)"
            case let .window(window): "win:\(window.id)"
            }
        }
    }

    private enum Mode {
        case apps
        case windows(pid: pid_t, appName: String, cameFromApps: Bool)
    }

    private struct Binding {
        let chain: [String]
        let profile: BrowserProfile?
    }

    private enum MenuState {
        case closed
        case list(entry: AppIndex.Entry, bindings: [Binding], error: String?)
        case chain(entry: AppIndex.Entry, letters: [String],
                   profile: BrowserProfile?, error: String?)
        case profiles(entry: AppIndex.Entry, letters: [String],
                      profile: BrowserProfile?)
    }

    private enum ListAction {
        case add
        case remove(Binding)
    }

    private let panel: KeyablePanel
    private let root = NSView()
    private let field = InputField()
    private let magnifier = GlyphView(.appsAndWindows, size: BarTheme.inputGlyph, description: "apps and windows")
    private let well = WellView(cornerRadius: BarTheme.paneRowRadius)
    private let rowsStack = NSStackView()
    private let footer = NSStackView()
    private var footerShown = false
    private let appIndex: AppIndex
    private let actions: Actions
    private let model: WindowModel

    var graphAddress: (String) -> [String]? = { _ in nil }
    var graphChains: (String) -> [[String]] = { _ in [] }
    var browserBindings: (Browser, String) -> [(chain: [String], target: GraphTarget)] = { _, _ in [] }
    var chainProblem: ([String]) -> String? = { _ in nil }
    var addToGraph: ([String], AppIndex.Entry, BrowserProfile?) -> String? = { _, _, _ in "graph editing is unavailable" }
    var removeFromGraph: ([String]) -> String? = { _ in "graph editing is unavailable" }
    var observations: ObservationStore?
    var onAbandon: () -> Void = {}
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

    init(appIndex: AppIndex, actions: Actions, model: WindowModel) {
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
            field.leadingAnchor.constraint(equalTo: magnifier.trailingAnchor, constant: Grid.part),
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

    var isVisible: Bool {
        panel.isVisible
    }

    private let keys = BarKeys()
    var keysShown: Bool {
        keys.isShown
    }

    func toggleKeys(_ sections: [CheatSheet.Section]) {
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

    func hideKeys() {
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

    func show() {
        appIndex.refreshIfStale()
        closeMenu()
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

    func showWindowChooser(pid: pid_t, appName: String) {
        mode = .windows(pid: pid, appName: appName, cameFromApps: false)
        field.setPlaceholder("Search \(appName) windows")
        field.stringValue = ""
        requery()
        present()
    }

    func hide() {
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
        case let .windows(pid, _, _):
            var windows = model.windows.values.filter { $0.isAlive && $0.pid == pid }
            let trimmed = query.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                windows.sort {
                    ($0.lastFocused ?? .distantPast) > ($1.lastFocused ?? .distantPast)
                }
                if windows.count > 1, let focusedID = model.focusedID,
                   windows.first?.id == focusedID
                {
                    windows.append(windows.removeFirst())
                }
            } else {
                windows = Fuzzy.rank(query: trimmed, candidates: windows,
                                     key: { $0.title.isEmpty ? $0.appName : $0.title })
            }
            rows = windows.prefix(10).map(Row.window)
        }
        selected = 0
        if HotkeyEngine.traceTap {
            Log.info("searcher: '\(query)' -> \(rows.prefix(4).map(rowName).joined(separator: ", "))")
        }
        layoutRows()
        reposition()
    }

    private func rowName(_ row: Row) -> String {
        switch row {
        case let .app(entry): entry.name
        case let .window(window): window.title
        }
    }

    private static func display(_ chain: [String]) -> String {
        chain.joined(separator: " ")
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
        let visible = ActivePolicy.presentationFrame
        let origin = NSPoint(
            x: visible.midX - panelWidth / 2,
            y: visible.minY + visible.height * BarTheme.topLine - height,
        )
        return NSRect(origin: origin, size: NSSize(width: panelWidth, height: height))
    }

    private func reposition() {
        let next = SoftShadow.outset(barFrame())
        if panel.frame != next {
            panel.setFrame(next, display: true)
        }
    }

    func controlTextDidChange(_: Notification) {
        if firstKeyAt == nil, !field.stringValue.isEmpty {
            firstKeyAt = ContinuousClock.now
        }
        requery()
    }

    func control(_: NSControl, textView _: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if let delta = ListKeys.delta(for: commandSelector,
                                      letter: ListKeys.letter(of: NSApp.currentEvent),
                                      control: NSApp.currentEvent?.modifierFlags
                                          .contains(.control) ?? false)
        {
            moveSelection(delta)
            return true
        }
        switch commandSelector {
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

    private func setFooter(_ note: (now: String, next: String)?) {
        footer.arrangedSubviews.forEach { footer.removeArrangedSubview($0); $0.removeFromSuperview() }
        footerShown = note != nil
        guard let note else { return }
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        footer.addArrangedSubview(Keycaps.sentence(note.now))
        footer.addArrangedSubview(spacer)
        footer.addArrangedSubview(Keycaps.sentence(note.next))
    }

    private func pick(beside: Bool) {
        guard rows.indices.contains(selected) else { return }
        let row = rows[selected]
        if case let .app(entry) = row, let observations,
           let chain = Coach.roadClosed(observations: observations.observations,
                                        app: entry.name),
           confirmedRoad != entry.name.lowercased()
        {
            confirmedRoad = entry.name.lowercased()
            let address = (["lode"] + chain).map { "[\($0)]" }.joined()
            setFooter(("Press again to open", address))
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
        case let .window(window):
            observations?.reached(window.appName, via: .chooser, at: Moment.now.date)
            actions.summonWindow(window.id, beside: beside)
        }
        openedAt = nil
        firstKeyAt = nil
    }

    /// AppKit routes ⌘-chords to performKeyEquivalent before sendEvent, so ⌘K must close the card here too.
    private func handleKeyEquivalent(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .option, .control]) == .command,
              event.charactersIgnoringModifiers?.lowercased() == "k" else { return false }
        if case .closed = menuState {
            if case .apps = mode, rows.indices.contains(selected),
               case let .app(entry) = rows[selected]
            {
                menuState = .list(entry: entry, bindings: bindings(for: entry), error: nil)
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

    private func bindings(for entry: AppIndex.Entry) -> [Binding] {
        guard let browser = browser(for: entry) else {
            return graphChains(entry.name.lowercased()).map { Binding(chain: $0, profile: nil) }
        }
        return browserBindings(browser, entry.name).map { chain, target in
            guard case let .browserProfile(profile) = target else {
                return Binding(chain: chain, profile: nil)
            }
            return Binding(chain: chain, profile: profile)
        }
    }

    private func profileChoices(for browser: Browser) -> [BrowserProfile] {
        BrowserProfiles.displayNames(for: browser).prefix(9).map {
            BrowserProfile(browser: browser, display: $0)
        }
    }

    private func hasUnboundTarget(_ entry: AppIndex.Entry, bindings: [Binding]) -> Bool {
        guard let browser = browser(for: entry) else { return bindings.isEmpty }
        guard bindings.contains(where: { $0.profile == nil }) else { return true }
        let bound = Set(bindings.compactMap { $0.profile?.canonical })
        return profileChoices(for: browser).contains { !bound.contains($0.canonical) }
    }

    private func duplicateProblem(_ entry: AppIndex.Entry,
                                  profile: BrowserProfile?) -> String?
    {
        let taken = bindings(for: entry).first {
            switch ($0.profile, profile) {
            case (nil, nil): true
            case let (bound?, picked?): bound.canonical == picked.canonical
            default: false
            }
        }
        guard let taken else { return nil }
        return "\(targetLabel(entry, profile: profile)) is already lode \(Self.display(taken.chain))"
    }

    private func targetLabel(_ entry: AppIndex.Entry, profile: BrowserProfile?) -> String {
        profile.map { GraphTarget.browserProfile($0).label } ?? entry.name
    }

    private func listActions(entry: AppIndex.Entry,
                             bindings: [Binding]) -> [(keycap: String, action: ListAction)]
    {
        var actions: [(keycap: String, action: ListAction)] = []
        if hasUnboundTarget(entry, bindings: bindings) {
            actions.append((keycap: "a", action: .add))
        }
        if bindings.count == 1 {
            actions.append((keycap: "d", action: .remove(bindings[0])))
        } else {
            for (index, binding) in bindings.prefix(9).enumerated() {
                actions.append((keycap: "\(index + 1)", action: .remove(binding)))
            }
        }
        return actions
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
            case let .chain(entry, _, _, _):
                menuState = .list(entry: entry, bindings: bindings(for: entry), error: nil)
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
            if case .chain(let entry, var letters, let profile, _) = menuState,
               !letters.isEmpty
            {
                letters.removeLast()
                menuState = .chain(entry: entry, letters: letters, profile: profile,
                                   error: nil)
                renderMenu()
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
        case let .list(entry, bindings, _):
            guard let match = listActions(entry: entry, bindings: bindings)
                .first(where: { $0.keycap == typed }) else { break }
            switch match.action {
            case .add: beginChain(entry)
            case let .remove(binding): removeChain(binding.chain)
            }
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
        case let .list(entry, bindings, _):
            let actions = listActions(entry: entry, bindings: bindings)
            guard actions.count == 1, let only = actions.first else { return }
            switch only.action {
            case .add: beginChain(entry)
            case let .remove(binding): removeChain(binding.chain)
            }
        case let .chain(entry, letters, profile, _):
            guard !letters.isEmpty, chainProblem(letters) == nil,
                  duplicateProblem(entry, profile: profile) == nil else { return }
            if let problem = addToGraph(letters, entry, profile) {
                menuState = .chain(entry: entry, letters: letters, profile: profile,
                                   error: problem)
                renderMenu()
            } else {
                closeMenu()
                requery()
            }
        case let .profiles(entry, letters, profile):
            menuState = .chain(entry: entry, letters: letters, profile: profile, error: nil)
            renderMenu()
        case .closed:
            break
        }
    }

    private func beginChain(_ entry: AppIndex.Entry) {
        menuState = .chain(entry: entry, letters: [], profile: nil, error: nil)
        renderMenu()
    }

    private func removeChain(_ chain: [String]) {
        guard case let .list(entry, bindings, _) = menuState else { return }
        if let problem = removeFromGraph(chain) {
            menuState = .list(entry: entry, bindings: bindings, error: problem)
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
        case let .list(entry, bindings, error):
            profilesCard.hide()
            let isBrowser = browser(for: entry) != nil
            let items = listActions(entry: entry, bindings: bindings).map { keycap, action in
                switch action {
                case .add:
                    OptionsCard.Item(keycap: keycap, title: "Add to graph",
                                     symbol: .add)
                case let .remove(binding):
                    OptionsCard.Item(keycap: keycap, title: "Remove from graph",
                                     symbol: .remove, isDestructive: true,
                                     chain: bindings.count > 1 ? binding.chain : [],
                                     detail: isBrowser
                                         ? (binding.profile?.display ?? "Inherit") : nil)
                }
            }
            graphCard.present(.items(OptionsCard.Menu(
                items: items, error: error,
                note: bindings.count > 9
                    ? "the digits stop at nine, the config file holds the rest" : nil,
            )), anchor: anchor)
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

        let verdict: String
        let problem: Bool
        if let error {
            verdict = error
            problem = true
        } else if letters.isEmpty {
            verdict = "each letter is a key in the chain"
            problem = false
        } else if let blocked = chainProblem(letters) {
            verdict = blocked
            problem = true
        } else if let duplicate = duplicateProblem(entry, profile: profile) {
            verdict = duplicate
            problem = true
        } else {
            verdict = "add lode \(Self.display(letters)) → \(targetLabel(entry, profile: profile))"
            problem = false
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
                    detail: profile?.display ?? "Inherit",
                )
            }
        }

        graphCard.present(.typing(OptionsCard.Typing(
            header: "Add \(entry.name) to graph",
            body: .keys(letters),
            verdict: verdict,
            problem: problem,
            control: control,
            footer: "⌫ back up    esc back",
        )), anchor: anchor)

        guard listOpen, !choices.isEmpty else {
            profilesCard.hide()
            return
        }
        var items = [OptionsCard.Item(
            keycap: "0", title: "Inherit",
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
            header: "Opens in", items: items, footer: "⇥ back    esc cancel",
        )), anchor: .card(graphCard.frame, panel: SoftShadow.inset(panel.frame)))
    }

    private func selectedRowScreenFrame() -> NSRect {
        guard rowViews.indices.contains(selected), !rowViews[selected].isHidden else { return SoftShadow.inset(panel.frame) }
        let view = rowViews[selected]
        return panel.convertToScreen(view.convert(view.bounds, to: nil))
    }

    func windowDidResignKey(_: Notification) {
        hide()
    }
}

private final class SearcherRowView: ListRow {
    private let icon = RowIcon.view(nil)
    private var keys: [KeyStrokes] = []
    private let enter = Key("⏎")
    private var dot: RowDot?
    private var identity = ""
    private var trailingSignature = ""
    private var selectedState = false

    init(rowHeight: CGFloat) {
        super.init(height: rowHeight)
        setLead(icon)
        enter.lit = true
        enter.isHidden = true
        setTrailing([enter])
    }

    required init?(coder _: NSCoder) {
        nil
    }

    func configure(identity: String, icon iconLoader: () -> NSImage?, title: String,
                   chips: [[String]], showDot: Bool)
    {
        if identity != self.identity {
            self.identity = identity
            icon.image = iconLoader() ?? NSImage()
        }
        if self.title.stringValue != title {
            self.title.stringValue = title
        }

        let signature = chips.map { $0.joined(separator: ",") }.joined(separator: "|") + (showDot ? "|dot" : "")
        if signature != trailingSignature {
            trailingSignature = signature
            keys = chips.map { KeyStrokes($0) }
            setTrailing(keys + [enter])
            if let dot {
                titleLine.removeArrangedSubview(dot); dot.removeFromSuperview()
            }
            dot = nil
            if showDot {
                let mark = RowDot(.quiet)
                titleLine.addArrangedSubview(mark)
                dot = mark
            }
            restyle()
        }
    }

    func setSelected(_ selected: Bool) {
        guard selected != selectedState else { return }
        selectedState = selected
        restyle()
    }

    private func restyle() {
        choose(selectedState)
        title.textColor = BarTheme.ink
        enter.isHidden = !selectedState
        refreshTrailing()
    }
}

/// Titled with a hidden title bar: a borderless key window gets a square shadow and hairline around rounded glass.
final class KeyablePanel: CeramicPanel {
    override var canBecomeKey: Bool {
        true
    }

    override var canBecomeMain: Bool {
        false
    }

    var onKeyEquivalent: ((NSEvent) -> Bool)?
    var onKeyDown: ((NSEvent) -> Bool)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if let onKeyEquivalent, onKeyEquivalent(event) {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, let onKeyDown, onKeyDown(event) {
            return
        }
        super.sendEvent(event)
    }

    override init(contentRect: NSRect, styleMask _: NSWindow.StyleMask,
                  backing backingStoreType: NSWindow.BackingStoreType, defer flag: Bool)
    {
        super.init(contentRect: contentRect,
                   styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel],
                   backing: backingStoreType, defer: flag)
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        standardWindowButton(.closeButton)?.isHidden = true
        standardWindowButton(.miniaturizeButton)?.isHidden = true
        standardWindowButton(.zoomButton)?.isHidden = true
        isMovable = false
    }
}

#if DEBUG
    enum SearcherRowPreview {
        static func show() -> NSPanel {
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
