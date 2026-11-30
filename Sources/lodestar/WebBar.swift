import AppKit
import LodestarCore

/// The web bar (`lode ⏎`): a second, deliberately separate grammar. Every
/// row here is a destination on the web — named links, bare domains routed
/// by pattern, anything else a search — and each row wears the profile it
/// will open in. ⌘K promotes the selected row: a domain becomes a named
/// link or a route, a link can be routed or removed, all written straight
/// into the config. Chromium family only for now.
final class WebBarController: NSObject, NSTextFieldDelegate, NSWindowDelegate {
    struct WebRow {
        enum Kind {
            case link, domain, search

            /// The state machine's own vocabulary for the same three things.
            var menuKind: WebMenu.RowKind {
                switch self {
                case .link: return .link
                case .domain: return .domain
                case .search: return .search
                }
            }
        }

        let kind: Kind
        let title: String
        /// The destination, ready to open: the scheme already added.
        let url: String
        /// What was typed, before normalizing — what a saved link stores, so
        /// the config keeps the line you would have written by hand.
        let raw: String
        /// The link's name, when this row is one: what a remove targets.
        var name: String?
        /// The link's pinned profile, when it has one.
        var pinnedProfileKey: String?
        let resolution: ProfileResolution
        var profile: BrowserProfile { resolution.profile }
        /// Where ⏎ opens it: a profile, or a browser with none to choose.
        let target: WebDestination
    }

    private let panel: KeyablePanel
    private let root = NSView()
    private let field = InputField()
    private let globe = GlyphView(.web, size: BarTheme.inputGlyph, description: "links and the web")
    /// The field is a place you put something, so it sinks: a well one pane-inset
    /// inside the pane, rounded at the pane's radius less that inset (as the
    /// chosen row under it is), so the gap round its corners stays even.
    private let well = WellView(cornerRadius: BarTheme.paneRowRadius)
    private let rowsStack = NSStackView()

    /// Wired by the app delegate; refreshed on config reload.
    var config = Config()
    /// The profile of the most recently focused browser window, if any.
    var mostRecentProfile: () -> BrowserProfile? = { nil }
    /// The profile last used in one browser, for Open in's "Last used".
    var recentProfile: (Browser) -> BrowserProfile? = { _ in nil }
    /// A destination opened in a browser with no profiles to choose.
    var performApp: (_ url: String, _ bundleID: String, _ name: String, _ beside: Bool,
                     _ row: String) -> Void = { _, _, _, _, _ in }
    /// The browsers on this Mac, those whose profiles cannot be read, and
    /// each one's key: read from the shell's cache, never asked here.
    var browsers: () -> (installed: [InstalledBrowser], unreadable: Set<Browser>, keys: [String: Character]) = {
        ([], [], [:])
    }
    /// Asked when the bar opens, so a browser installed since is there from
    /// the next keystroke; the answer comes back off this thread.
    var refreshBrowsers: () -> Void = {}
    /// Where Open in sent this Ask: every row opens there until the bar
    /// closes. Written nowhere.
    private var destination: WebDestination?
    /// The selection a requery keeps, once, after Open in.
    private var keepSelection: Int?
    var perform: (_ url: String, _ profile: BrowserProfile, _ beside: Bool,
                  _ row: String) -> Void = { _, _, _, _ in }
    /// The ⌘K writes. Each returns an error string, or nil on success.
    var addLink: (_ name: String, _ url: String, _ profileKey: String?) -> String? = { _, _, _ in
        "link editing is unavailable"
    }
    var removeLink: (_ name: String) -> String? = { _ in "link editing is unavailable" }
    var addRoute: (_ pattern: String, _ profileKey: String) -> String? = { _, _ in
        "route editing is unavailable"
    }
    var removeRoute: (_ pattern: String) -> String? = { _ in "route editing is unavailable" }

    private var rows: [WebRow] = []
    private var selected = 0
    /// Every decision the ⌘K card makes lives in Core, where it is tested.
    private var menu = WebMenu()
    private let card = OptionsCard()
    private let profileCard = OptionsCard()

    private let panelWidth = BarTheme.panelWidth
    private let inputHeight = BarTheme.inputHeight
    private let rowHeight = BarTheme.rowHeight

    override init() {
        panel = KeyablePanel(
            contentRect: NSRect(x: 0, y: 0, width: panelWidth, height: inputHeight),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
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

                globe.contentTintColor = BarTheme.secondaryColor
        globe.translatesAutoresizingMaskIntoConstraints = false

        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.setRole(.field)
        field.textColor = BarTheme.ink
        field.setPlaceholder("Search or enter an address")
        field.delegate = self
        field.translatesAutoresizingMaskIntoConstraints = false

        well.translatesAutoresizingMaskIntoConstraints = false
        well.hold(field)

        rowsStack.orientation = .vertical
        rowsStack.spacing = Grid.hair
        rowsStack.translatesAutoresizingMaskIntoConstraints = false
        keys.install(root: root, below: rowsStack)

        // Where everything goes unless a pin or a rule says otherwise: the
        // inferred profile, said once at the end of the field. A row names
        // its own profile only when it goes somewhere else.
        inferredLabel.setRole(.key)
        inferredLabel.textColor = BarTheme.secondaryColor
        inferredLabel.translatesAutoresizingMaskIntoConstraints = false
        inferredChip.wantsLayer = true
        inferredChip.layer?.cornerRadius = BarTheme.controlRadius
        inferredChip.translatesAutoresizingMaskIntoConstraints = false
        inferredChip.addSubview(inferredLabel)

        root.addSubview(well)
        root.addSubview(globe)
        root.addSubview(field)
        root.addSubview(inferredChip)
        root.addSubview(rowsStack)
        NSLayoutConstraint.activate([
            globe.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: BarTheme.fieldInset),
            globe.centerYAnchor.constraint(equalTo: root.topAnchor, constant: BarTheme.fieldArea - inputHeight / 2),
            field.leadingAnchor.constraint(equalTo: globe.trailingAnchor, constant: Grid.part),
            field.trailingAnchor.constraint(equalTo: inferredChip.leadingAnchor, constant: -Grid.part),
            inferredChip.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -BarTheme.fieldInset),
            inferredChip.centerYAnchor.constraint(equalTo: field.centerYAnchor),
            inferredLabel.leadingAnchor.constraint(equalTo: inferredChip.leadingAnchor, constant: Grid.half),
            inferredLabel.trailingAnchor.constraint(equalTo: inferredChip.trailingAnchor, constant: -Grid.half),
            inferredLabel.topAnchor.constraint(equalTo: inferredChip.topAnchor, constant: Grid.hair),
            inferredLabel.bottomAnchor.constraint(equalTo: inferredChip.bottomAnchor, constant: -Grid.hair),
            field.centerYAnchor.constraint(equalTo: root.topAnchor, constant: BarTheme.fieldArea - inputHeight / 2),
            well.topAnchor.constraint(equalTo: root.topAnchor, constant: BarTheme.paneInset),
            well.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: BarTheme.paneInset),
            well.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -BarTheme.paneInset),
            well.heightAnchor.constraint(equalToConstant: inputHeight),
            rowsStack.topAnchor.constraint(equalTo: well.bottomAnchor, constant: Grid.close),
            rowsStack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: BarTheme.paneInset),
            rowsStack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -BarTheme.paneInset),
        ])
    }

    var isVisible: Bool { panel.isVisible }

    /// The bar's keys, held in its own glass on lode ?.
    private let keys = BarKeys()
    var keysShown: Bool { keys.isShown }

    func toggleKeys(_ sections: [CheatSheet.Section]) {
        if keys.isShown { hideKeys() } else { showKeys(sections) }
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
        if panel.isVisible { hide() } else { show() }
    }

    func show() {
        closeMenu()
        destination = nil
        refreshBrowsers()
        field.stringValue = ""
        requery()
        panel.makeKeyAndOrderFront(nil)
        panel.orderFrontRegardless()
        panel.makeFirstResponder(field)
    }

    func hide() {
        keys.hide()?.removeFromSuperview()
        closeMenu()
        panel.orderOut(nil)
    }
    // MARK: - Resolution

    /// Everything resolution and the ⌘K card need from the config, rebuilt
    /// per query so a reload is picked up without wiring.
    private var context: WebContext {
        var context = WebContext(config: config, mostRecent: mostRecentProfile())
        let found = browsers()
        context.installed = found.installed
        context.unreadable = found.unreadable
        context.browserKeys = found.keys
        return context
    }

    private func resolveProfile(pinned: String?, routedOn text: String) -> ProfileResolution {
        if case .profile(let chosen)? = destination { return chosen }
        return context.resolve(pinned: pinned, routedOn: text)
    }

    /// Where a row opens: what Open in chose, or what the context decides.
    private func resolveTarget(pinned: String?, routedOn text: String) -> WebDestination {
        if let destination { return destination }
        return context.destination(pinned: pinned, routedOn: text)
    }

    private func requery() {
        let query = field.stringValue.trimmingCharacters(in: .whitespaces)
        var built: [WebRow] = []

        let links = query.isEmpty
            ? config.webLinks
            : Fuzzy.rank(query: query, candidates: config.webLinks, key: { "\($0.name) \($0.url)" })
        for link in links.prefix(5) {
            built.append(WebRow(
                kind: .link,
                title: "\(link.name)\u{2002}\(link.url)",
                url: WebRouting.normalize(link.url),
                raw: link.url,
                name: link.name,
                pinnedProfileKey: link.profileKey,
                resolution: resolveProfile(pinned: link.profileKey, routedOn: "\(link.name) \(link.url)"),
                target: resolveTarget(pinned: link.profileKey, routedOn: "\(link.name) \(link.url)")
            ))
        }
        if WebRouting.isDomainLike(query) {
            built.append(WebRow(
                kind: .domain,
                title: query,
                url: WebRouting.normalize(query),
                raw: query,
                resolution: resolveProfile(pinned: nil, routedOn: query),
                target: resolveTarget(pinned: nil, routedOn: query)
            ))
        }
        if !query.isEmpty {
            built.append(WebRow(
                kind: .search,
                title: "Search “\(query)”",
                url: WebRouting.searchURL(template: config.webSearchURL, query: query),
                raw: query,
                resolution: resolveProfile(pinned: nil, routedOn: query),
                target: resolveTarget(pinned: nil, routedOn: query)
            ))
        }

        rows = built
        selected = keepSelection.flatMap { built.indices.contains($0) ? $0 : nil } ?? 0
        keepSelection = nil
        let fallback = resolveTarget(pinned: nil, routedOn: "")
        inferred = fallback
        // Chosen in Open in, the field says so in the accent, with the
        // browser beside a profile: it is a choice, and it is this Ask's.
        if let destination {
            switch destination {
            case .profile(let chosen):
                inferredLabel.stringValue = "\(chosen.profile.display) · \(chosen.profile.browser.label)"
            case .app(_, let name):
                inferredLabel.stringValue = name
            }
            inferredLabel.textColor = BarTheme.onAccent
            inferredChip.layer?.backgroundColor = Ceramic.resolved(BarTheme.accent, in: inferredChip)
        } else {
            inferredLabel.stringValue = fallback.label
            inferredLabel.textColor = BarTheme.secondaryColor
            inferredChip.layer?.backgroundColor = nil
        }
        inferredChip.isHidden = inferredLabel.stringValue.isEmpty
        if HotkeyEngine.traceTap {
            // Shape, never content: which kinds of row the query produced and
            // where each would open. Enough to debug routing; not a record of
            // where you went, even behind the trace flag.
            let shape = rows.map { "\($0.kind)@\($0.profile.display)·\($0.resolution.source.label)" }.joined(separator: " | ")
            Log.info("webbar: \(query.count) chars -> \(shape)")
        }
        renderRows()
        reposition()
    }

    /// Row views are pooled and mutated — typing repaints, it never rebuilds.
    private var rowViews: [WebRowView] = []
    /// The inferred profile, at the end of the field.
    private let inferredChip = FlatChip()
    private let inferredLabel = NSTextField(labelWithString: "")
    /// Where a row goes when nothing decides otherwise.
    private var inferred: WebDestination?

    private func renderRows() {
        while rowViews.count < rows.count {
            let view = WebRowView(height: rowHeight)
            rowViews.append(view)
            rowsStack.addArrangedSubview(view)
        }
        for (index, view) in rowViews.enumerated() {
            if index < rows.count {
                view.isHidden = false
                view.configure(rows[index], showsProfile: !Self.sameTarget(rows[index].target, inferred))
                view.setSelected(index == selected)
            } else {
                view.isHidden = true
            }
        }
    }

    /// Where the bar stands for what it holds: its top edge fixed, so
    /// growing to hold its keys extends it downward.
    private func barFrame() -> NSRect {
        let count = CGFloat(rows.count)
        let rowsArea = BarTheme.rowsArea(count: rows.count)
        let height = BarTheme.fieldArea + rowsArea + keys.height
        let visible = ActivePolicy.presentationFrame
        let origin = NSPoint(
            x: visible.midX - panelWidth / 2,
            y: visible.minY + visible.height * BarTheme.topLine - height
        )
        return NSRect(origin: origin, size: NSSize(width: panelWidth, height: height))
    }

    private func reposition() {
        panel.setFrame(SoftShadow.outset(barFrame()), display: true)
    }

    // MARK: - Keyboard

    func controlTextDidChange(_ notification: Notification) {
        requery()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        // ⌃J/⌃K walk the list beside the arrows, and ⌃N/⌃P arrive here as
        // the arrows themselves — one policy, three panels.
        if let delta = ListKeys.delta(for: commandSelector,
                                      letter: ListKeys.letter(of: NSApp.currentEvent),
                                      control: NSApp.currentEvent?.modifierFlags
                                          .contains(.control) ?? false) {
            moveSelection(delta)
            return true
        }
        switch commandSelector {
        case #selector(NSResponder.insertTab(_:)):
            moveSelection(1)
            return true
        case #selector(NSResponder.insertBacktab(_:)):
            moveSelection(-1)
            return true
        case #selector(NSResponder.insertNewline(_:)):
            let shift = NSApp.currentEvent?.modifierFlags.contains(.shift) ?? false
            pick(beside: shift)
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            hide()
            return true
        default:
            return false
        }
    }

    /// Whether a row goes where the field says: the same profile, or the
    /// same app. What decided it does not matter here, only where it lands.
    private static func sameTarget(_ row: WebDestination, _ field: WebDestination?) -> Bool {
        switch (row, field) {
        case (.profile(let a), .profile(let b)?): return a.profile == b.profile
        case (.app(let a, _), .app(let b, _)?): return a == b
        default: return false
        }
    }

    private func moveSelection(_ delta: Int) {
        guard !rows.isEmpty else { return }
        selected = (selected + delta + rows.count) % rows.count
        renderRows()
    }

    private func pick(beside: Bool) {
        guard rows.indices.contains(selected) else { return }
        let row = rows[selected]
        hide()
        let kind: String
        switch row.kind {
        case .link: kind = "link"
        case .domain: kind = "domain"
        case .search: kind = "search"
        }
        switch row.target {
        case .profile(let resolved):
            perform(row.url, resolved.profile, beside, kind)
        case .app(let bundleID, let name):
            performApp(row.url, bundleID, name, beside, kind)
        }
    }

    // MARK: - The ⌘K card

    /// ⌘K opens the card on the selected row; a second ⌘K (or esc) closes it.
    /// The state machine decides what is on offer and what each key does —
    /// this end translates keystrokes, draws what it returns, and performs
    /// the writes it asks for.
    private func handleKeyEquivalent(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .option, .control]) == .command,
              event.charactersIgnoringModifiers?.lowercased() == "k" else { return false }
        menu.toggle(on: menuRow(), in: context)
        renderMenu()
        return true
    }

    /// Every key while the card is open — the field never sees them, so the
    /// query underneath stays frozen. Runs before AppKit's dispatch, which is
    /// also what lets ⌘K toggle the card closed.
    private func handleMenuKey(_ event: NSEvent) -> Bool {
        guard menu.isOpen else { return false }
        let mods = event.modifierFlags.intersection([.command, .option, .control])
        if mods == .command {
            if event.charactersIgnoringModifiers?.lowercased() == "k" { closeMenu() }
            return true
        }
        guard mods.isEmpty, let key = Self.menuKey(for: event) else { return true }
        perform(menu.handle(key, in: context))
        return true
    }

    /// AppKit keystroke → the card's own alphabet. Arrow keys land here as
    /// nil and are swallowed: the card has no selection to move.
    private static func menuKey(for event: NSEvent) -> WebMenu.Key? {
        switch event.keyCode {
        case 53: return .escape
        case 36, 76: return .enter
        case 48: return .tab
        case 51: return .delete
        default:
            guard let typed = event.charactersIgnoringModifiers?.lowercased(),
                  let character = typed.first, typed.count == 1 else { return nil }
            return .character(character)
        }
    }

    /// The row the card acts on, in the state machine's terms.
    private func menuRow() -> WebMenu.Row? {
        guard rows.indices.contains(selected) else { return nil }
        let row = rows[selected]
        return WebMenu.Row(kind: row.kind.menuKind, raw: row.raw, name: row.name,
                           pinnedProfileKey: row.pinnedProfileKey)
    }

    /// Do what the card asked for. A write that fails puts its reason back on
    /// the card; one that lands closes it, and the bar redraws — the new row,
    /// or the missing one, is the receipt.
    private func perform(_ effect: WebMenu.Effect) {
        let failure: String?
        switch effect {
        case .nothing:
            renderMenu()
            return
        case .dismissed:
            closeMenu()
            return
        case .addLink(let name, let url, let profileKey):
            failure = addLink(name, url, profileKey)
        case .removeLink(let name):
            failure = removeLink(name)
        case .addRoute(let pattern, let profileKey):
            failure = addRoute(pattern, profileKey)
        case .removeRoute(let pattern):
            failure = removeRoute(pattern)
        case .openOnce(let place):
            // The row you were on stays the row you are on.
            keepSelection = selected
            switch place {
            case .profile(let profile):
                destination = .profile(ProfileResolution(profile: profile, source: .chosen))
            case .lastUsed(let browser):
                let last = recentProfile(browser)
                    ?? config.browserProfiles.values.filter { $0.browser == browser }
                        .min { $0.display.lowercased() < $1.display.lowercased() }
                destination = last.map { .profile(ProfileResolution(profile: $0, source: .chosen)) }
            case .app(let bundleID, let name):
                destination = .app(bundleID: bundleID, name: name)
            }
            failure = nil
        }
        if let failure {
            menu.failed(failure)
            renderMenu()
        } else {
            closeMenu()
            requery()
        }
    }

    private func closeMenu() {
        menu.close()
        profileCard.hide()
        card.hide()
    }

    // MARK: - Card rendering

    private func renderMenu() {
        let rendering = menu.rendering(in: context)
        let anchor = OptionsCard.Anchor.row(selectedRowScreenFrame(), panel: SoftShadow.inset(panel.frame))

        if let options = rendering.options {
            card.present(.items(OptionsCard.Menu(
                items: options.items.map(Self.item),
                error: options.error,
                note: options.note
            )), anchor: anchor)
        } else if let compose = rendering.compose {
            card.present(.typing(OptionsCard.Typing(
                header: compose.header,
                body: .text(compose.text, placeholder: compose.placeholder),
                verdict: compose.verdict,
                problem: compose.problem,
                control: compose.control.map(Self.item),
                detail: compose.detail,
                footer: compose.footer
            )), anchor: anchor)
        } else {
            card.hide()
        }

        if let profiles = rendering.profiles {
            profileCard.present(.items(OptionsCard.Menu(
                header: profiles.header,
                items: profiles.items.map(Self.item),
                footer: profiles.footer
            )), anchor: .card(card.frame, panel: SoftShadow.inset(panel.frame)))
        } else {
            profileCard.hide()
        }
    }

    /// The card's own vocabulary of roles, given symbols here — the state
    /// machine names what a row *is*, and only this end knows what that looks
    /// like.
    private static func item(_ item: WebMenu.Item) -> OptionsCard.Item {
        let symbol: Glyph
        switch item.role {
        case .openIn: symbol = .open
        case .addLink: symbol = .addLink
        case .route: symbol = .route
        case .removeLink, .removeRoute: symbol = .remove
        case .profile(let pinned):
            symbol = pinned ? .profilePinned : .profileUnpinned
        case .choice(let selected):
            symbol = selected ? .chosen : .notChosen
        }
        return OptionsCard.Item(keycap: item.key, title: item.title, symbol: symbol,
                                isDestructive: item.role.isDestructive, detail: item.detail)
    }

    private func selectedRowScreenFrame() -> NSRect {
        guard rowViews.indices.contains(selected), !rowViews[selected].isHidden else {
            return SoftShadow.inset(panel.frame)
        }
        let view = rowViews[selected]
        return panel.convertToScreen(view.convert(view.bounds, to: nil))
    }
    func windowDidResignKey(_ notification: Notification) {
        hide()
    }
}

/// One reusable web-bar row: destination, profile chip, ⏎. A row of the row
/// contract (`ListRow`): the title ends at the chip when the chip is shown,
/// and at ⏎'s place when it is not, so a long address is never cut short
/// beside empty air.
private final class WebRowView: ListRow {
    private let chipLabel = NSTextField(labelWithString: "")
    private let chip = FlatChip()
    private var kind: WebBarController.WebRow.Kind?
    private var selectedState = false
    /// ⏎ on the chosen row, lit: the key that opens it.
    private let enter = Key("⏎")

    init(height: CGFloat) {
        super.init(height: height)
        enter.lit = true
        enter.isHidden = true

        chipLabel.setRole(.key)
        chipLabel.translatesAutoresizingMaskIntoConstraints = false
        chip.wantsLayer = true
        chip.layer?.cornerRadius = BarTheme.controlRadius
        chip.translatesAutoresizingMaskIntoConstraints = false
        chip.addSubview(chipLabel)
        NSLayoutConstraint.activate([
            chipLabel.leadingAnchor.constraint(equalTo: chip.leadingAnchor, constant: Grid.half),
            chipLabel.trailingAnchor.constraint(equalTo: chip.trailingAnchor, constant: -Grid.half),
            chipLabel.topAnchor.constraint(equalTo: chip.topAnchor, constant: Grid.hair),
            chipLabel.bottomAnchor.constraint(equalTo: chip.bottomAnchor, constant: -Grid.hair),
        ])
        setTrailing([chip, enter])
        restyle()
    }

    /// Colours baked into a layer or an attributed title do not follow the
    /// Mac from light to dark; the row restyles when it does.
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        restyle()
    }

    required init?(coder: NSCoder) { nil }

    /// The row's profile shows only when it is an exception: a pin or a
    /// rule sends it somewhere other than the inferred profile the field
    /// names. Being there is what says it was chosen.
    func configure(_ row: WebBarController.WebRow, showsProfile: Bool) {
        // No symbol for the row's kind: its words already say it, a name
        // and its address, a bare address, or Search "…".
        kind = row.kind
        if title.stringValue != row.title {
            // A saved link reads as its name, then its address a step back
            // in tone. The tone is the separator, so no dot sits between.
            // An attributed title brings its own paragraph style, so the
            // field's tail truncation is said again here or a long address
            // is clipped with no ellipsis.
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byTruncatingTail
            var attributes = BarTheme.attributes(.title, color: BarTheme.ink)
            attributes[.paragraphStyle] = paragraph
            let text = NSMutableAttributedString(string: row.title, attributes: attributes)
            if row.kind == .link, let name = row.name, row.title.hasPrefix(name) {
                let rest = NSRange(location: (name as NSString).length,
                                   length: (row.title as NSString).length - (name as NSString).length)
                text.addAttribute(.foregroundColor, value: BarTheme.secondaryColor, range: rest)
            }
            title.attributedStringValue = text
            title.followLook()
        }
        if chipLabel.stringValue != row.target.label { chipLabel.stringValue = row.target.label }
        chip.isHidden = !showsProfile
        refreshTrailing()
    }

    /// Whether the row names its own profile, for the tests.
    var showsProfile: Bool { !chip.isHidden }

    func setSelected(_ selected: Bool) {
        guard selected != selectedState else { return }
        selectedState = selected
        restyle()
    }

    /// Chosen, the row is the slab and ⏎ lights on it. The profile is a
    /// fact about where the link goes, not a key, so it stays a quiet
    /// label whether chosen or not.
    private func restyle() {
        choose(selectedState)
        chipLabel.textColor = BarTheme.secondaryColor
        enter.isHidden = !selectedState
        refreshTrailing()
    }
}

#if DEBUG
/// Visual harness: the real bar, with a query already typed. In this file
/// because `field` and `requery` are private to it, and the harness must use
/// the real input path rather than a second one that can drift.
extension WebBarController {
    static func preview(query: String, config: Config) -> WebBarController {
        let bar = WebBarController()
        bar.config = config
        return preview(bar: bar, query: query)
    }

    /// Which rows wear the pin, top to bottom, for the tests.
    /// Which rows name their own profile, for the tests.
    var shownExceptions: [Bool] { rowViews.prefix(rows.count).map(\.showsProfile) }
    /// The profile the field names, for the tests.
    var shownInferred: String { inferredChip.isHidden ? "" : inferredLabel.stringValue }
    /// What decided each row's profile, for the tests.
    var shownSources: [String] {
        rows.map { row in
            if case .app = row.target { return "app" }
            return row.resolution.source.label
        }
    }

    /// Keys fed to the ⌘K card, for photographs: `⌘K`, `⏎`, `⌫`, `esc`, or
    /// a single character, separated by spaces.
    func pressForPreview(_ keys: String) {
        for token in keys.split(separator: " ").map(String.init) {
            switch token {
            case "⌘K":
                menu.toggle(on: menuRow(), in: context)
                renderMenu()
            case "⏎": perform(menu.handle(.enter, in: context))
            case "⌫": perform(menu.handle(.delete, in: context))
            case "esc": perform(menu.handle(.escape, in: context))
            default:
                guard let character = token.first, token.count == 1 else { continue }
                perform(menu.handle(.character(character), in: context))
            }
        }
    }

    /// The same, over a bar the caller has already configured.
    static func preview(bar: WebBarController, query: String) -> WebBarController {
        bar.show()
        bar.field.stringValue = query
        // Setting the value selects it, and a highlighted query reads as
        // something the user is about to replace rather than something typed.
        bar.field.currentEditor()?.selectedRange = NSRange(location: query.count, length: 0)
        bar.requery()
        return bar
    }
}
#endif
