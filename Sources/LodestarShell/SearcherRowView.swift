import AppKit

package final class SearcherRowView: ListRow {
    private let icon = RowIcon.view(nil)
    private var keys: [KeyStrokes] = []
    private let enter = Key("⏎")
    private var dot: RowDot?
    private var identity = ""
    private var trailingSignature = ""
    private var selectedState = false

    package init(rowHeight: CGFloat) {
        super.init(height: rowHeight)
        setLead(icon)
        enter.lit = true
        enter.isHidden = true
        setTrailing([enter])
    }

    package required init?(coder _: NSCoder) {
        nil
    }

    package func configure(identity: String, icon iconLoader: () -> NSImage?, title: String,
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

    package func setSelected(_ selected: Bool) {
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
