import AppKit
import LodestarConfig
import LodestarCore
import LodestarEngine
import LodestarWindows

final class WebBarController: NSObject, NSTextFieldDelegate, NSWindowDelegate {
    struct WebRow {
        enum Kind {
            case link, domain, search

            var menuKind: WebMenu.RowKind {
                switch self {
                case .link: .link
                case .domain: .domain
                case .search: .search
                }
            }
        }

        let kind: Kind
        let title: String
        let url: String
        let raw: String
        var name: String?
        var pinnedProfileKey: String?
        let resolution: ProfileResolution
        var profile: BrowserProfile {
            resolution.profile
        }

        let target: WebDestination
    }

    private let panel: KeyablePanel
    private let root = NSView()
    private let field = InputField()
    private let globe = GlyphView(.web, size: BarTheme.inputGlyph, description: "links and the web")
    private let well = WellView(cornerRadius: BarTheme.paneRowRadius)
    private let rowsStack = NSStackView()

    var config = Config()
    var mostRecentProfile: () -> BrowserProfile? = { nil }
    var recentProfile: (Browser) -> BrowserProfile? = { _ in nil }
    var performApp: (_ url: String, _ bundleID: String, _ name: String, _ beside: Bool,
                     _ row: String) -> Void = { _, _, _, _, _ in }
    var browsers: () -> (installed: [InstalledBrowser], unreadable: Set<Browser>, keys: [String: Character]) = {
        ([], [], [:])
    }

    var refreshBrowsers: () -> Void = {}
    private var destination: WebDestination?
    private var keepSelection: Int?
    var perform: (_ url: String, _ profile: BrowserProfile, _ beside: Bool,
                  _ row: String) -> Void = { _, _, _, _ in }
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

    private var context: WebContext {
        var context = WebContext(config: config, mostRecent: mostRecentProfile())
        let found = browsers()
        context.installed = found.installed
        context.unreadable = found.unreadable
        context.browserKeys = found.keys
        return context
    }

    private func resolveProfile(pinned: String?, routedOn text: String, in ctx: WebContext) -> ProfileResolution {
        if case let .profile(chosen)? = destination {
            return chosen
        }
        return ctx.resolve(pinned: pinned, routedOn: text)
    }

    private func resolveTarget(pinned: String?, routedOn text: String, in ctx: WebContext) -> WebDestination {
        if let destination {
            return destination
        }
        return ctx.destination(pinned: pinned, routedOn: text)
    }

    private func requery() {
        let query = field.stringValue.trimmingCharacters(in: .whitespaces)
        let ctx = context
        var built: [WebRow] = []

        let links = query.isEmpty
            ? config.webLinks
            : Fuzzy.rank(query: query, candidates: config.webLinks, key: { "\($0.name) \($0.url)" })
        for link in links.prefix(5) {
            let routeText = "\(link.name) \(link.url)"
            built.append(WebRow(
                kind: .link,
                title: "\(link.name)\u{2002}\(link.url)",
                url: WebRouting.normalize(link.url),
                raw: link.url,
                name: link.name,
                pinnedProfileKey: link.profileKey,
                resolution: resolveProfile(pinned: link.profileKey, routedOn: routeText, in: ctx),
                target: resolveTarget(pinned: link.profileKey, routedOn: routeText, in: ctx),
            ))
        }
        if WebRouting.isDomainLike(query) {
            built.append(WebRow(
                kind: .domain,
                title: query,
                url: WebRouting.normalize(query),
                raw: query,
                resolution: resolveProfile(pinned: nil, routedOn: query, in: ctx),
                target: resolveTarget(pinned: nil, routedOn: query, in: ctx),
            ))
        }
        if !query.isEmpty {
            built.append(WebRow(
                kind: .search,
                title: "Search “\(query)”",
                url: WebRouting.searchURL(template: config.webSearchURL, query: query),
                raw: query,
                resolution: resolveProfile(pinned: nil, routedOn: query, in: ctx),
                target: resolveTarget(pinned: nil, routedOn: query, in: ctx),
            ))
        }

        rows = built
        selected = keepSelection.flatMap { built.indices.contains($0) ? $0 : nil } ?? 0
        keepSelection = nil
        let fallback = resolveTarget(pinned: nil, routedOn: "", in: ctx)
        inferred = fallback
        if let destination {
            switch destination {
            case let .profile(chosen):
                inferredLabel.stringValue = "\(chosen.profile.display) · \(chosen.profile.browser.label)"
            case let .app(_, name):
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
            let shape = rows.map { "\($0.kind)@\($0.profile.display)·\($0.resolution.source.label)" }.joined(separator: " | ")
            Log.info("webbar: \(query.count) chars -> \(shape)")
        }
        renderRows()
        reposition()
    }

    private var rowViews: [WebRowView] = []
    private let inferredChip = FlatChip()
    private let inferredLabel = NSTextField(labelWithString: "")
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

    private func barFrame() -> NSRect {
        let count = CGFloat(rows.count)
        let rowsArea = BarTheme.rowsArea(count: rows.count)
        let height = BarTheme.fieldArea + rowsArea + keys.height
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

    private static func sameTarget(_ row: WebDestination, _ field: WebDestination?) -> Bool {
        switch (row, field) {
        case let (.profile(a), .profile(b)?): a.profile == b.profile
        case let (.app(a, _), .app(b, _)?): a == b
        default: false
        }
    }

    private func moveSelection(_ delta: Int) {
        guard !rows.isEmpty else { return }
        let previous = selected
        selected = (selected + delta + rows.count) % rows.count
        guard selected != previous else { return }
        if rowViews.indices.contains(previous) {
            rowViews[previous].setSelected(false)
        }
        if rowViews.indices.contains(selected) {
            rowViews[selected].setSelected(true)
        }
    }

    private func pick(beside: Bool) {
        guard rows.indices.contains(selected) else { return }
        let row = rows[selected]
        hide()
        let kind = switch row.kind {
        case .link: "link"
        case .domain: "domain"
        case .search: "search"
        }
        switch row.target {
        case let .profile(resolved):
            perform(row.url, resolved.profile, beside, kind)
        case let .app(bundleID, name):
            performApp(row.url, bundleID, name, beside, kind)
        }
    }

    /// AppKit routes ⌘-chords to performKeyEquivalent before sendEvent, so ⌘K must close the card here too.
    private func handleKeyEquivalent(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .option, .control]) == .command,
              event.charactersIgnoringModifiers?.lowercased() == "k" else { return false }
        menu.toggle(on: menuRow(), in: context)
        renderMenu()
        return true
    }

    private func handleMenuKey(_ event: NSEvent) -> Bool {
        guard menu.isOpen else { return false }
        let mods = event.modifierFlags.intersection([.command, .option, .control])
        if mods == .command {
            if event.charactersIgnoringModifiers?.lowercased() == "k" {
                closeMenu()
            }
            return true
        }
        guard mods.isEmpty, let key = Self.menuKey(for: event) else { return true }
        perform(menu.handle(key, in: context))
        return true
    }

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

    private func menuRow() -> WebMenu.Row? {
        guard rows.indices.contains(selected) else { return nil }
        let row = rows[selected]
        return WebMenu.Row(kind: row.kind.menuKind, raw: row.raw, name: row.name,
                           pinnedProfileKey: row.pinnedProfileKey)
    }

    private func perform(_ effect: WebMenu.Effect) {
        let failure: String?
        switch effect {
        case .nothing:
            renderMenu()
            return
        case .dismissed:
            closeMenu()
            return
        case let .addLink(name, url, profileKey):
            failure = addLink(name, url, profileKey)
        case let .removeLink(name):
            failure = removeLink(name)
        case let .addRoute(pattern, profileKey):
            failure = addRoute(pattern, profileKey)
        case let .removeRoute(pattern):
            failure = removeRoute(pattern)
        case let .openOnce(place):
            keepSelection = selected
            switch place {
            case let .profile(profile):
                destination = .profile(ProfileResolution(profile: profile, source: .chosen))
            case let .lastUsed(browser):
                let last = recentProfile(browser)
                    ?? config.browserProfiles.values.filter { $0.browser == browser }
                    .min { $0.display.lowercased() < $1.display.lowercased() }
                destination = last.map { .profile(ProfileResolution(profile: $0, source: .chosen)) }
            case let .app(bundleID, name):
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

    private func renderMenu() {
        let rendering = menu.rendering(in: context)
        let anchor = OptionsCard.Anchor.row(selectedRowScreenFrame(), panel: SoftShadow.inset(panel.frame))

        if let options = rendering.options {
            card.present(.items(OptionsCard.Menu(
                items: options.items.map(Self.item),
                error: options.error,
                note: options.note,
            )), anchor: anchor)
        } else if let compose = rendering.compose {
            card.present(.typing(OptionsCard.Typing(
                header: compose.header,
                body: .text(compose.text, placeholder: compose.placeholder),
                verdict: compose.verdict,
                problem: compose.problem,
                control: compose.control.map(Self.item),
                detail: compose.detail,
                footer: compose.footer,
            )), anchor: anchor)
        } else {
            card.hide()
        }

        if let profiles = rendering.profiles {
            profileCard.present(.items(OptionsCard.Menu(
                header: profiles.header,
                items: profiles.items.map(Self.item),
                footer: profiles.footer,
            )), anchor: .card(card.frame, panel: SoftShadow.inset(panel.frame)))
        } else {
            profileCard.hide()
        }
    }

    private static func item(_ item: WebMenu.Item) -> OptionsCard.Item {
        let symbol: Glyph = switch item.role {
        case .openIn: .open
        case .addLink: .addLink
        case .route: .route
        case .removeLink, .removeRoute: .remove
        case let .profile(pinned):
            pinned ? .profilePinned : .profileUnpinned
        case let .choice(selected):
            selected ? .chosen : .notChosen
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

    func windowDidResignKey(_: Notification) {
        hide()
    }
}

private final class WebRowView: ListRow {
    private let chipLabel = NSTextField(labelWithString: "")
    private let chip = FlatChip()
    private var kind: WebBarController.WebRow.Kind?
    private var selectedState = false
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

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        restyle()
    }

    required init?(coder _: NSCoder) {
        nil
    }

    func configure(_ row: WebBarController.WebRow, showsProfile: Bool) {
        kind = row.kind
        if title.stringValue != row.title {
            // An attributed title brings its own paragraph style, so tail truncation must be set again here.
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
        if chipLabel.stringValue != row.target.label {
            chipLabel.stringValue = row.target.label
        }
        chip.isHidden = !showsProfile
        refreshTrailing()
    }

    var showsProfile: Bool {
        !chip.isHidden
    }

    func setSelected(_ selected: Bool) {
        guard selected != selectedState else { return }
        selectedState = selected
        restyle()
    }

    private func restyle() {
        choose(selectedState)
        chipLabel.textColor = BarTheme.secondaryColor
        enter.isHidden = !selectedState
        refreshTrailing()
    }
}

#if DEBUG
    extension WebBarController {
        static func preview(query: String, config: Config) -> WebBarController {
            let bar = WebBarController()
            bar.config = config
            return preview(bar: bar, query: query)
        }

        var shownExceptions: [Bool] {
            rowViews.prefix(rows.count).map(\.showsProfile)
        }

        var shownInferred: String {
            inferredChip.isHidden ? "" : inferredLabel.stringValue
        }

        var shownSources: [String] {
            rows.map { row in
                if case .app = row.target {
                    return "app"
                }
                return row.resolution.source.label
            }
        }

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

        static func preview(bar: WebBarController, query: String) -> WebBarController {
            bar.show()
            bar.field.stringValue = query
            bar.field.currentEditor()?.selectedRange = NSRange(location: query.count, length: 0)
            bar.requery()
            return bar
        }
    }
#endif
