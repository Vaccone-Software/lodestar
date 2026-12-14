import AppKit
import LodestarWindows

package final class CommandsRowView: ListRow {
    private let chip = Key("")
    private let enter = Key("⏎")
    private let sourceLabel = NSTextField(labelWithString: "")
    private let sourceChip = FlatChip()
    private var selectedState = false

    package init(height: CGFloat) {
        super.init(height: height, trailingCentredOnRow: true)
        enter.lit = true
        enter.isHidden = true

        sourceLabel.setRole(.key)
        sourceLabel.translatesAutoresizingMaskIntoConstraints = false
        sourceChip.translatesAutoresizingMaskIntoConstraints = false
        sourceChip.addSubview(sourceLabel)
        NSLayoutConstraint.activate([
            sourceLabel.leadingAnchor.constraint(equalTo: sourceChip.leadingAnchor, constant: Grid.half),
            sourceLabel.trailingAnchor.constraint(equalTo: sourceChip.trailingAnchor, constant: -Grid.half),
            sourceLabel.topAnchor.constraint(equalTo: sourceChip.topAnchor, constant: Grid.hair),
            sourceLabel.bottomAnchor.constraint(equalTo: sourceChip.bottomAnchor, constant: -Grid.hair),
        ])

        setTrailing([sourceChip, chip, enter])
        restyle()
    }

    package required init?(coder _: NSCoder) {
        nil
    }

    package func configure(_ row: Commands.Row, showSource: Bool) {
        if title.stringValue != row.title {
            title.stringValue = row.title
        }
        detailText = row.crumb

        let source = showSource ? row.source : ""
        if sourceLabel.stringValue != source {
            sourceLabel.stringValue = source
        }
        sourceChip.isHidden = source.isEmpty
        let shortcut = row.shortcut ?? ""
        chip.legend = shortcut
        chip.isHidden = shortcut.isEmpty
        refreshTrailing()
    }

    package func setSelected(_ selected: Bool) {
        guard selected != selectedState else { return }
        selectedState = selected
        restyle()
    }

    private func restyle() {
        choose(selectedState)
        title.textColor = BarTheme.ink
        detail.textColor = BarTheme.secondaryColor
        sourceLabel.textColor = BarTheme.secondaryColor
        enter.isHidden = !selectedState
        refreshTrailing()
    }
}
