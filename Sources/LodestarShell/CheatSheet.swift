import AppKit
import LodestarWindows

package final class CheatSheet {
    package struct Section {
        let header: String
        let rows: [GuideRow]

        package init(header: String, rows: [GuideRow]) {
            self.header = header
            self.rows = rows
        }
    }

    private let panel: NSPanel
    private let root = NSView()
    private var content: NSStackView?

    package init() {
        panel = Ceramic.makePanel(level: .statusBar, takesKeys: false)
        SoftShadow.host(root, in: panel, cornerRadius: BarTheme.surfaceRadius, takesPointer: false)
        Ceramic.installPane(in: root, cornerRadius: BarTheme.surfaceRadius)
    }

    package var isVisible: Bool {
        panel.isVisible
    }

    package func toggle(sections: () -> [Section]) {
        if panel.isVisible {
            hide()
        } else {
            show(sections())
        }
    }

    package func hide() {
        panel.orderOut(nil)
    }

    private func show(_ sections: [Section]) {
        content?.removeFromSuperview()
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(Self.columns(sections))

        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: Grid.section),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -Grid.section),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: Grid.section),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -Grid.section),
        ])
        content = stack

        root.layoutSubtreeIfNeeded()
        var size = root.fittingSize
        size.width = min(size.width, 1500)
        let visible = ActivePolicy.presentationFrame
        let origin = NSPoint(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2)
        panel.setPaneFrame(NSRect(origin: origin, size: size), display: true)
        panel.orderFrontRegardless()
    }

    package static func columns(_ sections: [Section]) -> NSView {
        let columns = NSStackView()
        columns.orientation = .horizontal
        columns.alignment = .top
        columns.spacing = Grid.section
        columns.translatesAutoresizingMaskIntoConstraints = false
        columns.setClippingResistancePriority(.init(900), for: .horizontal)

        for section in sections where !section.rows.isEmpty {
            let column = NSStackView()
            column.orientation = .vertical
            column.alignment = .leading
            column.spacing = BarTheme.legendGap
            column.setClippingResistancePriority(.init(900), for: .horizontal)

            let header = NSTextField(labelWithString: section.header)
            header.setRole(.body)
            header.textColor = BarTheme.secondaryColor
            column.addArrangedSubview(header)
            column.setCustomSpacing(Grid.part, after: header)

            for row in section.rows.prefix(14) {
                column.addArrangedSubview(makeRow(row))
            }
            if section.rows.count > 14 {
                let more = NSTextField(labelWithString: "+\(section.rows.count - 14) more")
                more.setRole(.meta)
                more.textColor = BarTheme.secondaryColor
                column.addArrangedSubview(more)
            }
            columns.addArrangedSubview(column)
        }
        return columns
    }

    private static func makeRow(_ row: GuideRow) -> NSView {
        let container = NSStackView()
        container.orientation = .horizontal
        container.alignment = .centerY
        container.spacing = Grid.close

        let chip = KeyStrokes(groups: row.groups, double: row.double, quiet: row.dimmed)

        let text = KeyWords(row.label, role: .body, color: row.dimmed ? BarTheme.secondaryColor : BarTheme.ink)
        text.setContentCompressionResistancePriority(.init(500), for: .horizontal)
        container.setClippingResistancePriority(.init(900), for: .horizontal)

        container.addArrangedSubview(chip)
        if let icon = row.icon {
            let iconView = NSImageView(image: icon)
            iconView.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                iconView.widthAnchor.constraint(equalToConstant: BarTheme.symbolSize),
                iconView.heightAnchor.constraint(equalToConstant: BarTheme.symbolSize),
            ])
            container.addArrangedSubview(iconView)
        }
        container.addArrangedSubview(text)
        return LegendRow(container)
    }
}
