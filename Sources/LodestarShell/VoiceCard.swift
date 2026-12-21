import AppKit
import LodestarRecords
import LodestarWindows

enum GuideRows {
    static func columns(_ rows: [GuideRow]) -> NSView {
        let screenWidth = ActivePolicy.presentationFrame.width
        let maxColumns = max(1, min(4, Int(screenWidth * 0.7 / 330)))
        let perColumnTarget = 6
        let columns = min(maxColumns, max(1, (rows.count + perColumnTarget - 1) / perColumnTarget))
        let perColumn = (rows.count + columns - 1) / columns

        let hasIcons = rows.contains { $0.icon != nil }

        let grid = NSStackView()
        grid.orientation = .horizontal
        grid.alignment = .top
        grid.spacing = Grid.section

        for column in 0 ..< columns {
            let start = column * perColumn
            guard start < rows.count else { break }
            let slice = rows[start ..< min(start + perColumn, rows.count)]
            let columnStack = NSStackView()
            columnStack.orientation = .vertical
            columnStack.alignment = .width
            columnStack.spacing = 0
            for row in slice {
                columnStack.addArrangedSubview(GuideRows.row(row, reserveIcon: hasIcons))
            }
            grid.addArrangedSubview(columnStack)
        }
        return grid
    }

    static func row(_ guideRow: GuideRow, reserveIcon: Bool) -> NSView {
        let line = ListLine(padding: 0)
        line.translatesAutoresizingMaskIntoConstraints = false
        line.heightAnchor.constraint(equalToConstant: BarTheme.lineHeight).isActive = true
        line.label.stringValue = guideRow.label
        line.label.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        if reserveIcon {
            let view = NSImageView(image: guideRow.icon ?? NSImage())
            view.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                view.widthAnchor.constraint(equalToConstant: BarTheme.symbolSize),
                view.heightAnchor.constraint(equalToConstant: BarTheme.symbolSize),
            ])
            line.setLead(view)
        }
        let strokes = KeyStrokes(groups: guideRow.groups, double: guideRow.double, lit: guideRow.lit)
        line.setTrailing([strokes])
        guard let action = guideRow.action else { return line }
        return Keycaps.CapGroup(row: line, strokes: strokes, action: action)
    }
}

package enum VoiceCard {
    package static func build(sentence: String, keymap: Coach.Keymap? = nil, detail: String?,
                              rows: [GuideRow], mark: LitMark? = nil) -> NSStackView
    {
        let words = words(sentence: sentence, keymap: keymap, detail: detail, rows: rows)
        guard let mark else { return words }
        let card = NSStackView(views: [mark, words])
        card.orientation = .horizontal
        card.alignment = .centerY
        card.spacing = markGap
        card.translatesAutoresizingMaskIntoConstraints = false
        return card
    }

    static let markGap = Grid.group

    private static func words(sentence: String, keymap: Coach.Keymap?, detail: String?,
                              rows: [GuideRow]) -> NSStackView
    {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = Grid.part
        stack.translatesAutoresizingMaskIntoConstraints = false

        var width = min(BarTheme.measure, BarTheme.width(of: sentence, in: .voice))
        if let detail {
            width = min(BarTheme.measure, max(width, BarTheme.width(of: detail, in: .meta)))
        }
        if !rows.isEmpty {
            width = BarTheme.measure
        }

        let voice = NSTextField(wrappingLabelWithString: sentence)
        voice.setRole(.voice)
        voice.textColor = BarTheme.ink
        voice.preferredMaxLayoutWidth = width
        voice.translatesAutoresizingMaskIntoConstraints = false
        voice.widthAnchor.constraint(equalToConstant: width).isActive = true
        stack.addArrangedSubview(voice)

        if let keymap {
            let line = NSStackView()
            line.orientation = .horizontal
            line.alignment = .centerY
            line.spacing = Grid.tight
            line.addArrangedSubview(Keycaps.strokes(keymap.keys))
            let arrow = KeyWords("→")
            line.addArrangedSubview(arrow)
            line.addArrangedSubview(KeyWords(keymap.target, role: .body, color: BarTheme.ink))
            line.setCustomSpacing(Grid.close, after: line.arrangedSubviews[0])
            line.setCustomSpacing(Grid.close, after: arrow)
            stack.addArrangedSubview(LegendRow(line))
        }

        if let detail {
            let facts = NSTextField(wrappingLabelWithString: detail)
            facts.setRole(.meta)
            facts.textColor = BarTheme.secondaryColor
            facts.preferredMaxLayoutWidth = width
            facts.translatesAutoresizingMaskIntoConstraints = false
            facts.widthAnchor.constraint(equalToConstant: width).isActive = true
            stack.addArrangedSubview(facts)
        }

        if !rows.isEmpty {
            let columns = GuideRows.columns(rows)
            if let last = stack.arrangedSubviews.last {
                stack.setCustomSpacing(Grid.section, after: last)
            }
            stack.addArrangedSubview(columns)
            columns.widthAnchor.constraint(equalToConstant: width).isActive = true
        }

        return stack
    }
}
