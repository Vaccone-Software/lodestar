import AppKit
import LodestarCore
import LodestarWindows

package final class OptionsCard {
    package struct Item {
        let keycap: String
        let title: String
        let symbol: Glyph
        var isDestructive = false
        var detail: String?

        package init(keycap: String, title: String, symbol: Glyph, isDestructive: Bool = false, detail: String? = nil) {
            self.keycap = keycap
            self.title = title
            self.symbol = symbol
            self.isDestructive = isDestructive
            self.detail = detail
        }
    }

    package struct Menu {
        var header: String?
        package var items: [Item] = []
        var error: String?
        var note: String?
        var footer: String?

        package init(header: String? = nil, items: [Item] = [], error: String? = nil, note: String? = nil, footer: String? = nil) {
            self.header = header
            self.items = items
            self.error = error
            self.note = note
            self.footer = footer
        }
    }

    package struct Typing {
        package enum Body {
            case keys([String])
            case text(String, placeholder: String)
        }

        let header: String
        let body: Body
        let verdict: String
        var problem = false
        var commits = true
        var control: Item?
        var detail: String?
        let footer: String

        package init(header: String, body: Body, verdict: String, problem: Bool = false, commits: Bool = true, control: Item? = nil,
                     detail: String? = nil, footer: String)
        {
            self.header = header
            self.body = body
            self.verdict = verdict
            self.problem = problem
            self.commits = commits
            self.control = control
            self.detail = detail
            self.footer = footer
        }
    }

    package enum Content {
        case items(Menu)
        case typing(Typing)
    }

    package enum Anchor {
        case row(NSRect, panel: NSRect)
        case card(NSRect, panel: NSRect)
    }

    private let panel = Ceramic.makePanel(level: .modalPanel)
    private let root = NSView()
    private var content: NSView?

    package init() {
        SoftShadow.host(root, in: panel, cornerRadius: BarTheme.surfaceRadius, takesPointer: false)
        Ceramic.installPane(in: root, cornerRadius: BarTheme.surfaceRadius)
    }

    package var frame: NSRect {
        panel.paneFrame
    }

    var surface: NSView {
        root
    }

    var isVisible: Bool {
        panel.isVisible
    }

    package func present(_ content: Content, anchor: Anchor) {
        build(content)
        root.layoutSubtreeIfNeeded()
        var size = root.fittingSize
        panel.setPaneFrame(Self.place(size, anchor: anchor), display: true)
        panel.orderFrontRegardless()
    }

    package func hide() {
        panel.orderOut(nil)
    }

    private static func place(_ size: NSSize, anchor: Anchor) -> NSRect {
        let visible = ActivePolicy.presentationFrame
        var x: CGFloat
        let topY: CGFloat
        switch anchor {
        case let .row(row, panelFrame):
            x = panelFrame.maxX + Grid.part
            if x + size.width > visible.maxX - Grid.close {
                x = panelFrame.minX - size.width - Grid.part
            }
            topY = row.maxY
        case let .card(card, panelFrame):
            let rightward = card.midX >= panelFrame.midX
            x = rightward ? card.maxX + Grid.part : card.minX - size.width - Grid.part
            if rightward, x + size.width > visible.maxX - Grid.close {
                x = card.minX - size.width - Grid.part
            } else if !rightward, x < visible.minX + Grid.close {
                x = card.maxX + Grid.part
            }
            topY = card.maxY
        }
        let y = max(visible.minY + Grid.close, min(topY - size.height,
                                                   visible.maxY - size.height - Grid.close))
        return NSRect(x: x, y: y, width: size.width, height: size.height)
    }

    private func build(_ content: Content) {
        self.content?.removeFromSuperview()

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = Grid.close
        stack.translatesAutoresizingMaskIntoConstraints = false

        func addWords(_ view: NSView) {
            let holder = NSStackView(views: [view])
            holder.orientation = .horizontal
            holder.edgeInsets = NSEdgeInsets(top: 0, left: Grid.part, bottom: 0, right: Grid.part)
            holder.translatesAutoresizingMaskIntoConstraints = false
            stack.addArrangedSubview(holder)
        }
        func addLines(_ items: [Item]) {
            guard !items.isEmpty else { return }
            let lines = NSStackView()
            lines.orientation = .vertical
            lines.alignment = .leading
            lines.spacing = 0
            lines.translatesAutoresizingMaskIntoConstraints = false
            for item in items {
                let line = actionRow(item)
                lines.addArrangedSubview(line)
                line.widthAnchor.constraint(equalTo: lines.widthAnchor).isActive = true
            }
            stack.addArrangedSubview(lines)
            lines.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }

        switch content {
        case let .items(menu):
            if let header = menu.header {
                addWords(label(header, role: .meta, color: BarTheme.secondaryColor))
            }
            addLines(menu.items)
            if let error = menu.error {
                addWords(label("✕ \(error)", role: .meta, color: BarTheme.ink))
            }
            if let note = menu.note {
                let noteLabel = label(note, role: .meta, color: BarTheme.secondaryColor)
                noteLabel.lineBreakMode = .byTruncatingTail
                noteLabel.widthAnchor.constraint(lessThanOrEqualToConstant: BarTheme.measure).isActive = true
                addWords(noteLabel)
            }
            if let footer = menu.footer {
                addWords(Self.footerLine(footer))
            }

        case let .typing(typing):
            addWords(label(typing.header, role: .meta, color: BarTheme.secondaryColor))
            let bodyRow = NSStackView()
            bodyRow.orientation = .horizontal
            bodyRow.alignment = .centerY
            bodyRow.spacing = Grid.tight
            switch typing.body {
            case let .keys(letters):
                if letters.isEmpty {
                    bodyRow.addArrangedSubview(label("Press a letter", role: .title,
                                                     color: BarTheme.secondaryColor))
                } else {
                    bodyRow.addArrangedSubview(keycap("lode", quiet: true))
                    for letter in letters {
                        bodyRow.addArrangedSubview(keycap(letter))
                    }
                }
            case let .text(text, placeholder):
                bodyRow.addArrangedSubview(label(text.isEmpty ? placeholder : text,
                                                 role: .title,
                                                 color: text.isEmpty ? BarTheme.secondaryColor : BarTheme.ink))
            }
            if case let .keys(letters) = typing.body, !letters.isEmpty {
                addWords(LegendRow(bodyRow))
            } else {
                addWords(bodyRow)
            }
            if typing.verdict.contains("[") {
                addWords(Keycaps.sentence((typing.commits ? "[⏎] " : "") + typing.verdict))
            } else {
                let mark = typing.problem ? "✕ " : typing.commits ? "↵ " : ""
                let verdictLabel = label(mark + typing.verdict, role: .meta,
                                         color: typing.problem ? BarTheme.ink : BarTheme.secondaryColor)
                verdictLabel.lineBreakMode = .byTruncatingTail
                verdictLabel.widthAnchor.constraint(lessThanOrEqualToConstant: BarTheme.measure).isActive = true
                addWords(verdictLabel)
            }
            if let control = typing.control {
                addLines([control])
            }
            if let detail = typing.detail {
                let detailLabel = label(detail, role: .meta,
                                        color: BarTheme.secondaryColor)
                detailLabel.lineBreakMode = .byTruncatingTail
                detailLabel.widthAnchor.constraint(lessThanOrEqualToConstant: BarTheme.measure).isActive = true
                addWords(detailLabel)
            }
            addWords(Self.footerLine(typing.footer))
        }

        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: BarTheme.lineInset),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -BarTheme.lineInset),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: BarTheme.lineInset),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -BarTheme.lineInset),
            stack.widthAnchor.constraint(lessThanOrEqualToConstant: BarTheme.measure),
        ])
        self.content = stack
    }

    private func actionRow(_ item: Item) -> NSView {
        let line = ListLine(frame: .zero)
        line.translatesAutoresizingMaskIntoConstraints = false
        line.heightAnchor.constraint(equalToConstant: BarTheme.lineHeight).isActive = true
        line.setLead(ListLine.symbol(item.symbol))
        line.label.stringValue = item.title
        var trailing: [NSView] = []
        if let detail = item.detail {
            trailing.append(keycap(detail, quiet: true))
        }
        trailing.append(keycap(item.keycap))
        line.setTrailing(trailing)
        return line
    }

    private func keycap(_ text: String, quiet: Bool = false) -> Key {
        Key(text, state: quiet ? .quiet : .resting)
    }

    static func footerLine(_ text: String) -> NSView {
        let gestures = text.components(separatedBy: "    ").compactMap { part -> Keycaps.Gesture? in
            let words = part.trimmingCharacters(in: .whitespaces).split(separator: " ", maxSplits: 1)
            guard let key = words.first else { return nil }
            return Keycaps.Gesture([String(key)], words.count > 1 ? String(words[1]) : "")
        }
        return Keycaps.line(gestures)
    }

    private func label(_ text: String, role: BarTheme.Role, color: NSColor) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.setRole(role)
        field.textColor = color
        return field
    }
}

#if DEBUG
    package extension OptionsCard {
        static func preview(_ which: Int) -> [OptionsCard] {
            let card = OptionsCard()
            let panel = NSRect(x: 300, y: 300, width: 640, height: 420)
            let row = NSRect(x: 300, y: 620, width: 640, height: 48)
            let anchor = Anchor.row(row, panel: panel)
            switch which {
            case 1:
                card.present(.items(Menu(items: [Item(keycap: "d", title: "Remove link",
                                                      symbol: .remove, isDestructive: true)])),
                anchor: anchor)
            case 2:
                card.present(.items(Menu(items: [Item(keycap: "a", title: "Add link",
                                                      symbol: .add)])), anchor: anchor)
            case 4:
                card.present(.typing(Typing(header: "A letter for Microsoft Outlook",
                                            body: .keys(["e", "o"]),
                                            verdict: "[lode][e][o] opens Microsoft Outlook",
                                            footer: "⌫ back up    esc back")), anchor: anchor)
            case 5:
                card.present(.typing(Typing(header: "Add a link",
                                            body: .text("yt", placeholder: "type a name"),
                                            verdict: "[lode][⏎] yt opens https://youtube.com",
                                            control: Item(keycap: "⇥", title: "Profile",
                                                          symbol: .profileUnpinned,
                                                          detail: "Inherit"),
                                            detail: "opens in Google · route · youtube",
                                            footer: "⌫ back up    esc back")),
                             anchor: anchor)
                let profiles = OptionsCard()
                profiles.present(.items(Menu(
                    header: "Opens in",
                    items: [
                        Item(keycap: "0", title: "Inherit", symbol: .chosen,
                             detail: "Google · route"),
                        Item(keycap: "1", title: "google", symbol: .notChosen, detail: "Brave"),
                        Item(keycap: "2", title: "work", symbol: .notChosen, detail: "Chrome"),
                    ],
                    footer: "⇥ back    esc cancel",
                )), anchor: .card(card.frame, panel: panel))
                return [card, profiles]
            case 6:
                card.present(.items(Menu(
                    items: [Item(keycap: "r", title: "Route this search",
                                 symbol: .route)],
                    note: "routes match what you type, so there is nothing to name",
                )), anchor: anchor)
                let route = OptionsCard()
                route.present(.typing(Typing(header: "Route by pattern",
                                             body: .text("acme", placeholder: "type a pattern"),
                                             verdict: "anything matching acme opens in work",
                                             control: Item(keycap: "⇥", title: "Profile",
                                                           symbol: .profilePinned,
                                                           detail: "work"),
                                             detail: "Work · Chrome",
                                             footer: "⌫ back up    esc back")),
                              anchor: .card(card.frame, panel: panel))
                return [card, route]
            default:
                card.present(.items(Menu(items: [
                    Item(keycap: "1", title: "Remove link", symbol: .remove,
                         isDestructive: true),
                    Item(keycap: "2", title: "Remove route", symbol: .remove,
                         isDestructive: true),
                ])), anchor: anchor)
            }
            return [card]
        }
    }
#endif
