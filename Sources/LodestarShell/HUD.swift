import AppKit
import LodestarCore
import LodestarRecords
import LodestarWindows

package struct GuideRow {
    let groups: [[String]]
    var double = false
    let label: String
    package let icon: NSImage?
    let action: (() -> Void)?
    let dimmed: Bool

    var keys: [String] {
        groups.flatMap(\.self)
    }

    package var key: String {
        groups.map { $0.joined() }.joined(separator: " ")
    }

    package init(key: String, label: String, icon: NSImage? = nil,
                 action: (() -> Void)? = nil, dimmed: Bool = false)
    {
        groups = key.split(separator: " ").map { Keycaps.keystrokes(of: String($0)) }
        self.label = label
        self.icon = icon
        self.action = action
        self.dimmed = dimmed
    }

    var lit = false

    package init(keys: [String], double: Bool = false, label: String, icon: NSImage? = nil,
                 action: (() -> Void)? = nil, lit: Bool = false)
    {
        self.init(groups: [keys], double: double, label: label, icon: icon, action: action, lit: lit)
    }

    package init(groups: [[String]], double: Bool = false, label: String, icon: NSImage? = nil,
                 action: (() -> Void)? = nil, lit: Bool = false)
    {
        self.groups = groups
        self.double = double
        self.label = label
        self.icon = icon
        self.action = action
        self.lit = lit
        dimmed = false
    }
}

package final class HUD {
    package var onTakeover: (() -> Void)?
    package var starNote: StarNote?

    package private(set) var owner: SurfaceOwner = .none
    package private(set) var voiceSentence: String?
    package private(set) var voiceTag: String?
    private(set) var voiceMark: LitMark?
    private(set) var titleSymbol: Glyph?
    private(set) var titleText: String?

    private let panel: NSPanel
    private let gate: PointerGate
    private let root = NSView()
    private var content: NSView?
    package var appIcon: (String) -> NSImage? = { _ in nil }
    private var hideWork: DispatchWorkItem?
    private var showingFlash = false
    private var heldSince: Date?
    static let heldCeiling: TimeInterval = 60
    private(set) var titleWay: String?
    private var cameFromCoach = false
    private let clock: Clock

    #if DEBUG
        var window: NSWindow {
            panel
        }
    #endif

    package init(clock: Clock = .live) {
        self.clock = clock
        panel = Ceramic.makePanel(level: .statusBar, takesKeys: false)
        gate = SoftShadow.host(root, in: panel, cornerRadius: BarTheme.surfaceRadius, takesPointer: false)
        Ceramic.installPane(in: root, cornerRadius: BarTheme.surfaceRadius)
    }

    package func showGuide(mark: Glyph? = nil, keys: [String], rows: [GuideRow], footer: String? = nil,
                           owner: SurfaceOwner = .guide)
    {
        handOver(to: owner)
        hideWork?.cancel()
        hideWork = nil
        showingFlash = false
        build(mark: mark, keys: keys, text: nil, titleIcon: nil, rows: Array(rows.prefix(24)), footer: footer)
        present()
    }

    package func showMap(_ map: StarMap) {
        handOver(to: .guide)
        hideWork?.cancel()
        hideWork = nil
        showingFlash = false
        content?.removeFromSuperview()
        voiceSentence = nil
        titleSymbol = nil
        titleText = KeyLegend.star
        titleWay = nil
        let board = StarMapView(map, widest: ActivePolicy.presentationFrame.width - Grid.margin * 2)
        var gestures = [Keycaps.Gesture(["lode", "?"], "Every key")]
        if map.keep {
            gestures.insert(Keycaps.Gesture(["⇧", "⌘", "v"], "Keep"), at: 0)
        }
        let foot = Keycaps.line(gestures)
        let holder = NSView()
        for view in [board, foot] {
            view.translatesAutoresizingMaskIntoConstraints = false
            holder.addSubview(view)
        }
        holder.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(holder)
        NSLayoutConstraint.activate([
            board.widthAnchor.constraint(equalToConstant: board.frame.width),
            board.heightAnchor.constraint(equalToConstant: board.frame.height),
            board.topAnchor.constraint(equalTo: holder.topAnchor),
            board.leadingAnchor.constraint(equalTo: holder.leadingAnchor),
            board.trailingAnchor.constraint(equalTo: holder.trailingAnchor),
            foot.topAnchor.constraint(equalTo: board.bottomAnchor),
            foot.centerXAnchor.constraint(equalTo: holder.centerXAnchor),
            foot.bottomAnchor.constraint(equalTo: holder.bottomAnchor, constant: -Grid.group),
            holder.topAnchor.constraint(equalTo: root.topAnchor),
            holder.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            holder.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            holder.trailingAnchor.constraint(equalTo: root.trailingAnchor),
        ])
        content = holder
        present(widest: board.frame.width)
    }

    package func showVoice(sentence: String, keymap: Coach.Keymap? = nil, detail: String?, rows: [GuideRow],
                           owner: SurfaceOwner = .coach, seconds: TimeInterval? = nil, tag: String? = nil,
                           mark: Double? = nil)
    {
        let fresh = !(panel.isVisible && self.owner == owner && voiceSentence == sentence)
        handOver(to: owner)
        voiceTag = tag
        hideWork?.cancel()
        hideWork = nil
        showingFlash = false
        voiceMark = mark.map { LitMark(lit: $0) }
        buildVoice(sentence: sentence, keymap: keymap, detail: detail, rows: rows)
        present()
        starNote?.surfaceShown(panel, fresh: fresh)
        guard let seconds else { return }
        let work = DispatchWorkItem { [weak self] in self?.hide() }
        hideWork = work
        clock.after(seconds, work)
    }

    package func lightMark(_ share: Double) {
        guard let voiceMark, voiceMark.window != nil else { return }
        voiceMark.lit = share
    }

    package func showCoach(_ offer: CoachCard.Offer) {
        let fresh = !(panel.isVisible && owner == .coach && voiceSentence == offer.sentence)
        handOver(to: .coach)
        voiceTag = nil
        hideWork?.cancel()
        hideWork = nil
        showingFlash = false
        content?.removeFromSuperview()
        voiceSentence = offer.sentence
        let card = CoachCard.build(offer)
        root.addSubview(card)
        let inset = CoachCard.inset
        NSLayoutConstraint.activate([
            card.topAnchor.constraint(equalTo: root.topAnchor, constant: inset),
            card.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -inset),
            card.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: inset),
            card.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -inset),
        ])
        content = card
        present()
        starNote?.surfaceShown(panel, fresh: fresh)
    }

    package func flash(_ text: String, icon: NSImage? = nil) {
        let (fact, way) = FlashLine.split(text)
        let held = fact.first == "⚠"
        let spoken = FlashLine.plain(fact) + (way.map { " " + FlashLine.plain($0) } ?? "")
        let seconds = held ? Self.heldCeiling : Readability.flashSeconds(for: spoken)
        handOver(to: .flash)
        showingFlash = true
        let mark = FlashMark.parse(fact)
        build(mark: mark.symbol, keys: [], text: mark.text, way: way, titleIcon: icon, rows: [], footer: nil)
        heldSince = held ? clock.now() : nil
        present()
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.hide() }
        hideWork = work
        clock.after(seconds, work)
    }

    package func keyStruck() {
        guard showingFlash, let since = heldSince, clock.now().timeIntervalSince(since) > 0.6 else { return }
        hide()
    }

    package func hide(_ owner: SurfaceOwner) {
        guard self.owner == owner else { return }
        hide()
    }

    package func hide() {
        heldSince = nil
        handOver(to: .none)
        hideWork?.cancel()
        hideWork = nil
        voiceSentence = nil
        panel.orderOut(nil)
    }

    private func handOver(to next: SurfaceOwner) {
        voiceTag = nil
        let previous = owner
        cameFromCoach = previous == .coach
        owner = next
        if next != previous {
            starNote?.surfaceHidden(panel)
        }
        let offering = next == .coach
        gate.enabled = offering
        panel.isMovable = offering
        panel.isMovableByWindowBackground = offering
        panel.acceptsMouseMovedEvents = offering
        if Surface.displacesCoach(from: previous, to: next) {
            onTakeover?()
        }
    }

    private func buildVoice(sentence: String, keymap: Coach.Keymap?, detail: String?, rows: [GuideRow]) {
        content?.removeFromSuperview()
        voiceSentence = sentence
        let stack = VoiceCard.build(sentence: sentence, keymap: keymap, detail: detail, rows: rows, mark: voiceMark)
        root.addSubview(stack)
        let inset = Grid.section
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: inset),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -inset),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: inset),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -inset),
        ])
        content = stack
    }

    private func build(mark: Glyph?, keys: [String], text: String?, way: String? = nil, titleIcon: NSImage?,
                       rows: [GuideRow], footer: String?)
    {
        content?.removeFromSuperview()
        voiceSentence = nil
        titleSymbol = mark
        titleText = text ?? keys.joined(separator: " ")
        titleWay = way

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = Grid.close
        stack.translatesAutoresizingMaskIntoConstraints = false

        let titleRow = NSStackView()
        titleRow.orientation = .horizontal
        titleRow.alignment = .centerY
        titleRow.spacing = Grid.tight
        var markView: NSView?
        if let mark {
            let view = GlyphView(mark)
            view.contentTintColor = BarTheme.ink
            view.setContentHuggingPriority(.required, for: .horizontal)
            titleRow.addArrangedSubview(view)
            titleRow.setCustomSpacing(Grid.part, after: view)
            markView = view
        }
        if let titleIcon {
            let iconView = NSImageView(image: titleIcon)
            iconView.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                iconView.widthAnchor.constraint(equalToConstant: BarTheme.titleIconSize),
                iconView.heightAnchor.constraint(equalToConstant: BarTheme.titleIconSize),
            ])
            titleRow.addArrangedSubview(iconView)
            titleRow.setCustomSpacing(Grid.close, after: iconView)
        }
        for key in keys {
            titleRow.addArrangedSubview(Keycaps.cap(key))
        }
        if let text {
            let titleLabel = NSTextField(labelWithString: text)
            titleLabel.setRole(.body)
            titleLabel.textColor = BarTheme.ink
            if let way {
                let column = NSStackView(views: [titleLabel, Keycaps.sentence(way)])
                column.orientation = .vertical
                column.alignment = .leading
                column.spacing = Grid.tight
                titleRow.alignment = .top
                titleRow.addArrangedSubview(column)
                if let markView {
                    markView.translatesAutoresizingMaskIntoConstraints = false
                    titleRow.removeArrangedSubview(markView)
                    let holder = NSView()
                    holder.translatesAutoresizingMaskIntoConstraints = false
                    holder.addSubview(markView)
                    titleRow.insertArrangedSubview(holder, at: 0)
                    titleRow.setCustomSpacing(Grid.part, after: holder)
                    NSLayoutConstraint.activate([
                        holder.widthAnchor.constraint(equalTo: markView.widthAnchor),
                        holder.heightAnchor.constraint(equalTo: titleLabel.heightAnchor),
                        markView.centerXAnchor.constraint(equalTo: holder.centerXAnchor),
                        markView.centerYAnchor.constraint(equalTo: holder.centerYAnchor),
                    ])
                }
            } else {
                titleRow.addArrangedSubview(titleLabel)
            }
        }
        let titleView: NSView = !keys.isEmpty && way == nil ? LegendRow(titleRow) : titleRow
        stack.addArrangedSubview(titleView)

        if !rows.isEmpty {
            stack.setCustomSpacing(Grid.section, after: titleView)
            stack.addArrangedSubview(GuideRows.columns(rows))
        }

        if let footer {
            let footerLabel = NSTextField(labelWithString: footer)
            footerLabel.setRole(.meta, tabular: true)
            footerLabel.textColor = BarTheme.secondaryColor
            if let last = stack.arrangedSubviews.last {
                stack.setCustomSpacing(Grid.close, after: last)
            }
            stack.addArrangedSubview(footerLabel)
        }

        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: Grid.group),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -Grid.group),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: Grid.group),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -Grid.group),
        ])
        content = stack
    }

    private func present(widest: CGFloat = ModePill.mostWidth) {
        root.layoutSubtreeIfNeeded()
        var size = root.fittingSize
        size.width = min(size.width.rounded(.up), widest)
        size.height = max(size.height, BarTheme.pillHeight)

        if owner == .coach, cameFromCoach, panel.isVisible {
            Movable.place(panel, size: size) { panel.paneFrame.origin }
        } else {
            let visible = ActivePolicy.presentationFrame
            panel.setPaneFrame(NSRect(origin: NSPoint(x: visible.midX - size.width / 2,
                                                      y: visible.minY + ModePill.rise),
                                      size: size), display: true)
        }
        panel.orderFrontRegardless()
    }
}
